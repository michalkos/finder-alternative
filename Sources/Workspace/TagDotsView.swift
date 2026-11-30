import AppKit

/// A file's color tags as small overlapping dots (Finder's list view), at the end of the Name cell.
/// Tags without a color (custom tags) draw nothing; with none, the view has zero width.
final class TagDotsView: NSView {
    var tags: [String] = [] {
        didSet {
            let colors = tags.compactMap { TagColor(tagName: $0)?.color }
            guard colors != self.colors else { return }
            self.colors = colors
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    private var colors: [NSColor] = []
    private static let diameter: CGFloat = 8
    /// How far each next dot is shifted right; less than the diameter, so they overlap like Finder's.
    private static let step: CGFloat = 4

    override var intrinsicContentSize: NSSize {
        let width = colors.isEmpty ? 0 : Self.diameter + CGFloat(colors.count - 1) * Self.step
        return NSSize(width: width, height: Self.diameter)
    }

    override func draw(_ dirtyRect: NSRect) {
        let y = (bounds.height - Self.diameter) / 2
        for (index, color) in colors.enumerated() {
            let rect = NSRect(x: CGFloat(index) * Self.step, y: y, width: Self.diameter, height: Self.diameter)
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            color.setFill()
            dot.fill()
            // A darker edge separates overlapping dots on any row background (selected, alternating).
            (color.blended(withFraction: 0.35, of: .black) ?? color).setStroke()
            dot.stroke()
        }
    }
}
