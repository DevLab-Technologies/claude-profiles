import Foundation

/// One binary, two modes: with arguments it is a command-line tool, without it opens the window.
let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }

func usage() -> Never {
    print("""
    usage: claude-profiles [command]
      (no command)                 open the app window
      list                         show profiles, app type and VM sharing state
      create <name>                create a profile app (APFS clone of Claude.app)
      rebuild <slug>|--all         rebuild profile apps from the current Claude.app
      share-vm <slug>|--all [--reset-disk]
                                   share the main app's VM image with a profile
      remove <slug> [--delete-data]
                                   move the profile app (and data) to the Trash
      aliases [--install]          write shell aliases; --install also sources them from ~/.zshrc
    """)
    exit(2)
}

func cli(_ args: [String]) -> Int32 {
    let m = ProfileManager()
    let log: (String) -> Void = { print("  \($0)") }
    let flags = Set(args.filter { $0.hasPrefix("--") })
    let positional = args.filter { !$0.hasPrefix("--") }
    func targets() -> [String] {
        if flags.contains("--all") { return m.slugs() }
        guard positional.count > 1 else { usage() }
        return [positional[1]]
    }
    do {
        switch positional.first {
        case "list":
            print("Claude.app \(m.mainAppVersion ?? "not found")")
            for p in m.profiles() {
                let app = p.kind == .clone ? "clone \(p.appVersion ?? "?")" : "\(p.kind.rawValue) \(p.appVersion ?? "")"
                print(String(format: "%@ %-30@ %-18@ VM: %@", p.running ? "●" : "○",
                             p.slug as NSString, app as NSString, p.vm.label as NSString))
            }
        case "create":
            guard positional.count > 1 else { usage() }
            let name = positional.dropFirst().joined(separator: " ")
            let slug = try m.build(name: name, log: log)
            print("Created \(slug). Alias: claude-\(slug)")
        case "rebuild":
            for slug in targets() {
                print(slug)
                do { _ = try m.build(name: m.profile(slug).name, slug: slug, log: log) }
                catch { print("  skipped: \(error.localizedDescription)") }
            }
        case "share-vm":
            for slug in targets() {
                print(slug)
                do {
                    let r = try m.shareVM(slug, resetDisk: flags.contains("--reset-disk"), log: log)
                    print("  shared \(r.cloned.count) file(s), freed about \(Fmt.bytes(r.freed))")
                    for s in r.skipped { print("  kept \(s)") }
                } catch { print("  skipped: \(error.localizedDescription)") }
            }
        case "remove":
            guard positional.count > 1 else { usage() }
            try m.remove(positional[1], deleteData: flags.contains("--delete-data"))
            print("Moved to the Trash.")
        case "aliases":
            if flags.contains("--install") { try m.installAliasesInShell() } else { try m.writeAliases() }
            print((try? String(contentsOf: Layout.aliasFile, encoding: .utf8)) ?? "")
        default:
            usage()
        }
        return 0
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        return 1
    }
}

if args.isEmpty {
    ClaudeProfilesApp.main()
} else {
    exit(cli(args))
}
