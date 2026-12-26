import AppKit
import Foundation

@MainActor
final class AppState: ObservableObject {
    @Published var selectedSection: SidebarSection = .quickStart
    @Published var selectedRuntimeTab: RuntimeKind = .python

    // 系统体检总览
    @Published var systemSummary = SystemSummary()
    @Published var isScanning = true
    @Published var hasCompletedInitialScan = false

    // 全机多版本列表
    @Published var installedPythons: [InstalledVersion] = []
    @Published var installedNodes: [InstalledVersion] = []
    @Published var remotePythons: [RemoteVersionItem] = []
    @Published var remoteNodes: [RemoteVersionItem] = []
    @Published var isLoadingRemoteCatalog = false

    // 软件与 Trae CN 插件状态
    @Published var traeStatus = SoftwareStatus(id: "trae", name: "Trae CN", installed: false, version: "检测中", path: "", detail: "")
    @Published var gitStatus = SoftwareStatus(id: "git", name: "Git", installed: false, version: "检测中", path: "", detail: "")
    @Published var extensionStatuses: [ExtensionStatus] = []

    // 镜像设置（绑定设置页）
    @Published var selectedPipMirrorId: String
    @Published var selectedNpmMirrorId: String
    @Published var selectedInstallerMirrorId: String
    @Published var mirrorLatencies: [MirrorLatency] = []
    @Published var isTestingLatency = false
    @Published var cacheSizeText: String = "0 KB"

    // 2 天课程资源部署配置
    @Published var courseTargetPath: String = CourseDeployer.defaultCourseDirectory.path
    @Published var preinstallLiquidGlass: Bool = true
    @Published var installCourseDepsGlobally: Bool = true
    @Published var courseDeployed: Bool = false

    // 更新检测状态
    @Published var updateResult: UpdateCheckResult?
    @Published var isCheckingUpdate: Bool = false
    @Published var updateStatusText: String = "未检测"

    // 当前任务进度与日志
    @Published var activeTask: ActiveTaskProgress?
    @Published var logs: [LogEntry] = []
    @Published var showLogDrawer: Bool = false
    @Published var alertTitle: String?
    @Published var alertMessage: String?
    @Published var pendingForceUninstall: (version: InstalledVersion, reason: String)?

    let config: AppDefaults

    init() {
        self.config = MirrorManager.shared.config
        self.selectedPipMirrorId = MirrorManager.shared.selectedPipMirrorId
        self.selectedNpmMirrorId = MirrorManager.shared.selectedNpmMirrorId
        self.selectedInstallerMirrorId = MirrorManager.shared.selectedInstallerMirrorId

        // 首次启动默认写入国内镜像（清华 pip + 淘宝 npm）
        MirrorManager.shared.ensureDefaultMirrorsWrittenIfNeeded()
        appendLog("已初始化 VibeEnv v\(UpdateManager.shared.currentAppVersion)（默认国内源：pip 清华大学 / npm 淘宝 npmmirror）", level: .info)

        Task {
            await refreshAll()
            await checkForUpdates(silent: true)
        }
    }

    var isBusy: Bool { activeTask != nil }

    var readinessScore: (ready: Int, total: Int) {
        let requiredExts = config.traeExtensions.filter(\.required)
        var ready = 0
        let total = 3 + requiredExts.count
        if systemSummary.activePythonVersion != nil { ready += 1 }
        if traeStatus.installed { ready += 1 }
        for req in requiredExts {
            if extensionStatuses.first(where: { $0.spec.id == req.id })?.installed == true {
                ready += 1
            }
        }
        if gitStatus.installed { ready += 1 }
        return (ready, total)
    }

    func appendLog(_ message: String, level: LogEntry.Level = .info) {
        logs.append(LogEntry(timestamp: Date(), level: level, message: message))
        if logs.count > 400 {
            logs.removeFirst(logs.count - 400)
        }
    }

    func presentAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
    }

    // MARK: - 全机状态扫描

    func refreshAll() async {
        isScanning = true
        defer {
            isScanning = false
            hasCompletedInitialScan = true
        }

        systemSummary.macOSVersion = SystemProbe.macOSVersionString()
        systemSummary.architecture = SystemProbe.currentArchitecture()

        async let pyTask = SystemProbe.scanPythonInstallations()
        async let nodeTask = SystemProbe.scanNodeInstallations()
        async let traeTask = SystemProbe.locateTraeCN()
        async let extTask: [ExtensionStatus] = config.traeExtensions.isEmpty
            ? []
            : SystemProbe.scanTraeExtensions(specs: config.traeExtensions)
        async let gitTask = SystemProbe.detectGit()
        async let mirrorTask = MirrorManager.shared.readLiveMirrorSettings()
        async let pathTask = SystemProbe.checkGlobalPathPriority()

        let (pyRes, nodeRes, traeRes, extRes, gitRes, mirrorRes, pathRes) =
            await (pyTask, nodeTask, traeTask, extTask, gitTask, mirrorTask, pathTask)

        installedPythons = pyRes.list
        systemSummary.activePythonVersion = pyRes.activeVersion
        systemSummary.activePythonPath = pyRes.activePath

        installedNodes = nodeRes.list
        systemSummary.activeNodeVersion = nodeRes.activeVersion
        systemSummary.activeNodePath = nodeRes.activePath

        traeStatus = SoftwareStatus(
            id: "trae",
            name: "Trae CN",
            installed: traeRes.appPath != nil || traeRes.cliPath != nil,
            version: traeRes.version ?? "未安装",
            path: traeRes.appPath ?? traeRes.cliPath ?? "",
            detail: "官方国内节点 (trae.cn)"
        )
        extensionStatuses = extRes
        gitStatus = gitRes

        systemSummary.activePipMirror = mirrorRes.pipUrl
        systemSummary.activeNpmRegistry = mirrorRes.npmRegistry
        systemSummary.pathPriorityOk = pathRes.ok
        systemSummary.pathWarning = pathRes.warning

        cacheSizeText = DownloadEngine.formatBytes(DownloadEngine.shared.cacheSizeBytes())
        courseDeployed = FileManager.default.fileExists(atPath: URL(fileURLWithPath: courseTargetPath).appendingPathComponent("01-starter").path)

        await refreshRemoteCatalogs()
    }

    func refreshRemoteCatalogs() async {
        isLoadingRemoteCatalog = true
        defer { isLoadingRemoteCatalog = false }

        async let pyCatalog = GlobalEnvManager.shared.fetchRemotePythonVersions(installed: installedPythons)
        async let nodeCatalog = GlobalEnvManager.shared.fetchRemoteNodeVersions(installed: installedNodes)
        let (pys, nodes) = await (pyCatalog, nodeCatalog)
        remotePythons = pys
        remoteNodes = nodes
    }

    // MARK: - 全机多版本管理操作

    func installRemoteVersion(_ item: RemoteVersionItem, setAsDefault: Bool = true) {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "安装 \(item.kind.rawValue) \(item.version)", detail: "准备下载...", fraction: 0)
            appendLog("开始全机安装 \(item.kind.rawValue) \(item.version)（源：\(item.downloadUrl)）")
            do {
                switch item.kind {
                case .python:
                    try await GlobalEnvManager.shared.installPython(item: item, setAsGlobalDefault: setAsDefault) { detail, frac, speed in
                        Task { @MainActor in
                            self.activeTask = ActiveTaskProgress(title: "安装 Python \(item.version)", detail: detail, fraction: frac, speedText: speed)
                        }
                    }
                case .node:
                    try await GlobalEnvManager.shared.installNode(item: item, setAsGlobalDefault: setAsDefault) { detail, frac, speed in
                        Task { @MainActor in
                            self.activeTask = ActiveTaskProgress(title: "安装 Node.js \(item.version)", detail: detail, fraction: frac, speedText: speed)
                        }
                    }
                }
                appendLog("全机安装 \(item.kind.rawValue) \(item.version) 成功，已自动应用国内镜像源", level: .success)
            } catch {
                appendLog("安装 \(item.kind.rawValue) \(item.version) 失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "安装未完成", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func setGlobalDefault(_ version: InstalledVersion) {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "切换全机默认 \(version.kind.rawValue)", detail: "正在切换到 \(version.version)...", fraction: nil)
            do {
                switch version.kind {
                case .python:
                    try await GlobalEnvManager.shared.setGlobalPython(version)
                case .node:
                    try await GlobalEnvManager.shared.setGlobalNode(version)
                }
                appendLog("已将全机默认 \(version.kind.rawValue) 切换为 \(version.version)（新开终端即生效）", level: .success)
            } catch {
                appendLog("切换失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "切换版本失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func uninstallVersion(_ version: InstalledVersion, ignoreDependencies: Bool = false) {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(
                title: ignoreDependencies ? "强制卸载 \(version.kind.rawValue) \(version.version)" : "卸载 \(version.kind.rawValue) \(version.version)",
                detail: "正在清理环境...",
                fraction: nil
            )
            do {
                switch version.kind {
                case .python:
                    try await GlobalEnvManager.shared.uninstallPython(version, ignoreDependencies: ignoreDependencies)
                case .node:
                    try await GlobalEnvManager.shared.uninstallNode(version, ignoreDependencies: ignoreDependencies)
                }
                appendLog("已卸载 \(version.kind.rawValue) \(version.version)", level: .success)

                // 若卸载的是当前默认版本，自动将本机剩余的下一个版本设为默认，避免终端断链
                if version.isGlobalActive {
                    await autoFallbackGlobalDefault(for: version.kind, excludingId: version.id)
                }
            } catch let EnvManageError.brewDependencyBlocked(_, detail) {
                appendLog("Homebrew 检测到依赖保护：\(detail)", level: .warning)
                pendingForceUninstall = (version, detail)
            } catch {
                appendLog("卸载失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "卸载失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    private func autoFallbackGlobalDefault(for kind: RuntimeKind, excludingId: String) async {
        switch kind {
        case .python:
            let (remaining, _, _) = await SystemProbe.scanPythonInstallations()
            if let next = remaining.first(where: { $0.id != excludingId && $0.source != .system }) {
                try? await GlobalEnvManager.shared.setGlobalPython(next)
                appendLog("已自动将全机默认 Python 回退为 \(next.version)", level: .info)
            }
        case .node:
            let (remaining, _, _) = await SystemProbe.scanNodeInstallations()
            if let next = remaining.first(where: { $0.id != excludingId }) {
                try? await GlobalEnvManager.shared.setGlobalNode(next)
                appendLog("已自动将全机默认 Node.js 回退为 \(next.version)", level: .info)
            }
        }
    }

    func repairGlobalPath() {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "修复全机 PATH 优先级", detail: "写入 /etc/paths.d 与 ~/.zshrc...", fraction: nil)
            do {
                try await GlobalEnvManager.shared.repairGlobalPathPriority()
                appendLog("全机 PATH 优先级修复完成（/usr/local/bin 已置顶）", level: .success)
            } catch {
                appendLog("修复 PATH 失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "修复失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func openVerificationTerminal(for kind: RuntimeKind) {
        Task {
            await GlobalEnvManager.shared.openVerificationTerminal(for: kind)
        }
    }

    // MARK: - 软件与插件安装

    func installTraeCN() {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "安装 Trae CN", detail: "连接官方国内节点...", fraction: 0)
            do {
                try await AppPluginInstaller.shared.installTraeCN { detail, frac, speed in
                    Task { @MainActor in
                        self.activeTask = ActiveTaskProgress(title: "安装 Trae CN", detail: detail, fraction: frac, speedText: speed)
                    }
                }
                appendLog("Trae CN 安装完成", level: .success)
            } catch {
                appendLog("Trae CN 安装失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "Trae CN 安装失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func installTraeCNFromDownloads() {
        guard !isBusy else { return }
        if let found = AppPluginInstaller.shared.findDownloadedTraeInstaller() {
            installTraeCNFile(found)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择已下载的 Trae CN 安装包 (.dmg / .zip)"
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            installTraeCNFile(url)
        }
    }

    private func installTraeCNFile(_ url: URL) {
        Task {
            activeTask = ActiveTaskProgress(title: "安装 Trae CN", detail: "处理 \(url.lastPathComponent)...", fraction: nil)
            do {
                try await AppPluginInstaller.shared.installTraeCNFromLocalFile(url) { detail, frac, speed in
                    Task { @MainActor in
                        self.activeTask = ActiveTaskProgress(title: "安装 Trae CN", detail: detail, fraction: frac, speedText: speed)
                    }
                }
                appendLog("Trae CN 安装完成（来源：\(url.lastPathComponent)）", level: .success)
            } catch {
                appendLog("Trae CN 安装失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "Trae CN 安装失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func installExtension(_ spec: TraeExtensionSpec) {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "安装插件 · \(spec.name)", detail: "解析最新 VSIX...", fraction: 0)
            do {
                _ = try await AppPluginInstaller.shared.installTraeExtension(idOrPath: spec.id) { detail, frac, speed in
                    Task { @MainActor in
                        self.activeTask = ActiveTaskProgress(title: "安装插件 · \(spec.name)", detail: detail, fraction: frac, speedText: speed)
                    }
                }
                appendLog("Trae CN 插件 \(spec.name) 安装成功", level: .success)
            } catch {
                appendLog("插件 \(spec.name) 安装失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "插件安装失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func uninstallExtension(_ spec: TraeExtensionSpec) {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "卸载 Trae CN 插件", detail: "正在卸载 \(spec.name)...", fraction: nil)
            do {
                _ = try await AppPluginInstaller.shared.uninstallTraeExtension(id: spec.id)
                appendLog("已卸载插件：\(spec.name)", level: .success)
            } catch {
                appendLog("卸载插件 \(spec.name) 失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "卸载插件失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func uninstallTraeCN() {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "卸载 Trae CN", detail: "正在移除应用程序...", fraction: nil)
            do {
                try await AppPluginInstaller.shared.uninstallTraeCN()
                appendLog("已卸载 Trae CN", level: .success)
            } catch {
                appendLog("卸载 Trae CN 失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "卸载失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func uninstallGit() {
        guard !isBusy, gitStatus.installed else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "卸载 Git", detail: "正在移除 Git...", fraction: nil)
            do {
                try await AppPluginInstaller.shared.uninstallGit(gitPath: gitStatus.path)
                appendLog("已卸载 Git", level: .success)
            } catch {
                appendLog("卸载 Git 失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "卸载失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func installAllRequiredExtensions() {
        guard !isBusy else { return }
        Task {
            let missing = extensionStatuses.filter { !$0.installed }.map(\.spec)
            guard !missing.isEmpty else {
                presentAlert(title: "插件已齐全", message: "DBCode 插件已安装就绪。")
                return
            }
            for (idx, spec) in missing.enumerated() {
                let title = "安装插件 (\(idx + 1)/\(missing.count)) · \(spec.name)"
                activeTask = ActiveTaskProgress(title: title, detail: "解析最新 VSIX...", fraction: 0)
                do {
                    _ = try await AppPluginInstaller.shared.installTraeExtension(idOrPath: spec.id) { detail, frac, speed in
                        Task { @MainActor in
                            self.activeTask = ActiveTaskProgress(title: title, detail: detail, fraction: frac, speedText: speed)
                        }
                    }
                    appendLog("已安装插件：\(spec.name)", level: .success)
                } catch {
                    appendLog("插件 \(spec.name) 安装失败：\(error.localizedDescription)", level: .error)
                }
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func installLocalVsixViaPicker() {
        let panel = NSOpenPanel()
        panel.title = "选择离线 .vsix 插件文件"
        panel.allowedContentTypes = [.init(filenameExtension: "vsix")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                activeTask = ActiveTaskProgress(title: "安装离线插件", detail: url.lastPathComponent, fraction: nil)
                do {
                    _ = try await AppPluginInstaller.shared.installTraeExtension(idOrPath: url.path)
                    appendLog("离线插件安装成功：\(url.lastPathComponent)", level: .success)
                } catch {
                    appendLog("离线插件安装失败：\(error.localizedDescription)", level: .error)
                    presentAlert(title: "离线插件安装失败", message: error.localizedDescription)
                }
                activeTask = nil
                await refreshAll()
            }
        }
    }

    func installGit() {
        guard !isBusy else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "安装 Git (命令行工具)", detail: "唤起系统安装弹窗...", fraction: nil)
            do {
                try await AppPluginInstaller.shared.triggerGitInstall()
                appendLog("已触发 macOS 命令行开发者工具安装，请在系统弹窗中点击「安装」，完成后刷新体检", level: .info)
                presentAlert(title: "请在系统弹窗中确认安装", message: "已唤起 macOS 原生命令行工具安装器，安装完成后点击「重新体检」即可看到 Git 就绪。")
            } catch {
                appendLog("Git 安装触发失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "Git 安装提示", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    /// 课程一键补齐缺失项（Python 3.12 + Trae CN）
    func runOneClickCourseSetup() {
        guard !isBusy else { return }
        Task {
            appendLog("开始执行「2天课程一键补齐缺失项」...")
            // 1. 若无全机 Python，自动装课程推荐版
            if systemSummary.activePythonVersion == nil,
               let recPy = remotePythons.first(where: { $0.version == config.recommendedPython }) ?? remotePythons.first {
                do {
                    try await GlobalEnvManager.shared.installPython(item: recPy, setAsGlobalDefault: true) { detail, frac, speed in
                        Task { @MainActor in
                            self.activeTask = ActiveTaskProgress(title: "一键开课 · Python \(recPy.version)", detail: detail, fraction: frac, speedText: speed)
                        }
                    }
                    appendLog("Python \(recPy.version) 安装就绪", level: .success)
                } catch {
                    appendLog("Python 安装中止：\(error.localizedDescription)", level: .error)
                }
            }

            // 2. 若未装 Trae CN，官方国内节点安装
            if !traeStatus.installed {
                do {
                    try await AppPluginInstaller.shared.installTraeCN { detail, frac, speed in
                        Task { @MainActor in
                            self.activeTask = ActiveTaskProgress(title: "一键开课 · Trae CN", detail: detail, fraction: frac, speedText: speed)
                        }
                    }
                    appendLog("Trae CN 安装就绪", level: .success)
                } catch {
                    appendLog("Trae CN 安装中止：\(error.localizedDescription)", level: .error)
                }
            }

            // 3. 若配置了必需插件，顺带补齐
            if !config.traeExtensions.isEmpty {
                let latestExts = await SystemProbe.scanTraeExtensions(specs: config.traeExtensions)
                for ext in latestExts where !ext.installed {
                    let title = "一键开课 · \(ext.spec.name)"
                    activeTask = ActiveTaskProgress(title: title, detail: "解析最新 VSIX...", fraction: 0)
                    do {
                        _ = try await AppPluginInstaller.shared.installTraeExtension(idOrPath: ext.spec.id) { detail, frac, speed in
                            Task { @MainActor in
                                self.activeTask = ActiveTaskProgress(title: title, detail: detail, fraction: frac, speedText: speed)
                            }
                        }
                        appendLog("已安装插件 \(ext.spec.name)", level: .success)
                    } catch {
                        appendLog("插件 \(ext.spec.name) 安装失败：\(error.localizedDescription)", level: .error)
                    }
                }
            }

            activeTask = nil
            await refreshAll()
        }
    }

    // MARK: - 镜像切换与诊断

    func applyPipMirrorSelection(_ id: String, systemWide: Bool = false) {
        guard let mirror = config.pipMirrors.first(where: { $0.id == id }) else { return }
        selectedPipMirrorId = id
        Task {
            do {
                if systemWide {
                    try await MirrorManager.shared.applyPipMirrorSystemWide(mirror)
                    appendLog("已将 pip 镜像全机写入（所有用户生效）：\(mirror.name)", level: .success)
                } else {
                    try MirrorManager.shared.applyPipMirror(mirror)
                    appendLog("已切换 pip 镜像为：\(mirror.name) (\(mirror.indexUrl))", level: .success)
                }
                let live = await MirrorManager.shared.readLiveMirrorSettings()
                systemSummary.activePipMirror = live.pipUrl
            } catch {
                appendLog("写入 pip 镜像失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "镜像配置失败", message: error.localizedDescription)
            }
        }
    }

    func applyNpmMirrorSelection(_ id: String) {
        guard let mirror = config.npmMirrors.first(where: { $0.id == id }) else { return }
        selectedNpmMirrorId = id
        Task {
            do {
                try MirrorManager.shared.applyNpmMirror(mirror)
                appendLog("已切换 npm 镜像为：\(mirror.name) (\(mirror.registry))", level: .success)
                let live = await MirrorManager.shared.readLiveMirrorSettings()
                systemSummary.activeNpmRegistry = live.npmRegistry
            } catch {
                appendLog("写入 npm 镜像失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "镜像配置失败", message: error.localizedDescription)
            }
        }
    }

    func applyInstallerMirrorSelection(_ id: String) {
        guard config.installerMirrors.contains(where: { $0.id == id }) else { return }
        selectedInstallerMirrorId = id
        MirrorManager.shared.selectedInstallerMirrorId = id
        appendLog("已切换安装包下载源为：\(MirrorManager.shared.activeInstallerMirror.name)", level: .info)
        Task {
            await refreshRemoteCatalogs()
        }
    }

    func runLatencyTest() {
        guard !isTestingLatency else { return }
        isTestingLatency = true
        Task {
            mirrorLatencies = await MirrorManager.shared.testAllMirrorLatencies()
            isTestingLatency = false
        }
    }

    func clearDownloadCache() {
        do {
            try DownloadEngine.shared.clearCache()
            cacheSizeText = DownloadEngine.formatBytes(DownloadEngine.shared.cacheSizeBytes())
            appendLog("已清理本地安装包下载缓存", level: .success)
        } catch {
            presentAlert(title: "清理缓存失败", message: error.localizedDescription)
        }
    }

    // MARK: - 2 天课程资源部署

    func chooseCourseDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择 2 天课程资源的存放目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            courseTargetPath = url.path
            courseDeployed = FileManager.default.fileExists(atPath: url.appendingPathComponent("01-starter").path)
        }
    }

    func deployCourseResources() {
        guard !isBusy else { return }
        let targetURL = URL(fileURLWithPath: courseTargetPath, isDirectory: true)
        Task {
            activeTask = ActiveTaskProgress(title: "部署 2 天课程资源", detail: "释放内置团团笔记初始包...", fraction: nil)
            do {
                let studentDir = try await CourseDeployer.shared.deployStudentPack(
                    to: targetURL,
                    preinstallLiquidGlassSkill: preinstallLiquidGlass,
                    installDependenciesGlobally: installCourseDepsGlobally,
                    activePythonPath: systemSummary.activePythonPath
                ) { detail in
                    Task { @MainActor in
                        self.activeTask = ActiveTaskProgress(title: "部署 2 天课程资源", detail: detail, fraction: nil)
                    }
                }
                courseDeployed = true
                appendLog("团团笔记课程包部署完成：\(studentDir.path)", level: .success)
                presentAlert(title: "课程资源部署成功", message: "已释放到 \(targetURL.path)\n可直接点击「Trae CN 打开」开始上课！")
            } catch {
                appendLog("课程部署失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "课程资源部署失败", message: error.localizedDescription)
            }
            activeTask = nil
            await refreshAll()
        }
    }

    func unlockCompleteCourse(passcode: String) {
        guard !isBusy else { return }
        let targetURL = URL(fileURLWithPath: courseTargetPath, isDirectory: true)
        Task {
            activeTask = ActiveTaskProgress(title: "解锁参考工程", detail: "校验课堂口令...", fraction: nil)
            do {
                let completeDir = try await CourseDeployer.shared.unlockCompleteReference(to: targetURL, passcode: passcode)
                appendLog("已解锁释放 02-complete 教师参考工程：\(completeDir.path)", level: .success)
                presentAlert(title: "参考工程已释放", message: "完整参考工程已解压至：\n\(completeDir.path)")
            } catch {
                appendLog("解锁失败：\(error.localizedDescription)", level: .warning)
                presentAlert(title: "解锁失败", message: error.localizedDescription)
            }
            activeTask = nil
        }
    }

    func openCourseInTraeCN() {
        let studentDir = URL(fileURLWithPath: courseTargetPath, isDirectory: true)
            .appendingPathComponent("01-starter", isDirectory: true)
        let target = FileManager.default.fileExists(atPath: studentDir.path)
            ? studentDir
            : URL(fileURLWithPath: courseTargetPath, isDirectory: true)
        Task {
            let ok = await CourseDeployer.shared.openInTraeCN(folder: target)
            if !ok {
                presentAlert(title: "无法启动 Trae CN", message: "未检测到已安装的 Trae CN，请先在「软件插件」中安装。")
            }
        }
    }

    func revealCourseInFinder() {
        let target = URL(fileURLWithPath: courseTargetPath, isDirectory: true)
        CourseDeployer.shared.revealInFinder(target)
    }

    func openPromptSheet() {
        let target = URL(fileURLWithPath: courseTargetPath, isDirectory: true)
        if !CourseDeployer.shared.openPromptSheetInBrowser(courseDir: target) {
            presentAlert(title: "无法打开练习单", message: "未找到内置练习单资源。")
        }
    }

    func openApp(at path: String) {
        guard !path.isEmpty else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
    }

    func openOfficialTraeWebsite() {
        if let url = URL(string: config.traeCn.downloadPageUrl) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 自动更新检测与热更新

    func checkForUpdates(silent: Bool = false) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        if !silent { updateStatusText = "正在检测 Gitee / GitHub 更新..." }
        defer { isCheckingUpdate = false }

        do {
            let res = try await UpdateManager.shared.checkForUpdates()
            updateResult = res
            if res.hasAppUpdate {
                updateStatusText = "发现新版 VibeEnv v\(res.manifest.appVersion)"
                appendLog("发现新版 VibeEnv v\(res.manifest.appVersion)（来源：\(res.sourceUrl)）", level: .info)
            } else if res.hasResourceUpdate {
                updateStatusText = "发现新课程资源 v\(res.manifest.resourcesVersion)"
                appendLog("发现新课程与环境资源 v\(res.manifest.resourcesVersion)", level: .info)
            } else {
                updateStatusText = "已是最新（v\(UpdateManager.shared.currentAppVersion)）"
                if !silent {
                    presentAlert(title: "已是最新版本", message: "当前 VibeEnv v\(UpdateManager.shared.currentAppVersion) 与课程资源 v\(UpdateManager.shared.currentResourcesVersion) 均为最新。")
                }
            }
        } catch UpdateError.notConfigured {
            updateStatusText = "待绑定仓库地址"
            if !silent {
                presentAlert(title: "尚未绑定更新仓库", message: "在 GitHub 推送 Release 后，系统会自动生成 Gitee / GitHub 更新地址。")
            }
        } catch {
            updateStatusText = "检测失败"
            if !silent {
                appendLog("检查更新失败：\(error.localizedDescription)", level: .warning)
                presentAlert(title: "检查更新失败", message: error.localizedDescription)
            }
        }
    }

    func applyResourceHotUpdate() {
        guard !isBusy, let manifest = updateResult?.manifest else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "热更新课程与环境资源", detail: "准备下载...", fraction: 0)
            do {
                try await UpdateManager.shared.applyResourceHotUpdate(manifest: manifest) { detail, frac, speed in
                    Task { @MainActor in
                        self.activeTask = ActiveTaskProgress(title: "热更新课程与环境资源", detail: detail, fraction: frac, speedText: speed)
                    }
                }
                appendLog("课程与环境资源已热更新至 v\(manifest.resourcesVersion)", level: .success)
                presentAlert(title: "热更新完成", message: "最新课程包与环境配置（v\(manifest.resourcesVersion)）已生效，重新释放课程包即可使用新版。")
                await checkForUpdates(silent: true)
            } catch {
                appendLog("热更新失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "热更新失败", message: error.localizedDescription)
            }
            activeTask = nil
        }
    }

    func applyAppUpdate() {
        guard !isBusy, let manifest = updateResult?.manifest else { return }
        Task {
            activeTask = ActiveTaskProgress(title: "更新 VibeEnv v\(manifest.appVersion)", detail: "准备从 Gitee / 国内节点下载...", fraction: 0)
            do {
                try await UpdateManager.shared.applyAppUpdate(manifest: manifest) { detail, frac, speed in
                    Task { @MainActor in
                        self.activeTask = ActiveTaskProgress(title: "更新 VibeEnv v\(manifest.appVersion)", detail: detail, fraction: frac, speedText: speed)
                    }
                }
            } catch {
                appendLog("本体更新失败：\(error.localizedDescription)", level: .error)
                presentAlert(title: "自动更新未完成", message: "\(error.localizedDescription)\n可点击「Gitee 发布页」手动下载安装。")
            }
            activeTask = nil
        }
    }

    func openGiteeReleases() {
        let raw = config.update?.giteeReleasesUrl ?? ""
        if !raw.isEmpty, !raw.contains("YOUR_GITEE_USER"), let url = URL(string: raw) {
            NSWorkspace.shared.open(url)
        } else {
            presentAlert(title: "尚未绑定 Gitee 仓库", message: "请在 defaults.json 中将 YOUR_GITEE_USER 替换为你的 Gitee 用户名。")
        }
    }

    /// 生成脱敏诊断报告并复制到剪贴板（绝不包含密钥或 .env）
    func copyDiagnosticReport() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func redact(_ s: String) -> String { s.replacingOccurrences(of: home, with: "~") }

        let pyList = installedPythons.map { "  - \($0.version) [\($0.source.rawValue)]\($0.isGlobalActive ? " *默认" : "") -> \(redact($0.executablePath))" }.joined(separator: "\n")
        let nodeList = installedNodes.map { "  - \($0.version) [\($0.source.rawValue)]\($0.isGlobalActive ? " *默认" : "") -> \(redact($0.executablePath))" }.joined(separator: "\n")
        let extList = extensionStatuses.map { "  - \($0.spec.name) (\($0.spec.id)): \($0.installed ? ($0.installedVersion ?? "已安装") : "未安装")" }.joined(separator: "\n")
        let recentLogs = logs.suffix(15).map { "  [\($0.level.rawValue)] \(redact($0.message))" }.joined(separator: "\n")

        let report = """
        === VibeEnv 环境诊断报告（已脱敏） ===
        版本: v\(UpdateManager.shared.currentAppVersion) | 资源: v\(UpdateManager.shared.currentResourcesVersion)
        系统: \(systemSummary.macOSVersion) | 架构: \(systemSummary.archDisplay)
        PATH 状态: \(systemSummary.pathPriorityOk ? "正常" : (systemSummary.pathWarning ?? "需检查"))
        当前全机 Python: \(systemSummary.activePythonVersion ?? "未安装") (\(redact(systemSummary.activePythonPath ?? "-")))
        当前全机 Node.js: \(systemSummary.activeNodeVersion ?? "未安装") (\(redact(systemSummary.activeNodePath ?? "-")))
        生效 pip 镜像: \(systemSummary.activePipMirror ?? "未配置")
        生效 npm 镜像: \(systemSummary.activeNpmRegistry ?? "未配置")
        Trae CN: \(traeStatus.installed ? traeStatus.version : "未安装")
        Git: \(gitStatus.installed ? gitStatus.version : "未安装")

        [已扫描 Python 版本]
        \(pyList.isEmpty ? "  (无)" : pyList)

        [已扫描 Node.js 版本]
        \(nodeList.isEmpty ? "  (无)" : nodeList)

        [Trae CN 插件状态]
        \(extList)

        [最近日志]
        \(recentLogs)
        """

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        appendLog("已复制脱敏诊断报告到剪贴板", level: .success)
        presentAlert(title: "诊断报告已复制", message: "已自动隐藏个人路径且不包含任何密钥，可直接粘贴发给助教排错。")
    }
}
