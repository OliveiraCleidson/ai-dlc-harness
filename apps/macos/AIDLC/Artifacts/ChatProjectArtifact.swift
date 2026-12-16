import SwiftUI

struct ChatProjectArtifact {
    let url: URL
    let path: String

    static func first(in markdown: String) -> Self? {
        for block in ChatMarkdown.blocks(in: markdown, projectLinks: true) {
            guard case .prose(let text, _, _, _) = block else { continue }
            for run in text.runs {
                guard let url = run.link, let link = ProjectDocumentLink(url), link.absolutePath == nil,
                      ProjectDocumentLink.isWorkspacePath(link.path), !link.path.hasPrefix(".aidlc"),
                      !link.path.hasPrefix("tmp/") else { continue }
                let suffix = URL(fileURLWithPath: link.path).pathExtension.lowercased()
                if ["md", "markdown", "txt", "html", "htm", "mmd", "mermaid", "excalidraw", "json", "yaml", "yml", "pdf"].contains(suffix) {
                    return .init(url: url, path: link.path)
                }
            }
        }
        return nil
    }
}

struct ProjectArtifactPreview: View {
    let artifact: ChatProjectArtifact
    let root: String
    let open: (ProjectDocumentLink.Destination) -> Void

    @State private var expanded = false
    @State private var preview: ChatProjectArtifactCard.Preview = .collapsed
    @State private var openError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ChatProjectArtifactCard(path: artifact.path, preview: expanded ? preview : .collapsed, togglePreview: {
                expanded.toggle()
                preview = expanded ? .loading : .collapsed
                openError = false
            }, open: {
                guard let destination = ProjectDocumentLink(artifact.url)?.resolve(in: root) else {
                    openError = true
                    return
                }
                openError = false
                open(destination)
            })
            if openError {
                Text("O artefato está indisponível neste projeto.").foregroundStyle(.secondary)
                    .font(AppTypography.metadata)
            }
        }
        .task(id: expanded) {
            guard expanded else { return }
            guard let destination = ProjectDocumentLink(artifact.url)?.resolve(in: root),
                  let file = try? await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "preview",
                                                                 workspace: root, [destination.path]),
                  let text = String(data: file.data, encoding: .utf8) else {
                if !Task.isCancelled { preview = .unavailable }
                return
            }
            guard !Task.isCancelled else { return }
            preview = .text(text)
        }
    }
}
