import AppKit
import AVFoundation
import FairyCore
import FairyKit

/// ⌘⇧6 asks what to record: drag over a part of the screen, or click (or press return) for the
/// whole screen the cursor is on. That goes to a .mov in the captures folder. While recording,
/// ⌥ + scroll zooms the video in and out, holding ⌥ moves the zoomed view with the cursor, two
/// taps of ⌥ go back to what was chosen, and the cursor is drawn larger. ⌘⇧7 and ⌘⇧8 turn the cursor into a pen or a highlighter that
/// draws on screen, in the video. When it stops, the fairy picks the video up like a screenshot:
/// double-click a text box to share it.
///
/// ⌘⇧9 pauses the recording and opens the sound panel: computer sound, microphone (and which
/// one), both or neither. Putting the panel away carries on recording with that choice.
@MainActor
public final class RecordingCapability: Capability {
    public static let manifest = CapabilityManifest(
        id: "fairy.screen-recording",
        name: "Screen Recording",
        summary: "\(RecordingInput.shortcutLabel) then drag to record part of the screen. ⌥ + scroll zooms, hold ⌥ to move the view, tap ⌥ twice to go back to your area, \(RecordingInput.penLabel) / \(RecordingInput.highlighterLabel) to draw, \(RecordingInput.soundLabel) for sound.",
        permissions: [.screenRecording, .accessibility],
        shortcuts: [RecordingInput.shortcutLabel, RecordingInput.penLabel, RecordingInput.highlighterLabel, RecordingInput.soundLabel]
    )

    private enum State { case idle, choosing, starting, recording, stopping }

    private weak var host: FairyHost?
    private var input: RecordingInput?
    private var recorder: ScreenRecorder?
    private var frame: RecordingFrame?
    /// Up between ⌘⇧6 and the recording: where the area to record is dragged out.
    private var picker: AreaPicker?
    private var ink: InkOverlay?
    private var state: State = .idle
    /// What the recording listens to. Chosen in the sound panel, remembered between recordings.
    private var sound = RecordingSound()
    /// Between putting the panel away and the recording running again.
    private var resuming = false
    private var id: String { Self.manifest.id }

    public init() {}

    public func activate(host: FairyHost) {
        self.host = host
        CursorScale.restoreIfLeftEnlarged()
        let input = RecordingInput()
        input.onToggle = { [weak self] in self?.toggle() }
        input.onZoom = { [weak self] amount in self?.recorder?.zoom(by: amount) }
        input.onSoundShortcut = { [weak self] in self?.toggleSoundPanel() }
        input.isChoosingSound = { [weak self] in self?.frame?.isChoosingSound ?? false }
        input.onSoundKey = { [weak self] key in self?.frame?.soundKey(key) }
        input.onResetZoom = { [weak self] in
            self?.recorder?.resetZoom()
            FairyLog.write("⌥⌥ — back to the chosen area")
        }
        input.isRecording = { [weak self] in self?.state == .recording }
        input.isChoosingArea = { [weak self] in self?.state == .choosing }
        input.onAreaKey = { [weak self] key in self?.picker?.key(key) }
        input.onInkKey = { [weak self] key in self?.ink?.press(key) ?? false }
        input.onOptionChanged = { [weak self] down in
            guard let recorder = self?.recorder else { return }
            recorder.setFollowing(down)
            FairyLog.write("⌥ \(down ? "down" : "up") — recorded area \(recorder.currentArea.integral)")
        }
        if !input.start() {
            FairyLog.write("recording shortcut unavailable — grant Accessibility and relaunch")
        }
        self.input = input
    }

    public func deactivate() {
        // Switched off or quitting mid-recording: finish the file rather than lose it.
        if state == .choosing { stopChoosing() }
        if state != .idle { finish(waitForFile: true) }
        CursorScale.restore()
        input?.stop()
        input = nil
        host = nil
    }

    public func menuItems() -> [NSMenuItem] {
        let title: String
        switch state {
        case .idle: title = "Record Screen… (\(RecordingInput.shortcutLabel))"
        case .choosing: title = "Cancel Recording (esc)"
        case .starting: title = "Starting Recording…"
        case .recording: title = "Stop Recording (\(RecordingInput.shortcutLabel))"
        case .stopping: title = "Saving Recording…"
        }
        var items: [NSMenuItem] = [ActionMenuItem(title, enabled: state == .idle || state == .choosing || state == .recording) { [weak self] in self?.toggle() }]
        if state == .recording, let ink = ink {
            for (tool, label) in [(InkTool.pen, "Pen (\(RecordingInput.penLabel))"), (.highlighter, "Highlighter (\(RecordingInput.highlighterLabel))")] {
                let item = ActionMenuItem(label) { [weak ink] in _ = ink?.press(tool == .pen ? .pen : .highlighter) }
                item.state = ink.tool == tool ? .on : .off
                items.append(item)
            }
            items.append(ActionMenuItem("Sound… (\(RecordingInput.soundLabel))") { [weak self] in self?.toggleSoundPanel() })
        }
        return items
    }

    // MARK: - Recording

    private func toggle() {
        switch state {
        case .idle: choose()
        case .choosing: stopChoosing()
        case .recording: finish(waitForFile: false)
        case .starting, .stopping: break
        }
    }

    // MARK: - Choosing what to record

    /// ⌘⇧6: nothing is recorded yet. First, which part of the screen.
    private func choose() {
        guard let host = host else { return }
        guard Permissions.screenRecording else {
            Permissions.openScreenRecordingSettings()
            return
        }
        state = .choosing
        // The crosshair has the pointer: the fairy steps aside, and a drag isn't a shake.
        host.setCaptureUIVisible(true, owner: areaOwner)
        let picker = AreaPicker()
        picker.onChosen = { [weak self] displayID, area in
            guard let self = self, self.state == .choosing else { return }
            self.stopChoosing()
            self.begin(displayID: displayID, area: area)
        }
        picker.onCancelled = { [weak self] in
            FairyLog.write("recording called off before it started")
            self?.stopChoosing()
        }
        picker.show()
        self.picker = picker
        FairyLog.write("choosing what to record")
    }

    private func stopChoosing() {
        picker?.close()
        picker = nil
        host?.setCaptureUIVisible(false, owner: areaOwner)
        if state == .choosing { state = .idle }
    }

    private var areaOwner: String { id + ".area" }

    /// Record `area` of the display (global points), or all of it.
    private func begin(displayID: CGDirectDisplayID, area: CGRect?) {
        guard let host = host else { return }

        let folder = host.capturesFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = Folders.captureURL("Screen Recording", ext: "mov", in: folder)

        state = .starting
        // While recording, ⌥ is for zooming, not for the other capabilities' gestures.
        host.setExclusive(true, owner: id)
        let frame = RecordingFrame(displayID: displayID)
        let recorder = ScreenRecorder()
        let sound = RecordingSound.saved()
        recorder.onStoppedUnexpectedly = { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    FairyLog.write("recording stopped by the system: \(error)")
                    self?.finish(waitForFile: false)
                }
            }
        }
        self.recorder = recorder
        self.frame = frame
        // Until the recorder is running, the outline waits on what was chosen.
        let chosen = area ?? CGDisplayBounds(displayID)
        frame.show(area: { [weak recorder] in
            let now = recorder?.currentArea ?? .zero
            return now.isEmpty ? chosen : now
        })
        let windowID = frame.windowID
        FairyLog.write("recording display \(displayID), \(area.map { "area \($0)" } ?? "all of it") → \(url.lastPathComponent)")

        Task { @MainActor in
            do {
                let listening = try await recorder.start(displayID: displayID, area: area, excludingWindowIDs: [windowID], sound: sound, to: url)
                guard self.state == .starting else { return }
                self.sound = listening
                self.frame?.setSound(listening)
                FairyLog.write("recording sound: computer \(listening.computer), microphone \(listening.microphone) (\(listening.microphoneID ?? "the Mac's choice"))")
                self.state = .recording
                CursorScale.enlarge()
                self.showInk(displayID: displayID)
            } catch {
                FairyLog.write("recording failed to start: \(error)")
                self.frame?.close()
                self.frame = nil
                self.recorder = nil
                self.state = .idle
                self.host?.setExclusive(false, owner: self.id)
            }
        }
    }

    // MARK: - Sound

    /// ⌘⇧9: pause and choose what the video hears; again (or return, or a click outside) to go on.
    private func toggleSoundPanel() {
        guard state == .recording, !resuming, let frame = frame, let recorder = recorder else { return }
        if frame.isChoosingSound {
            frame.soundKey(.done)
            return
        }
        // The pen takes every click; put it down so the panel can be clicked.
        _ = ink?.press(.done)
        recorder.pause()
        FairyLog.write("recording paused for the sound panel")
        frame.openSound(current: sound) { [weak self] chosen in self?.keepRecording(with: chosen) }
    }

    private func keepRecording(with chosen: RecordingSound) {
        guard let recorder = recorder else { return }
        chosen.save()
        resuming = true
        Task { @MainActor in
            let listening = await recorder.resume(sound: chosen)
            self.resuming = false
            // Stopped meanwhile: there is nothing left to show it on.
            guard self.recorder === recorder else { return }
            self.sound = listening
            self.frame?.setSound(listening)
            self.frame?.resumed()
            FairyLog.write("recording goes on: computer \(listening.computer), microphone \(listening.microphone) (\(listening.microphoneID ?? "the Mac's choice"))")
        }
    }

    // MARK: - Pen

    private func showInk(displayID: CGDirectDisplayID) {
        let ink = InkOverlay(displayID: displayID)
        ink.onToolChanged = { [weak self] tool in
            guard let self = self else { return }
            self.frame?.setTool(tool)
            // While drawing, the fairy steps aside: it shouldn't follow the pen around the
            // video, and scribbling isn't a shake.
            self.host?.setCaptureUIVisible(tool != nil, owner: self.inkOwner)
        }
        ink.show()
        self.ink = ink
    }

    private func closeInk() {
        ink?.close()
        ink = nil
        frame?.setTool(nil)
        host?.setCaptureUIVisible(false, owner: inkOwner)
    }

    private var inkOwner: String { id + ".ink" }

    /// `waitForFile`: the app is quitting (or the capability is being switched off), so block
    /// briefly until the file is finalised and don't open Finder.
    private func finish(waitForFile: Bool) {
        let host = self.host
        guard let recorder = recorder else {
            state = .idle
            host?.setExclusive(false, owner: id)
            return
        }
        state = .stopping
        closeInk()
        CursorScale.restore()
        frame?.close()
        frame = nil
        let id = self.id
        let done = DispatchSemaphore(value: 0)
        recorder.stop { [weak self] url in
            MainActor.assumeIsolated {
                self?.recorder = nil
                self?.state = .idle
                host?.setExclusive(false, owner: id)
                if let url = url {
                    FairyLog.write("recording saved: \(url.path)")
                    if !waitForFile { self?.handOver(url) }
                }
            }
            done.signal()
        }
        if waitForFile {
            // Give the file a moment to be finalised before the process goes away.
            let deadline = Date().addingTimeInterval(3)
            while done.wait(timeout: .now()) == .timedOut, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
    }

    /// Give the finished video to the fairy to carry, with its first frame as the card's picture.
    /// If no picture can be made, show the file in Finder as before.
    private func handOver(_ url: URL) {
        Task { @MainActor [weak self] in
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1200, height: 1200)
            let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let poster = try? await generator.image(at: CMTime(seconds: min(0.3, duration / 2), preferredTimescale: 600)).image
            guard let host = self?.host, let poster = poster else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return
            }
            host.carry(recording: url, poster: poster, scale: 2, duration: duration)
        }
    }
}
