import SwiftUI

struct SoftwarePluginsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var confirmTarget: UninstallTarget?

    private enum UninstallTarget: Identifiable {
        case trae
        case git
        case ext(TraeExtensionSpec)

        var id: String {
            switch self {
            case .trae: return "trae"
            case .git: return "git"
            case .ext(let s): return "ext:\(s.id)"
            }
        }

        var title: String {
            switch self {
            case .trae: return "确认卸载 Trae CN？"
            case .git: return "确认卸载 Git？"
            case .ext(let s): return "确认卸载插件 \(s.name)？"
            }
        }

        var message: String {
            switch self {
            case .trae: return "将移除 Trae CN.app 与 /usr/local/bin/trae-cn 软链。"
            case .git: return "Homebrew 安装将执行 brew uninstall git；系统命令行工具将移除 CommandLineTools。"
            case .ext(let s): return "将从 Trae CN 中移除扩展 \(s.id)。"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if appState.isScanning {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在检测全机已安装软件...")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                traeCard
                if !appState.config.traeExtensions.isEmpty {
                    extensionsCard
                }
                gitCard
            }
            .padding(20)
        }
        .confirmationDialog(
            confirmTarget?.title ?? "确认卸载",
            isPresented: Binding(
                get: { confirmTarget != nil },
                set: { if !$0 { confirmTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认卸载", role: .destructive) {
                guard let target = confirmTarget else { return }
                confirmTarget = nil
                switch target {
                case .trae: appState.uninstallTraeCN()
                case .git: appState.uninstallGit()
                case .ext(let spec): appState.uninstallExtension(spec)
                }
            }
            Button("取消", role: .cancel) {
                confirmTarget = nil
            }
        } message: {
            Text(confirmTarget?.message ?? "")
        }
    }

    private var traeCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    BrandIconView(kind: .traeCN(appPath: appState.traeStatus.path), size: 42)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Trae CN")
                                .font(.system(size: 16, weight: .semibold))
                            StatusBadge(
                                text: appState.traeStatus.installed ? "✓ 已安装 · v\(appState.traeStatus.version)" : "未安装",
                                color: appState.traeStatus.installed ? .green : .orange
                            )
                        }
                        Text("AI 原生开发工具 · 官网 trae.cn 国内高速直连")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if appState.traeStatus.installed {
                        Button("打开") {
                            appState.openApp(at: appState.traeStatus.path)
                        }
                        .nativeGlassButton()

                        Button(role: .destructive) {
                            confirmTarget = .trae
                        } label: {
                            Image(systemName: "trash")
                        }
                        .nativeGlassButton()
                        .disabled(appState.isBusy)
                        .help("卸载 Trae CN")
                    }

                    Button(appState.traeStatus.installed ? "重装" : "安装") {
                        appState.installTraeCN()
                    }
                    .nativeGlassButton(prominent: !appState.traeStatus.installed)
                    .disabled(appState.isBusy)
                }

                HStack(spacing: 16) {
                    Button("打开官网下载页") {
                        appState.openOfficialTraeWebsite()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12.5))

                    Button("安装已下载安装包") {
                        appState.installTraeCNFromDownloads()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12.5))
                    .disabled(appState.isBusy)
                }
                .padding(.leading, 56)
            }
        }
    }

    private var extensionsCard: some View {
        NativeCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Trae CN 插件")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button("离线 .vsix") {
                        appState.installLocalVsixViaPicker()
                    }
                    .nativeGlassButton()
                    .disabled(!appState.traeStatus.installed || appState.isBusy)

                    Button("全部安装") {
                        appState.installAllRequiredExtensions()
                    }
                    .nativeGlassButton(prominent: true)
                    .disabled(!appState.traeStatus.installed || appState.isBusy)
                }

                Divider()

                ForEach(appState.extensionStatuses) { ext in
                    HStack(spacing: 12) {
                        BrandIconView(kind: .forExtensionId(ext.spec.id), size: 32)
                            .opacity(ext.installed ? 1.0 : 0.45)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(ext.spec.name)
                                    .font(.system(size: 14.5, weight: .semibold))
                                StatusBadge(
                                    text: ext.installed ? "✓ 已安装" + (ext.installedVersion.map { " · v\($0)" } ?? "") : "未安装",
                                    color: ext.installed ? .green : .orange
                                )
                            }
                            Text(ext.spec.description)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if ext.installed {
                            Button(role: .destructive) {
                                confirmTarget = .ext(ext.spec)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .nativeGlassButton()
                            .disabled(!appState.traeStatus.installed || appState.isBusy)
                            .help("卸载插件")
                        }

                        Button(ext.installed ? "重装" : "安装") {
                            appState.installExtension(ext.spec)
                        }
                        .nativeGlassButton(prominent: !ext.installed)
                        .disabled(!appState.traeStatus.installed || appState.isBusy)
                    }
                    .padding(.vertical, 3)

                    if ext.id != appState.extensionStatuses.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var gitCard: some View {
        NativeCard {
            HStack(spacing: 14) {
                BrandIconView(kind: .git, size: 42)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Git")
                            .font(.system(size: 16, weight: .semibold))
                        StatusBadge(
                            text: appState.gitStatus.installed ? "✓ 已安装 · v\(appState.gitStatus.version)" : "未安装",
                            color: appState.gitStatus.installed ? .green : .orange
                        )
                    }
                    Text(appState.gitStatus.installed ? appState.gitStatus.path : "Apple 命令行开发者工具")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if appState.gitStatus.installed {
                    Button(role: .destructive) {
                        confirmTarget = .git
                    } label: {
                        Image(systemName: "trash")
                    }
                    .nativeGlassButton()
                    .disabled(appState.isBusy)
                    .help("卸载 Git")
                }

                Button(appState.gitStatus.installed ? "重装" : "安装") {
                    appState.installGit()
                }
                .nativeGlassButton(prominent: !appState.gitStatus.installed)
                .disabled(appState.isBusy)
            }
        }
    }
}
