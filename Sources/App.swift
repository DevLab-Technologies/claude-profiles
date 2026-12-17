import SwiftUI
import AppKit

@MainActor
final class Store: ObservableObject {
    @Published var profiles: [Profile] = []
    @Published var busy: String?
    @Published var log: [String] = []
    @Published var error: String?
    @Published var mainVersion: String?
    @Published var aliasesInstalled = false
    let manager = ProfileManager()

    func refresh() {
        Task.detached { [manager] in
            let list = manager.profiles()
            let version = manager.mainAppVersion
            let aliases = manager.aliasesInstalled
            await MainActor.run {
                self.profiles = list
                self.mainVersion = version
                self.aliasesInstalled = aliases
            }
        }
    }

    /// Runs a slow operation off the main thread, streaming progress lines into the log.
    func perform(_ title: String, _ work: @escaping (ProfileManager, @escaping (String) -> Void) throws -> String?) {
        guard busy == nil else { return }
        busy = title
        log.append("— \(title)")
        let manager = manager
        Task.detached {
            let emit: (String) -> Void = { line in Task { @MainActor in self.log.append(line) } }
            do {
                if let summary = try work(manager, emit) { emit(summary) }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { self.error = message; self.log.append("Failed: \(message)") }
            }
            await MainActor.run { self.busy = nil }
            await MainActor.run { self.refresh() }
        }
    }

    var needsRebuild: [Profile] {
        profiles.filter { $0.kind == .legacy || ($0.kind == .clone && $0.appVersion != mainVersion) }
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @State private var newName = ""
    @State private var showNew = false
    @State private var confirmRemove: Profile?
    @State private var confirmReset: Profile?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            List(store.profiles) { p in row(p) }
                .listStyle(.inset)
            Divider()
            logView
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear { store.refresh() }
        .toolbar {
            ToolbarItemGroup {
                Button { store.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button { showNew = true } label: { Label("New Profile", systemImage: "plus") }
                    .disabled(store.busy != nil)
            }
        }
        .sheet(isPresented: $showNew) { newSheet }
        .alert("Something went wrong", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .confirmationDialog("Remove \"\(confirmRemove?.name ?? "")\"?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove app only") { remove(deleteData: false) }
            Button("Remove app and its data", role: .destructive) { remove(deleteData: true) }
        } message: { Text("Both go to the Trash. Removing the data also signs this profile out and deletes its chats cache, VM and Claude Code settings.") }
        .confirmationDialog("Reset the VM disk of \"\(confirmReset?.name ?? "")\"?", isPresented: Binding(get: { confirmReset != nil }, set: { if !$0 { confirmReset = nil } })) {
            Button("Reset and share", role: .destructive) {
                if let p = confirmReset { shareVM(p, reset: true) }
            }
        } message: { Text("Replaces this profile's 10 GB VM disk with a clone of the main app's. Anything installed or saved inside that VM's disk is discarded. Quit the main Claude app first.") }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Claude profiles").font(.title2.bold())
                Text("Claude.app \(store.mainVersion ?? "not found") · profile apps are clones and share the main VM image")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if !store.needsRebuild.isEmpty {
                    Button {
                        let targets = store.needsRebuild.filter { !$0.running }
                        let skipped = store.needsRebuild.count - targets.count
                        store.perform("Rebuilding \(targets.count) profile app(s)") { m, log in
                            for p in targets { log("· \(p.name)"); _ = try m.build(name: p.name, slug: p.slug, log: log) }
                            return skipped > 0 ? "Skipped \(skipped) running profile(s). Quit them and rebuild." : "Done."
                        }
                    } label: { Label("Rebuild \(store.needsRebuild.count) outdated", systemImage: "hammer") }
                }
                Button {
                    store.perform("Installing terminal aliases") { m, _ in
                        try m.installAliasesInShell()
                        return "Added to ~/.zshrc. Open a new terminal, then run claude-<profile>."
                    }
                } label: {
                    Label(store.aliasesInstalled ? "Terminal aliases installed" : "Install terminal aliases",
                          systemImage: store.aliasesInstalled ? "checkmark.circle" : "terminal")
                }
                .disabled(store.aliasesInstalled || store.busy != nil)
            }
        }
        .padding(16)
    }

    private func row(_ p: Profile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: p.running ? "circle.fill" : "circle")
                .foregroundStyle(p.running ? .green : .secondary).font(.caption)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.headline)
                Text("\(p.alias) · \(p.slug)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            badge(p.kind == .clone ? "Clone \(p.appVersion ?? "")" : p.kind.rawValue.capitalized,
                  icon: p.kind == .clone ? "square.on.square" : "doc.on.doc",
                  warn: p.kind != .clone || p.appVersion != store.mainVersion)
            badge("VM: \(p.vm.label)", icon: "cpu", warn: { if case .ownCopy = p.vm { return true }; if case .partlyShared = p.vm { return true }; return false }())
            Button("Open") { try? store.manager.launch(p.slug) }
                .disabled(p.kind == .missing)
            Menu {
                Button(p.kind == .clone ? "Rebuild app" : "Convert to clone") {
                    store.perform("Rebuilding \(p.name)") { m, log in _ = try m.build(name: p.name, slug: p.slug, log: log); return nil }
                }
                Divider()
                Button("Share VM image") { shareVM(p, reset: false) }
                Button("Reset VM disk and share…") { confirmReset = p }
                Divider()
                Button("Show data in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Layout.profileRoot(p.slug)]) }
                Button("Copy terminal alias") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.alias, forType: .string)
                }
                Divider()
                Button("Remove…", role: .destructive) { confirmRemove = p }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(store.busy != nil)
        }
        .padding(.vertical, 4)
    }

    private func badge(_ text: String, icon: String, warn: Bool) -> some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(warn ? Color.orange.opacity(0.15) : Color.secondary.opacity(0.12)))
            .foregroundStyle(warn ? Color.orange : Color.primary)
    }

    private var logView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let busy = store.busy { ProgressView().controlSize(.small); Text(busy).font(.callout) }
                else { Text("Activity").font(.callout).foregroundStyle(.secondary) }
                Spacer()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(store.log.enumerated()), id: \.offset) { i, line in
                            Text(line).font(.caption.monospaced()).textSelection(.enabled).id(i)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: store.log.count) { _, n in proxy.scrollTo(n - 1) }
            }
            .frame(height: 110)
        }
        .padding(12)
    }

    private var newSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New profile").font(.headline)
            TextField("Name, e.g. Work", text: $newName).textFieldStyle(.roundedBorder).frame(width: 320)
            Text("Creates Claude-\(store.manager.slugify(newName).isEmpty ? "name" : store.manager.slugify(newName)).app as a clone of Claude.app and the terminal alias claude-\(store.manager.slugify(newName)).")
                .font(.caption).foregroundStyle(.secondary).frame(width: 320, alignment: .leading)
            HStack {
                Spacer()
                Button("Cancel") { showNew = false; newName = "" }
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    showNew = false; newName = ""
                    store.perform("Creating \(name)") { m, log in _ = try m.build(name: name, log: log); return nil }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(store.manager.slugify(newName).isEmpty)
            }
        }
        .padding(20)
    }

    private func shareVM(_ p: Profile, reset: Bool) {
        store.perform(reset ? "Resetting VM disk of \(p.name)" : "Sharing VM image with \(p.name)") { m, log in
            let r = try m.shareVM(p.slug, resetDisk: reset, log: log)
            var parts = ["Shared \(r.cloned.count) file(s), about \(Fmt.bytes(r.freed)) freed."]
            if !r.skipped.isEmpty { parts.append("Kept: " + r.skipped.joined(separator: ", ")) }
            return parts.joined(separator: " ")
        }
    }

    private func remove(deleteData: Bool) {
        guard let p = confirmRemove else { return }
        store.perform("Removing \(p.name)") { m, _ in try m.remove(p.slug, deleteData: deleteData); return "Moved to the Trash." }
    }
}

struct ClaudeProfilesApp: App {
    init() { NSApplication.shared.setActivationPolicy(.regular) }
    var body: some Scene {
        WindowGroup("claude-profiles") { ContentView() }
            .windowResizability(.contentMinSize)
    }
}
