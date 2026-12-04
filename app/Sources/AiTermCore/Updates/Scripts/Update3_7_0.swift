import Foundation

extension UpdateScript {
    /// 3.7.0: a project can list SSH connections, so every saved project gains an empty
    /// `sshConnections`.
    static let update3_7_0 = UpdateScript(
        version: ReleaseVersion(major: 3, minor: 7, patch: 0),
        summary: "Gives every project a list of SSH connections, empty to begin with."
    ) { context in
        context.state.edit("items") { items in
            items.editEach { item in
                guard item["kind"] == "project" else { return }
                item.edit("project") { $0.fill("sshConnections", with: []) }
            }
        }
    }
}
