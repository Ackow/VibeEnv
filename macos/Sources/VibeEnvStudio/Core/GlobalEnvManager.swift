import Foundation

enum EnvManageError: LocalizedError {
    case unsupportedUninstall(String)
    case binaryNotFound(String)
    case extractionFailed(String)
    case brewDependencyBlocked(formula: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedUninstall(let msg): return msg
        case .binaryNotFound(let msg): return msg
        case .extractionFailed(let msg): return msg
        case .brewDependencyBlocked(let formula, let detail):
            return "\(formula) 正被其他 Homebrew 软件依赖：\n\(detail)"
        }
    }
}

private struct NodeIndexEntry: Decodable {
    let version: String
    let date: String?
    let lts: LTSValue?

    enum LTSValue: Decodable {
        case bool(Bool)
        case string(String)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let b = try? container.decode(Bool.self) {
                self = .bool(b)
            } else if let s = try? container.decode(String.self) {
                self = .string(s)
            } else {
                self = .bool(false)
            }
        }

        var label: String? {
            if case .string(let name) = self, !name.isEmpty {
                return "LTS (\(name))"
            }
            return nil
        }
    }
}

private struct NpmMirrorDirEntry: Decodable {
    let name: String
    let type: String?
}

final class GlobalEnvManager {
    static let shared = GlobalEnvManager()

    private let zshMarkerStart = "# >>> vibe-env-studio >>>"
    private let zshMarkerEnd = "# <<< vibe-env-studio <<<"

    private init() {}

    // MARK: - 拉取远程国内镜像版本清单

    func fetchRemotePythonVersions(installed: [InstalledVersion]) async -> [RemoteVersionItem] {
        let mirrors = orderedInstallerMirrors()
        let primary = mirrors[0]
        let backups = Array(mirrors.dropFirst())
        let installedVers = Set(installed.map(\.version))

        // 先放精选验证过的稳定版本（含课程推荐）
        var seen = Set<String>()
        var items: [RemoteVersionItem] = []

        for curated in MirrorManager.shared.config.curatedPythonVersions {
            seen.insert(curated.version)
            let url = "\(primary.pythonBaseUrl)/\(curated.version)/\(curated.pkgFile)"
            let fallbacks = backups.map { "\($0.pythonBaseUrl)/\(curated.version)/\(curated.pkgFile)" }
            items.append(RemoteVersionItem(
                id: "py:\(curated.version)",
                kind: .python,
                version: curated.version,
                tag: curated.tag,
                downloadUrl: url,
                fallbackUrls: fallbacks,
                fileName: curated.pkgFile,
                isInstalled: installedVers.contains(curated.version)
            ))
        }

        // 动态查询淘宝 npmmirror 补充更多 3.10+ 最新补丁版本
        if let listURL = URL(string: "https://registry.npmmirror.com/-/binary/python/") {
            var req = URLRequest(url: listURL)
            req.timeoutInterval = 8
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let entries = try? JSONDecoder().decode([NpmMirrorDirEntry].self, from: data) {
                let versions = entries
                    .map { $0.name.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
                    .filter { $0.range(of: #"^3\.(10|11|12|13|14)\.\d+$"#, options: .regularExpression) != nil }
                    .sorted { $0.compare($1, options: .numeric) == .orderedDescending }

                // 每个大版本最多再补 2 个最新补丁版
                var perMinorCount: [String: Int] = [:]
                for ver in versions where !seen.contains(ver) {
                    let minor = ver.split(separator: ".").prefix(2).joined(separator: ".")
                    if (perMinorCount[minor] ?? 0) >= 2 { continue }
                    perMinorCount[minor, default: 0] += 1
                    seen.insert(ver)

                    let pkgFile = "python-\(ver)-macos11.pkg"
                    let url = "\(primary.pythonBaseUrl)/\(ver)/\(pkgFile)"
                    let fallbacks = backups.map { "\($0.pythonBaseUrl)/\(ver)/\(pkgFile)" }
                    items.append(RemoteVersionItem(
                        id: "py:\(ver)",
                        kind: .python,
                        version: ver,
                        tag: nil,
                        downloadUrl: url,
                        fallbackUrls: fallbacks,
                        fileName: pkgFile,
                        isInstalled: installedVers.contains(ver)
                    ))
                }
            }
        }

        return items
    }

    func fetchRemoteNodeVersions(installed: [InstalledVersion]) async -> [RemoteVersionItem] {
        let mirrors = orderedInstallerMirrors()
        let primary = mirrors[0]
        let backups = Array(mirrors.dropFirst())
        let arch = SystemProbe.currentArchitecture() == "arm64" ? "arm64" : "x64"
        let installedVers = Set(installed.map(\.version))

        // 优先从国内镜像实时拉取 index.json
        for mirror in mirrors {
            guard let indexURL = URL(string: "\(mirror.nodeBaseUrl)/index.json") else { continue }
            var req = URLRequest(url: indexURL)
            req.timeoutInterval = 10
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let entries = try? JSONDecoder().decode([NodeIndexEntry].self, from: data) {
                var perMajorCount: [String: Int] = [:]
                var items: [RemoteVersionItem] = []

                for entry in entries {
                    // 严格过滤 alpha / beta / rc 预览版，只保留正式稳定版
                    guard entry.version.range(of: #"^v\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { continue }
                    let clean = entry.version.dropFirst()
                    guard let majorInt = Int(clean.split(separator: ".").first ?? ""), majorInt >= 18 else { continue }
                    let majorKey = "v\(majorInt)"
                    if (perMajorCount[majorKey] ?? 0) >= 3 { continue }
                    perMajorCount[majorKey, default: 0] += 1

                    let fileName = "node-\(entry.version)-darwin-\(arch).tar.gz"
                    let url = "\(primary.nodeBaseUrl)/\(entry.version)/\(fileName)"
                    let fallbacks = backups.map { "\($0.nodeBaseUrl)/\(entry.version)/\(fileName)" }
                    let tag: String? = (majorInt == 22 && perMajorCount[majorKey] == 1)
                        ? "LTS 推荐"
                        : entry.lts?.label

                    items.append(RemoteVersionItem(
                        id: "node:\(entry.version)",
                        kind: .node,
                        version: entry.version,
                        tag: tag,
                        downloadUrl: url,
                        fallbackUrls: fallbacks,
                        fileName: fileName,
                        isInstalled: installedVers.contains(entry.version)
                    ))
                    if items.count >= 16 { break }
                }
                items.sort { a, b in
                    let sa = a.tag == "LTS 推荐" ? 0 : ((a.tag?.hasPrefix("LTS") == true) ? 1 : 2)
                    let sb = b.tag == "LTS 推荐" ? 0 : ((b.tag?.hasPrefix("LTS") == true) ? 1 : 2)
                    return sa < sb
                }
                if !items.isEmpty { return items }
            }
        }

        // 网络受限时回退到内置精选版本
        return MirrorManager.shared.config.curatedNodeVersions.map { curated in
            let fileName = "node-\(curated.version)-darwin-\(arch).tar.gz"
            let url = "\(primary.nodeBaseUrl)/\(curated.version)/\(fileName)"
            let fallbacks = backups.map { "\($0.nodeBaseUrl)/\(curated.version)/\(fileName)" }
            return RemoteVersionItem(
                id: "node:\(curated.version)",
                kind: .node,
                version: curated.version,
                tag: curated.tag,
                downloadUrl: url,
                fallbackUrls: fallbacks,
                fileName: fileName,
                isInstalled: installedVers.contains(curated.version)
            )
        }
    }

    private func orderedInstallerMirrors() -> [InstallerMirror] {
        let active = MirrorManager.shared.activeInstallerMirror
        let others = MirrorManager.shared.config.installerMirrors.filter { $0.id != active.id }
        return [active] + others
    }

    // MARK: - 安装与全机切换 Python

    func installPython(
        item: RemoteVersionItem,
        setAsGlobalDefault: Bool,
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws {
        onStatus("正在从国内镜像下载 Python \(item.version)...", 0.0, nil)
        let pkgURL = try await DownloadEngine.shared.download(
            urls: [item.downloadUrl] + item.fallbackUrls,
            fileName: item.fileName
        ) { received, total, speed in
            let frac = total > 0 ? min(Double(received) / Double(total), 1.0) : nil
            let speedStr = speed > 0 ? "\(DownloadEngine.formatBytes(Int64(speed)))/s" : nil
            let detail = total > 0
                ? "下载 Python \(item.version): \(DownloadEngine.formatBytes(received)) / \(DownloadEngine.formatBytes(total))"
                : "下载 Python \(item.version): \(DownloadEngine.formatBytes(received))"
            onStatus(detail, frac, speedStr)
        }

        onStatus("正在安装 Python \(item.version) 到系统全机环境（需输入系统密码）...", nil, nil)

        let majorMinor = item.version.split(separator: ".").prefix(2).joined(separator: ".")
        let frameworkBin = "\(SystemProbe.pythonFrameworkRoot)/\(majorMinor)/bin"

        var commands: [String] = [
            "/usr/sbin/installer -pkg \(ShellRunner.shellQuote(pkgURL.path)) -target /"
        ]

        if setAsGlobalDefault {
            commands.append(contentsOf: buildSwitchPythonCommands(binDir: frameworkBin, majorMinor: majorMinor))
        }

        _ = try await ShellRunner.runWithAdminPrivileges(
            commands.joined(separator: " && "),
            prompt: "VibeEnv 需要管理员授权以全机安装 Python \(item.version)"
        )

        ensureUserShellPathPriority()
        try? MirrorManager.shared.applyPipMirror(MirrorManager.shared.activePipMirror)
    }

    func setGlobalPython(_ target: InstalledVersion) async throws {
        let commands = buildSwitchPythonCommands(binDir: target.binDirectory, majorMinor: target.majorMinor, explicitPython: target.executablePath)
        _ = try await ShellRunner.runWithAdminPrivileges(
            commands.joined(separator: " && "),
            prompt: "VibeEnv 需要管理员授权以将全机默认 Python 切换为 \(target.version)"
        )
        ensureUserShellPathPriority()
        try? MirrorManager.shared.applyPipMirror(MirrorManager.shared.activePipMirror)
    }

    func uninstallPython(_ target: InstalledVersion, ignoreDependencies: Bool = false) async throws {
        switch target.source {
        case .system:
            throw EnvManageError.unsupportedUninstall("系统自带的 /usr/bin/python3 受 macOS SIP 保护，不可卸载。")

        case .homebrew:
            let formula = URL(fileURLWithPath: target.rootDirectory).lastPathComponent
            let brewBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
                ? "/opt/homebrew/bin/brew"
                : "/usr/local/bin/brew"
            let args = ignoreDependencies ? ["uninstall", "--ignore-dependencies", formula] : ["uninstall", formula]
            let res = await ShellRunner.run(brewBin, arguments: args)
            if !res.isSuccess {
                let out = res.combinedOutput
                if !ignoreDependencies && (out.contains("--ignore-dependencies") || out.contains("required by")) {
                    throw EnvManageError.brewDependencyBlocked(formula: formula, detail: extractBrewDepReason(out))
                }
                throw ShellError.commandFailed("brew \(args.joined(separator: " "))", res.exitCode, out)
            }
            if target.isGlobalActive {
                try? await cleanupDanglingSymlinks(names: ["python3", "python", "pip3", "pip"])
            }

        case .officialFramework:
            guard target.rootDirectory.hasPrefix(SystemProbe.pythonFrameworkRoot + "/") else {
                throw EnvManageError.unsupportedUninstall("无效的 Python 目录：\(target.rootDirectory)")
            }
            let appFolder = "/Applications/Python \(target.majorMinor)"
            var cmds = [
                "rm -rf \(ShellRunner.shellQuote(target.rootDirectory))",
                "rm -rf \(ShellRunner.shellQuote(appFolder))"
            ]
            if target.isGlobalActive {
                cmds.append(contentsOf: danglingCleanupCommands(names: ["python3", "python", "pip3", "pip"]))
            }
            _ = try await ShellRunner.runWithAdminPrivileges(
                cmds.joined(separator: " && "),
                prompt: "VibeEnv 需要管理员授权以卸载全机 Python \(target.version)"
            )

        case .vibeManaged, .nvm:
            let cmd = "rm -rf \(ShellRunner.shellQuote(target.rootDirectory))"
            _ = try await ShellRunner.runWithAdminPrivileges(cmd, prompt: "VibeEnv 需要管理员授权以卸载 Python \(target.version)")
            if target.isGlobalActive {
                try? await cleanupDanglingSymlinks(names: ["python3", "python", "pip3", "pip"])
            }
        }
    }

    private func buildSwitchPythonCommands(binDir: String, majorMinor: String, explicitPython: String? = nil) -> [String] {
        let py3 = explicitPython ?? "\(binDir)/python3"
        let pip3 = "\(binDir)/pip3"
        let pipFallback = "\(binDir)/pip\(majorMinor)"
        return [
            "mkdir -p /usr/local/bin /etc/paths.d",
            "ln -sfn \(ShellRunner.shellQuote(py3)) /usr/local/bin/python3",
            "ln -sfn \(ShellRunner.shellQuote(py3)) /usr/local/bin/python",
            "if [ -x \(ShellRunner.shellQuote(pip3)) ]; then ln -sfn \(ShellRunner.shellQuote(pip3)) /usr/local/bin/pip3 && ln -sfn \(ShellRunner.shellQuote(pip3)) /usr/local/bin/pip; elif [ -x \(ShellRunner.shellQuote(pipFallback)) ]; then ln -sfn \(ShellRunner.shellQuote(pipFallback)) /usr/local/bin/pip3 && ln -sfn \(ShellRunner.shellQuote(pipFallback)) /usr/local/bin/pip; fi",
            "printf '/usr/local/bin\\n' > /etc/paths.d/00-vibe-env"
        ]
    }

    // MARK: - 安装与全机切换 Node.js

    func installNode(
        item: RemoteVersionItem,
        setAsGlobalDefault: Bool,
        onStatus: @escaping @Sendable (String, Double?, String?) -> Void
    ) async throws {
        onStatus("正在从淘宝/国内镜像下载 Node.js \(item.version)...", 0.0, nil)
        let archiveURL = try await DownloadEngine.shared.download(
            urls: [item.downloadUrl] + item.fallbackUrls,
            fileName: item.fileName
        ) { received, total, speed in
            let frac = total > 0 ? min(Double(received) / Double(total), 1.0) : nil
            let speedStr = speed > 0 ? "\(DownloadEngine.formatBytes(Int64(speed)))/s" : nil
            let detail = total > 0
                ? "下载 Node.js \(item.version): \(DownloadEngine.formatBytes(received)) / \(DownloadEngine.formatBytes(total))"
                : "下载 Node.js \(item.version): \(DownloadEngine.formatBytes(received))"
            onStatus(detail, frac, speedStr)
        }

        onStatus("正在解压并部署 Node.js \(item.version) 到全机目录...", nil, nil)
        let targetDir = "\(SystemProbe.managedNodeRoot)/\(item.version)"
        let targetBin = "\(targetDir)/bin"

        var commands: [String] = [
            "mkdir -p \(ShellRunner.shellQuote(targetDir))",
            "rm -rf \(ShellRunner.shellQuote(targetDir))/*",
            "/usr/bin/tar -xzf \(ShellRunner.shellQuote(archiveURL.path)) --strip-components=1 -C \(ShellRunner.shellQuote(targetDir))"
        ]

        if setAsGlobalDefault {
            commands.append(contentsOf: buildSwitchNodeCommands(binDir: targetBin))
        }

        _ = try await ShellRunner.runWithAdminPrivileges(
            commands.joined(separator: " && "),
            prompt: "VibeEnv 需要管理员授权以全机安装 Node.js \(item.version)"
        )

        ensureUserShellPathPriority()
        try? MirrorManager.shared.applyNpmMirror(MirrorManager.shared.activeNpmMirror)
    }

    func setGlobalNode(_ target: InstalledVersion) async throws {
        let commands = buildSwitchNodeCommands(binDir: target.binDirectory)
        _ = try await ShellRunner.runWithAdminPrivileges(
            commands.joined(separator: " && "),
            prompt: "VibeEnv 需要管理员授权以将全机默认 Node.js 切换为 \(target.version)"
        )
        ensureUserShellPathPriority()
        try? MirrorManager.shared.applyNpmMirror(MirrorManager.shared.activeNpmMirror)
    }

    func uninstallNode(_ target: InstalledVersion, ignoreDependencies: Bool = false) async throws {
        switch target.source {
        case .vibeManaged:
            guard target.rootDirectory.hasPrefix(SystemProbe.managedNodeRoot + "/") else {
                throw EnvManageError.unsupportedUninstall("无效的 Node.js 目录：\(target.rootDirectory)")
            }
            var cmds = ["rm -rf \(ShellRunner.shellQuote(target.rootDirectory))"]
            if target.isGlobalActive {
                cmds.append(contentsOf: danglingCleanupCommands(names: ["node", "npm", "npx", "corepack"]))
            }
            _ = try await ShellRunner.runWithAdminPrivileges(
                cmds.joined(separator: " && "),
                prompt: "VibeEnv 需要管理员授权以卸载 Node.js \(target.version)"
            )

        case .homebrew:
            let formula = URL(fileURLWithPath: target.rootDirectory).lastPathComponent
            let brewBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
                ? "/opt/homebrew/bin/brew"
                : "/usr/local/bin/brew"
            let args = ignoreDependencies ? ["uninstall", "--ignore-dependencies", formula] : ["uninstall", formula]
            let res = await ShellRunner.run(brewBin, arguments: args)
            if !res.isSuccess {
                let out = res.combinedOutput
                if !ignoreDependencies && (out.contains("--ignore-dependencies") || out.contains("required by")) {
                    throw EnvManageError.brewDependencyBlocked(formula: formula, detail: extractBrewDepReason(out))
                }
                throw ShellError.commandFailed("brew \(args.joined(separator: " "))", res.exitCode, out)
            }
            if target.isGlobalActive {
                try? await cleanupDanglingSymlinks(names: ["node", "npm", "npx", "corepack"])
            }

        case .nvm:
            let nvmRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".nvm/versions/node").path
            guard target.rootDirectory.hasPrefix(nvmRoot + "/") else {
                throw EnvManageError.unsupportedUninstall("无效的 NVM 目录：\(target.rootDirectory)")
            }
            try FileManager.default.removeItem(atPath: target.rootDirectory)
            if target.isGlobalActive {
                try? await cleanupDanglingSymlinks(names: ["node", "npm", "npx", "corepack"])
            }

        case .officialFramework:
            let cmds = [
                "rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack",
                "rm -rf /usr/local/lib/node_modules /usr/local/include/node"
            ]
            _ = try await ShellRunner.runWithAdminPrivileges(
                cmds.joined(separator: " && "),
                prompt: "VibeEnv 需要管理员授权以卸载全机 Node.js \(target.version)"
            )

        case .system:
            throw EnvManageError.unsupportedUninstall("系统受保护路径不可卸载")
        }
    }

    private func extractBrewDepReason(_ output: String) -> String {
        let lines = output.components(separatedBy: .newlines).filter {
            $0.contains("required by") || $0.contains("Refusing to uninstall")
        }
        return lines.isEmpty ? output.trimmingCharacters(in: .whitespacesAndNewlines) : lines.joined(separator: "\n")
    }

    private func danglingCleanupCommands(names: [String]) -> [String] {
        names.map { name in
            "if [ -L /usr/local/bin/\(name) ] && [ ! -e /usr/local/bin/\(name) ]; then rm -f /usr/local/bin/\(name); fi"
        }
    }

    private func cleanupDanglingSymlinks(names: [String]) async throws {
        let cmds = danglingCleanupCommands(names: names)
        _ = try await ShellRunner.runWithAdminPrivileges(
            cmds.joined(separator: " && "),
            prompt: "VibeEnv 需要管理员授权以清理悬空的全局命令软链"
        )
    }

    private func buildSwitchNodeCommands(binDir: String) -> [String] {
        let cmds = [
            "mkdir -p /usr/local/bin /etc/paths.d",
            "ln -sfn \(ShellRunner.shellQuote(binDir + "/node")) /usr/local/bin/node",
            "ln -sfn \(ShellRunner.shellQuote(binDir + "/npm")) /usr/local/bin/npm",
            "ln -sfn \(ShellRunner.shellQuote(binDir + "/npx")) /usr/local/bin/npx",
            "if [ -x \(ShellRunner.shellQuote(binDir + "/corepack")) ]; then ln -sfn \(ShellRunner.shellQuote(binDir + "/corepack")) /usr/local/bin/corepack; fi",
            "printf '/usr/local/bin\\n' > /etc/paths.d/00-vibe-env"
        ]
        // 同步处理 /opt/homebrew/bin 同名覆盖问题不破坏 brew，通过 shell PATH 优先 /usr/local/bin 解决
        return cmds
    }

    // MARK: - 修复与维护全机 PATH 优先级

    func repairGlobalPathPriority() async throws {
        let cmd = "mkdir -p /usr/local/bin /etc/paths.d && printf '/usr/local/bin\\n' > /etc/paths.d/00-vibe-env"
        _ = try await ShellRunner.runWithAdminPrivileges(
            cmd,
            prompt: "VibeEnv 需要管理员授权以配置全机 /etc/paths.d/00-vibe-env"
        )
        ensureUserShellPathPriority()
    }

    /// 幂等写入 ~/.zshrc 与 ~/.bash_profile，保证交互终端优先命中 /usr/local/bin
    func ensureUserShellPathPriority() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let block = """
        \(zshMarkerStart)
        export PATH="/usr/local/bin:$PATH"
        \(zshMarkerEnd)
        """

        for fileName in [".zshrc", ".bash_profile"] {
            let fileURL = home.appendingPathComponent(fileName)
            var content = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""

            if let startRange = content.range(of: zshMarkerStart),
               let endRange = content.range(of: zshMarkerEnd),
               startRange.lowerBound <= endRange.upperBound {
                content.replaceSubrange(startRange.lowerBound..<endRange.upperBound, with: block)
            } else {
                if !content.isEmpty && !content.hasSuffix("\n") {
                    content += "\n"
                }
                content += "\n" + block + "\n"
            }
            try? content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    /// 打开 macOS 原生 Terminal 验证当前全机环境
    func openVerificationTerminal(for kind: RuntimeKind) async {
        let cmd: String
        switch kind {
        case .python:
            cmd = "echo '=== 全机 Python 环境验证 ===' && which python3 && python3 --version && pip3 --version && pip3 config get global.index-url"
        case .node:
            cmd = "echo '=== 全机 Node.js 环境验证 ===' && which node && node -v && npm -v && npm config get registry"
        }
        let escaped = cmd.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """
        _ = await ShellRunner.run("/usr/bin/osascript", arguments: ["-e", script])
    }
}
