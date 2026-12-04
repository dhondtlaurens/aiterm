import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct SSHConfigHostsTests {
    private func home(_ files: [String: String]) throws -> URL {
        let home = try ScratchFolder.make("aiterm-ssh-config-")
        for (path, text) in files {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return home
    }

    /// Every name on a `Host` line, in file order and once, whatever the keyword's case or an `=`;
    /// patterns and negations are left out, and so are comments.
    @Test func aliasesAreTheConcreteNamesOnHostLines() throws {
        let home = try home([".ssh/config": """
            # search tunnels
            Host search-dev search-acc
              HostName bastion.example
            host=search-prd
            Host = spaced
            Host =glued a=b
            Host *.internal !secret web-? *
            HOST "quoted one" search-dev
            Match host x
              User y
            """])
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(SSHConfigHosts.aliases(home: home) == ["search-dev", "search-acc", "search-prd", "spaced", "glued", "a=b", "quoted one"])
    }

    /// `Include` is followed where it stands, relative to `~/.ssh`, through `~` and globs, nested.
    @Test func includesAreFollowedInPlace() throws {
        let home = try home([
            ".ssh/config": "Host first\nInclude = config.d/*\nInclude ~/extra/ssh.conf\nHost last\n",
            ".ssh/config.d/a": "Host from-a\nInclude nested\n",
            ".ssh/config.d/b": "Host from-b\n",
            ".ssh/nested": "Host from-nested\n",
            "extra/ssh.conf": "Host from-extra\n",
        ])
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(SSHConfigHosts.aliases(home: home) == ["first", "from-a", "from-nested", "from-b", "from-extra", "last"])
    }

    /// No config, or one that includes itself, lists what it can and stops.
    @Test func aMissingOrLoopingConfigEnds() throws {
        let empty = try home([:])
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(SSHConfigHosts.aliases(home: empty) == [])
        let looping = try home([".ssh/config": "Host one\nInclude config\n"])
        defer { try? FileManager.default.removeItem(at: looping) }
        #expect(SSHConfigHosts.aliases(home: looping) == ["one"])
    }
}
