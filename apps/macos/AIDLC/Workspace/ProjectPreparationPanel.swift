import SwiftUI

/// Reads the preparation documents for the side panel. It reads again when
/// a turn ends or the project documents change.
struct ProjectPreparationPanel: View {
    let project: ChatHistoryStore.Project
    let vision: Bool
    let environment: Bool
    let refresh: String
    let open: (String) -> Void
    @State private var outlines: [PreparationOutline] = []
    @State private var loading = false

    private var exists: [String: Bool] { ["vision.md": vision, "tech-env.md": environment] }

    var body: some View {
        PreparationPanel(outlines: outlines.isEmpty ? placeholder : outlines, loading: loading, open: open)
            .task(id: "\(project.id)|\(vision)|\(environment)|\(refresh)") { await load() }
    }

    private var placeholder: [PreparationOutline] {
        PreparationOutline.paths.compactMap { PreparationOutline.outline(path: $0, text: nil) }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        var read: [PreparationOutline] = []
        for path in PreparationOutline.paths {
            var text: String?
            var failure: String?
            if exists[path] == true {
                do {
                    let file = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "read", workspace: project.path, [path])
                    text = String(decoding: file.data, as: UTF8.self)
                } catch {
                    failure = error.localizedDescription
                }
            }
            guard !Task.isCancelled else { return }
            if let outline = PreparationOutline.outline(path: path, text: text, failure: failure) { read.append(outline) }
        }
        outlines = read
    }
}
