import Foundation

/// What `amon-din-seats --json` prints: every card the hosts answered for.
struct Reading: Decodable, Equatable {
    var seats: [String: Seat] = [:]
    var history: [Change] = []
    /// Where each app would go through the shared address. Nil without an answer.
    var apps: [Landing]?
    /// Cards that no app is sent to, unless it is set to use one.
    var reserved: [String] = []
    /// Nil without an answer, or from packages that do not ask for it yet.
    var usage: Usage?

    init() {}
    /// One card this version cannot read must not hide the others.
    init(from decoder: Decoder) throws {
        struct Maybe<T: Decodable>: Decodable {
            var value: T?
            init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        }
        let c = try decoder.container(keyedBy: Keys.self)
        seats = try c.decode([String: Maybe<Seat>].self, forKey: .seats).compactMapValues(\.value)
        history = (try c.decodeIfPresent([Maybe<Change>].self, forKey: .history) ?? []).compactMap(\.value)
        apps = try c.decodeIfPresent([Maybe<Landing>].self, forKey: .apps)?.compactMap(\.value)
        reserved = (try? c.decodeIfPresent([String].self, forKey: .reserved)) ?? []
        usage = try? c.decodeIfPresent(Usage.self, forKey: .usage)
    }
    private enum Keys: CodingKey { case seats, history, apps, reserved, usage }
}

struct Landing: Decodable, Equatable {
    var id: String
    var state: String
    var card: String?
    /// The one card it may use, when that was set by hand.
    var pin: String?
}

struct Seat: Decodable, Equatable {
    var mode: String
    var name: String?
    var profile: String?
    var percent: Double?
    var leftS: Double?
    var managed: Bool?
    var waiting: Int?
    var paused: String?
    var pausedWhy: String?
    var loading: Bool?
    var ready: [String]?
    var failed: [String]?
    var tryable: [String]?
    var canKeep: Bool?
    var before: String?
    var until: Double?
    var back: String?
    var usedMib: Double?
    var totalMib: Double?
    var tempC: Double?
    var watts: Double?
    var limitW: Double?

    enum CodingKeys: String, CodingKey {
        case mode, name, profile, percent, managed, waiting, paused, loading, ready, failed, before, until, back, watts
        case leftS = "left_s", pausedWhy = "paused_why", tryable = "try", canKeep = "can_keep"
        case usedMib = "used_mib", totalMib = "total_mib", tempC = "temp_c", limitW = "limit_w"
    }
}

struct Change: Decodable, Equatable {
    var at: Double
    var seat: String
    var what: String
    var name: String?
    var ok: Bool
    var by: String
}

/// What `amon-din-seats --catalog` prints: the cards and what each can do. It
/// comes from the same Nix files as the menu, so the two never disagree.
struct Catalog: Decodable, Equatable {
    struct Card: Decodable, Equatable, Identifiable {
        var id: String
        var host: String
        var card: String
        var games: Bool
        /// Its machine can sleep, and a command for it wakes it.
        var wakes: Bool? = nil
        var note: String?
        var fallback: String?
        var models: [Model]
        var title: String { "\(host) \(card)" }
    }
    struct Model: Decodable, Equatable, Identifiable {
        var name: String
        var label: String
        var summary: String
        var engine: String
        var id: String { name }
    }
    struct App: Decodable, Equatable, Identifiable {
        var id: String
        var title: String
        var cards: [String]? = nil
    }
    var cards: [Card] = []
    var apps: [App]? = nil
    var labels: [String: String] = [:]
    var opencode: [String] = []
}

/// What `amon-din-scene list` prints, by id.
struct Scene: Decodable, Equatable {
    var name: String
    var summary: String?
    var saved: Bool
}

enum Look: Equatable {
    case serving, loading, training, gaming, job, failed, free, unknown

    init(_ seat: Seat?) {
        switch seat?.mode {
        case "serving": self = .serving
        case "loading": self = .loading
        case "trying": self = seat?.loading == true ? .loading : .training
        case "training": self = .training
        case "gaming": self = .gaming
        case "job", "other": self = .job
        case "failed": self = .failed
        case "free": self = .free
        default: self = .unknown
        }
    }
    var lit: Bool { self != .free && self != .unknown }
}

extension Catalog {
    /// The apps whose next request would go to this card. OpenCode has its own
    /// row, and is among them only while it uses the shared address.
    func landing(on card: Card, _ reading: Reading, opencode: String) -> [String] {
        (reading.apps ?? []).filter { $0.card == card.id && $0.state == "ready" && ($0.id != "coding" || opencode == "shared") }
            .compactMap { l in apps?.first { $0.id == l.id }?.title }
    }

    /// The apps that can be held to this card. OpenCode's row does that for it,
    /// and an app with a single card has nothing to choose.
    func pinnable(on card: Card) -> [App] {
        (apps ?? []).filter { $0.id != "coding" && ($0.cards?.count ?? 0) > 1 && $0.cards!.contains(card.id) }
    }

    func label(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "a model" }
        return labels[name] ?? name
    }

    /// What a command said, with the names people know instead of ids.
    func readable(_ text: String) -> String {
        let names = labels.merging(cards.map { ($0.id, $0.title) }) { a, _ in a }
        // Longest first: one id can begin with another.
        return names.sorted { $0.key.count > $1.key.count }.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    /// One line for a card, in the menu's words.
    func status(_ seat: Seat?) -> String {
        guard let seat else { return "No answer" }
        switch seat.mode {
        case "serving": return label(seat.profile)
        case "loading": return "Loading \(label(seat.profile))"
        case "trying": return seat.loading == true ? "Loading \(seat.name ?? "") to try" : "Trying \(seat.name ?? "")"
        case "training":
            var text = "Training \(seat.name ?? "")"
            if let p = seat.percent { text += ", \(Int(p.rounded()))%" }
            if let s = seat.leftS { text += ", \(s >= 5400 ? String(format: "%.1f h", s / 3600) : "\(max(1, Int(s / 60))) min") left" }
            return text
        case "gaming": return "Gaming"
        case "job": return "Running \(seat.name ?? "a job")"
        case "other": return "In use by \(seat.name ?? "another program")"
        case "failed": return "\(label(seat.profile)) stopped with an error"
        case "free": return "Free"
        default: return "Card not answering"
        }
    }

    /// What a timed choice goes back to: the same rule as `seatctl keep`.
    func goesBack(_ seat: Seat, _ card: Card) -> String {
        let now = seat.mode == "free" ? "free" : seat.profile
        var back = seat.before ?? card.fallback
        if back == now { back = card.fallback }
        if back == now || back == "free" { return "free" }
        return label(back)
    }

    func describe(_ c: Change) -> String {
        let timer = c.by == "timer" ? ", time was up" : ""
        switch c.what {
        case "serve": return label(c.name) + (c.ok ? "" : " did not start") + timer
        case "free": return "Freed" + timer
        case "play": return "Game started"
        case "play-end": return "Game ended"
        case "train": return "Queued \(c.name ?? "a run")"
        case "pause": return "Training paused"
        case "resume": return "Training carried on"
        case "try": return "Trying \(c.name ?? "a run")"
        case "untry": return "Stopped trying"
        default: return c.what
        }
    }
}
