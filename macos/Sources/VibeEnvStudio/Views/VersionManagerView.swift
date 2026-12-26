import SwiftUI

struct VersionManagerView: View {
    @EnvironmentObject private var appState: AppState
    @State private var setInstalledAsDefault = true
    @State private var pendingUninstall: InstalledVersion?

    private var installedList: [InstalledVersion] {
        appState.selectedRuntimeTab == .python ? appState.installedPythons : appState.installedNodes
    }

    private var remoteList: [RemoteVersionItem] {
        appState.selectedRuntimeTab == .python ? appState.remotePythons : appState.remoteNodes
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("", selection: $appState.selectedRuntimeTab) {
                        ForEach(RuntimeKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    Spacer()

                    Button {
                        appState.openVerificationTerminal(for: appState.selectedRuntimeTab)
                    } label: {
                        ButtonIconText("终端验证", systemImage: "terminal")
                    }
                    .nativeGlassButton()
                }

                activeGlobalBanner
                installedVersionsCard
                remoteCatalogCard
            }
            .padding(20)
        }
        .confirmationDialog(
            "卸载 \(pendingUninstall?.kind.rawValue ?? "") \(pendingUninstall?.version ?? "")？",
            isPresented: Binding(
                get: { pendingUninstall != nil },
                set: { if !$0 { pendingUninstall = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认卸载", role: .destructive) {
                if let target = pendingUninstall {
                    appState.uninstallVersion(target)
                }
                pendingUninstall = nil
            }
            Button("取消", role: .cancel) {
                pendingUninstall = nil
            }
        } message: {
            Text(pendingUninstall?.rootDirectory ?? "")
        }
    }

    private var activeGlobalBanner: some View {
        NativeCard {
            let isPython = appState.selectedRuntimeTab == .python
            let activeVer = isPython ? appState.systemSummary.activePythonVersion : appState.systemSummary.activeNodeVersion
            let activePath = isPython ? appState.systemSummary.activePythonPath : appState.systemSummary.activeNodePath

            HStack(spacing: 14) {
                BrandIconView(kind: isPython ? .python : .node, size: 42)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("当前全机 \(appState.selectedRuntimeTab.rawValue)")
                            .font(.system(size: 16.5, weight: .semibold))
                        StatusBadge(
                            text: activeVer ?? "未安装",
                            color: activeVer != nil ? .green : .orange
                        )
                    }
                    Text(activePath ?? "未检测到")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !appState.systemSummary.pathPriorityOk {
                    Button("修复 PATH") {
                        appState.repairGlobalPath()
                    }
                    .nativeGlassButton(prominent: true)
                    .tint(.orange)
                    .disabled(appState.isBusy)
                }
            }
        }
    }

    private var installedVersionsCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本机已装")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text("\(installedList.count) 个版本")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                Divider()

                if installedList.isEmpty {
                    Text("暂未检测到，请从下方国内镜像安装。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(installedList) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.isGlobalActive ? "checkmark.seal.fill" : "circle")
                                .foregroundStyle(item.isGlobalActive ? .green : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(item.version)
                                        .font(.system(size: 14.5, weight: .semibold))
                                    StatusBadge(text: item.source.rawValue, color: badgeColor(item.source))
                                    if item.isGlobalActive {
                                        StatusBadge(text: "默认", color: .green)
                                    }
                                }
                                Text(item.executablePath)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            if !item.isGlobalActive {
                                Button("设为默认") {
                                    appState.setGlobalDefault(item)
                                }
                                .nativeGlassButton(prominent: true)
                                .disabled(appState.isBusy)
                            }

                            if item.canUninstall {
                                Button(role: .destructive) {
                                    pendingUninstall = item
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .nativeGlassButton()
                                .disabled(appState.isBusy)
                                .help("卸载")
                            }
                        }
                        .padding(.vertical, 3)

                        if item.id != installedList.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var remoteCatalogCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("国内镜像下载")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Toggle("装后设为默认", isOn: $setInstalledAsDefault)
                        .font(.system(size: 13))
                        .toggleStyle(.checkbox)
                }

                Divider()

                if appState.isLoadingRemoteCatalog && remoteList.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("加载中...")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
                        ForEach(remoteList) { item in
                            GlassInsetRow {
                                HStack {
                                    HStack(spacing: 6) {
                                        Text(item.version)
                                            .font(.system(size: 14.5, weight: .semibold))
                                        if let tag = item.tag {
                                            StatusBadge(text: tag, color: tag.contains("推荐") ? .blue : .purple)
                                        }
                                    }
                                    Spacer()
                                    Button(item.isInstalled ? "重装" : "安装") {
                                        appState.installRemoteVersion(item, setAsDefault: setInstalledAsDefault)
                                    }
                                    .nativeGlassButton()
                                    .disabled(appState.isBusy)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func badgeColor(_ source: InstallSourceKind) -> Color {
        switch source {
        case .officialFramework, .vibeManaged: return .blue
        case .homebrew: return .orange
        case .nvm: return .purple
        case .system: return .gray
        }
    }
}
