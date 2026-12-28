import SwiftUI

/// Unbounded names and paths keep their natural type size. Create a scroll
/// view only if the complete label cannot fit, without adding a timer per row.
struct SingleLineText: View {
    let value: String
    let alignment: Alignment

    init(_ value: String, alignment: Alignment = .leading) {
        self.value = Self.inline(value)
        self.alignment = alignment
    }

    static func inline(_ value: String) -> String {
        guard value.contains(where: { $0.isNewline || $0 == "\t" }) else { return value }
        return String(value.map { $0.isNewline || $0 == "\t" ? " " : $0 })
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: value)
                .fixedSize()
            OverflowLine(value: value).id(value)
        }
        .frame(maxWidth: alignment == .leading ? nil : .infinity, alignment: alignment)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: value))
    }
}

// macOS may otherwise reserve a scrollbar's height, pushing the first
// baseline above the other fields in the same row.
private struct OverflowLine: View {
    let value: String
    @State private var hiddenEdges: Edge.Set = .trailing

    var body: some View {
        Text(verbatim: "字Ag")
            .fixedSize().hidden().frame(width: 0).frame(maxWidth: .infinity)
            .overlay {
                ScrollView(.horizontal) {
                    Text(verbatim: value).fixedSize()
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onScrollGeometryChange(for: Edge.Set.self) { viewport in
                    var edges: Edge.Set = []
                    if viewport.visibleRect.minX > 0.5 { edges.insert(.leading) }
                    if viewport.visibleRect.maxX < viewport.contentSize.width - 0.5 { edges.insert(.trailing) }
                    return edges
                } action: { _, edges in
                    hiddenEdges = edges
                }
                .mask {
                    HStack(spacing: 0) {
                        if hiddenEdges.contains(.leading) { fade(from: .leading) }
                        Rectangle()
                        if hiddenEdges.contains(.trailing) { fade(from: .trailing) }
                    }
                }
            }
            .help(value)
    }

    private func fade(from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.clear, .black], startPoint: edge,
                       endPoint: edge == .leading ? .trailing : .leading)
            .frame(width: 16)
    }
}
