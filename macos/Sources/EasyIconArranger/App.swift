import AppKit
import LayoutPresets
import SwiftUI

@main
struct HomeManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()
    @AppStorage(Wallpaper.key) private var showWallpaper = true
    @AppStorage(Autosave.key) private var autosave = false

    init() {
        UserDefaults.standard.register(defaults: [L10n.languageKey: L10n.system, Wallpaper.key: true])
    }

    var body: some Scene {
        Window(L("app.title"), id: "main") {
            ContentView()
                .environment(store)
                .tint(Brand.blue)
                .frame(minWidth: 980, minHeight: 640)
                .onAppear {
                    delegate.store = store
                    Brand.applyAppearance()
                }
        }
        .defaultSize(width: 1440, height: 920)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button(L("tb.undo")) { store.undo() }
                    .keyboardShortcut("z")
                    .disabled(!store.canUndo)
            }
            CommandGroup(replacing: .saveItem) {
                Button(L("tb.save") + "...") { NotificationCenter.default.post(name: .appSave, object: nil) }
                    .keyboardShortcut("s")
                    .disabled(!store.dirty || !store.problems.isEmpty)
            }
            CommandGroup(after: .saveItem) {
                Toggle(L("tb.autosave"), isOn: $autosave)
                Button(L("tb.reload")) { NotificationCenter.default.post(name: .appReload, object: nil) }
                    .keyboardShortcut("r")
                Button(L("tb.backups") + "...") { NotificationCenter.default.post(name: .appBackups, object: nil) }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(before: .toolbar) {
                Toggle(L("view.wallpaper"), isOn: $showWallpaper)
                Divider()
            }
            CommandMenu(L("preset.title")) {
                // the first nine presets switch with Option-Command-1...9
                ForEach(Array(store.presets.prefix(9).enumerated()), id: \.element.id) { i, p in
                    Toggle(p.name, isOn: Binding(get: { store.activePreset == p.id }, set: { _ in store.applyPreset(p.id) }))
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [.command, .option])
                        .disabled(store.phase != .ready)
                }
                if !store.presets.isEmpty { Divider() }
                Button(L("preset.new")) { NotificationCenter.default.post(name: .appNewPreset, object: nil) }
                    .disabled(store.phase != .ready)
                Divider()
                Button(L("ai.title") + "...") { NotificationCenter.default.post(name: .appAssistant, object: nil) }
                    .keyboardShortcut("k")
                    .disabled(store.phase != .ready)
            }
        }
        Settings {
            SettingsView()
                .tint(Brand.blue)
        }
    }
}

/// Asks before quitting with unsaved changes; keeps the edits alive when the
/// window is closed with unsaved changes (reopen it from the Dock).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(store?.dirty ?? false)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store?.dirty == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L("dlg.quit.title")
        alert.informativeText = L("dlg.quit.body")
        alert.addButton(withTitle: L("dlg.cancel"))
        alert.addButton(withTitle: L("dlg.quit.confirm"))
        alert.alertStyle = .warning
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.flushPresets()
        Engine.shutdown()
    }
}
