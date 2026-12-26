using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using Microsoft.Win32;
using VibeEnvStudio.Models;

namespace VibeEnvStudio.Core
{
    public static class SystemProbe
    {
        public static string ManagedNodeRoot => Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "NodeVersions");

        public static string ActiveNodeLinkPath => Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "nodejs");

        public static string CurrentArchitecture()
            => RuntimeInformation.OSArchitecture == Architecture.Arm64 ? "arm64" : "x64";

        public static string WindowsVersionString()
        {
            try
            {
                using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion");
                var buildStr = key?.GetValue("CurrentBuildNumber") as string;
                if (int.TryParse(buildStr, out int build))
                {
                    var label = build >= 22000 ? "Windows 11" : "Windows 10";
                    return $"{label} (Build {build})";
                }
            }
            catch { }
            return "Windows";
        }

        /// <summary>
        /// 直接在最新系统+用户 PATH 中按顺序查找可执行文件（不依赖 cmd.exe / where，避免冷启动卡顿与中文路径编码乱码）
        /// </summary>
        private static List<string> FindExecutablesInPath(params string[] fileNames)
        {
            var found = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var freshPath = ProcessRunner.BuildFreshMachineAndUserPath();
            foreach (var rawDir in freshPath.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
            {
                var dir = rawDir.Trim().Trim('"');
                if (string.IsNullOrEmpty(dir)) continue;
                foreach (var name in fileNames)
                {
                    try
                    {
                        var candidate = Path.Combine(dir, name);
                        if (File.Exists(candidate))
                        {
                            var full = Path.GetFullPath(candidate);
                            if (seen.Add(full)) found.Add(full);
                        }
                    }
                    catch { }
                }
            }
            return found;
        }

        private static async Task<ProcessResult> ProbeExecutableVersionAsync(string exePath, string args)
        {
            var res = await ProcessRunner.RunAsync(exePath, args, timeoutMs: 15000);
            if (!res.IsSuccess || string.IsNullOrWhiteSpace(res.CombinedOutput))
            {
                // 首次冷启动可能撞上 Windows Defender 实时扫描，短暂退避后自动重试一次
                await Task.Delay(300);
                res = await ProcessRunner.RunAsync(exePath, args, timeoutMs: 15000);
            }
            return res;
        }

        public static async Task<(List<InstalledVersion> List, string? ActiveVersion, string? ActivePath)> ScanPythonInstallationsAsync()
        {
            var pathCandidates = FindExecutablesInPath("python.exe");
            string? activePath = null;
            string? activeVer = null;

            foreach (var p in pathCandidates)
            {
                if (p.IndexOf("WindowsApps", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                var vRes = await ProbeExecutableVersionAsync(p, "--version");
                var parsed = vRes.IsSuccess ? ParseVersion(vRes.CombinedOutput) : null;
                if (!string.IsNullOrEmpty(parsed))
                {
                    activePath = p;
                    activeVer = parsed;
                    break;
                }
            }

            var candidates = new List<(string Exec, string Root, InstallSourceKind Source)>();

            ScanPythonRegistry(Registry.LocalMachine, @"SOFTWARE\Python\PythonCore", InstallSourceKind.OfficialSystem, candidates);
            ScanPythonRegistry(Registry.CurrentUser, @"SOFTWARE\Python\PythonCore", InstallSourceKind.UserLocal, candidates);

            var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            var localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            ScanPythonDirectoryPattern(pf, "Python3*", InstallSourceKind.OfficialSystem, candidates);
            ScanPythonDirectoryPattern(@"C:\", "Python3*", InstallSourceKind.OfficialSystem, candidates);
            ScanPythonDirectoryPattern(Path.Combine(localApp, "Programs", "Python"), "Python3*", InstallSourceKind.UserLocal, candidates);

            if (!string.IsNullOrEmpty(activePath))
            {
                var dir = Path.GetDirectoryName(activePath!) ?? "";
                candidates.Add((activePath!, dir, InstallSourceKind.SystemOther));
            }

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var results = new List<InstalledVersion>();
            var activeFull = string.IsNullOrEmpty(activePath) ? null : Path.GetFullPath(activePath);

            foreach (var (exec, root, source) in candidates)
            {
                if (!File.Exists(exec)) continue;
                var fullExec = Path.GetFullPath(exec);
                if (!seen.Add(fullExec)) continue;

                var verRes = await ProbeExecutableVersionAsync(fullExec, "--version");
                if (!verRes.IsSuccess) continue;
                var ver = ParseVersion(verRes.CombinedOutput);
                if (string.IsNullOrEmpty(ver)) continue;

                var parts = ver!.Split('.');
                var majorMinor = parts.Length >= 2 ? $"{parts[0]}.{parts[1]}" : ver;
                var isActive = activeFull != null && string.Equals(activeFull, fullExec, StringComparison.OrdinalIgnoreCase);

                results.Add(new InstalledVersion
                {
                    Id = $"py:{fullExec}",
                    Kind = RuntimeKind.Python,
                    Version = ver,
                    MajorMinor = majorMinor,
                    ExecutablePath = fullExec,
                    BinDirectory = Path.GetDirectoryName(fullExec) ?? root,
                    RootDirectory = Path.GetFullPath(root),
                    Source = source,
                    IsGlobalActive = isActive
                });
            }

            results.Sort((a, b) =>
            {
                if (a.IsGlobalActive != b.IsGlobalActive) return a.IsGlobalActive ? -1 : 1;
                return CompareVersionsDesc(a.Version, b.Version);
            });

            return (results, activeVer, activePath);
        }

        private static void ScanPythonRegistry(RegistryKey hive, string subKeyPath, InstallSourceKind source, List<(string, string, InstallSourceKind)> output)
        {
            try
            {
                using var root = hive.OpenSubKey(subKeyPath);
                if (root == null) return;
                foreach (var verKeyName in root.GetSubKeyNames())
                {
                    using var installPathKey = root.OpenSubKey($@"{verKeyName}\InstallPath");
                    if (installPathKey == null) continue;
                    var exe = installPathKey.GetValue("ExecutablePath") as string;
                    var dir = installPathKey.GetValue("") as string;
                    if (string.IsNullOrWhiteSpace(exe) && !string.IsNullOrWhiteSpace(dir))
                        exe = Path.Combine(dir, "python.exe");
                    if (!string.IsNullOrWhiteSpace(exe) && File.Exists(exe))
                        output.Add((exe!, dir ?? Path.GetDirectoryName(exe!)!, source));
                }
            }
            catch { }
        }

        private static void ScanPythonDirectoryPattern(string baseDir, string pattern, InstallSourceKind source, List<(string, string, InstallSourceKind)> output)
        {
            if (!Directory.Exists(baseDir)) return;
            try
            {
                foreach (var dir in Directory.EnumerateDirectories(baseDir, pattern))
                {
                    var exe = Path.Combine(dir, "python.exe");
                    if (File.Exists(exe))
                        output.Add((exe, dir, source));
                }
            }
            catch { }
        }

        public static async Task<(List<InstalledVersion> List, string? ActiveVersion, string? ActivePath)> ScanNodeInstallationsAsync()
        {
            var pathCandidates = FindExecutablesInPath("node.exe");
            string? activePath = null;
            string? activeVer = null;

            foreach (var p in pathCandidates)
            {
                var vRes = await ProbeExecutableVersionAsync(p, "-v");
                var ver = vRes.StdOut.Trim();
                if (vRes.IsSuccess && ver.StartsWith("v", StringComparison.OrdinalIgnoreCase))
                {
                    activePath = p;
                    activeVer = ver;
                    break;
                }
            }

            string? activeRealDir = null;
            if (!string.IsNullOrEmpty(activePath))
            {
                var dir = Path.GetDirectoryName(activePath)!;
                activeRealDir = NativeInterop.ResolveRealDirectoryPath(dir);
            }

            var candidates = new List<(string Exec, string Root, InstallSourceKind Source)>();

            if (Directory.Exists(ManagedNodeRoot))
            {
                foreach (var dir in Directory.EnumerateDirectories(ManagedNodeRoot, "v*"))
                {
                    var exe = Path.Combine(dir, "node.exe");
                    if (File.Exists(exe))
                        candidates.Add((exe, dir, InstallSourceKind.VibeManaged));
                }
            }

            var nvmHome = Environment.GetEnvironmentVariable("NVM_HOME");
            var defaultNvm = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "nvm");
            foreach (var nvmDir in new[] { nvmHome, defaultNvm }.Where(s => !string.IsNullOrWhiteSpace(s) && Directory.Exists(s!)))
            {
                foreach (var dir in Directory.EnumerateDirectories(nvmDir!, "v*"))
                {
                    var exe = Path.Combine(dir, "node.exe");
                    if (File.Exists(exe))
                        candidates.Add((exe, dir, InstallSourceKind.Nvm));
                }
            }

            var extraDirs = new[]
            {
                ActiveNodeLinkPath,
                Environment.GetEnvironmentVariable("NVM_SYMLINK"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "nodejs"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Volta", "bin"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "scoop", "shims")
            };
            foreach (var dir in extraDirs)
            {
                if (string.IsNullOrWhiteSpace(dir)) continue;
                var exe = Path.Combine(dir!, "node.exe");
                if (File.Exists(exe))
                {
                    var resolved = NativeInterop.ResolveRealDirectoryPath(dir!);
                    var resolvedExe = Path.Combine(resolved, "node.exe");
                    candidates.Add((File.Exists(resolvedExe) ? resolvedExe : exe, resolved, InstallSourceKind.OfficialSystem));
                }
            }

            // 兼容自定义安装目录（如 D:\nodejs 等通过 PATH 命中的版本）
            if (!string.IsNullOrEmpty(activePath) && !string.IsNullOrEmpty(activeRealDir))
            {
                var resolvedExe = Path.Combine(activeRealDir!, "node.exe");
                candidates.Add((File.Exists(resolvedExe) ? resolvedExe : activePath!, activeRealDir!, InstallSourceKind.SystemOther));
            }

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var results = new List<InstalledVersion>();

            foreach (var (exec, root, source) in candidates)
            {
                if (!File.Exists(exec)) continue;
                var fullRoot = Path.GetFullPath(root);
                if (!seen.Add(fullRoot)) continue;

                var verRes = await ProbeExecutableVersionAsync(exec, "-v");
                var ver = verRes.StdOut.Trim();
                if (!verRes.IsSuccess || !ver.StartsWith("v", StringComparison.OrdinalIgnoreCase)) continue;

                var major = ver.TrimStart('v', 'V').Split('.').FirstOrDefault() ?? "";
                var isActive = activeRealDir != null && string.Equals(activeRealDir.TrimEnd('\\'), fullRoot.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

                results.Add(new InstalledVersion
                {
                    Id = $"node:{fullRoot}",
                    Kind = RuntimeKind.Node,
                    Version = ver,
                    MajorMinor = $"v{major}",
                    ExecutablePath = Path.GetFullPath(exec),
                    BinDirectory = fullRoot,
                    RootDirectory = fullRoot,
                    Source = source,
                    IsGlobalActive = isActive
                });
            }

            results.Sort((a, b) =>
            {
                if (a.IsGlobalActive != b.IsGlobalActive) return a.IsGlobalActive ? -1 : 1;
                return CompareVersionsDesc(a.Version.TrimStart('v', 'V'), b.Version.TrimStart('v', 'V'));
            });

            return (results, activeVer, activePath);
        }

        public static async Task<SoftwareStatus> DetectTraeCNAsync()
        {
            var localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);

            var roots = new List<string>
            {
                Path.Combine(localApp, "Programs", "Trae CN"),
                Path.Combine(pf, "Trae CN")
            };

            // 补充扫描 Windows 卸载注册表，兼容自定义安装路径
            foreach (var (hive, sub) in new[]
            {
                (Registry.CurrentUser, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
                (Registry.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
                (Registry.LocalMachine, @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall")
            })
            {
                try
                {
                    using var root = hive.OpenSubKey(sub);
                    if (root == null) continue;
                    foreach (var name in root.GetSubKeyNames())
                    {
                        using var item = root.OpenSubKey(name);
                        var display = item?.GetValue("DisplayName") as string ?? "";
                        if (display.IndexOf("Trae CN", StringComparison.OrdinalIgnoreCase) < 0 &&
                            display.IndexOf("TRAE CN", StringComparison.OrdinalIgnoreCase) < 0) continue;
                        var loc = (item?.GetValue("InstallLocation") as string ?? "").Trim().Trim('"');
                        if (!string.IsNullOrEmpty(loc) && Directory.Exists(loc) && !roots.Contains(loc, StringComparer.OrdinalIgnoreCase))
                            roots.Add(loc);
                    }
                }
                catch { }
            }

            string? exePath = null;
            string? cliPath = null;

            foreach (var root in roots)
            {
                var exe = Path.Combine(root, "Trae CN.exe");
                var cli = Path.Combine(root, "bin", "trae-cn.cmd");
                if (!File.Exists(cli)) cli = Path.Combine(root, "bin", "trae.cmd");
                if (File.Exists(exe) || File.Exists(cli))
                {
                    exePath = File.Exists(exe) ? exe : null;
                    cliPath = File.Exists(cli) ? cli : null;
                    break;
                }
            }

            if (cliPath == null)
            {
                var where = await ProcessRunner.RunCmdAsync("where trae-cn.cmd");
                if (where.IsSuccess)
                {
                    foreach (var raw in where.StdOut.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        var line = raw.Trim();
                        if (string.IsNullOrEmpty(line) || !File.Exists(line)) continue;
                        cliPath = line;
                        var binDir = Path.GetDirectoryName(line);
                        var parentDir = binDir != null ? Path.GetDirectoryName(binDir) : null;
                        if (parentDir != null && File.Exists(Path.Combine(parentDir, "Trae CN.exe")))
                            exePath = Path.Combine(parentDir, "Trae CN.exe");
                        break;
                    }
                }
            }

            string version = "未安装";
            if (exePath != null)
            {
                try
                {
                    var vi = FileVersionInfo.GetVersionInfo(exePath);
                    version = vi.ProductVersion?.Split('+').FirstOrDefault() ?? vi.FileVersion ?? "已安装";
                }
                catch { version = "已安装"; }
            }
            else if (cliPath != null)
            {
                var res = await ProcessRunner.RunCmdAsync($"\"{cliPath}\" --version", timeoutMs: 10000);
                version = res.StdOut.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries).LastOrDefault()?.Trim() ?? "已安装";
            }

            bool installed = exePath != null || cliPath != null;
            return new SoftwareStatus
            {
                Id = "trae",
                Name = "Trae CN",
                Installed = installed,
                Version = version,
                Path = exePath ?? "",
                CliPath = cliPath ?? "",
                Detail = "官方国内节点 (trae.cn)"
            };
        }

        public static async Task<List<ExtensionStatus>> ScanTraeExtensionsAsync(string? cliPath, List<TraeExtensionSpec> specs)
        {
            if (string.IsNullOrWhiteSpace(cliPath) || !File.Exists(cliPath))
                return specs.Select(s => new ExtensionStatus { Spec = s, Installed = false }).ToList();

            var extDirs = new List<string>();
            var binDir = Path.GetDirectoryName(cliPath);
            var traeRoot = binDir != null ? Path.GetDirectoryName(binDir) : null;
            if (!string.IsNullOrEmpty(traeRoot))
            {
                var portableExt = Path.Combine(traeRoot!, "data", "extensions");
                if (Directory.Exists(portableExt)) extDirs.Add(portableExt);
            }
            var defaultExt = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".trae-cn", "extensions");
            if (Directory.Exists(defaultExt)) extDirs.Add(defaultExt);

            var diskVerified = ScanExtensionsOnDisk(extDirs);

            var cliMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var res = await ProcessRunner.RunCmdAsync($"\"{cliPath}\" --list-extensions --show-versions", timeoutMs: 20000);
            if (res.IsSuccess)
            {
                foreach (var line in res.StdOut.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries))
                {
                    var trimmed = line.Trim();
                    var m = Regex.Match(trimmed, @"^([A-Za-z0-9\-]+\.[A-Za-z0-9\-]+)(?:@(.+))?$");
                    if (m.Success)
                        cliMap[m.Groups[1].Value] = m.Groups[2].Success ? m.Groups[2].Value.Trim() : "已安装";
                }
            }

            return specs.Select(s =>
            {
                bool onDisk = diskVerified.TryGetValue(s.id, out var diskVer);
                bool inCli = cliMap.TryGetValue(s.id, out var cliVer);
                bool isInstalled = (onDisk || inCli) && (cliMap.Count == 0 || inCli);
                return new ExtensionStatus
                {
                    Spec = s,
                    Installed = isInstalled,
                    InstalledVersion = isInstalled ? (cliVer ?? diskVer) : null
                };
            }).ToList();
        }

        private static Dictionary<string, string> ScanExtensionsOnDisk(List<string> extDirs)
        {
            var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var json = new System.Web.Script.Serialization.JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };

            foreach (var dir in extDirs)
            {
                if (!Directory.Exists(dir)) continue;

                // 读取 .obsolete 排除已卸载待重启清理的残留目录
                var obsoleteSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var obsoleteFile = Path.Combine(dir, ".obsolete");
                if (File.Exists(obsoleteFile))
                {
                    try
                    {
                        var obsMap = json.Deserialize<Dictionary<string, object>>(File.ReadAllText(obsoleteFile));
                        if (obsMap != null)
                        {
                            foreach (var kv in obsMap)
                            {
                                if (kv.Value is bool b && b) obsoleteSet.Add(kv.Key);
                            }
                        }
                    }
                    catch { }
                }

                // 优先读取 extensions.json 中已注册且物理目录完整的插件
                var regFile = Path.Combine(dir, "extensions.json");
                if (File.Exists(regFile))
                {
                    try
                    {
                        var list = json.Deserialize<List<Dictionary<string, object>>>(File.ReadAllText(regFile));
                        if (list != null)
                        {
                            foreach (var item in list)
                            {
                                var rel = item.TryGetValue("relativeLocation", out var rl) ? rl as string : null;
                                if (string.IsNullOrEmpty(rel) || obsoleteSet.Contains(rel!)) continue;
                                var pkgPath = Path.Combine(dir, rel!, "package.json");
                                if (!File.Exists(pkgPath)) continue;

                                if (item.TryGetValue("identifier", out var idObj) &&
                                    idObj is Dictionary<string, object> idDict &&
                                    idDict.TryGetValue("id", out var idVal) &&
                                    idVal is string extId &&
                                    !string.IsNullOrEmpty(extId))
                                {
                                    var ver = item.TryGetValue("version", out var vObj) ? vObj as string : null;
                                    result[extId] = ver ?? "已安装";
                                }
                            }
                        }
                    }
                    catch { }
                }

                // 补充扫描直接解压在 extensions 目录下且带合法 package.json 的目录（同样跳过 .obsolete）
                try
                {
                    foreach (var sub in Directory.EnumerateDirectories(dir))
                    {
                        var folderName = Path.GetFileName(sub);
                        if (string.IsNullOrEmpty(folderName) || folderName.StartsWith(".") || obsoleteSet.Contains(folderName))
                            continue;
                        var pkgPath = Path.Combine(sub, "package.json");
                        if (!File.Exists(pkgPath)) continue;
                        try
                        {
                            var pkg = json.Deserialize<Dictionary<string, object>>(File.ReadAllText(pkgPath));
                            if (pkg != null &&
                                pkg.TryGetValue("publisher", out var pubObj) && pubObj is string pub &&
                                pkg.TryGetValue("name", out var nameObj) && nameObj is string name &&
                                !string.IsNullOrEmpty(pub) && !string.IsNullOrEmpty(name))
                            {
                                var fullId = $"{pub}.{name}";
                                if (!result.ContainsKey(fullId))
                                {
                                    var ver = pkg.TryGetValue("version", out var vObj) ? vObj as string : null;
                                    result[fullId] = ver ?? "已安装";
                                }
                            }
                        }
                        catch { }
                    }
                }
                catch { }
            }

            return result;
        }

        public static async Task<SoftwareStatus> DetectGitAsync()
        {
            var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            var defaultGit = Path.Combine(pf, "Git", "cmd", "git.exe");

            string? gitExe = File.Exists(defaultGit) ? defaultGit : null;
            if (gitExe == null)
            {
                var where = await ProcessRunner.RunCmdAsync("where git");
                var first = where.StdOut.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim();
                if (!string.IsNullOrEmpty(first) && File.Exists(first))
                    gitExe = first;
            }

            if (gitExe != null)
            {
                var verRes = await ProcessRunner.RunAsync(gitExe, "--version", timeoutMs: 8000);
                var ver = ParseVersion(verRes.CombinedOutput) ?? "已安装";
                return new SoftwareStatus
                {
                    Id = "git",
                    Name = "Git",
                    Installed = true,
                    Version = ver,
                    Path = gitExe,
                    Detail = "淘宝国内镜像"
                };
            }

            return new SoftwareStatus
            {
                Id = "git",
                Name = "Git",
                Installed = false,
                Version = "未安装",
                Detail = "淘宝国内镜像"
            };
        }

        public static (bool Ok, string? Warning) CheckGlobalPathPriority(string? activePythonPath)
        {
            if (string.IsNullOrEmpty(activePythonPath))
                return (true, null);

            var pyDir = (Path.GetDirectoryName(activePythonPath) ?? "").TrimEnd('\\');
            var freshPath = ProcessRunner.BuildFreshMachineAndUserPath();
            var entries = freshPath.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries)
                .Select(e => e.Trim().TrimEnd('\\')).ToList();

            int winAppsIdx = entries.FindIndex(e => e.IndexOf("WindowsApps", StringComparison.OrdinalIgnoreCase) >= 0);
            int pyIdx = entries.FindIndex(e => string.Equals(e, pyDir, StringComparison.OrdinalIgnoreCase));

            if (pyIdx < 0)
                return (false, "当前 Python 目录尚未写入全机 PATH，建议点击「修复 PATH」");

            if (winAppsIdx >= 0 && winAppsIdx < pyIdx)
                return (false, "Microsoft Store 的 WindowsApps 排在 Python 之前，输入 python 可能弹出应用商店，请点击「修复 PATH」");

            return (true, null);
        }

        public static string? ParseVersion(string text)
        {
            var m = Regex.Match(text, @"(\d+\.\d+\.\d+)");
            if (m.Success) return m.Groups[1].Value;
            var m2 = Regex.Match(text, @"(\d+\.\d+)");
            return m2.Success ? m2.Groups[1].Value : null;
        }

        private static int CompareVersionsDesc(string a, string b)
        {
            if (Version.TryParse(a, out var va) && Version.TryParse(b, out var vb))
                return vb.CompareTo(va);
            return string.Compare(b, a, StringComparison.OrdinalIgnoreCase);
        }
    }
}
