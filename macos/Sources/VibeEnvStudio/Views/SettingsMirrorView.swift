import SwiftUI

struct SettingsMirrorView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                updateCard
                mirrorsCard
                latencyCard
                maintenanceCard
            }
            .padding(20)
        }
    }

    private var updateCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("VibeEnv 版本与更新")
                                .font(.system(size: 16, weight: .semibold))
                            StatusBadge(
                                text: "v\(UpdateManager.shared.currentAppVersion)",
                                color: .blue
                            )
                        }
                        Text("资源版本：\(UpdateManager.shared.currentResourcesVersion) · \(appState.updateStatusText)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Button("Gitee 发布页") {
                        appState.openGiteeReleases()
                    }
                    .nativeGlassButton()

                    let hasPendingUpdate = appState.updateResult.map { $0.hasAppUpdate || $0.hasResourceUpdate } ?? false
                    Button(appState.isCheckingUpdate ? "检测中..." : "检查更新") {
                        Task { await appState.checkForUpdates(silent: false) }
                    }
                    .nativeGlassButton(prominent: !hasPendingUpdate)
                    .disabled(appState.isCheckingUpdate || appState.isBusy)
                }

                if let res = appState.updateResult, (res.hasAppUpdate || res.hasResourceUpdate) {
                    Divider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(res.hasAppUpdate
                                 ? "发现新版 VibeEnv v\(res.manifest.appVersion)"
                                 : "发现最新课程与环境资源 v\(res.manifest.resourcesVersion)")
                                .font(.system(size: 13.5, weight: .semibold))
                            if let notes = res.manifest.notes, !notes.isEmpty {
                                Text(notes)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if res.hasAppUpdate {
                            Button("更新并重启") {
                                appState.applyAppUpdate()
                            }
                            .nativeGlassButton(prominent: true)
                            .disabled(appState.isBusy)
                        } else if res.hasResourceUpdate {
                            Button("热更新资源") {
                                appState.applyResourceHotUpdate()
                            }
                            .nativeGlassButton(prominent: true)
                            .disabled(appState.isBusy)
                        }
                    }
                }
            }
        }
    }

    private var mirrorsCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("国内镜像源")
                    .font(.system(size: 16, weight: .semibold))

                Divider()

                // pip 源
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("pip 源")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 68, alignment: .leading)
                        Picker("", selection: Binding(
                            get: { appState.selectedPipMirrorId },
                            set: { appState.applyPipMirrorSelection($0, systemWide: false) }
                        )) {
                            ForEach(appState.config.pipMirrors) { mirror in
                                Text(mirror.name).tag(mirror.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240, alignment: .leading)

                        Spacer()

                        Button("同步全机用户") {
                            appState.applyPipMirrorSelection(appState.selectedPipMirrorId, systemWide: true)
                        }
                        .nativeGlassButton()
                        .disabled(appState.isBusy)
                    }
                    Text(appState.systemSummary.activePipMirror ?? "未生效")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 76)
                        .textSelection(.enabled)
                }

                Divider()

                // npm 源
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("npm 源")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 68, alignment: .leading)
                        Picker("", selection: Binding(
                            get: { appState.selectedNpmMirrorId },
                            set: { appState.applyNpmMirrorSelection($0) }
                        )) {
                            ForEach(appState.config.npmMirrors) { mirror in
                                Text(mirror.name).tag(mirror.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240, alignment: .leading)
                        Spacer()
                    }
                    Text(appState.systemSummary.activeNpmRegistry ?? "未生效")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 76)
                        .textSelection(.enabled)
                }

                Divider()

                // 安装包下载源
                HStack {
                    Text("下载源")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 68, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { appState.selectedInstallerMirrorId },
                        set: { appState.applyInstallerMirrorSelection($0) }
                    )) {
                        ForEach(appState.config.installerMirrors) { mirror in
                            Text(mirror.name).tag(mirror.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    Spacer()
                }
            }
        }
    }

    private var latencyCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("镜像测速")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button {
                        appState.runLatencyTest()
                    } label: {
                        ButtonIconText(appState.isTestingLatency ? "测速中..." : "测速", systemImage: "speedometer")
                    }
                    .nativeGlassButton(prominent: true)
                    .disabled(appState.isTestingLatency)
                }

                if !appState.mirrorLatencies.isEmpty {
                    Divider()
                    ForEach(appState.mirrorLatencies) { item in
                        HStack {
                            Circle()
                                .fill(latencyColor(item))
                                .frame(width: 8, height: 8)
                            Text(item.name)
                                .font(.system(size: 14))
                            Spacer()
                            if let ms = item.latencyMs {
                                Text("\(ms) ms")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(latencyColor(item))
                            } else {
                                Text("超时")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
        }
    }

    private var maintenanceCard: some View {
        NativeCard {
            HStack(spacing: 12) {
                Text("下载缓存：\(appState.cacheSizeText)")
                    .font(.system(size: 14, weight: .medium))

                Spacer()

                Button("清理缓存") {
                    appState.clearDownloadCache()
                }
                .nativeGlassButton()
                .disabled(appState.isBusy)

                Button {
                    appState.copyDiagnosticReport()
                } label: {
                    ButtonIconText("复制诊断", systemImage: "doc.on.clipboard")
                }
                .nativeGlassButton(prominent: true)
            }
        }
    }

    private func latencyColor(_ item: MirrorLatency) -> Color {
        guard let ms = item.latencyMs, item.reachable else { return .red }
        if ms < 300 { return .green }
        if ms < 900 { return .orange }
        return .red
    }
}
