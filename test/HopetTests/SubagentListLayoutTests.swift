import SwiftUI
import XCTest
@testable import Hopet

/// The stage height is estimated, not measured (DevDocs/architecture.md §12.4), so a bubble that is taller than
/// its estimate would be cut off.
@MainActor
final class SubagentListLayoutTests: XCTestCase {
    func testEstimateCoversTheBubbleForEveryListLength() {
        for count in [0, 1, 3, 5, 6, 8, 30] {
            for expanded in [false, true] {
                let session = makeSession(agents: count)
                let estimate = PetStageView.bubbleViewportHeight(
                    sessions: [session], expandedSubagentLists: expanded ? ["s"] : []
                )
                let measured = bubbleHeight(session, expanded: expanded)
                XCTAssertGreaterThanOrEqual(estimate, measured, "\(count) agents, expanded: \(expanded)")
                XCTAssertLessThan(estimate - measured, 24, "\(count) agents, expanded: \(expanded)")
            }
        }
    }

    func testListStopsGrowingAfterFiveRows() {
        func height(_ agents: Int) -> CGFloat {
            var session = makeSession(agents: agents)
            for index in session.subagents.agents.indices { session.subagents.agents[index].finishedAt = nil }
            return bubbleHeight(session, expanded: true)
        }
        XCTAssertGreaterThan(height(5), height(4))
        XCTAssertEqual(height(6), height(5))
        XCTAssertEqual(height(30), height(5))
    }

    /// Rows must not change their height with the tool calls, and long text must not wrap.
    func testDescriptionAndActivityDoNotChangeTheHeight() {
        let plain = makeSession(agents: 5)
        var described = plain
        for index in described.subagents.agents.indices {
            described.subagents.agents[index].description = String(repeating: "Long description ", count: 6)
            guard described.subagents.agents[index].isRunning else { continue }
            described.subagents.agents[index].activity = "Bash: " + String(repeating: "swift test ", count: 9)
        }
        XCTAssertEqual(bubbleHeight(described, expanded: true), bubbleHeight(plain, expanded: true))
    }

    /// Five default cards fit without scrolling; an expanded list must not push one of them out.
    func testExpandedListFitsNextToFiveSessions() {
        var sessions = (0..<4).map { makeSession("other-\($0)", agents: 0) }
        let withoutList = PetStageView.bubbleViewportHeight(
            sessions: sessions + [makeSession(agents: 0)], expandedSubagentLists: []
        )
        let grownBubble = bubbleHeight(makeSession(agents: 8), expanded: true)
            - bubbleHeight(makeSession(agents: 0), expanded: true)
        sessions.append(makeSession(agents: 8))

        XCTAssertGreaterThanOrEqual(
            PetStageView.bubbleViewportHeight(sessions: sessions, expandedSubagentLists: ["s"]),
            withoutList + grownBubble
        )
    }

    // MARK: - Helpers

    private func makeSession(_ id: String = "s", agents: Int) -> Session {
        var session = Session(
            id: id, tool: .claudeCode, cwd: "/tmp/project", title: "Some title", currentState: .responding,
            lastAssistantMessage: String(repeating: "A reply that needs two lines. ", count: 4)
        )
        session.subagents.agents = (0..<agents).map {
            Subagent(id: "\($0)", type: "general-purpose", startedAt: Date(), finishedAt: $0 % 3 == 2 ? Date() : nil)
        }
        return session
    }

    private func bubbleHeight(_ session: Session, expanded: Bool) -> CGFloat {
        let view = SessionBubbleView(
            bubble: PetStageView.makeBubble(session: session, isSubagentListExpanded: expanded),
            isLeader: true,
            stateDurationPhrase: "running 3s",
            now: Date()
        )
        return NSHostingView(rootView: view).fittingSize.height
    }
}
