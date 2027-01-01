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
