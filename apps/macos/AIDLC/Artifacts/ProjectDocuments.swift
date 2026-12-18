import AppKit
import Combine
import CryptoKit
import PDFKit
import SwiftUI
import WebKit

enum ProjectDocuments {
    struct Artifact: Decodable, Identifiable {
        let path: String
        let title: String
        let group: String
        var id: String { path }
    }

    struct Entry: Decodable, Identifiable {
        let path: String
        let name: String
        let directory: Bool
        var id: String { path }
    }

    struct Page: Decodable {
        let entries: [Entry]
        let next: Int?
    }

    struct File: Decodable, Equatable {
        let path: String
        let mimeType: String
        let data: Data

        var checksum: String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

@MainActor
final class ProjectFileTree: ObservableObject {
    private struct Workspace {
        var expanded: Set<String> = ["."]
        var files = false
        var artifactQuery = ""
    }

    @Published private var workspaces: [UUID: Workspace] = [:]

    func expanded(_ id: UUID) -> Set<String> { workspaces[id]?.expanded ?? ["."] }
    func browsingFiles(_ id: UUID) -> Bool { workspaces[id]?.files ?? false }
    func browse(_ files: Bool, project: UUID) { workspaces[project, default: Workspace()].files = files }
    func artifactQuery(_ id: UUID) -> String { workspaces[id]?.artifactQuery ?? "" }
    func filterArtifacts(_ query: String, project: UUID) { workspaces[project, default: Workspace()].artifactQuery = query }

    func toggleFolder(_ path: String, project: UUID) {
        if !workspaces[project, default: Workspace()].expanded.insert(path).inserted {
            workspaces[project]?.expanded.remove(path)
        }
    }
}

@MainActor
private final class ProjectFilesModel: ObservableObject {
    struct State {
        var pages: [String: ProjectDocuments.Page] = [:]
        var loading: Set<String> = []
        var errors: [String: String] = [:]
    }

    @Published private(set) var state = State()
    private var generation = UUID()

    func reload(project: ChatHistoryStore.Project, folders: Set<String>) async {
        generation = UUID()
        state = State()
        for path in folders.sorted() {
            guard !Task.isCancelled else { return }
            await load(path, project: project)
        }
    }

    func load(_ path: String, project: ChatHistoryStore.Project, next: Int? = nil) async {
        guard state.loading.insert(path).inserted else { return }
        let request = generation
        defer { if generation == request { state.loading.remove(path) } }
        do {
            let page = try await AIDLCHelper.projectRequest(ProjectDocuments.Page.self, "files", workspace: project.path,
                                                          [path, String(next ?? 0)])
            guard !Task.isCancelled, generation == request else { return }
            let old = next == nil ? [] : state.pages[path]?.entries ?? []
            state.pages[path] = ProjectDocuments.Page(entries: old + page.entries, next: page.next)
            state.errors[path] = nil
        } catch {
            if !Task.isCancelled, generation == request { state.errors[path] = error.localizedDescription }
        }
    }
}

@MainActor
private final class ProjectPreviewModel: ObservableObject {
    enum State {
        case loading
        case loaded(ProjectDocuments.File)
        case failed(String)
    }

    @Published private(set) var state = State.loading
    @Published private(set) var refreshing = false
    private var requestID = UUID()

    var file: ProjectDocuments.File? {
        if case .loaded(let file) = state { return file }
        return nil
    }

    var failure: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    func load(_ path: String, project: ChatHistoryStore.Project, expected: String?) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        requestID = request
        refreshing = file != nil
        if !refreshing { state = .loading }
        defer { if requestID == request { refreshing = false } }
        do {
            let loaded = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "read", workspace: project.path, [path])
            guard !Task.isCancelled, requestID == request else { return }
            if let expected, loaded.checksum != expected {
                throw ProjectDocuments.Failure(message: "O arquivo mudou. Atualize o andamento e abra a revisão atual.")
            }
            if loaded != file { state = .loaded(loaded) }
        } catch {
            guard !Task.isCancelled, requestID == request else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func fail(_ message: String) {
        requestID = UUID()
        refreshing = false
        state = .failed(message)
    }
}

struct ArtifactSearchRequest: Equatable {
    let projectID: UUID
    private let id = UUID()
}

struct ProjectDocumentsPane: View {
    let project: ChatHistoryStore.Project
    let artifacts: [ProjectDocuments.Artifact]
    let revision: Int
    let activeDocumentPath: String?
    @ObservedObject var treeState: ProjectFileTree
    @Binding var searchRequest: ArtifactSearchRequest?
    let openFile: (String, Bool) -> Void
    let openReport: (String) -> Void
    let close: () -> Void

    @Environment(\.appearsActive) private var windowActive
    @State private var localRevision = 0
    @StateObject private var model = ProjectFilesModel()
    @FocusState private var artifactFilterFocused: Bool
    private var pages: [String: ProjectDocuments.Page] { model.state.pages }
    private var loading: Set<String> { model.state.loading }
    private var folderErrors: [String: String] { model.state.errors }
    private var matchingArtifacts: [ProjectDocuments.Artifact] {
        let query = treeState.artifactQuery(project.id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return artifacts }
        return artifacts.filter { $0.title.localizedStandardContains(query) || $0.path.localizedStandardContains(query) }
    }

    var body: some View {
        let browsingFiles = treeState.browsingFiles(project.id)
        let fileRevision: Int? = browsingFiles ? revision + localRevision : nil
        let visibleArtifacts = matchingArtifacts
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    documentModePicker
                    Spacer(minLength: 0)
                    panelActions(browsingFiles: browsingFiles)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    documentModePicker
                    panelActions(browsingFiles: browsingFiles)
                }
            }
            .controlSize(.small)
            .padding(8)
            if !browsingFiles && !artifacts.isEmpty {
                artifactFilter
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if browsingFiles {
                        ForEach(tree(".", depth: 0)) { row in
                            treeRow(row)
                        }
                    } else if artifacts.isEmpty {
                        Text("Os documentos aparecem aqui conforme o AI-DLC avança.")
                            .foregroundStyle(AppTypography.secondaryText)
                    } else if visibleArtifacts.isEmpty {
                        Text("Nenhum artefato corresponde ao filtro.")
                            .foregroundStyle(AppTypography.secondaryText)
                    } else {
                        let groups = artifactGroups(visibleArtifacts)
                        ForEach(groups, id: \.name) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.name).font(AppTypography.label).accessibilityAddTraits(.isHeader)
                                ForEach(group.items) { file in fileButton(file.path, title: file.title) }
                            }
                            .padding(.bottom, 5)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(AppTypography.detail)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .task(id: fileRevision) {
            guard fileRevision != nil else { return }
            await model.reload(project: project, folders: treeState.expanded(project.id))
        }
    }

    private var documentModePicker: some View {
        Picker("Documentos", selection: Binding(get: { treeState.browsingFiles(project.id) },
                                                set: { treeState.browse($0, project: project.id) })) {
            Text("Artefatos").tag(false)
            Text("Arquivos").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }

    private func panelActions(browsingFiles: Bool) -> some View {
        HStack(spacing: 4) {
            if browsingFiles {
                Button { localRevision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help("Atualizar arquivos").accessibilityLabel("Atualizar arquivos")
            }
            Button("Fechar painel", systemImage: "sidebar.right", action: close).labelStyle(.iconOnly)
        }
        .fixedSize()
    }

    private var artifactFilter: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filtrar artefatos", text: Binding(get: { treeState.artifactQuery(project.id) },
                                                        set: { treeState.filterArtifacts($0, project: project.id) }))
                .textFieldStyle(.plain)
                .focused($artifactFilterFocused)
                .task(id: searchRequest) {
                    guard let request = searchRequest, request.projectID == project.id else { return }
                    await Task.yield()
                    guard !Task.isCancelled, request == searchRequest else { return }
                    artifactFilterFocused = true
                    searchRequest = nil
                }
                .accessibilityIdentifier("artifact-filter")
                .accessibilityHint("Digite um título ou caminho. Enter abre o único resultado.")
                .onSubmit {
                    let matches = matchingArtifacts
                    if matches.count == 1, let item = matches.first { openArtifact(item.path) }
                }
            if !treeState.artifactQuery(project.id).isEmpty {
                Button {
                    treeState.filterArtifacts("", project: project.id)
                    artifactFilterFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(WorkspaceButtonStyle())
                .accessibilityLabel("Limpar filtro de artefatos")
            }
        }
        .font(AppTypography.detail)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            if artifactFilterFocused && windowActive {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func artifactGroups(_ visible: [ProjectDocuments.Artifact]) -> [(name: String, items: [ProjectDocuments.Artifact])] {
        let itemsByGroup = Dictionary(grouping: visible, by: \.group)
        var seen: Set<String> = []
        return artifacts.compactMap { artifact in
            guard seen.insert(artifact.group).inserted, let items = itemsByGroup[artifact.group] else { return nil }
            return (artifact.group, items)
        }
    }

    private struct TreeRow: Identifiable {
        let entry: ProjectDocuments.Entry?
        let folder: String
        let depth: Int
        var id: String { entry?.path ?? "more:" + folder }
    }

    private func tree(_ path: String, depth: Int) -> [TreeRow] {
        guard let page = pages[path] else { return [TreeRow(entry: nil, folder: path, depth: depth)] }
        var rows: [TreeRow] = []
        for entry in page.entries {
            rows.append(TreeRow(entry: entry, folder: path, depth: depth))
            if entry.directory && treeState.expanded(project.id).contains(entry.path) && depth < 64 {
                rows.append(contentsOf: tree(entry.path, depth: depth + 1))
            }
        }
        if page.entries.isEmpty || page.next != nil || folderErrors[path] != nil {
            rows.append(TreeRow(entry: nil, folder: path, depth: depth))
        }
        return rows
    }

    @ViewBuilder private func treeRow(_ row: TreeRow) -> some View {
        Group {
            if let entry = row.entry {
                if entry.directory {
                    let expanded = treeState.expanded(project.id).contains(entry.path)
                    Button {
                        treeState.toggleFolder(entry.path, project: project.id)
                        if pages[entry.path] == nil && treeState.expanded(project.id).contains(entry.path) {
                            Task { await model.load(entry.path, project: project) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 10)
                            Label(entry.name, systemImage: "folder")
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .accessibilityLabel(expanded ? "Recolher \(entry.name)" : "Expandir \(entry.name)")
                    .accessibilityIdentifier("project-folder-\(entry.path)")
                } else {
                    fileButton(entry.path, title: entry.name)
                }
            } else if loading.contains(row.folder) || (pages[row.folder] == nil && folderErrors[row.folder] == nil) {
                ProgressView("Carregando arquivos…").controlSize(.small)
            } else if let error = folderErrors[row.folder] {
                VStack(alignment: .leading) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Tentar novamente") { Task { await model.load(row.folder, project: project, next: pages[row.folder]?.next) } }
                }
            } else if let next = pages[row.folder]?.next {
                Button("Carregar mais") { Task { await model.load(row.folder, project: project, next: next) } }
            } else {
                Text("Pasta vazia").foregroundStyle(.secondary)
            }
        }
        .padding(.leading, CGFloat(min(row.depth, 16)) * 12)
    }

    private func fileButton(_ path: String, title: String) -> some View {
        let selected = activeDocumentPath == path
        return Button {
            openArtifact(path)
        } label: {
            HStack(spacing: 6) {
                Label(title, systemImage: WorkspaceDocument.isDiagram(path) ? "point.3.connected.trianglepath.dotted" : "doc.text")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").font(AppTypography.metadata)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WorkspaceButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("project-document-\(path)")
        .help(path)
        .contextMenu {
            Button("Fixar aba") { openFile(path, true) }
            if WorkspaceDocument.isReport(path) {
                Button("Abrir no navegador") { openReport(path) }
            } else {
                Button("Abrir no navegador · Em Breve") {}.disabled(true)
            }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { openFile(path, true) })
    }

    private func openArtifact(_ path: String) {
        if path == WorkspaceDocument.prototypePath { openReport(path) } else { openFile(path, false) }
    }

}

struct ProjectDocumentReader: View {
    let project: ChatHistoryStore.Project
    let document: WorkspaceDocument
    var inBrowser = false
    let revision: Int
    let onMode: (WorkspaceDocument.Mode) -> Void
    let onOpenReport: () -> Void
    let onOpenSource: () -> Void
    let onLink: (ProjectDocumentLink.Destination) -> Void
    var onPresented: (() -> Void)? = nil
    var artifacts: [String: String]? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appearsActive) private var windowActive
    @StateObject private var preview = ProjectPreviewModel()
    private var file: ProjectDocuments.File? { preview.file }
    private var failure: String? { preview.failure }
    @State private var retry = 0
    @State private var linkError: String?
    @State private var reportNotice: String?

    private var ext: String { URL(fileURLWithPath: document.path).pathExtension.lowercased() }
    private var isHTML: Bool { WorkspaceDocument.isReport(document.path) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(document.path).font(AppTypography.label).lineLimit(1).help(document.path)
                Spacer(minLength: 4)
                if preview.refreshing {
                    ProgressView().controlSize(.small).accessibilityLabel("Atualizando documento")
                }
                if file != nil && (["md", "markdown"].contains(ext) || WorkspaceDocument.isDiagram(document.path)) {
                    Button(document.mode == .source ? "Ler documento" : "Ver fonte") {
                        onMode(document.mode == .source ? .preview : .source)
                    }
                }
                if file != nil && isHTML {
                    if inBrowser {
                        Button("Ver fonte", action: onOpenSource)
                    } else {
                        Button(document.mode == .source ? "Visualizar relatório" : "Ver fonte") {
                            onMode(document.mode == .source ? .preview : .source)
                        }
                        Button("Abrir no navegador", action: onOpenReport)
                    }
                }
                Button("Revelar no Finder", systemImage: "folder") { reveal() }
                    .labelStyle(.iconOnly)
                    .help("Revelar no Finder")
            }
            .font(AppTypography.detail)
            .padding(10)
            Divider()
            if let linkError {
                HStack {
                    Label(linkError, systemImage: "exclamationmark.circle")
                        .textSelection(.enabled)
                    Spacer()
                    Button("Dispensar") { self.linkError = nil }
                }
                .font(AppTypography.detail)
                .padding(8)
                .accessibilityIdentifier("project-reference-error")
            }
            if let failure {
                VStack(spacing: 8) {
                    Text(failure)
                    Button("Tentar novamente") { retry += 1 }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let file {
                reader(file)
            } else {
                ProgressView("Abrindo documento…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: revision + retry) {
            await preview.load(document.path, project: project, expected: artifacts?[document.path])
        }
        .onChange(of: windowActive) { if $0 { retry += 1 } }
    }

    @ViewBuilder private func reader(_ file: ProjectDocuments.File) -> some View {
        if isHTML && (inBrowser || document.mode == .preview) {
            VStack(spacing: 0) {
                if let reportNotice {
                    Label(reportNotice, systemImage: "info.circle")
                        .font(AppTypography.detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .accessibilityIdentifier("project-html-notice")
                }
                LocalReportView(project: project, file: file, onPresented: onPresented, artifacts: artifacts,
                                onNotice: { reportNotice = $0 })
                    .accessibilityIdentifier("project-html-preview")
            }
            .onDisappear { reportNotice = nil }
        } else if WorkspaceDocument.isDiagram(document.path), document.mode == .preview {
            DiagramPreview(project: project, source: file, onPresented: onPresented)
        } else if ext == "pdf", let pdf = PDFDocument(data: file.data) {
            ProjectPDFView(document: pdf)
        } else if file.mimeType.hasPrefix("image/"), let image = NSImage(data: file.data) {
            Image(nsImage: image).resizable().scaledToFit().padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(document.path)
        } else if let content = String(data: file.data, encoding: .utf8) {
            ScrollViewReader { scroll in
                ScrollView {
                    Group {
                        if MermaidBundle.isMermaid(ext), document.mode == .preview {
                            MermaidDiagramView(source: content, dark: colorScheme == .dark)
                        } else if ["md", "markdown"].contains(ext), document.mode == .preview {
                            ChatMarkdownView(source: content, dark: colorScheme == .dark, projectLinks: true,
                                             projectDirectory: (document.path as NSString).deletingLastPathComponent,
                                             projectDocument: document.path, hideHTMLComments: true)
                                .environment(\.openURL, OpenURLAction { url in
                                    guard let link = ProjectDocumentLink(url) else { return .systemAction }
                                    guard let destination = link.resolve(in: project.path) else {
                                        linkError = "Referência não encontrada no projeto: \(link.path)"
                                        return .handled
                                    }
                                    linkError = nil
                                    if destination.path == document.path, let anchor = destination.anchor {
                                        scroll.scrollTo(anchor, anchor: .top)
                                    } else {
                                        onLink(destination)
                                    }
                                    return .handled
                                })
                                .task(id: document.anchor) {
                                    if let anchor = document.anchor {
                                        await Task.yield()
                                        scroll.scrollTo(anchor, anchor: .top)
                                    }
                                }
                        } else {
                            Text(CodeHighlight.text(content, language: ChatMarkdown.language(forPath: document.path),
                                                    dark: colorScheme == .dark))
                                .font(AppTypography.code).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            }
            .accessibilityIdentifier("project-document-preview")
            .onAppear { onPresented?() }
        } else {
            Text("Use o Finder para abrir este formato.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func reveal() {
        let components = document.path.split(separator: "/", omittingEmptySubsequences: false)
        guard document.path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:\0")) == nil,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }) else {
            preview.fail("O caminho está fora dos arquivos do projeto.")
            return
        }
        let root = URL(fileURLWithPath: project.path).resolvingSymlinksInPath()
        let item = root.appendingPathComponent(document.path).resolvingSymlinksInPath()
        guard item.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: item.path) else {
            preview.fail("O arquivo está fora do projeto ou foi removido.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([item])
    }
}

private struct DiagramPreview: View {
    let project: ChatHistoryStore.Project
    let source: ProjectDocuments.File
    let onPresented: (() -> Void)?
    @StateObject private var viewer = ChatImageViewer()
    @State private var image: NSImage?
    @State private var message: String?

    var body: some View {
        Group {
            if let image {
                Button { viewer.show(image, title: "Diagrama", imageLabel: "Diagrama ampliado") } label: {
                    Image(nsImage: image).resizable().scaledToFit().padding(12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ampliar diagrama")
            } else if let message {
                Label(message, systemImage: "exclamationmark.circle").padding(16)
                    .accessibilityIdentifier("diagram-preview-error")
            } else {
                ProgressView("Renderizando diagrama…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: source.data) {
            image = nil
            message = nil
            do {
                let preview = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "render-diagram", workspace: project.path,
                                                                  [source.path, source.checksum])
                guard !Task.isCancelled else { return }
                guard let rendered = NSImage(data: preview.data) else {
                    throw ProjectDocuments.Failure(message: "Não foi possível abrir a imagem do diagrama.")
                }
                image = rendered
                onPresented?()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
        .onDisappear { viewer.close() }
    }
}

private struct ProjectPDFView: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}

private struct LocalReportView: NSViewRepresentable {
    let project: ChatHistoryStore.Project
    let file: ProjectDocuments.File
    let onPresented: (() -> Void)?
    let artifacts: [String: String]?
    let onNotice: (String?) -> Void

    func makeCoordinator() -> Loader { Loader(project: project, file: file, artifacts: artifacts) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(context.coordinator, forURLScheme: "aidlc-report")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        let loader = context.coordinator
        loader.onPresented = onPresented
        loader.onNotice = onNotice
        guard loader.loaded != file.data else { return }
        loader.file = file
        loader.loaded = file.data
        var request = URLComponents()
        request.scheme = "aidlc-report"
        request.host = "project"
        request.path = "/" + file.path
        if let url = request.url { view.load(URLRequest(url: url)) }
    }

    private static let policy = "default-src 'none'; img-src aidlc-report:; style-src aidlc-report: 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    @MainActor final class Loader: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
        let project: ChatHistoryStore.Project
        let artifacts: [String: String]?
        var file: ProjectDocuments.File
        var loaded: Data?
        var onPresented: (() -> Void)?
        var onNotice: ((String?) -> Void)?
        private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(project: ChatHistoryStore.Project, file: ProjectDocuments.File, artifacts: [String: String]?) {
            self.project = project
            self.file = file
            self.artifacts = artifacts
        }

        func webView(_ view: WKWebView, decidePolicyFor navigation: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = navigation.request.url
            return url?.scheme == "aidlc-report" && url?.host == "project" && url?.query == nil &&
                url?.path == "/" + file.path ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView.url?.path == "/" + file.path else { return }
            onPresented?()
            let displayed = file
            // WebKit may remove disabled script tags before exposing the document to the preview.
            guard let source = String(data: displayed.data, encoding: .utf8),
                  source.range(of: #"(?i)<script(?=\s|>)"#, options: .regularExpression) != nil else {
                onNotice?(nil)
                return
            }
            // Inspect the rendered document from an isolated world while page scripts stay disabled.
            webView.evaluateJavaScript("""
                !document.body?.innerText.trim() &&
                !document.body?.querySelector('img, svg, canvas, video, audio, input, button, select, textarea')
                """, in: nil, in: .defaultClient) { [weak self] result in
                    guard let self, self.file.path == displayed.path, self.file.data == displayed.data else { return }
                    let needsServer = (try? result.get()) as? Bool == true
                    self.onNotice?(needsServer ?
                        "Este HTML usa JavaScript para montar a interface. Abra a URL do servidor do projeto no navegador do workspace." : nil)
                }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onNotice?("Não foi possível carregar a prévia HTML. \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.webView(webView, didFail: navigation, withError: error)
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            let key = ObjectIdentifier(task as AnyObject)
            let currentFile = file
            tasks[key] = Task { @MainActor in
                defer { tasks[key] = nil }
                do {
                    guard let url = task.request.url, url.host == "project",
                          url.scheme == "aidlc-report", url.query == nil else { throw URLError(.noPermissionsToReadFile) }
                    let path = String(url.path.dropFirst())
                    let parent = (currentFile.path as NSString).deletingLastPathComponent
                    if path != currentFile.path {
                        let ext = (path as NSString).pathExtension.lowercased()
                        if currentFile.path == WorkspaceDocument.prototypePath,
                           (path as NSString).deletingLastPathComponent != parent {
                            throw URLError(.noPermissionsToReadFile)
                        }
                        guard ["css", "png", "jpg", "jpeg", "gif", "webp"].contains(ext),
                              (parent.isEmpty ? !path.contains("/") : path.hasPrefix(parent + "/")) else {
                            throw URLError(.noPermissionsToReadFile)
                        }
                    }
                    let result = path == currentFile.path ? currentFile :
                        try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "read", workspace: project.path, [path])
                    if let artifacts, artifacts[path] != result.checksum { throw URLError(.resourceUnavailable) }
                    guard !Task.isCancelled else { return }
                    var headers = ["Content-Type": result.mimeType, "Content-Security-Policy": LocalReportView.policy]
                    var bytes = result.data
                    if path == currentFile.path {
                        guard let source = String(data: result.data, encoding: .utf8) else { throw URLError(.cannotDecodeRawData) }
                        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(LocalReportView.policy)\">"
                        // Place the policy before any source content, keeping the document in standards mode.
                        bytes = Data(("<!doctype html>" + meta + source).utf8)
                        headers["Content-Type"] = "text/html; charset=utf-8"
                    }
                    guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
                        throw URLError(.badServerResponse)
                    }
                    task.didReceive(response)
                    task.didReceive(bytes)
                    task.didFinish()
                } catch {
                    if !Task.isCancelled { task.didFailWithError(error) }
                }
            }
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
            tasks.removeValue(forKey: ObjectIdentifier(task as AnyObject))?.cancel()
        }
    }
}
