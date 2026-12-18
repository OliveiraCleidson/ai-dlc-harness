import CryptoKit
import SwiftUI
import WebKit

/// The bundled Mermaid and the limits of the isolated viewer.
enum MermaidBundle {
    static let version = "11.17.2"
    /// SHA-256 of `Resources/Mermaid/mermaid.min.js`. A different file is never run.
    static let digest = "581ed7d74bd9048d0e3a91363927d72ef22942d7722546b27f7cc29e35390eb8"
    static let sourceLimit = 50_000
    static let timeout: Duration = .seconds(8)
    static let languages: Set<String> = ["mermaid", "mmd"]

    static func isMermaid(_ language: String?) -> Bool { language.map { languages.contains($0.lowercased()) } ?? false }

    /// The verified bundle, or nil when the file is missing or differs from the pinned digest.
    static func verified(_ url: URL?) -> Data? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest ? data : nil
    }

    static var bundled: URL? { Bundle.main.url(forResource: "mermaid.min", withExtension: "js") }
}

/// Draws Mermaid source in a web view that has no network, no persistent
/// storage, and a restrictive content policy. The source reaches the page as
/// an argument, never as script text. Every request and refused navigation is
/// counted so tests can prove nothing left the view.
@MainActor
final class MermaidRenderer: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Outcome: Equatable, Sendable {
        case drawn(width: Double, height: Double)
        case failed(String)
    }

    static let scheme = "aidlc-mermaid"
    static let tooLarge = "O diagrama tem mais de 50 KB. O aplicativo mostra a fonte."
    static let timedOut = "O diagrama demorou demais para ser desenhado. O aplicativo mostra a fonte."
    static let unverified = "O Mermaid do aplicativo não passou na verificação de integridade."
    static let unavailable = "O Mermaid não pôde ser carregado nesta versão do macOS."

    let view: WKWebView
    private(set) var requests: [String] = []
    private(set) var refusedNavigations = 0
    private let script: Data?
    private var ready = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(script url: URL? = MermaidBundle.bundled, magnifies: Bool = false) {
        script = MermaidBundle.verified(url)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let handler = SchemeProxy()
        config.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), configuration: config)
        super.init()
        handler.owner = self
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.allowsMagnification = magnifies
        view.setValue(false, forKey: "drawsBackground")
        load()
    }

    /// Draws `source`, or explains why it shows as source instead.
    func render(_ source: String, dark: Bool, fit: Bool = true, timeout: Duration = MermaidBundle.timeout) async -> Outcome {
        guard source.utf8.count <= MermaidBundle.sourceLimit else { return .failed(Self.tooLarge) }
        guard script != nil else { return .failed(Self.unverified) }
        await pageReady()
        let once = Once<Outcome>()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            view.callAsyncJavaScript("return await window.aidlcRender(source, dark, fit)",
                                     arguments: ["source": source, "dark": dark, "fit": fit], in: nil, in: .page) { result in
                MainActor.assumeIsolated { _ = once.finish(Self.outcome(result)) }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                if once.finish(.failed(Self.timedOut)) { self?.load() }
            }
        }
    }

    /// Counts of what the drawn document holds, for the isolation tests.
    func inspect() async -> [String: Int] {
        let script = """
            const all = [...document.querySelectorAll('body *')];
            const attributes = all.flatMap(node => [...node.attributes]);
            return {
              svg: document.querySelectorAll('svg').length,
              scripts: document.querySelectorAll('body script, svg script').length,
              handlers: attributes.filter(a => a.name.toLowerCase().startsWith('on')).length,
              external: attributes.filter(a => /^(href|xlink:href|src)$/i.test(a.name) &&
                !a.value.startsWith('#') && !a.value.startsWith('data:')).length,
              objects: document.querySelectorAll('iframe, object, embed, foreignObject img').length,
              blocked: window.aidlcBlocked || 0
            };
            """
        let result = try? await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        return (result as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.intValue } ?? [:]
    }

    /// Clicks every link and node in the drawing, to prove none navigates.
    func clickEverything() async {
        _ = try? await view.callAsyncJavaScript(
            "document.querySelectorAll('a, g.node, .clickable').forEach(node => node.dispatchEvent(new MouseEvent('click', {bubbles: true})))",
            arguments: [:], in: nil, contentWorld: .page)
    }

    private func load() {
        ready = false
        view.load(URLRequest(url: URL(string: "\(Self.scheme)://diagram/index.html")!))
    }

    private func pageReady() async {
        if ready { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private static func outcome(_ result: Result<Any, any Error>) -> Outcome {
        guard case let .success(value) = result, let fields = value as? [String: Any] else {
            return .failed(unavailable)
        }
        if let error = fields["error"] as? String { return .failed(error) }
        guard let width = (fields["width"] as? NSNumber)?.doubleValue, let height = (fields["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return .failed(unavailable) }
        return .drawn(width: width, height: height)
    }

    // MARK: Isolation

    fileprivate func serve(_ task: any WKURLSchemeTask) {
        let path = task.request.url?.path ?? ""
        requests.append(path)
        let body: Data?
        let type: String
        switch (task.request.url?.host, path) {
        case ("diagram", "/index.html"): (body, type) = (Self.page, "text/html")
        case ("diagram", "/mermaid.min.js"): (body, type) = (script, "text/javascript")
        case ("diagram", "/render.js"): (body, type) = (Self.renderer, "text/javascript")
        default: (body, type) = (nil, "text/plain")
        }
        guard let url = task.request.url, let body else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = ["Content-Type": "\(type); charset=utf-8", "Content-Security-Policy": Self.policy, "Cache-Control": "no-store"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url
        if url?.scheme == Self.scheme, url?.host == "diagram", url?.path == "/index.html", url?.query == nil,
           action.targetFrame?.isMainFrame == true, action.navigationType == .other {
            return .allow
        }
        refusedNavigations += 1
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        let resumed = waiting
        waiting = []
        resumed.forEach { $0.resume() }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        refusedNavigations += 1
        return nil
    }

    private static let policy = "default-src 'none'; script-src \(scheme):; style-src 'unsafe-inline'; img-src data:; " +
        "font-src data:; connect-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"

    private static let page = Data("""
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <style>html,body{margin:0;padding:0;background:transparent;overflow:auto}#diagram svg{display:block}
        #diagram.fit svg{max-width:100%;height:auto}</style>
        <script src="\(scheme)://diagram/mermaid.min.js"></script>
        <script src="\(scheme)://diagram/render.js"></script>
        </head><body><div id="diagram"></div></body></html>
        """.utf8)

    private static let renderer = Data("""
        "use strict";
        window.aidlcBlocked = 0;
        document.addEventListener('securitypolicyviolation', () => { window.aidlcBlocked += 1; });
        let aidlcCount = 0;
        window.aidlcRender = async (source, dark, fit) => {
          const host = document.getElementById('diagram');
          host.replaceChildren();
          host.className = fit ? 'fit' : '';
          if (!window.mermaid) return { error: 'O Mermaid não pôde ser carregado nesta versão do macOS.' };
          try {
            mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: dark ? 'dark' : 'default',
              maxTextSize: \(MermaidBundle.sourceLimit), suppressErrorRendering: true,
              secure: ['secure', 'securityLevel', 'startOnLoad', 'maxTextSize', 'suppressErrorRendering', 'maxEdges'] });
            await mermaid.parse(source);
            const { svg } = await mermaid.render('aidlc-diagram-' + (++aidlcCount), source);
            // Sanitize in an inert document before the drawing reaches the page.
            const parsed = new DOMParser().parseFromString(svg, 'text/html').querySelector('svg');
            if (!parsed) return { error: 'O Mermaid não produziu um desenho.' };
            parsed.querySelectorAll('script, iframe, object, embed, img, audio, video, link, meta').forEach(node => node.remove());
            for (const node of [parsed, ...parsed.querySelectorAll('*')]) {
              for (const attribute of [...node.attributes]) {
                const name = attribute.name.toLowerCase();
                const reference = name === 'href' || name === 'xlink:href' || name === 'src';
                if (name.startsWith('on') || (reference && !attribute.value.trim().startsWith('#'))) node.removeAttribute(attribute.name);
              }
            }
            host.replaceChildren(document.importNode(parsed, true));
            const drawn = host.querySelector('svg');
            const box = drawn.viewBox && drawn.viewBox.baseVal && drawn.viewBox.baseVal.width ? drawn.viewBox.baseVal : drawn.getBBox();
            return { width: box.width, height: box.height };
          } catch (error) {
            host.replaceChildren();
            document.querySelectorAll('body > :not(#diagram):not(script)').forEach(node => node.remove());
            const message = String((error && (error.message || error.str)) || error).trim();
            return { error: message.slice(0, 600) || 'O Mermaid recusou esta fonte.' };
          }
        };
        """.utf8)
}

/// WebKit keeps a strong reference to the scheme handler; the proxy keeps
/// the renderer releasable.
private final class SchemeProxy: NSObject, WKURLSchemeHandler {
    weak var owner: MermaidRenderer?

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        MainActor.assumeIsolated { owner?.serve(task) }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Resumes a continuation once: the first of the render and the timeout wins.
@MainActor
private final class Once<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Never>?

    @discardableResult
    func finish(_ value: Value) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(returning: value)
        return true
    }
}

/// A Mermaid block: the drawing with enlargement and source, or the source
/// with the reason it could not be drawn.
struct MermaidDiagramView: View {
    let source: String
    let dark: Bool
    let enlarged: Bool
    @State private var outcome: MermaidRenderer.Outcome?
    @State private var showingSource = false
    @State private var showingEnlarged = false
    @StateObject private var holder: MermaidHolder

    init(source: String, dark: Bool, enlarged: Bool = false) {
        self.source = source
        self.dark = dark
        self.enlarged = enlarged
        _holder = StateObject(wrappedValue: MermaidHolder(magnifies: enlarged))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Diagrama").font(AppTypography.label).foregroundStyle(AppTypography.secondaryText)
                Spacer()
                if case .drawn = outcome, !enlarged {
                    Button("Ampliar") { showingEnlarged = true }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("mermaid-enlarge")
                }
                Button(showingSource ? "Ocultar fonte" : "Ver fonte") { showingSource.toggle() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("mermaid-source-toggle")
            }
            .font(AppTypography.detail)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            Divider()
            drawing
            if showingSource || isFailure {
                Divider()
                ScrollView(.horizontal) {
                    Text(CodeHighlight.text(source, language: "mermaid", dark: dark))
                        .font(AppTypography.code)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(11)
                }
                .accessibilityIdentifier("mermaid-source")
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
        .task(id: "\(dark)|\(source)") {
            outcome = nil
            outcome = await holder.renderer.render(source, dark: dark, fit: !enlarged)
        }
        .sheet(isPresented: $showingEnlarged) {
            VStack(alignment: .trailing, spacing: 8) {
                MermaidDiagramView(source: source, dark: dark, enlarged: true)
                    .frame(maxHeight: .infinity, alignment: .top)
                Button("Fechar") { showingEnlarged = false }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 720)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mermaid-diagram")
    }

    private var isFailure: Bool { if case .failed = outcome { true } else { false } }

    @ViewBuilder private var drawing: some View {
        switch outcome {
        case nil:
            ProgressView("Desenhando diagrama…").controlSize(.small).frame(maxWidth: .infinity).frame(height: 80)
        case let .drawn(width, height):
            MermaidWebView(view: holder.renderer.view)
                .frame(maxWidth: enlarged ? .infinity : width, maxHeight: enlarged ? .infinity : nil)
                .aspectRatio(enlarged ? nil : width / height, contentMode: .fit)
                .frame(maxHeight: enlarged ? .infinity : 560)
                .padding(enlarged ? 0 : 8)
                .accessibilityLabel("Diagrama Mermaid desenhado. Use Ver fonte para ler o texto do diagrama.")
        case let .failed(reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(11)
                .accessibilityIdentifier("mermaid-error")
        }
    }
}

@MainActor
private final class MermaidHolder: ObservableObject {
    let renderer: MermaidRenderer
    init(magnifies: Bool) { renderer = MermaidRenderer(magnifies: magnifies) }
}

private struct MermaidWebView: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
