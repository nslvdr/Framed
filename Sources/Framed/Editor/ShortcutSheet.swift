import SwiftUI

/// Every editor shortcut on one framed card, over the picture ("?" or the keyboard button).
struct ShortcutSheet: View {
    private struct Group: Identifiable {
        let title: String
        let rows: [(keys: String, action: String)]
        var id: String { title }
    }

    private static let columns: [[Group]] = [
        [Group(title: "Draw", rows: Tool.allCases.map { (String($0.key).uppercased(), $0.title) } + [("F", "Frame")])],
        [
            Group(title: "While drawing", rows: [("⇧", "Straight, square"), ("same key", "Next shape"), ("1 – 8", "Color"), ("⇧↩", "New line in a text")]),
            Group(title: "Selection", rows: [("← ↑ ↓ →", "Nudge, ⇧ for more"), ("⇥", "Next one"), ("⌥ drag", "Drag a copy"), ("⌘D", "Duplicate"), ("⌫", "Delete"), ("⌘Z  ⇧⌘Z", "Undo, redo")]),
        ],
        [
            Group(title: "View", rows: [("⌘+  ⌘−", "Zoom"), ("⌘0", "Fit"), ("space", "Hold to move around"), ("esc", "Step back, close")]),
            Group(title: "Finish", rows: [("⌘C  ↩", "Copy"), ("⌘S", "Save"), ("⇧⌘C", "Copy text"), ("⌘P", "Pin to screen")]),
        ],
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            ForEach(Self.columns.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Self.columns[index]) { group in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(group.title).font(.system(size: 14, weight: .semibold, design: .serif)).foregroundStyle(Color.terracottaDeep)
                            ForEach(group.rows, id: \.action) { row in
                                HStack(spacing: 10) {
                                    Text(row.keys)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Color.ink)
                                        .padding(.horizontal, 6)
                                        .frame(minWidth: 24, minHeight: 20)
                                        .background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                                    Text(row.action).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.8))
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .framedPanel(cornerRadius: 8, frameWidth: 6)
    }
}
