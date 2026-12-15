// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore
import SwiftUI

/// Icon view, and the strip along the bottom of the gallery.
struct IconGrid: NSViewRepresentable {
    let window: WindowModel
    let tab: BrowserTab
    var items: [FileItem]
    var selection: Set<String>
    var revision: Int
    var size: CGFloat
    var active: Bool
    var strip = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.build() }
    func updateNSView(_ v: NSScrollView, context: Context) {
        _ = (StatsStore.shared.revision, tab.renaming, tab.reveal, AppState.shared.cutPaths)
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        var p: IconGrid
        let act: Interaction
        let view = Grid()
        private var items: [FileItem] = []
        private var rows: [String: Int] = [:]
        private var lastRevision = -1, lastStats = -1, lastSize: CGFloat = 0
        private var lastCut: Set<String> = []

        init(_ g: IconGrid) { p = g; act = Interaction(g.window, tab: g.tab) }

        func build() -> NSScrollView {
            view.act = act; view.owner = self
            let l = NSCollectionViewFlowLayout()
            l.scrollDirection = p.strip ? .horizontal : .vertical
            l.minimumLineSpacing = p.strip ? 4 : 10; l.minimumInteritemSpacing = p.strip ? 4 : 8
            l.sectionInset = NSEdgeInsets(top: p.strip ? 6 : 14, left: 14, bottom: p.strip ? 6 : 14, right: 14)
            view.collectionViewLayout = l
            view.dataSource = self; view.delegate = self
            view.isSelectable = true; view.allowsMultipleSelection = true
            view.backgroundColors = [p.strip ? Theme.NS.side : Theme.NS.bg]
            view.register(Tile.self, forItemWithIdentifier: .init("tile"))
            view.registerForDraggedTypes(Interaction.dragTypes)
            view.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: true)
            view.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
            let s = NSScrollView()
            s.documentView = view; s.hasVerticalScroller = !p.strip; s.hasHorizontalScroller = p.strip
            s.autohidesScrollers = true; s.borderType = .noBorder; s.backgroundColor = p.strip ? Theme.NS.side : Theme.NS.bg
            return s
        }

        func update(_ g: IconGrid) {
            p = g
            if NameField.isEditing(in: view) { return }
            let stats = StatsStore.shared.revision
            if g.size != lastSize { lastSize = g.size; view.collectionViewLayout?.invalidateLayout(); if lastRevision == g.revision { view.reloadData() } }
            view.setDraggingSourceOperationMask(g.tab.isRemote ? [] : [.copy, .move, .link, .generic], forLocal: false)
            if g.revision != lastRevision {
                lastRevision = g.revision; lastStats = stats
                items = g.items
                rows = Dictionary(items.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
                view.reloadData()
            } else if stats != lastStats || lastCut != AppState.shared.cutPaths {
                lastStats = stats
                for case let t as Tile in view.visibleItems() { if let i = view.indexPath(for: t), items.indices.contains(i.item) { t.set(items[i.item], size: g.size, self) } }
            }
            lastCut = AppState.shared.cutPaths
            let want = Set(g.selection.compactMap { rows[$0].map { IndexPath(item: $0, section: 0) } })
            if want != view.selectionIndexPaths { view.selectionIndexPaths = want }
            if view.paneActive != g.active { view.paneActive = g.active }
            for case let t as Tile in view.visibleItems() { t.paint() }
            g.window.adopt(view, g.tab)
            if let r = g.tab.reveal, let i = rows[r] {
                DispatchQueue.main.async {
                    self.view.scrollToItems(at: [IndexPath(item: i, section: 0)], scrollPosition: self.p.strip ? .centeredHorizontally : .nearestHorizontalEdge)
                    if g.tab.reveal == r { g.tab.reveal = nil }
                }
            }
            if let r = g.tab.renaming, let i = rows[r] {
                DispatchQueue.main.async {
                    guard g.tab.renaming == r else { return }
                    self.view.scrollToItems(at: [IndexPath(item: i, section: 0)], scrollPosition: .nearestHorizontalEdge)
                    self.view.layoutSubtreeIfNeeded()
                    guard let t = self.view.item(at: i) as? Tile else { return }
                    t.label.begin(folder: self.items[i].isBrowsable) { [act = self.act, view = self.view, f = self.items[i]] v in act.rename(f, to: v, then: view) }
                }
            }
        }
        func item(at i: Int) -> FileItem? { items.indices.contains(i) ? items[i] : nil }

        func collectionView(_ c: NSCollectionView, draggingSession s: NSDraggingSession, willBeginAt pt: NSPoint, forItemsAt i: Set<IndexPath>) { Interaction.dragging = true }
        func collectionView(_ c: NSCollectionView, draggingSession s: NSDraggingSession, endedAt pt: NSPoint, dragOperation o: NSDragOperation) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Interaction.dragging = false } }
        func collectionView(_ c: NSCollectionView, numberOfItemsInSection s: Int) -> Int { items.count }
        func collectionView(_ c: NSCollectionView, itemForRepresentedObjectAt i: IndexPath) -> NSCollectionViewItem {
            let t = c.makeItem(withIdentifier: .init("tile"), for: i) as! Tile
            t.set(items[i.item], size: p.size, self)
            return t
        }
        func collectionView(_ c: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt i: IndexPath) -> NSSize {
            p.strip ? NSSize(width: p.size + 16, height: p.size + 28) : NSSize(width: max(p.size + 24, 96), height: p.size + 46)
        }
        private func push() {
            act.activate()
            let s = Set(view.selectionIndexPaths.compactMap { item(at: $0.item)?.path })
            if s != p.tab.selection { p.tab.selection = s }
            QuickLook.shared.selectionChanged(p.window)
        }
        func collectionView(_ c: NSCollectionView, didSelectItemsAt: Set<IndexPath>) { push() }
        func collectionView(_ c: NSCollectionView, didDeselectItemsAt: Set<IndexPath>) { push() }

        func collectionView(_ c: NSCollectionView, pasteboardWriterForItemAt i: IndexPath) -> NSPasteboardWriting? { items[i.item].url as NSURL }
        func collectionView(_ c: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath ip: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            let i = ip.pointee.item
            if op.pointee == .on, let f = item(at: i), f.isBrowsable, !p.tab.selection.contains(f.path) { return Interaction.operation(info, to: f.path) }
            op.pointee = .before
            return p.tab.path.map { Interaction.operation(info, to: $0) } ?? []
        }
        func collectionView(_ c: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            act.activate()
            let dest = dropOperation == .on ? item(at: indexPath.item)?.path : p.tab.path
            return dest.map { Interaction.drop(info, on: $0, p.window) } ?? false
        }
    }

    final class Grid: NSCollectionView {
        var act: Interaction!
        weak var owner: Coordinator?
        var paneActive = true
        override func keyDown(with e: NSEvent) { if !act.key(e) { super.keyDown(with: e) } }
        override func becomeFirstResponder() -> Bool { act.activate(); return super.becomeFirstResponder() }
        override func mouseDown(with e: NSEvent) {
            act.activate()
            super.mouseDown(with: e)
            if e.clickCount == 2, indexPathForItem(at: convert(e.locationInWindow, from: nil)) != nil { Cmd.open.run(act.window) }
        }
        override func menu(for e: NSEvent) -> NSMenu? {
            window?.makeFirstResponder(self)
            return act.menu(clicked: indexPathForItem(at: convert(e.locationInWindow, from: nil)).flatMap { owner?.item(at: $0.item) })
        }
    }

    final class Tile: NSCollectionViewItem {
        let box = Box(), pic = NSImageView(), label = NameField(size: 12), cloud = NSImageView()
        private var path = "", req: Any?
        private weak var owner: Coordinator?
        private var picSize: [NSLayoutConstraint] = []

        final class Box: NSView {
            var fill: NSColor = .clear, ring: NSColor?
            var labelRect = NSRect.zero
            override func draw(_ r: NSRect) {
                fill.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
                if let c = ring { c.setStroke(); let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5); p.lineWidth = 2; p.stroke() }
            }
        }
        override func loadView() {
            view = box
            pic.imageScaling = .scaleProportionallyUpOrDown
            pic.wantsLayer = true
            label.alignment = .center; label.maximumNumberOfLines = 2; label.cell?.wraps = true; label.lineBreakMode = .byTruncatingMiddle
            cloud.contentTintColor = Theme.NS.text2
            for v in [pic, label, cloud] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v) }
            picSize = [pic.widthAnchor.constraint(equalToConstant: 64), pic.heightAnchor.constraint(equalToConstant: 64)]
            NSLayoutConstraint.activate(picSize + [
                cloud.topAnchor.constraint(equalTo: box.topAnchor, constant: 5), cloud.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
                pic.topAnchor.constraint(equalTo: box.topAnchor, constant: 6), pic.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                label.topAnchor.constraint(equalTo: pic.bottomAnchor, constant: 4),
                label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4), label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
                label.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor, constant: -2),
            ])
        }
        func set(_ f: FileItem, size: CGFloat, _ o: Coordinator) {
            owner = o
            let fresh = path != f.path
            path = f.path
            if !label.editing { label.stringValue = f.name }
            label.maximumNumberOfLines = o.p.strip ? 1 : 2
            picSize.forEach { $0.constant = size }
            view.toolTip = f.name
            view.alphaValue = AppState.shared.cutPaths.contains(f.path) ? 0.45 : f.isHidden ? 0.6 : 1
            cloud.image = Artwork.cloudBadge(f.cloud); cloud.isHidden = cloud.image == nil
            view.setAccessibilityLabel(f.name + (cloud.isHidden ? "" : ", \(f.cloud?.title ?? "")"))
            if let c = Artwork.cachedThumb(f, size: size) { pic.image = c }
            else {
                if fresh || f.isBrowsable || pic.image == nil { pic.image = Artwork.icon(f, size: size) }
                if Artwork.wantsThumb(f) { _ = Artwork.thumb(f, size: size) { [weak self] i in if self?.path == f.path { self?.pic.image = i } } }
            }
            paint()
        }
        override var isSelected: Bool { didSet { paint() } }
        override var highlightState: NSCollectionViewItem.HighlightState { didSet { paint() } }
        func paint() {
            let on = isSelected || highlightState == .forSelection
            box.fill = on ? (owner?.view.paneActive == true ? Theme.NS.select : Theme.NS.selectIdle) : .clear
            box.ring = highlightState == .asDropTarget ? Theme.NS.accent : nil
            box.needsDisplay = true
        }
    }
}
