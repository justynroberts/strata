// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore
import SwiftUI

/// Every colour in the app. Neutrals, text and accent are the Carbon Elegance palette.
enum Theme {
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    enum NS {
        static let bg = hex(0x121212)
        static let side = hex(0x0D0D0E)
        static let surface = hex(0x1E1E1E)
        static let raised = hex(0x2A2A2C)
        static let line = NSColor.white.withAlphaComponent(0.09)
        static let lineStrong = NSColor.white.withAlphaComponent(0.17)
        static let text = hex(0xE9E8EC)
        static let text2 = hex(0xB0AEB6)
        static let text3 = hex(0x8C8A93)
        static let accent = hex(0xBB86FC)
        static let select = hex(0x43335F)
        static let selectIdle = hex(0x2B2A2F)
        static let hover = NSColor.white.withAlphaComponent(0.05)
        static let danger = hex(0xE5737F)
        static let warn = hex(0xE0A94A)
        static let good = hex(0x7FBF7F)
        static let folderBack = hex(0x57506A)
        static let folderFront = hex(0x7A7192)
        static func kind(_ k: FileKind) -> NSColor {
            switch k {
            case .folder: return hex(0x7A7192)
            case .image: return hex(0xCF6679)
            case .video: return hex(0xE88D57)
            case .audio: return hex(0xD9B24A)
            case .document: return hex(0x7C93D6)
            case .code: return hex(0x3FB5A3)
            case .archive: return hex(0xA5835F)
            case .app: return hex(0x8DAF57)
            case .other: return hex(0x66646D)
            }
        }
        static func git(_ s: GitStatus.State) -> NSColor {
            switch s { case .untracked: return good; case .staged: return kind(.code); case .modified: return warn; case .conflict: return danger }
        }
        static func tag(_ name: String) -> NSColor {
            switch name.lowercased() {
            case "red": return .systemRed
            case "orange": return .systemOrange
            case "yellow": return .systemYellow
            case "green": return .systemGreen
            case "blue": return .systemBlue
            case "purple": return .systemPurple
            default: return .systemGray
            }
        }
    }
    static let bg = Color(NS.bg), side = Color(NS.side), surface = Color(NS.surface), raised = Color(NS.raised)
    static let line = Color(NS.line), lineStrong = Color(NS.lineStrong)
    static let text = Color(NS.text), text2 = Color(NS.text2), text3 = Color(NS.text3)
    static let accent = Color(NS.accent), select = Color(NS.select), selectIdle = Color(NS.selectIdle), hover = Color(NS.hover)
    static let danger = Color(NS.danger), warn = Color(NS.warn), good = Color(NS.good)
    static func kind(_ k: FileKind) -> Color { Color(NS.kind(k)) }
}

enum Fmt {
    private static let bytesF: ByteCountFormatter = { let f = ByteCountFormatter(); f.countStyle = .file; return f }()
    static func bytes(_ n: Int64) -> String { n == 0 ? "0 KB" : bytesF.string(fromByteCount: n) }
    private static let memF: ByteCountFormatter = { let f = ByteCountFormatter(); f.countStyle = .memory; return f }()
    /// Memory is sold in binary units: a 16 GB Mac should say 16 GB.
    static func memory(_ n: Int64) -> String { n == 0 ? "0 KB" : memF.string(fromByteCount: n) }
    private static let dayF: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()
    static func date(_ d: Date) -> String { d == .distantPast ? "–" : dayF.string(from: d) }
    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n.formatted()) \(n == 1 ? one : many ?? one + "s")" }
    static func path(_ p: String) -> String {
        if Remote.isRemote(p) { return Remote.spoken(p) }
        let h = NSHomeDirectory()
        return p == h ? "~" : p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
    }
    static func name(_ p: String) -> String { p == "/" ? "Macintosh HD" : p == NSHomeDirectory() ? "Home" : (p as NSString).lastPathComponent }
}

// MARK: Small controls

struct IconButton: View {
    let symbol: String
    let help: String
    var on = false
    var size: CGFloat = 14
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
                .foregroundStyle(on ? Theme.accent : hover ? Theme.text : Theme.text2)
                .frame(width: 28, height: 26)
                .background(hover && enabled ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.35)
        .onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}

struct SolidButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(!enabled ? Theme.text3 : primary ? Color(Theme.hex(0x1A1026)) : Theme.text)
            .padding(.horizontal, 12).frame(height: 28)
            .background(primary && enabled ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(primary && enabled ? .clear : Theme.lineStrong))
            .opacity(c.isPressed ? 0.75 : 1)
    }
}

/// The signature: what something is made of, by bytes, in the kind colours.
struct StrataStrip: View {
    let stats: FolderStats
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            let layers = stats.layers, total = max(1, Double(stats.bytes)), gap = 1.0
            let usable = max(0, g.size.width - gap * Double(max(0, layers.count - 1)))
            HStack(spacing: gap) {
                ForEach(layers, id: \.kind) { l in
                    Rectangle().fill(Theme.kind(l.kind)).frame(width: max(1, usable * Double(l.bytes) / total))
                }
            }.frame(width: g.size.width, alignment: .leading).clipped()
        }
        .frame(height: height).clipShape(RoundedRectangle(cornerRadius: 2))
        .accessibilityLabel(stats.layers.prefix(4).map { "\($0.kind.title) \(Fmt.bytes($0.bytes))" }.joined(separator: ", "))
    }
}
