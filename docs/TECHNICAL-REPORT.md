# M.Getway v3.0.0 — Technical Audit, Architecture & Verification Report

## 1. Environment & Compatibility Target
- **Target OS:** Windows 10 / Windows 11 (tested on Windows NT 10.0.26300.0)
- **Target PowerShell:** Windows PowerShell 5.1 (`5.1.26100.10248`) and PowerShell 7+
- **Routing Plane:** OS-level Windows IPv4 routing table (`ActiveStore`, `NetTCPIP` cmdlets) — zero user-space proxy, zero secondary tunnel, zero modification to `0.0.0.0/0` default route or system DNS.

---

## 2. Root-Cause Analysis: Why v2.2.0 Caused Quality Degradation / Misrouting

Audit of `M.Getway.ps1` v2.2.0 and its observed live routing state (`240` routes on `Wi-Fi / 192.168.100.1`) identified **five concrete causes** (none caused by PowerShell thread count):

1. **Blind Routing of Global Shared/Anycast CDN IPs (Primary Cause):**
   In v2.2.0's live `Status` output, the following non-Iranian shared Anycast/cloud IPs were directly routed onto the Iranian ISP gateway:
   - `104.21.21.23/32` (`technolife.ir` — Cloudflare Anycast)
   - `104.21.32.166/32` & `172.67.153.17/32` (`wallet.ir` — Cloudflare Anycast)
   - `104.21.73.98/32` (`blogfa.com` — Cloudflare Anycast)
   - `104.21.9.240/32` (`jobinja.com` — Cloudflare Anycast)
   - `104.21.96.147/32` (`bankpasargad.com` — Cloudflare Anycast)
   - `13.223.25.84/32` (`bimehparsian.com` — AWS CloudFront)
   - `162.255.119.253/32` (`railway.ir` — Namecheap/foreign edge)
   **Impact:** Routing shared Cloudflare/CloudFront `/32` IPs directly through the Iranian ISP caused (a) foreign sites sharing those same edge IPs to leak out of VPN, and (b) severe TLS resets / latency spikes on Iranian ISP paths toward Cloudflare/AWS edges.
2. **No TTL Lifecycle or DNS Cache:**
   Every Apply re-queried all 274 domains and kept stale `/32` routes indefinitely even when a domain rotated IPs.
3. **Unconditional `Clear-DnsClientCache` on Every Apply:**
   Flushing the entire Windows DNS cache forced cold DNS lookups across all applications immediately after every run.
4. **Heuristic-Only VPN/Adapter Detection & No Gateway Reachability Check:**
   v2.2.0 did not inspect `0.0.0.0/0` effective metrics to distinguish L2TP full-tunnel vs split-tunnel VPNs, nor verify gateway reachability on-link before adding routes.
5. **No Ownership Isolation, Concurrency Lock, or Partial-Failure Rollback:**
   Pre-existing OS routes could be absorbed into `state.json` and later deleted on Remove; concurrent runs could corrupt `state.json`.

---

## 3. v3.0.0 Modular Architecture

| Module | Responsibility |
|---|---|
| `src/Logger.psm1` | Rotating structured log (`%ProgramData%\M.Getway\logs\mgetway.log`, 2 MB × 3 archives); eliminates silent `catch {}` in networking code |
| `src/StateStore.psm1` | Atomic UTF-8 temp+replace writes, global Mutex lock (`Local\M.Getway.RouteLifecycle.Lock`), v2→v3 config & state schema migration |
| `src/DomainMatcher.psm1` | Suffix-aware & explicit wildcard (`*.example.ir`) matcher, user exclusions (domain/IP/CIDR), shared-IP/CDN classifier (Cloudflare, Fastly, CloudFront, Akamai, Google, Microsoft + foreign CNAME suffixes) |
| `src/PrefixProvider.psm1` | Validated Iranian IPv4/IPv6 BGP/RIR CIDR feed loader (rejects `/0../7`, private/reserved, malformed, or out-of-range feeds; preserves last healthy cache on failure) |
| `src/NetworkDiscovery.psm1` | Route-table-driven discovery (`0.0.0.0/0`, `InterfaceMetric`, `EffectiveMetric`, L2TP/RAS/TUN classification, `VpnOwnsDefaultRoute`, on-link gateway reachability check) |
| `src/DnsResolver.psm1` | Bounded parallel RunspacePool (1..32 workers), CNAME chain + TTL extraction, multi-resolver diffing (`primary-first` / `consensus`), persistent TTL-aware `dns-cache.json` |
| `src/RoutePlanner.psm1` | Pure dry-run planner computing `ToAdd`, `ToKeep`, `ToRemove`, `SkippedSharedCdn`, `SkippedExcluded`, `Conflicts`, and `Warnings` |
| `src/RouteManager.psm1` | Pre-apply snapshot, idempotent Apply, partial-failure rollback, post-apply `Find-NetRoute` verification, strict `OwnedByMGetway` cleanup |
| `src/Diagnostics.psm1` | Timed DNS/TCP/TLS/HTTP probes, multi-iteration Median & p95 benchmark, `Active`/`Missing`/`Stale`/`Conflict` status, JSON & TXT export |
| `src/Updater.psm1` | Checks GitHub `version.json`, verifies SHA256 checksum, downloads & launches `M.Getway-Setup.exe` |

---

## 4. Automated Test Results (`tests/Run-Tests.ps1`)

All **18 required scenarios** (Brief Section 11) were executed non-destructively via isolated temp state and mocked route/network drivers:

- **Result:** **18 / 18 PASSED (0 FAILED)**
- Verified: L2TP full-tunnel vs split-tunnel, VPN disconnect/reconnect, Wi-Fi→Ethernet gateway migration, DNS IP rotation, multi-A records, foreign CNAME chain guard, suffix/wildcard matching, Cloudflare shared-IP skip, Iran BGP IPv4 prefixes, user exclusions, DNS timeout handling, corrupted prefix feed cache preservation, Apply idempotency, strict ownership Cleanup, v2→v3 state migration + partial-failure rollback, global Mutex concurrency lock, and explicit IPv6 `unsupported` mode.

---

## 5. Benchmark Status (Honest Reporting)

- A repeatable benchmark runner is provided in `tests/Run-Benchmark.ps1` (and via `M.Getway.exe -Action Benchmark -Iterations 5` or TUI `[7] Diagnostics & Benchmark`).
- **Live 3-Mode Host Benchmark Note:** Live network & L2TP VPN state transitions (Mode 1: No-VPN, Mode 2: VPN without M.Getway, Mode 3: VPN with M.Getway) cannot be executed inside an isolated non-networked sandbox without altering the host's live routes/VPN. Per Section 14, **no benchmark numbers have been fabricated**. Run `.\tests\Run-Benchmark.ps1 -Iterations 5` on the host in each of the 3 states to generate timestamped JSON and TXT reports (Median & p95 for DNS, TCP, TLS, HTTP, and effective route proof).

---

## 6. Real Technical Limitations (Transparent Disclosure)

1. **IPv6 (`ipv6Mode: "unsupported"`):** IPv6 prefix feeds are stored separately and AAAA records are surfaced in Diagnostics, but IPv6 routes are intentionally not modified. If a user's ISP/VPN provides IPv6, IPv6 traffic follows OS defaults.
2. **Global Shared/Anycast CDNs (Cloudflare, CloudFront, Fastly, Akamai):** Under the default conservative policy (`sharedIpPolicy: "warn-skip"`), Iranian sites hosted behind shared foreign CDN IPs stay on VPN to avoid leaking unrelated foreign sites and avoiding ISP-side TLS disruption. Users may explicitly override per-domain or change policy to `allow` if desired.
3. **Browser-Internal DNS-over-HTTPS (DoH):** If a browser resolves a domain via DoH to a different edge IP than the local DNS resolver used during `Apply`, that specific IP may not match the `/32` route unless Iran BGP prefixes (`includeIranPrefixes: true`) cover the destination range.
4. **Unregistered Iranian Servers:** Domain-only mode only covers listed domains. Enabling `includeIranPrefixes: true` (after running `Update Iran Prefix Feed`) covers unregistered Iranian IPv4 servers at the cost of additional CIDR routes (capped by `maxPrefixRoutes`).
