using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace MGetway
{
    internal static class Program
    {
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

        private static string FindWindowsTerminal()
        {
            string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string candidate = Path.Combine(localApp, @"Microsoft\WindowsApps\wt.exe");
            if (File.Exists(candidate)) return candidate;

            string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
            foreach (string dir in pathEnv.Split(';'))
            {
                try
                {
                    if (string.IsNullOrWhiteSpace(dir)) continue;
                    string p = Path.Combine(dir.Trim(), "wt.exe");
                    if (File.Exists(p)) return p;
                }
                catch { }
            }
            return null;
        }

        private static string FindPowerShellExe()
        {
            // Prefer PowerShell 7 (pwsh.exe) if installed for even faster startup & rendering
            string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
            foreach (string dir in pathEnv.Split(';'))
            {
                try
                {
                    if (string.IsNullOrWhiteSpace(dir)) continue;
                    string p = Path.Combine(dir.Trim(), "pwsh.exe");
                    if (File.Exists(p)) return p;
                }
                catch { }
            }
            return "powershell.exe";
        }

        private static void ConfigureLegacyConsole()
        {
            try
            {
                Console.Title = "M.Getway v3.1.1  //  Modular Split-Tunnel Engine";
                Console.OutputEncoding = new UTF8Encoding(false);
                Console.InputEncoding = new UTF8Encoding(false);

                IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
                uint mode;
                if (GetConsoleMode(hOut, out mode))
                {
                    SetConsoleMode(hOut, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
                }

                if (Console.WindowWidth < 96 || Console.WindowHeight < 38)
                {
                    try
                    {
                        int targetW = Math.Min(100, Console.LargestWindowWidth);
                        int targetH = Math.Min(42, Console.LargestWindowHeight);
                        if (Console.BufferWidth < targetW) Console.BufferWidth = targetW;
                        if (Console.BufferHeight < targetH) Console.BufferHeight = targetH;
                        Console.SetWindowSize(targetW, targetH);
                    }
                    catch { }
                }
            }
            catch { }
        }

        private static string QuoteArg(string arg)
        {
            if (string.IsNullOrEmpty(arg)) return "\"\"";
            if (arg.IndexOfAny(new[] { ' ', '\t', '"' }) == -1) return arg;
            return "\"" + arg.Replace("\"", "\\\"") + "\"";
        }

        private static int Main(string[] args)
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string scriptPath = Path.Combine(baseDir, "M.Getway.ps1");
            string psExe = FindPowerShellExe();

            if (!File.Exists(scriptPath))
            {
                ConfigureLegacyConsole();
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine();
                Console.WriteLine("  [ERROR] M.Getway.ps1 not found next to M.Getway.exe!");
                Console.WriteLine("  Expected path: " + scriptPath);
                Console.ResetColor();
                Console.ReadKey(true);
                return 1;
            }

            bool isInteractiveLaunch = (args == null || args.Length == 0);
            bool alreadyInWindowsTerminal = !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WT_SESSION"));

            // Priority 1: Launch in GPU-accelerated Windows Terminal (wt.exe) using ShellExecute (required for UWP App Execution Aliases!)
            if (isInteractiveLaunch && !alreadyInWindowsTerminal)
            {
                string wtPath = FindWindowsTerminal();
                if (!string.IsNullOrEmpty(wtPath))
                {
                    try
                    {
                        IntPtr hwnd = GetConsoleWindow();
                        if (hwnd != IntPtr.Zero) ShowWindow(hwnd, SW_HIDE);

                        string wtArgs = string.Format(
                            "-w new --size 100,42 --title \"M.Getway v3.1.1\" --suppressApplicationTitle --tabColor \"#0B1120\" -d {0} {1} -NoLogo -NoProfile -ExecutionPolicy Bypass -File {2}",
                            QuoteArg(baseDir.TrimEnd('\\')),
                            QuoteArg(psExe),
                            QuoteArg(scriptPath)
                        );

                        Process.Start(new ProcessStartInfo
                        {
                            FileName = wtPath,
                            Arguments = wtArgs,
                            WorkingDirectory = baseDir,
                            UseShellExecute = true
                        });
                        return 0;
                    }
                    catch
                    {
                        // Priority 2: Fallback cleanly to legacy CMD/conhost if Windows Terminal is unavailable
                    }
                }
            }

            // Inline execution (CLI flags, already in Windows Terminal, or legacy conhost fallback)
            ConfigureLegacyConsole();

            var sb = new StringBuilder();
            sb.Append("-NoLogo -NoProfile -ExecutionPolicy Bypass -File ");
            sb.Append(QuoteArg(scriptPath));
            foreach (string arg in args)
            {
                sb.Append(' ');
                sb.Append(QuoteArg(arg));
            }

            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = psExe,
                    Arguments = sb.ToString(),
                    UseShellExecute = false,
                    WorkingDirectory = baseDir
                };
                if (!alreadyInWindowsTerminal)
                {
                    // Ensure legacy conhost never gets mistaken for Windows Terminal
                    psi.EnvironmentVariables.Remove("WT_SESSION");
                }
                using (Process proc = Process.Start(psi))
                {
                    if (proc == null) return 1;
                    proc.WaitForExit();
                    return proc.ExitCode;
                }
            }
            catch (Exception ex)
            {
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine("  [ERROR] Failed to launch M.Getway: " + ex.Message);
                Console.ResetColor();
                if (isInteractiveLaunch) Console.ReadKey(true);
                return 1;
            }
        }
    }
}
