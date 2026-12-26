import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $appState.selectedSection) { section in
                Label(section.rawValue, systemImage: section.icon)
                    .font(.system(size: 14, weight: .medium))
                    .tag(section)
                    .padding(.vertical, 5)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 260)
            .safeAreaInset(edge: .bottom) {
                sidebarStatusCard
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        } detail: {
            ZStack(alignment: .bottom) {
                Group {
                    switch appState.selectedSection {
                    case .quickStart:
                        QuickStartView()
                    case .versionManager:
                        VersionManagerView()
                    case .softwarePlugins:
                        SoftwarePluginsView()
                    case .settings:
                        SettingsMirrorView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom) {
                    if appState.activeTask != nil || appState.showLogDrawer {
                        Color.clear.frame(height: appState.showLogDrawer ? 210 : 76)
                    }
                }

                // 底部悬浮液态玻璃进度条 & 可折叠日志面板
                if appState.activeTask != nil || appState.showLogDrawer {
                    BottomStatusFooter()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .glassCanvasBackground()
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    Task { await appState.refreshAll() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(appState.isScanning || appState.isBusy)
                .help("重新体检全机环境")
            }

            ToolbarItem(placement: .automatic) {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        appState.showLogDrawer.toggle()
                    }
                } label: {
                    Label("日志", systemImage: appState.showLogDrawer ? "terminal.fill" : "terminal")
                }
                .help("查看执行日志")
            }
        }
        .alert(
            appState.alertTitle ?? "提示",
            isPresented: Binding(
                get: { appState.alertMessage != nil },
                set: { if !$0 { appState.alertTitle = nil; appState.alertMessage = nil } }
            )
        ) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(appState.alertMessage ?? "")
        }
        .alert(
            "该版本正被其他软件依赖",
            isPresented: Binding(
                get: { appState.pendingForceUninstall != nil },
                set: { if !$0 { appState.pendingForceUninstall = nil } }
            )
        ) {
            Button("忽略依赖强制卸载", role: .destructive) {
                if let pending = appState.pendingForceUninstall {
                    appState.pendingForceUninstall = nil
                    appState.uninstallVersion(pending.version, ignoreDependencies: true)
                }
            }
            Button("取消", role: .cancel) {
                appState.pendingForceUninstall = nil
            }
        } message: {
            Text("\(appState.pendingForceUninstall?.reason ?? "")\n\n如果强制卸载，上述依赖它的工具可能暂时无法运行，确认继续？")
        }
    }

    @ViewBuilder
    private var sidebarStatusCard: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let inner = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if appState.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                    Text("正在体检...")
                        .font(.system(size: 13, weight: .semibold))
                } else {
                    Circle()
                        .fill(appState.readinessScore.ready == appState.readinessScore.total ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text("就绪 \(appState.readinessScore.ready)/\(appState.readinessScore.total)")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            Text("VibeEnv v\(UpdateManager.shared.currentAppVersion) · \(appState.systemSummary.architecture == "arm64" ? "Apple Silicon" : "Intel")")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            inner.glassEffect(.regular, in: shape)
        } else {
            inner.background(.ultraThinMaterial, in: shape)
        }
        #else
        inner.background(.ultraThinMaterial, in: shape)
        #endif
    }
}

private struct BottomStatusFooter: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let content = VStack(spacing: 0) {
            if let task = appState.activeTask {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(task.title)
                                .font(.system(size: 13.5, weight: .semibold))
                            Spacer()
                            if let speed = task.speedText {
                                Text(speed)
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if let frac = task.fraction {
                                Text("\(Int(frac * 100))%")
                                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            }
                        }
                        if let frac = task.fraction {
                            ProgressView(value: frac)
                                .progressViewStyle(.linear)
                        }
                        Text(task.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            if appState.showLogDrawer {
                if appState.activeTask != nil {
                    Divider().opacity(0.4)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("执行日志 (\(appState.logs.count))")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("复制诊断报告") {
                            appState.copyDiagnosticReport()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(appState.logs) { entry in
                                    HStack(alignment: .top, spacing: 6) {
                                        Text(Self.timeFormatter.string(from: entry.timestamp))
                                            .foregroundStyle(.tertiary)
                                        Text("[\(entry.level.rawValue)]")
                                            .foregroundStyle(color(for: entry.level))
                                            .frame(width: 44, alignment: .leading)
                                        Text(entry.message)
                                            .textSelection(.enabled)
                                    }
                                    .font(.system(size: 12, design: .monospaced))
                                    .id(entry.id)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                        }
                        .frame(height: 135)
                        .onChange(of: appState.logs.count) { _ in
                            if let last = appState.logs.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.thickMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.8))
        }
        #else
        content
            .background(.thickMaterial, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.8))
        #endif
    }

    private func color(for level: LogEntry.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
