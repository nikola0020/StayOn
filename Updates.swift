import AppKit

/// Looks on GitHub once a day if there is a newer version, and installs it when asked to.
final class Updates {
    /// Called when a newer version turns up, and while installing it.
    var onChange: () -> Void = {}

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let page = URL(string: "https://github.com/nikola0020/StayOn/releases/latest")!

    /// Like "1.5", or nil if this is the newest one.
    private(set) var newVersion: String? { didSet { onChange() } }
    private(set) var isInstalling = false { didSet { onChange() } }
    private var nextCheck = Date.distantPast

    /// Can be called at any time, and only does something once a day.
    func check() {
        guard nextCheck < .now else { return }
        nextCheck = .now + 3600 // for when there is no internet right now
        // GitHub forwards this address to the newest release, which has its version at the end: ".../releases/tag/v1.5".
        var request = URLRequest(url: Self.page, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: request) { _, response, _ in
            guard let latest = response?.url?.path.firstMatch(of: #/releases/tag/v([0-9.]+)$/#)?.1 else { return }
            DispatchQueue.main.async { [self] in
                nextCheck = .now + 86400
                newVersion = Self.version.compare(latest, options: .numeric) == .orderedAscending ? String(latest) : nil
            }
        }.resume()
    }

    /// Runs the same installer as the command in the README. It downloads the new version, checks it, quits StayOn,
    /// and opens the new one. If anything is wrong with the download, it stops before changing anything.
    func install() {
        // The installer only replaces the copy in the Applications folder.
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().path
        guard ["/Applications", NSHomeDirectory() + "/Applications"].contains(folder),
              let installer = Bundle.main.path(forResource: "install", ofType: "sh") else {
            NSWorkspace.shared.open(Self.page)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [installer]
        // It outlives this copy of StayOn, so it can't depend on it for anything.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in
            DispatchQueue.main.async { [self] in failed() } // if it had worked, StayOn wouldn't be here anymore
        }
        isInstalling = true
        do { try process.run() } catch { failed() }
    }

    private func failed() {
        isInstalling = false
        let alert = NSAlert()
        alert.messageText = "The update didn't work"
        alert.informativeText = "Nothing has changed. Check your internet connection and try again."
        NSApp.activate()
        alert.runModal()
    }
}
