import CoreGraphics
import Foundation

/// The part of a display chosen for a recording, before it starts: ⌘⇧6, then a drag.
///
/// Geometry is in global points with a top-left origin, like `RecordingViewport`.
public enum RecordingArea {
    /// A press and release closer together than this (in points) is a click, not a drag.
    public static let clickSlop: CGFloat = 6
    /// The smallest area worth a video; a smaller drag is grown to this around its middle.
    public static let smallest = CGSize(width: 160, height: 120)
    /// The widest (or tallest) a video is made, in pixels.
    public static let longestVideoEdge: CGFloat = 3840

    /// The area a drag from `start` to `end` chooses on `display`: whole points, never smaller
    /// than `smallest`, always on the display. Nil when it was a click, which means the whole
    /// display.
    public static func chosen(from start: CGPoint, to end: CGPoint, on display: CGRect) -> CGRect? {
        guard abs(end.x - start.x) >= clickSlop || abs(end.y - start.y) >= clickSlop else { return nil }
        // A drag that runs off the display stops at its edge.
        func onDisplay(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, display.minX), display.maxX), y: min(max(point.y, display.minY), display.maxY))
        }
        let start = onDisplay(start), end = onDisplay(end)
        var rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        // Grow a sliver around its middle, as far as the display allows.
        let width = min(max(rect.width, smallest.width), display.width)
        let height = min(max(rect.height, smallest.height), display.height)
        rect = CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height).integral
        rect.size.width = min(rect.width, display.width)
        rect.size.height = min(rect.height, display.height)
        rect.origin.x = min(max(rect.minX, display.minX), display.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, display.minY), display.maxY - rect.height)
        return rect
    }

    /// The video's size in pixels for an area of `points` on a display with `scale` pixels per
    /// point: the area's own shape, no edge longer than `longestVideoEdge`, both sides even (as
    /// encoders require).
    public static func videoSize(for points: CGSize, scale: CGFloat) -> CGSize {
        let pixels = CGSize(width: points.width * scale, height: points.height * scale)
        let fit = min(1, longestVideoEdge / max(pixels.width, pixels.height, 1))
        return CGSize(width: max(2, (pixels.width * fit / 2).rounded() * 2),
                      height: max(2, (pixels.height * fit / 2).rounded() * 2))
    }
}
