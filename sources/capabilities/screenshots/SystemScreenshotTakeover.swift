import AppKit
import FairyCore
import FairyKit
import Foundation

/// Makes the fairy the only visible result of a screenshot: no floating thumbnail in the corner
/// and no file on the Desktop. macOS keeps writing the file, but into a private folder the fairy
/// purges. The original settings are remembered and put back when the app quits.
///
/// Recordings made with macOS's own tool (⇧⌘5) are saved to the same place as screenshots, so
/// they arrive in the private folder too. Those are nobody's duplicate: each is moved on to
/// where captures were kept before the takeover (the Desktop, unless that was changed).
@MainActor
final class SystemScreenshotTakeover {
    static let shared = SystemScreenshotTakeover()

    private let domain = "com.apple.screencapture" as CFString
    private let defaults = UserDefaults.standard
    private let savedKey = SystemScreenshotLocation.savedKey          // marker: originals captured
    private let originalLocationKey = SystemScreenshotLocation.originalLocationKey
    private let originalThumbnailKey = "takeover.originalShowThumbnail"

    let capturesFolder = SystemScreenshotLocation.privateFolder
    /// Tells when macOS puts something in the private folder.
    private var watcher: DispatchSourceFileSystemObject?

    /// On while the screenshot capability is: the fairy replaces the corner thumbnail and macOS's
    /// own file (whether screenshots are kept is the fairy's call, see `ScreenshotSettings.keep`).
    func activate() {
        defaults.removeObject(forKey: "takeover.enabled")   // the old on/off switch
        try? FileManager.default.createDirectory(at: capturesFolder, withIntermediateDirectories: true)
        if !defaults.bool(forKey: savedKey) {
            // Remember what the user had so it can be restored exactly (absent keys stay absent).
            defaults.set(read("location"), forKey: originalLocationKey)
            defaults.set(read("show-thumbnail"), forKey: originalThumbnailKey)
            defaults.set(true, forKey: savedKey)
        } else if let chosen = chosenSince() {
            // Picked in ⇧⌘5 → Options while the takeover was on: that is theirs now.
            defaults.set(chosen, forKey: originalLocationKey)
            FairyLog.write("captures are now kept in \(chosen), as chosen in macOS")
        }
        write("location", capturesFolder.path as CFString)
        write("show-thumbnail", kCFBooleanFalse)
        purge(olderThan: 0)
        watch()
    }

    func restore() {
        watcher?.cancel()
        watcher = nil
        guard defaults.bool(forKey: savedKey) else { return }
        // Before the original location is forgotten below.
        rescueRecordings(settled: 0)
        // A location picked in macOS while the takeover was on stays as they set it.
        if chosenSince() == nil {
            write("location", defaults.object(forKey: originalLocationKey) as CFPropertyList?)
        }
        write("show-thumbnail", defaults.object(forKey: originalThumbnailKey) as CFPropertyList?)
        defaults.removeObject(forKey: savedKey)
        defaults.removeObject(forKey: originalLocationKey)
        defaults.removeObject(forKey: originalThumbnailKey)
        purge(olderThan: 0)
    }

    /// Delete the files macOS wrote into the private folder (it writes them within ~0.5 s of a
    /// capture once the thumbnail is off, so a short delay after each session is enough).
    func purge(olderThan seconds: TimeInterval) {
        rescueRecordings()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: capturesFolder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in items {
            // Never a recording: a finished one was just moved out, an unfinished one is
            // still being written. Only one abandoned for a day is cleared away.
            let recording = SystemCaptureFile.isRecording(url.lastPathComponent)
            let seconds = recording ? max(seconds, 24 * 3600) : seconds
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(modified) >= seconds { try? fm.removeItem(at: url) }
        }
    }

    /// The capture location, if the person changed it in macOS since the takeover set it.
    private func chosenSince() -> String? {
        guard let current = read("location") as? String else { return nil }
        let expand = { (path: String) in NSString(string: path).expandingTildeInPath }
        let isNew = SystemCaptureFile.isNewChoice(current: expand(current), privateFolder: capturesFolder.path,
                                                  remembered: defaults.string(forKey: originalLocationKey).map(expand))
        return isNew ? current : nil
    }

    /// Move every finished recording out of the private folder to where captures are kept.
    /// One written to within the last `settled` seconds may still be growing: it waits, and is
    /// looked at again shortly.
    func rescueRecordings(settled: TimeInterval = 2) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: capturesFolder.path) else { return }
        var recordings = names.filter { SystemCaptureFile.isRecording($0) && !SystemCaptureFile.isUnfinished($0) }
        guard !recordings.isEmpty else { return }
        let fresh = recordings.filter { name in
            let modified = (try? fm.attributesOfItem(atPath: capturesFolder.appendingPathComponent(name).path)[.modificationDate] as? Date) ?? .distantPast
            return Date().timeIntervalSince(modified) < settled
        }
        if !fresh.isEmpty {
            recordings.removeAll { fresh.contains($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + settled + 0.5) { [weak self] in
                MainActor.assumeIsolated { self?.rescueRecordings(settled: settled) }
            }
        }
        let home = SystemScreenshotLocation.original
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        for name in recordings {
            let taken = Set((try? fm.contentsOfDirectory(atPath: home.path)) ?? [])
            let destination = home.appendingPathComponent(SystemCaptureFile.name(name, avoiding: taken))
            do {
                try fm.moveItem(at: capturesFolder.appendingPathComponent(name), to: destination)
                FairyLog.write("macOS recording kept: \(destination.path)")
            } catch {
                // Left where it is, to be tried again at the next purge; it is never deleted.
                FairyLog.write("macOS recording could not be moved (\(error.localizedDescription)); left in \(capturesFolder.path)")
            }
        }
    }

    /// A recording can finish long after the screenshot session that would purge it, so the
    /// folder itself says when something arrives (or is renamed into its final name).
    private func watch() {
        guard watcher == nil else { return }
        let descriptor = open(capturesFolder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.rescueRecordings() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    private func read(_ key: String) -> Any? {
        return CFPreferencesCopyAppValue(key as CFString, domain)
    }

    private func write(_ key: String, _ value: CFPropertyList?) {
        CFPreferencesSetAppValue(key as CFString, value, domain)
        CFPreferencesAppSynchronize(domain)
    }
}
