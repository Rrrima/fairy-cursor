import Foundation

/// A file macOS wrote into the fairy's private captures folder. Screenshots there are macOS's
/// own copy of what the fairy already carries, and are removed. A recording made with macOS's
/// own tool (⇧⌘5) lands there too, and it is the only copy: it goes on to where the person
/// keeps captures instead.
public enum SystemCaptureFile {
    private static let recordingExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// Whether `name` is a screen recording rather than a screenshot.
    public static func isRecording(_ name: String) -> Bool {
        recordingExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Hidden files are macOS still at work on one (it writes under a dot-name first).
    public static func isUnfinished(_ name: String) -> Bool { name.hasPrefix(".") }

    /// `name`, or "name 2.mov", "name 3.mov"… when that one is `taken` where it is going.
    public static func name(_ name: String, avoiding taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    /// Whether macOS's capture location is one the person picked themselves since the fairy
    /// last looked (in ⇧⌘5 → Options): set, not the fairy's private folder, and not the one
    /// already remembered as theirs. Paths are compared as written, without a trailing slash.
    public static func isNewChoice(current: String?, privateFolder: String, remembered: String?) -> Bool {
        func plain(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        guard let current = current.map(plain), !current.isEmpty else { return false }
        return current != plain(privateFolder) && current != remembered.map(plain)
    }
}
