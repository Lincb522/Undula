import SwiftUI

/// Separate a socket's address family from its owner. The same port can have several of either.
struct PortGroup: Identifiable {
    let id: UInt16
    let endpoints: [LocalPort]
    var owners: [Int32] { Set(endpoints.map(\.pid)).sorted() }

    static func groups(_ rows: [LocalPort]) -> [Self] {
        Dictionary(grouping: rows, by: \.port).map { Self(id: $0.key, endpoints: $0.value) }
            .sorted { $0.id < $1.id }
    }
}

struct PortAtlas: View {
    let rows: [LocalPort]
    let canWatch: Bool
    let feedback: LocalPort?
    let addressCopied: Bool?
    let success: Bool?
    let copy: (String, LocalPort, Bool) -> Void
    let route: (LocalPort, Bool) -> Void
    @State private var selection: UInt16?
    @State private var chosenPID: Int32?
    @State private var hover: UInt16?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var marker

    var body: some View {
        let groups = PortGroup.groups(rows)
        let selected = groups.first { $0.id == selection } ?? groups.first
        HStack(spacing: 16) {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 3), spacing: 9) {
                    ForEach(groups) { group in tile(group, picked: group.id == selected?.id) }
                }.padding(.trailing, 12)
            }.frame(width: 470)
            if let selected {
                details(selected)
                    .id(selected.id)
                    .transition(.opacity)
            }
        }
        .padding(.top, 6)
        .onChange(of: rows) {
            if !groups.contains(where: { $0.id == selection }) { selection = nil; chosenPID = nil }
        }
    }

    private func tile(_ group: PortGroup, picked: Bool) -> some View {
        let count = group.owners.count
        let label = count == 1 ? group.endpoints.first?.name ?? "" : "\(count) 个进程"
        return Button {
            withAnimation(reduce ? nil : .snappy(duration: 0.23)) {
                selection = group.id
                chosenPID = nil
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 2) {
                    Text(String(group.id)).font(.value(23)).monospacedDigit().fixedSize()
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        ForEach(0..<min(group.endpoints.count, 3), id: \.self) { _ in
                            Capsule().frame(width: 4, height: 11)
                        }
                    }.foregroundStyle(picked ? Color.onSurface : Color.subtle.opacity(0.55))
                }
                SingleLineText(label).font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(picked ? Color.onSurface : Color.subtle)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 16).fill(Color.canvasBase)
                if picked {
                    RoundedRectangle(cornerRadius: 16).fill(Color.sunny)
                        .matchedGeometryEffect(id: "selectedPort", in: marker)
                } else if group.id == hover {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(Color.onSurface.opacity(0.23), lineWidth: 1)
                }
            }.contentShape(Rectangle())
        }.onHover { hover = $0 ? group.id : nil }
        .help("\(group.id)  ·  " + label + "  ·  \(group.endpoints.count) 个监听地址")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    @ViewBuilder private func details(_ group: PortGroup) -> some View {
        if let owner = group.endpoints.first(where: { $0.pid == chosenPID }) ?? group.endpoints.first {
            let listens = group.endpoints.filter { $0.pid == owner.pid }
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 8) {
                    SingleLineText(owner.name).font(.system(size: 18, weight: .bold)).help(owner.name)
                    Spacer(minLength: 0)
                    if group.owners.count > 1 {
                        Menu {
                            ForEach(group.owners, id: \.self) { id in
                                Button((group.endpoints.first { $0.pid == id }?.name ?? "") + "   " + String(id)) {
                                    chosenPID = id
                                }
                            }
                        } label: {
                            Text("\(group.owners.count) 个进程").fontWeight(.semibold)
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                }
                HStack(spacing: 8) {
                    Button { copy(String(owner.pid), owner, false) } label: {
                        HStack(spacing: 6) {
                            Text("PID " + String(owner.pid)).monospacedDigit()
                            Image(systemName: feedback == owner && addressCopied == false
                                  ? (success == true ? "checkmark" : "exclamationmark") : "doc.on.doc")
                        }.font(.system(size: 12.5, weight: .medium))
                    }.help("复制 PID")
                    Spacer()
                    Text("TCP  ·  " + String(group.id)).fontWeight(.semibold)
                }.foregroundStyle(Color.subtle)
                Divider()
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(listens) { row in endpoint(row) }
                    }.padding(.trailing, listens.count > 2 ? 12 : 0)
                }.scrollBounceBehavior(.basedOnSize)
                HStack(spacing: 8) {
                    Button { route(owner, false) } label: {
                        Label("定位进程", systemImage: "scope").frame(maxWidth: .infinity, minHeight: 38)
                            .background(.white, in: .rect(cornerRadius: 12))
                    }
                    Button { route(owner, true) } label: {
                        Label("等它跑完", systemImage: "flag.checkered").frame(maxWidth: .infinity, minHeight: 38)
                            .foregroundStyle(.white).background(Color.onSurface, in: .rect(cornerRadius: 12))
                    }.disabled(!canWatch).opacity(canWatch ? 1 : 0.45)
                        .help(canWatch ? "选择这个进程" : "正在等待其他进程")
                }.fontWeight(.semibold)
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvasBase, in: .rect(cornerRadius: 20))
        }
    }

    private func endpoint(_ row: LocalPort) -> some View {
        let copied = row == feedback && addressCopied == true
        let scope = ["*", "::", "0.0.0.0"].contains(row.host) ? "全部地址" : row.loopback == nil ? "指定地址" : "本机"
        return HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.family.rawValue + "   " + scope).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.subtle)
                SingleLineText(row.address).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                    .help(row.address)
            }
            Spacer(minLength: 0)
            Button { copy(row.address, row, true) } label: {
                Image(systemName: copied ? (success == true ? "checkmark" : "exclamationmark") : "doc.on.doc")
                    .font(.system(size: 13, weight: .semibold)).frame(width: 32, height: 32)
                    .background(copied ? Color.sunny : .white, in: .circle)
            }.help("复制地址 " + row.address).accessibilityLabel("复制地址 " + row.address)
        }.frame(height: 45)
    }
}
