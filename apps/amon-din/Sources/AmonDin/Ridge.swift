import SwiftUI

enum Ink {
    static let deep = Color(red: 0.04, green: 0.15, blue: 0.19)
    static let mid = Color(red: 0.07, green: 0.25, blue: 0.29)
    static let pane = Color(red: 0.05, green: 0.18, blue: 0.22)
    static let raised = Color(red: 0.11, green: 0.31, blue: 0.36)
    static let soft = Color(red: 0.73, green: 0.82, blue: 0.83)
    static let ember = Color(red: 0.66, green: 0.20, blue: 0.06)
}

extension Look {
    var color: Color {
        switch self {
        case .serving: Color(red: 1.0, green: 0.45, blue: 0.28)
        case .loading: Color(red: 0.96, green: 0.76, blue: 0.45)
        case .training: Color(red: 0.76, green: 0.65, blue: 1.0)
        case .gaming: Color(red: 0.37, green: 0.86, blue: 0.77)
        case .job: Color(red: 0.55, green: 0.76, blue: 1.0)
        case .failed: Color(red: 1.0, green: 0.36, blue: 0.40)
        case .free, .unknown: Color(red: 0.60, green: 0.72, blue: 0.74)
        }
    }
    var symbol: String {
        switch self {
        case .serving: "brain.head.profile"
        case .loading: "hourglass"
        case .training: "graduationcap.fill"
        case .gaming: "gamecontroller.fill"
        case .job: "hammer.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .free: "circle.dashed"
        case .unknown: "wifi.slash"
        }
    }
}

/// The beacon hills at dusk, one peak per card, lit in the colour of its work.
struct Ridge: View {
    @Bindable var panel: Panel
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.controlActiveState) private var active

    private let heights: [CGFloat] = [0.40, 0.52, 0.46, 0.55, 0.42]
    private func peak(_ i: Int, _ n: Int, _ size: CGSize) -> CGPoint {
        CGPoint(x: size.width * (CGFloat(i) + 0.5) / CGFloat(max(n, 1)), y: size.height * heights[i % heights.count])
    }

    var body: some View {
        let cards = panel.catalog.cards
        GeometryReader { geo in
            ZStack {
                // The land never moves; only the flames are redrawn.
                Canvas { ctx, size in land(ctx, size, cards) }
                TimelineView(.animation(minimumInterval: 1 / 20, paused: still || active == .inactive)) { time in
                    Canvas { ctx, size in
                        let t = still ? 0 : time.date.timeIntervalSinceReferenceDate
                        for (i, card) in cards.enumerated() {
                            let look = Look(panel.seat(card.id))
                            if look.lit { flame(ctx, peak(i, cards.count, size), look, t + Double(i) * 1.7) }
                        }
                    }
                }
                .allowsHitTesting(false)
                HStack(spacing: 0) {
                    ForEach(cards) { card in button(card) }
                }
            }
        }
    }

    private func button(_ card: Catalog.Card) -> some View {
        let seat = panel.seat(card.id), on = panel.selected == card.id && !panel.showUsage
        return Button { panel.selected = card.id } label: {
            VStack(spacing: 2) {
                Spacer()
                Text(card.host).font(.system(size: 16, weight: .regular, design: .serif))
                Text(card.card).font(.system(size: 12)).foregroundStyle(Ink.soft)
                Text(panel.busy[card.id] ?? panel.catalog.status(seat))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Look(seat).color)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(alignment: .bottom) {
                if on { Rectangle().fill(.white).frame(height: 3).padding(.horizontal, 22) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(card.title), \(panel.catalog.status(seat))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func land(_ ctx: GraphicsContext, _ size: CGSize, _ cards: [Catalog.Card]) {
        let sky = Gradient(colors: [Color(red: 0.03, green: 0.13, blue: 0.18), Color(red: 0.11, green: 0.33, blue: 0.39), Color(red: 0.36, green: 0.54, blue: 0.55), Color(red: 0.94, green: 0.69, blue: 0.58)])
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height * 0.8)))
        for i in 0..<46 { // the same stars every time
            let x = CGFloat((i * 197) % 1000) / 1000 * size.width, y = CGFloat((i * 89) % 300) / 1000 * size.height
            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: i % 5 == 0 ? 2 : 1.2, height: i % 5 == 0 ? 2 : 1.2)), with: .color(.white.opacity(0.25 + Double(i % 4) * 0.12)))
        }
        // Two ranges behind, paler with distance.
        for (base, rise, step, color) in [(0.60, 0.15, 90.0, Color(red: 0.42, green: 0.55, blue: 0.57)), (0.68, 0.13, 70.0, Color(red: 0.22, green: 0.41, blue: 0.45))] {
            var p = Path(); p.move(to: CGPoint(x: 0, y: size.height))
            var x: CGFloat = 0, k = 0
            while x <= size.width + step {
                let up = CGFloat((k * 37 + Int(step)) % 10) / 10 * rise
                p.addLine(to: CGPoint(x: x, y: size.height * (base - (k % 2 == 0 ? up : up * 0.25))))
                x += step * 0.5; k += 1
            }
            p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
            ctx.fill(p, with: .color(color))
        }
        guard !cards.isEmpty else { return }
        // The near ridge, whose peaks are the cards.
        let half = size.width / CGFloat(cards.count) / 2
        var near = Path(); near.move(to: CGPoint(x: 0, y: size.height)); near.addLine(to: CGPoint(x: 0, y: size.height * 0.80))
        for i in cards.indices {
            let c = peak(i, cards.count, size)
            near.addLine(to: CGPoint(x: c.x - half * 0.42, y: c.y + size.height * 0.15))
            near.addLine(to: CGPoint(x: c.x - 9, y: c.y)); near.addLine(to: CGPoint(x: c.x + 9, y: c.y))
            near.addLine(to: CGPoint(x: c.x + half * 0.30, y: c.y + size.height * 0.12))
            near.addLine(to: CGPoint(x: c.x + half, y: size.height * 0.80))
        }
        near.addLine(to: CGPoint(x: size.width, y: size.height)); near.closeSubpath()
        ctx.fill(near, with: .linearGradient(Gradient(colors: [Color(red: 0.10, green: 0.27, blue: 0.32), Ink.deep]), startPoint: CGPoint(x: 0, y: size.height * 0.4), endPoint: CGPoint(x: 0, y: size.height * 0.86)))
        // The stone each fire stands on, there whether it burns or not.
        for i in cards.indices {
            let c = peak(i, cards.count, size)
            var stone = Path(); stone.move(to: CGPoint(x: c.x - 11, y: c.y + 2)); stone.addLine(to: CGPoint(x: c.x - 8, y: c.y - 9)); stone.addLine(to: CGPoint(x: c.x + 8, y: c.y - 9)); stone.addLine(to: CGPoint(x: c.x + 11, y: c.y + 2)); stone.closeSubpath()
            ctx.fill(stone, with: .color(Color(red: 0.03, green: 0.10, blue: 0.13)))
        }
    }

    private func flame(_ ctx: GraphicsContext, _ base: CGPoint, _ look: Look, _ t: Double) {
        let sway = CGFloat(sin(t * 2.3) + sin(t * 3.7) * 0.5), tall = 30 + CGFloat(sin(t * 3.1)) * 3
        let foot = CGPoint(x: base.x, y: base.y - 9)
        let glow = CGRect(x: foot.x - 62, y: foot.y - 76, width: 124, height: 124)
        ctx.fill(Path(ellipseIn: glow), with: .radialGradient(Gradient(colors: [look.color.opacity(0.55), look.color.opacity(0)]), center: CGPoint(x: glow.midX, y: glow.midY), startRadius: 2, endRadius: 62))
        func tongue(_ w: CGFloat, _ h: CGFloat, _ color: Color) {
            let tip = CGPoint(x: foot.x + sway * 2, y: foot.y - h)
            var p = Path(); p.move(to: CGPoint(x: foot.x - w, y: foot.y))
            p.addCurve(to: tip, control1: CGPoint(x: foot.x - w * 1.5, y: foot.y - h * 0.5), control2: CGPoint(x: tip.x - w * 0.3, y: foot.y - h * 0.6))
            p.addCurve(to: CGPoint(x: foot.x + w, y: foot.y), control1: CGPoint(x: tip.x + w * 0.3, y: foot.y - h * 0.55), control2: CGPoint(x: foot.x + w * 1.5, y: foot.y - h * 0.5))
            p.closeSubpath(); ctx.fill(p, with: .color(color))
        }
        tongue(8, tall, look.color)
        tongue(4.5, tall * 0.55, .white.opacity(0.75))
    }
}
