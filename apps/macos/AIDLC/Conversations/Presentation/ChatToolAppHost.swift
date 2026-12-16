import SwiftUI
import WebKit

/// One resource and result from a single tool invocation. A new session gets a new web view.
struct ChatToolApp: Equatable {
    let invocation: UUID
    let resourceURI: URL
    let html: String
    let fallback: String

    var valid: Bool {
        resourceURI.scheme == "ui" && resourceURI.host != nil && resourceURI.user == nil &&
        resourceURI.password == nil && (1...65_536).contains(html.utf8.count) && fallback.utf8.count <= 8_192
    }
}

struct ChatToolAppHost: View {
    let tool: ChatToolApp
    let negotiated: Bool
    let inspect: (() -> String)?
    @State private var showing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tool.fallback).font(AppTypography.detail).textSelection(.enabled)
            if negotiated && tool.valid {
                Button(showing ? "Fechar painel" : "Abrir painel") { showing.toggle() }
                if showing {
                    ChatToolAppWebView(tool: tool, inspect: inspect)
                        .id(tool.invocation)
                        .frame(height: 240)
                        .accessibilityLabel("Painel da ferramenta")
                }
            }
        }.onChange(of: tool.invocation) { _ in showing = false }
    }
}

struct ChatToolAppWebView: NSViewRepresentable {
    let tool: ChatToolApp
    let inspect: (() -> String)?

    func makeCoordinator() -> Coordinator { Coordinator(tool: tool, inspect: inspect) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close() }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private enum Phase { case waiting, initialized, ready, closed }
        private let tool: ChatToolApp
        private var inspect: (() -> String)?
        private var phase = Phase.waiting
        private var budget = 16
        private var inspections = 0
        private weak var view: WKWebView?

        init(tool: ChatToolApp, inspect: (() -> String)?) {
            self.tool = tool
            self.inspect = inspect
        }

        func makeView() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.userContentController.add(self, name: "aidlcApp")
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            view = web
            if tool.valid { web.loadHTMLString(page, baseURL: nil) }
            return web
        }

        func close() {
            guard phase != .closed else { return }
            send(["jsonrpc": "2.0", "id": "teardown", "method": "ui/resource-teardown"])
            phase = .closed
            inspect = nil
            view?.stopLoading()
            view?.configuration.userContentController.removeScriptMessageHandler(forName: "aidlcApp")
            view?.navigationDelegate = nil
            view?.loadHTMLString("", baseURL: nil)
            view = nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let address = action.request.url?.absoluteString
            let document = address == "about:blank" || address == "about:srcdoc"
            decisionHandler(document && action.targetFrame != nil && !action.shouldPerformDownload ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard phase != .closed, message.webView === view, message.frameInfo.isMainFrame, budget > 0,
                  let body = message.body as? String, body.utf8.count <= 4096,
                  let value = try? JSONSerialization.jsonObject(with: Data(body.utf8)),
                  let rpc = value as? [String: Any], rpc["jsonrpc"] as? String == "2.0",
                  let method = rpc["method"] as? String else { return }
            budget -= 1
            let id = rpc["id"]
            guard id == nil || id is String || id is Int else { return }
            switch (phase, method) {
            case (.waiting, "ui/initialize"):
                guard let id else { return }
                guard let params = rpc["params"] as? [String: Any],
                      params["protocolVersion"] as? String == "2026-01-26",
                      let info = params["appInfo"] as? [String: Any],
                      let name = info["name"] as? String, (1...128).contains(name.utf8.count) else {
                    deny(id)
                    return
                }
                phase = .initialized
                send(["jsonrpc": "2.0", "id": id, "result": [
                    "protocolVersion": "2026-01-26",
                    "hostInfo": ["name": "AI-DLC Harness", "version": "1"],
                    "hostCapabilities": inspect == nil ? [:] : ["serverTools": [:]],
                    "hostContext": ["displayMode": "inline"],
                ]])
            case (.initialized, "ui/notifications/initialized"):
                guard id == nil else { return }
                phase = .ready
                notify("ui/notifications/tool-input", params: ["arguments": [:]])
                notify("ui/notifications/tool-result", params: ["content": [["type": "text", "text": tool.fallback]]])
            case (.ready, "tools/call"):
                guard let id else { return }
                guard let params = rpc["params"] as? [String: Any], params["name"] as? String == "inspect",
                      params["arguments"] == nil || (params["arguments"] as? [String: Any])?.isEmpty == true,
                      inspections < 1, let inspect else {
                    deny(id)
                    return
                }
                inspections += 1
                let result = String(decoding: inspect().utf8.prefix(8192), as: UTF8.self)
                send(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": result]]]])
            default:
                if let id { deny(id) }
            }
        }

        private func deny(_ id: Any) {
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Action unavailable"]])
        }

        private func notify(_ method: String, params: [String: Any]) {
            send(["jsonrpc": "2.0", "method": method, "params": params])
        }

        private func send(_ payload: [String: Any]) {
            guard phase != .closed else { return }
            view?.callAsyncJavaScript("window.deliver(payload)", arguments: ["payload": payload],
                                      in: nil, in: .page, completionHandler: nil)
        }

        private var page: String {
            let resource = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'">
            \(tool.html)
            """
            let escaped = resource.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return """
            <!doctype html><html><head>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-src about:; connect-src 'none'; form-action 'none'; base-uri 'none'">
            <style>html,body,iframe{border:0;margin:0;width:100%;height:100%;display:block}</style>
            </head><body>
            <iframe id="app" title="Painel da ferramenta" sandbox="allow-scripts"></iframe>
            <script>
              const frame = document.getElementById('app');
              window.deliver = payload => frame.contentWindow?.postMessage(payload, '*');
              window.addEventListener('message', event => {
                if (event.source !== frame.contentWindow || event.origin !== 'null') return;
                try {
                  const body = JSON.stringify(event.data);
                  if (body.length <= 4096) window.webkit.messageHandlers.aidlcApp.postMessage(body);
                } catch {}
              });
            </script>
            <template id="resource" data-page="\(escaped)"></template>
            <script>frame.srcdoc = document.getElementById('resource').dataset.page;</script>
            </body></html>
            """
        }
    }
}
