import AppKit
import SwiftUI
import WebKit

@MainActor
final class WorkspaceBrowserModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var url: URL?
    @Published private(set) var loading = false
    @Published private(set) var failure: String?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    let webView: WKWebView

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    static func accepts(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return false }
        return true
    }

    func navigate(_ address: String) {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = input.contains("://") ? input : "https://\(input)"
        guard !input.isEmpty, let target = URL(string: value), Self.accepts(target) else {
            failure = "Digite um endereço HTTP ou HTTPS válido."
            return
        }
        failure = nil
        webView.load(URLRequest(url: target))
    }

    func stop() { webView.stopLoading() }
    func back() { webView.goBack() }
    func forward() { webView.goForward() }
    func reload() { webView.reload() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.targetFrame?.isMainFrame == false {
            let allowed = Self.accepts(url) || ["about", "data", "blob"].contains(url.scheme?.lowercased() ?? "")
            return allowed ? .allow : .cancel
        }
        guard Self.accepts(url) else { return .cancel }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        guard response.canShowMIMEType, let url = response.response.url, Self.accepts(url) else {
            loading = false
            failure = "Este conteúdo não pode ser exibido nesta aba."
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failure = nil
        loading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { updateLocation() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        updateLocation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { present(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        present(error)
    }

    private func updateLocation() {
        url = webView.url
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    private func present(_ error: Error) {
        loading = false
        if (error as NSError).code != NSURLErrorCancelled { failure = error.localizedDescription }
        updateLocation()
    }
}

struct WorkspaceBrowser: View {
    @ObservedObject var model: WorkspaceBrowserModel
    @State private var address = ""
    @FocusState private var editingAddress: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("Voltar", systemImage: "chevron.left", action: model.back)
                    .labelStyle(.iconOnly).disabled(!model.canGoBack)
                Button("Avançar", systemImage: "chevron.right", action: model.forward)
                    .labelStyle(.iconOnly).disabled(!model.canGoForward)
                Button(model.loading ? "Parar" : "Recarregar",
                       systemImage: model.loading ? "xmark" : "arrow.clockwise") {
                    if model.loading { model.stop() } else { model.reload() }
                }
                .labelStyle(.iconOnly).disabled(model.url == nil && !model.loading)
                TextField("Endereço", text: $address).focused($editingAddress)
                    .accessibilityIdentifier("workspace-browser-address")
                    .onSubmit {
                        model.navigate(address)
                        editingAddress = false
                    }
            }
            .padding(9)
            Divider()
            if let error = model.failure {
                Text(error).font(AppTypography.detail).foregroundStyle(.secondary)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
            WebSurface(webView: model.webView)
        }
        .onAppear {
            address = model.url?.absoluteString ?? address
            editingAddress = model.url == nil
        }
        .onChange(of: model.url) { url in
            if let url, !editingAddress { address = url.absoluteString }
        }
    }
}

private struct WebSurface: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
