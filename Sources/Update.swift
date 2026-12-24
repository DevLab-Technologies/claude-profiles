import AppKit
import Darwin

// Claude installs an update only when no instance of Claude.app is running. An idle instance quits
// to let its update install, so while other profiles stay open the update never installs and that
// instance never comes back. `updateClaude` quits them all, waits for the install and reopens them.

/// A Claude update that is waiting for every instance to quit.
struct ClaudeUpdate: Equatable {
    /// Nil when the download is gone: any instance that checks for updates may delete it.
    let version: String?
}

/// A running instance of the installed Claude.app.
struct ClaudeInstance {
    let pid: pid_t
    /// Nil for the main app, which runs on the default data folder.
    let dataDir: String?
}

enum UpdateTiming {
    static let poll: TimeInterval = 1
    static let quit: TimeInterval = 60
    static let install: TimeInterval = 300
    static let download: TimeInterval = 900
    /// A failed install is retried after about 10 seconds, so a shorter gap does not mean it ended.
    static let installerGone: TimeInterval = 15
}

extension ProfileManager {
    private static let dataDirFlag = "--user-data-dir="

    // MARK: State

    var installerRunning: Bool {
        !pids(matching: "/ShipIt \(Layout.installerID) ").isEmpty
    }

    /// Version of the downloaded update, or nil if there is no usable download.
    private var downloadedVersion: String? {
        guard let data = try? Data(contentsOf: Layout.installerState),
              let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let path = state["updateBundleURL"] as? String, let bundle = URL(string: path) else { return nil }
        return infoPlist(bundle)?["CFBundleShortVersionString"] as? String
    }

    /// The update waiting to install, if any. The installer process runs for as long as it waits.
    func waitingUpdate() -> ClaudeUpdate? {
        guard installerRunning else { return nil }
        let version = downloadedVersion
        return version != nil && version == mainAppVersion ? nil : ClaudeUpdate(version: version)
    }

    func instances() -> [ClaudeInstance] {
        let executable = Layout.mainApp.path + "/Contents/MacOS/Claude"
        return pids(matching: "^\(executable)( |$)").compactMap { pid in
            guard let args = processArguments(pid), args.first == executable else { return nil }
            let dir = args.first { $0.hasPrefix(Self.dataDirFlag) }?.dropFirst(Self.dataDirFlag.count)
            return ClaudeInstance(pid: pid, dataDir: dir.map(String.init))
        }
    }

    /// Exact arguments of a process. `ps` joins them with spaces, which data folder paths contain.
    private func processArguments(_ pid: pid_t) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        // Layout: argument count, executable path, zero padding, then zero-terminated arguments.
        let count = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let rest = buffer[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
        return rest.split(separator: 0, omittingEmptySubsequences: false).prefix(count)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Update

    /// Quits every instance, lets the waiting update install, and reopens what was open.
    /// Returns the installed version.
    func updateClaude(log: (String) -> Void) throws -> String {
        guard let before = mainAppVersion else { throw ProfileError("Claude.app is not in /Applications.") }
        let open = instances()
        let version: String
        do {
            version = try installUpdate(over: before, log: log)
        } catch {
            log("Reopening Claude")
            try? restore(open)
            throw error
        }
        log("Reopening Claude")
        try restore(open)
        return version
    }

    private func installUpdate(over before: String, log: (String) -> Void) throws -> String {
        log("Quitting Claude")
        try quitAll()
        log("Waiting for the update to install")
        if let version = waitForInstall(over: before) { return version }

        // The download was gone. With one instance running, nothing deletes the new one.
        log("Downloading the update again")
        try startClaude(dataDir: nil)
        guard wait(UpdateTiming.download, until: { waitingUpdate()?.version != nil }) else {
            throw ProfileError("Claude did not download the update. Try again later.")
        }
        try quitAll()
        log("Waiting for the update to install")
        guard let version = waitForInstall(over: before) else {
            throw ProfileError("The update did not install. Claude is still at version \(before).")
        }
        return version
    }

    /// Asks every instance to quit, as Cmd+Q does. Never forces one: it may be holding unsaved work.
    private func quitAll() throws {
        for instance in instances() { NSRunningApplication(processIdentifier: instance.pid)?.terminate() }
        guard wait(UpdateTiming.quit, until: { instances().isEmpty }) else {
            throw ProfileError("Claude did not quit. Check its windows for a question, then try again.")
        }
    }

    /// Returns the new version, or nil if the installer ended without changing it.
    private func waitForInstall(over before: String) -> String? {
        var lastSeen = Date()
        _ = wait(UpdateTiming.install) {
            if installerRunning { lastSeen = Date(); return false }
            if let now = mainAppVersion, now != before { return true }
            return Date().timeIntervalSince(lastSeen) > UpdateTiming.installerGone
        }
        guard let now = mainAppVersion, now != before else { return nil }
        return now
    }

    /// Reopens the given instances. The installer may have opened the main app; quit it if it was closed.
    private func restore(_ open: [ClaudeInstance]) throws {
        let running = instances()
        if !open.contains(where: { $0.dataDir == nil }) {
            for extra in running where extra.dataDir == nil {
                NSRunningApplication(processIdentifier: extra.pid)?.terminate()
            }
        }
        for instance in open where !running.contains(where: { $0.dataDir == instance.dataDir }) {
            try startClaude(dataDir: instance.dataDir)
        }
    }

    func startClaude(dataDir: String?) throws {
        guard fm.fileExists(atPath: Layout.mainApp.path) else { throw ProfileError("Claude.app is not in /Applications.") }
        let arguments = dataDir.map { ["--args", Self.dataDirFlag + $0] } ?? []
        try run("/usr/bin/open", ["-n", "-a", Layout.mainApp.path] + arguments)
    }

    private func wait(_ limit: TimeInterval, until done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while !done() {
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: UpdateTiming.poll)
        }
        return true
    }
}
