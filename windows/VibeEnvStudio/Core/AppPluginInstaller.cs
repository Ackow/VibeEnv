using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace VibeEnvStudio.Core
{
    public sealed class AppPluginInstaller
    {
        public static AppPluginInstaller Shared { get; } = new AppPluginInstaller();
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };
        private AppPluginInstaller() { }

        // MARK: - Trae CN 国内官方直链下载与静默安装

        public async Task InstallTraeCNAsync(Action<string, double?, string?> onStatus)
        {
            var cfg = MirrorManager.Shared.Config.traeCn;
            onStatus("正在获取 Trae CN 最新稳定版信息...", null, null);

            string? resolvedUrl = null;
            string resolvedVersion = cfg.fallbackVersion;

            try
            {
                var jsonText = await DownloadEngine.Shared.Http.GetStringAsync(cfg.versionApiUrl);
                var root = _json.Deserialize<Dictionary<string, object>>(jsonText);
                if (root != null &&
                    root.TryGetValue("data", out var dataObj) && dataObj is Dictionary<string, object> data &&
                    data.TryGetValue("manifest", out var manObj) && manObj is Dictionary<string, object> manifest &&
                    manifest.TryGetValue("win32", out var winObj) && winObj is Dictionary<string, object> win32 &&
                    win32.TryGetValue("versions", out var versObj) && versObj is System.Collections.ArrayList versions)
                {
                    foreach (var vObj in versions)
                    {
                        if (!(vObj is Dictionary<string, object> vDict)) continue;
                        var region = vDict.TryGetValue("region", out var r) ? r as string : null;
                        var url = vDict.TryGetValue("url", out var u) ? u as string : null;
                        var ver = vDict.TryGetValue("version", out var v) ? v as string : null;
                        if (string.IsNullOrEmpty(url)) continue;
                        if (string.Equals(region, "cn", StringComparison.OrdinalIgnoreCase))
                        {
                            resolvedUrl = url;
                            if (!string.IsNullOrEmpty(ver)) resolvedVersion = ver!;
                            break;
                        }
                        if (resolvedUrl == null)
                        {
                            resolvedUrl = url;
                            if (!string.IsNullOrEmpty(ver)) resolvedVersion = ver!;
                        }
                    }
                }
            }
            catch { }

            var urls = new List<string>();
            if (!string.IsNullOrEmpty(resolvedUrl)) urls.Add(resolvedUrl!);
            if (!string.IsNullOrEmpty(cfg.fallbackWinX64Url) && !urls.Contains(cfg.fallbackWinX64Url))
                urls.Add(cfg.fallbackWinX64Url);

            if (urls.Count == 0)
                throw new InvalidOperationException("未获取到 Trae CN 安装包下载地址，请前往 https://www.trae.cn/ide/download 下载。");

            var fileName = $"TRAE_CN-Setup-{resolvedVersion}-x64.exe";
            onStatus($"正在从国内官方节点下载 Trae CN v{resolvedVersion}...", 0.0, null);
            var setupExe = await DownloadEngine.Shared.DownloadAsync(urls, fileName, onProgress: (rec, total, speed) =>
            {
                double? frac = total > 0 ? Math.Min((double)rec / total, 1.0) : (double?)null;
                string? spd = speed > 0 ? $"{DownloadEngine.FormatBytes((long)speed)}/s" : null;
                string detail = total > 0
                    ? $"下载 Trae CN v{resolvedVersion}: {DownloadEngine.FormatBytes(rec)} / {DownloadEngine.FormatBytes(total)}"
                    : $"下载 Trae CN v{resolvedVersion}: {DownloadEngine.FormatBytes(rec)}";
                onStatus(detail, frac, spd);
            });

            await InstallTraeCNFromLocalFileAsync(setupExe, onStatus);
        }

        public string? FindDownloadedTraeInstaller()
        {
            var downloads = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
            if (!Directory.Exists(downloads)) return null;

            return Directory.EnumerateFiles(downloads)
                .Where(f =>
                {
                    var name = Path.GetFileName(f).ToLowerInvariant();
                    var ext = Path.GetExtension(f).ToLowerInvariant();
                    return name.Contains("trae") && ext == ".exe";
                })
                .OrderByDescending(File.GetLastWriteTimeUtc)
                .FirstOrDefault();
        }

        public async Task InstallTraeCNFromLocalFileAsync(string filePath, Action<string, double?, string?> onStatus)
        {
            onStatus("正在静默安装 Trae CN...", null, null);
            var args = "/VERYSILENT /NORESTART /MERGETASKS=!runcode,addcontextmenufiles,addcontextmenufolders,addtopath";
            var res = await ProcessRunner.RunAsync(filePath, args, timeoutMs: 300_000);
            if (!res.IsSuccess)
            {
                // 若静默参数不被该版本安装器接受，回退为交互式安装程序
                onStatus("正在启动 Trae CN 安装程序...", null, null);
                using var proc = Process.Start(new ProcessStartInfo(filePath) { UseShellExecute = true });
                if (proc != null) await Task.Run(() => proc.WaitForExit());
            }
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
        }

        // MARK: - Trae CN 插件安装（兼容 VSIX + 断点续传 + 本地秒装）

        public async Task InstallTraeExtensionAsync(string idOrVsixPath, Action<string, double?, string?>? onStatus = null)
        {
            var trae = await SystemProbe.DetectTraeCNAsync();
            if (string.IsNullOrEmpty(trae.CliPath))
                throw new InvalidOperationException("请先安装 Trae CN，再安装插件。");

            string installTarget = idOrVsixPath;

            if (!File.Exists(idOrVsixPath) && idOrVsixPath.Contains("."))
            {
                onStatus?.Invoke($"正在解析 {idOrVsixPath} 最新 VSIX 安装包...", null, null);
                var resolved = await ResolveMarketplaceVsixAsync(idOrVsixPath);
                if (resolved != null)
                {
                    var (version, vsixUrl, safeFileName) = resolved.Value;
                    onStatus?.Invoke($"正在下载 {idOrVsixPath} v{version}...", 0.0, null);
                    installTarget = await DownloadEngine.Shared.DownloadAsync(new[] { vsixUrl }, safeFileName, onProgress: (rec, total, speed) =>
                    {
                        double? frac = total > 0 ? Math.Min((double)rec / total, 1.0) : (double?)null;
                        string? spd = speed > 0 ? $"{DownloadEngine.FormatBytes((long)speed)}/s" : null;
                        string detail = total > 0
                            ? $"下载 {idOrVsixPath} ({version}): {DownloadEngine.FormatBytes(rec)} / {DownloadEngine.FormatBytes(total)}"
                            : $"下载 {idOrVsixPath} ({version}): {DownloadEngine.FormatBytes(rec)}";
                        onStatus?.Invoke(detail, frac, spd);
                    });
                }
            }

            onStatus?.Invoke($"正在安装 {Path.GetFileName(installTarget)} 到 Trae CN...", null, null);
            var res = await ProcessRunner.RunCmdAsync($"\"{trae.CliPath}\" --install-extension \"{installTarget}\" --force", timeoutMs: 600_000);
            if (!res.IsSuccess)
                throw new InvalidOperationException($"插件安装失败：{res.CombinedOutput}");
        }

        private async Task<(string Version, string Url, string FileName)?> ResolveMarketplaceVsixAsync(string extId)
        {
            try
            {
                var targetPlatform = SystemProbe.CurrentArchitecture() == "arm64" ? "win32-arm64" : "win32-x64";
                var payloadObj = new
                {
                    filters = new[]
                    {
                        new
                        {
                            criteria = new[] { new { filterType = 7, value = extId } },
                            pageNumber = 1,
                            pageSize = 1
                        }
                    },
                    flags = 0x2 | 0x200
                };
                var body = _json.Serialize(payloadObj);
                using var req = new System.Net.Http.HttpRequestMessage(
                    System.Net.Http.HttpMethod.Post,
                    "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery");
                req.Headers.Add("Accept", "application/json;api-version=3.0-preview.1");
                req.Content = new System.Net.Http.StringContent(body, System.Text.Encoding.UTF8, "application/json");

                using var resp = await DownloadEngine.Shared.Http.SendAsync(req);
                if (!resp.IsSuccessStatusCode) return null;

                var respText = await resp.Content.ReadAsStringAsync();
                var root = _json.Deserialize<Dictionary<string, object>>(respText);
                if (root == null || !root.TryGetValue("results", out var resObj) || !(resObj is System.Collections.ArrayList results) || results.Count == 0)
                    return null;
                if (!(results[0] is Dictionary<string, object> firstRes) || !firstRes.TryGetValue("extensions", out var extsObj) || !(extsObj is System.Collections.ArrayList exts) || exts.Count == 0)
                    return null;
                if (!(exts[0] is Dictionary<string, object> extDict) || !extDict.TryGetValue("versions", out var versObj) || !(versObj is System.Collections.ArrayList versions))
                    return null;

                var candidates = new List<(string Version, bool IsExactPlatform, string Url)>();
                foreach (var vo in versions)
                {
                    if (!(vo is Dictionary<string, object> vDict)) continue;
                    var ver = vDict.TryGetValue("version", out var vv) ? vv as string : null;
                    if (string.IsNullOrEmpty(ver)) continue;
                    var tp = vDict.TryGetValue("targetPlatform", out var tpv) ? tpv as string : null;
                    bool isExact = string.Equals(tp, targetPlatform, StringComparison.OrdinalIgnoreCase);
                    bool isUniversal = string.IsNullOrEmpty(tp) || string.Equals(tp, "universal", StringComparison.OrdinalIgnoreCase);
                    if (!isExact && !isUniversal) continue;

                    if (vDict.TryGetValue("files", out var fo) && fo is System.Collections.ArrayList files)
                    {
                        foreach (var fItem in files)
                        {
                            if (!(fItem is Dictionary<string, object> fDict)) continue;
                            var assetType = fDict.TryGetValue("assetType", out var at) ? at as string : null;
                            var source = fDict.TryGetValue("source", out var src) ? src as string : null;
                            if (assetType == "Microsoft.VisualStudio.Services.VSIXPackage" && !string.IsNullOrEmpty(source))
                            {
                                candidates.Add((ver!, isExact, source!));
                                break;
                            }
                        }
                    }
                }

                if (candidates.Count == 0) return null;
                candidates.Sort((a, b) =>
                {
                    int cmp = CompareVersionStringsDesc(a.Version, b.Version);
                    if (cmp != 0) return cmp;
                    return b.IsExactPlatform.CompareTo(a.IsExactPlatform);
                });

                var best = candidates[0];
                var safeName = $"{extId.Replace("/", "_")}-{best.Version}-{(best.IsExactPlatform ? targetPlatform : "universal")}.vsix";
                return (best.Version, best.Url, safeName);
            }
            catch
            {
                return null;
            }
        }

        private static int CompareVersionStringsDesc(string a, string b)
        {
            var pa = a.Split('.');
            var pb = b.Split('.');
            int n = Math.Max(pa.Length, pb.Length);
            for (int i = 0; i < n; i++)
            {
                long va = i < pa.Length && long.TryParse(pa[i], out var x) ? x : 0;
                long vb = i < pb.Length && long.TryParse(pb[i], out var y) ? y : 0;
                if (va != vb) return vb.CompareTo(va);
            }
            return string.Compare(b, a, StringComparison.OrdinalIgnoreCase);
        }

        public async Task UninstallTraeExtensionAsync(string extId)
        {
            var trae = await SystemProbe.DetectTraeCNAsync();
            if (string.IsNullOrEmpty(trae.CliPath))
                throw new InvalidOperationException("未检测到 Trae CN。");

            var res = await ProcessRunner.RunCmdAsync($"\"{trae.CliPath}\" --uninstall-extension \"{extId}\"", timeoutMs: 120_000);
            if (!res.IsSuccess)
                throw new InvalidOperationException($"插件卸载失败：{res.CombinedOutput}");
        }

        public async Task UninstallTraeCNAsync(string traeExePath)
        {
            var dir = !string.IsNullOrEmpty(traeExePath) ? Path.GetDirectoryName(traeExePath) : null;
            var unins = !string.IsNullOrEmpty(dir) ? Path.Combine(dir!, "unins000.exe") : null;
            if (!string.IsNullOrEmpty(unins) && File.Exists(unins))
            {
                var res = await ProcessRunner.RunAsync(unins!, "/VERYSILENT /NORESTART", timeoutMs: 180_000);
                if (!res.IsSuccess)
                    await NativeInterop.RunElevatedPowerShellAsync($"Start-Process -FilePath '{unins!.Replace("'", "''")}' -ArgumentList '/VERYSILENT','/NORESTART' -Wait");
                NativeInterop.BroadcastEnvironmentChange();
                return;
            }
            await UninstallByRegistryDisplayNameAsync("Trae CN");
        }

        public async Task UninstallGitAsync()
        {
            var unins = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "unins000.exe");
            if (File.Exists(unins))
            {
                await NativeInterop.RunElevatedPowerShellAsync($"Start-Process -FilePath '{unins.Replace("'", "''")}' -ArgumentList '/VERYSILENT','/NORESTART' -Wait");
                NativeInterop.BroadcastEnvironmentChange();
                return;
            }
            await UninstallByRegistryDisplayNameAsync("Git");
        }

        private static async Task UninstallByRegistryDisplayNameAsync(string namePattern)
        {
            var pat = namePattern.Replace("'", "''");
            var ps = $$"""
                $regRoots = @(
                    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
                )
                foreach ($root in $regRoots) {
                    Get-ItemProperty $root -ErrorAction SilentlyContinue | Where-Object {
                        $_.DisplayName -like '*{{pat}}*'
                    } | ForEach-Object {
                        if ($_.PSChildName -match '^\{.+\}$') {
                            Start-Process -FilePath 'msiexec.exe' -ArgumentList '/x', $_.PSChildName, '/qn', '/norestart' -Wait
                        } elseif ($_.QuietUninstallString) {
                            cmd /c "$($_.QuietUninstallString)" | Out-Null
                        } elseif ($_.UninstallString) {
                            cmd /c "$($_.UninstallString) /VERYSILENT /NORESTART" | Out-Null
                        }
                    }
                }
                """;
            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
        }

        // MARK: - Git for Windows（淘宝国内镜像）

        public async Task InstallGitFromDomesticMirrorAsync(Action<string, double?, string?> onStatus)
        {
            onStatus("正在从淘宝镜像获取最新版 Git for Windows...", null, null);
            var baseUrl = "https://registry.npmmirror.com/-/binary/git-for-windows";
            var rootJson = await DownloadEngine.Shared.Http.GetStringAsync($"{baseUrl}/");
            var rootArr = _json.Deserialize<List<Dictionary<string, object>>>(rootJson) ?? new List<Dictionary<string, object>>();

            var releases = rootArr
                .Select(e => e.TryGetValue("name", out var n) ? (n as string)?.TrimEnd('/') : null)
                .Where(s => !string.IsNullOrEmpty(s) && s!.StartsWith("v2.", StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(s => s, StringComparer.OrdinalIgnoreCase)
                .Take(5)
                .ToList();

            string? downloadUrl = null;
            string? fileName = null;
            var archHint = SystemProbe.CurrentArchitecture() == "arm64" ? "arm64" : "64-bit";

            foreach (var rel in releases)
            {
                var relJson = await DownloadEngine.Shared.Http.GetStringAsync($"{baseUrl}/{rel}/");
                var relArr = _json.Deserialize<List<Dictionary<string, object>>>(relJson) ?? new List<Dictionary<string, object>>();
                foreach (var f in relArr)
                {
                    var name = f.TryGetValue("name", out var n) ? n as string : null;
                    var url = f.TryGetValue("url", out var u) ? u as string : null;
                    if (name != null && url != null &&
                        name.StartsWith("Git-", StringComparison.OrdinalIgnoreCase) &&
                        name.EndsWith($"-{archHint}.exe", StringComparison.OrdinalIgnoreCase))
                    {
                        fileName = name;
                        downloadUrl = url;
                        break;
                    }
                }
                if (downloadUrl != null) break;
            }

            if (downloadUrl == null || fileName == null)
                throw new InvalidOperationException("未在淘宝镜像中找到适配当前架构的 Git 安装包");

            onStatus($"正在下载 {fileName}...", 0.0, null);
            var setupExe = await DownloadEngine.Shared.DownloadAsync(new[] { downloadUrl }, fileName, onProgress: (rec, total, speed) =>
            {
                double? frac = total > 0 ? Math.Min((double)rec / total, 1.0) : (double?)null;
                string? spd = speed > 0 ? $"{DownloadEngine.FormatBytes((long)speed)}/s" : null;
                onStatus($"下载 Git: {DownloadEngine.FormatBytes(rec)} / {(total > 0 ? DownloadEngine.FormatBytes(total) : "...")}", frac, spd);
            });

            onStatus("正在静默安装 Git（需管理员 UAC 授权）...", null, null);
            var ps = $$"""
                $p = Start-Process -FilePath '{{setupExe.Replace("'", "''")}}' -ArgumentList '/VERYSILENT','/NORESTART','/NOCANCEL','/SP-' -Wait -PassThru
                if ($p.ExitCode -ne 0) { throw "Git 安装器退出码 $($p.ExitCode)" }
                """;
            await NativeInterop.RunElevatedPowerShellAsync(ps);
            NativeInterop.BroadcastEnvironmentChange();
            ProcessRunner.RefreshCurrentProcessPath();
        }
    }
}
