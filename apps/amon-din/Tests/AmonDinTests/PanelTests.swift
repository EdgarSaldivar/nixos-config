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
        for tool in ["amon-din", "amon-din-serve", "amon-din-seat"] { try fake(tool, "true") }
        try fake("amon-din-seats", "echo '{}'", quiet: true)
        try fake("amon-din-scene", "[ \"$1\" != preview ] || cat '\(dir.path)/plan'")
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
    #expect(b.calls == ["amon-din  yes="] && b.panel.question == nil)

    try b.set("nardol-4090", #"{"mode":"training","managed":true,"name":"recaps"}"#)
    b.panel.play(b.nardol)
    #expect(b.calls.count == 1 && b.panel.question?.text.contains("recaps is training") == true)
    b.panel.question?.go()
    try await b.settle()
    #expect(b.calls.last == "amon-din  yes=1")
}

@MainActor @Test func asksBeforeWhatOthersWouldNotice() async throws {
    let b = try Bench()
    b.panel.free(b.a4000)
    b.panel.endGame(b.nardol)
    #expect(b.calls.isEmpty && b.panel.question != nil)
    b.panel.question = nil
    b.panel.free(b.nardol)
    try await b.settle()
    #expect(b.calls == ["amon-din-seat nardol-4090 free yes="])
}

@MainActor @Test func aSceneAsksAgainWhenTheCardsChanged() async throws {
    let b = try Bench()
    b.panel.askScene("game-night", "Game night")
    try await b.settle()
    let first = try #require(b.panel.question)
    try b.plan("nardol 4090: play\n\nThis stops someone's model.")
    first.go()
    try await b.settle()
    #expect(!b.calls.contains { $0.contains("apply") } && b.panel.question?.text.contains("This stops") == true)
    b.panel.question?.go()
    for _ in 0..<300 where !b.calls.contains("amon-din-scene apply game-night yes=") { try await Task.sleep(for: .milliseconds(10)) }
    #expect(b.calls.last == "amon-din-scene apply game-night yes=")
}

@MainActor @Test func oneActionAtATimeAndFailuresAreShown() async throws {
    let b = try Bench()
    try b.fake("amon-din-seat", "sleep 0.3; echo 'a job has the card' >&2; exit 1")
    b.panel.keep(b.nardol, "2h")
    b.panel.keep(b.nardol, "8h")
    try await b.settle()
    #expect(b.calls == ["amon-din-seat nardol-4090 keep 2h yes="])
    #expect(b.panel.trouble && b.panel.message == "a job has the card")
}
