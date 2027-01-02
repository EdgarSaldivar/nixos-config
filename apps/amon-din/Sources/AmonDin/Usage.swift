import Charts
import SwiftUI

/// Who used the cards, as the router on pelargir counted it.
struct Usage: Decodable, Equatable {
    struct App: Decodable, Equatable, Identifiable {
        var id: String
        var title: String
        var card: String?
        var requests: Double?
        var failed: Double?
        var read: Double?
        var wrote: Double?
        var speed: Double?

        /// Tokens, speed and failures in one line; nil when nobody counted them.
        var detail: String? {
            var all: [String] = []
            if (read ?? 0) + (wrote ?? 0) > 0 { all.append("read \(Usage.many(read ?? 0)), wrote \(Usage.many(wrote ?? 0)) tokens") }
            if let speed { all.append("\(Usage.many(speed)) tokens/s") }
            if let failed, failed > 0 { all.append("\(Usage.many(failed)) failed") }
            return all.isEmpty ? nil : all.joined(separator: ", ")
        }
    }
    struct Card: Decodable, Equatable, Identifiable {
        var card: String
        var working: Double
        var modes: [String: Double]
        var id: String { card }
        var on: Double { modes.reduce(0) { $0 + ($1.key == "off" ? 0 : $1.value) } }

        var detail: String {
            if on < 60 { return "Off" }
            var text = working < 60 ? "Idle for \(Usage.long(on))" : "Worked \(Usage.long(working)) of \(Usage.long(on)) on"
            if let g = modes["gaming"], g >= 60 { text += ", \(Usage.long(g)) of games" }
            if let t = modes["training"], t >= 60 { text += ", \(Usage.long(t)) of training" }
            return text
        }
    }
    struct Span: Decodable, Equatable {
        var apps: [App]
        var cards: [Card]
    }
    struct Day: Decodable, Equatable {
        var day: String
        var cards: [String: Double]
        var date: Date? { try? Date(day, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
    }
    var today: Span
    var week: Span
    var days: [Day]

    /// A number from the network can be anything, and Int stops the app at some.
    static func many(_ n: Double) -> String {
        let n = n.isFinite ? min(max(n, 0), 1e12) : 0
        if n >= 999_500 { return String(format: "%.1fM", n / 1_000_000) }
        return n >= 1000 ? "\(Int((n / 1000).rounded()))k" : "\(Int(n))"
    }
    static func long(_ s: Double) -> String {
        let s = s.isFinite ? min(max(s, 0), 1e12) : 0
        if s >= 3600 { return String(format: "%.1f h", s / 3600) }
        return s >= 60 ? "\(Int((s / 60).rounded())) min" : "under a minute"
    }
}

struct UsageView: View {
    @Bindable var panel: Panel
    @State private var week = true
    /// One colour per card, in the order of the ridge.
    static let colors: [Color] = [Look.serving.color, Look.gaming.color, Look.job.color, Look.training.color, Look.loading.color]

    var body: some View {
        if let usage = panel.reading.usage {
            let span = week ? usage.week : usage.today
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Usage").font(.system(size: 30, design: .serif))
                        Spacer()
                        Picker("Time", selection: $week) { Text("Today").tag(false); Text("7 days").tag(true) }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Text("Hours each card worked").font(.system(size: 14, weight: .semibold))
                    chart(usage)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading).padding(24)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        heading("Cards")
                        ForEach(cards(span)) { c in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle().fill(color(c.card)).frame(width: 9, height: 9)
                                line(name(c.card), c.detail)
                            }
                        }
                        heading("Apps").padding(.top, 8)
                        if span.apps.isEmpty { Text("No app used the shared address yet.").font(.system(size: 12)).foregroundStyle(Ink.soft) }
                        ForEach(span.apps) { a in
                            let n = a.requests ?? 0
                            line(a.title, [a.card.map { "Mostly \(name($0))" }, a.detail].compactMap { $0 }.joined(separator: ", "),
                                 right: "\(Usage.many(n)) request\(n == 1 ? "" : "s")")
                        }
                        Text("An app that talks to a card directly counts only in that card's hours.")
                            .font(.system(size: 12)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                    }
                    .padding(24)
                }
                .frame(width: 400).background(Ink.pane)
            }
            .frame(maxHeight: .infinity)
        } else {
            ContentUnavailableView("No usage to show", systemImage: "chart.bar.xaxis", description: Text("The shared address on pelargir did not answer."))
        }
    }

    private func chart(_ usage: Usage) -> some View {
        let days = week ? usage.days : usage.days.suffix(1)
        let ids = panel.catalog.cards.map(\.id)
        let most = days.flatMap { d in ids.map { (d.cards[$0] ?? 0) / 3600 } }.max() ?? 0
        return Chart {
            ForEach(Array(days), id: \.day) { d in
                ForEach(ids, id: \.self) { id in
                    BarMark(x: .value("Day", d.date?.formatted(.dateTime.weekday(.abbreviated)) ?? d.day), y: .value("Hours", (d.cards[id] ?? 0) / 3600), width: .automatic)
                        .position(by: .value("Card", name(id)))
                        .foregroundStyle(color(id)).cornerRadius(3)
                        .accessibilityLabel("\(name(id)), \(d.day)").accessibilityValue(Usage.long(d.cards[id] ?? 0))
                }
            }
        }
        // An idle day must look idle, not like a full one.
        .chartYScale(domain: 0...max(1, most * 1.1))
        .chartYAxis { AxisMarks { v in AxisGridLine().foregroundStyle(Ink.raised); AxisValueLabel { if let h = v.as(Double.self) { Text("\(h.formatted()) h").foregroundStyle(Ink.soft) } } } }
        .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Ink.soft) } }
        .chartLegend(.hidden)
        .frame(minHeight: 180, maxHeight: 260)
    }

    /// In the ridge's order, and only cards this Mac knows.
    private func cards(_ span: Usage.Span) -> [Usage.Card] {
        panel.catalog.cards.compactMap { c in span.cards.first { $0.card == c.id } }
    }
    private func name(_ id: String) -> String { panel.catalog.cards.first { $0.id == id }?.title ?? id }
    private func color(_ id: String) -> Color {
        Self.colors[(panel.catalog.cards.firstIndex { $0.id == id } ?? 0) % Self.colors.count]
    }
    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 14, weight: .semibold)) }
    private func line(_ name: String, _ detail: String, right: String = "") -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.system(size: 14, weight: .medium))
                Spacer()
                Text(right).font(.system(size: 12)).foregroundStyle(Ink.soft).monospacedDigit()
            }
            if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
    }
}
