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

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int nStdHandle);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);

        private static void ConfigureConsole()
        {
            try
            {
                Console.Title = "M.Getway v3.0.1  //  Modular Split-Tunnel Engine";
                Console.OutputEncoding = new UTF8Encoding(false);
                Console.InputEncoding = new UTF8Encoding(false);

                IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
                uint mode;
                if (GetConsoleMode(hOut, out mode))
                {
                    SetConsoleMode(hOut, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
                }

                // Set comfortable spacious default size when launched in classic conhost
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
            ConfigureConsole();

            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string scriptPath = Path.Combine(baseDir, "M.Getway.ps1");

            if (!File.Exists(scriptPath))
            {
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine();
                Console.WriteLine("  [ERROR] M.Getway.ps1 not found next to M.Getway.exe!");
                Console.WriteLine("  Expected path: " + scriptPath);
                Console.ResetColor();
                Console.WriteLine();
                Console.Write("  Press any key to exit...");
                Console.ReadKey(true);
                return 1;
            }

            var sb = new StringBuilder();
            sb.Append("-NoLogo -NoProfile -ExecutionPolicy Bypass -File ");
            sb.Append(QuoteArg(scriptPath));

            foreach (string arg in args)
            {
                sb.Append(' ');
                sb.Append(QuoteArg(arg));
            }

            // Prefer pwsh if installed, otherwise use built-in Windows PowerShell
            string psExe = "powershell.exe";
            var psi = new ProcessStartInfo
            {
                FileName = psExe,
                Arguments = sb.ToString(),
                UseShellExecute = false,
                WorkingDirectory = baseDir
            };

            try
            {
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
                Console.ReadKey(true);
                return 1;
            }
        }
    }
}
