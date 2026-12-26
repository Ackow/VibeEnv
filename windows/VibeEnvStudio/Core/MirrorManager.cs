using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using VibeEnvStudio.Models;

namespace VibeEnvStudio.Core
{
    public sealed class MirrorManager
    {
        public static MirrorManager Shared { get; } = new MirrorManager();

        public AppDefaults Config { get; }
        private readonly string _settingsPath;
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };
        private UserMirrorPrefs _prefs;

        private sealed class UserMirrorPrefs
        {
            public string PipMirrorId { get; set; } = "tsinghua";
            public string NpmMirrorId { get; set; } = "npmmirror";
            public string InstallerMirrorId { get; set; } = "npmmirror";
            public bool Bootstrapped { get; set; }
        }

        private MirrorManager()
        {
            var hotDefaults = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "VibeEnv", "hot-resources", "defaults.json");
            if (File.Exists(hotDefaults))
            {
                try
                {
                    var hotText = File.ReadAllText(hotDefaults, Encoding.UTF8);
                    Config = _json.Deserialize<AppDefaults>(hotText) ?? throw new InvalidOperationException();
                }
                catch
                {
                    Config = LoadEmbeddedDefaults();
                }
            }
            else
            {
                Config = LoadEmbeddedDefaults();
            }

            var appDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VibeEnv");
            Directory.CreateDirectory(appDir);
            _settingsPath = Path.Combine(appDir, "settings.json");

            _prefs = LoadPrefs();
        }

        private AppDefaults LoadEmbeddedDefaults()
        {
            var asm = Assembly.GetExecutingAssembly();
            using var stream = asm.GetManifestResourceStream("VibeEnvStudio.Resources.defaults.json")
                ?? throw new InvalidOperationException("未找到内置 defaults.json 资源");
            using var reader = new StreamReader(stream, Encoding.UTF8);
            var text = reader.ReadToEnd();
            return _json.Deserialize<AppDefaults>(text)
                ?? throw new InvalidOperationException("解析 defaults.json 失败");
        }

        private UserMirrorPrefs LoadPrefs()
        {
            try
            {
                if (File.Exists(_settingsPath))
                {
                    var text = File.ReadAllText(_settingsPath, Encoding.UTF8);
                    return _json.Deserialize<UserMirrorPrefs>(text) ?? new UserMirrorPrefs();
                }
            }
            catch { }
            return new UserMirrorPrefs();
        }

        private void SavePrefs()
        {
            try
            {
                File.WriteAllText(_settingsPath, _json.Serialize(_prefs), Encoding.UTF8);
            }
            catch { }
        }

        public string SelectedPipMirrorId
        {
            get => _prefs.PipMirrorId;
            set { _prefs.PipMirrorId = value; SavePrefs(); }
        }

        public string SelectedNpmMirrorId
        {
            get => _prefs.NpmMirrorId;
            set { _prefs.NpmMirrorId = value; SavePrefs(); }
        }

        public string SelectedInstallerMirrorId
        {
            get => _prefs.InstallerMirrorId;
            set { _prefs.InstallerMirrorId = value; SavePrefs(); }
        }

        public PipMirror ActivePipMirror => Config.pipMirrors.FirstOrDefault(m => m.id == SelectedPipMirrorId) ?? Config.pipMirrors[0];
        public NpmMirror ActiveNpmMirror => Config.npmMirrors.FirstOrDefault(m => m.id == SelectedNpmMirrorId) ?? Config.npmMirrors[0];
        public InstallerMirror ActiveInstallerMirror => Config.installerMirrors.FirstOrDefault(m => m.id == SelectedInstallerMirrorId) ?? Config.installerMirrors[0];

        public void EnsureDefaultMirrorsWrittenIfNeeded()
        {
            if (_prefs.Bootstrapped) return;
            try { ApplyPipMirror(ActivePipMirror); } catch { }
            try { ApplyNpmMirror(ActiveNpmMirror); } catch { }
            _prefs.Bootstrapped = true;
            SavePrefs();
        }

        public void ApplyPipMirror(PipMirror mirror)
        {
            SelectedPipMirrorId = mirror.id;
            var pipDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "pip");
            Directory.CreateDirectory(pipDir);
            File.WriteAllText(Path.Combine(pipDir, "pip.ini"), BuildPipIniContent(mirror), new UTF8Encoding(false));
        }

        public async Task ApplyPipMirrorSystemWideAsync(PipMirror mirror)
        {
            ApplyPipMirror(mirror);
            var programDataPip = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "pip", "pip.ini");
            var tempFile = Path.Combine(Path.GetTempPath(), $"vibeenv-pip-{Guid.NewGuid():N}.ini");
            File.WriteAllText(tempFile, BuildPipIniContent(mirror), new UTF8Encoding(false));
            try
            {
                var script = $$"""
                    $dir = Split-Path -Parent '{{programDataPip.Replace("'", "''")}}'
                    New-Item -ItemType Directory -Force -Path $dir | Out-Null
                    Copy-Item -Force '{{tempFile.Replace("'", "''")}}' '{{programDataPip.Replace("'", "''")}}'
                    """;
                await NativeInterop.RunElevatedPowerShellAsync(script);
            }
            finally
            {
                try { File.Delete(tempFile); } catch { }
            }
        }

        private static string BuildPipIniContent(PipMirror mirror) =>
            $"""
            # Managed by VibeEnv Studio ({mirror.name})
            [global]
            index-url = {mirror.indexUrl}
            timeout = 60

            [install]
            trusted-host = {mirror.trustedHost}
            """;

        public void ApplyNpmMirror(NpmMirror mirror)
        {
            SelectedNpmMirrorId = mirror.id;
            var npmrcPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".npmrc");
            string[] managedKeys = { "registry=", "electron_mirror=", "disturl=" };
            var preserved = new List<string>();

            if (File.Exists(npmrcPath))
            {
                foreach (var line in File.ReadAllLines(npmrcPath, Encoding.UTF8))
                {
                    var trimmed = line.Trim();
                    if (string.IsNullOrEmpty(trimmed) || trimmed.StartsWith("# Managed by VibeEnv Studio")) continue;
                    if (managedKeys.Any(k => trimmed.StartsWith(k, StringComparison.OrdinalIgnoreCase))) continue;
                    preserved.Add(line);
                }
            }

            var lines = new List<string>
            {
                $"# Managed by VibeEnv Studio ({mirror.name})",
                $"registry={mirror.registry}"
            };
            if (!string.IsNullOrWhiteSpace(mirror.electronMirror))
                lines.Add($"electron_mirror={mirror.electronMirror}");
            if (!string.IsNullOrWhiteSpace(mirror.distUrl))
                lines.Add($"disturl={mirror.distUrl}");
            lines.AddRange(preserved);

            File.WriteAllText(npmrcPath, string.Join(Environment.NewLine, lines) + Environment.NewLine, new UTF8Encoding(false));
        }

        public async Task<(string? PipUrl, string? NpmRegistry)> ReadLiveMirrorSettingsAsync()
        {
            var pipTask = ProcessRunner.RunCmdAsync("pip config get global.index-url", timeoutMs: 8000);
            var npmTask = ProcessRunner.RunCmdAsync("npm config get registry", timeoutMs: 8000);
            await Task.WhenAll(pipTask, npmTask);

            var pipUrl = pipTask.Result.IsSuccess ? pipTask.Result.StdOut.Trim() : "";
            if (string.IsNullOrEmpty(pipUrl))
            {
                var ini = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "pip", "pip.ini");
                if (File.Exists(ini))
                {
                    var line = File.ReadAllLines(ini).FirstOrDefault(l => l.IndexOf("index-url", StringComparison.OrdinalIgnoreCase) >= 0);
                    pipUrl = line?.Split(new[] { '=' }, 2).LastOrDefault()?.Trim() ?? "";
                }
            }

            var npmUrl = npmTask.Result.IsSuccess ? npmTask.Result.StdOut.Trim() : "";
            if (string.IsNullOrEmpty(npmUrl) || npmUrl == "undefined")
            {
                var npmrc = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".npmrc");
                if (File.Exists(npmrc))
                {
                    var line = File.ReadAllLines(npmrc).FirstOrDefault(l => l.TrimStart().StartsWith("registry=", StringComparison.OrdinalIgnoreCase));
                    npmUrl = line?.Split(new[] { '=' }, 2).LastOrDefault()?.Trim() ?? "";
                }
            }

            return (string.IsNullOrEmpty(pipUrl) ? null : pipUrl, string.IsNullOrEmpty(npmUrl) ? null : npmUrl);
        }

        public async Task<List<MirrorLatency>> TestAllMirrorLatenciesAsync()
        {
            var targets = new (string Id, string Name, string Url)[]
            {
                ("pip-tsinghua", "pip · 清华大学", "https://pypi.tuna.tsinghua.edu.cn/simple/"),
                ("pip-aliyun", "pip · 阿里云", "https://mirrors.aliyun.com/pypi/simple/"),
                ("npm-taobao", "npm & 二进制 · 淘宝 npmmirror", "https://registry.npmmirror.com/"),
                ("huawei", "安装包 · 华为云镜像", "https://mirrors.huaweicloud.com/python/"),
                ("trae-api", "Trae CN · 官方版本接口", Config.traeCn.versionApiUrl),
                ("trae-cdn", "Trae CN · 官网 trae.cn", Config.traeCn.officialUrl)
            };

            var tasks = targets.Select(t => ProbeLatencyAsync(t.Id, t.Name, t.Url));
            return (await Task.WhenAll(tasks)).ToList();
        }

        private static async Task<MirrorLatency> ProbeLatencyAsync(string id, string name, string url)
        {
            // 先用 HEAD 轻测；若目标站（如 Cloudflare）拒绝 HEAD 或握手异常，自动回退为轻量 GET (仅读响应头)
            foreach (var method in new[] { HttpMethod.Head, HttpMethod.Get })
            {
                var sw = Stopwatch.StartNew();
                try
                {
                    using var cts = new CancellationTokenSource(8000);
                    using var req = new HttpRequestMessage(method, url);
                    using var resp = await DownloadEngine.Shared.Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token);
                    sw.Stop();
                    var code = (int)resp.StatusCode;
                    if (code >= 200 && code < 500 && !(method == HttpMethod.Head && code == 405))
                    {
                        return new MirrorLatency { Id = id, Name = name, Url = url, LatencyMs = (int)sw.ElapsedMilliseconds, Reachable = true };
                    }
                }
                catch
                {
                    // HEAD 失败后尝试 GET 回退
                }
            }
            return new MirrorLatency { Id = id, Name = name, Url = url, LatencyMs = null, Reachable = false };
        }
    }
}
