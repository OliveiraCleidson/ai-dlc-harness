import SwiftUI

struct PetalaView: View {
    let playback: PetalaPlayback?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var appearedAt = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || scenePhase != .active)) { context in
            let idle = PetalaPose.floating(at: context.date.timeIntervalSince(appearedAt))
            let pose = reduceMotion ? PetalaPose() : idle + (playback?.offset(at: context.date) ?? PetalaPose())

            PetalaFrame(image: Image("Petala"), pose: pose)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pétala, a fantasminha rosa")
    }
}

struct PetalaFrame: View {
    let image: Image
    let pose: PetalaPose

    var body: some View {
        ZStack {
            Ellipse()
                .fill(.black)
                .frame(width: 108, height: 14)
                .blur(radius: 6)
                .scaleEffect(1 + pose.y / 160)
                .opacity(0.18 + pose.y / 400)
                .offset(x: pose.x / 2, y: 110)

            image
                .resizable()
                .scaledToFit()
                .frame(width: 218, height: 218)
                .scaleEffect(x: 1 + pose.zoom - pose.stretch, y: 1 + pose.zoom + pose.stretch)
                .rotation3DEffect(.degrees(pose.pitch), axis: (x: 1, y: 0, z: 0))
                .rotation3DEffect(.degrees(pose.yaw), axis: (x: 0, y: 1, z: 0))
                .rotationEffect(.degrees(pose.roll))
                .offset(x: pose.x, y: pose.y)
        }
        .frame(width: 320, height: 272)
    }
}

struct PetalaPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = PetalaMotion.floating.id
    @State private var playback: PetalaPlayback?

    var body: some View {
        VStack(spacing: 12) {
            PetalaView(playback: playback)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))

            HStack {
                Picker("Movimento", selection: Binding(
                    get: { selection },
                    set: { id in
                        selection = id
                        play(id)
                    }
                )) {
                    ForEach(PetalaMotion.previews) { motion in
                        Text(motion.name).tag(motion.id)
                    }
                }
                .pickerStyle(.menu)

                Button("Reproduzir") { play(selection) }
                    .disabled(reduceMotion || selection == PetalaMotion.floating.id)
            }
            .frame(width: 320)
        }
    }

    private func play(_ id: String) {
        guard !reduceMotion, let motion = PetalaMotion.previews.first(where: { $0.id == id }) else { return }
        let now = Date.now
        playback = PetalaPlayback(motion: motion, startedAt: now, previousOffset: playback?.offset(at: now) ?? PetalaPose())
    }
}
