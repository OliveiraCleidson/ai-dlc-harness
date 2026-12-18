import AppKit
import Foundation
import Network

/// Draws Mermaid in the isolated viewer with the bundled script: the v1
/// execution plan, invalid syntax, the size limit, a timeout, a tampered
/// bundle, and hostile input. A local listener proves no request leaves.
@main
struct MermaidRegression {
    @MainActor
    static func main() async {
        _ = NSApplication.shared
        let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
        let listener = try! NWListener(using: .tcp, on: .any)
        let probe = Connections()
        listener.newConnectionHandler = { connection in
            Task { @MainActor in probe.count += 1 }
            connection.cancel()
        }
        listener.start(queue: .main)
        while listener.port == nil { try? await Task.sleep(for: .milliseconds(20)) }
        let port = Int(listener.port!.rawValue)

        let renderer = MermaidRenderer(script: bundle)
        let started = ContinuousClock.now
        let plan = await renderer.render(Self.plan, dark: false)
        guard case let .drawn(width, height) = plan, width > 100, height > 100 else {
            preconditionFailure("the v1 execution plan was not drawn: \(plan)")
        }
        let first = ContinuousClock.now - started
        var counts = await renderer.inspect()
        precondition(counts["svg"] == 1 && counts["scripts"] == 0 && counts["handlers"] == 0 && counts["external"] == 0,
                     "the plan drawing is inert: \(counts)")
        let dark = await renderer.render(Self.plan, dark: true)
        guard case .drawn = dark else { preconditionFailure("dark theme: \(dark)") }

        let invalid = await renderer.render("flowchart TD\n  A --> \n  ((", dark: false)
        guard case let .failed(reason) = invalid, !reason.isEmpty else { preconditionFailure("invalid syntax was drawn") }
        counts = await renderer.inspect()
        precondition(counts["svg"] == 0, "a failed source leaves no drawing: \(counts)")

        let requestsBeforeLimit = renderer.requests
        let large = await renderer.render("flowchart TD\n" + String(repeating: "  A --> B\n", count: 5_001), dark: false)
        precondition(large == .failed(MermaidRenderer.tooLarge) && renderer.requests == requestsBeforeLimit,
                     "a source over 50 KB is refused before reaching the page")
        let prefix = "flowchart TD\n  A --> B\n%%"
        let atLimit = prefix + String(repeating: "x", count: MermaidBundle.sourceLimit - prefix.utf8.count - 1) + "\n"
        precondition(atLimit.utf8.count == MermaidBundle.sourceLimit, "limit fixture")
        guard case .drawn = await renderer.render(atLimit, dark: false) else { preconditionFailure("a source at the limit is drawn") }

        let slow = await renderer.render(Self.plan, dark: false, timeout: .zero)
        precondition(slow == .failed(MermaidRenderer.timedOut), "a render past the deadline shows the source: \(slow)")
        guard case .drawn = await renderer.render("flowchart LR\n  A --> B", dark: false) else {
            preconditionFailure("the viewer recovers after a timeout")
        }

        let hostile = """
            %%{init: {"securityLevel": "loose", "startOnLoad": true}}%%
            flowchart LR
              A["<script>window.parent.hacked = 1</script>Início"] --> B["<img src='http://127.0.0.1:\(port)/img' onerror='alert(1)'>"]
              B --> C["<a href='http://127.0.0.1:\(port)/link'>link</a>"]
              C --> D["<iframe src='http://127.0.0.1:\(port)/frame'></iframe>"]
              click A "http://127.0.0.1:\(port)/click" _blank
              click B call alert(2)
              click C href "javascript:alert(3)"
            """
        _ = await renderer.render(hostile, dark: false)
        counts = await renderer.inspect()
        precondition(counts["scripts"] == 0 && counts["handlers"] == 0 && counts["external"] == 0 && counts["objects"] == 0,
                     "hostile input leaves no script, handler, external reference, or frame: \(counts)")
        let refusedBefore = renderer.refusedNavigations
        await renderer.clickEverything()
        let sequence = """
            sequenceDiagram
              Alice->>Bob: <img src="http://127.0.0.1:\(port)/sequence">
              link Alice: Site @ http://127.0.0.1:\(port)/actor
            """
        _ = await renderer.render(sequence, dark: false)
        await renderer.clickEverything()
        try? await Task.sleep(for: .milliseconds(600))
        counts = await renderer.inspect()
        precondition(counts["external"] == 0, "sequence links stay inert: \(counts)")
        precondition(renderer.refusedNavigations >= refusedBefore, "navigation counter")
        precondition(Set(renderer.requests).isSubset(of: ["/index.html", "/mermaid.min.js", "/render.js"]),
                     "only the viewer files are requested: \(renderer.requests)")
        precondition(probe.count == 0, "no request reached the local listener")
        listener.cancel()

        let tampered = FileManager.default.temporaryDirectory.appendingPathComponent("mermaid-\(UUID().uuidString).js")
        try! (Data(contentsOf: bundle) + Data("\n".utf8)).write(to: tampered)
        defer { try? FileManager.default.removeItem(at: tampered) }
        let refused = await MermaidRenderer(script: tampered).render("flowchart LR\n  A --> B", dark: false)
        precondition(refused == .failed(MermaidRenderer.unverified), "a bundle with another digest never runs")
        let missing = await MermaidRenderer(script: nil).render("flowchart LR\n  A --> B", dark: false)
        precondition(missing == .failed(MermaidRenderer.unverified), "a missing bundle is reported")

        precondition(MermaidBundle.isMermaid("Mermaid") && MermaidBundle.isMermaid("mmd") && !MermaidBundle.isMermaid("swift")
                     && !MermaidBundle.isMermaid(nil), "fence languages")
        print("diagrams: \(counts["blocked"] ?? 0) loads blocked by the content policy; v1 plan drawn in \(first.formatted(.units(allowed: [.milliseconds]))), invalid, 50 KB, timeout, tampered bundle, and hostile input without requests")
    }

    @MainActor
    private final class Connections {
        var count = 0
    }

    static let plan = """
        flowchart TD
            Start(["User Request"])

            subgraph INCEPTION["🔵 INCEPTION PHASE"]
                WD["Workspace Detection<br/><b>COMPLETED</b>"]
                RE["Reverse Engineering<br/><b>SKIP</b>"]
                RA["Requirements Analysis<br/><b>COMPLETED</b>"]
                US["User Stories<br/><b>EXECUTE</b>"]
                WP["Workflow Planning<br/><b>EXECUTE</b>"]
                AD["Application Design<br/><b>EXECUTE</b>"]
                UG["Units Generation<br/>(Planning + Generation)<br/><b>EXECUTE</b>"]
            end

            subgraph CONSTRUCTION["🟢 CONSTRUCTION PHASE"]
                FD["Functional Design<br/><b>EXECUTE</b>"]
                NFRA["NFR Requirements<br/><b>SKIP</b>"]
                NFRD["NFR Design<br/><b>SKIP</b>"]
                ID["Infrastructure Design<br/><b>SKIP</b>"]
                CG["Code Generation<br/>(Planning + Generation)<br/><b>EXECUTE</b>"]
                BT["Build and Test<br/><b>EXECUTE</b>"]
            end

            subgraph OPERATIONS["🟡 OPERATIONS PHASE"]
                OPS["Operations<br/><b>PLACEHOLDER</b>"]
            end

            Start --> WD
            WD --> RA
            RA --> US
            US --> WP
            WP --> AD
            AD --> UG
            UG --> FD
            FD --> CG
            CG --> BT
            BT --> End(["Complete"])

            style WD fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
            style RE fill:#BDBDBD,stroke:#424242,stroke-width:2px,stroke-dasharray: 5 5,color:#000
            style CG fill:#4CAF50,stroke:#1B5E20,stroke-width:3px,color:#fff
            linkStyle default stroke:#333,stroke-width:2px
        """
}
