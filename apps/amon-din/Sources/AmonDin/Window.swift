import SwiftUI

struct PanelWindow: View {
    @Bindable var panel: Panel
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 0) {
            Ridge(panel: panel).frame(height: 300)
            ForEach(panel.notes) { notice($0) }
            if let s = panel.suggestion {
                HStack {
                    Label(panel.busy["suggested"] ?? s, systemImage: "lightbulb.max")
                    Spacer()
                    Button("Look at it…") { panel.askScene("suggested", s) }.disabled(panel.busy["suggested"] != nil)
                }
                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 24).padding(.vertical, 8).background(Ink.raised)
            }
            if panel.showUsage, panel.loaded {
                UsageView(panel: panel)
            } else if let card = panel.card {
                HStack(alignment: .top, spacing: 0) {
                    CardDetail(panel: panel, card: card).frame(maxWidth: .infinity, alignment: .topLeading).padding(24)
                    ScrollView { CardChoices(panel: panel, card: card).padding(.vertical, 20).padding(.horizontal, 12) }
                        .frame(width: 400).background(Ink.pane)
                }
                .frame(maxHeight: .infinity)
            } else if panel.loaded {
                ContentUnavailableView("No cards to show", systemImage: "wifi.slash", description: Text("Amon Dîn's commands did not answer."))
            } else { ProgressView("Asking the cards…").frame(maxHeight: .infinity) }
            Recent(panel: panel)
        }
        .background(Ink.deep)
        .foregroundStyle(.white)
        .tint(Look.serving.color)
        .toolbar { scenes }
        .sheet(item: $panel.question) { Ask(question: $0) }
        .alert("Save how the cards are now", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { panel.saveScene(newName); newName = "" }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Cards that train or run a job are left out.") }
        .task { await panel.start() }
    }

    private func notice(_ note: Note) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: note.trouble ? "exclamationmark.triangle.fill" : "checkmark")
            Text(note.text).textSelection(.enabled)
            Spacer()
            Button { panel.dismiss(note.about) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .font(.system(size: 13, weight: .medium)).padding(.horizontal, 24).padding(.vertical, 10)
        .background(note.trouble ? Ink.ember : Ink.raised)
    }

    @ToolbarContentBuilder private var scenes: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(panel.scenes.filter { !$0.scene.saved }, id: \.id) { s in
                Button(panel.busy[s.id] ?? s.scene.name) { panel.askScene(s.id, s.scene.name) }.help(s.scene.summary ?? "")
            }
            Menu {
                let saved = panel.scenes.filter(\.scene.saved)
                ForEach(saved, id: \.id) { s in Button(s.scene.name) { panel.askScene(s.id, s.scene.name) } }
                if !saved.isEmpty { Divider() }
                Button("Save how the cards are now…") { naming = true }
                if !saved.isEmpty {
                    Menu("Forget") { ForEach(saved, id: \.id) { s in Button(s.scene.name) { panel.forgetScene(s.id, s.scene.name) } } }
                }
            } label: { Label("My scenes", systemImage: "square.stack.3d.up") }
            Toggle(isOn: $panel.showUsage) { Label("Usage", systemImage: "chart.bar.xaxis") }.help("Who used the cards, and how long they worked")
        }
    }
}

struct Ask: View {
    var question: Question
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(question.title).font(.system(size: 22, design: .serif))
            Text(question.text).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(question.yes) { dismiss(); question.go() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.padding(.top, 6)
        }
        .padding(24).frame(width: 440)
    }
}

/// The selected card: what it does, how hard it works, and the main actions.
struct CardDetail: View {
    @Bindable var panel: Panel
    var card: Catalog.Card

    var body: some View {
        let seat = panel.seat(card.id), look = Look(seat), doing = panel.busy[card.id]
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(card.title).font(.system(size: 30, design: .serif))
                Label(doing ?? panel.catalog.status(seat), systemImage: doing == nil ? look.symbol : "hourglass")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(doing == nil ? look.color : Look.loading.color)
                if let seat { ForEach(notes(seat), id: \.self) { Text($0).font(.system(size: 13)).foregroundStyle(Ink.soft) } }
                else if panel.loaded {
                    Text("\(card.host) is off, Tailscale is not connected, or its status service is down.").font(.system(size: 13)).foregroundStyle(Ink.soft)
                }
            }
            if let seat {
                if let used = seat.usedMib, let total = seat.totalMib, total > 0 {
                    Meter(name: "Memory", value: String(format: "%.1f of %.0f GB", used / 1024, total / 1024), part: used / total, color: look.color)
                }
                if let w = seat.watts, let limit = seat.limitW, limit > 0 {
                    Meter(name: "Power", value: "\(Int(w)) of \(Int(limit)) W" + (seat.tempC.map { ", \(Int($0)) °C" } ?? ""), part: w / limit, color: look.color)
                    Curve(values: panel.watts[card.id] ?? [], top: limit, color: look.color).frame(height: 54)
                }
            }
            actions(seat).disabled(doing != nil)
            Spacer(minLength: 0)
        }
    }

    private func notes(_ seat: Seat) -> [String] {
        var all: [String] = []
        if let until = seat.until {
            all.append("Until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened)), then \(seat.back == "free" ? "free" : panel.catalog.label(seat.back))")
        }
        if let run = seat.paused { all.append("\(run) is paused\(seat.pausedWhy.map { $0.isEmpty ? "" : ": \($0)" } ?? "")") }
        if let n = seat.waiting, n > 0 { all.append("\(n) waiting to train") }
        if let note = card.note, seat.mode == "serving" { all.append(note) }
        return all
    }

    @ViewBuilder private func actions(_ seat: Seat?) -> some View {
        HStack(spacing: 10) {
            if card.games {
                if seat?.mode == "gaming" { Button("End the game") { panel.endGame(card) } }
                else { Button { panel.play(card) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.borderedProminent) }
            }
            if let seat {
                if seat.managed == true { Button("Pause training") { panel.training(card, "pause") } }
                if seat.paused != nil, seat.mode != "gaming" { Button("Carry on training") { panel.training(card, "resume") } }
                if seat.mode == "trying" { Button("Stop trying it") { panel.training(card, "untry") } }
                if ["serving", "loading", "failed"].contains(seat.mode) { Button("Free the card") { panel.free(card) } }
                if seat.canKeep == true, ["serving", "loading", "free"].contains(seat.mode) {
                    let back = panel.catalog.goesBack(seat, card)
                    Menu("Keep it like this") {
                        Button("Until I change it") { panel.keep(card, "always") }
                        Button("For 2 hours, then \(back)") { panel.keep(card, "2h") }
                        Button("For 8 hours, then \(back)") { panel.keep(card, "8h") }
                        Button("Until 7 AM, then \(back)") { panel.keep(card, "07:00") }
                    }.fixedSize()
                }
            }
        }
        .controlSize(.large)
    }
}

/// What can be put on the selected card.
struct CardChoices: View {
    @Bindable var panel: Panel
    var card: Catalog.Card

    var body: some View {
        let seat = panel.seat(card.id)
        // A machine that sleeps does not answer: a command wakes it first.
        let open = seat.map { ["serving", "loading", "failed", "free"].contains($0.mode) } ?? (card.wakes == true && panel.loaded)
        VStack(alignment: .leading, spacing: 4) {
            if !card.models.isEmpty {
                heading("Serve a model")
                ForEach(card.models) { m in
                    row(m.label, detail: m.summary, right: m.engine, on: open && seat?.mode != "free" && seat?.profile == m.name) { panel.serve(m, on: card) }
                        .disabled(!open || panel.busy[card.id] != nil)
                }
                if seat != nil, !open { Text("Something else has this card now.").font(.system(size: 12)).foregroundStyle(Ink.soft).padding(.horizontal, 12) }
            } else if seat?.ready?.isEmpty ?? true {
                heading("Nothing is set up for this card yet")
            }
            if let runs = seat?.tryable, !runs.isEmpty, seat?.mode != "trying" {
                heading("Try a finished run")
                ForEach(runs, id: \.self) { r in row(r, detail: nil, right: "", on: false) { panel.training(card, "try", r) }.disabled(panel.busy[card.id] != nil) }
            }
            if let runs = seat?.ready, !runs.isEmpty {
                heading("Train")
                ForEach(runs, id: \.self) { r in row(r, detail: nil, right: seat?.failed?.contains(r) == true ? "failed last time" : "", on: false) { panel.training(card, "train", r) }.disabled(panel.busy[card.id] != nil) }
            }
            let landing = panel.catalog.landing(on: card, panel.reading, opencode: panel.opencode)
            if panel.reading.apps != nil, panel.catalog.apps?.contains(where: { $0.cards?.contains(card.id) == true }) == true {
                let reserved = panel.reading.reserved.contains(card.id)
                heading("Shared address")
                Text(landing.isEmpty ? "No app would use this card now." : "\(landing.formatted(.list(type: .and))) would use this card now.")
                    .font(.system(size: 12)).foregroundStyle(Ink.soft).padding(.horizontal, 12)
                row("Keep apps off this card", detail: reserved ? "Except those set to use only this one" : nil, right: "", on: reserved) { panel.reserve(card, !reserved) }.disabled(panel.busy["route"] != nil)
                ForEach(panel.catalog.pinnable(on: card)) { app in
                    let here = panel.reading.apps?.first { $0.id == app.id }?.pin == card.id
                    row("\(app.title) only here", detail: nil, right: "", on: here) { panel.pin(app, to: here ? nil : card) }.disabled(panel.busy["route"] != nil)
                }
            }
            if panel.catalog.opencode.contains(card.id) {
                heading("Used by")
                row("OpenCode", detail: seat?.mode == "serving" || panel.opencode == card.id ? nil : "No model is ready here", right: "", on: panel.opencode == card.id) { panel.useForOpencode(card) }.disabled(panel.busy["opencode"] != nil || seat?.mode != "serving")
                row("OpenCode on any ready card", detail: nil, right: "", on: panel.opencode == "shared") { panel.useForOpencode(nil) }.disabled(panel.busy["opencode"] != nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 14, weight: .semibold)).padding(.horizontal, 12).padding(.top, 12)
    }

    private func row(_ name: String, detail: String?, right: String, on: Bool, go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark").opacity(on ? 1 : 0).font(.system(size: 11, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 14, weight: .medium))
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer()
                Text(right).font(.system(size: 12)).foregroundStyle(Ink.soft)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Row(on: on))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Row: ButtonStyle {
    var on: Bool
    @State private var over = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.vertical, 8).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 8).fill(on || (over && enabled) ? Ink.raised : .clear).opacity(configuration.isPressed ? 0.7 : 1))
            .opacity(enabled || on ? 1 : 0.5).onHover { over = $0 }
    }
}

struct Meter: View {
    var name: String, value: String, part: Double, color: Color
    var body: some View {
        VStack(spacing: 6) {
            HStack { Text(name).foregroundStyle(Ink.soft); Spacer(); Text(value).fontWeight(.semibold).monospacedDigit() }.font(.system(size: 13))
            GeometryReader { g in
                Capsule().fill(Ink.raised).overlay(alignment: .leading) { Capsule().fill(color).frame(width: max(4, g.size.width * min(1, max(0, part)))) }
            }.frame(height: 7)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(value)
    }
}

/// Power since this window opened.
struct Curve: View {
    var values: [Double], top: Double, color: Color
    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let pts = values.enumerated().map { CGPoint(x: size.width * CGFloat($0.offset) / CGFloat(values.count - 1), y: size.height * (1 - CGFloat(min(1, $0.element / top)) * 0.94) - 1) }
            var line = Path(); line.addLines(pts)
            var area = line; area.addLine(to: CGPoint(x: size.width, y: size.height)); area.addLine(to: CGPoint(x: 0, y: size.height)); area.closeSubpath()
            ctx.fill(area, with: .color(color.opacity(0.16))); ctx.stroke(line, with: .color(color), lineWidth: 1.5)
        }
        .overlay(alignment: .center) { if values.count < 2 { Text("Power over time appears here").font(.system(size: 12)).foregroundStyle(Ink.soft) } }
        .accessibilityHidden(true)
    }
}

struct Recent: View {
    @Bindable var panel: Panel
    var body: some View {
        let names = Dictionary(uniqueKeysWithValues: panel.catalog.cards.map { ($0.id, $0.title) })
        ScrollView(.horizontal) {
            HStack(spacing: 22) {
                Text("Recent changes").fontWeight(.semibold)
                if panel.reading.history.isEmpty { Text("None yet").foregroundStyle(Ink.soft) }
                ForEach(Array(panel.reading.history.enumerated()), id: \.offset) { _, c in
                    HStack(spacing: 6) {
                        Text(Date(timeIntervalSince1970: c.at).formatted(.dateTime.weekday().hour().minute())).foregroundStyle(Ink.soft)
                        Text(names[c.seat] ?? c.seat)
                        Text(panel.catalog.describe(c)).foregroundStyle(c.ok ? Ink.soft : Look.failed.color)
                    }
                }
            }
            .font(.system(size: 12)).padding(.horizontal, 24).padding(.vertical, 12)
        }
        .scrollIndicators(.never).background(Color(red: 0.03, green: 0.12, blue: 0.155))
    }
}
