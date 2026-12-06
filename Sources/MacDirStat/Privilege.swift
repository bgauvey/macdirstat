import Foundation
import AppKit

enum Privilege {
    static var isRoot: Bool { geteuid() == 0 }

    /// Members of the "admin" group are the users macOS lets use sudo / authorize as administrator.
    static let userIsAdmin: Bool = {
        if isRoot { return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/id")
        p.arguments = ["-Gn"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let groups = String(decoding: data, as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\n" })
        return groups.contains("admin")
    }()

    struct AdminError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// AppleScript that shell-quotes every argument itself (`quoted form of`), so paths are never
    /// interpreted by the shell, then runs the command with the macOS administrator prompt.
    private static let script = """
    on run argv
        set cmd to ""
        repeat with a in argv
            set cmd to cmd & quoted form of (a as text) & " "
        end repeat
        do shell script cmd with administrator privileges
    end run
    """

    /// Runs `argv` as root after the system authentication dialog. Blocks; call off the main thread.
    static func runAsAdmin(_ argv: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script] + argv
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            var msg = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.contains("-128") { msg = "Cancelled by user." }
            throw AdminError(message: msg.isEmpty ? "Administrator command failed." : msg)
        }
    }

    /// Starts a second copy of this executable as root (after the admin password prompt) and
    /// returns true if it was launched. The caller should then quit.
    static func relaunchAsAdmin(scanPath: String?) throws {
        guard let exe = Bundle.main.executablePath else {
            throw AdminError(message: "Cannot determine executable path.")
        }
        // "$0" = executable, "$1" = optional path. Output is detached so `do shell script` returns.
        var argv = ["/bin/sh", "-c"]
        if let scanPath {
            argv += ["\"$0\" --scan \"$1\" >/dev/null 2>&1 &", exe, scanPath]
        } else {
            argv += ["\"$0\" >/dev/null 2>&1 &", exe]
        }
        try runAsAdmin(argv)
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Permission checks for the effective user, used to enable/disable file operations.
enum Permissions {
    static func canRead(_ path: String) -> Bool { access(path, R_OK) == 0 }

    /// Moving, renaming or deleting an entry needs write+search on its parent directory,
    /// and, if the parent is sticky (like /tmp), ownership of the entry or the parent.
    static func canModifyEntry(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        guard access(parent, W_OK | X_OK) == 0 else { return false }
        if geteuid() == 0 { return true }
        var pst = stat()
        guard stat(parent, &pst) == 0 else { return false }
        if pst.st_mode & S_ISVTX != 0 {
            var st = stat()
            guard lstat(path, &st) == 0 else { return false }
            return st.st_uid == geteuid() || pst.st_uid == geteuid()
        }
        return true
    }

    static func canWriteInto(_ dir: String) -> Bool { access(dir, W_OK | X_OK) == 0 }
}
