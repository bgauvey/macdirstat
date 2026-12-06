import Foundation
import Darwin

/// Thread-safe progress shared between the scanning thread and the UI.
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0
    private var _dirs = 0
    private var _bytes: Int64 = 0
    private var _current = ""
    private var _cancelled = false

    func update(files: Int, dirs: Int, bytes: Int64, current: String) {
        lock.lock(); defer { lock.unlock() }
        _files = files; _dirs = dirs; _bytes = bytes; _current = current
    }

    func snapshot() -> (files: Int, dirs: Int, bytes: Int64, current: String) {
        lock.lock(); defer { lock.unlock() }
        return (_files, _dirs, _bytes, _current)
    }

    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
}

/// Maps lower-cased file extensions to small integer ids so nodes can carry a UInt16.
final class ExtensionRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = [""]          // index 0 = "no extension"
    private var map: [String: UInt16] = ["": 0]

    func index(forFileName name: String) -> UInt16 {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return 0 }
        let extSub = name[name.index(after: dot)...]
        if extSub.isEmpty || extSub.utf8.count > 16 { return 0 }
        let ext = extSub.lowercased()
        lock.lock(); defer { lock.unlock() }
        if let i = map[ext] { return i }
        guard names.count < Int(UInt16.max) else { return 0 }
        let i = UInt16(names.count)
        names.append(ext)
        map[ext] = i
        return i
    }

    func allNames() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return names
    }
}

struct ScanOptions {
    var root: String
    /// Only descend into directories living on one of these devices (i.e. stay on the partition).
    var allowedDevices: Set<dev_t>
    /// Absolute paths never descended into.
    var skipPaths: Set<String>

    /// Options for scanning `root` without leaving its partition.
    ///
    /// On the APFS boot volume, "/" is the sealed read-only System volume and the user data
    /// lives on the Data volume, stitched in via firmlinks (/Users, /Applications, /private …).
    /// We therefore allow both devices and skip /System/Volumes so nothing is counted twice.
    static func forPartition(root: String) -> ScanOptions {
        var devs = Set<dev_t>()
        var st = stat()
        if lstat(root, &st) == 0 { devs.insert(st.st_dev) }
        var skip = Set<String>()
        if root == "/" {
            var st2 = stat()
            if lstat("/System/Volumes/Data", &st2) == 0 { devs.insert(st2.st_dev) }
            skip.insert("/System/Volumes")
        }
        return ScanOptions(root: root, allowedDevices: devs, skipPaths: skip)
    }

    func rerooted(at path: String) -> ScanOptions {
        var o = self
        o.root = path
        return o
    }
}

private struct InodeKey: Hashable {
    let dev: dev_t
    let ino: ino_t
}

enum Scanner {
    private static let nameOffset = MemoryLayout<FTSENT>.offset(of: \FTSENT.fts_name)

    @inline(__always)
    private static func entryName(_ ent: UnsafeMutablePointer<FTSENT>) -> String {
        let len = Int(ent.pointee.fts_namelen)
        if let off = nameOffset {
            let p = (UnsafeRawPointer(ent) + off).assumingMemoryBound(to: UInt8.self)
            return String(decoding: UnsafeBufferPointer(start: p, count: len), as: UTF8.self)
        }
        return (String(cString: ent.pointee.fts_path) as NSString).lastPathComponent
    }

    /// Walks the tree with fts(3). Returns nil if cancelled or the root can't be opened.
    static func scan(_ opts: ScanOptions, registry: ExtensionRegistry, progress: ScanProgress) -> FileNode? {
        guard let cPath = strdup(opts.root) else { return nil }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }

        var stack: [FileNode] = []
        var root: FileNode?
        var seenInodes = Set<InodeKey>()
        var counter = 0, files = 0, dirs = 0
        var bytes: Int64 = 0

        func finalizeTop() {
            let node = stack.removeLast()
            node.sortChildrenBySize()
            if let p = stack.last {
                p.size += node.size
                p.fileCount += node.fileCount
                p.dirCount += node.dirCount + 1
            }
        }

        while let ent = fts_read(fts) {
            let level = Int(ent.pointee.fts_level)
            let info = Int32(ent.pointee.fts_info)

            switch info {
            case FTS_D:
                while stack.count > level { finalizeTop() }
                let node = FileNode(name: level == 0 ? opts.root : entryName(ent), isDirectory: true)
                let st = ent.pointee.fts_statp
                if let st { node.modified = Double(st.pointee.st_mtimespec.tv_sec) }
                if let p = stack.last {
                    node.parent = p
                    p.children.append(node)
                } else {
                    root = node
                }
                stack.append(node)
                dirs += 1
                if level > 0 {
                    var skip = false
                    if let st, !opts.allowedDevices.contains(st.pointee.st_dev) { skip = true }
                    if !skip, !opts.skipPaths.isEmpty, level <= 3,
                       opts.skipPaths.contains(String(cString: ent.pointee.fts_path)) { skip = true }
                    if skip {
                        node.flags.insert(.excluded)
                        fts_set(fts, ent, FTS_SKIP)
                    }
                }

            case FTS_DP:
                if stack.count == level + 1 { finalizeTop() }

            case FTS_DNR, FTS_ERR:
                if stack.count == level + 1 {
                    stack.last!.flags.insert(.inaccessible)
                    finalizeTop()
                } else if info == FTS_DNR, stack.count == level, let p = stack.last {
                    let node = FileNode(name: entryName(ent), isDirectory: true)
                    node.flags.insert(.inaccessible)
                    node.parent = p
                    p.children.append(node)
                    p.dirCount += 1
                } else if level == 0, root == nil {
                    return nil
                }

            case FTS_DC:
                break  // directory cycle: ignore

            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT, FTS_NS, FTS_NSOK:
                guard let p = stack.last else { break }
                let name = entryName(ent)
                let node = FileNode(name: name, isDirectory: false)
                node.parent = p
                var sz: Int64 = 0
                if info != FTS_NS, let st = ent.pointee.fts_statp {
                    let s = st.pointee
                    sz = Int64(s.st_blocks) * 512
                    if s.st_nlink > 1, !seenInodes.insert(InodeKey(dev: s.st_dev, ino: s.st_ino)).inserted {
                        sz = 0  // hard link already counted
                    }
                    node.modified = Double(s.st_mtimespec.tv_sec)
                }
                node.size = sz
                node.fileCount = 1
                node.extIndex = registry.index(forFileName: name)
                if info == FTS_SL || info == FTS_SLNONE { node.flags.insert(.symlink) }
                p.children.append(node)
                p.size += sz
                p.fileCount += 1
                files += 1
                bytes += sz

            default:
                break
            }

            counter += 1
            if counter & 0x3FF == 0 {
                if progress.isCancelled { return nil }
                progress.update(files: files, dirs: dirs, bytes: bytes,
                                current: String(cString: ent.pointee.fts_path))
            }
        }
        while !stack.isEmpty { finalizeTop() }
        progress.update(files: files, dirs: dirs, bytes: bytes, current: "")
        return root
    }
}
