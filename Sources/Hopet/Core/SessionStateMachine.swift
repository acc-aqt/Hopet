import Foundation

/// Per-session state functions (architecture doc §7.1 / §7.2).
/// Pure functions for easy unit testing; they do not hold a Session directly.
public enum SessionStateMachine {
    /// What a session shows. An open request needs the user, so it comes first. Otherwise the main agent's own
    /// state wins, except that a session whose main turn is over looks busy while subagents run.
    public static func shownState(
        mainAgent: PetState, firstRequest: PendingRequest?, hasRunningSubagents: Bool
    ) -> PetState {
        if let firstRequest { return firstRequest.waitingState }
        switch mainAgent {
        case .idle, .completed:
            return hasRunningSubagents ? .toolUse : mainAgent
        case .responding, .thinking, .toolUse, .permissionPrompt, .askUser, .errorInterrupted:
            return mainAgent
        }
    }

    /// Given the main agent's state and one of its events, returns the next state; nil means "ignore the event, state unchanged".
    public static func nextState(from current: PetState, event: EventKind) -> PetState? {
        switch (current, event) {
        case (_, .sessionStart):
            return .idle

        // user_prompt: any state enters responding; this is how errorInterrupted clears
        case (_, .userPrompt):
            return .responding

        // pre_tool_use: responding / thinking → toolUse
        case (.responding, .preToolUse), (.thinking, .preToolUse), (.idle, .preToolUse):
            return .toolUse

        // post_tool_use: toolUse / permissionPrompt → responding
        case (.toolUse, .postToolUse),
             (.permissionPrompt, .postToolUse):
            return .responding

        // permission_ask / ask_user: any state that is not already waiting for the user.
        // idle covers cold start, where the request creates the session. completed and errorInterrupted
        // cover background subagents, which can ask after their parent's turn has ended.
        case (.responding, .permissionAsk),
             (.thinking, .permissionAsk),
             (.toolUse, .permissionAsk),
             (.idle, .permissionAsk),
             (.completed, .permissionAsk),
             (.errorInterrupted, .permissionAsk):
            return .permissionPrompt

        case (.responding, .askUser),
             (.thinking, .askUser),
             (.toolUse, .askUser),
             (.idle, .askUser),
             (.completed, .askUser),
             (.errorInterrupted, .askUser):
            return .askUser

        // ask_user_resolved: askUser returns to responding
        case (.askUser, .askUserResolved):
            return .responding

        // .error comes from PostToolUseFailure, which covers routine non-zero exit codes from grep / head / ls,
        // so it doesn't map to .errorInterrupted - otherwise users would see the seal turn red in every normal session. EventRouter
        // still uses .error to release the agent's open requests, but the state machine doesn't transition.

        // stop_failure: an API error (rate limit, auth, billing) ended the turn, so the session failed whatever it was doing
        case (_, .stopFailure):
            return .errorInterrupted

        // stop: any active state enters completed
        case (.responding, .stop),
             (.thinking, .stop),
             (.toolUse, .stop),
             (.permissionPrompt, .stop),
             (.askUser, .stop):
            return .completed

        case (.completed, .stop), (.idle, .stop), (.errorInterrupted, .stop):
            return nil

        default:
            return nil
        }
    }
}
