using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using VibeEnvStudio.Models;

namespace VibeEnvStudio.Core
{
    public sealed class UpdateManager
    {
        public static UpdateManager Shared { get; } = new UpdateManager();
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };

        private UpdateManager()
        {
            Directory.CreateDirectory(HotResourcesDirectory);
        }

        public string HotResourcesDirectory => Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "VibeEnv", "hot-resources");

        private string HotVersionFile => Path.Combine(HotResourcesDirectory, ".resources_version");

        public string CurrentAppVersion
        {
            get
            {
                var ver = Assembly.GetExecutingAssembly().GetName().Version;
                if (ver != null && (ver.Major > 0 || ver.Minor > 0 || ver.Build > 0))
                    return $"{ver.Major}.{ver.Minor}.{ver.Build}";
                return MirrorManager.Shared.Config.appVersion ?? "1.0.0";
            }
        }

        public string CurrentResourcesVersion
        {
            get
            {
                try
                {
                    if (File.Exists(HotVersionFile))
                    {
                        var v = File.ReadAllText(HotVersionFile, Encoding.UTF8).Trim();
                        if (!string.IsNullOrEmpty(v)) return v;
                    }
                }
                catch { }
                return MirrorManager.Shared.Config.resourcesVersion ?? "2026.12.26";
            }
        }

        public string? GetHotResourcePath(string fileName)
        {
            var p = Path.Combine(HotResourcesDirectory, fileName);
            return File.Exists(p) ? p : null;
        }

        public async Task<UpdateCheckResult> CheckForUpdatesAsync()
        {
            var cfg = MirrorManager.Shared.Config.update;
            if (cfg == null || cfg.manifestUrls == null || cfg.manifestUrls.Count == 0 ||
                cfg.manifestUrls.All(u => u.Contains("YOUR_GITHUB_USER") || u.Contains("YOUR_GITEE_USER")))
            {
                throw new InvalidOperationException("尚未配置更新仓库地址（发布 Release 后自动写入 Gitee / GitHub 清单地址）。");
            }

            var ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            UpdateCheckResult? best = null;

            foreach (var rawUrl in cfg.manifestUrls)
            {
                if (string.IsNullOrWhiteSpace(rawUrl) || rawUrl.Contains("YOUR_GITHUB_USER") || rawUrl.Contains("YOUR_GITEE_USER"))
                    continue;
                var sep = rawUrl.Contains("?") ? "&" : "?";
                var url = $"{rawUrl}{sep}_t={ts}";
                try
                {
                    using var cts = new CancellationTokenSource(8000);
                    using var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Get, url);
                    req.Headers.TryAddWithoutValidation("Cache-Control", "no-cache");
                    req.Headers.TryAddWithoutValidation("Pragma", "no-cache");
                    using var resp = await DownloadEngine.Shared.Http.SendAsync(req, cts.Token);
                    if (!resp.IsSuccessStatusCode) continue;
                    var text = await resp.Content.ReadAsStringAsync();
                    var manifest = _json.Deserialize<RemoteUpdateManifest>(text);
                    if (manifest == null || string.IsNullOrEmpty(manifest.appVersion)) continue;

                    var result = new UpdateCheckResult
                    {
                        Manifest = manifest,
                        SourceUrl = rawUrl,
                        HasAppUpdate = CompareVersions(manifest.appVersion, CurrentAppVersion) > 0,
                        HasResourceUpdate = !string.IsNullOrEmpty(manifest.resourcesVersion) &&
                                            CompareVersions(manifest.resourcesVersion, CurrentResourcesVersion) > 0
                    };

                    if (best == null || CompareVersions(manifest.appVersion, best.Manifest.appVersion) > 0 ||
                        (CompareVersions(manifest.appVersion, best.Manifest.appVersion) == 0 &&
                         CompareVersions(manifest.resourcesVersion ?? "", best.Manifest.resourcesVersion ?? "") > 0))
                    {
                        best = result;
                    }

                    // 已经检测到更高版本的 App 就立即返回，不必再等后面的备用节点
                    if (result.HasAppUpdate)
                        return result;
                }
                catch { }
            }

            if (best != null) return best;

            throw new InvalidOperationException("无法连接到 Gitee / GitHub 更新清单，请检查网络或稍后再试。");
        }

        public async Task ApplyResourceHotUpdateAsync(RemoteUpdateManifest manifest, Action<string, double?, string?> onStatus)
        {
            var bundle = manifest.resources;
            if (bundle == null) throw new InvalidOperationException("远程清单未包含课程资源链接。");

            var items = new List<(RemoteAssetSpec Spec, string TargetName)>();
            if (bundle.defaults?.urls?.Count > 0) items.Add((bundle.defaults, "defaults.json"));
            if (bundle.starter?.urls?.Count > 0) items.Add((bundle.starter, "tuantuan-starter.zip"));
            if (bundle.completeWin?.urls?.Count > 0) items.Add((bundle.completeWin, "tuantuan-complete.enc"));
            if (bundle.promptSheet?.urls?.Count > 0) items.Add((bundle.promptSheet, "tuantuan-prompt-sheet.html"));

            if (items.Count == 0) throw new InvalidOperationException("远程清单中暂无可下载的资源文件。");

            Directory.CreateDirectory(HotResourcesDirectory);
            for (int i = 0; i < items.Count; i++)
            {
                var (spec, targetName) = items[i];
                onStatus($"正在热更新 ({i + 1}/{items.Count})：{targetName}...", null, null);
                var downloaded = await DownloadWithFallbackAsync(spec, (d, f, s) =>
                    onStatus($"热更新 {targetName}：{d}", f, s));

                if (targetName.EndsWith(".zip", StringComparison.OrdinalIgnoreCase) && !HasMagicBytes(downloaded, 0x50, 0x4B))
                    throw new InvalidOperationException($"{targetName} 不是有效 ZIP 文件（可能被登录页拦截）。");

                File.Copy(downloaded, Path.Combine(HotResourcesDirectory, targetName), overwrite: true);
            }

            File.WriteAllText(HotVersionFile, manifest.resourcesVersion ?? "", new UTF8Encoding(false));
        }

        public async Task ApplyAppUpdateAsync(RemoteUpdateManifest manifest, Action<string, double?, string?> onStatus)
        {
            var spec = manifest.windows;
            if (spec == null || spec.urls == null || spec.urls.Count == 0)
                throw new InvalidOperationException("远程清单未包含 Windows 安装包链接，请前往 Gitee 发布页手动下载。");

            var downloadedExe = await DownloadWithFallbackAsync(spec, (d, f, s) =>
                onStatus($"下载 VibeEnv v{manifest.appVersion}：{d}", f, s));

            if (!HasMagicBytes(downloadedExe, 0x4D, 0x5A))
                throw new InvalidOperationException("下载的更新文件不是有效的 Windows 可执行程序（可能被登录页拦截）。");

            var currentExe = Process.GetCurrentProcess().MainModule?.FileName;
            if (string.IsNullOrEmpty(currentExe) || !File.Exists(currentExe))
                throw new InvalidOperationException("无法定位当前程序路径。");

            onStatus("正在准备替换并重启 VibeEnv...", null, null);
            var pid = Process.GetCurrentProcess().Id;
            var batPath = Path.Combine(Path.GetTempPath(), $"vibeenv-update-{Guid.NewGuid():N}.cmd");
            var bat = $"""
                @echo off
                :wait
                tasklist /FI "PID eq {pid}" 2>nul | find "{pid}" >nul
                if %ERRORLEVEL%==0 (
                    timeout /t 1 /nobreak >nul
                    goto wait
                )
                copy /Y "{downloadedExe}" "{currentExe}" >nul
                start "" "{currentExe}"
                del "%~f0"
                """;
            File.WriteAllText(batPath, bat, Encoding.Default);

            Process.Start(new ProcessStartInfo("cmd.exe", $"/c \"{batPath}\"")
            {
                CreateNoWindow = true,
                UseShellExecute = false
            });

            System.Windows.Application.Current.Dispatcher.Invoke(() => System.Windows.Application.Current.Shutdown());
        }

        private async Task<string> DownloadWithFallbackAsync(RemoteAssetSpec spec, Action<string, double?, string?> onStatus)
        {
            var prefixes = MirrorManager.Shared.Config.update?.githubProxyPrefixes ?? new List<string>();
            var urls = new List<string>();
            foreach (var u in spec.urls)
            {
                if (string.IsNullOrWhiteSpace(u)) continue;
                urls.Add(u);
                if (u.StartsWith("https://github.com/", StringComparison.OrdinalIgnoreCase))
                {
                    foreach (var p in prefixes)
                    {
                        if (!string.IsNullOrWhiteSpace(p))
                        {
                            var proxied = p + u;
                            if (!urls.Contains(proxied)) urls.Add(proxied);
                        }
                    }
                }
            }

            var sha = string.IsNullOrWhiteSpace(spec.sha256) ? null : spec.sha256;
            return await DownloadEngine.Shared.DownloadAsync(urls, spec.fileName, sha, (rec, total, speed) =>
            {
                double? frac = total > 0 ? Math.Min((double)rec / total, 1.0) : (double?)null;
                string? spd = speed > 0 ? $"{DownloadEngine.FormatBytes((long)speed)}/s" : null;
                string detail = total > 0
                    ? $"{DownloadEngine.FormatBytes(rec)} / {DownloadEngine.FormatBytes(total)}"
                    : $"{DownloadEngine.FormatBytes(rec)}";
                onStatus(detail, frac, spd);
            });
        }

        private static bool HasMagicBytes(string path, byte b0, byte b1)
        {
            try
            {
                using var fs = File.OpenRead(path);
                return fs.ReadByte() == b0 && fs.ReadByte() == b1;
            }
            catch { return false; }
        }

        public static int CompareVersions(string a, string b)
        {
            var pa = (a ?? "").Trim().TrimStart('v', 'V').Split('.');
            var pb = (b ?? "").Trim().TrimStart('v', 'V').Split('.');
            int n = Math.Max(pa.Length, pb.Length);
            for (int i = 0; i < n; i++)
            {
                int va = i < pa.Length && int.TryParse(pa[i], out var x) ? x : 0;
                int vb = i < pb.Length && int.TryParse(pb[i], out var y) ? y : 0;
                if (va != vb) return va > vb ? 1 : -1;
            }
            return 0;
        }
    }
}
