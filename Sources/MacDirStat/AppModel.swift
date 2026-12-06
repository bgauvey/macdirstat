import Foundation
import AppKit
import Combine

struct VolumeInfo: Identifiable {
    var id: String { path }
    let name: String
    let path: String
    let total: Int64
    let available: Int64
    let format: String
    let isBoot: Bool
    let isInternal: Bool
    var used: Int64 { max(0, total - available) }

    static func mounted() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeLocalizedFormatDescriptionKey, .volumeIsRootFileSystemKey,
                                      .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return VolumeInfo(name: v.volumeName ?? url.lastPathComponent,
                              path: url.path,
                              total: Int64(v.volumeTotalCapacity ?? 0),
                              available: Int64(v.volumeAvailableCapacity ?? 0),
                              format: v.volumeLocalizedFormatDescription ?? "",
                              isBoot: v.volumeIsRootFileSystem ?? false,
                              isInternal: v.volumeIsInternal ?? false)
        }
        .sorted { ($0.isBoot ? 0 : 1, $0.name) < ($1.isBoot ? 0 : 1, $1.name) }
    }
}

struct ExtStat: Identifiable {
    let id: Int          // extension index
    let name: String
    let size: Int64
    let count: Int
    let color: RGB
}

enum SelectionOrigin { case outline, treemap, program }

enum SortKey: String { case name, size, items, modified }

@MainActor
final class AppModel: ObservableObject {
    enum Phase { case picker, scanning, ready }

    @Published var phase: Phase = .picker
    @Published private(set) var root: FileNode?
    @Published var treemapRoot: FileNode?
    @Published private(set) var treeVersion = 0
    @Published private(set) var selection: [FileNode] = []
    private(set) var selectionOrigin: SelectionOrigin = .program
    @Published var hover: FileNode?
    @Published var highlightExt: Int?
    @Published var foldersFirst = true
    @Published private(set) var extStats: [ExtStat] = []
    @Published private(set) var colors: [RGB] = []
    @Published private(set) var volumes: [VolumeInfo] = VolumeInfo.mounted()
    @Published var errorMessage: String?
    @Published private(set) var busyMessage: String?

    // Scan progress
    @Published private(set) var scanFiles = 0
    @Published private(set) var scanDirs = 0
    @Published private(set) var scanBytes: Int64 = 0
    @Published private(set) var scanCurrent = ""
    @Published private(set) var scanExpectedBytes: Int64 = 0
    @Published private(set) var scanDuration: TimeInterval = 0
    @Published private(set) var scanPath: String?

    let isRootUser = Privilege.isRoot
    let isAdmin = Privilege.userIsAdmin

    /// All tree mutation and treemap rendering go through this queue so a render never sees a
    /// half-mutated tree.
    let treeQueue = DispatchQueue(label: "macdirstat.tree", qos: .userInitiated)
    private var registry = ExtensionRegistry()
    private var options: ScanOptions?
    private var progress: ScanProgress?
    private var progressTimer: Timer?
    private var scanStart = Date()

    var title: String {
        var t = "MacDirStat"
        if let p = scanPath { t += " — \(p)" }
        if isRootUser { t += " (root)" }
        return t
    }

    // MARK: - Launch

    private var handledLaunchArguments = false

    func handleLaunchArguments() {
        guard !handledLaunchArguments else { return }
        handledLaunchArguments = true
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--scan"), i + 1 < args.count {
            startScan(path: args[i + 1])
        }
    }

    func reloadVolumes() { volumes = VolumeInfo.mounted() }

    // MARK: - Scanning

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        if panel.runModal() == .OK, let url = panel.url { startScan(path: url.path) }
    }

    func startScan(path: String, expectedBytes: Int64 = 0) {
        cancelScan()
        let opts = ScanOptions.forPartition(root: path)
        let reg = ExtensionRegistry()
        let prog = ScanProgress()
        options = opts
        registry = reg
        progress = prog
        root = nil
        treemapRoot = nil
        selection = []
        hover = nil
        highlightExt = nil
        extStats = []
        scanPath = path
        scanExpectedBytes = expectedBytes > 0 ? expectedBytes
            : (volumes.first { $0.path == path }?.used ?? 0)
        scanFiles = 0; scanDirs = 0; scanBytes = 0; scanCurrent = path
        scanStart = Date()
        phase = .scanning

        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollProgress() }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Scanner.scan(opts, registry: reg, progress: prog)
            let stats = result.map { Self.computeExtStats(root: $0, names: reg.allNames()) }
            DispatchQueue.main.async {
                guard let self, self.progress === prog else { return }
                self.finishScan(result, stats: stats, cancelled: prog.isCancelled)
            }
        }
    }

    private func pollProgress() {
        guard let p = progress else { return }
        let s = p.snapshot()
        scanFiles = s.files; scanDirs = s.dirs; scanBytes = s.bytes
        if !s.current.isEmpty { scanCurrent = s.current }
    }

    private func finishScan(_ result: FileNode?, stats: (sizes: [Int64], counts: [Int])?, cancelled: Bool) {
        progressTimer?.invalidate()
        progressTimer = nil
        pollProgress()
        progress = nil
        guard let result, let stats else {
            phase = .picker
            if !cancelled { errorMessage = "Could not read \(scanPath ?? "folder")." }
            scanPath = nil
            return
        }
        scanDuration = Date().timeIntervalSince(scanStart)
        assignColors(sizes: stats.sizes)
        publishExtStats(stats)
        root = result
        treemapRoot = result
        treeVersion += 1
        phase = .ready
        select([result], origin: .program)
    }

    func cancelScan() {
        progress?.cancel()
        progressTimer?.invalidate()
        progressTimer = nil
        if phase == .scanning {
            progress = nil
            phase = .picker
            scanPath = nil
        }
    }

    func rescan() {
        guard let p = scanPath ?? root?.path else { return }
        startScan(path: p)
    }

    func backToVolumes() {
        cancelScan()
        root = nil
        treemapRoot = nil
        selection = []
        scanPath = nil
        reloadVolumes()
        phase = .picker
    }

    /// Re-scans just one folder and splices the result into the tree.
    func refresh(_ target: FileNode) {
        guard let opts = options else { return }
        let node = target.isDirectory ? target : (target.parent ?? target)
        let path = node.path
        let reg = registry
        let prog = ScanProgress()
        busyMessage = "Refreshing \(path)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fresh = Scanner.scan(opts.rerooted(at: path), registry: reg, progress: prog)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busyMessage = nil
                if let fresh {
                    self.replace(node, with: fresh)
                } else if !FileManager.default.fileExists(atPath: path) {
                    self.detach(node)
                    self.treeDidChange()
                }
            }
        }
    }

    private func replace(_ old: FileNode, with fresh: FileNode) {
        guard old === root || old.parent != nil else { return }  // already detached
        let wasSelected = selection.contains { old.contains($0) }
        let wasTreemapRoot = treemapRoot.map { old.contains($0) } ?? false
        if let h = hover, old.contains(h) { hover = nil }
        selection.removeAll { old.contains($0) }

        treeQueue.sync {
            fresh.name = old.name
            if let p = old.parent {
                fresh.parent = p
                if let i = p.children.firstIndex(where: { $0 === old }) { p.children[i] = fresh }
                let dSize = fresh.size - old.size
                let dFiles = fresh.fileCount - old.fileCount
                let dDirs = fresh.dirCount - old.dirCount
                var a: FileNode? = p
                while let x = a {
                    x.size += dSize; x.fileCount += dFiles; x.dirCount += dDirs
                    x.sortChildrenBySize()
                    a = x.parent
                }
                old.parent = nil
            }
        }
        if old === root { root = fresh }
        if wasTreemapRoot { treemapRoot = fresh }
        if wasSelected { selection = [fresh]; selectionOrigin = .program }
        treeDidChange()
    }

    /// Removes `node` from the tree and subtracts its totals from all ancestors.
    private func detach(_ node: FileNode) {
        guard let p = node.parent else { return }
        if let h = hover, node.contains(h) { hover = nil }
        let hadSelection = selection.contains { node.contains($0) }
        selection.removeAll { node.contains($0) }
        if let t = treemapRoot, node.contains(t) { treemapRoot = p }
        treeQueue.sync {
            if let i = p.children.firstIndex(where: { $0 === node }) { p.children.remove(at: i) }
            var a: FileNode? = p
            while let x = a {
                x.size -= node.size
                x.fileCount -= node.fileCount
                if node.isDirectory { x.dirCount -= node.dirCount + 1 }
                x.sortChildrenBySize()
                a = x.parent
            }
            node.parent = nil
        }
        if hadSelection && selection.isEmpty { selection = [p]; selectionOrigin = .program }
    }

    private func treeDidChange() {
        treeVersion += 1
        guard let r = root else { return }
        let names = registry.allNames()
        treeQueue.async { [weak self] in
            let stats = Self.computeExtStats(root: r, names: names)
            DispatchQueue.main.async {
                guard let self, self.root === r else { return }
                self.publishExtStats(stats)
            }
        }
    }

    // MARK: - Extension statistics

    nonisolated private static func computeExtStats(root: FileNode, names: [String]) -> (sizes: [Int64], counts: [Int]) {
        var sizes = [Int64](repeating: 0, count: names.count)
        var counts = [Int](repeating: 0, count: names.count)
        var stack = [root]
        while let n = stack.popLast() {
            if n.isDirectory {
                stack.append(contentsOf: n.children)
            } else {
                let e = Int(n.extIndex)
                if e < sizes.count { sizes[e] += n.size; counts[e] += 1 }
            }
        }
        return (sizes, counts)
    }

    private func assignColors(sizes: [Int64]) {
        let names = registry.allNames()
        var c = [RGB](repeating: Palette.noExtension, count: names.count)
        let ranked = (1..<max(1, sizes.count)).filter { sizes[$0] > 0 }.sorted { sizes[$0] > sizes[$1] }
        for (rank, idx) in ranked.enumerated() {
            c[idx] = rank < Palette.ranked.count ? Palette.ranked[rank] : Palette.hashed(names[idx])
        }
        colors = c
    }

    private func publishExtStats(_ stats: (sizes: [Int64], counts: [Int])) {
        let names = registry.allNames()
        var list: [ExtStat] = []
        for i in 0..<stats.sizes.count where stats.counts[i] > 0 {
            let color = i == 0 ? Palette.noExtension : (i < colors.count ? colors[i] : Palette.noExtension)
            list.append(ExtStat(id: i, name: i == 0 ? "(none)" : "." + names[i],
                                size: stats.sizes[i], count: stats.counts[i], color: color))
        }
        list.sort { $0.size > $1.size }
        extStats = list
    }

    // MARK: - Selection & navigation

    func select(_ nodes: [FileNode], origin: SelectionOrigin) {
        selectionOrigin = origin
        if !nodes.elementsEqual(selection, by: ===) { selection = nodes }
    }

    func selectParent() {
        guard let p = selection.first?.parent else { return }
        select([p], origin: .program)
    }

    var canZoomIn: Bool {
        guard let s = selection.first, let t = treemapRoot else { return false }
        let target = s.isDirectory ? s : s.parent
        return target != nil && target !== t && t.contains(target!)
    }

    func zoomIn() {
        guard canZoomIn, let s = selection.first else { return }
        treemapRoot = s.isDirectory ? s : s.parent
    }

    func zoomOut() {
        if let p = treemapRoot?.parent { treemapRoot = p }
    }

    func zoomReset() { treemapRoot = root }

    func node(forPath path: String) -> FileNode? {
        guard let r = root else { return nil }
        let rp = r.name.hasSuffix("/") ? r.name : r.name + "/"
        if path == r.name { return r }
        guard path.hasPrefix(rp) else { return nil }
        var n = r
        for comp in path.dropFirst(rp.count).split(separator: "/") {
            guard let c = n.child(named: String(comp)) else { return nil }
            n = c
        }
        return n
    }

    // MARK: - File operations

    struct Capability {
        var read = true
        var modify = true
    }

    func capability(for nodes: [FileNode]) -> Capability {
        var c = Capability()
        for n in nodes {
            let p = n.path
            if !Permissions.canRead(p) && !n.flags.contains(.symlink) { c.read = false }
            if n === root || !Permissions.canModifyEntry(p) { c.modify = false }
        }
        return c
    }

    private func runJob(_ message: String, admin: Bool, work: @escaping () throws -> Void,
                        completion: @escaping @MainActor (Error?) -> Void) {
        busyMessage = message
        DispatchQueue.global(qos: .userInitiated).async {
            var err: Error?
            do { try work() } catch { err = error }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busyMessage = nil
                    if let err { self.errorMessage = err.localizedDescription }
                    completion(err)
                }
            }
        }
    }

    func open(_ nodes: [FileNode]) {
        for n in nodes { NSWorkspace.shared.open(n.url) }
    }

    func reveal(_ nodes: [FileNode]) {
        NSWorkspace.shared.activateFileViewerSelecting(nodes.map(\.url))
    }

    func copyPaths(_ nodes: [FileNode]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(nodes.map(\.path).joined(separator: "\n"), forType: .string)
    }

    private func chooseDestination(prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    func copy(_ nodes: [FileNode], admin: Bool) {
        guard !nodes.isEmpty, let dest = chooseDestination(prompt: "Copy Here") else { return }
        let sources = nodes.map(\.path)
        let useAdmin = admin || !Permissions.canWriteInto(dest)
        if useAdmin && !admin && !(isAdmin && !isRootUser) {
            errorMessage = "You don't have permission to write to \(dest)."
            return
        }
        runJob("Copying \(sources.count) item(s)…", admin: useAdmin, work: {
            if useAdmin {
                try Privilege.runAsAdmin(["/bin/cp", "-Rpn", "--"] + sources + [dest])
            } else {
                for s in sources {
                    let target = (dest as NSString).appendingPathComponent((s as NSString).lastPathComponent)
                    try FileManager.default.copyItem(atPath: s, toPath: target)
                }
            }
        }, completion: { [weak self] _ in
            guard let self, let d = self.node(forPath: dest) else { return }
            self.refresh(d)
        })
    }

    func move(_ nodes: [FileNode], admin: Bool) {
        guard !nodes.isEmpty, let dest = chooseDestination(prompt: "Move Here") else { return }
        if nodes.contains(where: { $0.isDirectory && (dest == $0.path || dest.hasPrefix($0.path + "/")) }) {
            errorMessage = "Cannot move a folder into itself."
            return
        }
        let sources = nodes.map(\.path)
        let useAdmin = admin || !Permissions.canWriteInto(dest)
        if useAdmin && !admin && !(isAdmin && !isRootUser) {
            errorMessage = "You don't have permission to write to \(dest)."
            return
        }
        var moved: [String] = []
        let movedLock = NSLock()
        runJob("Moving \(sources.count) item(s)…", admin: useAdmin, work: {
            if useAdmin {
                try Privilege.runAsAdmin(["/bin/mv", "-n", "--"] + sources + [dest])
                movedLock.lock(); moved = sources; movedLock.unlock()
            } else {
                for s in sources {
                    let target = (dest as NSString).appendingPathComponent((s as NSString).lastPathComponent)
                    try FileManager.default.moveItem(atPath: s, toPath: target)
                    movedLock.lock(); moved.append(s); movedLock.unlock()
                }
            }
        }, completion: { [weak self] _ in
            guard let self else { return }
            self.afterRemoval(paths: moved, nodes: nodes)
            if let d = self.node(forPath: dest) { self.refresh(d) }
        })
    }

    func trash(_ nodes: [FileNode]) {
        guard !nodes.isEmpty else { return }
        var done: [String] = []
        let lock = NSLock()
        let paths = nodes.map(\.path)
        runJob("Moving \(paths.count) item(s) to Trash…", admin: false, work: {
            for p in paths {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
                lock.lock(); done.append(p); lock.unlock()
            }
        }, completion: { [weak self] _ in
            self?.afterRemoval(paths: done, nodes: nodes)
        })
    }

    func deletePermanently(_ nodes: [FileNode], admin: Bool) {
        guard !nodes.isEmpty else { return }
        let total = nodes.reduce(Int64(0)) { $0 + $1.size }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = nodes.count == 1
            ? "Permanently delete “\(nodes[0].name)”?"
            : "Permanently delete \(nodes.count) items?"
        alert.informativeText = "\(Fmt.bytes(total)) will be freed. This cannot be undone."
            + (admin ? "\n\nThis will run with administrator privileges." : "")
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let paths = nodes.map(\.path)
        var done: [String] = []
        let lock = NSLock()
        runJob("Deleting \(paths.count) item(s)…", admin: admin, work: {
            if admin {
                try Privilege.runAsAdmin(["/bin/rm", "-rf", "--"] + paths)
                lock.lock(); done = paths; lock.unlock()
            } else {
                for p in paths {
                    try FileManager.default.removeItem(atPath: p)
                    lock.lock(); done.append(p); lock.unlock()
                }
            }
        }, completion: { [weak self] err in
            guard let self else { return }
            self.afterRemoval(paths: done, nodes: nodes)
            // A failed recursive delete may have removed part of a folder: rescan what's left.
            if err != nil {
                for n in nodes where !done.contains(n.path) && n.parent != nil { self.refresh(n) }
            }
        })
    }

    func rename(_ node: FileNode, admin: Bool) {
        let alert = NSAlert()
        alert.messageText = "Rename “\(node.name)”"
        let field = NSTextField(string: node.name)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let newName = field.stringValue
        guard !newName.isEmpty, newName != node.name, !newName.contains("/"),
              newName != ".", newName != ".." else { return }
        let oldPath = node.path
        let newPath = ((oldPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newName)
        runJob("Renaming…", admin: admin, work: {
            if FileManager.default.fileExists(atPath: newPath) {
                throw Privilege.AdminError(message: "“\(newName)” already exists.")
            }
            if admin {
                try Privilege.runAsAdmin(["/bin/mv", "-n", "--", oldPath, newPath])
            } else {
                try FileManager.default.moveItem(atPath: oldPath, toPath: newPath)
            }
        }, completion: { [weak self] err in
            guard let self, err == nil else { return }
            self.treeQueue.sync {
                node.name = newName
                if !node.isDirectory { node.extIndex = self.registry.index(forFileName: newName) }
            }
            self.treeDidChange()
        })
    }

    private func afterRemoval(paths: [String], nodes: [FileNode]) {
        let set = Set(paths)
        var changed = false
        for n in nodes where set.contains(n.path) && n.parent != nil {
            detach(n)
            changed = true
        }
        if changed { treeDidChange() }
    }

    func relaunchAsAdmin() {
        let path = scanPath
        runJob("Waiting for administrator authorization…", admin: true, work: {
            try Privilege.relaunchAsAdmin(scanPath: path)
        }, completion: { err in
            if err == nil { NSApp.terminate(nil) }
        })
    }

    // MARK: - Context menu

    func contextMenu(for nodes: [FileNode]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard !nodes.isEmpty else { return menu }
        let cap = capability(for: nodes)
        let canElevate = isAdmin && !isRootUser
        let single = nodes.count == 1 ? nodes[0] : nil
        let includesRoot = nodes.contains { $0 === root }

        menu.addItem(ClosureMenuItem("Open", enabled: cap.read) { [weak self] in self?.open(nodes) })
        menu.addItem(ClosureMenuItem("Reveal in Finder") { [weak self] in self?.reveal(nodes) })
        menu.addItem(ClosureMenuItem("Copy Path") { [weak self] in self?.copyPaths(nodes) })
        menu.addItem(.separator())

        func add(_ title: String, allowed: Bool, adminAllowed: Bool = true,
                 _ action: @escaping (Bool) -> Void) {
            if allowed {
                menu.addItem(ClosureMenuItem(title) { action(false) })
            } else if canElevate && adminAllowed && !includesRoot {
                menu.addItem(ClosureMenuItem(title + " (Administrator)") { action(true) })
            } else {
                menu.addItem(ClosureMenuItem(title, enabled: false) {})
            }
        }

        add("Copy To…", allowed: cap.read) { [weak self] admin in self?.copy(nodes, admin: admin) }
        add("Move To…", allowed: cap.modify) { [weak self] admin in self?.move(nodes, admin: admin) }
        if let single {
            add("Rename…", allowed: cap.modify) { [weak self] admin in self?.rename(single, admin: admin) }
        }
        add("Move to Trash", allowed: cap.modify, adminAllowed: false) { [weak self] _ in self?.trash(nodes) }
        add("Delete Permanently…", allowed: cap.modify) { [weak self] admin in
            self?.deletePermanently(nodes, admin: admin)
        }
        menu.addItem(.separator())
        if let single {
            menu.addItem(ClosureMenuItem("Refresh") { [weak self] in self?.refresh(single) })
            if single.isDirectory {
                menu.addItem(ClosureMenuItem("Zoom Treemap Here", enabled: single !== treemapRoot) { [weak self] in
                    self?.treemapRoot = single
                })
            }
            menu.addItem(ClosureMenuItem("Select Parent", enabled: single.parent != nil) { [weak self] in
                self?.selectParent()
            })
        }
        if !cap.modify && !canElevate && !isRootUser {
            menu.addItem(.separator())
            let info = ClosureMenuItem("Some actions need permissions you don't have", enabled: false) {}
            menu.addItem(info)
        }
        return menu
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.target = self
        self.isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func fire() { handler() }
}

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func count(_ n: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}
