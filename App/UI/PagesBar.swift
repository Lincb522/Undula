import SwiftUI

/// Keep the nine destinations stationary while the indicator follows the current page.
struct PagesBar: View {
    let model: Monitor
    let availableWidth: CGFloat
    @Namespace private var selectionMotion
    @State private var hover: Feature?
    @Environment(\.accessibilityReduceMotion) private var reduce

    static func slot(_ page: Feature, availableWidth: CGFloat) -> CGFloat {
        let base: CGFloat = switch page {
        case .tasks: 74
        case .xcode: 60
        default: 46
        }
        // A live window can be partway through its zoom animation, or constrained by a small display.
        let extra = min(12, max(0, (availableWidth - (mainWidth - 48)) / 24))
        return base + extra
    }

    var body: some View {
        let selection: Feature? = model.showingContent ? model.feature : nil
        HStack(spacing: 0) {
            ForEach(Feature.allCases) { page in
                let selected = selection == page
                let hovered = hover == page
                let busy = page == .tools && model.toolBusy
                Button { model.select(page) } label: {
                    Text(page.title)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .fixedSize()
                        .foregroundStyle(selected ? Color.white : hovered ? Color.onSurface : Color.subtle)
                        .frame(width: Self.slot(page, availableWidth: availableWidth), height: 34)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                            if selected {
                                shape.fill(Color.onSurface)
                                    .matchedGeometryEffect(id: "selection", in: selectionMotion)
                                    .padding(.horizontal, 1)
                            } else if hovered {
                                shape.fill(Color.onSurface.opacity(0.05))
                                    .padding(.horizontal, 1)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if busy {
                                Circle().fill(Color.sunny)
                                    .overlay(Circle().strokeBorder(Color.onSurface, lineWidth: 1))
                                    .frame(width: 8, height: 8)
                            }
                        }
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .onHover { hover = $0 ? page : nil }
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityValue(busy ? "运行中" : "")
                .help(page.title + "  ⌥⌘" + String(page.id + 1))
            }
        }
        .fixedSize()
        .animation(reduce ? nil : .snappy(duration: 0.23, extraBounce: 0.02), value: selection)
        .animation(reduce ? nil : .easeOut(duration: 0.12), value: hover)
    }
}
