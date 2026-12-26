using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace VibeEnvStudio.Core
{
    public sealed class ProcessResult
    {
        public int ExitCode { get; }
        public string StdOut { get; }
        public string StdErr { get; }

        public ProcessResult(int exitCode, string stdOut, string stdErr)
        {
            ExitCode = exitCode;
            StdOut = stdOut;
            StdErr = stdErr;
        }

        public bool IsSuccess => ExitCode == 0;
        public string CombinedOutput => string.Join("\n",
            new[] { StdOut.Trim(), StdErr.Trim() }.Where(s => !string.IsNullOrEmpty(s)));
    }

    public static class ProcessRunner
    {
        public static string BuildFreshMachineAndUserPath()
        {
            var parts = new List<string>();
            try
            {
                using var machineKey = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Session Manager\Environment");
                var machinePath = machineKey?.GetValue("Path", "", RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
                if (!string.IsNullOrWhiteSpace(machinePath))
                    parts.AddRange(Environment.ExpandEnvironmentVariables(machinePath).Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries));
            }
            catch { }

            try
            {
                using var userKey = Registry.CurrentUser.OpenSubKey("Environment");
                var userPath = userKey?.GetValue("Path", "", RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
                if (!string.IsNullOrWhiteSpace(userPath))
                    parts.AddRange(Environment.ExpandEnvironmentVariables(userPath).Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries));
            }
            catch { }

            var fallback = Environment.GetEnvironmentVariable("PATH") ?? "";
            parts.AddRange(fallback.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries));

            var dedup = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var p in parts)
            {
                var trimmed = p.Trim().TrimEnd('\\');
                if (!string.IsNullOrEmpty(trimmed) && seen.Add(trimmed))
                    dedup.Add(trimmed);
            }
            return string.Join(";", dedup);
        }

        /// <summary>
        /// 将注册表最新全机 PATH 同步回当前 APP 进程，确保后续从 APP 启动的终端和 VS Code 立即生效。
        /// </summary>
        public static void RefreshCurrentProcessPath()
        {
            try
            {
                Environment.SetEnvironmentVariable("PATH", BuildFreshMachineAndUserPath(), EnvironmentVariableTarget.Process);
            }
            catch { }
        }

        public static Task<ProcessResult> RunAsync(
            string fileName,
            string arguments = "",
            string? workingDirectory = null,
            int timeoutMs = 120_000)
        {
            return Task.Run(() =>
            {
                var psi = new ProcessStartInfo
                {
                    FileName = fileName,
                    Arguments = arguments,
                    RedirectStandardInput = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };

                if (!string.IsNullOrWhiteSpace(workingDirectory))
                    psi.WorkingDirectory = workingDirectory;

                psi.EnvironmentVariables["PATH"] = BuildFreshMachineAndUserPath();
                psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8";

                using var proc = new Process { StartInfo = psi };
                try
                {
                    proc.Start();
                    try { proc.StandardInput.Close(); } catch { }
                }
                catch (Exception ex)
                {
                    return new ProcessResult(-1, "", ex.Message);
                }

                var outTask = proc.StandardOutput.ReadToEndAsync();
                var errTask = proc.StandardError.ReadToEndAsync();

                if (!proc.WaitForExit(timeoutMs))
                {
                    try { proc.Kill(); } catch { }
                    return new ProcessResult(-2, "", "命令执行超时");
                }

                // 防止子进程后台派生孙进程占用管道句柄导致无限等待
                Task.WaitAll(new Task[] { outTask, errTask }, 3000);
                var stdOut = outTask.IsCompleted ? outTask.Result : "";
                var stdErr = errTask.IsCompleted ? errTask.Result : "";
                return new ProcessResult(proc.ExitCode, stdOut, stdErr);
            });
        }

        public static Task<ProcessResult> RunCmdAsync(string command, string? workingDirectory = null, int timeoutMs = 120_000)
            => RunAsync("cmd.exe", $"/d /s /c \"{command}\"", workingDirectory, timeoutMs);
    }
}
