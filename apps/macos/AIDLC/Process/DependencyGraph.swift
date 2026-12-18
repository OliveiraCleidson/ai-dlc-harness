import SwiftUI

/// The Dependências view: units in layers with the path of the selected unit,
/// and the equivalent list for keyboard and VoiceOver. Nil means the first
/// reading is still running.
struct DependencyGraphView: View {
    let graph: ProcessDependencyGraph?

    @State private var selection: String?
    @State private var showsList = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let nodeSize = CGSize(width: 184, height: 58)
    private static let columnGap: CGFloat = 64
    private static let rowGap: CGFloat = 16

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let graph {
                    Picker("Visão das dependências", selection: $showsList) {
                        Text("Grafo").tag(false)
                        Text("Lista").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 220, alignment: .leading)
                    .accessibilityIdentifier("process-dependencies-view")
                    Text(summary(graph))
                        .font(AppTypography.detail)
                        .foregroundStyle(AppTypography.secondaryText)
                    if showsList { list(graph) } else { diagram(graph) }
                    if let node = graph.node(selected(graph) ?? "") { detail(node, in: graph) }
                } else {
                    ProgressView("Lendo as unidades…")
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-dependencies")
    }

    private func selected(_ graph: ProcessDependencyGraph) -> String? {
        if let selection, graph.node(selection) != nil { return selection }
        return graph.nodes.first?.id
    }

    private func select(_ id: String) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { selection = id }
    }

    private func summary(_ graph: ProcessDependencyGraph) -> String {
        let count = graph.nodes.count == 1 ? "1 unidade" : "\(graph.nodes.count) unidades"
        guard graph.hasEdges else { return "\(count). Nenhuma dependência registrada entre elas." }
        let layers = graph.layers.count == 1 ? "1 camada" : "\(graph.layers.count) camadas"
        return "\(count) em \(layers). Uma unidade começa depois das que estão à esquerda dela."
    }

    // MARK: Graph

    private func frame(_ node: ProcessDependencyNode, in graph: ProcessDependencyGraph) -> CGRect {
        let row = graph.layers[node.layer].firstIndex { $0.id == node.id } ?? 0
        return CGRect(x: CGFloat(node.layer) * (Self.nodeSize.width + Self.columnGap),
                      y: CGFloat(row) * (Self.nodeSize.height + Self.rowGap),
                      width: Self.nodeSize.width, height: Self.nodeSize.height)
    }

    private func diagram(_ graph: ProcessDependencyGraph) -> some View {
        let layers = graph.layers
        let rows = layers.map(\.count).max() ?? 0
        let size = CGSize(width: CGFloat(layers.count) * (Self.nodeSize.width + Self.columnGap) - Self.columnGap,
                          height: CGFloat(rows) * (Self.nodeSize.height + Self.rowGap) - Self.rowGap)
        let current = selected(graph)
        let path = current.map { graph.path($0) } ?? []
        return ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for edge in graph.edges {
                        guard let from = graph.node(edge.from), let to = graph.node(edge.to) else { continue }
                        let onPath = path.contains(edge.from) && path.contains(edge.to)
                        let color = onPath ? Color.accentColor : Color.primary.opacity(0.35)
                        context.stroke(arrow(from: frame(from, in: graph), to: frame(to, in: graph), lane: lane(from, in: graph)),
                                       with: .color(color),
                                       lineWidth: onPath ? 2 : 1)
                    }
                }
                .frame(width: size.width, height: size.height)
                .accessibilityHidden(true)
                ForEach(graph.nodes) { node in
                    let rect = frame(node, in: graph)
                    nodeButton(node, in: graph, selected: node.id == current, onPath: path.contains(node.id))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .padding(2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Grafo de dependências")
        .accessibilityIdentifier("process-dependency-graph")
    }

    /// Where the vertical segment of a unit's edges runs inside the gap. Each
    /// unit of a layer that unlocks others gets its own lane, so edges from
    /// different units never share a vertical line.
    private func lane(_ node: ProcessDependencyNode, in graph: ProcessDependencyGraph) -> CGFloat {
        let sources = graph.layers[node.layer].filter { !$0.unlocks.isEmpty }
        guard sources.count > 1, let index = sources.firstIndex(where: { $0.id == node.id }) else { return Self.columnGap / 2 }
        let margin: CGFloat = 12
        return margin + (Self.columnGap - 2 * margin) * CGFloat(index) / CGFloat(sources.count - 1)
    }

    /// An elbow from the right edge of one unit to the left edge of the next,
    /// with an arrowhead at the dependent unit.
    private func arrow(from: CGRect, to: CGRect, lane: CGFloat) -> Path {
        Path { path in
            let start = CGPoint(x: from.maxX, y: from.midY)
            let end = CGPoint(x: to.minX, y: to.midY)
            let elbow = from.maxX + lane
            path.move(to: start)
            path.addLine(to: CGPoint(x: elbow, y: start.y))
            path.addLine(to: CGPoint(x: elbow, y: end.y))
            path.addLine(to: end)
            path.move(to: CGPoint(x: end.x - 7, y: end.y - 4))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x - 7, y: end.y + 4))
        }
    }

    private func nodeButton(_ node: ProcessDependencyNode, in graph: ProcessDependencyGraph, selected: Bool, onPath: Bool) -> some View {
        Button { select(node.id) } label: {
            VStack(spacing: 3) {
                Text(node.title).font(AppTypography.label).lineLimit(2).multilineTextAlignment(.center)
                Text(node.storyCount).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(onPath ? 0.6 : 0.25),
                              lineWidth: selected ? 2.5 : 1))
            .opacity(onPath ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(node.name)
        .accessibilityLabel(graph.accessibilityLabel(node))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("process-dependency-unit-\(node.id)")
    }

    // MARK: List and detail

    private func list(_ graph: ProcessDependencyGraph) -> some View {
        let current = selected(graph)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(graph.layers.enumerated()), id: \.offset) { index, layer in
                Text("Camada \(index + 1)").font(AppTypography.label).accessibilityAddTraits(.isHeader)
                ForEach(layer) { node in
                    Button { select(node.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.title).font(AppTypography.label)
                            Text("Depende de: \(graph.names(node.dependsOn)) · Libera: \(graph.names(node.unlocks)) · \(node.storyCount)")
                                .font(AppTypography.metadata)
                                .foregroundStyle(AppTypography.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceButtonStyle(selected: node.id == current))
                    .accessibilityLabel(graph.accessibilityLabel(node))
                    .accessibilityAddTraits(node.id == current ? .isSelected : [])
                    .accessibilityIdentifier("process-dependency-row-\(node.id)")
                }
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-dependency-list")
    }

    private func detail(_ node: ProcessDependencyNode, in graph: ProcessDependencyGraph) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(node.name).font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
            line("Depende de", graph.names(node.dependsOn))
            line("Libera", graph.names(node.unlocks))
            line("Histórias", node.stories.isEmpty ? "nenhuma" : node.stories.joined(separator: ", "))
        }
        .font(AppTypography.body)
        .textSelection(.enabled)
        .padding(14)
        .frame(maxWidth: 720, alignment: .leading)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-dependency-detail")
    }

    private func line(_ label: String, _ value: String) -> some View {
        Text("\(Text("\(label):").fontWeight(.semibold)) \(value)").fixedSize(horizontal: false, vertical: true)
    }
}
