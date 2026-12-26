import AppKit
import SwiftUI

enum BrandIconKind {
    case python
    case node
    case traeCN(appPath: String?)
    case git
    case dbcode
    case pluginGeneric

    static func forExtensionId(_ id: String) -> BrandIconKind {
        switch id.lowercased() {
        case "dbcode.dbcode": return .dbcode
        default: return .pluginGeneric
        }
    }
}

/// 全部使用真实官方图标资源（本机已装 macOS App 优先直接读取系统真实图标，其余使用官方 PNG 图标）
struct BrandIconView: View {
    let kind: BrandIconKind
    var size: CGFloat = 32

    private var cornerRadius: CGFloat { size * 0.22 }

    var body: some View {
        switch kind {
        case .python:
            bundledImage(named: "icon_python", clipped: false)
        case .node:
            bundledImage(named: "icon_node", clipped: false)
        case .traeCN(let path):
            if let img = loadRealAppIcon(path: path) {
                rawNSImage(img, clipped: false)
            } else {
                bundledImage(named: "icon_trae", clipped: true)
            }
        case .git:
            bundledImage(named: "icon_git", clipped: false)
        case .dbcode:
            bundledImage(named: "icon_dbcode", clipped: false)
        case .pluginGeneric:
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.system(size: size * 0.56))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
        }
    }

    private func loadRealAppIcon(path: String?) -> NSImage? {
        guard let path, !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
    }

    @ViewBuilder
    private func bundledImage(named resourceName: String, clipped: Bool) -> some View {
        if let url = ResourceLocator.url(forResource: resourceName, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            rawNSImage(img, clipped: clipped)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: size * 0.6))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func rawNSImage(_ img: NSImage, clipped: Bool) -> some View {
        let base = Image(nsImage: img)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: clipped ? .fill : .fit)
            .frame(width: size, height: size)
        if clipped {
            base
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
                )
        } else {
            base
        }
    }
}
