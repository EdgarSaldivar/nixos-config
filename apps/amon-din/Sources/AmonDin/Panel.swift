import AppKit
import Observation

/// Runs the same commands the menu runs. This app adds no way to change a card.
struct Tools: Sendable {
    /// AMON_DIN_TOOLS points a development build at commands not installed yet.
    var folder = ProcessInfo.processInfo.environment["AMON_DIN_TOOLS"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".nix-profile/bin")

    struct Result: Sendable {
        var status: Int32
        var out = Data()
        var err = ""
        var ok: Bool { status == 0 }
        var text: String { String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        /// The commands end with what happened: their result on stdout, or on
        /// stderr when they failed or only report progress.
        var said: String {
            let from = ok && !text.isEmpty ? text : err
            return from.split(separator: "\n").last.map(String.init) ?? ""
        }
    }

    func run(_ tool: String, _ args: [String] = [], env extra: [String: String] = [:]) async -> Result {
        let path = folder.appending(path: tool)
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), out = Pipe(), err = Pipe()
                p.executableURL = path
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["QUIET"] = "1" // say it here, not in an alert of its own
                env.merge(extra) { $1 }
                p.environment = env
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    done.resume(returning: Result(status: -1, err: "\(tool) is not installed. Update Amon Dîn's packages."))
                    return
                }
                // Both pipes are read at once: a full one would block the command.
                nonisolated(unsafe) var said = Data()
                let group = DispatchGroup()
                DispatchQueue.global().async(group: group) { said = err.fileHandleForReading.readDataToEndOfFile() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                done.resume(returning: Result(status: p.terminationStatus, out: data, err: String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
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

/// How something went, for one card or scene. Trouble stays until it is
/// dismissed or the same thing is tried again; another card cannot hide it.
struct Note: Identifiable, Equatable {
    let id = UUID()
    var about: String
    var text: String
    var trouble: Bool
}

@MainActor @Observable
final class Panel {
    var catalog = Catalog()
    var reading = Reading()
    var scenes: [(id: String, scene: Scene)] = []
    var opencode = "nardol-4090"
    var suggestion: String?
    var selected = "nardol-4090" { didSet { showUsage = false } }
    /// The usage is in the place of the selected card.
    var showUsage = ProcessInfo.processInfo.environment["AMON_DIN_SHOW"] == "usage"
    var question: Question?
    var notes: [Note] = []
    var busy: [String: String] = [:] { didSet { if busy.isEmpty, !oldValue.isEmpty { idle?() } } } // card or scene -> what is happening to it
    /// Called when the last running command has ended.
    @ObservationIgnored var idle: (() -> Void)?
    /// Watts of the last half hour, for the small curve. Kept only while open.
    var watts: [String: [Double]] = [:]
    var loaded = false

    let tools: Tools
    init(tools: Tools = Tools()) { self.tools = tools }

    var card: Catalog.Card? { catalog.cards.first { $0.id == selected } }
    func seat(_ id: String) -> Seat? { reading.seats[id] }

    func start() async {
        while !Task.isCancelled {
            if catalog.cards.isEmpty { await readCatalog() }
            // Nobody sees it while it is hidden or minimized.
            if !loaded || NSApp.occlusionState.contains(.visible) { await refresh() }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Tried again until it works: the packages can be updated while this is open.
    private func readCatalog() async {
        let r = await tools.run("amon-din-seats", ["--catalog"])
        guard r.ok, let c = try? JSONDecoder().decode(Catalog.self, from: r.out) else {
            return say("catalog", r.ok ? "Amon Dîn's packages are older than this app. Update them." : r.said, trouble: true)
        }
        catalog = c
        dismiss("catalog")
        await readScenes()
    }

    func refresh() async {
        let r = await tools.run("amon-din-seats", ["--json"])
        if r.ok, let new = try? JSONDecoder().decode(Reading.self, from: r.out) {
            reading = new
            suggestion = await suggested(r.out)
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

    /// The planner's suggestion in one line, or nil. The command decides, as for
    /// the menu: it knows what agreeing would change.
    private func suggested(_ reading: Data) async -> String? {
        let file = FileManager.default.temporaryDirectory.appending(path: "amon-din-\(UUID().uuidString).json")
        guard (try? reading.write(to: file)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        let r = await tools.run("amon-din-scene", ["suggestion", file.path])
        return r.ok && !r.text.isEmpty ? r.text : nil
    }

    func readScenes() async {
        let r = await tools.run("amon-din-scene", ["list"])
        let all = (try? JSONDecoder().decode([String: Scene].self, from: r.out)) ?? [:]
        scenes = all.map { ($0.key, $0.value) }.sorted { ($0.scene.saved ? 1 : 0, $0.scene.name) < ($1.scene.saved ? 1 : 0, $1.scene.name) }
    }

    func say(_ about: String, _ text: String, trouble: Bool = false) {
        dismiss(about)
        guard !text.isEmpty else { return }
        let note = Note(about: about, text: catalog.readable(text), trouble: trouble)
        notes.append(note)
        if !trouble {
            Task { try? await Task.sleep(for: .seconds(12)); notes.removeAll { $0.id == note.id } }
        }
    }

    func dismiss(_ about: String) { notes.removeAll { $0.about == about } }

    /// Runs a command and reports what it said itself: it can end well without
    /// having done the thing, such as a model that is only recorded for later.
    private func act(_ key: String, _ doing: String, _ tool: String, _ args: [String], env: [String: String] = [:], done: String? = nil) {
        guard busy[key] == nil else { return }
        busy[key] = doing
        dismiss(key)
        Task {
            let r = await tools.run(tool, args, env: env)
            if r.ok { say(key, done ?? r.said) } else { say(key, r.said.isEmpty ? "That did not work." : r.said, trouble: true) }
            busy[key] = nil
            await refresh()
        }
    }

    // MARK: one card

    func serve(_ model: Catalog.Model, on card: Catalog.Card) {
        act(card.id, "Loading \(model.label)…", "amon-din-seat", [card.id, "serve", model.name])
    }

    func free(_ card: Catalog.Card) {
        let go: @MainActor () -> Void = { self.act(card.id, "Freeing…", "amon-din-seat", [card.id, "free"]) }
        guard let note = card.note else { return go() }
        question = Question(title: "Free \(card.title)?", text: "\(note). That stops until a model is back here.", yes: "Free it", go: go)
    }

    func play(_ card: Catalog.Card) {
        let s = seat(card.id)
        let go: @MainActor (Bool) -> Void = { yes in self.act(card.id, "Getting \(card.title) ready…", "amon-din", [card.id], env: yes ? ["YES": "1"] : [:]) }
        if s?.mode == "training", s?.managed == true {
            question = Question(title: "Play on \(card.title)?", text: "\(s?.name ?? "A run") is training there. It saves first, which can take 15 minutes, and carries on after the game.", yes: "Save and play") { go(true) }
        } else { go(false) }
    }

    func endGame(_ card: Catalog.Card) {
        question = Question(title: "End the game on \(card.title)?", text: "This disconnects anyone who is playing. The card goes back to its model, or to training that was waiting.", yes: "End the game") {
            self.act(card.id, "Ending the game…", "amon-din-seat", [card.id, "end-game"])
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
        dismiss(id)
        Task {
            let r = await tools.run("amon-din-scene", ["preview", id])
            busy[id] = nil
            guard r.ok else { return say(id, r.said, trouble: true) }
            // Another question came up meanwhile. Never put this one under a
            // hand that is about to answer that one.
            guard question == nil else { return }
            question = Question(title: name, text: r.text, yes: "Apply") { self.applyScene(id, name, agreed: r.text) }
        }
    }

    /// The command looks at the cards again and does only what was agreed to.
    private func applyScene(_ id: String, _ name: String, agreed: String) {
        guard busy[id] == nil else { return }
        busy[id] = "Changing the cards…"
        Task {
            let r = await tools.run("amon-din-scene", ["apply", id], env: ["AGREED": agreed])
            if r.status == 3 {
                question = Question(title: "\(name): the cards changed meanwhile", text: r.text, yes: "Apply") { self.applyScene(id, name, agreed: r.text) }
            } else if r.ok { say(id, "\(name) is on.") } else {
                // Every card that failed has a line of its own.
                say(id, "\(name): not everything worked.\n\(r.err)", trouble: true)
            }
            busy[id] = nil
            await refresh()
        }
    }

    func saveScene(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return say("scenes", "A scene needs a name.", trouble: true) }
        Task {
            let r = await tools.run("amon-din-scene", ["save", name])
            say("scenes", r.ok ? "Saved \(name)." : r.said.isEmpty ? "Could not save \(name)." : r.said, trouble: !r.ok)
            await readScenes()
        }
    }

    func forgetScene(_ id: String, _ name: String) {
        Task { _ = await tools.run("amon-din-scene", ["forget", id]); say("scenes", "Forgot \(name)."); await readScenes() }
    }

    /// Nil is any ready card.
    func useForOpencode(_ card: Catalog.Card?) {
        act("opencode", "Moving OpenCode…", "amon-din-scene", ["opencode", card?.id ?? "shared"], done: "OpenCode uses \(card?.title ?? "any ready card").")
    }

    func pin(_ app: Catalog.App, to card: Catalog.Card?) {
        act("route", "Setting \(app.title)…", "amon-din-route", ["pin", app.id, card?.id ?? "auto"], done: "\(app.title) uses \(card.map { "only \($0.title)" } ?? "any ready card").")
    }

    func reserve(_ card: Catalog.Card, _ on: Bool) {
        act("route", "Setting \(card.title)…", "amon-din-route", ["reserve", card.id, on ? "on" : "off"], done: on ? "Apps stay off \(card.title)." : "Apps may use \(card.title) again.")
    }
}
