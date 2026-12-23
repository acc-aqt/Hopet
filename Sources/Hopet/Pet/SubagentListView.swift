import SwiftUI

/// The subagents of one session inside its default card: a summary line that expands into rows on click.
/// See features.md §3.5.7.
struct SubagentListView: View {
    /// In display order, see `Session.listedSubagents`.
    let subagents: [Subagent]
    let isExpanded: Bool
    let now: Date
    let onToggle: () -> Void

    @State private var scrollOffset: CGFloat = 0

    // Fixed heights, because PetStageView sizes the window from `height(of:isExpanded:)` instead of measuring.
    private static let summaryHeight: CGFloat = 18
    /// Two lines: name and activity.
    private static let runningRowHeight: CGFloat = 28
    private static let finishedRowHeight: CGFloat = 17
    private static let maxVisibleRows = 5
    private static let markerWidth: CGFloat = 8
    private static let scrollSpaceName = "subagentListScroll"

    /// `agents` in display order.
    static func height(of agents: [Subagent], isExpanded: Bool) -> CGFloat {
        guard !agents.isEmpty else { return 0 }
        return summaryHeight + (isExpanded ? rowsHeight(agents.prefix(maxVisibleRows)) : 0)
    }

    private static func rowsHeight(_ agents: some Sequence<Subagent>) -> CGFloat {
        agents.reduce(0) { $0 + rowHeight($1) }
    }

    private static func rowHeight(_ agent: Subagent) -> CGFloat {
        agent.isRunning ? runningRowHeight : finishedRowHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
            if isExpanded {
                if subagents.count > Self.maxVisibleRows {
                    scrollingRows
                } else {
                    rows
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        Button(action: onToggle) {
            HStack(spacing: 5) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 8)
                Text(summaryText)
                    .font(.system(size: 10, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .frame(height: Self.summaryHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Hide agents" : "Show agents")
    }

    private var summaryText: String {
        let running = subagents.filter(\.isRunning).count
        switch running {
        case 0: return "No agents running"
        case 1: return "1 agent"
        default: return "\(running) agents"
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(subagents) { row($0) }
        }
    }

    private var scrollingRows: some View {
        let viewportHeight = Self.rowsHeight(subagents.prefix(Self.maxVisibleRows))
        return ScrollView(.vertical, showsIndicators: false) {
            rows
                .padding(.trailing, 12)
                .background(
                    GeometryReader { inner in
                        Color.clear.preference(
                            key: SubagentScrollOffsetKey.self,
                            value: -inner.frame(in: .named(Self.scrollSpaceName)).minY
                        )
                    }
                )
        }
        .coordinateSpace(name: Self.scrollSpaceName)
        .frame(height: viewportHeight)
        .onPreferenceChange(SubagentScrollOffsetKey.self) { scrollOffset = $0 }
        .overlay(alignment: .trailing) {
            PixelScrollThumb(
                contentHeight: Self.rowsHeight(subagents),
                viewportHeight: viewportHeight,
                offset: scrollOffset
            )
        }
    }

    private func row(_ agent: Subagent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Group {
                    if agent.isRunning {
                        Circle()
                            .fill(PetState.toolUse.accentColor)
                            .frame(width: 5, height: 5)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 7, weight: .bold))
                    }
                }
                .frame(width: Self.markerWidth)
                Text(agent.displayName)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text("\(agent.isRunning ? "running" : "finished in") \(agent.elapsedDescription(now: now))")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            if agent.isRunning {
                Text(agent.activity ?? "Working…")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, Self.markerWidth + 5)
            }
        }
        .frame(height: Self.rowHeight(agent))
        .opacity(agent.isRunning ? 1 : 0.55)
        .accessibilityElement(children: .combine)
    }
}

/// Separate from PetStageView's key: preferences travel up, so a shared key would overwrite the outer scroll position.
private struct SubagentScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
