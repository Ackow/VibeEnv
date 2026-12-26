import Foundation

final class MirrorManager {
    static let shared = MirrorManager()

    private let defaultsKeyPip = "vibeenv.mirror.pip"
    private let defaultsKeyNpm = "vibeenv.mirror.npm"
    private let defaultsKeyInstaller = "vibeenv.mirror.installer"
    private let defaultsKeyBootstrapped = "vibeenv.mirror.bootstrapped.v1"

    let config: AppDefaults

    private init() {
        let hotDefaults = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("VibeEnv/hot-resources/defaults.json")
        if let hotURL = hotDefaults,
           FileManager.default.fileExists(atPath: hotURL.path),
           let data = try? Data(contentsOf: hotURL),
           let decoded = try? JSONDecoder().decode(AppDefaults.self, from: data) {
            self.config = decoded
        } else if let url = ResourceLocator.url(forResource: "defaults", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(AppDefaults.self, from: data) {
            self.config = decoded
        } else {
            fatalError("无法加载内置 defaults.json 配置文件")
        }
    }

    var selectedPipMirrorId: String {
        get { UserDefaults.standard.string(forKey: defaultsKeyPip) ?? config.pipMirrors.first?.id ?? "tsinghua" }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKeyPip) }
    }

    var selectedNpmMirrorId: String {
        get { UserDefaults.standard.string(forKey: defaultsKeyNpm) ?? config.npmMirrors.first?.id ?? "npmmirror" }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKeyNpm) }
    }

    var selectedInstallerMirrorId: String {
        get { UserDefaults.standard.string(forKey: defaultsKeyInstaller) ?? config.installerMirrors.first?.id ?? "npmmirror" }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKeyInstaller) }
    }

    var activePipMirror: PipMirror {
        config.pipMirrors.first(where: { $0.id == selectedPipMirrorId }) ?? config.pipMirrors[0]
    }

    var activeNpmMirror: NpmMirror {
        config.npmMirrors.first(where: { $0.id == selectedNpmMirrorId }) ?? config.npmMirrors[0]
    }

    var activeInstallerMirror: InstallerMirror {
        config.installerMirrors.first(where: { $0.id == selectedInstallerMirrorId }) ?? config.installerMirrors[0]
    }

    /// 首次启动自动写入默认国内镜像（清华 pip + 淘宝 npm）
    func ensureDefaultMirrorsWrittenIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: defaultsKeyBootstrapped) else { return }
        try? applyPipMirror(activePipMirror)
        try? applyNpmMirror(activeNpmMirror)
        UserDefaults.standard.set(true, forKey: defaultsKeyBootstrapped)
    }

    /// 写入用户级 pip.conf（立即生效，无需密码）
    func applyPipMirror(_ mirror: PipMirror) throws {
        selectedPipMirrorId = mirror.id
        let home = FileManager.default.homeDirectoryForCurrentUser
        let pipDir = home.appendingPathComponent(".config/pip", isDirectory: true)
        try FileManager.default.createDirectory(at: pipDir, withIntermediateDirectories: true)

        let content = """
        # Managed by VibeEnv Studio (\(mirror.name))
        [global]
        index-url = \(mirror.indexUrl)
        timeout = 60

        [install]
        trusted-host = \(mirror.trustedHost)
        """
        try content.write(to: pipDir.appendingPathComponent("pip.conf"), atomically: true, encoding: .utf8)

        // 兼容旧路径 ~/.pip/pip.conf（如存在则同步更新，避免旧配置覆盖新配置）
        let legacyPip = home.appendingPathComponent(".pip/pip.conf")
        if FileManager.default.fileExists(atPath: legacyPip.path) {
            try content.write(to: legacyPip, atomically: true, encoding: .utf8)
        }
    }

    /// 同步写入全机所有用户的 pip.conf（/Library/Application Support/pip/pip.conf）
    func applyPipMirrorSystemWide(_ mirror: PipMirror) async throws {
        try applyPipMirror(mirror)
        let content = """
        # Managed by VibeEnv Studio (\(mirror.name))
        [global]
        index-url = \(mirror.indexUrl)
        timeout = 60

        [install]
        trusted-host = \(mirror.trustedHost)
        """
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("vibeenv-pip.conf")
        try content.write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let targetDir = "/Library/Application Support/pip"
        let cmd = "mkdir -p \(ShellRunner.shellQuote(targetDir)) && cp \(ShellRunner.shellQuote(tempFile.path)) \(ShellRunner.shellQuote(targetDir + "/pip.conf")) && chmod 644 \(ShellRunner.shellQuote(targetDir + "/pip.conf"))"
        _ = try await ShellRunner.runWithAdminPrivileges(cmd, prompt: "VibeEnv 需要授权以将 pip 国内镜像写入全机配置")
    }

    /// 写入 ~/.npmrc（保留用户的其他认证或配置行，只更新镜像相关字段）
    func applyNpmMirror(_ mirror: NpmMirror) throws {
        selectedNpmMirrorId = mirror.id
        let npmrcURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".npmrc")

        let managedKeys = ["registry=", "electron_mirror=", "disturl="]
        var preservedLines: [String] = []

        if let existing = try? String(contentsOf: npmrcURL, encoding: .utf8) {
            for line in existing.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("# Managed by VibeEnv Studio") {
                    continue
                }
                if managedKeys.contains(where: { trimmed.hasPrefix($0) }) {
                    continue
                }
                preservedLines.append(line)
            }
        }

        var outputLines: [String] = [
            "# Managed by VibeEnv Studio (\(mirror.name))",
            "registry=\(mirror.registry)"
        ]
        if !mirror.electronMirror.isEmpty {
            outputLines.append("electron_mirror=\(mirror.electronMirror)")
        }
        if !mirror.distUrl.isEmpty {
            outputLines.append("disturl=\(mirror.distUrl)")
        }
        outputLines.append(contentsOf: preservedLines)

        let finalContent = outputLines.joined(separator: "\n") + "\n"
        try finalContent.write(to: npmrcURL, atomically: true, encoding: .utf8)
    }

    /// 真实读取命令行当前生效的 pip 源和 npm 源
    func readLiveMirrorSettings() async -> (pipUrl: String?, npmRegistry: String?) {
        async let pipTask = ShellRunner.runZsh("pip3 config get global.index-url 2>/dev/null || pip config get global.index-url 2>/dev/null")
        async let npmTask = ShellRunner.runZsh("npm config get registry 2>/dev/null")

        let (pipRes, npmRes) = await (pipTask, npmTask)
        var pipUrl = pipRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if pipUrl.isEmpty {
            // 若还没装 pip，直接读已写入的配置文件
            let conf = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/pip/pip.conf")
            if let text = try? String(contentsOf: conf, encoding: .utf8),
               let line = text.components(separatedBy: .newlines).first(where: { $0.contains("index-url") }) {
                pipUrl = line.components(separatedBy: "=").last?.trimmingCharacters(in: .whitespaces) ?? ""
            }
        }

        var npmUrl = npmRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if npmUrl.isEmpty || npmUrl == "undefined" {
            let npmrc = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".npmrc")
            if let text = try? String(contentsOf: npmrc, encoding: .utf8),
               let line = text.components(separatedBy: .newlines).first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("registry=") }) {
                npmUrl = line.components(separatedBy: "=").last?.trimmingCharacters(in: .whitespaces) ?? ""
            }
        }

        return (pipUrl.isEmpty ? nil : pipUrl, npmUrl.isEmpty ? nil : npmUrl)
    }

    /// 并发测速国内镜像延迟
    func testAllMirrorLatencies() async -> [MirrorLatency] {
        let targets: [(id: String, name: String, url: String)] = [
            ("pip-tsinghua", "pip · 清华大学", "https://pypi.tuna.tsinghua.edu.cn/simple/"),
            ("pip-aliyun", "pip · 阿里云", "https://mirrors.aliyun.com/pypi/simple/"),
            ("npm-taobao", "npm & 二进制 · 淘宝 npmmirror", "https://registry.npmmirror.com/"),
            ("huawei", "安装包 · 华为云镜像", "https://mirrors.huaweicloud.com/python/"),
            ("trae-api", "Trae CN · 官方版本接口", config.traeCn.versionApiUrl),
            ("trae-cdn", "Trae CN · 官网 trae.cn", config.traeCn.officialUrl)
        ]

        return await withTaskGroup(of: MirrorLatency.self) { group in
            for target in targets {
                group.addTask {
                    await self.probeLatency(id: target.id, name: target.name, urlString: target.url)
                }
            }
            var results: [MirrorLatency] = []
            for await item in group {
                results.append(item)
            }
            return targets.compactMap { t in results.first(where: { $0.id == t.id }) }
        }
    }

    private func probeLatency(id: String, name: String, urlString: String) async -> MirrorLatency {
        guard let url = URL(string: urlString) else {
            return MirrorLatency(id: id, name: name, url: urlString, latencyMs: nil, reachable: false)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 8
        let start = Date()
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ok = (200...499).contains(code)
            return MirrorLatency(id: id, name: name, url: urlString, latencyMs: ok ? ms : nil, reachable: ok)
        } catch {
            return MirrorLatency(id: id, name: name, url: urlString, latencyMs: nil, reachable: false)
        }
    }
}
