import Foundation
import Testing
@testable import LayoutPresets

/// Ids in these tests look like "<load>:<app>", so the reference is the app.
private func ref(_ id: String) -> String? {
    id.split(separator: ":").last.map(String.init)
}

private func load(_ n: Int, dock: [String], pages: [[String]], folders: [String: (String, [[String]])] = [:]) -> Arrangement {
    func id(_ s: String) -> String { folders[s] != nil ? "\(n):F\(s)" : "\(n):\(s)" }
    var out = Arrangement(dock: dock.map(id), pages: pages.map { $0.map(id) })
    for (k, f) in folders {
        out.folders["\(n):F\(k)"] = PresetFolder(name: f.0, pages: f.1.map { $0.map { "\(n):\($0)" } })
    }
    return out
}

@Test func captureUsesReferencesAndStableFolderKeys() {
    let a = load(1, dock: ["phone"], pages: [["social", "mail"]], folders: ["social": ("Social", [["chat", "pics"]])])
    let p = PresetMapper.capture(a, ref: ref)
    #expect(p.dock == ["phone"])
    #expect(p.pages == [["folder-1", "mail"]])
    #expect(p.folders == ["folder-1": PresetFolder(name: "Social", pages: [["chat", "pics"]])])
    // the same arrangement from another load captures the same way
    let b = load(2, dock: ["phone"], pages: [["social", "mail"]], folders: ["social": ("Social", [["chat", "pics"]])])
    #expect(PresetMapper.capture(b, ref: ref) == p)
}

@Test func duplicateReferencesStayDistinct() {
    let a = Arrangement(dock: [], pages: [["1:w", "2:w", "3:mail"]])
    let p = PresetMapper.capture(a, ref: ref)
    #expect(p.pages == [["w", "w#2", "mail"]])
    let back = PresetMapper.resolve(p, onto: Arrangement(pages: [["7:mail", "8:w", "9:w"]]), ref: ref, folderCapacity: 9)
    #expect(back.pages == [["8:w", "9:w", "7:mail"]])
}

@Test func resolveRestoresTheStoredArrangement() {
    let saved = PresetMapper.capture(
        load(1, dock: ["phone", "mail"], pages: [["social"], ["maps", "notes"]], folders: ["social": ("Social", [["chat"], ["pics"]])]),
        ref: ref)
    let now = load(2, dock: ["notes"], pages: [["phone", "chat", "pics", "maps", "mail"]])
    let out = PresetMapper.resolve(saved, onto: now, ref: ref, folderCapacity: 9)
    #expect(out.dock == ["2:phone", "2:mail"])
    #expect(out.pages.count == 2)
    let fid = out.pages[0][0]
    #expect(out.folders[fid] == PresetFolder(name: "Social", pages: [["2:chat"], ["2:pics"]]))
    #expect(out.pages[1] == ["2:maps", "2:notes"])
    #expect(PresetMapper.capture(out, ref: ref) == saved)
}

@Test func resolveReusesFoldersWithTheSameName() {
    let saved = PresetMapper.capture(load(1, dock: [], pages: [["work"]], folders: ["work": ("Work", [["docs", "mail"]])]), ref: ref)
    let now = load(2, dock: [], pages: [["mail", "box"]], folders: ["box": ("Work", [["docs"]])])
    let out = PresetMapper.resolve(saved, onto: now, ref: ref, folderCapacity: 9)
    #expect(out.pages == [["2:Fbox"]])
    #expect(out.folders["2:Fbox"]?.pages == [["2:docs", "2:mail"]])
}

@Test func missingAppsAreSkippedAndEmptyFoldersDropped() {
    let saved = PresetMapper.capture(
        load(1, dock: ["gone"], pages: [["old", "maps"]], folders: ["old": ("Old", [["gone2"]])]),
        ref: ref)
    let out = PresetMapper.resolve(saved, onto: load(2, dock: [], pages: [["maps"]]), ref: ref, folderCapacity: 9)
    #expect(out.dock.isEmpty)
    #expect(out.pages == [["2:maps"]])
    #expect(out.folders.isEmpty)
}

@Test func newAppsAreKeptInTheirFolderOrAtTheEnd() {
    let saved = PresetMapper.capture(
        load(1, dock: [], pages: [["games"], ["maps"]], folders: ["games": ("Games", [["chess"]])]),
        ref: ref)
    let now = load(2, dock: ["newdock"], pages: [["maps", "games", "travel"]],
                   folders: ["games": ("Games", [["chess", "go"]]), "travel": ("Travel", [["trains"]])])
    let out = PresetMapper.resolve(saved, onto: now, ref: ref, folderCapacity: 9)
    #expect(out.folders["2:Fgames"]?.pages == [["2:chess", "2:go"]])
    #expect(out.pages[0] == ["2:Fgames"])
    #expect(out.pages[1] == ["2:maps", "2:newdock", "2:Ftravel"])
    #expect(out.folders["2:Ftravel"]?.pages == [["2:trains"]])
    // every app is placed exactly once
    let placed = out.dock + out.pages.joined() + out.folders.values.flatMap { $0.pages.joined() }
    let apps = placed.filter { out.folders[$0] == nil }
    #expect(Set(apps).count == apps.count)
    #expect(Set(apps) == ["2:maps", "2:chess", "2:go", "2:newdock", "2:trains"])
}

@Test func newAppsRespectTheFolderPageCapacity() {
    let saved = PresetMapper.capture(load(1, dock: [], pages: [["f"]], folders: ["f": ("F", [["a", "b"]])]), ref: ref)
    let now = load(2, dock: [], pages: [["f"]], folders: ["f": ("F", [["a", "b", "c", "d"]])])
    let out = PresetMapper.resolve(saved, onto: now, ref: ref, folderCapacity: 3)
    #expect(out.folders["2:Ff"]?.pages == [["2:a", "2:b", "2:c"], ["2:d"]])
}

@Test func newFolderIdsNeverClash() {
    let saved = PresetMapper.capture(load(1, dock: [], pages: [["x"]], folders: ["x": ("Fresh", [["a"]])]), ref: ref)
    var now = Arrangement(pages: [["9:a", "p-1"]])
    now.folders["p-1"] = PresetFolder(name: "Other", pages: [["9:b"]])
    let out = PresetMapper.resolve(saved, onto: now, ref: ref, folderCapacity: 9)
    let fresh = out.folders.first { $0.value.name == "Fresh" }?.key
    #expect(fresh != nil && fresh != "p-1")
}

@Test func libraryRoundTrip() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("presets-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    var lib = PresetLibrary()
    let p = Preset(name: "Work", updated: Date(timeIntervalSince1970: 1_800_000_000), layout: Arrangement(dock: ["a"], pages: [["b"]]))
    lib.devices["dev"] = .init(presets: [p], active: p.id)
    try lib.write(to: url)
    #expect(PresetLibrary.load(from: url) == lib)
    #expect(PresetLibrary.load(from: url.appendingPathExtension("missing")) == PresetLibrary())
}
