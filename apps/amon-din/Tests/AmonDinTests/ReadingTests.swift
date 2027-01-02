import Foundation
import Testing

@testable import AmonDin

private let card = Catalog.Card(id: "erelas-3090", host: "erelas", card: "3090", games: false, note: nil, fallback: "video", models: [])
private let catalog = Catalog(cards: [card], labels: ["video": "Video: Qwen4", "muse": "Muse"])

private func seat(_ json: String) throws -> Seat { try JSONDecoder().decode(Seat.self, from: Data(json.utf8)) }

@Test func readsAHostThatSaysLittle() throws {
    let s = try seat(#"{"id":"x","card":"3060","mode":"free"}"#)
    #expect(catalog.status(s) == "Free" && !Look(s).lit)
    #expect(catalog.status(nil) == "No answer" && Look(nil) == .unknown)
    // A mode this version has not heard of must not stop the others from showing.
    #expect(Look(try seat(#"{"mode":"something-new"}"#)) == .unknown)
}

@Test func namesWhatACardDoes() throws {
    #expect(catalog.status(try seat(#"{"mode":"serving","profile":"video"}"#)) == "Video: Qwen4")
    #expect(catalog.status(try seat(#"{"mode":"training","name":"recaps","percent":61.6,"left_s":6480}"#)) == "Training recaps, 62%, 1.8 h left")
    #expect(catalog.status(try seat(#"{"mode":"trying","loading":true,"name":"recaps"}"#)) == "Loading recaps to try")
}

@Test func saysWhatATimedChoiceGoesBackTo() throws {
    #expect(catalog.goesBack(try seat(#"{"mode":"serving","profile":"muse","before":"video"}"#), card) == "Video: Qwen4")
    #expect(catalog.goesBack(try seat(#"{"mode":"free","before":"muse"}"#), card) == "Muse")
    #expect(catalog.goesBack(try seat(#"{"mode":"serving","profile":"muse"}"#), card) == "Video: Qwen4")
    #expect(catalog.goesBack(try seat(#"{"mode":"serving","profile":"video"}"#), card) == "free")
}

@Test func oneBadCardDoesNotHideTheOthers() throws {
    let r = try JSONDecoder().decode(Reading.self, from: Data(#"{"seats":{"a":{"mode":"free"},"b":{"mode":7},"c":null},"history":[{"at":"x"},{"at":1,"seat":"a","what":"free","ok":true,"by":"you"}]}"#.utf8))
    #expect(r.seats.keys.sorted() == ["a"] && r.history.count == 1)
}

@Test func describesHistory() {
    #expect(catalog.describe(Change(at: 1, seat: "x", what: "serve", name: "muse", ok: false, by: "timer")) == "Muse did not start, time was up")
    #expect(catalog.describe(Change(at: 1, seat: "x", what: "play-end", name: nil, ok: true, by: "you")) == "Game ended")
}

@Test func aCommandThatIsMissingOrFailsIsReported() async {
    let missing = await Tools(folder: URL(filePath: "/nonexistent")).run("amon-din-seats")
    #expect(!missing.ok && missing.said.contains("not installed"))
    let failed = await Tools(folder: URL(filePath: "/bin")).run("sh", ["-c", "echo first; echo why >&2; exit 3"])
    #expect(!failed.ok && failed.said == "why")
    // More than a pipe holds, on both sides at once.
    let big = await Tools(folder: URL(filePath: "/bin")).run("sh", ["-c", "head -c 300000 /dev/zero; head -c 300000 /dev/zero >&2"])
    #expect(big.ok && big.out.count == 300_000)
}

@Test func saysWhichAppsLandOnACard() throws {
    let json = #"{"seats":{},"apps":[{"id":"home","state":"ready","card":"n"},{"id":"coding","state":"ready","card":"n"},{"id":"new","state":"ready","card":"n"},{"id":"sheets","state":"loading","card":"n"},7]}"#
    let r = try JSONDecoder().decode(Reading.self, from: Data(json.utf8))
    let c = try JSONDecoder().decode(Catalog.self, from: Data(#"{"cards":[{"id":"n","host":"h","card":"c","games":false,"models":[]}],"labels":{},"opencode":["n"],"apps":[{"id":"home","title":"Home Assistant"},{"id":"coding","title":"OpenCode"},{"id":"sheets","title":"Sheets"}]}"#.utf8))
    #expect(c.landing(on: c.cards[0], r, opencode: "n") == ["Home Assistant"])
    #expect(c.landing(on: c.cards[0], r, opencode: "shared") == ["Home Assistant", "OpenCode"])
    let set = try JSONDecoder().decode(Reading.self, from: Data(#"{"seats":{},"apps":[{"id":"home","state":"none","pin":"n"}],"reserved":["n"]}"#.utf8))
    #expect(set.reserved == ["n"] && set.apps?.first?.pin == "n" && r.reserved.isEmpty)
    let more = try JSONDecoder().decode(Catalog.self, from: Data(#"{"cards":[{"id":"n","host":"h","card":"c","games":false,"models":[]}],"labels":{},"opencode":[],"apps":[{"id":"home","title":"Home","cards":["n","m"]},{"id":"coding","title":"OpenCode","cards":["n","m"]},{"id":"sheets","title":"Sheets","cards":["n"]}]}"#.utf8))
    #expect(more.pinnable(on: more.cards[0]).map(\.id) == ["home"] && c.pinnable(on: c.cards[0]).isEmpty)
    // Packages or a router from before this: nothing to say, and nothing breaks.
    let old = try JSONDecoder().decode(Reading.self, from: Data(#"{"seats":{}}"#.utf8))
    #expect(old.apps == nil && Catalog().landing(on: c.cards[0], r, opencode: "n").isEmpty)
}

@Test func readsTheUsage() throws {
    let span = #"{"apps":[{"id":"home","title":"Home","card":"n","requests":1200,"failed":1,"read":2000000,"wrote":1500,"speed":187},{"id":"x","title":"X","card":null,"requests":1}],"cards":[{"card":"n","working":5400,"modes":{"serving":36000,"gaming":7200,"off":900}}]}"#
    let r = try JSONDecoder().decode(Reading.self, from: Data(#"{"seats":{},"usage":{"today":\#(span),"week":\#(span),"days":[{"day":"2027-01-01","apps":{},"cards":{"n":5400}}]}}"#.utf8))
    let u = try #require(r.usage)
    #expect(u.today.apps[0].detail == "read 2.0M, wrote 2k tokens, 187 tokens/s, 1 failed" && u.today.apps[1].detail == nil)
    #expect(u.week.cards[0].detail == "Worked 1.5 h of 12.0 h on, 2.0 h of games")
    // The day it was here, not in Greenwich.
    #expect(Calendar.current.component(.day, from: try #require(u.days[0].date)) == 1)
    for n in [1e300, -1e300, .infinity, .nan] { _ = Usage.many(n) + Usage.long(n) }
    // Half an answer hides the usage and nothing else.
    let half = try JSONDecoder().decode(Reading.self, from: Data(#"{"seats":{},"usage":{"today":{}},"reserved":["n"]}"#.utf8))
    #expect(half.usage == nil && half.reserved == ["n"])
}
