import Foundation

enum SystemProbe {
    static let managedNodeRoot = "/usr/local/lib/nodejs"
    static let pythonFrameworkRoot = "/Library/Frameworks/Python.framework/Versions"

    static func currentArchitecture() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let machine = withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        return machine == "arm64" ? "arm64" : "x86_64"
    }

    static func macOSVersionString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func resolveRealPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// 扫描全机所有已安装的 Python 版本
    static func scanPythonInstallations() async -> (list: [InstalledVersion], activeVersion: String?, activePath: String?) {
        let whichRes = await ShellRunner.runZsh("command -v python3 || command -v python")
        let rawActivePath = whichRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeRealPath = rawActivePath.isEmpty ? nil : resolveRealPath(rawActivePath)

        var activeVersion: String?
        if !rawActivePath.isEmpty {
            let verRes = await ShellRunner.run(rawActivePath, arguments: ["--version"])
            activeVersion = parseVersionNumber(from: verRes.combinedOutput)
        }

        var candidates: [(exec: String, binDir: String, rootDir: String, source: InstallSourceKind)] = []
        let fm = FileManager.default

        // 1. 官方全机 Framework (/Library/Frameworks/Python.framework/Versions/3.xx)
        if let dirs = try? fm.contentsOfDirectory(atPath: pythonFrameworkRoot) {
            for dir in dirs where dir != "Current" && !dir.hasPrefix(".") {
                let root = "\(pythonFrameworkRoot)/\(dir)"
                let binDir = "\(root)/bin"
                let py3 = "\(binDir)/python3"
                if fm.isExecutableFile(atPath: py3) {
                    candidates.append((py3, binDir, root, .officialFramework))
                }
            }
        }

        // 2. Homebrew Python
        for brewOpt in ["/opt/homebrew/opt", "/usr/local/opt"] {
            if let dirs = try? fm.contentsOfDirectory(atPath: brewOpt) {
                for dir in dirs where dir.hasPrefix("python@") {
                    let root = "\(brewOpt)/\(dir)"
                    let binDir = "\(root)/bin"
                    let py3 = "\(binDir)/python3"
                    if fm.isExecutableFile(atPath: py3) {
                        candidates.append((py3, binDir, root, .homebrew))
                    }
                }
            }
        }

        // 3. 系统自带 (/usr/bin/python3)
        if fm.isExecutableFile(atPath: "/usr/bin/python3") {
            candidates.append(("/usr/bin/python3", "/usr/bin", "/usr", .system))
        }

        var seenRealPaths = Set<String>()
        var results: [InstalledVersion] = []

        for item in candidates {
            let realExec = resolveRealPath(item.exec)
            guard !seenRealPaths.contains(realExec) else { continue }
            seenRealPaths.insert(realExec)

            let verRes = await ShellRunner.run(item.exec, arguments: ["--version"])
            guard verRes.isSuccess, let ver = parseVersionNumber(from: verRes.combinedOutput) else { continue }

            let majorMinor = ver.split(separator: ".").prefix(2).joined(separator: ".")
            let isActive = (activeRealPath == realExec)
            results.append(InstalledVersion(
                id: "py:\(realExec)",
                kind: .python,
                version: ver,
                majorMinor: majorMinor,
                executablePath: item.exec,
                binDirectory: item.binDir,
                rootDirectory: item.rootDir,
                source: item.source,
                isGlobalActive: isActive
            ))
        }

        results.sort { lhs, rhs in
            if lhs.isGlobalActive != rhs.isGlobalActive { return lhs.isGlobalActive }
            return lhs.version.compare(rhs.version, options: .numeric) == .orderedDescending
        }

        return (results, activeVersion, rawActivePath.isEmpty ? nil : rawActivePath)
    }

    /// 扫描全机所有已安装的 Node.js 版本
    static func scanNodeInstallations() async -> (list: [InstalledVersion], activeVersion: String?, activePath: String?) {
        let whichRes = await ShellRunner.runZsh("command -v node")
        let rawActivePath = whichRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeRealPath = rawActivePath.isEmpty ? nil : resolveRealPath(rawActivePath)

        var activeVersion: String?
        if !rawActivePath.isEmpty {
            let verRes = await ShellRunner.run(rawActivePath, arguments: ["-v"])
            activeVersion = verRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var candidates: [(exec: String, binDir: String, rootDir: String, source: InstallSourceKind)] = []
        let fm = FileManager.default

        // 1. 本助手全机托管目录 (/usr/local/lib/nodejs/v22.x.x)
        if let dirs = try? fm.contentsOfDirectory(atPath: managedNodeRoot) {
            for dir in dirs where dir.hasPrefix("v") {
                let root = "\(managedNodeRoot)/\(dir)"
                let binDir = "\(root)/bin"
                let nodeBin = "\(binDir)/node"
                if fm.isExecutableFile(atPath: nodeBin) {
                    candidates.append((nodeBin, binDir, root, .vibeManaged))
                }
            }
        }

        // 2. Homebrew Node
        for brewOpt in ["/opt/homebrew/opt", "/usr/local/opt"] {
            if let dirs = try? fm.contentsOfDirectory(atPath: brewOpt) {
                for dir in dirs where dir == "node" || dir.hasPrefix("node@") {
                    let root = "\(brewOpt)/\(dir)"
                    let binDir = "\(root)/bin"
                    let nodeBin = "\(binDir)/node"
                    if fm.isExecutableFile(atPath: nodeBin) {
                        candidates.append((nodeBin, binDir, root, .homebrew))
                    }
                }
            }
        }

        // 3. 已有 NVM 版本（纳管展示）
        let nvmDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".nvm/versions/node").path
        if let dirs = try? fm.contentsOfDirectory(atPath: nvmDir) {
            for dir in dirs where dir.hasPrefix("v") {
                let root = "\(nvmDir)/\(dir)"
                let binDir = "\(root)/bin"
                let nodeBin = "\(binDir)/node"
                if fm.isExecutableFile(atPath: nodeBin) {
                    candidates.append((nodeBin, binDir, root, .nvm))
                }
            }
        }

        // 4. 其它 /usr/local/bin/node、/opt/homebrew/bin/node 或 PATH 中自定义路径
        var extraNodes = ["/usr/local/bin/node", "/opt/homebrew/bin/node"]
        if !rawActivePath.isEmpty {
            extraNodes.append(rawActivePath)
        }
        for path in extraNodes {
            if fm.isExecutableFile(atPath: path) {
                let real = resolveRealPath(path)
                let binDir = URL(fileURLWithPath: real).deletingLastPathComponent().path
                let rootDir = URL(fileURLWithPath: binDir).deletingLastPathComponent().path
                candidates.append((real, binDir, rootDir, .officialFramework))
            }
        }

        var seenRealPaths = Set<String>()
        var results: [InstalledVersion] = []

        for item in candidates {
            let realExec = resolveRealPath(item.exec)
            guard !seenRealPaths.contains(realExec) else { continue }
            seenRealPaths.insert(realExec)

            let verRes = await ShellRunner.run(item.exec, arguments: ["-v"])
            let ver = verRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard verRes.isSuccess, ver.hasPrefix("v") else { continue }

            let clean = ver.dropFirst()
            let major = clean.split(separator: ".").first.map(String.init) ?? ""
            let isActive = (activeRealPath == realExec)
            results.append(InstalledVersion(
                id: "node:\(realExec)",
                kind: .node,
                version: ver,
                majorMinor: "v\(major)",
                executablePath: item.exec,
                binDirectory: item.binDir,
                rootDirectory: item.rootDir,
                source: item.source,
                isGlobalActive: isActive
            ))
        }

        results.sort { lhs, rhs in
            if lhs.isGlobalActive != rhs.isGlobalActive { return lhs.isGlobalActive }
            return lhs.version.compare(rhs.version, options: .numeric) == .orderedDescending
        }

        return (results, activeVersion, rawActivePath.isEmpty ? nil : rawActivePath)
    }

    /// 定位 Trae CN App 和内置 `trae-cn` CLI（不依赖终端环境变量）
    static func locateTraeCN() async -> (appPath: String?, cliPath: String?, version: String?) {
        let fm = FileManager.default
        let appCandidates = [
            "/Applications/Trae CN.app",
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Trae CN.app").path
        ]

        var foundApp: String?
        var foundCli: String?

        for app in appCandidates where fm.fileExists(atPath: app) {
            foundApp = app
            let cli = "\(app)/Contents/Resources/app/bin/trae-cn"
            if fm.isExecutableFile(atPath: cli) {
                foundCli = cli
            }
            break
        }

        if foundCli == nil {
            let which = await ShellRunner.runZsh("command -v trae-cn")
            let p = which.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty && fm.isExecutableFile(atPath: p) {
                foundCli = p
            }
        }

        var version: String?
        if let app = foundApp {
            let plistPath = "\(app)/Contents/Info.plist"
            if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
               let shortVer = dict["CFBundleShortVersionString"] as? String {
                version = shortVer
            }
        } else if let cli = foundCli {
            let res = await ShellRunner.run(cli, arguments: ["--version"])
            version = res.stdout.split(separator: "\n").last.map(String.init)
        }

        return (foundApp, foundCli, version)
    }

    static func scanTraeExtensions(specs: [TraeExtensionSpec]) async -> [ExtensionStatus] {
        let (_, cliPath, _) = await locateTraeCN()
        guard let cli = cliPath else {
            return specs.map { ExtensionStatus(spec: $0, installed: false, installedVersion: nil) }
        }

        let res = await ShellRunner.run(cli, arguments: ["--list-extensions", "--show-versions"])
        var installedMap: [String: String] = [:]
        for line in res.stdout.split(separator: "\n") {
            let parts = line.split(separator: "@", maxSplits: 1).map(String.init)
            if let extId = parts.first {
                installedMap[extId.lowercased()] = parts.count > 1 ? parts[1] : "已安装"
            }
        }

        return specs.map { spec in
            let ver = installedMap[spec.id.lowercased()]
            return ExtensionStatus(spec: spec, installed: ver != nil, installedVersion: ver)
        }
    }

    static func detectGit() async -> SoftwareStatus {
        // 先检查 xcode-select -p 避免触发系统弹窗
        let clt = await ShellRunner.run("/usr/bin/xcode-select", arguments: ["-p"])
        let brewGit = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/git")
            || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/git")

        if !clt.isSuccess && !brewGit {
            return SoftwareStatus(
                id: "git",
                name: "Git",
                installed: false,
                version: "未安装",
                path: "",
                detail: "Day2 版本存档必需（需安装 Apple 命令行开发者工具）"
            )
        }

        let res = await ShellRunner.runZsh("command -v git && git --version")
        let lines = res.stdout.split(separator: "\n").map(String.init)
        if res.isSuccess, lines.count >= 2 {
            let ver = parseVersionNumber(from: lines[1]) ?? lines[1]
            return SoftwareStatus(
                id: "git",
                name: "Git",
                installed: true,
                version: ver,
                path: lines[0],
                detail: "全机可用"
            )
        }
        return SoftwareStatus(
            id: "git",
            name: "Git",
            installed: false,
            version: "未安装",
            path: "",
            detail: "点击安装以唤起 macOS 命令行工具安装器"
        )
    }

    /// 检查用户交互 Shell 中的 PATH 优先级，确保 /usr/local/bin 在 /usr/bin 之前
    static func checkGlobalPathPriority() async -> (ok: Bool, warning: String?) {
        let res = await ShellRunner.run("/bin/zsh", arguments: ["-lic", "echo $PATH"])
        let pathValue = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = pathValue.split(separator: ":").map(String.init)

        guard let localBinIdx = components.firstIndex(of: "/usr/local/bin") else {
            return (false, "当前终端 PATH 中未包含 /usr/local/bin，切换全机默认版本后建议点击「修复全机 PATH」")
        }
        if let usrBinIdx = components.firstIndex(of: "/usr/bin"), localBinIdx > usrBinIdx {
            return (false, "/usr/bin 排在 /usr/local/bin 之前，可能导致终端优先命中系统旧版工具")
        }
        return (true, nil)
    }

    static func parseVersionNumber(from text: String) -> String? {
        let pattern = #"(\d+\.\d+\.\d+)"#
        if let range = text.range(of: pattern, options: .regularExpression) {
            return String(text[range])
        }
        let shortPattern = #"(\d+\.\d+)"#
        if let range = text.range(of: shortPattern, options: .regularExpression) {
            return String(text[range])
        }
        return nil
    }
}
