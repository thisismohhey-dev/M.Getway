using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace MGetwaySetup
{
    internal static class Program
    {
        private const string AppName = "M.Getway";
        private const string AppVersion = "3.1.2";
        private const string UninstallRegPath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\M.Getway";
        private const int BoxWidth = 90;
        private const int InnerWidth = BoxWidth - 6;

        private const int STD_OUTPUT_HANDLE = -11;
        private const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;
        private const int SW_HIDE = 0;

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int nStdHandle);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetConsoleWindow();

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        private static readonly bool IsModernTerm = !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WT_SESSION"));
        private static readonly string B_TL = IsModernTerm ? "╭" : "╔";
        private static readonly string B_TR = IsModernTerm ? "╮" : "╗";
        private static readonly string B_BL = IsModernTerm ? "╰" : "╚";
        private static readonly string B_BR = IsModernTerm ? "╯" : "╝";
        private static readonly string B_H  = IsModernTerm ? "─" : "═";
        private static readonly string B_V  = IsModernTerm ? "│" : "║";
        private static readonly string B_ML = IsModernTerm ? "├" : "╠";
        private static readonly string B_MR = IsModernTerm ? "┤" : "╣";

        private static readonly string ESC = "\x1b";
        private static readonly string Reset = "\x1b[0m";
        private static readonly string Bold = "\x1b[1m";
        private static readonly string Cyan = Fg(0, 229, 255);
        private static readonly string Teal = Fg(20, 241, 185);
        private static readonly string Emerald = Fg(16, 225, 135);
        private static readonly string Amber = Fg(255, 198, 70);
        private static readonly string Coral = Fg(255, 95, 109);
        private static readonly string White = Fg(244, 247, 252);
        private static readonly string Silver = Fg(176, 190, 210);
        private static readonly string Muted = Fg(112, 128, 152);
        private static readonly string Border = Fg(48, 155, 205);
        private static readonly string SelBg = Bg(16, 58, 88);

        private static readonly string[] LogoLines = new[]
        {
            "  ███╗   ███╗     ██████╗ ███████╗████████╗██╗    ██╗ █████╗ ██╗   ██╗",
            "  ████╗ ████║    ██╔════╝ ██╔════╝╚══██╔══╝██║    ██║██╔══██╗╚██╗ ██╔╝",
            "  ██╔████╔██║    ██║  ███╗█████╗     ██║   ██║ █╗ ██║███████║ ╚████╔╝ ",
            "  ██║╚██╔╝██║    ██║   ██║██╔══╝     ██║   ██║███╗██║██╔══██║  ╚██╔╝  ",
            "  ██║ ╚═╝ ██║██╗ ╚██████╔╝███████╗   ██║   ╚███╔███╔╝██║  ██║   ██║   ",
            "  ╚═╝     ╚═╝╚═╝  ╚═════╝ ╚══════╝   ╚═╝    ╚══╝╚══╝ ╚═╝  ╚═╝   ╚═╝   "
        };

        private static readonly string[] NeonPalette = BuildPalette();

        private static string Fg(int r, int g, int b) { return "\x1b[38;2;" + r + ";" + g + ";" + b + "m"; }
        private static string Bg(int r, int g, int b) { return "\x1b[48;2;" + r + ";" + g + ";" + b + "m"; }

        private static string[] BuildPalette()
        {
            var pal = new string[60];
            for (int p = 0; p < 60; p++)
            {
                double rad = (p / 60.0) * 2.0 * Math.PI;
                int r = Clamp((int)(125 + 115 * Math.Sin(rad + 4.1)), 0, 255);
                int g = Clamp((int)(175 + 75 * Math.Sin(rad + 0.5)), 80, 255);
                int b = Clamp((int)(205 + 50 * Math.Sin(rad + 2.2)), 130, 255);
                pal[p] = Fg(r, g, b);
            }
            return pal;
        }

        private static int Clamp(int v, int min, int max)
        {
            return v < min ? min : (v > max ? max : v);
        }

        private static void ConfigureConsole()
        {
            try
            {
                Console.Title = "M.Getway v" + AppVersion + "  //  Official Windows Setup";
                Console.OutputEncoding = new UTF8Encoding(false);
                Console.InputEncoding = new UTF8Encoding(false);

                IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
                uint mode;
                if (GetConsoleMode(hOut, out mode))
                {
                    SetConsoleMode(hOut, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
                }

                if (Console.WindowWidth < 94 || Console.WindowHeight < 38)
                {
                    try
                    {
                        int targetW = Math.Min(96, Console.LargestWindowWidth);
                        int targetH = Math.Min(42, Console.LargestWindowHeight);
                        if (Console.BufferWidth < targetW) Console.BufferWidth = targetW;
                        if (Console.BufferHeight < targetH) Console.BufferHeight = targetH;
                        Console.SetWindowSize(targetW, targetH);
                    }
                    catch { }
                }
                if (IsModernTerm)
                {
                    Console.Write("\x1b]11;#0B1120\x07\x1b]10;#E2E8F0\x07");
                }
                Console.CursorVisible = false;
            }
            catch { }
        }

        private static int VisibleLength(string s)
        {
            int len = 0;
            bool inEsc = false;
            for (int i = 0; i < s.Length; i++)
            {
                if (s[i] == '\x1b') { inEsc = true; continue; }
                if (inEsc) { if (s[i] == 'm') inEsc = false; continue; }
                len++;
            }
            return len;
        }

        private static string PadAnsi(string s, int width)
        {
            int vlen = VisibleLength(s);
            if (vlen >= width) return s;
            return s + new string(' ', width - vlen);
        }

        private static void AppendBanner(StringBuilder sb, int phase)
        {
            string eol = ESC + "[K\r\n";
            int palLen = NeonPalette.Length;

            sb.Append(eol);
            for (int row = 0; row < LogoLines.Length; row++)
            {
                string line = LogoLines[row];
                sb.Append("    ").Append(Bold);
                for (int col = 0; col < line.Length; col++)
                {
                    char ch = line[col];
                    if (ch == ' ')
                    {
                        sb.Append(' ');
                    }
                    else
                    {
                        int idx = (col + (row * 3) - phase) % palLen;
                        if (idx < 0) idx += palLen;
                        sb.Append(NeonPalette[idx]).Append(ch);
                    }
                }
                sb.Append(Reset).Append(eol);
            }

            int waveWidth = 70;
            int wavePos = (phase * 2) % waveWidth;
            sb.Append("      ");
            for (int x = 0; x < waveWidth; x++)
            {
                int dist = Math.Abs(x - wavePos);
                if (dist > waveWidth / 2) dist = waveWidth - dist;
                if (dist <= 2) sb.Append(Cyan).Append('═');
                else if (dist <= 6) sb.Append(Teal).Append('─');
                else if (dist <= 12) sb.Append(Border).Append('─');
                else sb.Append(Muted).Append('─');
            }
            sb.Append(Reset).Append(eol);

            string spark = NeonPalette[(phase * 2) % palLen];
            sb.Append("      ").Append(spark).Append("■").Append(Reset)
              .Append("   ").Append(White).Append("Official Windows Installer").Append(Reset)
              .Append("   ").Append(Muted).Append("•").Append(Reset)
              .Append("   ").Append(Teal).Append("M.Getway Setup v").Append(AppVersion).Append(Reset)
              .Append("   ").Append(spark).Append("■").Append(Reset).Append(eol);
            sb.Append(eol);
        }

        private static void AppendBoxTop(StringBuilder sb, string title)
        {
            string eol = ESC + "[K\r\n";
            int tLen = VisibleLength(title);
            int rem = Math.Max(BoxWidth - 6 - tLen, 1);
            sb.Append("  ").Append(Border).Append(B_TL).Append(B_H).Append(B_H).Append(" ").Append(Reset).Append(title)
              .Append(Border).Append(' ').Append(new string(B_H[0], rem)).Append(B_TR).Append(Reset).Append(eol);
        }

        private static void AppendBoxLine(StringBuilder sb, string content)
        {
            string eol = ESC + "[K\r\n";
            sb.Append("  ").Append(Border).Append(B_V).Append("  ").Append(Reset)
              .Append(PadAnsi(content, InnerWidth))
              .Append(Border).Append("  ").Append(B_V).Append(Reset).Append(eol);
        }

        private static void AppendBoxDivider(StringBuilder sb)
        {
            string eol = ESC + "[K\r\n";
            sb.Append("  ").Append(Border).Append(B_ML).Append(new string(B_H[0], BoxWidth - 2)).Append(B_MR).Append(Reset).Append(eol);
        }

        private static void AppendBoxBottom(StringBuilder sb)
        {
            string eol = ESC + "[K\r\n";
            sb.Append("  ").Append(Border).Append(B_BL).Append(new string(B_H[0], BoxWidth - 2)).Append(B_BR).Append(Reset).Append(eol);
        }

        private static string GetInstallDir()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), AppName);
        }

        private static bool IsInstalled()
        {
            return File.Exists(Path.Combine(GetInstallDir(), "M.Getway.exe"));
        }

        private static int Main(string[] args)
        {
            // Re-launch inside Windows Terminal if available and not already hosted in WT
            bool inWt = !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WT_SESSION"));
            bool noWtFlag = false;
            foreach (string a in args) { if (a.Equals("--no-wt", StringComparison.OrdinalIgnoreCase)) noWtFlag = true; }
            if (!inWt && !noWtFlag)
            {
                string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                string wtExe = Path.Combine(localApp, @"Microsoft\WindowsApps\wt.exe");
                if (File.Exists(wtExe))
                {
                    try
                    {
                        IntPtr hwnd = GetConsoleWindow();
                        if (hwnd != IntPtr.Zero) ShowWindow(hwnd, SW_HIDE);

                        string self = Assembly.GetExecutingAssembly().Location;
                        string passArgs = (args.Length > 0 ? string.Join(" ", args) + " " : "") + "--no-wt";
                        Process.Start(new ProcessStartInfo
                        {
                            FileName = wtExe,
                            Arguments = "-w new --size 100,42 --title \"M.Getway v" + AppVersion + " Setup\" --suppressApplicationTitle --tabColor \"#0B1120\" \"" + self + "\" " + passArgs,
                            UseShellExecute = true
                        });
                        return 0;
                    }
                    catch { }
                }
            }

            ConfigureConsole();

            bool uninstallMode = false;
            foreach (string a in args)
            {
                if (a.Equals("--uninstall", StringComparison.OrdinalIgnoreCase) ||
                    a.Equals("/uninstall", StringComparison.OrdinalIgnoreCase))
                {
                    uninstallMode = true;
                }
            }

            if (uninstallMode)
            {
                RunUninstallWizard();
                return 0;
            }

            if (IsInstalled())
            {
                int action = ShowMaintenanceMenu();
                if (action == 1)
                {
                    RunInstallWizard(isUpgrade: true);
                }
                else if (action == 2)
                {
                    RunUninstallWizard();
                }
                return 0;
            }

            RunInstallWizard(isUpgrade: false);
            return 0;
        }

        private static int ShowMaintenanceMenu()
        {
            int selected = 0;
            int phase = 0;
            string[] labels = {
                "Upgrade / Repair M.Getway v" + AppVersion,
                "Uninstall M.Getway Completely",
                "Exit Setup"
            };
            string[] hints = {
                "Keeps your custom domains",
                "Removes routes, tasks & files",
                "ESC"
            };

            Console.Clear();
            while (true)
            {
                var sb = new StringBuilder(6144);
                sb.Append(ESC).Append("[H");
                AppendBanner(sb, phase);

                AppendBoxTop(sb, Bold + Teal + "EXISTING INSTALLATION DETECTED" + Reset);
                AppendBoxLine(sb, "");
                AppendBoxLine(sb, Silver + "Installed At  :" + Reset + "   " + White + GetInstallDir() + Reset);
                AppendBoxLine(sb, Silver + "Status        :" + Reset + "   " + Emerald + "■ Ready to Upgrade, Repair, or Uninstall" + Reset);
                AppendBoxLine(sb, "");
                AppendBoxDivider(sb);
                AppendBoxLine(sb, "");

                for (int i = 0; i < labels.Length; i++)
                {
                    string key = "[" + (i == 2 ? "0" : (i + 1).ToString()) + "]";
                    if (i == selected)
                    {
                        string arrow = ((phase / 4) % 2 == 0) ? "»" : ">";
                        string row = SelBg + Bold + Cyan + "  " + arrow + "  " + key + "   " + White + labels[i].PadRight(38) + Teal + hints[i] + Reset;
                        int vlen = VisibleLength(row);
                        if (vlen < InnerWidth) row += SelBg + new string(' ', InnerWidth - vlen) + Reset;
                        AppendBoxLine(sb, row);
                    }
                    else
                    {
                        AppendBoxLine(sb, "     " + Muted + key + Reset + "   " + Silver + labels[i].PadRight(38) + Muted + hints[i] + Reset);
                    }
                }

                AppendBoxLine(sb, "");
                AppendBoxDivider(sb);
                AppendBoxLine(sb, "     " + Cyan + "UP/DOWN" + Muted + " Navigate     •     " + Cyan + "ENTER" + Muted + " Select     •     " + Cyan + "ESC" + Muted + " Exit" + Reset);
                AppendBoxBottom(sb);
                sb.Append(ESC).Append("[J");
                Console.Write(sb.ToString());

                int waited = 0;
                while (waited < 55)
                {
                    if (Console.KeyAvailable)
                    {
                        var k = Console.ReadKey(true);
                        if (k.Key == ConsoleKey.UpArrow) selected = (selected <= 0) ? labels.Length - 1 : selected - 1;
                        else if (k.Key == ConsoleKey.DownArrow) selected = (selected >= labels.Length - 1) ? 0 : selected + 1;
                        else if (k.Key == ConsoleKey.Enter) return (selected == 2) ? 0 : (selected + 1);
                        else if (k.Key == ConsoleKey.Escape) return 0;
                        else if (k.KeyChar == '1') return 1;
                        else if (k.KeyChar == '2') return 2;
                        else if (k.KeyChar == '0') return 0;
                        break;
                    }
                    Thread.Sleep(12);
                    waited += 12;
                }
                phase = (phase + 1) % 6000;
            }
        }

        private static void RunInstallWizard(bool isUpgrade)
        {
            bool optDesktop = true;
            bool optStartMenu = true;
            bool optPath = true;
            bool optAutoSync = false;
            bool optLaunch = true;

            int selected = 0;
            int phase = 0;
            string installDir = GetInstallDir();

            Console.Clear();
            while (true)
            {
                string[] optLabels = {
                    "Create Desktop Shortcut (M.Getway)",
                    "Create Start Menu Shortcuts",
                    "Add M.Getway to System PATH (CLI access)",
                    "Auto-Apply Split-Tunnel on VPN Connect",
                    "Launch M.Getway after installation",
                    isUpgrade ? ">>>  UPGRADE / REPAIR NOW  <<<" : ">>>  INSTALL M.GETWAY NOW  <<<",
                    "Cancel Setup"
                };
                bool[] optValues = { optDesktop, optStartMenu, optPath, optAutoSync, optLaunch };

                var sb = new StringBuilder(6144);
                sb.Append(ESC).Append("[H");
                AppendBanner(sb, phase);

                AppendBoxTop(sb, Bold + Cyan + (isUpgrade ? "UPGRADE M.GETWAY v" : "INSTALL M.GETWAY v") + AppVersion + Reset);
                AppendBoxLine(sb, "");
                AppendBoxLine(sb, Silver + "Destination  :" + Reset + "   " + White + installDir + Reset);
                AppendBoxLine(sb, Silver + "Components   :" + Reset + "   " + Teal + "M.Getway.exe  •  M.Getway.ps1  •  domains.json (274 sites)" + Reset);
                AppendBoxLine(sb, "");
                AppendBoxDivider(sb);
                AppendBoxLine(sb, "");

                for (int i = 0; i < optLabels.Length; i++)
                {
                    if (i < 5)
                    {
                        string chk = optValues[i] ? (Emerald + "[x]" + Reset) : (Muted + "[ ]" + Reset);
                        if (i == selected)
                        {
                            string arrow = ((phase / 4) % 2 == 0) ? "»" : ">";
                            string row = SelBg + Bold + Cyan + "  " + arrow + "  " + chk + SelBg + Bold + White + "  " + optLabels[i] + Reset;
                            int vlen = VisibleLength(row);
                            if (vlen < InnerWidth) row += SelBg + new string(' ', InnerWidth - vlen) + Reset;
                            AppendBoxLine(sb, row);
                        }
                        else
                        {
                            AppendBoxLine(sb, "     " + chk + "  " + Silver + optLabels[i] + Reset);
                        }
                    }
                    else if (i == 5)
                    {
                        AppendBoxLine(sb, "");
                        if (i == selected)
                        {
                            string row = SelBg + Bold + Emerald + "              " + optLabels[i] + Reset;
                            int vlen = VisibleLength(row);
                            if (vlen < InnerWidth) row += SelBg + new string(' ', InnerWidth - vlen) + Reset;
                            AppendBoxLine(sb, row);
                        }
                        else
                        {
                            AppendBoxLine(sb, "              " + Bold + Teal + optLabels[i] + Reset);
                        }
                    }
                    else
                    {
                        if (i == selected)
                        {
                            string row = SelBg + Bold + Coral + "                      [  " + optLabels[i] + "  ]" + Reset;
                            int vlen = VisibleLength(row);
                            if (vlen < InnerWidth) row += SelBg + new string(' ', InnerWidth - vlen) + Reset;
                            AppendBoxLine(sb, row);
                        }
                        else
                        {
                            AppendBoxLine(sb, "                      " + Muted + "[  " + optLabels[i] + "  ]" + Reset);
                        }
                    }
                }

                AppendBoxLine(sb, "");
                AppendBoxDivider(sb);
                AppendBoxLine(sb, "  " + Cyan + "UP/DOWN" + Muted + " Move   •   " + Cyan + "SPACE" + Muted + " Toggle   •   " + Cyan + "ENTER" + Muted + " Confirm   •   " + Cyan + "ESC" + Muted + " Cancel" + Reset);
                AppendBoxBottom(sb);
                sb.Append(ESC).Append("[J");
                Console.Write(sb.ToString());

                int waited = 0;
                while (waited < 55)
                {
                    if (Console.KeyAvailable)
                    {
                        var k = Console.ReadKey(true);
                        if (k.Key == ConsoleKey.UpArrow) selected = (selected <= 0) ? optLabels.Length - 1 : selected - 1;
                        else if (k.Key == ConsoleKey.DownArrow) selected = (selected >= optLabels.Length - 1) ? 0 : selected + 1;
                        else if (k.Key == ConsoleKey.Spacebar && selected < 5)
                        {
                            if (selected == 0) optDesktop = !optDesktop;
                            else if (selected == 1) optStartMenu = !optStartMenu;
                            else if (selected == 2) optPath = !optPath;
                            else if (selected == 3) optAutoSync = !optAutoSync;
                            else if (selected == 4) optLaunch = !optLaunch;
                        }
                        else if (k.Key == ConsoleKey.Enter)
                        {
                            if (selected < 5)
                            {
                                if (selected == 0) optDesktop = !optDesktop;
                                else if (selected == 1) optStartMenu = !optStartMenu;
                                else if (selected == 2) optPath = !optPath;
                                else if (selected == 3) optAutoSync = !optAutoSync;
                                else if (selected == 4) optLaunch = !optLaunch;
                            }
                            else if (selected == 5)
                            {
                                ExecuteInstallation(installDir, optDesktop, optStartMenu, optPath, optAutoSync, optLaunch);
                                return;
                            }
                            else
                            {
                                return;
                            }
                        }
                        else if (k.Key == ConsoleKey.Escape) return;
                        break;
                    }
                    Thread.Sleep(12);
                    waited += 12;
                }
                phase = (phase + 1) % 6000;
            }
        }

        private static void RenderProgressScreen(string title, int percent, string statusLine, int phase)
        {
            var sb = new StringBuilder(4096);
            sb.Append(ESC).Append("[H");
            AppendBanner(sb, phase);

            AppendBoxTop(sb, Bold + Cyan + title + Reset);
            AppendBoxLine(sb, "");
            AppendBoxLine(sb, "  " + White + statusLine + Reset);
            AppendBoxLine(sb, "");

            int barW = 54;
            int filled = (int)((percent / 100.0) * barW);
            var bar = new StringBuilder();
            bar.Append("  ");
            for (int i = 0; i < filled; i++)
            {
                double ratio = (barW > 1) ? (double)i / (barW - 1) : 0;
                int r = (int)(0 + 40 * ratio);
                int g = (int)(200 + 50 * ratio);
                int b = (int)(255 - 120 * ratio);
                bar.Append(Fg(r, g, b)).Append('█');
            }
            bar.Append(Muted).Append(new string('░', barW - filled)).Append(Reset);
            bar.Append("   ").Append(Bold).Append(White).Append(percent.ToString().PadLeft(3)).Append("%").Append(Reset);

            AppendBoxLine(sb, bar.ToString());
            AppendBoxLine(sb, "");
            AppendBoxBottom(sb);
            sb.Append(ESC).Append("[J");
            Console.Write(sb.ToString());
        }

        private static void ExtractResource(string resourceName, string destPath)
        {
            var asm = Assembly.GetExecutingAssembly();
            using (Stream stream = asm.GetManifestResourceStream(resourceName))
            {
                if (stream == null) throw new Exception("Embedded resource not found: " + resourceName);
                using (var fs = new FileStream(destPath, FileMode.Create, FileAccess.Write))
                {
                    stream.CopyTo(fs);
                }
            }
        }

        private static void CreateShortcut(string shortcutPath, string targetPath, string workingDir, string arguments, string iconPath, string description)
        {
            string ps = string.Format(
                "$ws = New-Object -ComObject WScript.Shell; " +
                "$sc = $ws.CreateShortcut('{0}'); " +
                "$sc.TargetPath = '{1}'; " +
                "$sc.WorkingDirectory = '{2}'; " +
                "$sc.Arguments = '{3}'; " +
                "$sc.IconLocation = '{4}'; " +
                "$sc.Description = '{5}'; " +
                "$sc.Save()",
                shortcutPath.Replace("'", "''"),
                targetPath.Replace("'", "''"),
                workingDir.Replace("'", "''"),
                arguments.Replace("'", "''"),
                iconPath.Replace("'", "''"),
                description.Replace("'", "''")
            );
            RunHiddenPowerShell(ps);
        }

        private static void RunHiddenPowerShell(string command)
        {
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command \"" + command.Replace("\"", "\\\"") + "\"",
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using (var p = Process.Start(psi))
            {
                if (p != null) p.WaitForExit(15000);
            }
        }

        private static void AddToSystemPath(string dir)
        {
            try
            {
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Session Manager\Environment", true))
                {
                    if (key == null) return;
                    string cur = key.GetValue("Path", "", RegistryValueOptions.DoNotExpandEnvironmentNames) as string ?? "";
                    if (cur.IndexOf(dir, StringComparison.OrdinalIgnoreCase) < 0)
                    {
                        string next = cur.EndsWith(";") || string.IsNullOrEmpty(cur) ? cur + dir : cur + ";" + dir;
                        key.SetValue("Path", next, RegistryValueKind.ExpandString);
                    }
                }
            }
            catch { }
        }

        private static void RemoveFromSystemPath(string dir)
        {
            try
            {
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Session Manager\Environment", true))
                {
                    if (key == null) return;
                    string cur = key.GetValue("Path", "", RegistryValueOptions.DoNotExpandEnvironmentNames) as string ?? "";
                    var parts = cur.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries);
                    var sb = new StringBuilder();
                    foreach (var p in parts)
                    {
                        if (!p.Trim().Equals(dir, StringComparison.OrdinalIgnoreCase))
                        {
                            if (sb.Length > 0) sb.Append(';');
                            sb.Append(p);
                        }
                    }
                    key.SetValue("Path", sb.ToString(), RegistryValueKind.ExpandString);
                }
            }
            catch { }
        }

        private static void ExecuteInstallation(string installDir, bool optDesktop, bool optStartMenu, bool optPath, bool optAutoSync, bool optLaunch)
        {
            int phase = 0;
            Console.Clear();

            try
            {
                RenderProgressScreen("INSTALLING M.GETWAY", 10, "Creating installation directory...", phase += 3);
                Directory.CreateDirectory(installDir);
                Thread.Sleep(220);

                RenderProgressScreen("INSTALLING M.GETWAY", 28, "Extracting M.Getway.exe, M.Getway.ps1 & 10 core modules...", phase += 3);
                string srcDir = Path.Combine(installDir, "src");
                Directory.CreateDirectory(srcDir);

                string exePath = Path.Combine(installDir, "M.Getway.exe");
                string ps1Path = Path.Combine(installDir, "M.Getway.ps1");
                string jsonPath = Path.Combine(installDir, "domains.json");
                string schemaPath = Path.Combine(installDir, "domains.schema.json");
                string icoPath = Path.Combine(installDir, "app.ico");
                string uninstPath = Path.Combine(installDir, "Uninstall.exe");

                ExtractResource("M.Getway.exe", exePath);
                ExtractResource("M.Getway.ps1", ps1Path);
                ExtractResource("domains.schema.json", schemaPath);
                ExtractResource("app.ico", icoPath);

                string[] modules = new[] {
                    "Logger.psm1",
                    "StateStore.psm1",
                    "DomainMatcher.psm1",
                    "PrefixProvider.psm1",
                    "NetworkDiscovery.psm1",
                    "DnsResolver.psm1",
                    "RoutePlanner.psm1",
                    "RouteManager.psm1",
                    "Diagnostics.psm1",
                    "Updater.psm1"
                };
                foreach (string m in modules)
                {
                    ExtractResource("src." + m, Path.Combine(srcDir, m));
                }
                Thread.Sleep(220);

                RenderProgressScreen("INSTALLING M.GETWAY", 48, "Installing domains.json registry...", phase += 3);
                if (!File.Exists(jsonPath))
                {
                    ExtractResource("domains.json", jsonPath);
                }
                else
                {
                    // Preserve user's existing domains.json on upgrade, also write fresh template beside it
                    ExtractResource("domains.json", Path.Combine(installDir, "domains.default.json"));
                }

                // Copy self as Uninstall.exe inside install folder
                string selfExe = Assembly.GetExecutingAssembly().Location;
                if (!selfExe.Equals(uninstPath, StringComparison.OrdinalIgnoreCase))
                {
                    File.Copy(selfExe, uninstPath, true);
                }
                Thread.Sleep(220);

                RenderProgressScreen("INSTALLING M.GETWAY", 65, "Creating Windows shortcuts...", phase += 3);
                if (optDesktop)
                {
                    string desktopLnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), "M.Getway.lnk");
                    CreateShortcut(desktopLnk, exePath, installDir, "", icoPath, "M.Getway - Smart Iranian Split-Tunnel Router");
                }

                if (optStartMenu)
                {
                    string startDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms), "M.Getway");
                    Directory.CreateDirectory(startDir);
                    CreateShortcut(Path.Combine(startDir, "M.Getway.lnk"), exePath, installDir, "", icoPath, "Launch M.Getway");
                    CreateShortcut(Path.Combine(startDir, "Uninstall M.Getway.lnk"), uninstPath, installDir, "--uninstall", icoPath, "Uninstall M.Getway");
                }
                Thread.Sleep(200);

                RenderProgressScreen("INSTALLING M.GETWAY", 80, "Registering in Windows Apps & Features...", phase += 3);
                if (optPath) AddToSystemPath(installDir);

                using (RegistryKey key = Registry.LocalMachine.CreateSubKey(UninstallRegPath))
                {
                    if (key != null)
                    {
                        key.SetValue("DisplayName", "M.Getway - Smart Iranian Split-Tunnel Router");
                        key.SetValue("DisplayVersion", AppVersion);
                        key.SetValue("Publisher", "M.Getway");
                        key.SetValue("DisplayIcon", icoPath);
                        key.SetValue("InstallLocation", installDir);
                        key.SetValue("UninstallString", "\"" + uninstPath + "\" --uninstall");
                        key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                        key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                        key.SetValue("EstimatedSize", 120, RegistryValueKind.DWord);
                    }
                }
                Thread.Sleep(200);

                if (optAutoSync)
                {
                    RenderProgressScreen("INSTALLING M.GETWAY", 92, "Registering Auto-Apply on VPN Connect task...", phase += 3);
                    string taskPs = string.Format(
                        "$act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File \"{0}\" -Action Apply'; " +
                        "$t1 = New-ScheduledTaskTrigger -AtLogOn; " +
                        "$c = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler; " +
                        "$t2 = New-CimInstance -CimClass $c -ClientOnly; $t2.Enabled = $true; " +
                        "$t2.Subscription = \"<QueryList><Query Id='0' Path='Application'><Select Path='Application'>*[System[Provider[@Name='RasClient'] and EventID=20225]]</Select></Query></QueryList>\"; " +
                        "$p = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest; " +
                        "$s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable; " +
                        "Register-ScheduledTask -TaskName 'M.Getway Auto-Sync' -Action $act -Trigger @($t1,$t2) -Principal $p -Settings $s -Force | Out-Null",
                        ps1Path.Replace("'", "''")
                    );
                    RunHiddenPowerShell(taskPs);
                }

                RenderProgressScreen("INSTALLATION COMPLETE", 100, "M.Getway v" + AppVersion + " installed successfully!", phase += 3);
                Thread.Sleep(350);

                // Show final success card
                var sb = new StringBuilder(4096);
                sb.Append(ESC).Append("[H");
                AppendBanner(sb, phase);
                AppendBoxTop(sb, Bold + Emerald + "[OK] M.GETWAY INSTALLED SUCCESSFULLY" + Reset);
                AppendBoxLine(sb, "");
                AppendBoxLine(sb, Silver + "Install Folder  :" + Reset + "   " + White + installDir + Reset);
                AppendBoxLine(sb, Silver + "Desktop Icon    :" + Reset + "   " + (optDesktop ? (Emerald + "Created" + Reset) : (Muted + "Skipped" + Reset)));
                AppendBoxLine(sb, Silver + "Windows Apps    :" + Reset + "   " + Emerald + "Registered (Uninstallable from Settings)" + Reset);
                AppendBoxLine(sb, Silver + "Auto-Sync VPN   :" + Reset + "   " + (optAutoSync ? (Emerald + "Enabled" + Reset) : (Muted + "Disabled (can enable in Settings)" + Reset)));
                AppendBoxLine(sb, "");
                AppendBoxDivider(sb);
                AppendBoxLine(sb, "   " + Cyan + "Press any key to " + (optLaunch ? "launch M.Getway and finish..." : "close Setup...") + Reset);
                AppendBoxBottom(sb);
                sb.Append(ESC).Append("[J");
                Console.Write(sb.ToString());

                while (Console.KeyAvailable) Console.ReadKey(true);
                Console.ReadKey(true);

                if (optLaunch)
                {
                    Process.Start(new ProcessStartInfo
                    {
                        FileName = exePath,
                        WorkingDirectory = installDir,
                        UseShellExecute = true
                    });
                }
            }
            catch (Exception ex)
            {
                Console.Clear();
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine();
                Console.WriteLine("  [ERROR] Installation failed: " + ex.Message);
                Console.ResetColor();
                Console.WriteLine();
                Console.Write("  Press any key to exit...");
                Console.ReadKey(true);
            }
        }

        private static void RunUninstallWizard()
        {
            string installDir = GetInstallDir();
            int phase = 0;
            Console.Clear();

            RenderProgressScreen("UNINSTALLING M.GETWAY", 20, "Cleaning up active split-tunnel routes...", phase += 3);
            string ps1Path = Path.Combine(installDir, "M.Getway.ps1");
            if (File.Exists(ps1Path))
            {
                RunHiddenPowerShell("& '" + ps1Path.Replace("'", "''") + "' -Action Remove");
            }
            Thread.Sleep(250);

            RenderProgressScreen("UNINSTALLING M.GETWAY", 45, "Removing Auto-Sync Scheduled Task...", phase += 3);
            RunHiddenPowerShell("Unregister-ScheduledTask -TaskName 'M.Getway Auto-Sync' -Confirm:$false -ErrorAction SilentlyContinue");
            Thread.Sleep(200);

            RenderProgressScreen("UNINSTALLING M.GETWAY", 65, "Removing shortcuts & System PATH...", phase += 3);
            try
            {
                string desktopLnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), "M.Getway.lnk");
                if (File.Exists(desktopLnk)) File.Delete(desktopLnk);

                string startDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms), "M.Getway");
                if (Directory.Exists(startDir)) Directory.Delete(startDir, true);
            }
            catch { }

            RemoveFromSystemPath(installDir);
            try { Registry.LocalMachine.DeleteSubKeyTree(UninstallRegPath, false); } catch { }
            Thread.Sleep(200);

            RenderProgressScreen("UNINSTALLING M.GETWAY", 90, "Scheduling folder cleanup...", phase += 3);
            try
            {
                // Self-delete safe delayed cleanup via cmd.exe
                Process.Start(new ProcessStartInfo
                {
                    FileName = "cmd.exe",
                    Arguments = "/c timeout /t 2 /nobreak >nul & rmdir /s /q \"" + installDir + "\"",
                    UseShellExecute = false,
                    CreateNoWindow = true
                });
            }
            catch { }

            RenderProgressScreen("UNINSTALL COMPLETE", 100, "M.Getway has been completely removed from your system.", phase += 3);
            Thread.Sleep(300);

            Console.WriteLine();
            Console.Write("    " + Cyan + "Press any key to close..." + Reset);
            while (Console.KeyAvailable) Console.ReadKey(true);
            Console.ReadKey(true);
        }
    }
}
