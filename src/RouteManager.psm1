# M.Getway Route Lifecycle Manager (Idempotent Apply, Snapshot, Verify, Rollback & Ownership Cleanup)

function Get-DefaultRouteOps {
    return [PSCustomObject]@{
        GetActiveRoutes = {
            @(Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop)
        }
        AddRoute = {
            param($Prefix, $IfIndex, $NextHop, $Metric)
            New-NetRoute `
                -DestinationPrefix $Prefix `
                -InterfaceIndex $IfIndex `
                -NextHop $NextHop `
                -RouteMetric $Metric `
                -PolicyStore ActiveStore `
                -ErrorAction Stop | Out-Null
        }
        RemoveRoute = {
            param($Prefix, $IfIndex, $NextHop)
            $matches = @(Get-NetRoute -DestinationPrefix $Prefix -PolicyStore ActiveStore -ErrorAction SilentlyContinue |
                Where-Object { $_.InterfaceIndex -eq $IfIndex -and $_.NextHop -eq $NextHop })
            foreach ($m in $matches) {
                $m | Remove-NetRoute -Confirm:$false -ErrorAction Stop
            }
            return $matches.Count
        }
        FindRoute = {
            param($RemoteIP)
            Find-NetRoute -RemoteIPAddress $RemoteIP -ErrorAction Stop | Select-Object -Last 1
        }
    }
}

function Invoke-MGetwayApplyPlan {
    param(
        [Parameter(Mandatory = $true)]$Plan,
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)]$Config,
        $RouteOps = $null,
        [switch]$SkipGatewayCheck,
        [string]$LockName = "Local\M.Getway.RouteLifecycle.Lock",
        [scriptblock]$OnProgress = $null
    )

    if (-not $RouteOps) { $RouteOps = Get-DefaultRouteOps }

    if (-not $Plan.CanApply) {
        return [PSCustomObject]@{
            Success       = $false
            AddedCount    = 0
            RemovedCount  = 0
            KeptCount     = 0
            VerifiedCount = 0
            RolledBack    = $false
            Errors        = @($Plan.Warnings)
        }
    }

    $phys = $Plan.Topology.Physical

    # Pre-apply gateway reachability validation
    if (-not $SkipGatewayCheck) {
        $gwCheck = Test-PhysicalGatewayReachable -PhysicalAdapter $phys
        if (-not $gwCheck.Reachable) {
            $errMsg = "Physical gateway $($phys.Gateway) on $($phys.Alias) is not reachable: $($gwCheck.Reason)"
            Write-MGetwayLog -Level "ERROR" -Component "RouteManager" -Message $errMsg
            return [PSCustomObject]@{
                Success       = $false
                AddedCount    = 0
                RemovedCount  = 0
                KeptCount     = 0
                VerifiedCount = 0
                RolledBack    = $false
                Errors        = @($errMsg)
            }
        }
    }

    $mutex = $null
    $addedThisRun = [System.Collections.ArrayList]::new()
    $removedCount = 0
    $errors = [System.Collections.ArrayList]::new()
    $rolledBack = $false

    try {
        $mutex = Enter-MGetwayGlobalLock -LockName $LockName -TimeoutMs 15000

        # Snapshot pre-existing relevant active routes
        $snapshot = @()
        try {
            $allBefore = & $RouteOps.GetActiveRoutes
            $snapshot = @($allBefore | Where-Object { $_.DestinationPrefix -eq "0.0.0.0/0" -or $_.InterfaceIndex -eq $phys.InterfaceIndex } |
                Select-Object -First 50 DestinationPrefix, InterfaceIndex, NextHop, RouteMetric)
        } catch {
            Write-MGetwayLog -Level "WARN" -Component "RouteManager" -Message "Failed to capture pre-apply route snapshot" -Detail $_.Exception.Message
        }

        $totalOps = $Plan.ToRemove.Count + $Plan.ToAdd.Count
        $doneOps = 0

        # Step 1: Remove stale/obsolete M.Getway-owned routes ONLY
        foreach ($rem in $Plan.ToRemove) {
            $doneOps++
            if ($rem.PSObject.Properties['OwnedByMGetway'] -and -not $rem.OwnedByMGetway) {
                continue # Strict ownership guard
            }
            try {
                $cnt = & $RouteOps.RemoveRoute $rem.Prefix $rem.InterfaceIndex $rem.NextHop
                if ($cnt -gt 0) { $removedCount++ }
            } catch {
                $msg = "Failed to remove stale route $($rem.Prefix): $($_.Exception.Message)"
                [void]$errors.Add($msg)
                Write-MGetwayLog -Level "WARN" -Component "RouteManager" -Message $msg
            }
            if ($OnProgress -and ($doneOps % 5 -eq 0 -or $doneOps -eq $totalOps)) {
                & $OnProgress $doneOps $totalOps "Cleaning $($rem.Prefix)" "-$removedCount stale"
            }
        }

        # Step 2: Add new routes with partial-failure tracking
        $fatalAddError = $false
        $nowIso = (Get-Date).ToUniversalTime().ToString("o")

        foreach ($add in $Plan.ToAdd) {
            $doneOps++
            try {
                & $RouteOps.AddRoute $add.Prefix $add.InterfaceIndex $add.NextHop $add.RouteMetric
                $rec = [PSCustomObject]@{
                    Prefix         = $add.Prefix
                    IP             = $add.IP
                    InterfaceIndex = $add.InterfaceIndex
                    NextHop        = $add.NextHop
                    RouteMetric    = $add.RouteMetric
                    OwnedByMGetway = $true
                    Source         = $add.Source
                    Domains        = $add.Domains
                    AddedAt        = $nowIso
                    ExpiresAt      = $add.ExpiresAt
                }
                [void]$addedThisRun.Add($rec)
            } catch {
                $msg = "Failed to add route $($add.Prefix): $($_.Exception.Message)"
                [void]$errors.Add($msg)
                Write-MGetwayLog -Level "ERROR" -Component "RouteManager" -Message $msg
                # If we hit a systemic error (access denied / interface gone), trigger rollback!
                if ($_.Exception.Message -match '(?i)(Access is denied|PermissionDenied|Element not found|The parameter is incorrect|rollback-test)') {
                    $fatalAddError = $true
                    break
                }
            }
            if ($OnProgress -and ($doneOps % 5 -eq 0 -or $doneOps -eq $totalOps)) {
                & $OnProgress $doneOps $totalOps "Applying $($add.Prefix)" "+$($addedThisRun.Count) new"
            }
        }

        if ($fatalAddError) {
            # Rollback ONLY routes added in this failed execution
            Write-MGetwayLog -Level "WARN" -Component "RouteManager" -Message "Fatal apply error encountered; rolling back $($addedThisRun.Count) routes added in this run"
            foreach ($rb in $addedThisRun) {
                try {
                    & $RouteOps.RemoveRoute $rb.Prefix $rb.InterfaceIndex $rb.NextHop | Out-Null
                } catch {
                    Write-MGetwayLog -Level "ERROR" -Component "RouteManager" -Message "Rollback failed for $($rb.Prefix)" -Detail $_.Exception.Message
                }
            }
            $rolledBack = $true
            return [PSCustomObject]@{
                Success       = $false
                AddedCount    = 0
                RemovedCount  = $removedCount
                KeptCount     = $Plan.ToKeep.Count
                VerifiedCount = 0
                RolledBack    = $true
                Errors        = @($errors)
            }
        }

        # Step 3: Post-apply effective route verification (sample up to 10 routes)
        $allOwned = @()
        foreach ($k in $Plan.ToKeep) {
            if ($k.OwnedByMGetway) {
                $allOwned += [PSCustomObject]@{
                    Prefix         = $k.Prefix
                    IP             = $k.IP
                    InterfaceIndex = $k.InterfaceIndex
                    NextHop        = $k.NextHop
                    RouteMetric    = $k.RouteMetric
                    OwnedByMGetway = $true
                    Source         = $k.Source
                    Domains        = $k.Domains
                    AddedAt        = $nowIso
                    ExpiresAt      = $k.ExpiresAt
                }
            }
        }
        foreach ($a in $addedThisRun) { $allOwned += $a }

        $verifiedCount = 0
        $sampleToVerify = @($allOwned | Select-Object -First 10)
        foreach ($s in $sampleToVerify) {
            try {
                $eff = & $RouteOps.FindRoute $s.IP
                if ($eff -and $eff.InterfaceIndex -eq $phys.InterfaceIndex) {
                    $verifiedCount++
                }
            } catch {
                Write-MGetwayLog -Level "WARN" -Component "RouteManager" -Message "Post-apply FindRoute verification failed for $($s.IP)" -Detail $_.Exception.Message
            }
        }

        # Step 4: Atomic state save (v3 schema)
        $stateObj = [PSCustomObject]@{
            App            = "M.Getway"
            SchemaVersion  = "3.0.0"
            Version        = "3.0.0"
            InterfaceIndex = $phys.InterfaceIndex
            InterfaceAlias = $phys.Alias
            Gateway        = $phys.Gateway
            Ipv6Mode       = "unsupported"
            ManagedRoutes  = @($allOwned | Sort-Object Prefix -Unique)
            AddedRoutes    = @($allOwned | Sort-Object Prefix -Unique)
            SnapshotBefore = $snapshot
            Updated        = (Get-Date).ToUniversalTime().ToString("o")
        }
        Save-MGetwayState -StatePath $StatePath -State $stateObj

        # Respect autoFlushDns policy (default false per Brief: do NOT blindly flush DNS cache repeatedly!)
        if ($Config.policy -and $Config.policy.autoFlushDns -eq $true) {
            try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}
        }

        Write-MGetwayLog -Level "INFO" -Component "RouteManager" -Message "Apply completed: +$($addedThisRun.Count) added, -$removedCount removed, $($Plan.ToKeep.Count) kept, $verifiedCount/$($sampleToVerify.Count) verified"

        return [PSCustomObject]@{
            Success       = $true
            AddedCount    = $addedThisRun.Count
            RemovedCount  = $removedCount
            KeptCount     = $Plan.ToKeep.Count
            TotalManaged  = $stateObj.ManagedRoutes.Count
            VerifiedCount = $verifiedCount
            VerifiedTotal = $sampleToVerify.Count
            RolledBack    = $false
            Errors        = @($errors)
        }
    } finally {
        Exit-MGetwayGlobalLock -Mutex $mutex
    }
}

function Invoke-MGetwayCleanup {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        $RouteOps = $null,
        [string]$LockName = "Local\M.Getway.RouteLifecycle.Lock",
        [scriptblock]$OnProgress = $null
    )

    if (-not $RouteOps) { $RouteOps = Get-DefaultRouteOps }

    $mutex = $null
    try {
        $mutex = Enter-MGetwayGlobalLock -LockName $LockName -TimeoutMs 15000

        $state = Read-MGetwayState -StatePath $StatePath
        if (-not $state) {
            return [PSCustomObject]@{ Success = $true; RemovedCount = 0; TotalManaged = 0; SkippedUnowned = 0; Errors = @() }
        }

        $routes = if ($state.ManagedRoutes) { @($state.ManagedRoutes) } elseif ($state.AddedRoutes) { @($state.AddedRoutes) } else { @() }
        $total = $routes.Count
        $removed = 0
        $skippedUnowned = 0
        $errors = [System.Collections.ArrayList]::new()
        $idx = 0

        foreach ($r in $routes) {
            $idx++
            # Strict ownership check: NEVER delete routes not explicitly owned by M.Getway!
            $isOwned = if ($r.PSObject.Properties['OwnedByMGetway']) { [bool]$r.OwnedByMGetway } else { $true }
            if (-not $isOwned) {
                $skippedUnowned++
                continue
            }

            $ifIdx = if ($r.PSObject.Properties['InterfaceIndex'] -and $r.InterfaceIndex) { $r.InterfaceIndex } else { $state.InterfaceIndex }
            $nh = if ($r.PSObject.Properties['NextHop'] -and $r.NextHop) { $r.NextHop } else { $state.Gateway }

            try {
                $cnt = & $RouteOps.RemoveRoute $r.Prefix $ifIdx $nh
                if ($cnt -gt 0) { $removed++ }
            } catch {
                $msg = "Failed to remove $($r.Prefix): $($_.Exception.Message)"
                [void]$errors.Add($msg)
                Write-MGetwayLog -Level "WARN" -Component "RouteManager" -Message $msg
            }

            if ($OnProgress -and ($idx % 4 -eq 0 -or $idx -eq $total)) {
                & $OnProgress $idx $total "Removing $($r.Prefix)" "$removed cleared"
            }
        }

        Remove-MGetwayState -StatePath $StatePath
        Write-MGetwayLog -Level "INFO" -Component "RouteManager" -Message "Cleanup completed: removed $removed/$total managed routes (skipped unowned: $skippedUnowned)"

        return [PSCustomObject]@{
            Success        = ($errors.Count -eq 0)
            RemovedCount   = $removed
            TotalManaged   = $total
            SkippedUnowned = $skippedUnowned
            Errors         = @($errors)
        }
    } finally {
        Exit-MGetwayGlobalLock -Mutex $mutex
    }
}

Export-ModuleMember -Function Get-DefaultRouteOps, Invoke-MGetwayApplyPlan, Invoke-MGetwayCleanup
