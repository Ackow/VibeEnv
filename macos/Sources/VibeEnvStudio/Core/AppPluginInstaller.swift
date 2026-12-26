import AppKit
import Foundation

enum SoftwareInstallError: LocalizedError {
    case traeNotInstalled
    case traeApiFailed(String)
    case dmgMountFailed(String)
    case appNotFoundInArchive

    var errorDescription: String? {
        switch self {
        case .traeNotInstalled:
            return "请先安装 Trae CN，再安装插件。"
        case .traeApiFailed(let msg):
            return "获取 Trae CN 最新版本信息失败：\(msg)"
        case .dmgMountFailed(let msg):
            return "挂载 DMG 失败：\(msg)"
        case .appNotFoundInArchive:
            return "安装包中未找到 .app 应用程序"
        }
    }
}

private struct TraeVersionAPIResponse: Decodable {
    struct DataPayload: Decodable {
        struct Manifest: Decodable {
            struct DarwinPlatform: Decodable {
                struct VersionEntry: Decodable {
                    let region: String?
                    let arch: String?
                    let url: String?
                    let version: String?
                }
                let versions: [VersionEntry]?
            }
            let darwin: DarwinPlatform?
        }
        let manifest: Manifest?
    }
    let data: DataPayload?
}

final class AppPluginInstaller {
    static let shared = AppPluginInstaller()
    private init() {}

    // MARK: - Trae CN 国内官方直链下载与安装

    func installTraeCN(
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws {
        let cfg = MirrorManager.shared.config.traeCn
        let isArm64 = SystemProbe.currentArchitecture() == "arm64"
        let wantArch = isArm64 ? "apple" : "intel"
        let fallbackUrl = isArm64 ? cfg.fallbackMacArm64Url : cfg.fallbackMacX64Url

        onStatus("正在获取 Trae CN 最新稳定版信息...", nil, nil)
        var resolvedUrl: String?
        var resolvedVersion = cfg.fallbackVersion

        if let apiURL = URL(string: cfg.versionApiUrl) {
            var req = URLRequest(url: apiURL)
            req.timeoutInterval = 12
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(TraeVersionAPIResponse.self, from: data),
               let versions = decoded.data?.manifest?.darwin?.versions {
                let matched = versions.first(where: {
                    $0.region?.lowercased() == "cn" && $0.arch?.lowercased() == wantArch && !($0.url ?? "").isEmpty
                }) ?? versions.first(where: {
                    $0.arch?.lowercased() == wantArch && !($0.url ?? "").isEmpty
                })
                if let m = matched, let url = m.url {
                    resolvedUrl = url
                    if let v = m.version, !v.isEmpty {
                        resolvedVersion = v
                    }
                }
            }
        }

        var candidateUrls: [String] = []
        if let u = resolvedUrl { candidateUrls.append(u) }
        if !candidateUrls.contains(fallbackUrl) { candidateUrls.append(fallbackUrl) }

        let versionLabel = resolvedVersion
        let archTag = isArm64 ? "arm64" : "x64"
        let fileName = "TRAE_CN-\(versionLabel)-darwin-\(archTag).dmg"
        onStatus("正在从国内官方节点下载 Trae CN v\(versionLabel)...", 0.0, nil)

        let dmgURL = try await DownloadEngine.shared.download(
            urls: candidateUrls,
            fileName: fileName
        ) { received, total, speed in
            let frac = total > 0 ? min(Double(received) / Double(total), 1.0) : nil
            let speedStr = speed > 0 ? "\(DownloadEngine.formatBytes(Int64(speed)))/s" : nil
            let detail = total > 0
                ? "下载 Trae CN v\(versionLabel): \(DownloadEngine.formatBytes(received)) / \(DownloadEngine.formatBytes(total))"
                : "下载 Trae CN v\(versionLabel): \(DownloadEngine.formatBytes(received))"
            onStatus(detail, frac, speedStr)
        }

        try await installTraeCNFromLocalFile(dmgURL, onStatus: onStatus)
    }

    func findDownloadedTraeInstaller() -> URL? {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: downloads,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let matched = items.filter { url in
            let name = url.lastPathComponent.lowercased()
            let ext = url.pathExtension.lowercased()
            return name.contains("trae") && ["dmg", "zip"].contains(ext)
        }

        return matched.sorted { lhs, rhs in
            let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d1 > d2
        }.first
    }

    func installTraeCNFromLocalFile(
        _ fileURL: URL,
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws {
        let ext = fileURL.pathExtension.lowercased()
        switch ext {
        case "dmg":
            onStatus("正在挂载 \(fileURL.lastPathComponent) 并安装到 /Applications...", nil, nil)
            try await installAppFromDMG(dmgURL: fileURL)
        case "zip":
            onStatus("正在解压 \(fileURL.lastPathComponent) 并安装到 /Applications...", nil, nil)
            let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeenv-trae-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stageDir) }
            let res = await ShellRunner.run("/usr/bin/ditto", arguments: ["-xk", fileURL.path, stageDir.path])
            guard res.isSuccess else { throw SoftwareInstallError.dmgMountFailed(res.combinedOutput) }
            guard let appURL = findFirstAppBundle(in: stageDir) else {
                throw SoftwareInstallError.appNotFoundInArchive
            }
            try await installAppBundleToApplications(sourceApp: appURL, targetName: appURL.lastPathComponent)
        default:
            throw SoftwareInstallError.dmgMountFailed("不支持的文件格式: .\(ext)")
        }

        // 注册全机 trae-cn 命令软链
        let traeBin = "/Applications/Trae CN.app/Contents/Resources/app/bin/trae-cn"
        if FileManager.default.isExecutableFile(atPath: traeBin) {
            let linkCmd = "mkdir -p /usr/local/bin && ln -sfn \(ShellRunner.shellQuote(traeBin)) /usr/local/bin/trae-cn"
            _ = try? await ShellRunner.runWithAdminPrivileges(linkCmd, prompt: "VibeEnv 需要授权以在全机终端注册 trae-cn 命令")
        }
    }

    // MARK: - Trae CN 插件安装（兼容 VSIX + 断点续传 + 本地安装）

    private struct MarketplaceResponse: Decodable {
        struct ResultItem: Decodable {
            struct ExtensionItem: Decodable {
                struct VersionItem: Decodable {
                    struct FileItem: Decodable {
                        let assetType: String
                        let source: String
                    }
                    let version: String
                    let targetPlatform: String?
                    let files: [FileItem]?
                }
                let versions: [VersionItem]?
            }
            let extensions: [ExtensionItem]?
        }
        let results: [ResultItem]?
    }

    func installTraeExtension(
        idOrPath: String,
        onStatus: (@Sendable (String, Double?, String?) -> Void)? = nil
    ) async throws -> String {
        let (_, cliPath, _) = await SystemProbe.locateTraeCN()
        guard let cli = cliPath else {
            throw SoftwareInstallError.traeNotInstalled
        }

        var installTarget = idOrPath
        if !FileManager.default.fileExists(atPath: idOrPath), idOrPath.contains(".") {
            onStatus?("正在解析 \(idOrPath) 最新 VSIX...", nil, nil)
            if let resolved = await resolveMarketplaceVsix(extId: idOrPath) {
                onStatus?("正在下载 \(idOrPath) v\(resolved.version)...", 0.0, nil)
                let fileURL = try await DownloadEngine.shared.download(
                    urls: [resolved.url],
                    fileName: resolved.fileName
                ) { received, total, speed in
                    let frac = total > 0 ? min(Double(received) / Double(total), 1.0) : nil
                    let spd = speed > 0 ? "\(DownloadEngine.formatBytes(Int64(speed)))/s" : nil
                    let detail = total > 0
                        ? "下载 \(idOrPath) (\(resolved.version)): \(DownloadEngine.formatBytes(received)) / \(DownloadEngine.formatBytes(total))"
                        : "下载 \(idOrPath) (\(resolved.version)): \(DownloadEngine.formatBytes(received))"
                    onStatus?(detail, frac, spd)
                }
                installTarget = fileURL.path
            }
        }

        onStatus?("正在安装插件到 Trae CN...", nil, nil)
        let res = await ShellRunner.run(cli, arguments: ["--install-extension", installTarget, "--force"])
        if !res.isSuccess {
            throw ShellError.commandFailed("安装插件 \(idOrPath)", res.exitCode, res.combinedOutput)
        }
        return res.combinedOutput
    }

    private func resolveMarketplaceVsix(extId: String) async -> (version: String, url: String, fileName: String)? {
        guard let apiURL = URL(string: "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery") else { return nil }
        let targetPlatform = SystemProbe.currentArchitecture() == "arm64" ? "darwin-arm64" : "darwin-x64"

        let payload: [String: Any] = [
            "filters": [[
                "criteria": [["filterType": 7, "value": extId]],
                "pageNumber": 1,
                "pageSize": 1
            ]],
            "flags": 0x2 | 0x200
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: apiURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json;api-version=3.0-preview.1", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        req.httpBody = body

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(MarketplaceResponse.self, from: data),
              let versions = decoded.results?.first?.extensions?.first?.versions else {
            return nil
        }

        var candidates: [(version: String, exact: Bool, url: String)] = []
        for v in versions {
            let tp = v.targetPlatform
            let exact = tp?.caseInsensitiveCompare(targetPlatform) == .orderedSame
            let universal = (tp == nil) || tp?.caseInsensitiveCompare("universal") == .orderedSame
            guard exact || universal else { continue }
            if let vsix = v.files?.first(where: { $0.assetType == "Microsoft.VisualStudio.Services.VSIXPackage" })?.source {
                candidates.append((v.version, exact, vsix))
            }
        }
        guard !candidates.isEmpty else { return nil }
        candidates.sort { a, b in
            let cmp = a.version.compare(b.version, options: .numeric)
            if cmp != .orderedSame { return cmp == .orderedDescending }
            return a.exact && !b.exact
        }
        let best = candidates[0]
        let safeName = "\(extId)-\(best.version)-\(best.exact ? targetPlatform : "universal").vsix"
        return (best.version, best.url, safeName)
    }

    func uninstallTraeExtension(id: String) async throws -> String {
        let (_, cliPath, _) = await SystemProbe.locateTraeCN()
        guard let cli = cliPath else {
            throw SoftwareInstallError.traeNotInstalled
        }
        let res = await ShellRunner.run(cli, arguments: ["--uninstall-extension", id])
        if !res.isSuccess {
            throw ShellError.commandFailed("卸载插件 \(id)", res.exitCode, res.combinedOutput)
        }
        return res.combinedOutput
    }

    func uninstallTraeCN() async throws {
        let (appPath, _, _) = await SystemProbe.locateTraeCN()
        guard let app = appPath else { return }
        try await removeAppBundle(at: app, extraCommands: [
            "if [ -L /usr/local/bin/trae-cn ]; then rm -f /usr/local/bin/trae-cn; fi"
        ])
    }

    func uninstallGit(gitPath: String) async throws {
        if gitPath.hasPrefix("/opt/homebrew/") || gitPath.hasPrefix("/usr/local/") {
            let brewBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
                ? "/opt/homebrew/bin/brew"
                : "/usr/local/bin/brew"
            let res = await ShellRunner.run(brewBin, arguments: ["uninstall", "git"])
            if !res.isSuccess {
                throw ShellError.commandFailed("brew uninstall git", res.exitCode, res.combinedOutput)
            }
        } else if FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools") {
            _ = try await ShellRunner.runWithAdminPrivileges(
                "rm -rf /Library/Developer/CommandLineTools",
                prompt: "VibeEnv 需要管理员授权以卸载 Apple 命令行开发者工具 (Git)"
            )
        } else {
            throw SoftwareInstallError.dmgMountFailed("当前 Git 来自 Xcode.app，如需移除请卸载 Xcode。")
        }
    }

    private func removeAppBundle(at appPath: String, extraCommands: [String] = []) async throws {
        let fm = FileManager.default
        if fm.isDeletableFile(atPath: appPath) && extraCommands.isEmpty {
            try fm.removeItem(atPath: appPath)
        } else {
            var cmds = ["rm -rf \(ShellRunner.shellQuote(appPath))"]
            cmds.append(contentsOf: extraCommands)
            _ = try await ShellRunner.runWithAdminPrivileges(
                cmds.joined(separator: " && "),
                prompt: "VibeEnv 需要管理员授权以卸载 \(URL(fileURLWithPath: appPath).lastPathComponent)"
            )
        }
    }

    private func installAppFromDMG(dmgURL: URL) async throws {
        let mountDir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeenv-dmg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mountDir) }

        let attach = await ShellRunner.run("/usr/bin/hdiutil", arguments: [
            "attach", dmgURL.path,
            "-nobrowse", "-quiet",
            "-mountpoint", mountDir.path
        ])
        guard attach.isSuccess else {
            throw SoftwareInstallError.dmgMountFailed(attach.combinedOutput)
        }
        defer {
            Task {
                _ = await ShellRunner.run("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet", "-force"])
            }
        }

        guard let appURL = findFirstAppBundle(in: mountDir) else {
            throw SoftwareInstallError.appNotFoundInArchive
        }
        try await installAppBundleToApplications(sourceApp: appURL, targetName: appURL.lastPathComponent)
    }

    private func findFirstAppBundle(in directory: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first(where: { $0.pathExtension.lowercased() == "app" })
    }

    private func installAppBundleToApplications(sourceApp: URL, targetName: String) async throws {
        let fm = FileManager.default
        let destSystem = URL(fileURLWithPath: "/Applications").appendingPathComponent(targetName)

        if fm.isWritableFile(atPath: "/Applications") {
            if fm.fileExists(atPath: destSystem.path) {
                try? fm.removeItem(at: destSystem)
            }
            try fm.copyItem(at: sourceApp, to: destSystem)
            _ = await ShellRunner.run("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", destSystem.path])
        } else {
            let cmd = [
                "rm -rf \(ShellRunner.shellQuote(destSystem.path))",
                "cp -R \(ShellRunner.shellQuote(sourceApp.path)) \(ShellRunner.shellQuote(destSystem.path))",
                "/usr/bin/xattr -dr com.apple.quarantine \(ShellRunner.shellQuote(destSystem.path)) || true"
            ].joined(separator: " && ")
            _ = try await ShellRunner.runWithAdminPrivileges(cmd, prompt: "VibeEnv 需要授权以安装 \(targetName) 到应用程序目录")
        }
    }

    // MARK: - Git (Apple Command Line Tools)

    func triggerGitInstall() async throws {
        let res = await ShellRunner.run("/usr/bin/xcode-select", arguments: ["--install"])
        if !res.isSuccess && !res.combinedOutput.contains("already installed") {
            throw ShellError.commandFailed("xcode-select --install", res.exitCode, res.combinedOutput)
        }
    }
}
