import Testing
import Foundation
@testable import AiTermCore

@Suite struct Update3_7_0Tests {
    private static func updated(_ state: JSONValue) throws -> JSONValue {
        var context = UpdateContext(state: state, defaults: ScratchDefaults.make(),
                                    supportDirectory: FileManager.default.temporaryDirectory, home: FileManager.default.temporaryDirectory)
        try UpdateScript.update3_7_0.run(&context)
        return context.state
    }

    /// Every project gains an empty list of SSH connections; a divider is left as it was, and a second run changes nothing.
    @Test func everyProjectGainsAnEmptyConnectionList() throws {
        let project: JSONValue = ["id": "P", "name": "acme", "path": "/acme", "provider": "git", "addedAt": 0,
                                  "collapsed": false, "jiraProjects": []]
        let divider: JSONValue = ["kind": "divider", "divider": ["id": "D", "name": "Work"]]
        let before: JSONValue = ["version": "3.0.0", "items": [["kind": "project", "project": project], divider]]
        var withList = project
        withList["sshConnections"] = []
        let after = try Self.updated(before)
        #expect(after == ["version": "3.0.0", "items": [["kind": "project", "project": withList], divider]])
        #expect(try Self.updated(after) == after)
    }

    /// The decoder of this format reads the updated project, and refuses one without the list.
    @Test func theNewFormatIsTheOneDecoded() throws {
        let project: JSONValue = ["id": .string(UUID().uuidString), "name": "acme", "path": "/acme", "provider": "git", "addedAt": 0,
                                  "collapsed": false, "jiraProjects": []]
        var context = UpdateContext(state: ["items": [["kind": "project", "project": project]]], defaults: ScratchDefaults.make(),
                                    supportDirectory: FileManager.default.temporaryDirectory, home: FileManager.default.temporaryDirectory)
        try UpdateScript.update3_7_0.run(&context)
        let updated = try #require(context.state["items"]?.arrayValue?.first?["project"])
        #expect(try JSONDecoder().decode(Project.self, from: Data(updated.canonicalJSON().utf8)).sshConnections == [])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Project.self, from: Data(project.canonicalJSON().utf8)) }
    }
}
