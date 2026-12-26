import SwiftUI

// MARK: - macOS 26 原生视觉规范适配层
// 遵循 Apple macOS 26 System Settings 规范：
// 1) 液态玻璃（Liquid Glass）专用于系统侧边栏、工具栏与底部悬浮面板；
// 2) 内容区卡片使用清爽原生分组表面（不套 NSVisualEffectView 避免污染按钮文字色彩）；
// 3) 卡片内按钮使用原生 .bordered / .borderedProminent（无多余悬浮重阴影、蓝底纯白字高对比度）。

struct NativeCard<Content: View>: View {
    let cornerRadius: CGFloat
    let content: Content

    init(cornerRadius: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(
                shape.stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.75)
            )
    }
}

struct GlassInsetRow<Content: View>: View {
    let cornerRadius: CGFloat
    let content: Content

    init(cornerRadius: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(11)
            .background(Color.primary.opacity(0.03), in: shape)
            .overlay(
                shape.stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.6)
            )
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

/// 紧凑清晰的按钮图文标签
struct ButtonIconText: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
        }
    }
}

/// 卡片内按钮样式：采用 macOS 26 原生表单按钮，无悬浮重阴影、主按钮纯白高对比字
extension View {
    @ViewBuilder
    func nativeGlassButton(prominent: Bool = false) -> some View {
        if prominent {
            self
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        } else {
            self
                .buttonStyle(.bordered)
                .controlSize(.regular)
        }
    }

    @ViewBuilder
    func glassCanvasBackground() -> some View {
        self.background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    }
}
