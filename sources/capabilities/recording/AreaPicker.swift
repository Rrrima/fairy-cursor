import AppKit
import FairyCore
import FairyKit
import SwiftUI

/// ⌘⇧6, before anything is recorded: every screen dims a little and the cursor becomes a
/// crosshair. Drag out the part to record; a click (or return) takes the whole screen the cursor
/// is on; esc calls it off. The dragged part stays clear, inside the same blue line the
/// recording will wear.
///
/// Like the pen, it never activates the app or becomes key: the app about to be recorded keeps
/// looking active. Return and esc arrive through `RecordingInput`.
@MainActor
final class AreaPicker {
    /// The display, and the part of it that was dragged out (nil: all of it).
    var onChosen: (CGDirectDisplayID, CGRect?) -> Void = { _, _ in }
    var onCancelled: () -> Void = {}

    private var panels: [PickerPanel] = []
    private var cursorTimer: Timer?

    func show() {
        for screen in NSScreen.screens {
            guard let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
            let panel = PickerPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            // Said out loud: a clear window otherwise lets clicks fall through its clear parts.
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            // Over the recording's own outline and pill, which sit at statusBar + 1.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.sharingType = ProcessInfo.processInfo.environment["FAIRY_CAPTURABLE"] == "1" ? .readOnly : .none
            panel.isReleasedWhenClosed = false
            panel.setFrame(screen.frame, display: false)

            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            let view = PickerView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                  display: CGDisplayBounds(displayID), menuBar: menuBar)
            view.onFinished = { [weak self] area in self?.onChosen(displayID, area) }
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        // A background app can't normally set the cursor, and the app in front keeps putting its
        // own back; hold the crosshair for as long as the choice is open.
        BackgroundCursor.allow(true)
        NSCursor.crosshair.set()
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                NSCursor.crosshair.set()
                self?.panels.forEach { ($0.contentView as? PickerView)?.finishIfReleaseWasLost() }
            }
        }
    }

    func key(_ key: AreaKey) {
        switch key {
        case .cancel:
            onCancelled()
        case .wholeScreen:
            // The screen the cursor is on.
            let mouse = CGEvent(source: nil)?.location ?? .zero
            var displayID: CGDirectDisplayID = CGMainDisplayID()
            var count: UInt32 = 0
            CGGetDisplaysWithPoint(mouse, 1, &displayID, &count)
            onChosen(displayID, nil)
        }
    }

    func close() {
        cursorTimer?.invalidate()
        cursorTimer = nil
        BackgroundCursor.allow(false)
        NSCursor.arrow.set()
        panels.forEach { $0.orderOut(nil) }
        panels = []
    }
}

/// Never key, never main: choosing doesn't take focus from the app about to be recorded.
private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class PickerModel: ObservableObject {
    /// What has been dragged out so far, in the view's own points (top-left origin).
    @Published var selection: CGRect?
}

/// One screen's worth of the picker. Takes the mouse itself; the picture is SwiftUI underneath.
private final class PickerView: NSView {
    /// Called with the chosen area in global points, or nil for the whole display.
    var onFinished: (CGRect?) -> Void = { _ in }

    private let display: CGRect      // global points, top-left origin
    private let model = PickerModel()
    private var pressedAt: CGPoint?
    private var lastPoint = CGPoint.zero

    init(frame: NSRect, display: CGRect, menuBar: CGFloat) {
        self.display = display
        super.init(frame: frame)
        let picture = NSHostingView(rootView: PickerPicture(model: model, menuBar: menuBar))
        picture.frame = bounds
        picture.autoresizingMask = [.width, .height]
        addSubview(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Every click on this screen is the picker's, wherever the picture has views.
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pressedAt = point
        lastPoint = point
        model.selection = nil
        FairyLog.write("recording area: down at \(point)")
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // The press went elsewhere (or was lost): the drag starts here.
        if pressedAt == nil { pressedAt = point }
        lastPoint = point
        model.selection = area(to: point).map(local)
    }

    override func mouseUp(with event: NSEvent) {
        finish(at: convert(event.locationInWindow, from: nil))
    }

    /// A release that never reached this window (it happens to windows that aren't key): take
    /// the drag as finished where it last was, rather than leave it hanging off the pointer.
    func finishIfReleaseWasLost() {
        guard pressedAt != nil, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        FairyLog.write("recording area: lost the mouse-up, finishing the drag")
        finish(at: lastPoint)
    }

    private func finish(at point: CGPoint) {
        guard pressedAt != nil else { return }
        let chosen = area(to: point)
        pressedAt = nil
        onFinished(chosen)
    }

    /// The area dragged out so far, in global points; nil while it is still only a click.
    private func area(to point: CGPoint) -> CGRect? {
        guard let start = pressedAt else { return nil }
        return RecordingArea.chosen(from: global(start), to: global(point), on: display)
    }

    private func global(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + display.minX, y: point.y + display.minY) }
    private func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -display.minX, dy: -display.minY) }
}

/// The dim, the clear part with its blue line, the size beside it, and the hint on a glass pill
/// where the recording's own pill will be.
private struct PickerPicture: View {
    @ObservedObject var model: PickerModel
    let menuBar: CGFloat
    @State private var shown = false

    /// The recording's blue (see `RecordingFrame`): the line here becomes that outline.
    private let blue = Color(hue: 212 / 360, saturation: 0.6, brightness: 0.86)

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                // A light dim says the screen is waiting for a choice; what's chosen stays clear.
                Canvas { context, size in
                    var path = Path(CGRect(origin: .zero, size: size))
                    if let selection = model.selection {
                        path.addPath(Path(roundedRect: selection, cornerRadius: 10, style: .continuous))
                    }
                    context.fill(path, with: .color(Theme.slate.opacity(0.26)), style: FillStyle(eoFill: true))
                }
                if let selection = model.selection {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(blue.opacity(0.9), lineWidth: 2)
                        .shadow(color: blue.opacity(0.45), radius: 6)
                        .frame(width: selection.width, height: selection.height)
                        .offset(x: selection.minX, y: selection.minY)
                    sizeChip(selection, in: geometry.size)
                }
                hint
                    .frame(maxWidth: .infinity)
                    .padding(.top, menuBar + 8)
            }
        }
        .opacity(shown ? 1 : 0)
        .animation(.easeOut(duration: 0.16), value: shown)
        .onAppear { shown = true }
        .allowsHitTesting(false)
    }

    private var hint: some View {
        HStack(spacing: 8) {
            Text("drag over what to record")
                .font(Theme.font(12, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("click or return for the whole screen · esc to cancel")
                .font(Theme.font(11.5))
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .glassEffect(.regular.tint(.white.opacity(0.3)), in: Capsule())
        // Out of the way once a drag is under way: the size beside the area says the rest.
        .opacity(model.selection == nil ? 1 : 0)
        .animation(.easeOut(duration: 0.18), value: model.selection == nil)
    }

    /// "700 × 500" just under the area's right corner, or inside it when there's no room below.
    private func sizeChip(_ selection: CGRect, in size: CGSize) -> some View {
        let chip = CGSize(width: 92, height: 24)
        let below = selection.maxY + 8 + chip.height <= size.height
        let x = min(max(selection.maxX - chip.width, 8), size.width - chip.width - 8)
        let y = below ? selection.maxY + 8 : selection.maxY - chip.height - 8
        return Text("\(Int(selection.width)) × \(Int(selection.height))")
            .font(Theme.font(11.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.text)
            .frame(width: chip.width, height: chip.height)
            .glassEffect(.regular.tint(.white.opacity(0.3)), in: Capsule())
            .offset(x: x, y: y)
    }
}
