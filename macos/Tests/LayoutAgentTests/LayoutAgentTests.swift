import Foundation
import LayoutPresets
import Testing
@testable import LayoutAgent

private let limits = AgentLimits(dockMax: 4, pageCells: 24, folderPageApps: 3, maxPages: 15)

private func current() -> (Arrangement, (String) -> AgentIcon?) {
    var a = Arrangement(dock: ["r-phone", "r-mail"], pages: [["r-social", "r-maps", "r-widget"], ["r-notes"]])
    a.folders["r-social"] = PresetFolder(name: "Social", pages: [["r-chat", "r-pics"]])
    let names = ["r-phone": "Phone", "r-mail": "Mail", "r-maps": "Maps", "r-notes": "Notes",
                 "r-chat": "Chat", "r-pics": "Pics", "r-widget": "Weather"]
    return (a, { id in
        guard let n = names[id] else { return nil }
        return AgentIcon(id: "", name: n, kind: id == "r-widget" ? .widget : .app, cells: id == "r-widget" ? 8 : 1)
    })
}

private func allIcons(_ a: Arrangement) -> [String] {
    (a.dock + a.pages.joined() + a.folders.values.flatMap { $0.pages.joined() }).filter { a.folders[$0] == nil }
}

@Test func describeUsesShortIds() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    #expect(d.layout.dock == ["a1", "a2"])
    #expect(d.layout.pages == [["F1", "a5", "w1"], ["a6"]])
    #expect(d.layout.folders["F1"] == PresetFolder(name: "Social", pages: [["a3", "a4"]]))
    #expect(d.real["w1"] == "r-widget")
    #expect(d.icons.count == 7)
    let text = AgentPrompt.user(icons: d.icons, layout: d.layout, request: " group them ")
    #expect(text.contains("w1=Weather (widget, 8 cells)"))
    #expect(text.contains("Page 1: F1=[folder \"Social\"], a5=Maps"))
    #expect(text.contains("Folder F1 \"Social\": a3=Chat, a4=Pics"))
    #expect(text.hasSuffix("Request: group them\n"))
}

@Test func applyMapsBackAndKeepsEveryIcon() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    // the model moves Maps into the Dock, renames nothing, forgets Notes,
    // invents an id and repeats Mail
    let plan = AgentPlan(summary: "ok", dock: ["a1", "a2", "a5"],
                         pages: [["F1", "w1", "a2", "zz9"]],
                         folders: [.init(key: "F1", name: "Social", apps: ["a3", "a4"])])
    let out = AgentMapper.apply(plan, onto: a, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
    #expect(out.dock == ["r-phone", "r-mail", "r-maps"])
    #expect(out.pages[0] == ["r-social", "r-widget"])
    #expect(out.pages[1] == ["r-notes"]) // forgotten: back where it was
    #expect(out.folders["r-social"]?.pages == [["r-chat", "r-pics"]])
    #expect(allIcons(out).sorted() == allIcons(a).sorted())
}

@Test func applyFixesWidgetsDockOverflowAndUnplacedFolders() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    let plan = AgentPlan(summary: "", dock: ["w1", "a1", "a2", "a5", "a6", "a3"],
                         pages: [["F1"]],
                         folders: [.init(key: "F1", name: "Tools", apps: ["a4", "w1"]),
                                   .init(key: "F9", name: "Lost", apps: ["a3"])])
    let out = AgentMapper.apply(plan, onto: a, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
    #expect(out.dock == ["r-phone", "r-mail", "r-maps", "r-notes"])
    #expect(!out.dock.contains("r-widget"))
    // Chat (a3) is both in the Dock and in a folder: the folder wins, and the
    // folder that was not placed goes to the last page
    let lost = out.folders.first { $0.value.name == "Lost" }
    #expect(lost?.value.pages == [["r-chat"]])
    #expect(out.pages[0].contains(lost?.key ?? "-"))
    #expect(out.pages[0].contains("r-widget"))
    #expect(out.folders.values.allSatisfy { !$0.pages.joined().contains("r-widget") })
    #expect(allIcons(out).sorted() == allIcons(a).sorted())
}

@Test func folderPagesAreSplitByCapacity() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    let plan = AgentPlan(summary: "", dock: [], pages: [["F1", "w1"]],
                         folders: [.init(key: "F1", name: "All", apps: ["a1", "a2", "a3", "a4", "a5", "a6"])])
    let out = AgentMapper.apply(plan, onto: a, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
    let f = out.folders.values.first { $0.name == "All" }
    #expect(f?.pages.map(\.count) == [3, 3])
    #expect(out.dock.isEmpty)
}

@Test func smallModelMistakesAreForgiven() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    // names instead of ids, two ids in one string, an existing folder used
    // without being listed, a new folder that is not placed
    let plan = AgentPlan(summary: "", dock: ["a1", "Mail"], pages: [["F1", "Maps, w1"]],
                         folders: [.init(key: "N1", name: "Work", apps: ["Notes"])])
    let out = AgentMapper.apply(plan, onto: a, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
    #expect(out.dock == ["r-phone", "r-mail"])
    #expect(out.folders["r-social"]?.pages == [["r-chat", "r-pics"]])
    let work = out.folders.first { $0.value.name == "Work" }
    #expect(work?.value.pages == [["r-notes"]])
    #expect(out.pages.joined().map { $0 } == ["r-social", "r-maps", "r-widget", work?.key ?? "-"])
}

@Test func omittedFoldersAndIconsStayInPlace() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    let plan = AgentPlan(summary: "", dock: ["a2"], pages: [["a5"]], folders: [])
    let out = AgentMapper.apply(plan, onto: a, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
    #expect(out.dock == ["r-phone", "r-mail"])
    #expect(out.pages[0] == ["r-social", "r-maps", "r-widget"])
    #expect(out.pages[1] == ["r-notes"])
    #expect(out.folders["r-social"]?.pages == [["r-chat", "r-pics"]])
}

@Test func editsBecomeACompletePlan() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    // Maps and Notes into a new folder "Work" (by id and by name), Chat out
    // of Social into the Dock, Pics to page 2, Social renamed, a bad move
    let edits = AgentEdits(summary: "s", moves: [
        .init(item: "a5", destination: .folder, folder: "Work"),
        .init(item: "Notes", destination: .folder, folder: "work"),
        .init(item: "a3", destination: .dock),
        .init(item: "a4", destination: .page, page: 2),
        .init(item: "w1", destination: .folder, folder: "Work"),
        .init(item: "zz", destination: .dock),
    ], renames: [.init(folder: "F1", name: "Friends")])
    let plan = edits.plan(from: d.layout, icons: d.icons)
    // Social is left empty, so it disappears
    #expect(plan.folders == [.init(key: "N1", name: "Work", apps: ["a5", "a6"])])
    #expect(plan.dock == ["a1", "a2", "a3"])
    #expect(plan.pages == [["N1", "w1"], ["a4"]])
    let out = AgentMapper.apply(plan, onto: a, layout: d.layout, icons: d.icons, real: d.real, limits: limits)
    #expect(allIcons(out).sorted() == allIcons(a).sorted())
    #expect(out.folders.values.contains { $0.name == "Work" && $0.pages == [["r-maps", "r-notes"]] })
    #expect(out.folders["r-social"] == nil)
}

@Test func editsRenameAndKeepFolders() {
    let (a, icon) = current()
    let d = AgentMapper.describe(a, icon: icon)
    let edits = AgentEdits(summary: "", moves: [.init(item: "a5", destination: .folder, folder: "Social")],
                           renames: [.init(folder: "Social", name: "Friends")])
    let plan = edits.plan(from: d.layout, icons: d.icons)
    #expect(plan.folders == [.init(key: "F1", name: "Friends", apps: ["a3", "a4", "a5"])])
    // a rename onto the name of another folder is ignored
    let twice = AgentEdits(summary: "", moves: [.init(item: "a5", destination: .folder, folder: "Work")],
                           renames: [.init(folder: "F1", name: "Work")])
    #expect(twice.plan(from: d.layout, icons: d.icons).folders.map(\.name) == ["Social", "Work"])
    #expect(plan.pages == [["F1", "w1"], ["a6"]])
}

@Test func parseAcceptsFencedJSON() throws {
    let text = "Here it is:\n```json\n{\"summary\":\"s\",\"dock\":[],\"pages\":[[\"a1\"]],\"folders\":[]}\n```"
    let p = try AgentPlan.parse(text)
    #expect(p.pages == [["a1"]])
    #expect(throws: AgentError.badAnswer) { try AgentPlan.parse("no json here") }
}

@Test func providerRequestsAreWellFormed() throws {
    let models: [CloudProvider: String] = [.anthropic: "claude-opus-5-5", .openai: "some-model", .gemini: "gemini-x-flash"]
    for p in CloudProvider.allCases {
        let r = try p.request(key: "k", model: models[p]!, system: "sys", user: "usr")
        #expect(r.httpMethod == "POST")
        let body = try JSONSerialization.jsonObject(with: r.httpBody!) as! [String: Any]
        switch p {
        case .anthropic:
            #expect(r.value(forHTTPHeaderField: "x-api-key") == "k")
            #expect(body["model"] as? String == "claude-opus-5-5")
            #expect((body["output_config"] as? [String: Any])?["effort"] as? String == "medium")
        case .openai:
            #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer k")
            #expect(body["instructions"] as? String == "sys")
        case .gemini:
            #expect(r.url!.absoluteString.hasSuffix("models/gemini-x-flash:generateContent"))
            #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == "k")
        }
        // no model is preset: the user has to pick one
        #expect(throws: AgentError.missingModel) { try p.request(key: "k", model: " ", system: "", user: "") }
    }
    // older Claude models get no effort or fallbacks
    let old = try CloudProvider.anthropic.request(key: "k", model: "claude-haiku-4-5", system: "", user: "")
    let body = try JSONSerialization.jsonObject(with: old.httpBody!) as! [String: Any]
    #expect(body["fallbacks"] == nil)
    #expect(old.value(forHTTPHeaderField: "anthropic-beta") == nil)
}

@Test func modelListsAreRead() throws {
    let g = CloudProvider.gemini.modelsRequest(key: "k")
    #expect(g.url!.host == "generativelanguage.googleapis.com")
    #expect(g.value(forHTTPHeaderField: "x-goog-api-key") == "k")
    let gemini = Data(#"{"models":[{"name":"models/gemini-b-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/text-embedding-9","supportedGenerationMethods":["embedContent"]},{"name":"models/gemini-a-pro","supportedGenerationMethods":["generateContent","countTokens"]}]}"#.utf8)
    #expect(try CloudProvider.gemini.modelNames(from: gemini, status: 200) == ["gemini-a-pro", "gemini-b-flash"])
    let openai = Data(#"{"data":[{"id":"gpt-z"},{"id":"text-embedding-3-large"},{"id":"whisper-1"}]}"#.utf8)
    #expect(try CloudProvider.openai.modelNames(from: openai, status: 200) == ["gpt-z"])
    let anthropic = Data(#"{"data":[{"id":"claude-b"},{"id":"claude-a"}]}"#.utf8)
    #expect(try CloudProvider.anthropic.modelNames(from: anthropic, status: 200) == ["claude-a", "claude-b"])
    let bad = Data(#"{"error":{"code":400,"message":"API key not valid."}}"#.utf8)
    #expect(throws: AgentError.http(400, "API key not valid.")) { try CloudProvider.gemini.modelNames(from: bad, status: 400) }
}

@Test func keysAreRecognised() {
    #expect(CloudProvider.gemini.looksLikeKey("  AIzaSyA1234567890abcdefghij\n"))
    #expect(!CloudProvider.gemini.looksLikeKey("sk-ant-api03-1234567890abcdef"))
    #expect(CloudProvider.anthropic.looksLikeKey("sk-ant-api03-1234567890abcdef"))
    #expect(!CloudProvider.openai.looksLikeKey("sk-short"))
}

@Test func providerRepliesAreRead() throws {
    let plan = #"{\"summary\":\"s\",\"dock\":[],\"pages\":[],\"folders\":[]}"#
    let anthropic = Data(#"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"\#(plan)"}]}"#.utf8)
    #expect(try CloudProvider.anthropic.text(from: anthropic, status: 200).contains("summary"))
    let refused = Data(#"{"stop_reason":"refusal","content":[]}"#.utf8)
    #expect(throws: AgentError.refused) { try CloudProvider.anthropic.text(from: refused, status: 200) }
    let openai = Data(#"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"\#(plan)"}]}]}"#.utf8)
    #expect(try CloudProvider.openai.text(from: openai, status: 200).contains("summary"))
    let gemini = Data(#"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"\#(plan)"}]}}]}"#.utf8)
    #expect(try CloudProvider.gemini.text(from: gemini, status: 200).contains("summary"))
    let bad = Data(#"{"error":{"message":"invalid x-api-key"}}"#.utf8)
    #expect(throws: AgentError.http(401, "invalid x-api-key")) { try CloudProvider.anthropic.text(from: bad, status: 401) }
}
