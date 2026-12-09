import Foundation
import LayoutPresets

/// A short answer for small on-device models: instead of writing the whole
/// layout again, the model lists only the moves (and folder renames) that
/// carry out the request. `plan(from:icons:)` applies them to the current
/// layout and gives a complete plan for `AgentMapper.apply`.
public struct AgentEdits: Codable, Sendable, Equatable {
    public struct Move: Codable, Sendable, Equatable {
        public enum Destination: String, Codable, Sendable { case dock, page, folder }
        public var item: String
        public var destination: Destination
        public var page: Int // 1-based, for .page
        public var folder: String // folder name or key, for .folder

        public init(item: String, destination: Destination, page: Int = 1, folder: String = "") {
            self.item = item
            self.destination = destination
            self.page = page
            self.folder = folder
        }
    }

    public struct Rename: Codable, Sendable, Equatable {
        public var folder: String // key or current name
        public var name: String

        public init(folder: String, name: String) {
            self.folder = folder
            self.name = name
        }
    }

    public var summary: String
    public var moves: [Move]
    public var renames: [Rename]

    public init(summary: String, moves: [Move], renames: [Rename] = []) {
        self.summary = summary
        self.moves = moves
        self.renames = renames
    }

    private static func norm(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'[]"))).lowercased()
    }

    /// The moves applied to `layout` (the short-id layout from
    /// `AgentMapper.describe`). Moves that make no sense are skipped.
    public func plan(from layout: Arrangement, icons: [AgentIcon]) -> AgentPlan {
        let known = Set(icons.map(\.id))
        let widgets = Set(icons.filter { $0.kind == .widget }.map(\.id))
        var byName: [String: String] = [:]
        var clash = Set<String>()
        for i in icons {
            let n = Self.norm(i.name)
            if byName[n] != nil { clash.insert(n) } else { byName[n] = i.id }
        }
        for n in clash { byName[n] = nil }

        var dock = layout.dock
        var pages = layout.pages
        var order = layout.folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var names = layout.folders.mapValues(\.name)
        var apps = layout.folders.mapValues { $0.pages.joined().map { $0 } }

        func folderKey(_ t: String) -> String? {
            let t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if names[t] != nil { return t }
            let n = Self.norm(t.hasPrefix("folder ") ? String(t.dropFirst(7)) : t)
            return order.first { Self.norm(names[$0]!) == n }
        }
        func item(_ t: String) -> String? {
            let t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if known.contains(t) { return t }
            if let k = folderKey(t) { return k }
            return byName[Self.norm(t)]
        }
        /// Takes an item out of the layout and says where it was on screen
        /// (for an app in a folder: where its folder is).
        func remove(_ id: String) -> (dock: Int?, page: Int, index: Int) {
            if let i = dock.firstIndex(of: id) { dock.remove(at: i); return (i, 0, 0) }
            for p in pages.indices {
                if let i = pages[p].firstIndex(of: id) { pages[p].remove(at: i); return (nil, p, i) }
            }
            for k in order {
                guard let i = apps[k]?.firstIndex(of: id) else { continue }
                apps[k]!.remove(at: i)
                if let d = dock.firstIndex(of: k) { return (d, 0, 0) }
                for p in pages.indices {
                    if let j = pages[p].firstIndex(of: k) { return (nil, p, j + 1) }
                }
            }
            return (nil, max(pages.count - 1, 0), pages.last?.count ?? 0)
        }

        var newFolders = 0
        for m in moves {
            guard let id = item(m.item) else { continue }
            switch m.destination {
            case .dock:
                guard !widgets.contains(id) else { continue }
                _ = remove(id)
                dock.append(id)
            case .page:
                _ = remove(id)
                let p = min(max(m.page, 1), 50) - 1
                while pages.count <= p { pages.append([]) }
                pages[p].append(id)
            case .folder:
                // only apps go in folders
                guard known.contains(id), !widgets.contains(id) else { continue }
                let name = m.folder.trimmingCharacters(in: .whitespacesAndNewlines)
                if let k = folderKey(name) {
                    guard apps[k]?.contains(id) == false else { continue }
                    _ = remove(id)
                    apps[k]!.append(id)
                } else {
                    guard !name.isEmpty else { continue }
                    let at = remove(id)
                    newFolders += 1
                    let k = "N\(newFolders)"
                    order.append(k)
                    names[k] = String(name.prefix(60))
                    apps[k] = [id]
                    // the new folder takes the place of its first app
                    if let d = at.dock { dock.insert(k, at: min(d, dock.count)) } else {
                        while pages.count <= at.page { pages.append([]) }
                        pages[at.page].insert(k, at: min(at.index, pages[at.page].count))
                    }
                }
            }
        }
        for r in renames {
            let name = r.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let k = folderKey(r.folder) else { continue }
            // small models like to rename a second folder to the name of the
            // one they just created: two folders never share a name
            guard !order.contains(where: { $0 != k && Self.norm(names[$0]!) == Self.norm(name) }) else { continue }
            names[k] = String(name.prefix(60))
        }
        // folders left empty disappear
        let empty = Set(order.filter { apps[$0]?.isEmpty ?? true })
        dock.removeAll(where: empty.contains)
        for p in pages.indices { pages[p].removeAll(where: empty.contains) }
        let folders = order.filter { !empty.contains($0) }.map {
            AgentPlan.PlanFolder(key: $0, name: names[$0]!, apps: apps[$0]!)
        }
        return AgentPlan(summary: summary, dock: dock, pages: pages, folders: folders)
    }
}

extension AgentPrompt {
    /// Instructions for small models that answer with moves (`AgentEdits`).
    public static func editSystem(limits l: AgentLimits, language: String) -> String {
        """
        You help rearrange the Home Screen of an iPhone. You receive the current layout and a request from the user. \
        Answer with the moves that carry out the request.

        In the layout every app is written as id=Name, for example a7=Mail. Folders have keys F1, F2...

        Rules:
        - moves: each move takes one app, widget or folder (item: its id) to a destination: \
        dock, page (with its page number) or folder (with the folder name). A folder name that does not exist yet \
        creates a new folder.
        - Only apps can go inside a folder. The Dock holds at most \(l.dockMax) items and no widgets.
        - renames: to rename a folder, give its key and the new name.
        - Include only the moves the request asks for. Everything else stays where it is.
        - summary: one short sentence in \(language) that says what you changed.
        """
    }
}
