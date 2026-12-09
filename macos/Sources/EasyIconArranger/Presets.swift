import Foundation
import LayoutPresets

/// Layout presets: several named arrangements of the Home Screen per iPhone.
/// Applying one changes the layout in the app (Save writes it to the iPhone);
/// every later edit updates the active preset. Presets are kept in
/// ~/Library/Application Support/Easy Icon Arranger/presets.json; in demo
/// mode they live only in memory.
extension AppStore {
    static let presetsURL = URL.applicationSupportDirectory
        .appending(path: "Easy Icon Arranger", directoryHint: .isDirectory)
        .appending(path: "presets.json")

    private var deviceKey: String {
        if Demo.isOn { return "demo" }
        guard let udid = info?.udid, !udid.isEmpty else { return "default" }
        return udid
    }

    var activePresetName: String? { presets.first { $0.id == activePreset }?.name }

    /// A reference that stays the same across loads: bundle id for apps,
    /// app, kind and size for widgets, name for web clips.
    func presetRef(_ id: String) -> String? {
        guard let it = items[id] else { return nil }
        switch it.type {
        case "widget": return "w:\(it.key ?? "")|\(it.widget ?? "")|\(it.size ?? "small")"
        case "webclip": return "c:\(it.name)"
        default:
            if let k = it.key, !k.isEmpty { return "a:\(k)" }
            return "n:\(it.name)"
        }
    }

    private var arrangement: Arrangement {
        Arrangement(dock: model.dock, pages: model.pages,
                    folders: model.folders.mapValues { PresetFolder(name: $0.name, pages: $0.pages) })
    }

    private func capture() -> Arrangement { PresetMapper.capture(arrangement, ref: presetRef) }

    /// After a load: the active preset is the one equal to the layout just
    /// read (the last active one first), or none.
    func loadPresets() {
        if !Demo.isOn { presetLibrary = PresetLibrary.load(from: Self.presetsURL) }
        let dev = presetLibrary.devices[deviceKey] ?? .init()
        presets = dev.presets
        let now = capture()
        if let a = dev.active, presets.first(where: { $0.id == a })?.layout == now {
            activePreset = a
        } else {
            activePreset = presets.first { $0.layout == now }?.id
        }
        if activePreset != dev.active { persistPresets(now: true) }
    }

    /// After a save the active preset stays active, with what iOS wrote.
    func keepActivePreset(_ id: UUID?) {
        guard let id, presets.contains(where: { $0.id == id }) else { return }
        activePreset = id
        layoutEdited()
    }

    /// Called after every edit of the layout.
    func layoutEdited() {
        guard let id = activePreset, let i = presets.firstIndex(where: { $0.id == id }) else { return }
        let now = capture()
        guard presets[i].layout != now else { return }
        presets[i].layout = now
        presets[i].updated = Date()
        persistPresets()
    }

    func createPreset(named name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let p = Preset(name: trimmed.isEmpty ? defaultPresetName : trimmed, layout: capture())
        presets.append(p)
        activePreset = p.id
        persistPresets(now: true)
        show(L("toast.presetCreated", p.name))
    }

    var defaultPresetName: String { L("preset.new.default", presets.count + 1) }

    func renamePreset(_ id: UUID, to name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !trimmed.isEmpty, let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].name = trimmed
        persistPresets(now: true)
    }

    func deletePreset(_ id: UUID) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        let name = presets[i].name
        presets.remove(at: i)
        if activePreset == id { activePreset = nil }
        persistPresets(now: true)
        show(L("toast.presetDeleted", name))
    }

    /// Puts the preset's arrangement in the app (one undo step) and makes it
    /// the active preset. Nothing is written to the iPhone until Save.
    func applyPreset(_ id: UUID) {
        guard phase == .ready, let p = presets.first(where: { $0.id == id }) else { return }
        let before = Snapshot(model: model, preset: activePreset)
        let out = PresetMapper.resolve(p.layout, onto: arrangement, ref: presetRef, folderCapacity: folderCap)
        model = HomeModel(dock: out.dock, pages: out.pages,
                          folders: out.folders.mapValues { Folder(name: $0.name, pages: $0.pages) })
        reflowHome(from: 0)
        cleanFolders()
        activePreset = id
        selected.removeAll()
        if let f = openFolder, model.folders[f] == nil { openFolder = nil }
        record(before)
        persistPresets()
        show(L("toast.presetApplied", p.name))
    }

    /// Writes the presets to disk, shortly after the last change unless `now`.
    func persistPresets(now: Bool = false) {
        presetLibrary.devices[deviceKey] = .init(presets: presets, active: activePreset)
        presetWrite?.cancel()
        guard !Demo.isOn else { return }
        if now { writePresets(); return }
        presetWrite = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.writePresets()
        }
    }

    func flushPresets() {
        guard presetWrite != nil else { return }
        presetWrite?.cancel()
        presetWrite = nil
        if !Demo.isOn { writePresets() }
    }

    private func writePresets() {
        presetWrite = nil
        do {
            try presetLibrary.write(to: Self.presetsURL)
        } catch {
            show(L("err.preset_write", error.localizedDescription))
        }
    }
}
