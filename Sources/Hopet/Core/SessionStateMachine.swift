import Foundation

/// Per-session state transition function (architecture doc §7.1 / §7.2).
/// Pure function for easy unit testing; does not hold a Session directly.
public enum SessionStateMachine {
    /// Given the current state and an event, returns the next state; nil means "ignore the event, state unchanged".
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

        // permission_ask: responding / thinking / toolUse / idle → permissionPrompt
        // idle covers cold start: an idle session created on demand by handleStateEvent may receive permission_ask first
        // (also the case when a subagent is rerouted to a main session that hasn't had user_prompt yet);
        // without the transition the bubble expands but the pet animation stays on idle.
        case (.responding, .permissionAsk),
             (.thinking, .permissionAsk),
             (.toolUse, .permissionAsk),
             (.idle, .permissionAsk):
            return .permissionPrompt

        // ask_user: any active state enters askUser
        case (.responding, .askUser),
             (.thinking, .askUser),
             (.toolUse, .askUser),
             (.idle, .askUser):
            return .askUser

        // ask_user_resolved: askUser returns to responding
        case (.askUser, .askUserResolved):
            return .responding

        // .error comes from PostToolUseFailure, which covers routine non-zero exit codes from grep / head / ls,
        // so it doesn't map to .errorInterrupted - otherwise users would see the seal turn red in every normal session. EventRouter
        // still uses .error to call cancelPending and clear pending bubbles, but the state machine doesn't transition.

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
