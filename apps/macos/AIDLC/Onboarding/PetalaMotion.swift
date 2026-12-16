import Foundation

struct PetalaPose {
    var x: Double = 0
    var y: Double = 0
    var roll: Double = 0
    var yaw: Double = 0
    var pitch: Double = 0
    var zoom: Double = 0
    var stretch: Double = 0

    static func floating(at time: TimeInterval) -> Self {
        let cycle = time * 2 * .pi / 3.6
        return Self(
            x: 3 * sin(cycle), y: -6 * sin(cycle), roll: 2 * sin(cycle - 0.4),
            yaw: 4 * sin(cycle - 0.7), stretch: 0.012 * sin(cycle)
        )
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            x: lhs.x + rhs.x, y: lhs.y + rhs.y, roll: lhs.roll + rhs.roll,
            yaw: lhs.yaw + rhs.yaw, pitch: lhs.pitch + rhs.pitch,
            zoom: lhs.zoom + rhs.zoom, stretch: lhs.stretch + rhs.stretch
        )
    }

    static func * (pose: Self, amount: Double) -> Self {
        Self(
            x: pose.x * amount, y: pose.y * amount, roll: pose.roll * amount,
            yaw: pose.yaw * amount, pitch: pose.pitch * amount,
            zoom: pose.zoom * amount, stretch: pose.stretch * amount
        )
    }
}

struct PetalaMotion: Identifiable {
    let name: String
    let duration: TimeInterval
    let poses: [PetalaPose]

    var id: String { name }

    static let floating = Self(name: "Flutuar", duration: 0, poses: [])

    static let previews = [
        floating,
        Self(name: "Cumprimentar", duration: 1.15, poses: [
            .init(x: -7, y: -8, roll: -10, yaw: -12, stretch: 0.035),
            .init(x: 8, y: -13, roll: 9, yaw: 14, pitch: -6),
            .init(x: -4, y: -6, roll: -5, yaw: -6),
        ]),
        Self(name: "Espiar", duration: 1.2, poses: [
            .init(x: -8, y: 4, roll: -5, yaw: -8, zoom: -0.04),
            .init(x: 24, y: -5, roll: 10, yaw: 24, pitch: -9, zoom: 0.08),
            .init(x: 21, y: -7, roll: 8, yaw: 20, pitch: -6, zoom: 0.06),
        ]),
        Self(name: "Comemorar", duration: 1.15, poses: [
            .init(y: 13, pitch: 6, stretch: -0.10),
            .init(y: -35, roll: -9, pitch: -7, zoom: 0.07, stretch: 0.085),
            .init(y: 6, roll: 5, stretch: -0.06),
            .init(y: -11, roll: -3, stretch: 0.025),
        ]),
    ]

    func offset(at elapsed: TimeInterval) -> PetalaPose {
        guard elapsed >= 0, elapsed < duration else { return PetalaPose() }

        let position = elapsed / duration * Double(poses.count + 1)
        let index = min(Int(position), poses.count)
        let start = index == 0 ? PetalaPose() : poses[index - 1]
        let end = index == poses.count ? PetalaPose() : poses[index]
        let weight = smoothstep(position - Double(index))
        return start * (1 - weight) + end * weight
    }
}

struct PetalaPlayback {
    let motion: PetalaMotion
    let startedAt: Date
    let previousOffset: PetalaPose

    func offset(at date: Date) -> PetalaPose {
        let elapsed = max(0, date.timeIntervalSince(startedAt))
        let settling = 1 - smoothstep(min(1, elapsed / 0.18))
        return motion.offset(at: elapsed) + previousOffset * settling
    }
}

struct WelcomeEntrance {
    static let duration: TimeInterval = 1.53

    let elapsed: TimeInterval

    var reveal: Double {
        smoothstep(min(1, max(0, (elapsed - 1.25) / 0.28)))
    }

    func pose(from edge: Double) -> PetalaPose {
        let progress = smoothstep(min(1, max(0, (elapsed - 0.15) / 1.1)))
        let remaining = 1 - progress
        let lift = sin(.pi * progress)
        let drift = PetalaPose(
            x: edge * remaining, y: 28 * remaining - 30 * lift,
            roll: -10 * remaining + 7 * lift, yaw: -14 * remaining + 16 * lift,
            pitch: -8 * lift, zoom: -0.18 * remaining + 0.035 * lift
        )
        return PetalaPose.floating(at: max(0, elapsed)) + drift
    }
}

private func smoothstep(_ progress: Double) -> Double {
    progress * progress * (3 - 2 * progress)
}
