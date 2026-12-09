import Foundation

extension UpdateScript {
    /// 3.12.0: the Operator can run on multiple harnesses, so a saved `operatorSession` records the
    /// agent that owns its open window and conversation.
    static let update3_12_0 = UpdateScript(
        version: ReleaseVersion(major: 3, minor: 12, patch: 0),
        summary: "Records which agent hosts the saved Operator session."
    ) { context in
        context.state.edit("operatorSession") { session in
            session.fill("agent", with: .string(AgentKind.operatorAgent.rawValue))
        }
    }
}
