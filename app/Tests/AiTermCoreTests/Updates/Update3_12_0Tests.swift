import Testing
import Foundation
@testable import AiTermCore

@Suite struct Update3_12_0Tests {
    private static func run(_ state: JSONValue) throws -> JSONValue {
        var context = UpdateContext(state: state, defaults: ScratchDefaults.make(),
                                    supportDirectory: FileManager.default.temporaryDirectory,
                                    home: FileManager.default.temporaryDirectory)
        try UpdateScript.update3_12_0.run(&context)
        return context.state
    }

    @Test func backfillsOperatorSessionAgentWithoutOverwritingAnExistingAgent() throws {
        let missing: JSONValue = [
            "version": "3.7.0",
            "operatorSession": ["id": "E7A1C0DE-0000-4000-8000-000000000007", "generation": 2],
        ]
        let updated = try Self.run(missing)
        #expect(updated["operatorSession"]?["agent"] == .string(AgentKind.operatorAgent.rawValue))
        #expect(try Self.run(updated) == updated, "idempotent on a second run")

        let existing: JSONValue = [
            "version": "3.7.0",
            "operatorSession": ["id": "E7A1C0DE-0000-4000-8000-000000000007", "agent": "codex", "generation": 3],
        ]
        #expect(try Self.run(existing)["operatorSession"]?["agent"] == "codex")
    }

    @Test func leavesWorkspacesWithoutAnOperatorSessionUntouched() throws {
        let bare: JSONValue = ["version": "3.7.0", "items": []]
        #expect(try Self.run(bare) == bare)
    }
}
