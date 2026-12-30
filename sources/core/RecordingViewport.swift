import CoreGraphics
import Foundation

/// The part of the screen a recording shows right now: the output video is this area scaled to
/// the full frame, so a smaller area reads as zooming in. It starts as `home`, what was chosen to
/// record: a whole display, or the part of one dragged out at the start. From there it can zoom
/// in, zoom out to take in more of the screen around it (keeping the chosen shape), and move
/// anywhere on `display`; it never leaves the display.
///
/// ⌥ + scroll sets a target zoom; the actual zoom eases toward it, so a flick of the wheel becomes
/// one smooth push in rather than a jump. The area moves only while ⌥ is held: then it glides to
/// centre on the cursor. Let go of ⌥ and it stays where it is, wherever the cursor wanders.
///
/// Geometry is in global points with a top-left origin (CoreGraphics / CGEvent space), the same
/// space as `display`. Pure and value-typed; the recorder steps it once per output frame.
public struct RecordingViewport {
    /// The display being recorded, in global points: the view never leaves it.
    public let display: CGRect
    /// What was chosen to record: where the view starts, and where a reset returns to.
    public let home: CGRect
    /// Zoom is relative to `home`: 1 shows exactly what was chosen, less than 1 shows more of
    /// the screen around it. The least is the largest area of the chosen shape the display holds.
    public let minZoom: CGFloat
    public var maxZoom: CGFloat = 4
    /// How quickly the zoom catches up with its target (per second; higher is snappier).
    public var zoomResponse: Double = 9
    /// How quickly the area glides to the cursor while following (per second).
    public var followResponse: Double = 7

    public private(set) var targetZoom: CGFloat = 1
    public private(set) var zoom: CGFloat = 1
    public private(set) var center: CGPoint
    private var targetCenter: CGPoint
    /// On the way back to `home` after a reset, until it arrives or ⌥ takes the view elsewhere.
    private var returning = false

    /// `home` nil: the whole display was chosen.
    public init(display: CGRect, home: CGRect? = nil) {
        let chosen = home.map { $0.intersection(display) }.flatMap { $0.isEmpty ? nil : $0 } ?? display
        self.display = display
        self.home = chosen
        minZoom = min(1, max(chosen.width / max(display.width, 1), chosen.height / max(display.height, 1)))
        center = CGPoint(x: chosen.midX, y: chosen.midY)
        targetCenter = center
    }

    /// Change the target zoom by a factor of e^amount (positive zooms in).
    public mutating func zoom(by amount: CGFloat) {
        targetZoom = min(maxZoom, max(minZoom, targetZoom * exp(amount)))
    }

    /// Back to exactly what was chosen to record, with the usual ease (double-tap ⌥).
    public mutating func reset() {
        targetZoom = 1
        returning = true
    }

    /// The area shown right now.
    public var area: CGRect { area(zoom: zoom, center: center) }

    /// Advance by `dt` seconds with the cursor at `cursor`. `following` (⌥ held) lets the area
    /// move to the cursor; otherwise it stays put and only the zoom keeps easing.
    public mutating func step(cursor: CGPoint, following: Bool, dt: Double) {
        let dt = max(0, min(dt, 0.25))
        zoom = approach(zoom, targetZoom, response: zoomResponse, dt: dt)
        if abs(zoom - targetZoom) < 0.0005 { zoom = targetZoom }

        let size = areaSize(zoom: zoom)
        // Following: glide toward the cursor. Not following: stop right where it is (no drift
        // toward wherever the cursor was when ⌥ was let go).
        if following { returning = false }
        let homeCenter = CGPoint(x: home.midX, y: home.midY)
        targetCenter = following ? cursor : (returning ? homeCenter : center)
        targetCenter = clampedCenter(targetCenter, size: size)
        center = CGPoint(x: approach(center.x, targetCenter.x, response: followResponse, dt: dt),
                         y: approach(center.y, targetCenter.y, response: followResponse, dt: dt))
        center = clampedCenter(center, size: size)
        if returning, zoom == targetZoom, abs(center.x - homeCenter.x) < 0.5, abs(center.y - homeCenter.y) < 0.5 {
            center = homeCenter
            returning = false
        }
    }

    // MARK: - Geometry

    private func areaSize(zoom: CGFloat) -> CGSize {
        CGSize(width: home.width / zoom, height: home.height / zoom)
    }

    private func area(zoom: CGFloat, center: CGPoint) -> CGRect {
        let size = areaSize(zoom: zoom)
        let c = clampedCenter(center, size: size)
        return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Keep an area of `size` around `point` entirely on the display.
    private func clampedCenter(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, display.minX + size.width / 2), display.maxX - size.width / 2),
                y: min(max(point.y, display.minY + size.height / 2), display.maxY - size.height / 2))
    }

    /// Exponential approach: frame-rate independent smoothing.
    private func approach(_ value: CGFloat, _ target: CGFloat, response: Double, dt: Double) -> CGFloat {
        value + (target - value) * CGFloat(1 - exp(-response * dt))
    }
}
