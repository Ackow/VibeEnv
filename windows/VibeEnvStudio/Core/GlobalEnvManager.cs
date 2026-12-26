using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using VibeEnvStudio.Models;

namespace VibeEnvStudio.Core
{
    public sealed class GlobalEnvManager
    {
        public static GlobalEnvManager Shared { get; } = new GlobalEnvManager();
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };
        private GlobalEnvManager() { }

        private List<InstallerMirror> OrderedMirrors()
        {
            var active = MirrorManager.Shared.ActiveInstallerMirror;
            var rest = MirrorManager.Shared.Config.installerMirrors.Where(m => m.id != active.id);
            return new[] { active }.Concat(rest).ToList();
        }

        // MARK: - 拉取远程国内镜像版本列表

        public async Task<List<RemoteVersionItem>> FetchRemotePythonVersionsAsync(List<InstalledVersion> installed)
        {
            var mirrors = OrderedMirrors();
            var primary = mirrors[0];
            var backups = mirrors.Skip(1).ToList();
            var archSuffix = SystemProbe.CurrentArchitecture() == "arm64" ? "arm64" : "amd64";
            var installedSet = new HashSet<string>(installed.Select(x => x.Version), StringComparer.OrdinalIgnoreCase);

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var items = new List<RemoteVersionItem>();

            foreach (var curated in MirrorManager.Shared.Config.curatedPythonVersions)
            {
                seen.Add(curated.version);
                var fileName = $"python-{curated.version}-{archSuffix}.exe";
                items.Add(new RemoteVersionItem
                {
                    Id = $"py:{curated.version}",
                    Kind = RuntimeKind.Python,
                    Version = curated.version,
                    Tag = curated.tag,
                    FileName = fileName,
                    DownloadUrl = $"{primary.pythonBaseUrl}/{curated.version}/{fileName}",
                    FallbackUrls = backups.Select(b => $"{b.pythonBaseUrl}/{curated.version}/{fileName}").ToList(),
                    IsInstalled = installedSet.Contains(curated.version)
                });
            }

            try
            {
                var jsonText = await DownloadEngine.Shared.Http.GetStringAsync("https://registry.npmmirror.com/-/binary/python/");
                var arr = _json.Deserialize<List<Dictionary<string, object>>>(jsonText);
                if (arr != null)
                {
                    var versions = new List<string>();
                    foreach (var el in arr)
                    {
                        if (el.TryGetValue("name", out var raw) && raw is string s)
                        {
                            var name = s.TrimEnd('/');
                            if (Regex.IsMatch(name, @"^3\.(10|11|12|13|14)\.\d+$"))
                                versions.Add(name);
                        }
                    }

                    versions.Sort((a, b) => Version.TryParse(a, out var va) && Version.TryParse(b, out var vb)
                        ? vb.CompareTo(va)
                        : string.Compare(b, a, StringComparison.Ordinal));

                    var perMinor = new Dictionary<string, int>();
                    foreach (var ver in versions)
                    {
                        if (!seen.Add(ver)) continue;
                        var minor = string.Join(".", ver.Split('.').Take(2));
                        perMinor.TryGetValue(minor, out var cnt);
                        if (cnt >= 2) continue;
                        perMinor[minor] = cnt + 1;

                        var fileName = $"python-{ver}-{archSuffix}.exe";
                        items.Add(new RemoteVersionItem
                        {
                            Id = $"py:{ver}",
                            Kind = RuntimeKind.Python,
                            Version = ver,
                            Tag = null,
                            FileName = fileName,
                            DownloadUrl = $"{primary.pythonBaseUrl}/{ver}/{fileName}",
                            FallbackUrls = backups.Select(b => $"{b.pythonBaseUrl}/{ver}/{fileName}").ToList(),
                            IsInstalled = installedSet.Contains(ver)
                        });
                    }
                }
            }
            catch { }

            return items;
        }

        public async Task<List<RemoteVersionItem>> FetchRemoteNodeVersionsAsync(List<InstalledVersion> installed)
        {
            var mirrors = OrderedMirrors();
            var primary = mirrors[0];
            var backups = mirrors.Skip(1).ToList();
            var arch = SystemProbe.CurrentArchitecture();
            var installedSet = new HashSet<string>(installed.Select(x => x.Version), StringComparer.OrdinalIgnoreCase);

            foreach (var mirror in mirrors)
            {
                try
                {
                    var jsonText = await DownloadEngine.Shared.Http.GetStringAsync($"{mirror.nodeBaseUrl}/index.json");
                    var arr = _json.Deserialize<List<Dictionary<string, object>>>(jsonText);
                    if (arr == null) continue;

                    var perMajor = new Dictionary<int, int>();
                    var items = new List<RemoteVersionItem>();

                    foreach (var el in arr)
                    {
                        if (!el.TryGetValue("version", out var vObj) || !(vObj is string ver))
                            continue;
                        // 严格过滤 alpha / beta / rc / nightly 预览版，只保留正式稳定版
                        if (!Regex.IsMatch(ver, @"^v\d+\.\d+\.\d+$"))
                            continue;
                        if (!int.TryParse(ver.Substring(1).Split('.')[0], out var major) || major < 18)
                            continue;

                        perMajor.TryGetValue(major, out var cnt);
                        if (cnt >= 3) continue;
                        perMajor[major] = cnt + 1;

                        string? ltsLabel = null;
                        if (el.TryGetValue("lts", out var ltsObj) && ltsObj is string ltsName && !string.IsNullOrEmpty(ltsName))
                            ltsLabel = $"LTS ({ltsName})";
                        if (major == 22 && perMajor[major] == 1)
                            ltsLabel = "LTS 推荐";

                        var fileName = $"node-{ver}-win-{arch}.zip";
                        items.Add(new RemoteVersionItem
                        {
                            Id = $"node:{ver}",
                            Kind = RuntimeKind.Node,
                            Version = ver,
                            Tag = ltsLabel,
                            FileName = fileName,
                            DownloadUrl = $"{primary.nodeBaseUrl}/{ver}/{fileName}",
                            FallbackUrls = backups.Select(b => $"{b.nodeBaseUrl}/{ver}/{fileName}").ToList(),
                            IsInstalled = installedSet.Contains(ver)
                        });
                        if (items.Count >= 16) break;
                    }

                    // 把 LTS 推荐排在最前，避免默认点中非 LTS 新版
                    items.Sort((a, b) =>
                    {
                        int scoreA = a.Tag == "LTS 推荐" ? 0 : (a.Tag != null && a.Tag.StartsWith("LTS") ? 1 : 2);
                        int scoreB = b.Tag == "LTS 推荐" ? 0 : (b.Tag != null && b.Tag.StartsWith("LTS") ? 1 : 2);
                        return scoreA.CompareTo(scoreB);
                    });

                    if (items.Count > 0) return items;
                }
                catch { }
            }

            return MirrorManager.Shared.Config.curatedNodeVersions.Select(c =>
            {
                var fileName = $"node-{c.version}-win-{arch}.zip";
                return new RemoteVersionItem
                {
                    Id = $"node:{c.version}",
                    Kind = RuntimeKind.Node,
                    Version = c.version,
                    Tag = c.tag,
                    FileName = fileName,
                    DownloadUrl = $"{primary.nodeBaseUrl}/{c.version}/{fileName}",
                    FallbackUrls = backups.Select(b => $"{b.nodeBaseUrl}/{c.version}/{fileName}").ToList(),
                    IsInstalled = installedSet.Contains(c.version)
                };
            }).ToList();
        }

        // MARK: - 全机安装与切换 Python

        public async Task InstallPythonAsync(
            RemoteVersionItem item,
            bool setAsGlobalDefault,
            Action<string, double?, string?> onStatus)
        {
            onStatus($"正在下载 Python {item.Version}...", 0.0, null);
            var urls = new[] { item.DownloadUrl }.Concat(item.FallbackUrls).ToList();
            var exePath = await DownloadEngine.Shared.DownloadAsync(urls, item.FileName, onProgress: (rec, total, speed) =>
            {
                double? frac = total > 0 ? Math.Min((double)rec / total, 1.0) : (double?)null;
                string? sp = speed > 0 ? $"{DownloadEngine.FormatBytes((long)speed)}/s" : null;
                string detail = total > 0
                    ? $"下载 Python {item.Version}: {DownloadEngine.FormatBytes(rec)} / {DownloadEngine.FormatBytes(total)}"
                    : $"下载 Python {item.Version}: {DownloadEngine.FormatBytes(rec)}";
                onStatus(detail, frac, sp);
            });

            onStatus($"正在全机静默安装 Python {item.Version}（需管理员 UAC 授权）...", null, null);

            var parts = item.Version.Split('.');
            var majorMinorNoDot = parts.Length >= 2 ? $"{parts[0]}{parts[1]}" : "312";
            var majorMinorDot = parts.Length >= 2 ? $"{parts[0]}.{parts[1]}" : "3.12";
            var targetDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), $"Python{majorMinorNoDot}");
            var exeEsc = exePath.Replace("'", "''");
            var targetEsc = targetDir.Replace("'", "''");
            var logPath = Path.Combine(Path.GetTempPath(), $"python-install-{item.Version}.log").Replace("'", "''");

            // 注意：TargetDir 含空格（Program Files），必须作为带双引号的单个参数传给 Wix Burn 安装器
            var ps = $$"""
                $targetDir = '{{targetEsc}}'
                $argLine = "/quiet InstallAllUsers=1 `"TargetDir=$targetDir`" PrependPath=0 Include_launcher=1 Include_test=0 /log `"{{logPath}}`""
                $p = Start-Process -FilePath '{{exeEsc}}' -ArgumentList $argLine -Wait -PassThru
                if ($p.ExitCode -ne 0) { throw "Python 安装器退出码 $($p.ExitCode)" }

                # 安装后实际核验 python.exe 落地位置（若安装器写入了其他标准路径则自动识别，绝不误报成功）
                $actualDir = $null
                if (Test-Path (Join-Path $targetDir 'python.exe')) {
                    $actualDir = $targetDir
                } else {
                    foreach ($hive in @('HKLM:\SOFTWARE\Python\PythonCore\{{majorMinorDot}}\InstallPath', 'HKCU:\SOFTWARE\Python\PythonCore\{{majorMinorDot}}\InstallPath')) {
                        $regDir = (Get-ItemProperty -Path $hive -ErrorAction SilentlyContinue).'(default)'
                        if ($regDir -and (Test-Path (Join-Path $regDir 'python.exe'))) {
                            $actualDir = $regDir.TrimEnd('\')
                            break
                        }
                    }
                }
                if (-not $actualDir) {
                    throw "安装程序已退出，但未在磁盘检测到 python.exe（请检查杀毒拦截或安装日志 {{logPath}}）"
                }

                if ('{{(setAsGlobalDefault ? "1" : "0")}}' -eq '1') {
                    # 补齐 python3.exe，防止 Windows 下输入 python3 被 Microsoft Store 占位符拦截
                    $pyExe = Join-Path $actualDir 'python.exe'
                    $py3Exe = Join-Path $actualDir 'python3.exe'
                    if ((Test-Path $pyExe) -and (-not (Test-Path $py3Exe))) {
                        Copy-Item -Force $pyExe $py3Exe -ErrorAction SilentlyContinue
                    }

                    $scriptsDir = Join-Path $actualDir 'Scripts'
                    $envRegPath = 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
                    $regKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
                    $rawPath = $regKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    $entries = @()
                    if ($rawPath) { $entries = $rawPath -split ';' | Where-Object { $_ -and $_.Trim() -ne '' } }
                    $filtered = $entries | Where-Object {
                        $ep = $_.Trim().TrimEnd('\')
                        -not ($ep -ieq $actualDir -or $ep -ieq $scriptsDir -or ($ep -match 'Python3\d+($|\\Scripts$)'))
                    }
                    $newPath = (@($actualDir, $scriptsDir) + $filtered) -join ';'
                    $regKey.SetValue('Path', $newPath, [Microsoft.Win32.RegistryValueKind]::ExpandString)
                    $regKey.SetValue('PY_PYTHON', '{{majorMinorDot}}', [Microsoft.Win32.RegistryValueKind]::String)
                    $regKey.Close()
                }
                """;

            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
            MirrorManager.Shared.ApplyPipMirror(MirrorManager.Shared.ActivePipMirror);
        }

        public async Task SetGlobalPythonAsync(InstalledVersion target)
        {
            var ps = BuildSwitchPythonPathScript(target.BinDirectory, target.MajorMinor);
            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
            MirrorManager.Shared.ApplyPipMirror(MirrorManager.Shared.ActivePipMirror);
        }

        public async Task RepairGlobalPathAsync(string? activePythonPath)
        {
            if (string.IsNullOrEmpty(activePythonPath)) return;
            var dir = Path.GetDirectoryName(activePythonPath)!;
            var verRes = await ProcessRunner.RunAsync(activePythonPath!, "--version", timeoutMs: 8000);
            var ver = SystemProbe.ParseVersion(verRes.CombinedOutput) ?? "3.12";
            var parts = ver.Split('.');
            var majorMinor = parts.Length >= 2 ? $"{parts[0]}.{parts[1]}" : "3.12";

            var ps = BuildSwitchPythonPathScript(dir, majorMinor);
            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
        }

        private static string BuildSwitchPythonPathScript(string pythonDir, string majorMinor)
        {
            var dirEsc = pythonDir.TrimEnd('\\').Replace("'", "''");
            var scriptsEsc = Path.Combine(pythonDir.TrimEnd('\\'), "Scripts").Replace("'", "''");
            return $$"""
                $pyDir = '{{dirEsc}}'
                $scriptsDir = '{{scriptsEsc}}'
                $pyExe = Join-Path $pyDir 'python.exe'
                $py3Exe = Join-Path $pyDir 'python3.exe'
                if ((Test-Path $pyExe) -and (-not (Test-Path $py3Exe))) {
                    Copy-Item -Force $pyExe $py3Exe -ErrorAction SilentlyContinue
                }

                $regKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
                $rawPath = $regKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $entries = @()
                if ($rawPath) { $entries = $rawPath -split ';' | Where-Object { $_ -and $_.Trim() -ne '' } }
                $filtered = $entries | Where-Object {
                    $p = $_.Trim().TrimEnd('\')
                    -not ($p -ieq $pyDir -or $p -ieq $scriptsDir -or ($p -match 'Python3\d+($|\\Scripts$)'))
                }
                $newPath = (@($pyDir, $scriptsDir) + $filtered) -join ';'
                $regKey.SetValue('Path', $newPath, [Microsoft.Win32.RegistryValueKind]::ExpandString)
                $regKey.SetValue('PY_PYTHON', '{{majorMinor}}', [Microsoft.Win32.RegistryValueKind]::String)
                $regKey.Close()
                """;
        }

        // MARK: - 全机安装、切换与卸载 Node.js

        public async Task InstallNodeAsync(
            RemoteVersionItem item,
            bool setAsGlobalDefault,
            Action<string, double?, string?> onStatus)
        {
            onStatus($"正在从国内镜像下载 Node.js {item.Version}...", 0.0, null);
            var urls = new[] { item.DownloadUrl }.Concat(item.FallbackUrls).ToList();
            var zipPath = await DownloadEngine.Shared.DownloadAsync(urls, item.FileName, onProgress: (rec, total, speed) =>
            {
                double? frac = total > 0 ? Math.Min((double)rec / total, 1.0) : (double?)null;
                string? sp = speed > 0 ? $"{DownloadEngine.FormatBytes((long)speed)}/s" : null;
                string detail = total > 0
                    ? $"下载 Node.js {item.Version}: {DownloadEngine.FormatBytes(rec)} / {DownloadEngine.FormatBytes(total)}"
                    : $"下载 Node.js {item.Version}: {DownloadEngine.FormatBytes(rec)}";
                onStatus(detail, frac, sp);
            });

            onStatus($"正在解压并部署 Node.js {item.Version} 到全机目录...", null, null);
            var stageDir = Path.Combine(Path.GetTempPath(), $"vibeenv-node-{Guid.NewGuid():N}");
            Directory.CreateDirectory(stageDir);
            try
            {
                await Task.Run(() => ZipFile.ExtractToDirectory(zipPath, stageDir));
                var innerDir = Directory.EnumerateDirectories(stageDir).FirstOrDefault() ?? stageDir;
                var targetDir = Path.Combine(SystemProbe.ManagedNodeRoot, item.Version);

                var switchPart = setAsGlobalDefault ? BuildSwitchNodeScript(targetDir) : "";
                var ps = $$"""
                    New-Item -ItemType Directory -Force -Path '{{SystemProbe.ManagedNodeRoot.Replace("'", "''")}}' | Out-Null
                    if (Test-Path '{{targetDir.Replace("'", "''")}}') { Remove-Item -Recurse -Force '{{targetDir.Replace("'", "''")}}' }
                    Copy-Item -Recurse -Force '{{innerDir.Replace("'", "''")}}' '{{targetDir.Replace("'", "''")}}'
                    {{switchPart}}
                    """;
                await NativeInterop.RunElevatedPowerShellAsync(ps);
                NativeInterop.BroadcastEnvironmentChange();
                ProcessRunner.RefreshCurrentProcessPath();
                MirrorManager.Shared.ApplyNpmMirror(MirrorManager.Shared.ActiveNpmMirror);
            }
            finally
            {
                try { Directory.Delete(stageDir, true); } catch { }
            }
        }

        public async Task SetGlobalNodeAsync(InstalledVersion target)
        {
            var ps = BuildSwitchNodeScript(target.RootDirectory);
            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
            MirrorManager.Shared.ApplyNpmMirror(MirrorManager.Shared.ActiveNpmMirror);
        }

        public async Task UninstallPythonAsync(InstalledVersion target)
        {
            var pyDir = target.BinDirectory.TrimEnd('\\').Replace("'", "''");
            var scriptsDir = Path.Combine(target.BinDirectory.TrimEnd('\\'), "Scripts").Replace("'", "''");
            var verEsc = target.Version.Replace("'", "''");

            var ps = $$"""
                $ver = '{{verEsc}}'
                $pyDir = '{{pyDir}}'
                $scriptsDir = '{{scriptsDir}}'

                # 1. 优先查官方 Python Uninstall 注册表（含 Package Cache 安装器）执行正规静默卸载
                $regRoots = @(
                    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
                    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
                )
                $found = $false
                foreach ($root in $regRoots) {
                    Get-ItemProperty $root -ErrorAction SilentlyContinue | Where-Object {
                        $_.DisplayName -like "Python $ver*"
                    } | ForEach-Object {
                        $bundle = $_.BundleCachePath
                        if ($bundle -and (Test-Path $bundle)) {
                            $p = Start-Process -FilePath $bundle -ArgumentList '/uninstall','/quiet' -Wait -PassThru
                            $found = $true
                        } elseif ($_.QuietUninstallString) {
                            cmd /c "$($_.QuietUninstallString)" | Out-Null
                            $found = $true
                        }
                    }
                }

                # 2. 若仍残留或为绿色版目录，直接安全移除该目录
                if (-not $found -and (Test-Path $pyDir)) {
                    Remove-Item -Recurse -Force $pyDir -ErrorAction SilentlyContinue
                }

                # 3. 清理全机与用户 PATH 中的该 Python 路径
                foreach ($scope in @('Machine', 'User')) {
                    $cur = [Environment]::GetEnvironmentVariable('Path', $scope)
                    if ($cur) {
                        $kept = ($cur -split ';') | Where-Object {
                            $p = $_.Trim().TrimEnd('\')
                            $p -ne '' -and -not ($p -ieq $pyDir -or $p -ieq $scriptsDir)
                        }
                        [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), $scope)
                    }
                }
                """;

            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
        }

        public async Task UninstallNodeAsync(InstalledVersion target)
        {
            var rootEsc = target.RootDirectory.TrimEnd('\\').Replace("'", "''");
            var linkEsc = SystemProbe.ActiveNodeLinkPath.Replace("'", "''");

            if (target.Source == InstallSourceKind.Nvm)
            {
                if (Directory.Exists(target.RootDirectory))
                    Directory.Delete(target.RootDirectory, true);
                return;
            }

            var ps = $$"""
                $targetDir = '{{rootEsc}}'
                $link = '{{linkEsc}}'

                # 若当前全局 nodejs 联接指向该版本，先清理悬空联接
                if (Test-Path $link) {
                    $item = Get-Item $link -Force
                    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                        $resolved = (cmd /c "for %I in (""$link"") do @echo %~fI") 2>$null
                        cmd /c rmdir "$link" | Out-Null
                    }
                }

                if ('{{target.Source}}' -eq 'OfficialSystem') {
                    $regRoots = @(
                        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
                    )
                    foreach ($root in $regRoots) {
                        Get-ItemProperty $root -ErrorAction SilentlyContinue | Where-Object {
                            $_.DisplayName -like 'Node.js*'
                        } | ForEach-Object {
                            if ($_.PSChildName -match '^\{.+\}$') {
                                Start-Process -FilePath 'msiexec.exe' -ArgumentList '/x', $_.PSChildName, '/qn', '/norestart' -Wait
                            }
                        }
                    }
                }

                if (Test-Path $targetDir) {
                    Remove-Item -Recurse -Force $targetDir -ErrorAction SilentlyContinue
                }
                """;

            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
        }

        private static string BuildSwitchNodeScript(string targetNodeDir)
        {
            var linkPath = SystemProbe.ActiveNodeLinkPath.Replace("'", "''");
            var targetEsc = targetNodeDir.TrimEnd('\\').Replace("'", "''");
            return $$"""
                $link = '{{linkPath}}'
                $target = '{{targetEsc}}'
                if (Test-Path $link) {
                    $item = Get-Item $link -Force
                    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                        cmd /c rmdir "$link" | Out-Null
                    } else {
                        $bak = "$link.bak.$(Get-Date -Format 'yyyyMMddHHmmss')"
                        Rename-Item -Path $link -NewName (Split-Path -Leaf $bak)
                    }
                }
                cmd /c mklink /J "$link" "$target" | Out-Null

                $regKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
                $rawPath = $regKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $entries = @()
                if ($rawPath) { $entries = $rawPath -split ';' | Where-Object { $_ -and $_.Trim() -ne '' } }
                $filtered = $entries | Where-Object { -not ($_.Trim().TrimEnd('\') -ieq $link) }
                $newPath = (@($link) + $filtered) -join ';'
                $regKey.SetValue('Path', $newPath, [Microsoft.Win32.RegistryValueKind]::ExpandString)
                $regKey.Close()
                """;
        }

        public static void OpenVerificationTerminal(RuntimeKind kind)
        {
            ProcessRunner.RefreshCurrentProcessPath();
            // 终端内主动重新拉取最新注册表 Machine + User PATH，避免继承旧进程环境变量
            var refreshPath = "$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')";
            var cmd = kind == RuntimeKind.Python
                ? $"{refreshPath}; Write-Host '=== 全机 Python 环境验证 ===' -ForegroundColor Cyan; where.exe python; python --version; python3 --version; pip --version; pip config get global.index-url"
                : $"{refreshPath}; Write-Host '=== 全机 Node.js 环境验证 ===' -ForegroundColor Green; where.exe node; node -v; npm -v; npm config get registry";

            Process.Start(new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoExit -Command \"{cmd}\"",
                UseShellExecute = true
            });
        }
    }
}
