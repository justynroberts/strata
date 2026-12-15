// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore
import SwiftUI

/// Treemap of everything below a folder: area is bytes, colour is kind.
struct SpaceMap: NSViewRepresentable {
    let window: WindowModel
    let tab: BrowserTab
    let root: DiskNode
    var selection: Set<String>
    @Binding var hover: DiskNode?

    func makeNSView(context: Context) -> MapView { let v = MapView(); v.act = Interaction(window, tab: tab); return v }
    func updateNSView(_ v: MapView, context: Context) {
        v.onHover = { n in if hover !== n { hover = n } }
        if v.root !== root { v.root = root; v.relayout() }
        if v.selection != selection { v.selection = selection; v.needsDisplay = true }
        window.adopt(v, tab)
    }

    final class MapView: NSView {
        var act: Interaction!
        var root: DiskNode?
        var selection: Set<String> = []
        var onHover: ((DiskNode?) -> Void)?
        private struct Cell { let node: DiskNode; let rect: CGRect; let depth: Int; let header: Bool }
        private var cells: [Cell] = []
        private var laid = CGSize.zero
        private let mark = CALayer()

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            mark.borderWidth = 2; mark.borderColor = Theme.NS.text.cgColor; mark.isHidden = true; mark.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(mark)
            setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Space map")
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() { super.layout(); if bounds.size != laid { relayout() } }

        func relayout() {
            laid = bounds.size
            cells = []
            mark.isHidden = true
            if let r = root { place(r, in: bounds.insetBy(dx: 1, dy: 1), depth: 0) }
            needsDisplay = true
        }
        private func place(_ n: DiskNode, in rect: CGRect, depth: Int) {
            // Below this a box can't be told apart or clicked, so stop.
            let kids = n.children.filter { $0.bytes > 0 }
            for (k, r) in zip(kids, Treemap.layout(kids.map { Double($0.bytes) }, in: rect)) where r.width >= 2.5 && r.height >= 2.5 {
                let opens = k.isDirectory && k.kind == .folder && !k.children.isEmpty && r.width > 34 && r.height > 34 && depth < 7
                let header = opens && r.width > 56 && r.height > 46
                cells.append(Cell(node: k, rect: r, depth: depth, header: header))
                if opens {
                    var i = r.insetBy(dx: 2.5, dy: 2.5)
                    if header { i.origin.y += 15; i.size.height -= 15 }
                    place(k, in: i, depth: depth + 1)
                }
            }
        }

        override func draw(_ dirty: NSRect) {
            Theme.NS.bg.setFill(); bounds.fill()
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
            for c in cells where c.rect.intersects(dirty) {
                let r = c.rect.insetBy(dx: 0.5, dy: 0.5)
                let folder = c.node.isDirectory && c.node.kind == .folder
                if folder {
                    // Deeper folders sit on slightly lighter ground.
                    NSColor(white: 0.12 + CGFloat(c.depth) * 0.025, alpha: 1).setFill()
                } else {
                    Theme.NS.kind(c.node.kind).withAlphaComponent(c.node.isRemainder ? 0.35 : 0.82).setFill()
                }
                r.fill(using: .sourceOver)
                if folder, !c.header, c.rect.width <= 34 || c.rect.height <= 34 {
                    Theme.NS.kind(c.node.stats.layers.first?.kind ?? .other).withAlphaComponent(0.6).setFill(); r.insetBy(dx: 1, dy: 1).fill(using: .sourceOver)
                }
                if c.header {
                    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: Theme.NS.text2, .paragraphStyle: para]
                    let size = Fmt.bytes(c.node.bytes)
                    let label = r.width > 130 ? "\(c.node.name)  \(size)" : c.node.name
                    (label as NSString).draw(in: CGRect(x: r.minX + 4, y: r.minY + 2, width: r.width - 8, height: 14), withAttributes: a)
                } else if !folder, r.width > 58, r.height > 20 {
                    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: Theme.NS.side, .paragraphStyle: para]
                    (c.node.name as NSString).draw(in: CGRect(x: r.minX + 4, y: r.minY + 3, width: r.width - 8, height: 14), withAttributes: a)
                    if r.height > 36 { (Fmt.bytes(c.node.bytes) as NSString).draw(in: CGRect(x: r.minX + 4, y: r.minY + 16, width: r.width - 8, height: 14), withAttributes: a) }
                }
                if !c.node.isRemainder, selection.contains(c.node.path) {
                    Theme.NS.accent.setStroke(); let p = NSBezierPath(rect: r.insetBy(dx: 1, dy: 1)); p.lineWidth = 3; p.stroke()
                }
            }
        }

        private func hit(_ e: NSEvent) -> Cell? { let p = convert(e.locationInWindow, from: nil); return cells.last { $0.rect.contains(p) } }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        override func mouseMoved(with e: NSEvent) {
            let c = hit(e)
            mark.isHidden = c == nil
            if let c { mark.frame = c.rect }
            onHover?(c?.node)
        }
        override func mouseExited(with e: NSEvent) { mark.isHidden = true; onHover?(nil) }
        override func mouseDown(with e: NSEvent) {
            window?.makeFirstResponder(self); act.activate()
            guard let c = hit(e) else { act.tab.selection = []; return }
            if e.clickCount == 2 {
                // Open the outermost folder under the pointer, so drilling goes one level at a time.
                let p = convert(e.locationInWindow, from: nil)
                if let d = cells.first(where: { $0.rect.contains(p) && $0.node.isDirectory && $0.node.kind == .folder }) { act.tab.mapFocus.append(d.node); act.tab.selection = [] }
                else if !c.node.isRemainder { Cmd.open.run(act.window) }
                return
            }
            guard !c.node.isRemainder else { return }
            if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.shift) { act.tab.selection.formSymmetricDifference([c.node.path]) }
            else { act.tab.selection = [c.node.path] }
            QuickLook.shared.selectionChanged(act.window)
        }
        override func menu(for e: NSEvent) -> NSMenu? {
            window?.makeFirstResponder(self)
            return act.menu(clicked: hit(e).flatMap { $0.node.isRemainder ? nil : FileItem(url: URL(fileURLWithPath: $0.node.path)) })
        }
        override func keyDown(with e: NSEvent) {
            if e.charactersIgnoringModifiers == "\u{7f}", act.tab.mapFocus.count > 1 { act.tab.mapFocus.removeLast(); return }
            if !act.key(e, typeSelect: false) { super.keyDown(with: e) }
        }
    }
}
