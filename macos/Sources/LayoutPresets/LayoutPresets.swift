import Foundation

// Layout presets: named Home Screen arrangements that can be applied again
// later. The ids of a loaded layout change at every load, so a preset stores
// stable references instead (see `ref` in the app: bundle id, widget kind and
// size, web clip name) and is mapped back onto the ids of the current layout.

/// A folder: its name and its pages of ids (or references, inside a preset).
public struct PresetFolder: Codable, Equatable, Sendable {
    public var name: String
    public var pages: [[String]]

    public init(name: String, pages: [[String]]) {
        self.name = name
        self.pages = pages
    }
}

/// Dock, pages and folders as lists of ids, or of references in a preset.
public struct Arrangement: Codable, Equatable, Sendable {
    public var dock: [String]
    public var pages: [[String]]
    public var folders: [String: PresetFolder]

    public init(dock: [String] = [], pages: [[String]] = [], folders: [String: PresetFolder] = [:]) {
        self.dock = dock
        self.pages = pages
        self.folders = folders
    }
}

public struct Preset: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var updated: Date
    public var layout: Arrangement

    public init(id: UUID = UUID(), name: String, updated: Date = Date(), layout: Arrangement) {
        self.id = id
        self.name = name
        self.updated = updated
        self.layout = layout
    }
}

public enum PresetMapper {
    /// One icon of a layout in visual order: Dock, then pages, with the
    /// content of a folder right after the folder.
    struct Entry {
        var id: String
        var ref: String? // nil for folders
        var folder: String? // the folder holding it
    }

    /// Entries in visual order. Equal references (two identical widgets, say)
    /// are numbered "ref#2", "ref#3" so that each one stays distinct.
    static func entries(_ a: Arrangement, ref: (String) -> String?) -> [Entry] {
        var out: [Entry] = []
        var seen: [String: Int] = [:]
        var visited = Set<String>()
        func item(_ id: String, in folder: String?) {
            guard let r = ref(id) else { return }
            let n = (seen[r] ?? 0) + 1
            seen[r] = n
            out.append(Entry(id: id, ref: n == 1 ? r : "\(r)#\(n)", folder: folder))
        }
        func node(_ id: String) {
            guard let f = a.folders[id] else { item(id, in: nil); return }
            guard visited.insert(id).inserted else { return }
            out.append(Entry(id: id, ref: nil, folder: nil))
            for page in f.pages {
                for kid in page where a.folders[kid] == nil { item(kid, in: id) }
            }
        }
        a.dock.forEach(node)
        a.pages.forEach { $0.forEach(node) }
        return out
    }

    /// Turns a layout with ids into one with references, ready to be stored.
    /// Folders get the keys "folder-1", "folder-2"... in visual order, so two
    /// captures of the same arrangement are always equal.
    public static func capture(_ a: Arrangement, ref: (String) -> String?) -> Arrangement {
        var refOf: [String: String] = [:]
        var keyOf: [String: String] = [:]
        for e in entries(a, ref: ref) {
            if let r = e.ref { refOf[e.id] = r } else { keyOf[e.id] = "folder-\(keyOf.count + 1)" }
        }
        var out = Arrangement()
        func node(_ id: String) -> String? {
            guard let f = a.folders[id] else { return refOf[id] }
            guard let key = keyOf[id], out.folders[key] == nil else { return nil }
            out.folders[key] = PresetFolder(name: f.name, pages: f.pages.map { $0.compactMap { refOf[$0] } })
            return key
        }
        out.dock = a.dock.compactMap(node)
        out.pages = a.pages.map { $0.compactMap(node) }
        return out
    }

    /// Maps a stored preset onto the current layout and returns it with the
    /// current ids. Apps that are gone are skipped. Apps the preset does not
    /// know (installed later) are kept: in their folder when the preset has a
    /// folder of that name, otherwise at the end of the last page. Pages may
    /// end up over capacity: the caller reflows them as the iPhone would.
    public static func resolve(_ preset: Arrangement, onto current: Arrangement,
                               ref: (String) -> String?, folderCapacity: Int) -> Arrangement {
        let all = entries(current, ref: ref)
        var idOf: [String: String] = [:]
        for e in all { if let r = e.ref { idOf[r] = e.id } }
        var used = Set<String>()
        var claimed = Set<String>()
        var newFolders = 0
        var out = Arrangement()

        func take(_ r: String) -> String? {
            guard let id = idOf[r], !used.contains(id) else { return nil }
            used.insert(id)
            return id
        }
        // Reuses the id of a current folder with the same name, so the
        // iPhone keeps its folder; otherwise a new id that cannot clash.
        func folderID(named name: String) -> String {
            if let e = all.first(where: { $0.ref == nil && !claimed.contains($0.id) && current.folders[$0.id]?.name == name }) {
                claimed.insert(e.id)
                return e.id
            }
            var id: String
            repeat {
                newFolders += 1
                id = "p-\(newFolders)"
            } while current.folders[id] != nil || claimed.contains(id)
            claimed.insert(id)
            return id
        }
        func node(_ token: String) -> String? {
            guard let f = preset.folders[token] else { return take(token) }
            let pages = f.pages.map { $0.compactMap(take) }.filter { !$0.isEmpty }
            guard !pages.isEmpty else { return nil }
            let fid = folderID(named: f.name)
            out.folders[fid] = PresetFolder(name: f.name, pages: pages)
            return fid
        }
        out.dock = preset.dock.compactMap(node)
        out.pages = preset.pages.map { $0.compactMap(node) }.filter { !$0.isEmpty }
        if out.pages.isEmpty { out.pages = [[]] }

        func appendToLastPage(_ id: String) {
            out.pages[out.pages.count - 1].append(id)
        }
        let cap = max(folderCapacity, 1)
        for e in all {
            guard let _ = e.ref, !used.contains(e.id) else { continue }
            used.insert(e.id)
            guard let parent = e.folder, let name = current.folders[parent]?.name else {
                appendToLastPage(e.id)
                continue
            }
            var fid = out.folders.first(where: { $0.value.name == name })?.key
            if fid == nil {
                let id = folderID(named: name)
                out.folders[id] = PresetFolder(name: name, pages: [[]])
                appendToLastPage(id)
                fid = id
            }
            var pages = out.folders[fid!]!.pages
            if pages.isEmpty || pages[pages.count - 1].count >= cap { pages.append([]) }
            pages[pages.count - 1].append(e.id)
            out.folders[fid!]!.pages = pages
        }
        return out
    }
}

/// All presets, per device, as stored on disk.
public struct PresetLibrary: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var presets: [Preset] = []
        public var active: UUID?

        public init(presets: [Preset] = [], active: UUID? = nil) {
            self.presets = presets
            self.active = active
        }
    }

    public var version = 1
    public var devices: [String: Device] = [:]

    public init() {}

    public static func load(from url: URL) -> PresetLibrary {
        guard let data = try? Data(contentsOf: url) else { return PresetLibrary() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(PresetLibrary.self, from: data)) ?? PresetLibrary()
    }

    public func write(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
