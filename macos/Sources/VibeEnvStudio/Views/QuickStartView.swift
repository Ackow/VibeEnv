import SwiftUI

struct QuickStartView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showUnlockSheet = false
    @State private var passcodeInput = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard

                if !appState.systemSummary.pathPriorityOk, let warning = appState.systemSummary.pathWarning {
                    pathWarningBanner(warning)
                }

                checklistCard
                courseDeployCard
            }
            .padding(20)
        }
        .sheet(isPresented: $showUnlockSheet) {
            unlockCompleteSheet
        }
    }

    // MARK: - 顶部概览

    private var headerCard: some View {
        NativeCard {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Vibe Coding · 2 天课程")
                        .font(.system(size: 20, weight: .bold))
                    Text("\(appState.systemSummary.macOSVersion) · \(appState.systemSummary.architecture == "arm64" ? "Apple Silicon" : "Intel")")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                let score = appState.readinessScore
                HStack(spacing: 10) {
                    if appState.isScanning {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在检测全机环境...")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    } else {
                        StatusBadge(
                            text: score.ready == score.total ? "全部就绪 (\(score.ready)/\(score.total))" : "就绪 \(score.ready)/\(score.total)",
                            color: score.ready == score.total ? .green : .orange
                        )

                        if score.ready < score.total {
                            Button {
                                appState.runOneClickCourseSetup()
                            } label: {
                                ButtonIconText("一键补齐", systemImage: "wand.and.stars")
                            }
                            .nativeGlassButton(prominent: true)
                            .disabled(appState.isBusy)
                        }
                    }
                }
            }
        }
    }

    private func pathWarningBanner(_ warning: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let row = HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(warning)
                .font(.system(size: 13))
            Spacer()
            Button("修复 PATH") {
                appState.repairGlobalPath()
            }
            .nativeGlassButton()
            .disabled(appState.isBusy)
        }
        .padding(12)

        return Group {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                row.glassEffect(.regular.tint(.orange.opacity(0.18)), in: shape)
            } else {
                row.background(Color.orange.opacity(0.14), in: shape)
            }
            #else
            row.background(Color.orange.opacity(0.14), in: shape)
            #endif
        }
    }

    // MARK: - 环境与软件状态

    private var checklistCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("环境与软件")
                        .font(.system(size: 16, weight: .semibold))
                    if appState.isScanning {
                        ProgressView()
                            .controlSize(.mini)
                        Text("正在检测...")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("管理版本 →") {
                        appState.selectedSection = .versionManager
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 13))
                }

                Divider()

                quickRow(
                    icon: .python,
                    title: "Python",
                    subtitle: appState.systemSummary.activePythonVersion ?? "推荐 \(appState.config.recommendedPython)",
                    ready: appState.systemSummary.activePythonVersion != nil,
                    actionTitle: appState.systemSummary.activePythonVersion == nil ? "安装" : "切换"
                ) {
                    if appState.systemSummary.activePythonVersion == nil,
                       let rec = appState.remotePythons.first(where: { $0.version == appState.config.recommendedPython }) ?? appState.remotePythons.first {
                        appState.installRemoteVersion(rec, setAsDefault: true)
                    } else {
                        appState.selectedRuntimeTab = .python
                        appState.selectedSection = .versionManager
                    }
                }

                quickRow(
                    icon: .node,
                    title: "Node.js",
                    subtitle: appState.systemSummary.activeNodeVersion ?? "可选 · LTS",
                    ready: appState.systemSummary.activeNodeVersion != nil,
                    isOptional: true,
                    actionTitle: appState.systemSummary.activeNodeVersion == nil ? "安装" : "切换"
                ) {
                    if appState.systemSummary.activeNodeVersion == nil,
                       let rec = appState.remoteNodes.first(where: { $0.tag == "LTS 推荐" })
                        ?? appState.remoteNodes.first(where: { $0.tag?.hasPrefix("LTS") == true })
                        ?? appState.remoteNodes.first {
                        appState.installRemoteVersion(rec, setAsDefault: true)
                    } else {
                        appState.selectedRuntimeTab = .node
                        appState.selectedSection = .versionManager
                    }
                }

                quickRow(
                    icon: .traeCN(appPath: appState.traeStatus.path),
                    title: "Trae CN",
                    subtitle: appState.traeStatus.installed ? "v\(appState.traeStatus.version)" : "官方国内节点 (trae.cn)",
                    ready: appState.traeStatus.installed,
                    actionTitle: appState.traeStatus.installed ? "打开" : "安装"
                ) {
                    if appState.traeStatus.installed {
                        appState.openApp(at: appState.traeStatus.path)
                    } else {
                        appState.installTraeCN()
                    }
                }

                if !appState.config.traeExtensions.isEmpty {
                    let extInstalled = appState.extensionStatuses.filter(\.installed).count
                    let extTotal = appState.extensionStatuses.count
                    let extNames = appState.extensionStatuses.map { "\($0.installed ? "✓" : "○") \($0.spec.name)" }.joined(separator: "   ")
                    quickRow(
                        icon: .dbcode,
                        title: "Trae CN 插件",
                        subtitle: extNames.isEmpty ? "检测中" : extNames,
                        ready: extTotal > 0 && extInstalled == extTotal,
                        statusOverride: extTotal > 0 ? (extInstalled == extTotal ? "✓ 已装 \(extInstalled)/\(extTotal)" : "缺 \(extTotal - extInstalled) 项") : nil,
                        actionTitle: extInstalled == extTotal ? "管理" : "安装"
                    ) {
                        if extInstalled == extTotal {
                            appState.selectedSection = .softwarePlugins
                        } else {
                            appState.installAllRequiredExtensions()
                        }
                    }
                }

                quickRow(
                    icon: .git,
                    title: "Git",
                    subtitle: appState.gitStatus.installed ? "v\(appState.gitStatus.version)" : "未安装",
                    ready: appState.gitStatus.installed,
                    actionTitle: appState.gitStatus.installed ? "已就绪" : "安装"
                ) {
                    if !appState.gitStatus.installed {
                        appState.installGit()
                    }
                }
            }
        }
    }

    private func quickRow(
        icon: BrandIconKind,
        title: String,
        subtitle: String,
        ready: Bool,
        isOptional: Bool = false,
        statusOverride: String? = nil,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let scanningInitial = appState.isScanning && !appState.hasCompletedInitialScan
        return HStack(spacing: 12) {
            BrandIconView(kind: icon, size: 28)
                .opacity((ready || scanningInitial) ? 1.0 : 0.45)

            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .frame(width: 118, alignment: .leading)

            Text(scanningInitial ? "检测中..." : subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if scanningInitial {
                StatusBadge(text: "检测中...", color: .secondary)
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 58, alignment: .trailing)
            } else {
                StatusBadge(
                    text: statusOverride ?? (ready ? "✓ 已安装" : "未安装"),
                    color: ready ? .green : (isOptional ? .secondary : .orange)
                )

                if ready && actionTitle == "已就绪" {
                    Color.clear
                        .frame(width: 58, height: 1)
                } else {
                    Button(actionTitle, action: action)
                        .nativeGlassButton(prominent: !ready && !isOptional)
                        .frame(minWidth: 58, alignment: .trailing)
                        .disabled(appState.isBusy || appState.isScanning)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 内置课程包

    private var courseDeployCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("团团笔记课程包")
                        .font(.system(size: 16, weight: .semibold))
                    StatusBadge(
                        text: appState.courseDeployed ? "已部署" : "内置离线",
                        color: appState.courseDeployed ? .green : .blue
                    )
                    Spacer()
                    Button("解锁参考版") {
                        passcodeInput = ""
                        showUnlockSheet = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 13))
                }

                Divider()

                HStack(spacing: 10) {
                    Text(appState.courseTargetPath)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Button("更改目录") {
                        appState.chooseCourseDirectory()
                    }
                    .nativeGlassButton()
                }

                HStack(spacing: 20) {
                    Toggle("预置 liquid-glass 技能", isOn: $appState.preinstallLiquidGlass)
                    Toggle("自动安装 Flask 依赖", isOn: $appState.installCourseDepsGlobally)
                }
                .font(.system(size: 13))

                HStack(spacing: 10) {
                    Button {
                        appState.deployCourseResources()
                    } label: {
                        ButtonIconText(appState.courseDeployed ? "重新释放" : "释放课程包", systemImage: "square.and.arrow.down.on.square")
                    }
                    .nativeGlassButton(prominent: true)
                    .disabled(appState.isBusy)

                    Button {
                        appState.openCourseInTraeCN()
                    } label: {
                        ButtonIconText("Trae CN 打开", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .nativeGlassButton()
                    .disabled(!appState.courseDeployed)

                    Button {
                        appState.revealCourseInFinder()
                    } label: {
                        ButtonIconText("Finder", systemImage: "folder")
                    }
                    .nativeGlassButton()
                    .disabled(!appState.courseDeployed)

                    Button {
                        appState.openPromptSheet()
                    } label: {
                        ButtonIconText("练习单", systemImage: "doc.text")
                    }
                    .nativeGlassButton()
                }
            }
        }
    }

    private var unlockCompleteSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("解锁 02-complete 参考版")
                .font(.headline)
            SecureField("输入课堂口令", text: $passcodeInput)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showUnlockSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("解锁") {
                    let code = passcodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    showUnlockSheet = false
                    appState.unlockCompleteCourse(passcode: code)
                }
                .buttonStyle(.borderedProminent)
                .disabled(passcodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
