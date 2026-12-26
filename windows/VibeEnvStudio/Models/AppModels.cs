using System;
using System.Collections.Generic;

namespace VibeEnvStudio.Models
{
    // MARK: - 内置 defaults.json 配置模型（与 JavaScriptSerializer 字段名精确匹配）

    public sealed class AppDefaults
    {
        public int schemaVersion { get; set; }
        public string appName { get; set; } = "VibeEnv";
        public string appVersion { get; set; } = "1.0.0";
        public string resourcesVersion { get; set; } = "2026.12.26";
        public string courseTitle { get; set; } = "团团笔记 · 2 天课程";
        public string recommendedPython { get; set; } = "3.12.9";
        public string recommendedNode { get; set; } = "v22.14.0";
        public UpdateConfig? update { get; set; }
        public TraeCnConfig traeCn { get; set; } = new TraeCnConfig();
        public List<TraeExtensionSpec> traeExtensions { get; set; } = new List<TraeExtensionSpec>();
        public List<PipMirror> pipMirrors { get; set; } = new List<PipMirror>();
        public List<NpmMirror> npmMirrors { get; set; } = new List<NpmMirror>();
        public List<InstallerMirror> installerMirrors { get; set; } = new List<InstallerMirror>();
        public List<CuratedPythonVersion> curatedPythonVersions { get; set; } = new List<CuratedPythonVersion>();
        public List<CuratedNodeVersion> curatedNodeVersions { get; set; } = new List<CuratedNodeVersion>();
    }

    public sealed class UpdateConfig
    {
        public string githubRepo { get; set; } = "";
        public string giteeRepo { get; set; } = "";
        public string giteeReleasesUrl { get; set; } = "";
        public string githubReleasesUrl { get; set; } = "";
        public List<string> manifestUrls { get; set; } = new List<string>();
        public List<string> githubProxyPrefixes { get; set; } = new List<string>();
    }

    public sealed class RemoteAssetSpec
    {
        public string fileName { get; set; } = "";
        public string sha256 { get; set; } = "";
        public List<string> urls { get; set; } = new List<string>();
    }

    public sealed class RemoteResourcesBundle
    {
        public RemoteAssetSpec? defaults { get; set; }
        public RemoteAssetSpec? starter { get; set; }
        public RemoteAssetSpec? completeMac { get; set; }
        public RemoteAssetSpec? completeWin { get; set; }
        public RemoteAssetSpec? promptSheet { get; set; }
    }

    public sealed class RemoteUpdateManifest
    {
        public string appVersion { get; set; } = "1.0.0";
        public string resourcesVersion { get; set; } = "";
        public string publishedAt { get; set; } = "";
        public string notes { get; set; } = "";
        public RemoteAssetSpec? macos { get; set; }
        public RemoteAssetSpec? windows { get; set; }
        public RemoteResourcesBundle? resources { get; set; }
    }

    public sealed class UpdateCheckResult
    {
        public RemoteUpdateManifest Manifest { get; set; } = new RemoteUpdateManifest();
        public string SourceUrl { get; set; } = "";
        public bool HasAppUpdate { get; set; }
        public bool HasResourceUpdate { get; set; }
    }

    public sealed class TraeCnConfig
    {
        public string officialUrl { get; set; } = "https://www.trae.cn";
        public string downloadPageUrl { get; set; } = "https://www.trae.cn/ide/download";
        public string versionApiUrl { get; set; } = "https://api.trae.com.cn/icube/api/v1/native/version/trae/cn/latest?type=stable";
        public string fallbackVersion { get; set; } = "3.4.44";
        public string fallbackMacArm64Url { get; set; } = "";
        public string fallbackMacX64Url { get; set; } = "";
        public string fallbackWinX64Url { get; set; } = "https://lf-cdn.trae.com.cn/obj/trae-com-cn/pkg/app/releases/stable/2.3.124243/win32/TRAE_CN-Setup-x64.exe";
        public string appName { get; set; } = "Trae CN";
    }

    public sealed class TraeExtensionSpec
    {
        public string id { get; set; } = "";
        public string name { get; set; } = "";
        public string description { get; set; } = "";
        public bool required { get; set; } = true;
    }

    public sealed class PipMirror
    {
        public string id { get; set; } = "";
        public string name { get; set; } = "";
        public string indexUrl { get; set; } = "";
        public string trustedHost { get; set; } = "";
        public override string ToString() => name;
    }

    public sealed class NpmMirror
    {
        public string id { get; set; } = "";
        public string name { get; set; } = "";
        public string registry { get; set; } = "";
        public string electronMirror { get; set; } = "";
        public string distUrl { get; set; } = "";
        public override string ToString() => name;
    }

    public sealed class InstallerMirror
    {
        public string id { get; set; } = "";
        public string name { get; set; } = "";
        public string pythonBaseUrl { get; set; } = "";
        public string nodeBaseUrl { get; set; } = "";
        public string traeCdnHost { get; set; } = "";
        public override string ToString() => name;
    }

    public sealed class CuratedPythonVersion
    {
        public string version { get; set; } = "";
        public string tag { get; set; } = "";
    }

    public sealed class CuratedNodeVersion
    {
        public string version { get; set; } = "";
        public string tag { get; set; } = "";
    }

    // MARK: - 运行时状态模型

    public enum RuntimeKind
    {
        Python,
        Node
    }

    public enum InstallSourceKind
    {
        OfficialSystem,
        VibeManaged,
        UserLocal,
        Nvm,
        SystemOther
    }

    public static class InstallSourceExtensions
    {
        public static string DisplayName(this InstallSourceKind source)
        {
            switch (source)
            {
                case InstallSourceKind.OfficialSystem: return "官方全机版";
                case InstallSourceKind.VibeManaged: return "助手全机托管";
                case InstallSourceKind.UserLocal: return "用户目录版";
                case InstallSourceKind.Nvm: return "NVM";
                default: return "系统已有";
            }
        }
    }

    public sealed class InstalledVersion
    {
        public string Id { get; set; } = "";
        public RuntimeKind Kind { get; set; }
        public string Version { get; set; } = "";
        public string MajorMinor { get; set; } = "";
        public string ExecutablePath { get; set; } = "";
        public string BinDirectory { get; set; } = "";
        public string RootDirectory { get; set; } = "";
        public InstallSourceKind Source { get; set; }
        public bool IsGlobalActive { get; set; }
        public string SourceLabel => Source.DisplayName();
        public bool CanUninstall => true;
    }

    public sealed class RemoteVersionItem
    {
        public string Id { get; set; } = "";
        public RuntimeKind Kind { get; set; }
        public string Version { get; set; } = "";
        public string? Tag { get; set; }
        public string DownloadUrl { get; set; } = "";
        public List<string> FallbackUrls { get; set; } = new List<string>();
        public string FileName { get; set; } = "";
        public bool IsInstalled { get; set; }
        public string ActionLabel => IsInstalled ? "重装" : "安装";
    }

    public sealed class SoftwareStatus
    {
        public string Id { get; set; } = "";
        public string Name { get; set; } = "";
        public bool Installed { get; set; }
        public string Version { get; set; } = "未安装";
        public string Path { get; set; } = "";
        public string CliPath { get; set; } = "";
        public string Detail { get; set; } = "";
    }

    public sealed class ExtensionStatus
    {
        public TraeExtensionSpec Spec { get; set; } = new TraeExtensionSpec();
        public bool Installed { get; set; }
        public string? InstalledVersion { get; set; }
        public string IconResourceUri
        {
            get
            {
                switch (Spec.id.ToLowerInvariant())
                {
                    case "dbcode.dbcode": return "pack://application:,,,/Resources/icon_dbcode.png";
                    default: return "pack://application:,,,/Resources/icon_trae.png";
                }
            }
        }
        public string StatusText => Installed
            ? (string.IsNullOrEmpty(InstalledVersion) ? "✓ 已安装" : $"✓ 已安装 · v{InstalledVersion}")
            : "未安装";
        public string ActionLabel => Installed ? "重装" : "安装";
    }

    public sealed class SystemSummary
    {
        public string WindowsVersion { get; set; } = "Windows";
        public string Architecture { get; set; } = "x64";
        public string ArchDisplay => Architecture == "arm64" ? "Windows ARM64" : "Windows x64";
        public string? ActivePythonVersion { get; set; }
        public string? ActivePythonPath { get; set; }
        public string? ActiveNodeVersion { get; set; }
        public string? ActiveNodePath { get; set; }
        public string? ActivePipMirror { get; set; }
        public string? ActiveNpmRegistry { get; set; }
        public bool PathPriorityOk { get; set; } = true;
        public string? PathWarning { get; set; }
    }

    public sealed class MirrorLatency
    {
        public string Id { get; set; } = "";
        public string Name { get; set; } = "";
        public string Url { get; set; } = "";
        public int? LatencyMs { get; set; }
        public bool Reachable { get; set; }
        public string LatencyText => (Reachable && LatencyMs.HasValue) ? $"{LatencyMs.Value} ms" : "超时";
    }

    public sealed class LogEntry
    {
        public DateTime Timestamp { get; set; } = DateTime.Now;
        public string Level { get; set; } = "INFO";
        public string Message { get; set; } = "";
        public string Formatted => $"{Timestamp:HH:mm:ss} [{Level}] {Message}";
    }
}
