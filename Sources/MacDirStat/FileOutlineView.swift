import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The explorer tree (NSOutlineView: lazily loads rows, handles millions of nodes).
struct FileOutlineView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let ov = KeyOutlineView()
        ov.model = model
        let c = context.coordinator
        c.outline = ov

        func column(_ id: String, _ title: String, width: CGFloat, min: CGFloat, ascending: Bool,
                    alignment: NSTextAlignment = .left) -> NSTableColumn {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            col.minWidth = min
            col.headerCell.alignment = alignment
            col.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: ascending)
            return col
        }
        let name = column("name", "Name", width: 200, min: 120, ascending: true)
        ov.addTableColumn(name)
        ov.outlineTableColumn = name
        let pct = column("percent", "% of Parent", width: 105, min: 60, ascending: false)
        pct.sortDescriptorPrototype = NSSortDescriptor(key: "size", ascending: false)
        ov.addTableColumn(pct)
        ov.addTableColumn(column("size", "Size", width: 72, min: 60, ascending: false, alignment: .right))
        ov.addTableColumn(column("items", "Files", width: 62, min: 50, ascending: false, alignment: .right))
        ov.addTableColumn(column("modified", "Modified", width: 112, min: 80, ascending: false))
        ov.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]

        ov.dataSource = c
        ov.delegate = c
        ov.allowsMultipleSelection = true
        ov.usesAlternatingRowBackgroundColors = true
        ov.style = .fullWidth
        ov.rowSizeStyle = .small
        ov.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        ov.target = c
        ov.doubleAction = #selector(Coordinator.doubleClicked(_:))
        let menu = NSMenu()
        menu.delegate = c
        ov.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = ov
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        c.sync()
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.sync()
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let model: AppModel
        weak var outline: NSOutlineView?
        private var lastVersion = -1
        private var lastRoot: FileNode?
        private var lastFoldersFirst = true
        private var sortKey: SortKey = .size
        private var ascending = false
        private var cache: [ObjectIdentifier: [FileNode]] = [:]
        private var syncingSelection = false
        private var iconCache: [UInt16: NSImage] = [:]
        private lazy var folderIcon: NSImage = icon(NSWorkspace.shared.icon(for: .folder))
        private lazy var volumeIcon: NSImage = icon(NSWorkspace.shared.icon(for: .volume))

        init(model: AppModel) { self.model = model }

        // MARK: Sync with model

        @MainActor func sync() {
            guard let ov = outline else { return }
            // reloadData drops the outline's selection; don't echo that back into the model.
            syncingSelection = true
            defer { syncingSelection = false }
            if model.root !== lastRoot {
                lastRoot = model.root
                lastVersion = model.treeVersion
                lastFoldersFirst = model.foldersFirst
                cache.removeAll()
                ov.reloadData()
                if let r = model.root { ov.expandItem(r) }
            } else if model.treeVersion != lastVersion || model.foldersFirst != lastFoldersFirst {
                lastVersion = model.treeVersion
                lastFoldersFirst = model.foldersFirst
                cache.removeAll()
                ov.reloadData()
            }
            syncingSelection = false
            syncSelection()
        }

        @MainActor private func syncSelection() {
            guard let ov = outline else { return }
            let wanted = model.selection
            if wanted.elementsEqual(selectedNodes(), by: ===) { return }
            syncingSelection = true
            defer { syncingSelection = false }
            var rows = IndexSet()
            for n in wanted {
                for a in n.ancestors.reversed() { ov.expandItem(a) }
                let r = ov.row(forItem: n)
                if r >= 0 { rows.insert(r) }
            }
            ov.selectRowIndexes(rows, byExtendingSelection: false)
            if let f = rows.first, model.selectionOrigin != .outline {
                ov.scrollRowToVisible(f)
                // The first layout may not have happened yet: scroll again once it has.
                let target = wanted.first
                DispatchQueue.main.async { [weak ov] in
                    guard let ov, let target else { return }
                    let r = ov.row(forItem: target)
                    if r >= 0 { ov.scrollRowToVisible(r) }
                }
            }
        }

        private func selectedNodes() -> [FileNode] {
            guard let ov = outline else { return [] }
            return ov.selectedRowIndexes.compactMap { ov.item(atRow: $0) as? FileNode }
        }

        // MARK: Sorting

        private func displayChildren(_ node: FileNode) -> [FileNode] {
            let key = ObjectIdentifier(node)
            if let c = cache[key] { return c }
            let ff = model.foldersFirst
            let sk = sortKey, asc = ascending
            let sorted = node.children.sorted { a, b in
                if ff && a.isDirectory != b.isDirectory { return a.isDirectory }
                let less: Bool
                switch sk {
                case .size:
                    if a.size == b.size { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                    less = a.size < b.size
                case .name:
                    less = a.name.localizedStandardCompare(b.name) == .orderedAscending
                case .items:
                    if a.fileCount == b.fileCount { return a.size > b.size }
                    less = a.fileCount < b.fileCount
                case .modified:
                    less = a.modified < b.modified
                }
                return asc ? less : !less
            }
            cache[key] = sorted
            return sorted
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let d = outlineView.sortDescriptors.first, let key = d.key, let sk = SortKey(rawValue: key) else { return }
            sortKey = sk
            ascending = d.ascending
            cache.removeAll()
            let sel = selectedNodes()
            outlineView.reloadData()
            syncingSelection = true
            let rows = IndexSet(sel.map { outlineView.row(forItem: $0) }.filter { $0 >= 0 })
            outlineView.selectRowIndexes(rows, byExtendingSelection: false)
            syncingSelection = false
        }

        // MARK: Data source

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? FileNode else { return model.root == nil ? 0 : 1 }
            return node.children.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? FileNode else { return model.root! }
            return displayChildren(node)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? FileNode else { return false }
            return node.isDirectory && !node.children.isEmpty
        }

        // MARK: Delegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? FileNode, let col = tableColumn else { return nil }
            let id = col.identifier
            switch id.rawValue {
            case "name":
                let cell = nameCell(outlineView)
                var label = node.name
                if node.flags.contains(.excluded) { label += "  (other volume — not scanned)" }
                if node.flags.contains(.inaccessible) { label += "  (no access)" }
                cell.textField?.stringValue = label
                cell.textField?.textColor = (node.flags.contains(.excluded) || node.flags.contains(.inaccessible))
                    ? .secondaryLabelColor : .labelColor
                cell.imageView?.image = iconFor(node)
                cell.toolTip = node.flags.contains(.inaccessible)
                    ? "This folder could not be read. Try running as administrator or granting Full Disk Access."
                    : nil
                return cell
            case "percent":
                let v = (outlineView.makeView(withIdentifier: id, owner: nil) as? PercentBarView) ?? {
                    let p = PercentBarView(); p.identifier = id; return p
                }()
                let parentSize = node.parent?.size ?? node.size
                v.fraction = parentSize > 0 ? Double(node.size) / Double(parentSize) : 0
                v.needsDisplay = true
                return v
            case "size":
                return textCell(outlineView, id, Fmt.bytes(node.size), align: .right)
            case "items":
                return textCell(outlineView, id, Fmt.count(node.fileCount), align: .right)
            case "modified":
                let s = node.modified > 0 ? Fmt.date.string(from: Date(timeIntervalSince1970: node.modified)) : ""
                return textCell(outlineView, id, s, align: .left)
            default:
                return nil
            }
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !syncingSelection else { return }
            let nodes = selectedNodes()
            model.select(nodes, origin: .outline)
        }

        @objc func doubleClicked(_ sender: NSOutlineView) {
            guard let node = sender.item(atRow: sender.clickedRow) as? FileNode else { return }
            if node.isDirectory {
                if sender.isItemExpanded(node) { sender.collapseItem(node) } else { sender.expandItem(node) }
            } else {
                model.reveal([node])
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard let ov = outline else { return }
            let clicked = ov.clickedRow
            if clicked >= 0 && !ov.selectedRowIndexes.contains(clicked) {
                ov.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            }
            let nodes = selectedNodes()
            menu.removeAllItems()
            let built = model.contextMenu(for: nodes)
            for item in built.items {
                built.removeItem(item)
                menu.addItem(item)
            }
            menu.autoenablesItems = false
        }

        // MARK: Cells

        private func nameCell(_ ov: NSOutlineView) -> NSTableCellView {
            let id = NSUserInterfaceItemIdentifier("nameCell")
            if let c = ov.makeView(withIdentifier: id, owner: nil) as? NSTableCellView { return c }
            let c = NSTableCellView()
            c.identifier = id
            let iv = NSImageView()
            iv.translatesAutoresizingMaskIntoConstraints = false
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingMiddle
            tf.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
            c.addSubview(iv)
            c.addSubview(tf)
            c.imageView = iv
            c.textField = tf
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16),
                iv.heightAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }

        private func textCell(_ ov: NSOutlineView, _ id: NSUserInterfaceItemIdentifier, _ text: String,
                              align: NSTextAlignment) -> NSTableCellView {
            let cell: NSTableCellView
            if let c = ov.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
                cell = c
            } else {
                cell = NSTableCellView()
                cell.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
                tf.alignment = align
                tf.lineBreakMode = .byTruncatingTail
                cell.addSubview(tf)
                cell.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            cell.textField?.stringValue = text
            return cell
        }

        private func icon(_ img: NSImage) -> NSImage {
            let i = img.copy() as! NSImage
            i.size = NSSize(width: 16, height: 16)
            return i
        }

        private func iconFor(_ node: FileNode) -> NSImage {
            if node.parent == nil { return volumeIcon }
            if node.isDirectory { return folderIcon }
            if let i = iconCache[node.extIndex] { return i }
            let ext = (node.name as NSString).pathExtension
            let type = UTType(filenameExtension: ext) ?? .data
            let img = icon(NSWorkspace.shared.icon(for: type))
            iconCache[node.extIndex] = img
            return img
        }
    }
}

/// Outline view with keyboard shortcuts for file operations.
final class KeyOutlineView: NSOutlineView {
    weak var model: AppModel?

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        let nodes = selectedRowIndexes.compactMap { item(atRow: $0) as? FileNode }
        let cmd = event.modifierFlags.contains(.command)
        let opt = event.modifierFlags.contains(.option)
        if cmd && event.charactersIgnoringModifiers == "\u{7F}" && !nodes.isEmpty {   // ⌘⌫ / ⌥⌘⌫
            MainActor.assumeIsolated {
                let cap = model.capability(for: nodes)
                if opt {
                    if cap.modify { model.deletePermanently(nodes, admin: false) }
                    else if model.isAdmin && !model.isRootUser && !nodes.contains(where: { $0 === model.root }) {
                        model.deletePermanently(nodes, admin: true)
                    } else { NSSound.beep() }
                } else {
                    if cap.modify { model.trash(nodes) } else { NSSound.beep() }
                }
            }
            return
        }
        super.keyDown(with: event)
    }
}

/// WinDirStat-style "subtree percentage" bar.
final class PercentBarView: NSView {
    var fraction: Double = 0

    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 3, dy: 4)
        let barWidth = inset.width * 0.55
        let barRect = NSRect(x: inset.minX, y: inset.minY, width: barWidth, height: inset.height)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 2, yRadius: 2).fill()
        let filled = NSRect(x: barRect.minX, y: barRect.minY,
                            width: max(0, min(1, fraction)) * barRect.width, height: barRect.height)
        NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: filled, xRadius: 2, yRadius: 2).fill()

        let text = String(format: "%.1f%%", fraction * 100) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: inset.maxX - size.width, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }
}
