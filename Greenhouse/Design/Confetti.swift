import SwiftUI

// The confetti the plant page's birthday banner and the Plants-tab anniversary
// tile share: a handful of paper bits that drift into place. One drawing,
// two sets of pieces.

/// One bit of paper, resting at (x, y) from the strip's top leading corner.
struct ConfettiPiece {
    let x: CGFloat
    let y: CGFloat
    let size: CGSize
    let angle: Double    // resting rotation, degrees
    let color: Int       // index into `GH.PlantPage.confetti`
    let delay: Double

    /// The birthday banner's seven bits (a 70 pt strip).
    static let banner: [ConfettiPiece] = [
        ConfettiPiece(x: 12, y: 8, size: CGSize(width: 7, height: 12), angle: 24, color: 0, delay: 0.00),
        ConfettiPiece(x: 40, y: 20, size: CGSize(width: 7, height: 12), angle: -30, color: 1, delay: 0.07),
        ConfettiPiece(x: 24, y: 38, size: CGSize(width: 7, height: 12), angle: 60, color: 2, delay: 0.15),
        ConfettiPiece(x: 52, y: 46, size: CGSize(width: 7, height: 12), angle: -12, color: 3, delay: 0.03),
        ConfettiPiece(x: 16, y: 58, size: CGSize(width: 6, height: 6), angle: 80, color: 0, delay: 0.21),
        ConfettiPiece(x: 42, y: 62, size: CGSize(width: 6, height: 6), angle: -50, color: 2, delay: 0.11),
        ConfettiPiece(x: 58, y: 10, size: CGSize(width: 6, height: 6), angle: 10, color: 1, delay: 0.25),
    ]

    /// Four smaller bits for a tile's puff (a 64 x 52 pt strip under its gift badge).
    static let puff: [ConfettiPiece] = [
        ConfettiPiece(x: 14, y: 14, size: CGSize(width: 5, height: 9), angle: 24, color: 0, delay: 0.00),
        ConfettiPiece(x: 34, y: 30, size: CGSize(width: 5, height: 9), angle: -30, color: 1, delay: 0.08),
        ConfettiPiece(x: 52, y: 20, size: CGSize(width: 5, height: 5), angle: 40, color: 2, delay: 0.14),
        ConfettiPiece(x: 22, y: 42, size: CGSize(width: 5, height: 5), angle: -50, color: 3, delay: 0.05),
    ]
}

/// Draws `pieces` falling `distance` pt into place over `fall` seconds, each
/// after its own delay, once `startedAt` is set. `startedAt` nil draws them
/// lying where they land (`settled`) or nothing at all.
struct ConfettiCanvas: View {
    enum Phase: Equatable {
        case hidden
        case falling(since: Date)
        case settled
    }

    let pieces: [ConfettiPiece]
    let phase: Phase
    var distance: CGFloat = 26
    var fall: Double = 1.35
    /// Waits for whatever the confetti sits on to grow in first.
    var startDelay: Double = 0.45
    /// Seconds after the fall starts when the bits begin to fade away; nil keeps them.
    var fadeOutAfter: Double? = nil

    private var since: Date? {
        if case .falling(let since) = phase { return since }
        return nil
    }

    var body: some View {
        let falling = since
        TimelineView(.animation(paused: falling == nil)) { timeline in
            let elapsed = falling.map { timeline.date.timeIntervalSince($0) - startDelay } ?? .infinity
            Canvas { context, size in
                guard phase != .hidden else { return }
                for piece in pieces {
                    let t = min(max((elapsed - piece.delay) / fall, 0), 1)
                    let eased = 1 - pow(1 - t, 3)
                    // Tiles and banners grow taller at big text sizes; keep the bits inside.
                    let restY = min(piece.y, size.height - piece.size.height)
                    let y = restY - distance * (1 - eased)
                    let x = piece.x + CGFloat(sin(t * .pi * 2)) * 3 * CGFloat(1 - eased)
                    var bit = context
                    var opacity = min(t * 3, 1)
                    if let fadeOutAfter, falling != nil {
                        opacity *= 1 - min(max((elapsed - fadeOutAfter) / 0.35, 0), 1)
                    }
                    bit.opacity = opacity
                    bit.translateBy(x: x, y: y)
                    bit.rotate(by: .degrees(piece.angle - 90 * (1 - eased)))
                    let rect = CGRect(x: -piece.size.width / 2, y: -piece.size.height / 2,
                                      width: piece.size.width, height: piece.size.height)
                    let shape = piece.size.width == piece.size.height
                        ? Path(ellipseIn: rect)
                        : Path(roundedRect: rect, cornerRadius: 2)
                    bit.fill(shape, with: .color(GH.PlantPage.confetti[piece.color]))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Remembers on this phone which plants already had a given confetti today,
/// so it plays once a day per plant. Each use has its own `key`, so the tile's
/// puff doesn't use up the plant page's drift.
enum ConfettiDayLedger {
    /// The Plants-tab tile's puff.
    static let tileKey = "plantsTab.anniversaryPuff"

    /// The pure part: given what's stored (plant id -> day stamp), whether
    /// this plant plays today, and what to store afterwards. Only today's
    /// entries are worth keeping.
    static func decide(
        stored: [String: String],
        plantID: UUID?,
        today: String
    ) -> (plays: Bool, updated: [String: String]) {
        guard let plantID else { return (false, stored) }
        if stored[plantID.uuidString] == today { return (false, stored) }
        var updated = stored.filter { $0.value == today }
        updated[plantID.uuidString] = today
        return (true, updated)
    }

    /// True the first time it's asked for this plant today, then records the day.
    static func shouldPlay(
        key: String,
        plantID: UUID?,
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let today = PlantPage.ConfettiLedger.dayStamp(now, calendar: calendar)
        let stored = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let result = decide(stored: stored, plantID: plantID, today: today)
        if result.plays { defaults.set(result.updated, forKey: key) }
        return result.plays
    }
}
