import Foundation

// MARK: - 默认配置 JSON 模型

struct AppDefaults: Codable {
    let schemaVersion: Int
    let appName: String
    let appVersion: String?
    let resourcesVersion: String?
    let courseTitle: String
    let recommendedPython: String
    let recommendedNode: String
    let update: UpdateConfig?
    let traeCn: TraeCnConfig
    let traeExtensions: [TraeExtensionSpec]
    let pipMirrors: [PipMirror]
    let npmMirrors: [NpmMirror]
    let installerMirrors: [InstallerMirror]
    let curatedPythonVersions: [CuratedPythonVersion]
    let curatedNodeVersions: [CuratedNodeVersion]
}

struct UpdateConfig: Codable {
    let githubRepo: String
    let giteeRepo: String
    let giteeReleasesUrl: String
    let githubReleasesUrl: String
    let manifestUrls: [String]
    let githubProxyPrefixes: [String]
}

struct RemoteAssetSpec: Codable {
    let fileName: String
    let sha256: String?
    let urls: [String]
}

struct RemoteResourcesBundle: Codable {
    let defaults: RemoteAssetSpec?
    let starter: RemoteAssetSpec?
    let completeMac: RemoteAssetSpec?
    let completeWin: RemoteAssetSpec?
    let promptSheet: RemoteAssetSpec?
}

struct RemoteUpdateManifest: Codable {
    let appVersion: String
    let resourcesVersion: String
    let publishedAt: String?
    let notes: String?
    let macos: RemoteAssetSpec?
    let windows: RemoteAssetSpec?
    let resources: RemoteResourcesBundle?
}

struct UpdateCheckResult {
    let manifest: RemoteUpdateManifest
    let sourceUrl: String
    let hasAppUpdate: Bool
    let hasResourceUpdate: Bool
}

struct TraeCnConfig: Codable {
    let officialUrl: String
    let downloadPageUrl: String
    let versionApiUrl: String
    let fallbackVersion: String
    let fallbackMacArm64Url: String
    let fallbackMacX64Url: String
    let fallbackWinX64Url: String
    let appName: String
}

struct TraeExtensionSpec: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let description: String
    let required: Bool
}

struct PipMirror: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let indexUrl: String
    let trustedHost: String
}

struct NpmMirror: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let registry: String
    let electronMirror: String
    let distUrl: String
}

struct InstallerMirror: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let pythonBaseUrl: String
    let nodeBaseUrl: String
    let traeCdnHost: String
}

struct CuratedPythonVersion: Codable, Identifiable, Hashable {
    var id: String { version }
    let version: String
    let tag: String
    let pkgFile: String
}

struct CuratedNodeVersion: Codable, Identifiable, Hashable {
    var id: String { version }
    let version: String
    let tag: String
}

// MARK: - 运行时状态模型

enum SidebarSection: String, CaseIterable, Identifiable {
    case quickStart = "一键开课"
    case versionManager = "环境版本"
    case softwarePlugins = "软件管理"
    case settings = "镜像设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .quickStart: return "sparkles.rectangle.stack"
        case .versionManager: return "square.stack.3d.up"
        case .softwarePlugins: return "shippingbox"
        case .settings: return "slider.horizontal.3"
        }
    }
}

enum RuntimeKind: String, CaseIterable, Identifiable {
    case python = "Python"
    case node = "Node.js"

    var id: String { rawValue }
}

enum InstallSourceKind: String {
    case officialFramework = "官方全机版"
    case vibeManaged = "助手全机托管"
    case homebrew = "Homebrew"
    case nvm = "NVM"
    case system = "系统自带"
}

struct InstalledVersion: Identifiable, Hashable {
    let id: String
    let kind: RuntimeKind
    let version: String
    let majorMinor: String
    let executablePath: String
    let binDirectory: String
    let rootDirectory: String
    let source: InstallSourceKind
    var isGlobalActive: Bool

    var canUninstall: Bool {
        source != .system
    }
}

struct RemoteVersionItem: Identifiable, Hashable {
    let id: String
    let kind: RuntimeKind
    let version: String
    let tag: String?
    let downloadUrl: String
    let fallbackUrls: [String]
    let fileName: String
    let isInstalled: Bool
}

struct SoftwareStatus: Identifiable {
    let id: String
    let name: String
    let installed: Bool
    let version: String
    let path: String
    let detail: String
}

struct ExtensionStatus: Identifiable {
    let spec: TraeExtensionSpec
    let installed: Bool
    let installedVersion: String?

    var id: String { spec.id }
}

struct SystemSummary {
    var macOSVersion: String = "检测中..."
    var architecture: String = "arm64"
    var archDisplay: String {
        architecture == "arm64" ? "Apple Silicon (arm64)" : "Intel (x86_64)"
    }
    var activePythonVersion: String?
    var activePythonPath: String?
    var activeNodeVersion: String?
    var activeNodePath: String?
    var activePipMirror: String?
    var activeNpmRegistry: String?
    var pathPriorityOk: Bool = true
    var pathWarning: String?
}

struct MirrorLatency: Identifiable {
    let id: String
    let name: String
    let url: String
    let latencyMs: Int?
    let reachable: Bool
}

struct ActiveTaskProgress {
    var title: String
    var detail: String
    var fraction: Double? // nil 表示不确定进度
    var speedText: String?
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String

    enum Level: String {
        case info = "INFO"
        case success = "OK"
        case warning = "WARN"
        case error = "ERR"
    }
}

// MARK: - 资源定位（同时兼容 swift run 与打包后的 .app）

enum ResourceLocator {
    static func url(forResource name: String, withExtension ext: String) -> URL? {
        if let mainUrl = Bundle.main.url(forResource: name, withExtension: ext) {
            return mainUrl
        }
        #if SWIFT_PACKAGE
        if let modUrl = Bundle.module.url(forResource: name, withExtension: ext) {
            return modUrl
        }
        #endif
        return nil
    }
}
