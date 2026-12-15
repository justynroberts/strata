// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore
import SwiftUI

/// The list view, and one column of the column view.
struct FileTable: NSViewRepresentable {
    enum Role: Equatable { case list, column(String) }
    let window: WindowModel
    let tab: BrowserTab
    var role: Role = .list
    var items: [FileItem]
    var selection: Set<String>
    var revision: Int
    var active: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.build() }
    func updateNSView(_ v: NSScrollView, context: Context) {
        // Reading these here is what subscribes the view to them.
        _ = (StatsStore.shared.revision, tab.renaming, tab.reveal, AppState.shared.cutPaths)
        context.coordinator.update(self)
    }

    final class Node: NSObject {
        var item: FileItem
        init(_ i: FileItem) { item = i }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var p: FileTable
        let act: Interaction
        let view = Outline()
        private var nodes: [String: Node] = [:]
        private var roots: [Node] = []
        private var applying = false
        private var lastRevision = -1, lastStats = -1
        private var biggest: Int64 = 1
        private var lastCut: Set<String> = []

        init(_ t: FileTable) { p = t; act = Interaction(t.window, tab: t.tab) }
        var isList: Bool { p.role == .list }

        func build() -> NSScrollView {
            view.act = act
            view.owner = self
            view.style = .plain
            view.backgroundColor = Theme.NS.bg
            view.gridStyleMask = []
            view.intercellSpacing = NSSize(width: 0, height: 0)
            view.rowHeight = isList ? 26 : 24
            view.allowsMultipleSelection = true
            view.indentationPerLevel = isList ? 16 : 0
            view.autoresizesOutlineColumn = false
            view.allowsTypeSelect = false
            view.focusRingType = .none
            view.columnAutoresizingStyle = .noColumnAutoresizing
            func col(_ id: String, _ title: String, _ w: CGFloat, _ min: CGFloat) {
                let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = w; c.minWidth = min
                c.headerCell = HeaderCell(textCell: title)
                view.addTableColumn(c)
            }
            col("name", "Name", 260, 140)
            if isList {
                col("modified", "Modified", 138, 80); col("size", "Size", 116, 60); col("kind", "Kind", 116, 50)
                let h = Header(); h.frame.size.height = 26; view.headerView = h
                view.cornerView = nil
            } else { view.headerView = nil }
            view.outlineTableColumn = view.tableColumns[0]
            view.dataSource = self; view.delegate = self
            view.target = self; view.doubleAction = #selector(double)
            view.registerForDraggedTypes(Interaction.dragTypes)
            view.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: true)
            view.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
            let s = NSScrollView()
            s.documentView = view; s.hasVerticalScroller = true; s.hasHorizontalScroller = false
            s.autohidesScrollers = true; s.drawsBackground = true; s.backgroundColor = Theme.NS.bg
            s.borderType = .noBorder
            return s
        }

        func update(_ t: FileTable) {
            p = t
            // Reloading now would apply a half-typed name. The rename ending brings us back here.
            if NameField.isEditing(in: view) { return }
            applying = true
            defer { applying = false }
            let stats = StatsStore.shared.revision
            // Other apps can't read a file on a server, so don't offer them one.
            view.setDraggingSourceOperationMask(t.tab.isRemote ? [] : [.copy, .move, .link, .generic], forLocal: false)
            if t.revision != lastRevision {
                lastRevision = t.revision; lastStats = stats
                var keep: [String: Node] = [:]
                roots = t.items.map { f in let n = nodes[f.path] ?? Node(f); n.item = f; keep[f.path] = n; return n }
                if isList { for k in t.tab.children.values { for f in k { let n = nodes[f.path] ?? Node(f); n.item = f; keep[f.path] = n } } }
                nodes = keep
                findBiggest()
                view.reloadData()
                if isList { for e in t.tab.expanded.sorted() { if let n = nodes[e] { view.expandItem(n) } } }
            } else if stats != lastStats {
                lastStats = stats
                if isList, t.tab.sort.key == .size, !view.isDragging, view.currentEditor() == nil {
                    // Sizes arriving changes the order. Let the model re-sort, then come back.
                    DispatchQueue.main.async { t.tab.refilter() }
                }
                findBiggest(); refreshVisible()
            }
            if lastCut != AppState.shared.cutPaths { lastCut = AppState.shared.cutPaths; refreshVisible() }
            var rows = IndexSet()
            for s in t.selection { if let n = nodes[s] { let r = view.row(forItem: n); if r >= 0 { rows.insert(r) } } }
            if rows != view.selectedRowIndexes { view.selectRowIndexes(rows, byExtendingSelection: false) }
            if view.paneActive != t.active { view.paneActive = t.active; view.enumerateAvailableRowViews { r, _ in r.needsDisplay = true } }
            if isList || owns(t.tab.path) {
                t.window.adopt(view, t.tab)
                if let r = t.tab.reveal, let n = nodes[r] {
                    let row = view.row(forItem: n)
                    if row >= 0 { DispatchQueue.main.async { self.view.scrollRowToVisible(row); if t.tab.reveal == r { t.tab.reveal = nil } } }
                }
                if let r = t.tab.renaming, nodes[r] != nil { DispatchQueue.main.async { self.beginRename(r) } }
            }
            view.headerView?.needsDisplay = true
        }
        private func owns(_ path: String?) -> Bool { if case let .column(c) = p.role { return c == path }; return false }

        private func size(_ f: FileItem) -> Int64? { f.isBrowsable ? StatsStore.shared.stats[f.path]?.bytes : f.size }
        private func findBiggest() { biggest = max(1, roots.lazy.compactMap { self.size($0.item) }.max() ?? 1) }
        private func refreshVisible() {
            let r = view.rows(in: view.visibleRect)
            for row in r.location..<(r.location + r.length) {
                guard let n = view.item(atRow: row) as? Node else { continue }
                for c in view.tableColumns.indices { if let cell = view.view(atColumn: c, row: row, makeIfNecessary: false) { fill(cell, n.item) } }
            }
        }

        func beginRename(_ path: String) {
            guard p.tab.renaming == path, let n = nodes[path] else { return }
            let row = view.row(forItem: n)
            guard row >= 0 else { return }
            view.scrollRowToVisible(row)
            guard let c = view.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCell else { return }
            c.label.begin(folder: n.item.isBrowsable) { [act, view] v in act.rename(n.item, to: v, then: view) }
        }

        // MARK: Data

        func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem i: Any?) -> Int {
            guard let n = i as? Node else { return roots.count }
            return p.tab.children[n.item.path]?.count ?? 0
        }
        func outlineView(_ o: NSOutlineView, child i: Int, ofItem item: Any?) -> Any {
            guard let n = item as? Node else { return roots[i] }
            let kids = p.tab.sortedChildren(n.item.path)
            guard kids.indices.contains(i) else { return n }
            let f = kids[i]
            if let hit = nodes[f.path] { return hit }
            let c = Node(f); nodes[f.path] = c; return c
        }
        func outlineView(_ o: NSOutlineView, isItemExpandable i: Any) -> Bool { isList && (i as! Node).item.isBrowsable && !p.tab.isSearching && !p.tab.isRemote }
        func outlineView(_ o: NSOutlineView, shouldExpandItem i: Any) -> Bool { if !applying { p.tab.expand((i as! Node).item.path) }; return true }
        func outlineViewItemDidCollapse(_ n: Notification) {
            if !applying, let x = n.userInfo?["NSObject"] as? Node { p.tab.collapse(x.item.path) }
        }
        func outlineViewSelectionDidChange(_ n: Notification) {
            guard !applying else { return }
            let paths = Set(view.selectedRowIndexes.compactMap { (view.item(atRow: $0) as? Node)?.item.path })
            act.activate()
            if case let .column(dir) = p.role {
                if !paths.isEmpty || dir == p.tab.path { p.tab.slide(to: dir, select: paths) }
            } else if p.tab.selection != paths { p.tab.selection = paths }
            QuickLook.shared.selectionChanged(p.window)
        }
        @objc private func double() {
            guard view.clickedRow >= 0, let n = view.item(atRow: view.clickedRow) as? Node else { return }
            Actions.open(p.tab.selected.isEmpty ? [n.item] : p.tab.selected, p.window)
        }
        func outlineView(_ o: NSOutlineView, didClick c: NSTableColumn) {
            guard let k = SortKey(rawValue: c.identifier.rawValue) else { return }
            p.tab.sort = p.tab.sort.key == k ? FileSort(key: k, ascending: !p.tab.sort.ascending) : FileSort(key: k, ascending: k.defaultAscending)
        }

        // MARK: Cells

        func outlineView(_ o: NSOutlineView, rowViewForItem i: Any) -> NSTableRowView? { Row() }
        func outlineView(_ o: NSOutlineView, viewFor c: NSTableColumn?, item: Any) -> NSView? {
            guard let c, let n = item as? Node else { return nil }
            let cell: NSView
            switch c.identifier.rawValue {
            case "name": cell = o.makeView(withIdentifier: c.identifier, owner: nil) ?? NameCell(id: c.identifier, chevron: !isList)
            case "size": cell = o.makeView(withIdentifier: c.identifier, owner: nil) ?? SizeCell(id: c.identifier)
            default: cell = o.makeView(withIdentifier: c.identifier, owner: nil) ?? TextCell(id: c.identifier)
            }
            fill(cell, n.item)
            return cell
        }
        private func fill(_ v: NSView, _ f: FileItem) {
            switch v {
            case let c as NameCell:
                c.set(f, git: p.tab.git?.states[f.path], cut: AppState.shared.cutPaths.contains(f.path), place: p.tab.isSearching || p.tab.path == nil ? Fmt.path(f.url.deletingLastPathComponent().path) : nil)
            case let c as SizeCell:
                let s = size(f)
                c.set(s, share: Double(s ?? 0) / Double(biggest), file: f, stats: f.isBrowsable ? StatsStore.shared.stats[f.path] : nil, pending: StatsStore.shared.isPending(f.path))
            case let c as TextCell:
                c.label.stringValue = c.identifier?.rawValue == "modified" ? Fmt.date(f.modified) : Artwork.typeName(f)
            default: break
            }
        }

        // MARK: Dragging

        func outlineView(_ o: NSOutlineView, pasteboardWriterForItem i: Any) -> NSPasteboardWriting? { (i as! Node).item.url as NSURL }
        private func target(_ item: Any?) -> String? {
            if let n = item as? Node { return n.item.isBrowsable ? n.item.path : nil }
            if case let .column(d) = p.role { return d }
            return p.tab.path
        }
        func outlineView(_ o: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem i: Any?, proposedChildIndex x: Int) -> NSDragOperation {
            // Between rows, or on a file, means "into the folder being shown".
            var item = i
            if let n = i as? Node, !n.item.isBrowsable { item = o.parent(forItem: n) }
            o.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return target(item).map { Interaction.operation(info, to: $0) } ?? []
        }
        func outlineView(_ o: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex: Int) -> Bool {
            act.activate()
            return target(item).map { Interaction.drop(info, on: $0, p.window) } ?? false
        }
        func outlineView(_ o: NSOutlineView, draggingSession s: NSDraggingSession, willBeginAt pt: NSPoint, forItems: [Any]) { view.isDragging = true; Interaction.dragging = true }
        func outlineView(_ o: NSOutlineView, draggingSession s: NSDraggingSession, endedAt pt: NSPoint, operation: NSDragOperation) { view.isDragging = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Interaction.dragging = false } }
    }

    final class Outline: NSOutlineView {
        var act: Interaction!
        weak var owner: Coordinator?
        var paneActive = true
        var isDragging = false
        override func keyDown(with e: NSEvent) {
            if e.specialKey == .rightArrow || e.specialKey == .leftArrow, e.modifierFlags.intersection([.command, .option, .control]).isEmpty, owner?.isList == false {
                let t = act.tab
                if e.specialKey == .leftArrow { t.goUp(); return }
                if let f = t.selected.first, f.isBrowsable, let kid = try? DirectoryLoader.load(f.url, showHidden: AppState.shared.showHidden) {
                    let first = t.sort.sort(kid, foldersFirst: AppState.shared.foldersFirst).first
                    t.slide(to: f.path, select: first.map { [$0.path] } ?? [])
                    DispatchQueue.main.async { self.act.window.focusPane() }
                }
                return
            }
            if !act.key(e) { super.keyDown(with: e) }
        }
        override func becomeFirstResponder() -> Bool { act.activate(); return super.becomeFirstResponder() }
        override func mouseDown(with e: NSEvent) { act.activate(); super.mouseDown(with: e) }
        override func menu(for e: NSEvent) -> NSMenu? {
            window?.makeFirstResponder(self)
            let r = row(at: convert(e.locationInWindow, from: nil))
            return act.menu(clicked: r >= 0 ? (item(atRow: r) as? Node)?.item : nil)
        }
        override func frameOfOutlineCell(atRow r: Int) -> NSRect {
            if owner?.isList == false { return .zero }
            var f = super.frameOfOutlineCell(atRow: r); f.origin.x += 4; return f
        }
        override func frameOfCell(atColumn c: Int, row r: Int) -> NSRect {
            var f = super.frameOfCell(atColumn: c, row: r)
            // Columns have no disclosure triangles, so give that space back to the name.
            if owner?.isList == false { f.size.width = bounds.width; f.origin.x = 0 }
            return f
        }
        /// The name takes whatever the other columns leave. Narrow panes drop the least useful ones first.
        func fitColumns() {
            guard let w = enclosingScrollView?.contentView.bounds.width, w > 0, let name = tableColumns.first else { return }
            for (id, need) in [("kind", 600.0), ("modified", 400.0)] {
                if let c = tableColumn(withIdentifier: .init(id)), c.isHidden != (w < need) { c.isHidden = w < need }
            }
            let rest = tableColumns.dropFirst().filter { !$0.isHidden }.reduce(0) { $0 + $1.width }
            let want = max(name.minWidth, w - rest)
            if abs(name.width - want) > 0.5 { name.width = want }
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            guard let clip = enclosingScrollView?.contentView else { return }
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: clip)
        }
        @objc private func clipResized() { fitColumns() }
    }

    final class Row: NSTableRowView {
        private var hover = false { didSet { if hover != oldValue { needsDisplay = true } } }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with e: NSEvent) { hover = true }
        override func mouseExited(with e: NSEvent) { hover = false }
        override var isEmphasized: Bool { get { false } set {} }
        override func drawBackground(in r: NSRect) {
            Theme.NS.bg.setFill(); r.fill()
            if hover, !isSelected { Theme.NS.hover.setFill(); bounds.fill(using: .sourceOver) }
        }
        override func drawSelection(in r: NSRect) {
            ((superview as? Outline)?.paneActive == true ? Theme.NS.select : Theme.NS.selectIdle).setFill(); bounds.fill()
        }
        override func drawDraggingDestinationFeedback(in r: NSRect) {
            Theme.NS.accent.setStroke()
            let p = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)); p.lineWidth = 2; p.stroke()
        }
    }

    final class Header: NSTableHeaderView {
        override func draw(_ r: NSRect) {
            Theme.NS.bg.setFill(); bounds.fill()
            // Drawn cell by cell: super would paint the system's lighter bar over this.
            for (i, c) in (tableView?.tableColumns ?? []).enumerated() where !c.isHidden { c.headerCell.draw(withFrame: headerRect(ofColumn: i), in: self) }
            Theme.NS.line.setFill(); NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        }
    }
    final class HeaderCell: NSTableHeaderCell {
        override func draw(withFrame f: NSRect, in v: NSView) { drawInterior(withFrame: f, in: v) }
        override func drawInterior(withFrame f: NSRect, in v: NSView) {
            let table = (v as? NSTableHeaderView)?.tableView as? Outline
            let sort = table?.act.tab.sort, mine = table?.tableColumns.first { $0.headerCell === self }?.identifier.rawValue == sort?.key.rawValue
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: mine ? Theme.NS.text : Theme.NS.text3]
            let s = stringValue + (mine ? (sort!.ascending ? "  ↑" : "  ↓") : "")
            (s as NSString).draw(at: NSPoint(x: f.minX + (table?.tableColumns.first?.headerCell === self ? 26 : 6), y: f.midY - 7.5), withAttributes: a)
        }
    }

    // MARK: Cell views

    final class NameCell: NSView {
        let icon = NSImageView(), label = NameField(size: 13), where_ = NSTextField(labelWithString: ""), mark = NSTextField(labelWithString: ""), dots = Dots(), chevron = NSImageView(), cloud = NSImageView()
        private var path = ""
        private var req: Any?
        init(id: NSUserInterfaceItemIdentifier, chevron on: Bool) {
            super.init(frame: .zero); identifier = id
            icon.imageScaling = .scaleProportionallyUpOrDown
            where_.font = .systemFont(ofSize: 11.5); where_.textColor = Theme.NS.text3; where_.lineBreakMode = .byTruncatingHead
            where_.setContentCompressionResistancePriority(.init(100), for: .horizontal)
            mark.font = .systemFont(ofSize: 11, weight: .semibold)
            chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            chevron.contentTintColor = Theme.NS.text3; chevron.isHidden = !on
            let s = NSStackView(views: [icon, label, where_, NSView(), cloud, dots, mark, chevron])
            s.spacing = 7; s.translatesAutoresizingMaskIntoConstraints = false; s.distribution = .fill
            addSubview(s)
            label.setContentHuggingPriority(.init(760), for: .horizontal)
            NSLayoutConstraint.activate([
                s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: on ? 8 : 4), s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                s.topAnchor.constraint(equalTo: topAnchor), s.bottomAnchor.constraint(equalTo: bottomAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ f: FileItem, git: GitStatus.State?, cut: Bool, place: String?) {
            if !label.editing { label.stringValue = f.name }
            path = f.path
            toolTip = f.name
            icon.image = Artwork.cachedThumb(f, size: 20) ?? Artwork.icon(f, size: 18)
            if Artwork.wantsThumb(f), f.kind == .image, Artwork.cachedThumb(f, size: 20) == nil {
                _ = Artwork.thumb(f, size: 20) { [weak self] i in if self?.path == f.path { self?.icon.image = i } }
            }
            alphaValue = cut ? 0.45 : f.isHidden ? 0.6 : 1
            mark.isHidden = git == nil
            if let g = git { mark.stringValue = String(g.title.prefix(1)); mark.textColor = Theme.NS.git(g); mark.toolTip = "Git: \(g.title)" }
            dots.tags = f.tags
            cloud.image = Artwork.cloudBadge(f.cloud); cloud.isHidden = cloud.image == nil; cloud.toolTip = f.cloud?.title; cloud.contentTintColor = Theme.NS.text3
            where_.isHidden = place == nil; where_.stringValue = place ?? ""
            if !chevron.isHidden || !f.isBrowsable { chevron.alphaValue = f.isBrowsable ? 1 : 0 } else { chevron.alphaValue = 1 }
            setAccessibilityLabel(f.name + (git.map { ", git \($0.title)" } ?? "") + (cloud.isHidden ? "" : ", \(f.cloud?.title ?? "")"))
        }
    }
    final class Dots: NSView {
        var tags: [String] = [] { didSet { isHidden = tags.isEmpty; invalidateIntrinsicContentSize(); needsDisplay = true; toolTip = tags.joined(separator: ", ") } }
        override var intrinsicContentSize: NSSize { NSSize(width: tags.isEmpty ? 0 : CGFloat(min(3, tags.count)) * 7 + 2, height: 9) }
        override func draw(_ r: NSRect) {
            for (i, t) in tags.prefix(3).enumerated() { Theme.NS.tag(t).setFill(); NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 7, y: bounds.midY - 4, width: 8, height: 8)).fill() }
        }
    }
    final class TextCell: NSView {
        let label = NSTextField(labelWithString: "")
        init(id: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero); identifier = id
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); label.textColor = Theme.NS.text2; label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false; addSubview(label)
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        required init?(coder: NSCoder) { fatalError() }
    }
    /// Size as text, over a bar as long as its share of the biggest thing here.
    final class SizeCell: NSView {
        private var bytes: Int64?, share = 0.0, stats: FolderStats?, kind = FileKind.other, pending = false
        init(id: NSUserInterfaceItemIdentifier) { super.init(frame: .zero); identifier = id }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ b: Int64?, share: Double, file: FileItem, stats: FolderStats?, pending: Bool) {
            bytes = b; self.share = share; self.stats = stats; kind = file.kind; self.pending = pending
            setAccessibilityLabel(b.map(Fmt.bytes) ?? "Not measured"); needsDisplay = true
        }
        override func draw(_ r: NSRect) {
            let s = bytes.map(Fmt.bytes) ?? (pending ? "…" : "–")
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: bytes == nil ? Theme.NS.text3 : Theme.NS.text2]
            (s as NSString).draw(at: NSPoint(x: 6, y: bounds.midY - 7), withAttributes: a)
            guard let b = bytes, b > 0 else { return }
            let bar = NSRect(x: 6, y: 2, width: max(2, (bounds.width - 16) * share), height: 3)
            let layers = stats?.layers ?? [(kind: kind, bytes: b)]
            var x = bar.minX
            for l in layers { let w = bar.width * CGFloat(l.bytes) / CGFloat(b); Theme.NS.kind(l.kind).setFill(); NSRect(x: x, y: bar.minY, width: w, height: bar.height).fill(); x += w }
        }
    }
}
