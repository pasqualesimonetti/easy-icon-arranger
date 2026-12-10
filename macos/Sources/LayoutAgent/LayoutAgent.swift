import Foundation
import LayoutPresets

// The AI assistant: the user describes in words how the Home Screen should
// look, a language model answers with a new arrangement, and the app checks
// it before showing it. The model only sees short ids ("a12", "w3") and the
// names of apps and folders; it can never add or remove an app, because every
// app it forgets is put back and every id it invents is ignored.

/// One icon as the model sees it.
public struct AgentIcon: Sendable, Equatable {
    public enum Kind: String, Sendable { case app, widget }
    public var id: String // short id, "a1" or "w1"
    public var name: String
    public var kind: Kind
    public var cells: Int // grid cells taken on a page

    public init(id: String, name: String, kind: Kind, cells: Int = 1) {
        self.id = id
        self.name = name
        self.kind = kind
        self.cells = cells
    }
}

public struct AgentLimits: Sendable, Equatable {
    public var dockMax: Int
    public var pageCells: Int
    public var folderPageApps: Int
    public var maxPages: Int

    public init(dockMax: Int, pageCells: Int, folderPageApps: Int, maxPages: Int) {
        self.dockMax = dockMax
        self.pageCells = pageCells
        self.folderPageApps = folderPageApps
        self.maxPages = maxPages
    }
}

/// What the model answers.
public struct AgentPlan: Codable, Sendable, Equatable {
    public struct PlanFolder: Codable, Sendable, Equatable {
        public var key: String
        public var name: String
        public var apps: [String]

        public init(key: String, name: String, apps: [String]) {
            self.key = key
            self.name = name
            self.apps = apps
        }
    }

    public var summary: String
    public var dock: [String]
    public var pages: [[String]]
    public var folders: [PlanFolder]

    public init(summary: String, dock: [String], pages: [[String]], folders: [PlanFolder]) {
        self.summary = summary
        self.dock = dock
        self.pages = pages
        self.folders = folders
    }

    /// Reads the plan from the model's text, also when it is wrapped in a
    /// code block or surrounded by other words.
    public static func parse(_ text: String) throws -> AgentPlan {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            throw AgentError.badAnswer
        }
        let json = Data(text[start...end].utf8)
        do {
            return try JSONDecoder().decode(AgentPlan.self, from: json)
        } catch {
            throw AgentError.badAnswer
        }
    }

    /// JSON Schema of the answer, for providers with structured output.
    public static var schema: [String: Any] {
        let ids: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let folder: [String: Any] = [
            "type": "object",
            "properties": ["key": ["type": "string"], "name": ["type": "string"], "apps": ids],
            "required": ["key", "name", "apps"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "summary": ["type": "string"],
                "dock": ids,
                "pages": ["type": "array", "items": ids],
                "folders": ["type": "array", "items": folder],
            ],
            "required": ["summary", "dock", "pages", "folders"],
            "additionalProperties": false,
        ]
    }
}

public enum AgentError: Error, Equatable, Sendable {
    case missingKey
    case missingModel
    case badAnswer
    case refused
    case truncated
    case http(Int, String)
    case network(String)
    case unavailable(String)
    case tooLarge
}

public enum AgentPrompt {
    /// Instructions for the model. `language` is the English name of the
    /// language the summary must be written in.
    public static func system(limits l: AgentLimits, language: String) -> String {
        """
        You rearrange the Home Screen of an iPhone. You receive the current layout and a request from the user, \
        and you answer with the complete new layout as JSON with the keys summary, dock, pages and folders.

        In the layout every app is written as id=Name, for example a7=Mail. Answer with the ids only.

        Rules:
        - Every app and widget must appear exactly once: in the Dock, on a page or inside a folder.
        - dock: at most \(l.dockMax) ids. Widgets cannot go in the Dock. A folder key may go in the Dock.
        - pages: a list of pages, each a list of ids or folder keys, in reading order. A page holds \(l.pageCells) cells: \
        an app or folder takes 1 cell, a widget takes the cells given next to it. At most \(l.maxPages) pages.
        - Existing folders have keys F1, F2... To keep a folder as it is, just put its key on a page or in the Dock.
        - folders: list only the folders that are new or whose name or apps change. Each has a key \
        (its F key, or N1, N2... for a new folder), a short name and the ids of all its apps. \
        Put the key of every new folder on a page or in the Dock. Widgets and folders cannot go inside a folder. \
        A folder page holds \(l.folderPageApps) apps; longer folders get more pages automatically.
        - An app you put inside a folder must not also be on a page or in the Dock.
        - Change only what the request asks for; keep everything else where it is.
        - summary: one or two short sentences in \(language) that say what you changed.
        """
    }

    /// The current layout in a compact text form, plus the request.
    public static func user(icons: [AgentIcon], layout: Arrangement, request: String) -> String {
        let byId = Dictionary(icons.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func item(_ id: String) -> String {
            if let f = layout.folders[id] { return "\(id)=[folder \"\(f.name)\"]" }
            guard let i = byId[id] else { return id }
            return i.kind == .widget ? "\(id)=\(i.name) (widget, \(i.cells) cells)" : "\(id)=\(i.name)"
        }
        var out = "Current layout:\nDock: \(layout.dock.map(item).joined(separator: ", "))\n"
        for (n, page) in layout.pages.enumerated() where !page.isEmpty {
            out += "Page \(n + 1): \(page.map(item).joined(separator: ", "))\n"
        }
        for key in layout.folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let f = layout.folders[key]!
            out += "Folder \(key) \"\(f.name)\": \(f.pages.joined().map(item).joined(separator: ", "))\n"
        }
        out += "\nRequest: \(request.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        return out
    }
}

public enum AgentMapper {
    /// The current layout with short ids for icons and F1, F2... for folders,
    /// plus the icons list and the map from short ids back to real ids.
    public static func describe(_ current: Arrangement, icon: (String) -> AgentIcon?) -> (layout: Arrangement, icons: [AgentIcon], real: [String: String]) {
        var short: [String: String] = [:]
        var real: [String: String] = [:]
        var icons: [AgentIcon] = []
        var folderKey: [String: String] = [:]
        var apps = 0, widgets = 0
        func id(_ rid: String) -> String? {
            if let s = short[rid] { return s }
            guard var i = icon(rid) else { return nil }
            if i.kind == .widget { widgets += 1; i.id = "w\(widgets)" } else { apps += 1; i.id = "a\(apps)" }
            short[rid] = i.id
            real[i.id] = rid
            icons.append(i)
            return i.id
        }
        var out = Arrangement()
        func node(_ rid: String) -> String? {
            guard let f = current.folders[rid] else { return id(rid) }
            if let k = folderKey[rid] { return k }
            let k = "F\(folderKey.count + 1)"
            folderKey[rid] = k
            out.folders[k] = PresetFolder(name: f.name, pages: f.pages.map { $0.compactMap(id) })
            return k
        }
        out.dock = current.dock.compactMap(node)
        out.pages = current.pages.map { $0.compactMap(node) }
        return (out, icons, real)
    }

    private static func norm(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'[]"))).lowercased()
    }

    /// Turns the model's plan into a layout with real ids, forgiving the
    /// mistakes small models make:
    /// - names are accepted in place of ids, and "a1, a2" in one string is split;
    /// - unknown ids are dropped, and an icon keeps its first place (folders first);
    /// - an existing folder that is used but not listed keeps its name and apps;
    ///   one that is not mentioned at all stays where it was;
    /// - icons the plan forgets go back to where they were (folder apps to
    ///   their folder, when it is still there);
    /// - widgets found in the Dock or in folders move to the last page, the
    ///   Dock overflow moves to the front of page 1, new folders that are not
    ///   placed go to the last page.
    /// Pages may end up over capacity: the caller reflows them.
    /// `layout` is the short-id layout returned by `describe`.
    public static func apply(_ plan: AgentPlan, onto current: Arrangement, layout: Arrangement, icons: [AgentIcon],
                             real: [String: String], limits: AgentLimits) -> Arrangement {
        let widgets = Set(icons.filter { $0.kind == .widget }.map(\.id))
        let known = Set(icons.map(\.id))
        let existing = layout.folders

        var byName: [String: String] = [:]
        var clash = Set<String>()
        for i in icons {
            let n = norm(i.name)
            if byName[n] != nil { clash.insert(n) } else { byName[n] = i.id }
        }
        for n in clash { byName[n] = nil }
        var existingByName: [String: String] = [:]
        for k in existing.keys.sorted() where existingByName[norm(existing[k]!.name)] == nil {
            existingByName[norm(existing[k]!.name)] = k
        }
        func split(_ list: [String]) -> [String] {
            list.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        func icon(_ t: String) -> String? { known.contains(t) ? t : byName[norm(t)] }

        var folders: [String: PresetFolder] = [:]
        var placed = Set<String>()
        var stray: [String] = [] // widgets taken out of the Dock or a folder
        var keyOf: [String: String] = [:] // plan key or name -> output key
        var origin: [String: String] = [:] // output key -> existing F key it stands for

        // 1. folders the plan lists: their apps are placed first
        for (n, f) in plan.folders.enumerated() where keyOf[f.key] == nil && !known.contains(f.key) {
            let key = "plan-folder-\(n + 1)"
            keyOf[f.key] = key
            let name = f.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if keyOf[norm(name)] == nil { keyOf[norm(name)] = key }
            if existing[f.key] != nil { origin[key] = f.key }
            else if let ek = existingByName[norm(name)] { origin[key] = ek }
            var apps: [String] = []
            for a in split(f.apps).compactMap(icon) where placed.insert(a).inserted {
                if widgets.contains(a) { stray.append(a) } else { apps.append(a) }
            }
            let cap = max(limits.folderPageApps, 1)
            let pages = stride(from: 0, to: apps.count, by: cap).map { Array(apps[$0..<min($0 + cap, apps.count)]) }
            folders[key] = PresetFolder(name: name.isEmpty ? "Folder" : String(name.prefix(60)), pages: pages)
        }
        let listed = Set(origin.values)

        // every icon the plan puts somewhere, so kept folders can leave it out
        let explicit = placed.union(split(plan.dock + plan.pages.joined()).compactMap(icon))

        // 2. existing folders the plan uses without listing them
        func keep(_ fk: String) -> String? {
            let key = "keep-" + fk
            if folders[key] == nil {
                guard let f = existing[fk] else { return nil }
                let pages = f.pages.map { $0.filter { !explicit.contains($0) && !placed.contains($0) } }.filter { !$0.isEmpty }
                guard !pages.isEmpty else { return nil }
                folders[key] = PresetFolder(name: f.name, pages: pages)
                origin[key] = fk
                placed.formUnion(pages.joined())
            }
            return key
        }
        func token(_ t: String) -> String? {
            var k: String?
            if let pk = keyOf[t] { k = pk }
            else if known.contains(t) { k = t }
            else if existing[t] != nil { k = keep(t) }
            else if let pk = keyOf[norm(t)] { k = pk }
            else if let ek = existingByName[norm(t)], !listed.contains(ek) { k = keep(ek) }
            else { k = byName[norm(t)] }
            guard let k, placed.insert(k).inserted else { return nil }
            return k
        }

        var dock: [String] = []
        for t in split(plan.dock) {
            guard let k = token(t) else { continue }
            if widgets.contains(k) { stray.append(k) } else { dock.append(k) }
        }
        var pages = plan.pages.map { split($0).compactMap(token) }

        // 3. what the plan forgot goes back to where it was
        func putBack(_ k: String, dockIndex: Int?, page: Int?, index: Int) {
            if let i = dockIndex, dock.count < limits.dockMax, !widgets.contains(k) {
                dock.insert(k, at: min(i, dock.count))
                return
            }
            let p = page ?? 0
            while pages.count <= p { pages.append([]) }
            pages[p].insert(k, at: min(index, pages[p].count))
        }
        let placedFolders = Set(dock + pages.joined()).filter { folders[$0] != nil }
        let outKeyOf = Dictionary(origin.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        func restore(_ t: String) -> String? {
            if existing[t] != nil {
                if let k = outKeyOf[t] { return placedFolders.contains(k) ? nil : k } // listed or kept
                return keep(t)
            }
            return placed.insert(t).inserted ? t : nil
        }
        for (i, t) in layout.dock.enumerated() {
            if let k = restore(t) { placed.insert(k); putBack(k, dockIndex: i, page: nil, index: 0) }
        }
        for (p, page) in layout.pages.enumerated() {
            for (i, t) in page.enumerated() {
                if let k = restore(t) { placed.insert(k); putBack(k, dockIndex: nil, page: p, index: i) }
            }
        }
        // forgotten folder apps go back into their folder if it is still there
        for (fk, f) in existing {
            guard let key = outKeyOf[fk], folders[key] != nil else { continue }
            for a in f.pages.joined() where placed.insert(a).inserted {
                if folders[key]!.pages.isEmpty || folders[key]!.pages[folders[key]!.pages.count - 1].count >= max(limits.folderPageApps, 1) {
                    folders[key]!.pages.append([])
                }
                folders[key]!.pages[folders[key]!.pages.count - 1].append(a)
            }
        }

        if dock.count > limits.dockMax {
            let extra = Array(dock[limits.dockMax...])
            dock.removeLast(dock.count - limits.dockMax)
            if pages.isEmpty { pages = [[]] }
            pages[0].insert(contentsOf: extra, at: 0)
        }
        let onScreen = Set(dock + pages.joined())
        let unplaced = folders.keys.filter { !onScreen.contains($0) }.sorted()
        for k in stray + unplaced { // duplicates are dropped by resolve
            if pages.isEmpty { pages = [[]] }
            pages[pages.count - 1].append(k)
        }
        let target = Arrangement(dock: dock, pages: pages, folders: folders)
        let short = Dictionary(uniqueKeysWithValues: real.map { ($0.value, $0.key) })
        return PresetMapper.resolve(target, onto: current, ref: { short[$0] }, folderCapacity: limits.folderPageApps)
    }
}
