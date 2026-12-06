import SwiftUI
import AppKit

struct TreemapView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeNSView(context: Context) -> TreemapNSView {
        let v = TreemapNSView()
        v.model = model
        return v
    }

    func updateNSView(_ nsView: TreemapNSView, context: Context) {
        nsView.sync()
    }
}

private final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func isCurrent(_ g: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return value == g }
}

final class TreemapNSView: NSView {
    weak var model: AppModel?

    private var image: CGImage?
    private var imageRoot: FileNode?
    private var imagePixelSize: (w: Int, h: Int) = (0, 0)
    private let generation = Generation()
    private var renderScheduled = false
    private var rendering = false

    // Last state rendered, to know when to re-render.
    private var lastVersion = -1
    private var lastRoot: FileNode?
    private var lastHighlight: Int?
    private var lastColorCount = -1
    private var lastSelection: [FileNode] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @MainActor func sync() {
        guard let model else { return }
        let needsRender = model.treeVersion != lastVersion
            || model.treemapRoot !== lastRoot
            || model.highlightExt != lastHighlight
            || model.colors.count != lastColorCount
        if needsRender { scheduleRender() }
        if !model.selection.elementsEqual(lastSelection, by: ===) {
            lastSelection = model.selection
            needsDisplay = true
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleRender(delay: 0.12)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scheduleRender()
    }

    private func scheduleRender(delay: TimeInterval = 0) {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            MainActor.assumeIsolated { self.render() }
        }
    }

    @MainActor private func render() {
        guard let model else { return }
        lastVersion = model.treeVersion
        lastRoot = model.treemapRoot
        lastHighlight = model.highlightExt
        lastColorCount = model.colors.count

        guard let root = model.treemapRoot, bounds.width > 1, bounds.height > 1 else {
            image = nil; imageRoot = nil; needsDisplay = true
            return
        }
        let scale = window?.backingScaleFactor ?? 2
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        let colors = model.colors
        let hl = model.highlightExt.map { UInt16($0) }
        let gen = generation.next()
        let genRef = generation
        rendering = true
        needsDisplay = true
        model.treeQueue.async { [weak self] in
            let img = TreemapRenderer.render(root: root, width: w, height: h, colors: colors, highlight: hl,
                                             isCancelled: { !genRef.isCurrent(gen) })
            DispatchQueue.main.async {
                guard let self, genRef.isCurrent(gen) else { return }
                self.rendering = false
                if let img {
                    self.image = img
                    self.imageRoot = root
                    self.imagePixelSize = (w, h)
                }
                self.needsDisplay = true
            }
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.11, alpha: 1).setFill()
        bounds.fill()
        guard let image else {
            if let model, MainActor.assumeIsolated({ model.treemapRoot != nil }) {
                drawCentered("Rendering…")
            }
            return
        }
        NSImage(cgImage: image, size: bounds.size)
            .draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)

        guard let model, let root = imageRoot else { return }
        let sel = MainActor.assumeIsolated { model.selection }
        let pxBounds = TRect(x0: 0, y0: 0, x1: Double(imagePixelSize.w), y1: Double(imagePixelSize.h))
        let sx = bounds.width / CGFloat(max(1, imagePixelSize.w))
        let sy = bounds.height / CGFloat(max(1, imagePixelSize.h))
        for node in sel.prefix(200) {
            guard let r = TreemapLayout.rect(of: node, root: root, bounds: pxBounds) else { continue }
            var rect = NSRect(x: r.x0 * sx, y: r.y0 * sy, width: r.width * sx, height: r.height * sy)
            rect = rect.insetBy(dx: 1, dy: 1)
            if rect.width < 3 || rect.height < 3 { rect = rect.insetBy(dx: -2, dy: -2) }
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 3
            NSColor.black.withAlphaComponent(0.6).setStroke()
            path.stroke()
            path.lineWidth = 1.5
            NSColor.white.setStroke()
            path.stroke()
        }
        if rendering { drawBadge("Updating…") }
    }

    private func drawCentered(_ s: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13),
                                                    .foregroundColor: NSColor.secondaryLabelColor]
        let size = (s as NSString).size(withAttributes: attrs)
        (s as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                             withAttributes: attrs)
    }

    private func drawBadge(_ s: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11),
                                                    .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        let r = NSRect(x: bounds.maxX - size.width - 18, y: 8, width: size.width + 10, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        (s as NSString).draw(at: NSPoint(x: r.minX + 5, y: r.minY + 2), withAttributes: attrs)
    }

    // MARK: Mouse

    private func node(at event: NSEvent) -> FileNode? {
        guard let root = imageRoot, imagePixelSize.w > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let x = Double(p.x / bounds.width) * Double(imagePixelSize.w)
        let y = Double(p.y / bounds.height) * Double(imagePixelSize.h)
        let pxBounds = TRect(x0: 0, y0: 0, x1: Double(imagePixelSize.w), y1: Double(imagePixelSize.h))
        // Ignore stale image that no longer belongs to the tree.
        guard root.parent != nil || MainActor.assumeIsolated({ model?.root === root }) else { return nil }
        return TreemapLayout.hitTest(root: root, bounds: pxBounds, x: x, y: y)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let n = node(at: event), let model else { return }
        MainActor.assumeIsolated {
            if event.clickCount == 2 {
                // Double click: zoom into the folder containing the clicked file.
                if let dir = n.isDirectory ? n : n.parent, dir !== model.treemapRoot { model.treemapRoot = dir }
            } else if event.modifierFlags.contains(.command) {
                var sel = model.selection
                if let i = sel.firstIndex(where: { $0 === n }) { sel.remove(at: i) } else { sel.append(n) }
                model.select(sel, origin: .treemap)
            } else {
                model.select([n], origin: .treemap)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let n = node(at: event), let model else { return nil }
        if !model.selection.contains(where: { $0 === n }) { model.select([n], origin: .treemap) }
        return model.contextMenu(for: model.selection)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let n = node(at: event)
        guard let model else { return }
        MainActor.assumeIsolated { if model.hover !== n { model.hover = n } }
    }

    override func mouseExited(with event: NSEvent) {
        guard let model else { return }
        MainActor.assumeIsolated { model.hover = nil }
    }
}
