import Foundation
import Testing

@testable import AmonDin

/// Stand-ins for the commands: each call is written down, and nothing else happens.
@MainActor private final class Bench {
    let dir = FileManager.default.temporaryDirectory.appending(path: "amon-din-\(UUID().uuidString)")
    let panel: Panel
    let nardol = Catalog.Card(id: "nardol-4090", host: "nardol", card: "4090", games: true, note: nil, fallback: "muse", models: [])
    let a4000 = Catalog.Card(id: "edoras-a4000", host: "edoras", card: "A4000", games: false, note: "Reads sheets", fallback: "small", models: [])

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        panel = Panel(tools: Tools(folder: dir))
        for tool in ["amon-din", "amon-din-seat"] { try fake(tool, "true") }
        try fake("amon-din-seats", "echo '{}'", quiet: true)
        // Like the real one: another plan than the agreed one is printed, not done.
        try fake("amon-din-scene", "cat '\(dir.path)/plan'; [ $1 = preview ] && exit; [ \"$AGREED\" = \"$(cat '\(dir.path)/plan')\" ] || exit 3; echo applied >> '\(dir.path)/calls'")
        try plan("nardol 4090: play")
    }
    deinit { try? FileManager.default.removeItem(at: dir) }

    func fake(_ name: String, _ body: String, quiet: Bool = false) throws {
        let log = quiet ? "" : "echo \"\(name) $* yes=$YES\" >> '\(dir.path)/calls'\n"
        let file = dir.appending(path: name)
        try "#!/bin/sh\n\(log)\(body)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    func plan(_ text: String) throws { try text.write(to: dir.appending(path: "plan"), atomically: true, encoding: .utf8) }
    var calls: [String] { ((try? String(contentsOf: dir.appending(path: "calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    func set(_ id: String, _ json: String) throws { panel.reading.seats[id] = try JSONDecoder().decode(Seat.self, from: Data(json.utf8)) }
    /// Waits for the running commands to end.
    func settle() async throws {
        for _ in 0..<500 {
            try await Task.sleep(for: .milliseconds(10))
            if panel.busy.isEmpty { return }
        }
        Issue.record("a command never ended")
    }
}

@MainActor @Test func playAsksOnlyOverATrainingRun() async throws {
    let b = try Bench()
    try b.set("nardol-4090", #"{"mode":"serving","profile":"muse"}"#)
    b.panel.play(b.nardol)
    try await b.settle()
    // Without an answer of ours, the command still asks if it finds a run.
    #expect(b.calls == ["amon-din nardol-4090 yes="] && b.panel.question == nil)

    try b.set("nardol-4090", #"{"mode":"training","managed":true,"name":"recaps"}"#)
    b.panel.play(b.nardol)
    #expect(b.calls.count == 1 && b.panel.question?.text.contains("recaps is training") == true)
    b.panel.question?.go()
    try await b.settle()
    #expect(b.calls.last == "amon-din nardol-4090 yes=1")
}

@MainActor @Test func asksBeforeWhatOthersWouldNotice() async throws {
    let b = try Bench()
    b.panel.free(b.a4000)
    b.panel.endGame(b.nardol)
    #expect(b.calls.isEmpty && b.panel.question != nil)
    b.panel.question = nil
    b.panel.free(b.nardol)
    try await b.settle()
    b.panel.endGame(b.nardol)
    b.panel.question?.go()
    try await b.settle()
    #expect(b.calls == ["amon-din-seat nardol-4090 free yes=", "amon-din-seat nardol-4090 end-game yes="])
}

@MainActor @Test func aSceneAsksAgainWhenTheCardsChanged() async throws {
    let b = try Bench()
    b.panel.askScene("game-night", "Game night")
    try await b.settle()
    let first = try #require(b.panel.question)
    try b.plan("nardol 4090: play\n\nThis stops someone's model.")
    first.go()
    try await b.settle()
    #expect(!b.calls.contains("applied") && b.panel.question?.text.contains("This stops") == true)
    b.panel.question?.go()
    try await b.settle()
    #expect(b.calls.last == "applied" && b.panel.notes.map(\.text) == ["Game night is on."])
}

@MainActor @Test func anOpenQuestionIsNotSwappedForAnother() async throws {
    let b = try Bench()
    b.panel.askScene("game-night", "Game night")
    b.panel.endGame(b.nardol)
    let open = b.panel.question?.id
    try await b.settle()
    #expect(open != nil && b.panel.question?.id == open)
}

@MainActor @Test func saysWhatTheCommandSaid() async throws {
    let b = try Bench()
    b.panel.catalog = Catalog(cards: [b.nardol], labels: ["muse": "Muse 30B", "muse-old": "Old Muse"])
    let muse = Catalog.Model(name: "muse", label: "Muse 30B", summary: "", engine: "")
    // It ended well, but the model is only noted for later.
    try b.fake("amon-din-seat", "echo 'nardol-4090: serve muse...'; echo 'recorded muse; a game is on'")
    b.panel.serve(muse, on: b.nardol)
    try await b.settle()
    #expect(b.panel.notes.map(\.text) == ["recorded Muse 30B; a game is on"])
    // Cancelled in the command's own question.
    try b.fake("amon-din", "echo 'recaps keeps training; not starting a game.' >&2")
    b.panel.play(b.nardol)
    try await b.settle()
    #expect(b.panel.notes.map(\.text) == ["recaps keeps training; not starting a game."])
    // OpenCode did not move.
    try b.fake("amon-din-scene", "echo 'OpenCode moves there once it serves a model.' >&2; exit 1")
    b.panel.useForOpencode(b.nardol)
    try await b.settle()
    #expect(b.panel.notes.last?.trouble == true && b.panel.notes.last?.text.hasPrefix("OpenCode moves there once") == true)
}

@MainActor @Test func troubleStaysAndASceneListsAllOfIt() async throws {
    let b = try Bench()
    try b.fake("amon-din-scene", "[ $1 = preview ] && echo plan && exit; echo 'nardol 4090: no'; printf 'nardol 4090: why\\nerelas 3090: because\\n' >&2; exit 1")
    b.panel.askScene("game-night", "Game night")
    try await b.settle()
    b.panel.question?.go()
    b.panel.question = nil
    try await b.settle()
    b.panel.keep(b.a4000, "2h")
    try await b.settle()
    #expect(b.panel.notes.first?.text == "Game night: not everything worked.\nnardol 4090: why\nerelas 3090: because")
    b.panel.saveScene("  ")
    #expect(!b.calls.contains { $0.contains("save") })
}

@MainActor @Test func showsTheSuggestionWhileThereIsOne() async throws {
    let b = try Bench()
    try b.fake("amon-din-scene", "[ $1 = suggestion ] && grep -q seats \"$2\" && echo 'Suggested: Coding on edoras 3090'", quiet: true)
    try b.fake("amon-din-seats", "echo '{\"seats\":{}}'", quiet: true)
    await b.panel.refresh()
    #expect(b.panel.suggestion == "Suggested: Coding on edoras 3090")
    try b.fake("amon-din-scene", "true", quiet: true)
    await b.panel.refresh()
    #expect(b.panel.suggestion == nil)
}

@MainActor @Test func tellsWhenTheLastCommandEnded() async throws {
    let b = try Bench()
    try b.fake("amon-din-seat", "sleep 0.2; echo no >&2; exit 1")
    var trouble: [String] = []
    b.panel.idle = { trouble = b.panel.notes.filter(\.trouble).map(\.text) }
    b.panel.keep(b.nardol, "2h")
    try await b.settle()
    // Quitting waits for this, and by then the failure has to be known.
    #expect(trouble == ["no"])
}

@MainActor @Test func oneActionAtATimeAndFailuresAreShown() async throws {
    let b = try Bench()
    try b.fake("amon-din-seat", "sleep 0.3; echo 'a job has the card' >&2; exit 1")
    b.panel.keep(b.nardol, "2h")
    b.panel.keep(b.nardol, "8h")
    try await b.settle()
    #expect(b.calls == ["amon-din-seat nardol-4090 keep 2h yes="])
    #expect(b.panel.notes.map(\.text) == ["a job has the card"] && b.panel.notes[0].trouble)
}
