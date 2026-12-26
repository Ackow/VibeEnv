import AppKit
import Foundation

enum UpdateError: LocalizedError {
    case notConfigured
    case manifestFetchFailed
    case noDownloadUrl
    case invalidPackage(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置更新仓库地址（请在 defaults.json 或发布工作流中配置 Gitee/GitHub 仓库）。"
        case .manifestFetchFailed:
            return "无法连接到 Gitee / GitHub 更新清单，请检查网络或稍后再试。"
        case .noDownloadUrl:
            return "远程更新清单中未包含当前平台的安装包链接，请前往发布页手动下载。"
        case .invalidPackage(let msg):
            return "下载的更新文件校验未通过：\(msg)"
        }
    }
}

final class UpdateManager {
    static let shared = UpdateManager()
    private init() {}

    private let hotResourcesVersionKey = "vibeenv.hot_resources.version"

    var hotResourcesDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("VibeEnv/hot-resources", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var currentAppVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty {
            return v
        }
        return MirrorManager.shared.config.appVersion ?? "1.0.0"
    }

    var currentResourcesVersion: String {
        if let hot = UserDefaults.standard.string(forKey: hotResourcesVersionKey), !hot.isEmpty {
            return hot
        }
        return MirrorManager.shared.config.resourcesVersion ?? "2026.12.26"
    }

    /// 优先返回本地热更新资源文件；若未热更新则回退到 App 内置资源
    func resolveResourceURL(name: String, ext: String) -> URL? {
        let hotURL = hotResourcesDirectory.appendingPathComponent("\(name).\(ext)")
        if FileManager.default.fileExists(atPath: hotURL.path) {
            return hotURL
        }
        return ResourceLocator.url(forResource: name, withExtension: ext)
    }

    /// 按 Gitee Raw → jsDelivr 国内镜像 → GitHub Raw 顺序拉取 latest.json
    func checkForUpdates() async throws -> UpdateCheckResult {
        guard let cfg = MirrorManager.shared.config.update, !cfg.manifestUrls.isEmpty else {
            throw UpdateError.notConfigured
        }
        if cfg.manifestUrls.allSatisfy({ $0.contains("YOUR_GITHUB_USER") || $0.contains("YOUR_GITEE_USER") }) {
            throw UpdateError.notConfigured
        }

        let decoder = JSONDecoder()
        let ts = Int(Date().timeIntervalSince1970)
        var best: UpdateCheckResult?

        for rawUrl in cfg.manifestUrls {
            guard !rawUrl.contains("YOUR_GITHUB_USER"), !rawUrl.contains("YOUR_GITEE_USER") else { continue }
            let sep = rawUrl.contains("?") ? "&" : "?"
            guard let url = URL(string: "\(rawUrl)\(sep)_t=\(ts)") else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            req.setValue("VibeEnv/\(currentAppVersion)", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let manifest = try? decoder.decode(RemoteUpdateManifest.self, from: data) {
                let hasApp = compareVersions(manifest.appVersion, currentAppVersion) > 0
                let hasRes = compareVersions(manifest.resourcesVersion, currentResourcesVersion) > 0
                let candidate = UpdateCheckResult(
                    manifest: manifest,
                    sourceUrl: rawUrl,
                    hasAppUpdate: hasApp,
                    hasResourceUpdate: hasRes
                )
                if let currentBest = best {
                    let cmp = compareVersions(manifest.appVersion, currentBest.manifest.appVersion)
                    if cmp > 0 || (cmp == 0 && compareVersions(manifest.resourcesVersion, currentBest.manifest.resourcesVersion) > 0) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
                if hasApp {
                    return candidate
                }
            }
        }
        if let best { return best }
        throw UpdateError.manifestFetchFailed
    }

    /// 热更新课程资源与默认环境清单（免重启生效）
    func applyResourceHotUpdate(
        manifest: RemoteUpdateManifest,
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws {
        guard let bundle = manifest.resources else {
            throw UpdateError.noDownloadUrl
        }
        let pairs: [(RemoteAssetSpec?, String)] = [
            (bundle.defaults, "defaults.json"),
            (bundle.starter, "tuantuan-starter.zip"),
            (bundle.completeMac, "tuantuan-complete.zip"),
            (bundle.promptSheet, "tuantuan-prompt-sheet.html")
        ]

        let valid = pairs.compactMap { spec, target -> (RemoteAssetSpec, String)? in
            guard let s = spec, !s.urls.isEmpty else { return nil }
            return (s, target)
        }
        guard !valid.isEmpty else { throw UpdateError.noDownloadUrl }

        let fm = FileManager.default
        for (idx, item) in valid.enumerated() {
            let (spec, targetName) = item
            onStatus("正在热更新 (\(idx + 1)/\(valid.count))：\(targetName)...", nil, nil)
            let downloaded = try await downloadWithFallback(spec: spec) { detail, frac, spd in
                onStatus("热更新 \(targetName)：\(detail)", frac, spd)
            }
            if targetName.hasSuffix(".zip") && !isValidZipFile(downloaded) {
                throw UpdateError.invalidPackage("\(targetName) 不是有效的 ZIP 文件（可能被登录页拦截）")
            }
            let dest = hotResourcesDirectory.appendingPathComponent(targetName)
            if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
            try fm.copyItem(at: downloaded, to: dest)
        }

        UserDefaults.standard.set(manifest.resourcesVersion, forKey: hotResourcesVersionKey)
    }

    /// 下载并替换当前 VibeEnv.app 本体后自动重启
    func applyAppUpdate(
        manifest: RemoteUpdateManifest,
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws {
        guard let spec = manifest.macos, !spec.urls.isEmpty else {
            throw UpdateError.noDownloadUrl
        }
        let zipURL = try await downloadWithFallback(spec: spec) { detail, frac, spd in
            onStatus("下载 VibeEnv v\(manifest.appVersion)：\(detail)", frac, spd)
        }
        guard isValidZipFile(zipURL) else {
            throw UpdateError.invalidPackage("下载的 macOS 更新包不是有效 ZIP 文件")
        }

        onStatus("正在解压新版 VibeEnv.app...", nil, nil)
        let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeenv-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let unzip = await ShellRunner.run("/usr/bin/ditto", arguments: ["-xk", zipURL.path, stageDir.path])
        guard unzip.isSuccess else {
            throw UpdateError.invalidPackage(unzip.combinedOutput)
        }

        let items = (try? FileManager.default.contentsOfDirectory(at: stageDir, includingPropertiesForKeys: nil)) ?? []
        guard let newApp = items.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw UpdateError.invalidPackage("更新包中未找到 VibeEnv.app")
        }

        let currentApp = Bundle.main.bundleURL
        guard currentApp.pathExtension.lowercased() == "app" else {
            // 调试运行模式下直接打开解压目录
            _ = await MainActor.run { NSWorkspace.shared.selectFile(newApp.path, inFileViewerRootedAtPath: stageDir.path) }
            return
        }

        onStatus("正在替换并重启 VibeEnv...", nil, nil)
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptPath = FileManager.default.temporaryDirectory.appendingPathComponent("vibeenv-selfupdate.sh").path
        let script = """
        #!/bin/zsh
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf \(ShellRunner.shellQuote(currentApp.path))
        mv \(ShellRunner.shellQuote(newApp.path)) \(ShellRunner.shellQuote(currentApp.path))
        /usr/bin/xattr -dr com.apple.quarantine \(ShellRunner.shellQuote(currentApp.path)) 2>/dev/null || true
        /usr/bin/open \(ShellRunner.shellQuote(currentApp.path))
        rm -rf \(ShellRunner.shellQuote(stageDir.path))
        rm -f \(ShellRunner.shellQuote(scriptPath))
        """
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        _ = await ShellRunner.run("/bin/chmod", arguments: ["+x", scriptPath])

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [scriptPath]
        try p.run()

        await MainActor.run {
            NSApp.terminate(nil)
        }
    }

    private func downloadWithFallback(
        spec: RemoteAssetSpec,
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws -> URL {
        let prefixes = MirrorManager.shared.config.update?.githubProxyPrefixes ?? []
        var urls: [String] = []
        for u in spec.urls {
            urls.append(u)
            if u.hasPrefix("https://github.com/") {
                for p in prefixes where !p.isEmpty {
                    let proxied = p + u
                    if !urls.contains(proxied) { urls.append(proxied) }
                }
            }
        }
        let sha = (spec.sha256 ?? "").isEmpty ? nil : spec.sha256
        return try await DownloadEngine.shared.download(
            urls: urls,
            fileName: spec.fileName,
            expectedSha256: sha
        ) { received, total, speed in
            let frac = total > 0 ? min(Double(received) / Double(total), 1.0) : nil
            let spd = speed > 0 ? "\(DownloadEngine.formatBytes(Int64(speed)))/s" : nil
            let detail = total > 0
                ? "\(DownloadEngine.formatBytes(received)) / \(DownloadEngine.formatBytes(total))"
                : "\(DownloadEngine.formatBytes(received))"
            onStatus(detail, frac, spd)
        }
    }

    private func isValidZipFile(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let header = fh.readData(ofLength: 2)
        return header.count == 2 && header[0] == 0x50 && header[1] == 0x4B // PK
    }

    func compareVersions(_ a: String, _ b: String) -> Int {
        let pa = a.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0) ?? 0 }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb ? 1 : -1 }
        }
        return 0
    }
}
