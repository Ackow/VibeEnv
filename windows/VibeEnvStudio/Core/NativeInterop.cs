using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using Microsoft.Win32.SafeHandles;

namespace VibeEnvStudio.Core
{
    public static class NativeInterop
    {
        private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
        private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
        private const int DWMWA_SYSTEMBACKDROP_TYPE = 38;
        private const int DWMSBT_MAINWINDOW = 2; // Windows 11 Mica
        private const int DWMWCP_ROUND = 2;

        private static readonly IntPtr HWND_BROADCAST = new IntPtr(0xffff);
        private const uint WM_SETTINGCHANGE = 0x001A;
        private const uint SMTO_ABORTIFHUNG = 0x0002;

        private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
        private const uint FILE_SHARE_READ = 0x00000001;
        private const uint FILE_SHARE_WRITE = 0x00000002;
        private const uint FILE_SHARE_DELETE = 0x00000004;
        private const uint OPEN_EXISTING = 3;

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessageTimeout(
            IntPtr hWnd,
            uint msg,
            UIntPtr wParam,
            string lParam,
            uint fuFlags,
            uint uTimeout,
            out UIntPtr lpdwResult);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFile(
            string lpFileName,
            uint dwDesiredAccess,
            uint dwShareMode,
            IntPtr lpSecurityAttributes,
            uint dwCreationDisposition,
            uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern uint GetFinalPathNameByHandle(
            SafeFileHandle hFile,
            StringBuilder lpszFilePath,
            uint cchFilePath,
            uint dwFlags);

        /// <summary>
        /// 解析 NTFS Junction / 符号链接指向的真实目录路径（net48 原生 Win32 实现）
        /// </summary>
        public static string ResolveRealDirectoryPath(string dirPath)
        {
            try
            {
                using var handle = CreateFile(
                    dirPath,
                    0,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    IntPtr.Zero,
                    OPEN_EXISTING,
                    FILE_FLAG_BACKUP_SEMANTICS,
                    IntPtr.Zero);

                if (!handle.IsInvalid)
                {
                    var sb = new StringBuilder(1024);
                    uint len = GetFinalPathNameByHandle(handle, sb, (uint)sb.Capacity, 0);
                    if (len > 0 && len < sb.Capacity)
                    {
                        var resolved = sb.ToString();
                        if (resolved.StartsWith(@"\\?\", StringComparison.Ordinal))
                            resolved = resolved.Substring(4);
                        return Path.GetFullPath(resolved);
                    }
                }
            }
            catch { }
            return Path.GetFullPath(dirPath);
        }

        public static void ApplyWindows11Backdrop(Window window)
        {
            try
            {
                if (Environment.OSVersion.Version.Build < 22000) return;
                var hwnd = new WindowInteropHelper(window).Handle;
                if (hwnd == IntPtr.Zero) return;

                int darkMode = 0;
                _ = DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref darkMode, sizeof(int));

                int corner = DWMWCP_ROUND;
                _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref corner, sizeof(int));

                if (Environment.OSVersion.Version.Build >= 22621)
                {
                    int mica = DWMSBT_MAINWINDOW;
                    _ = DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ref mica, sizeof(int));
                }
            }
            catch { }
        }

        public static void BroadcastEnvironmentChange()
        {
            try
            {
                _ = SendMessageTimeout(HWND_BROADCAST, WM_SETTINGCHANGE, UIntPtr.Zero, "Environment", SMTO_ABORTIFHUNG, 3000, out _);
            }
            catch { }
        }

        public static bool IsAdministrator()
        {
            try
            {
                using var identity = WindowsIdentity.GetCurrent();
                var principal = new WindowsPrincipal(identity);
                return principal.IsInRole(WindowsBuiltInRole.Administrator);
            }
            catch
            {
                return false;
            }
        }

        public static async Task RunElevatedPowerShellAsync(string scriptContent)
        {
            var tempPs1 = Path.Combine(Path.GetTempPath(), $"vibeenv-admin-{Guid.NewGuid():N}.ps1");
            var tempLog = Path.Combine(Path.GetTempPath(), $"vibeenv-admin-{Guid.NewGuid():N}.log");

            var wrapped = $$"""
                $ErrorActionPreference = 'Stop'
                try {
                {{scriptContent}}
                } catch {
                    $_ | Out-String | Set-Content -Path '{{tempLog.Replace("'", "''")}}' -Encoding UTF8
                    exit 1
                }
                """;

            File.WriteAllText(tempPs1, wrapped, new UTF8Encoding(true));
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = $"-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{tempPs1}\"",
                    UseShellExecute = true,
                    Verb = IsAdministrator() ? "" : "runas",
                    WindowStyle = ProcessWindowStyle.Hidden
                };

                using var proc = Process.Start(psi) ?? throw new InvalidOperationException("无法启动管理员提权进程");
                await Task.Run(() => proc.WaitForExit());

                if (proc.ExitCode != 0)
                {
                    var err = File.Exists(tempLog)
                        ? File.ReadAllText(tempLog, Encoding.UTF8)
                        : $"退出码 {proc.ExitCode}";
                    throw new InvalidOperationException($"管理员操作失败：{err.Trim()}");
                }
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
            {
                throw new OperationCanceledException("用户取消了管理员 UAC 授权");
            }
            finally
            {
                try { if (File.Exists(tempPs1)) File.Delete(tempPs1); } catch { }
                try { if (File.Exists(tempLog)) File.Delete(tempLog); } catch { }
            }
        }
    }
}
