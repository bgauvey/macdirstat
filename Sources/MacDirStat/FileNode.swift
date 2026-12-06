import Foundation

/// One file or directory in the scanned tree.
///
/// Kept deliberately small: a full-disk scan can produce millions of these.
/// Children are always kept sorted by size, largest first (the treemap layout relies on it).
final class FileNode: NSObject, @unchecked Sendable {
    struct Flags: OptionSet {
        let rawValue: UInt8
        static let inaccessible = Flags(rawValue: 1 << 0)  // directory could not be read
        static let excluded     = Flags(rawValue: 1 << 1)  // mount point of another volume / skipped path
        static let symlink      = Flags(rawValue: 1 << 2)
    }

    /// For the scan root this is the full path; for everything else the last path component.
    var name: String
    /// Parent pointers are unowned(unsafe) to avoid a weak side table per node.
    /// Detached nodes have their parent set to nil by `AppModel.detach`.
    unowned(unsafe) var parent: FileNode?
    var children: [FileNode] = []
    var size: Int64 = 0          // allocated bytes (st_blocks * 512), hard links counted once
    var fileCount: Int = 0       // files in subtree (1 for a file)
    var dirCount: Int = 0        // directories in subtree, excluding self
    var modified: Double = 0     // seconds since 1970
    let isDirectory: Bool
    var extIndex: UInt16 = 0
    var flags: Flags = []

    init(name: String, isDirectory: Bool) {
        self.name = name
        self.isDirectory = isDirectory
        super.init()
    }

    var path: String {
        var comps: [String] = []
        var n: FileNode? = self
        while let c = n { comps.append(c.name); n = c.parent }
        var result = comps.removeLast()
        for c in comps.reversed() {
            if !result.hasSuffix("/") { result += "/" }
            result += c
        }
        return result
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    var displayName: String { name }

    /// True if `self` is `other` or one of its ancestors.
    func contains(_ other: FileNode) -> Bool {
        var n: FileNode? = other
        while let x = n {
            if x === self { return true }
            n = x.parent
        }
        return false
    }

    var ancestors: [FileNode] {
        var result: [FileNode] = []
        var n = parent
        while let x = n { result.append(x); n = x.parent }
        return result
    }

    func sortChildrenBySize() {
        children.sort { $0.size > $1.size }
    }

    func child(named name: String) -> FileNode? {
        children.first { $0.name == name }
    }
}
