import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            switch model.phase {
            case .picker: VolumePickerView()
            case .scanning: ScanningView()
            case .ready: ExplorerView()
            }
        }
        .navigationTitle(model.title)
        .toolbar { toolbar }
        .alert("MacDirStat", isPresented: Binding(get: { model.errorMessage != nil },
                                                   set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.backToVolumes() } label: { Label("Volumes", systemImage: "internaldrive") }
                .help("Choose another volume or folder")
                .disabled(model.phase == .picker)
        }
        ToolbarItemGroup {
            if model.phase == .ready {
                Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .help("Rescan everything (⌘R)")
                Button { model.selectParent() } label: { Label("Up", systemImage: "arrow.up") }
                    .help("Select parent folder")
                    .disabled(model.selection.first?.parent == nil)
                Button { model.zoomIn() } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    .help("Show only the selected folder in the treemap")
                    .disabled(!model.canZoomIn)
                Button { model.zoomOut() } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    .help("Zoom treemap out one level")
                    .disabled(model.treemapRoot?.parent == nil)
                Toggle(isOn: $model.foldersFirst) { Label("Folders First", systemImage: "folder") }
                    .help("List folders before files")
            }
            if !model.isRootUser && model.isAdmin {
                Button { model.relaunchAsAdmin() } label: { Label("Run as Administrator", systemImage: "lock.open") }
                    .help("Relaunch MacDirStat as root to scan and modify protected files")
            }
        }
    }
}

// MARK: - Volume picker

struct VolumePickerView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Select a partition to analyze").font(.title2.weight(.semibold))
                    Text("MacDirStat scans every file on the partition and shows where your space went.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                    ForEach(model.volumes) { v in
                        VolumeCard(volume: v) { model.startScan(path: v.path, expectedBytes: v.used) }
                    }
                }
                HStack {
                    Button("Scan a Folder…") { model.chooseFolderAndScan() }
                        .keyboardShortcut("o")
                    Button("Scan Home Folder") {
                        model.startScan(path: FileManager.default.homeDirectoryForCurrentUser.path)
                    }
                    Button { model.reloadVolumes() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Refresh volume list")
                }
                PrivilegeNotice()
            }
            .padding(28)
            .frame(maxWidth: 900, alignment: .leading)
        }
    }
}

struct VolumeCard: View {
    let volume: VolumeInfo
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: volume.path))
                        .resizable().frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(volume.name).font(.headline).lineLimit(1)
                        Text("\(volume.path) · \(volume.format)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
                ProgressView(value: volume.total > 0 ? Double(volume.used) / Double(volume.total) : 0)
                    .tint(volume.total > 0 && Double(volume.used) / Double(volume.total) > 0.9 ? .red : .accentColor)
                HStack {
                    Text("\(Fmt.bytes(volume.used)) used")
                    Spacer()
                    Text("\(Fmt.bytes(volume.available)) free of \(Fmt.bytes(volume.total))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(hover.isHovering ? Color.accentColor.opacity(0.12)
                                                                         : Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
    }
}

final class HoverState: ObservableObject {
    @Published var isHovering = false
}

struct PrivilegeNotice: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if model.isRootUser {
                    Label("Running as root. All files can be scanned and modified — be careful.",
                          systemImage: "exclamationmark.shield")
                } else if model.isAdmin {
                    Label("Running as \(NSUserName()). Folders you can't read will show as “no access”. "
                          + "Use “Run as Administrator” to scan everything; individual file operations can also "
                          + "be authorized as administrator from the context menu.",
                          systemImage: "person.badge.key")
                } else {
                    Label("Running as \(NSUserName()) (not an administrator). Only files you have permission to "
                          + "read are counted, and only files you may modify can be moved or deleted.",
                          systemImage: "person")
                }
                HStack {
                    Text("macOS privacy protection also applies to root. Grant Full Disk Access to MacDirStat "
                         + "(or to Terminal when launching from it) for complete results.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Full Disk Access Settings") { Privilege.openFullDiskAccessSettings() }
                        .controlSize(.small)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Scanning

struct ScanningView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Text("Scanning \(model.scanPath ?? "")").font(.title3.weight(.semibold))
            if model.scanExpectedBytes > 0 {
                ProgressView(value: min(0.99, Double(model.scanBytes) / Double(model.scanExpectedBytes)))
                    .frame(width: 420)
            } else {
                ProgressView().controlSize(.large)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("Files").foregroundStyle(.secondary); Text(Fmt.count(model.scanFiles)) }
                GridRow { Text("Folders").foregroundStyle(.secondary); Text(Fmt.count(model.scanDirs)) }
                GridRow { Text("Size").foregroundStyle(.secondary); Text(Fmt.bytes(model.scanBytes)) }
            }
            .font(.body.monospacedDigit())
            Text(model.scanCurrent)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 600)
            Button("Cancel") { model.cancelScan() }.keyboardShortcut(.cancelAction)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Explorer

struct ExplorerView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VSplitView {
                HSplitView {
                    FileOutlineView(model: model)
                        .frame(minWidth: 420, maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
                    ExtensionListView()
                        .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
                }
                .frame(minHeight: 160, idealHeight: 340)
                VStack(spacing: 0) {
                    TreemapHeader()
                    TreemapView(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minHeight: 160, idealHeight: 380)
            }
            Divider()
            StatusBar()
        }
    }
}

struct TreemapHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.3x3.fill").foregroundStyle(.secondary)
            Text(model.treemapRoot?.path ?? "").lineLimit(1).truncationMode(.head)
            if let t = model.treemapRoot { Text(Fmt.bytes(t.size)).foregroundStyle(.secondary) }
            Spacer()
            if let hl = model.highlightExt, let e = model.extStats.first(where: { $0.id == hl }) {
                Text("Highlighting \(e.name)").foregroundStyle(.secondary)
                Button("Clear") { model.highlightExt = nil }.controlSize(.small)
            }
            if model.treemapRoot !== model.root {
                Button("Show All") { model.zoomReset() }.controlSize(.small)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

struct ExtensionListView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let total = max(1, model.root?.size ?? 1)
        Table(model.extStats, selection: $model.highlightExt) {
            TableColumn("Extension") { e in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(red: e.color.r, green: e.color.g, blue: e.color.b))
                        .frame(width: 12, height: 12)
                    Text(e.name).lineLimit(1)
                }
            }
            .width(min: 80, ideal: 100)
            TableColumn("Size") { e in
                Text(Fmt.bytes(e.size)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 70)
            TableColumn("%") { e in
                Text(String(format: "%.1f", Double(e.size) / Double(total) * 100))
                    .monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 34, ideal: 40)
            TableColumn("Files") { e in
                Text(Fmt.count(e.count)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 40, ideal: 60)
        }
        .font(.caption)
        .help("Select an extension to highlight its files in the treemap")
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            if let busy = model.busyMessage {
                ProgressView().controlSize(.small)
                Text(busy).lineLimit(1).truncationMode(.middle)
            } else if let n = model.hover ?? model.selection.first {
                Text(n.path).lineLimit(1).truncationMode(.middle)
                Text(Fmt.bytes(n.size)).foregroundStyle(.secondary)
                if n.isDirectory { Text("\(Fmt.count(n.fileCount)) files").foregroundStyle(.secondary) }
                if model.selection.count > 1 && model.hover == nil {
                    Text("(\(model.selection.count) selected, "
                         + Fmt.bytes(model.selection.reduce(0) { $0 + $1.size }) + ")")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let r = model.root {
                Text("\(Fmt.count(r.fileCount)) files · \(Fmt.count(r.dirCount)) folders · \(Fmt.bytes(r.size))")
                    .foregroundStyle(.secondary)
                Text(String(format: "scanned in %.1fs", model.scanDuration)).foregroundStyle(.tertiary)
            }
            if model.isRootUser {
                Text("ROOT").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.red.opacity(0.8))).foregroundStyle(.white)
            }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}
