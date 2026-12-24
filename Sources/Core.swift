import Foundation
import Darwin

// MARK: - Layout

/// File-system layout. Compatible with profiles created by other launchers that use
/// ~/.claude-profiles/<slug>/Library/Application Support/Claude and /Applications/Claude-<slug>.app.
enum Layout {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let profilesRoot = home.appendingPathComponent(".claude-profiles")
    static let mainApp = URL(fileURLWithPath: "/Applications/Claude.app")
    static let applications = URL(fileURLWithPath: "/Applications")
    static let mainVMBundle = home.appendingPathComponent("Library/Application Support/Claude/vm_bundles/claudevm.bundle")
    static let aliasFile = profilesRoot.appendingPathComponent("shell-aliases.zsh")
    static let zshrc = home.appendingPathComponent(".zshrc")
    static let installerID = "com.anthropic.claudefordesktop.ShipIt"
    static let installerState = home.appendingPathComponent("Library/Caches/\(installerID)/ShipItState.plist")
    static let bundleIDPrefix = "com.anthropic.claudefordesktop-"
    static let builderKey = "ClaudeProfilesBuilder"
    static let builderValue = "claude-profiles"
    static let dataDirKey = "ClaudeProfileDataDir"
    static let mainAppKey = "ClaudeProfileMainApp"
    static let displayNameKey = "ClaudeProfileName"

    static func profileRoot(_ slug: String) -> URL { profilesRoot.appendingPathComponent(slug) }
    static func dataDir(_ slug: String) -> URL {
        profileRoot(slug).appendingPathComponent("Library/Application Support/Claude")
    }
    static func vmBundle(_ slug: String) -> URL {
        dataDir(slug).appendingPathComponent("vm_bundles/claudevm.bundle")
    }
    static func codeConfigDir(_ slug: String) -> URL { profileRoot(slug).appendingPathComponent("claude-code") }
    static func appURL(_ slug: String) -> URL { applications.appendingPathComponent("Claude-\(slug).app") }
}

/// VM bundle files that are identical for every installation of one VM version.
/// Everything else in the bundle (machine id, MAC address, IP, session disk, EFI vars) stays per profile.
enum VMFiles {
    static let shared = ["rootfs.img.zst", "vmlinuz", "vmlinuz.zst", "initrd", "initrd.zst",
                         "initrd-micro", "initrd-micro.zst"]
    static let disk = "rootfs.img"
    static func origin(_ name: String) -> String { ".\(name).origin" }
}

struct ProfileError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Model

enum AppKind: String {
    case launcher = "launcher"  // built by this app: starts the installed Claude.app
    case copy = "old copy"      // re-signed copy of Claude.app, which current versions refuse to run
    case missing = "no app"
}

enum VMState: Equatable {
    case none
    case shared                 // every shared file is a clone of the main image
    case partlyShared(Int64)    // bytes still stored separately
    case ownCopy(Int64)
    case otherVersion

    var label: String {
        switch self {
        case .none: return "No VM"
        case .shared: return "Shared"
        case .partlyShared(let b): return "Partly shared (\(Fmt.bytes(b)) own)"
        case .ownCopy(let b): return "Own copy (\(Fmt.bytes(b)))"
        case .otherVersion: return "Different version"
        }
    }
}

struct Profile: Identifiable, Equatable {
    let slug: String
    var name: String
    var kind: AppKind
    var running: Bool
    var vm: VMState
    var id: String { slug }
    var alias: String { "claude-\(slug)" }
}

enum Fmt {
    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

// MARK: - Shell helpers

@discardableResult
func run(_ tool: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard p.terminationStatus == 0 else {
        throw ProfileError("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return text
}

/// Processes whose command line matches `pattern`. `-a` includes this process's ancestors, which
/// pgrep leaves out by default: the tool may be running inside one of the instances it looks for.
func pids(matching pattern: String) -> [pid_t] {
    ((try? run("/usr/bin/pgrep", ["-a", "-f", pattern])) ?? "").split(separator: "\n").compactMap { pid_t($0) }
}

func filesIdentical(_ a: URL, _ b: URL) -> Bool {
    guard let sa = try? FileManager.default.attributesOfItem(atPath: a.path)[.size] as? Int64,
          let sb = try? FileManager.default.attributesOfItem(atPath: b.path)[.size] as? Int64,
          sa == sb else { return false }
    return (try? run("/usr/bin/cmp", ["-s", a.path, b.path])) != nil
}

/// Clone `src` over `dst` atomically (APFS clonefile: no extra disk until one side changes).
func cloneReplace(_ src: URL, _ dst: URL) throws {
    let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).cp-tmp")
    unlink(tmp.path)
    guard clonefile(src.path, tmp.path, 0) == 0 else {
        throw ProfileError("Could not clone \(src.lastPathComponent): \(String(cString: strerror(errno)))")
    }
    guard rename(tmp.path, dst.path) == 0 else {
        unlink(tmp.path)
        throw ProfileError("Could not replace \(dst.lastPathComponent): \(String(cString: strerror(errno)))")
    }
}

func fileSize(_ url: URL) -> Int64 {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
}

/// Inode-independent clone check is not exposed by APFS, so we record which files we cloned.
/// The marker holds "<name> <size> <mtime>" lines; a file still matching its line is still shared.
enum ShareMarker {
    static func url(_ bundle: URL) -> URL { bundle.appendingPathComponent(".claude-profiles-shared") }

    static func signature(_ file: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = a[.size] as? Int64, let m = a[.modificationDate] as? Date else { return nil }
        return "\(file.lastPathComponent) \(size) \(Int(m.timeIntervalSince1970))"
    }

    static func read(_ bundle: URL) -> Set<String> {
        guard let s = try? String(contentsOf: url(bundle), encoding: .utf8) else { return [] }
        return Set(s.split(separator: "\n").map(String.init))
    }

    static func write(_ bundle: URL, files: [URL]) throws {
        let lines = files.compactMap(signature).joined(separator: "\n")
        try lines.write(to: url(bundle), atomically: true, encoding: .utf8)
    }
}

// MARK: - Manager

final class ProfileManager {
    let fm = FileManager.default

    // MARK: Discovery

    func slugs() -> [String] {
        let items = (try? fm.contentsOfDirectory(atPath: Layout.profilesRoot.path)) ?? []
        return items.filter { item in
            var isDir: ObjCBool = false
            return !item.hasPrefix(".") && fm.fileExists(atPath: Layout.dataDir(item).path, isDirectory: &isDir) && isDir.boolValue
        }.sorted()
    }

    func profiles() -> [Profile] { slugs().map(profile) }

    func profile(_ slug: String) -> Profile {
        let info = infoPlist(Layout.appURL(slug))
        let kind: AppKind
        if info == nil { kind = .missing }
        else if info?[Layout.mainAppKey] != nil { kind = .launcher }
        else { kind = .copy }
        let name = (info?[Layout.displayNameKey] as? String) ?? (info?["CFBundleDisplayName"] as? String) ?? slug
        return Profile(slug: slug, name: name, kind: kind,
                       running: isRunning(slug), vm: vmState(slug))
    }

    func infoPlist(_ app: URL) -> [String: Any]? {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    var mainAppVersion: String? { infoPlist(Layout.mainApp)?["CFBundleShortVersionString"] as? String }

    func isRunning(_ slug: String) -> Bool {
        // Profile instances run with --user-data-dir pointing into the profile folder.
        !pids(matching: Layout.profileRoot(slug).path + "/Library").isEmpty
    }

    var mainAppRunning: Bool {
        !pids(matching: Layout.mainApp.path + "/Contents/MacOS/Claude$").isEmpty
    }

    func slugify(_ name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        for ch in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) && ch.isASCII { out.unicodeScalars.append(ch) }
            else if !out.hasSuffix("-") { out.append("-") }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: App bundle

    /// Creates the profile (if new) and (re)builds its launcher app.
    func build(name: String, slug requestedSlug: String? = nil, log: (String) -> Void) throws -> String {
        let slug = requestedSlug ?? slugify(name)
        guard !slug.isEmpty else { throw ProfileError("Profile name needs at least one letter or number.") }
        guard fm.fileExists(atPath: Layout.mainApp.path) else { throw ProfileError("Claude.app is not in /Applications.") }
        guard !isRunning(slug) else { throw ProfileError("Quit the \"\(name)\" profile first.") }

        let isNew = !fm.fileExists(atPath: Layout.dataDir(slug).path)
        try fm.createDirectory(at: Layout.dataDir(slug), withIntermediateDirectories: true)
        try fm.createDirectory(at: Layout.codeConfigDir(slug), withIntermediateDirectories: true)

        let dest = Layout.appURL(slug)
        let tmp = Layout.applications.appendingPathComponent(".Claude-\(slug).app.building")
        if fm.fileExists(atPath: tmp.path) { try fm.removeItem(at: tmp) }

        log("Creating the launcher app")
        do {
            try writeLauncherApp(at: tmp, slug: slug, name: name)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }

        if fm.fileExists(atPath: dest.path) {
            log("Moving the old app to the Trash")
            try fm.trashItem(at: dest, resultingItemURL: nil)
        }
        try fm.moveItem(at: tmp, to: dest)
        _ = try? run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", dest.path])

        if isNew {
            log("Seeding the VM image from the main app")
            do { try shareVM(slug, resetDisk: true, log: log) }
            catch { log("VM not seeded (\(error.localizedDescription)) — use Share VM image later.") }
        }
        try writeAliases()
        log("Ready: \(dest.lastPathComponent)")
        return slug
    }

    /// Writes a small app that starts Claude.app with this profile's data folder.
    private func writeLauncherApp(at bundle: URL, slug: String, name: String) throws {
        guard let launcher = Bundle.main.url(forResource: "profile-launcher", withExtension: nil) else {
            throw ProfileError("profile-launcher is missing from claude-profiles.app.")
        }
        let contents = bundle.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        let resources = contents.appendingPathComponent("Resources")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        let bundleID = Layout.bundleIDPrefix + slug
        var info: [String: Any] = [
            "CFBundleExecutable": "launcher",
            "CFBundleIdentifier": bundleID,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "12.0",
            // The launcher exits at once; Claude.app shows its own Dock icon.
            "LSUIElement": true,
            Layout.displayNameKey: name,
            Layout.builderKey: Layout.builderValue,
            Layout.mainAppKey: Layout.mainApp.path,
            Layout.dataDirKey: Layout.dataDir(slug).path,
        ]
        if let icon = infoPlist(Layout.mainApp)?["CFBundleIconFile"] as? String {
            let file = icon.hasSuffix(".icns") ? icon : icon + ".icns"
            let source = Layout.mainApp.appendingPathComponent("Contents/Resources/\(file)")
            if fm.fileExists(atPath: source.path) {
                try fm.copyItem(at: source, to: resources.appendingPathComponent("AppIcon.icns"))
                info["CFBundleIconFile"] = "AppIcon"
            }
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try fm.copyItem(at: launcher, to: macOS.appendingPathComponent("launcher"))
        try run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", bundleID, bundle.path])
    }

    /// Starts Claude.app on the profile's data folder. Works without a profile app, and brings
    /// the existing window forward when the profile is already running.
    func launch(_ slug: String) throws {
        try startClaude(dataDir: Layout.dataDir(slug).path)
    }

    /// Removes the profile's app (to the Trash). With `deleteData`, also trashes its data folder.
    func remove(_ slug: String, deleteData: Bool) throws {
        guard !isRunning(slug) else { throw ProfileError("Quit the profile first.") }
        if fm.fileExists(atPath: Layout.appURL(slug).path) {
            try fm.trashItem(at: Layout.appURL(slug), resultingItemURL: nil)
        }
        if deleteData {
            try fm.trashItem(at: Layout.profileRoot(slug), resultingItemURL: nil)
        }
        try writeAliases()
    }

    // MARK: VM image

    func vmState(_ slug: String) -> VMState {
        let bundle = Layout.vmBundle(slug)
        guard fm.fileExists(atPath: bundle.appendingPathComponent(VMFiles.disk).path) else { return .none }
        let master = Layout.mainVMBundle
        let ours = try? String(contentsOf: bundle.appendingPathComponent(VMFiles.origin(VMFiles.disk)), encoding: .utf8)
        let theirs = try? String(contentsOf: master.appendingPathComponent(VMFiles.origin(VMFiles.disk)), encoding: .utf8)
        if let ours, let theirs, ours != theirs { return .otherVersion }

        let marker = ShareMarker.read(bundle)
        var own: Int64 = 0
        var sharedCount = 0
        for name in VMFiles.shared + [VMFiles.disk] {
            let f = bundle.appendingPathComponent(name)
            guard fm.fileExists(atPath: f.path) else { continue }
            if let sig = ShareMarker.signature(f), marker.contains(sig) { sharedCount += 1 } else { own += fileSize(f) }
        }
        if own == 0 { return .shared }
        return sharedCount == 0 ? .ownCopy(own) : .partlyShared(own)
    }

    /// True when the main app's VM disk has not been written since it was unpacked
    /// (its mtime matches its .origin marker), so copying it is safe even while Claude.app runs.
    var masterDiskPristine: Bool {
        let disk = Layout.mainVMBundle.appendingPathComponent(VMFiles.disk)
        let origin = Layout.mainVMBundle.appendingPathComponent(VMFiles.origin(VMFiles.disk))
        guard let d = (try? fm.attributesOfItem(atPath: disk.path))?[.modificationDate] as? Date,
              let o = (try? fm.attributesOfItem(atPath: origin.path))?[.modificationDate] as? Date else { return false }
        return d.timeIntervalSince(o) < 60
    }

    struct ShareResult { var cloned: [String] = []; var skipped: [String] = []; var freed: Int64 = 0 }

    /// Replaces this profile's VM files with APFS clones of the main app's VM files.
    /// Version files (kernel, initrd, compressed image) are only replaced when byte-identical.
    /// The 10 GB disk (rootfs.img) is written by the VM while it runs, so it is only replaced
    /// when identical, or when `resetDisk` is set (which discards changes made inside that VM).
    @discardableResult
    func shareVM(_ slug: String, resetDisk: Bool, log: (String) -> Void) throws -> ShareResult {
        let master = Layout.mainVMBundle
        guard fm.fileExists(atPath: master.appendingPathComponent(VMFiles.disk).path) else {
            throw ProfileError("The main Claude app has no VM image yet. Open Claude.app and start a Cowork task once.")
        }
        guard !isRunning(slug) else { throw ProfileError("Quit the profile first; its VM may be running.") }

        let bundle = Layout.vmBundle(slug)
        let seeding = !fm.fileExists(atPath: bundle.appendingPathComponent(VMFiles.disk).path)
        let masterOrigin = try? String(contentsOf: master.appendingPathComponent(VMFiles.origin(VMFiles.disk)), encoding: .utf8)
        if !seeding {
            let ours = try? String(contentsOf: bundle.appendingPathComponent(VMFiles.origin(VMFiles.disk)), encoding: .utf8)
            if let ours, let masterOrigin, ours != masterOrigin {
                throw ProfileError("This profile has a different VM version than the main app. Open both apps once so they update, then try again.")
            }
        }
        if resetDisk && mainAppRunning && !masterDiskPristine {
            throw ProfileError("Quit the main Claude app first, so its VM disk is not in use while it is copied.")
        }
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)

        var result = ShareResult()
        var sharedFiles: [URL] = []
        for name in VMFiles.shared + [VMFiles.disk] {
            let src = master.appendingPathComponent(name)
            let dst = bundle.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            let exists = fm.fileExists(atPath: dst.path)
            let isDisk = name == VMFiles.disk
            if exists && !isDisk && !filesIdentical(src, dst) { result.skipped.append("\(name) (differs)"); continue }
            if exists && isDisk && !resetDisk && !filesIdentical(src, dst) {
                result.skipped.append("\(name) (changed by this VM; use Reset VM disk)"); continue
            }
            if !exists && !seeding { continue }  // don't add files this version doesn't use
            log("Sharing \(name)")
            let before = exists ? fileSize(dst) : 0
            try cloneReplace(src, dst)
            let originSrc = master.appendingPathComponent(VMFiles.origin(name))
            if fm.fileExists(atPath: originSrc.path) {
                try cloneReplace(originSrc, bundle.appendingPathComponent(VMFiles.origin(name)))
            }
            result.cloned.append(name)
            result.freed += before
            sharedFiles.append(dst)
        }
        // Keep files that were already shared in the marker.
        let previous = ShareMarker.read(bundle)
        for name in VMFiles.shared + [VMFiles.disk] where !result.cloned.contains(name) {
            let f = bundle.appendingPathComponent(name)
            if let sig = ShareMarker.signature(f), previous.contains(sig) { sharedFiles.append(f) }
        }
        try ShareMarker.write(bundle, files: sharedFiles)
        return result
    }

    // MARK: Shell aliases

    func writeAliases() throws {
        var lines = ["# Generated by claude-profiles. Edits are overwritten when profiles change.",
                     "# Each command runs Claude Code with that profile's own login and settings."]
        for slug in slugs() {
            let dir = "$HOME/.claude-profiles/\(slug)/claude-code"
            try fm.createDirectory(at: Layout.codeConfigDir(slug), withIntermediateDirectories: true)
            // Same form as cli/claude-profile, so the two never conflict. The `function`
            // keyword keeps zsh from alias-expanding the name; drop any older alias first.
            lines.append("unalias claude-\(slug) 2>/dev/null")
            lines.append("function claude-\(slug) { CLAUDE_CONFIG_DIR=\"\(dir)\" command claude \"$@\"; }")
        }
        try fm.createDirectory(at: Layout.profilesRoot, withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: Layout.aliasFile, atomically: true, encoding: .utf8)
    }

    static let zshrcLine = "[ -f \"$HOME/.claude-profiles/shell-aliases.zsh\" ] && source \"$HOME/.claude-profiles/shell-aliases.zsh\""

    var aliasesInstalled: Bool {
        ((try? String(contentsOf: Layout.zshrc, encoding: .utf8)) ?? "").contains(Self.zshrcLine)
    }

    /// Adds one source line to ~/.zshrc (once).
    func installAliasesInShell() throws {
        try writeAliases()
        guard !aliasesInstalled else { return }
        let existing = (try? String(contentsOf: Layout.zshrc, encoding: .utf8)) ?? ""
        let addition = (existing.hasSuffix("\n") || existing.isEmpty ? "" : "\n") +
            "\n# claude-profiles: one claude-<profile> alias per profile\n" + Self.zshrcLine + "\n"
        try (existing + addition).write(to: Layout.zshrc, atomically: true, encoding: .utf8)
    }
}
