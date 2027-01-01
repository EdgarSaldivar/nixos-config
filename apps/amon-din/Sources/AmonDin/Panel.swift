import AppKit
import Observation

/// Runs the same commands the menu runs. This app adds no way to change a card.
struct Tools: Sendable {
    /// AMON_DIN_TOOLS points a development build at commands not installed yet.
    var folder = ProcessInfo.processInfo.environment["AMON_DIN_TOOLS"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".nix-profile/bin")

    struct Result: Sendable { var ok: Bool; var out: Data; var said: String }

    func run(_ tool: String, _ args: [String] = [], yes: Bool = false) async -> Result {
        let path = folder.appending(path: tool)
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), out = Pipe(), err = Pipe()
                p.executableURL = path
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["QUIET"] = "1" // say it here, not in an alert of its own
                if yes { env["YES"] = "1" }
                p.environment = env
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    done.resume(returning: Result(ok: false, out: Data(), said: "\(tool) is not installed. Update Amon Dîn's packages."))
                    return
                }
                // Both pipes are read at once: a full one would block the command.
                nonisolated(unsafe) var said = Data()
                let group = DispatchGroup()
                DispatchQueue.global().async(group: group) { said = err.fileHandleForReading.readDataToEndOfFile() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                let lines = String(decoding: data + said, as: UTF8.self).split(separator: "\n")
                done.resume(returning: Result(ok: p.terminationStatus == 0, out: data, said: lines.last.map(String.init) ?? ""))
            }
        }
    }
}

struct Question: Identifiable {
    let id = UUID()
    var title: String
    var text: String
    var yes: String
    var go: @MainActor () -> Void
}

@MainActor @Observable
final class Panel {
    var catalog = Catalog()
    var reading = Reading()
    var scenes: [(id: String, scene: Scene)] = []
    var opencode = "nardol-4090"
    var selected = "nardol-4090"
    var question: Question?
    var message: String?
    var trouble = false
    var busy: [String: String] = [:] // card or scene -> what is happening to it
    /// Watts of the last half hour, for the small curve. Kept only while open.
    var watts: [String: [Double]] = [:]
    var loaded = false

    let tools: Tools
    init(tools: Tools = Tools()) { self.tools = tools }

    var card: Catalog.Card? { catalog.cards.first { $0.id == selected } }
    func seat(_ id: String) -> Seat? { reading.seats[id] }

    func start() async {
        let r = await tools.run("amon-din-seats", ["--catalog"])
        guard r.ok, let c = try? JSONDecoder().decode(Catalog.self, from: r.out) else {
            say(r.ok ? "Amon Dîn's packages are older than this app. Update them." : r.said, trouble: true)
            loaded = true
            return
        }
        catalog = c
        await readScenes()
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func refresh() async {
        let r = await tools.run("amon-din-seats", ["--json"])
        if r.ok, let new = try? JSONDecoder().decode(Reading.self, from: r.out) {
            reading = new
            for (id, s) in new.seats {
                if let w = s.watts { watts[id] = Array(((watts[id] ?? []) + [w]).suffix(180)) }
            }
        }
        loaded = true
        // The menu's own settings file; this app only reads it.
        let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/amon-din/config")
        let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n") ?? []
        opencode = lines.last { $0.hasPrefix("opencode_card=") }.map { String($0.dropFirst(14)) } ?? "nardol-4090"
    }

    func readScenes() async {
        let r = await tools.run("amon-din-scene", ["list"])
        let all = (try? JSONDecoder().decode([String: Scene].self, from: r.out)) ?? [:]
        scenes = all.map { ($0.key, $0.value) }.sorted { ($0.scene.saved ? 1 : 0, $0.scene.name) < ($1.scene.saved ? 1 : 0, $1.scene.name) }
    }

    func say(_ text: String, trouble: Bool = false) {
        message = text.isEmpty ? nil : text
        self.trouble = trouble
    }

    private func act(_ key: String, _ doing: String, _ tool: String, _ args: [String], yes: Bool = false, done: String? = nil) {
        guard busy[key] == nil else { return }
        busy[key] = doing
        say("")
        Task {
            let r = await tools.run(tool, args, yes: yes)
            busy[key] = nil
            say(r.ok ? (done ?? r.said) : (r.said.isEmpty ? "That did not work." : r.said), trouble: !r.ok)
            await refresh()
        }
    }

    // MARK: one card

    func serve(_ model: Catalog.Model, on card: Catalog.Card) {
        act(card.id, "Loading \(model.label)…", "amon-din-seat", [card.id, "serve", model.name], done: "\(card.title) serves \(model.label).")
    }

    func free(_ card: Catalog.Card) {
        let go: @MainActor () -> Void = { self.act(card.id, "Freeing…", "amon-din-seat", [card.id, "free"], done: "\(card.title) is free, and stays free after a restart.") }
        guard let note = card.note else { return go() }
        question = Question(title: "Free \(card.title)?", text: "\(note). That stops until a model is back here.", yes: "Free it", go: go)
    }

    func play(_ card: Catalog.Card) {
        let s = seat(card.id)
        let go: @MainActor (Bool) -> Void = { yes in self.act(card.id, "Getting \(card.host) ready…", "amon-din", [], yes: yes, done: "\(card.host) is ready to play.") }
        if s?.mode == "training", s?.managed == true {
            question = Question(title: "Play on \(card.host)?", text: "\(s?.name ?? "A run") is training there. It saves first, which can take 15 minutes, and carries on after the game.", yes: "Save and play") { go(true) }
        } else { go(false) }
    }

    func endGame(_ card: Catalog.Card) {
        question = Question(title: "End the game on \(card.host)?", text: "This disconnects anyone who is playing. The card goes back to its model, or to training that was waiting.", yes: "End the game") {
            self.act(card.id, "Ending the game…", "amon-din-serve", [], done: "The game on \(card.host) has ended.")
        }
    }

    func keep(_ card: Catalog.Card, _ time: String) { act(card.id, "Setting the time…", "amon-din-seat", [card.id, "keep", time]) }

    func training(_ card: Catalog.Card, _ verb: String, _ run: String? = nil) {
        let doing = ["train": "Queueing…", "pause": "Saving the run…", "resume": "Starting…", "try": "Loading the trained model…", "untry": "Stopping…"]
        act(card.id, doing[verb] ?? "Working…", "amon-din-seat", [card.id, verb] + (run.map { [$0] } ?? []))
    }

    // MARK: several cards

    func askScene(_ id: String, _ name: String) {
        guard busy[id] == nil else { return }
        busy[id] = "Looking…"
        Task {
            let r = await tools.run("amon-din-scene", ["preview", id])
            busy[id] = nil
            guard r.ok else { return say(r.said, trouble: true) }
            let text = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            question = Question(title: name, text: text, yes: "Apply") { self.applyScene(id, name, agreed: text) }
        }
    }

    /// The cards can change while the question is open, so look again first.
    private func applyScene(_ id: String, _ name: String, agreed: String) {
        busy[id] = "Starting…"
        Task {
            let r = await tools.run("amon-din-scene", ["preview", id])
            let text = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            busy[id] = nil
            if r.ok, text != agreed {
                question = Question(title: "\(name): the cards changed meanwhile", text: text, yes: "Apply") { self.applyScene(id, name, agreed: text) }
            } else {
                act(id, "Changing the cards…", "amon-din-scene", ["apply", id], done: "\(name) is on.")
            }
        }
    }

    func saveScene(_ name: String) {
        Task { let r = await tools.run("amon-din-scene", ["save", name]); say(r.ok ? "Saved \(name)." : r.said, trouble: !r.ok); await readScenes() }
    }

    func forgetScene(_ id: String, _ name: String) {
        Task { _ = await tools.run("amon-din-scene", ["forget", id]); say("Forgot \(name)."); await readScenes() }
    }

    func useForOpencode(_ card: Catalog.Card) {
        act("opencode", "Moving OpenCode…", "amon-din-scene", ["opencode", card.id], done: "OpenCode uses \(card.title).")
    }
}
