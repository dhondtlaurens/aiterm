import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The `Host` aliases `~/.ssh/config` offers: what a connection's host can be picked from.
///
/// Every name on a `Host` line, in the order ssh reads them and once each, following `Include` where
/// it stands (relative to `~/.ssh`, through `~` and globs, nested up to ssh's own depth of 16). A
/// pattern (`*`, `?`) or a negation (`!`) names no one host, so it is left out. It reads files: call
/// it off the main actor.
public enum SSHConfigHosts {
    static let maximumDepth = 16

    public static func aliases(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let sshFolder = home.appendingPathComponent(".ssh")
        var found: [String] = [], seen = Set<String>()
        read(sshFolder.appendingPathComponent("config"), sshFolder: sshFolder, home: home, depth: 0) { name in
            if seen.insert(name).inserted { found.append(name) }
        }
        return found
    }

    private static func read(_ file: URL, sshFolder: URL, home: URL, depth: Int, found: (String) -> Void) {
        guard depth < maximumDepth, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        for line in text.split(whereSeparator: \.isNewline) {
            guard let (keyword, arguments) = parse(line) else { continue }
            switch keyword {
            case "host":
                for name in arguments where !name.contains(where: { "*?!".contains($0) }) { found(name) }
            case "include":
                for pattern in arguments {
                    for path in expand(pattern, sshFolder: sshFolder, home: home) {
                        read(URL(fileURLWithPath: path), sshFolder: sshFolder, home: home, depth: depth + 1, found: found)
                    }
                }
            default: continue
            }
        }
    }

    /// A line's keyword, lowercased, and its arguments: split on whitespace and on one `=` between the keyword
    /// and its first argument, whitespace around it or not, double quotes holding a name with spaces together,
    /// nothing after a `#` that starts a word.
    static func parse(_ line: Substring) -> (String, [String])? {
        var words: [String] = [], current = "", quoted = false, started = false, separated = false
        func end() { if started { words.append(current) }; current = ""; started = false }
        for character in line {
            if quoted {
                if character == "\"" { quoted = false } else { current.append(character) }
            } else if character == "\"" {
                quoted = true; started = true
            } else if character == "=" && !separated && (words.isEmpty ? started : words.count == 1 && !started) {
                end(); separated = true
            } else if character.isWhitespace {
                end()
            } else if character == "#" && !started {
                break
            } else {
                current.append(character); started = true
            }
        }
        end()
        guard let keyword = words.first else { return nil }
        return (keyword.lowercased(), Array(words.dropFirst()))
    }

    /// The files an `Include` argument names, in glob order: `~/` from the home folder, a relative path
    /// from `~/.ssh`, as ssh reads the user's own configuration.
    private static func expand(_ pattern: String, sshFolder: URL, home: URL) -> [String] {
        let path: String
        if pattern.hasPrefix("~/") { path = home.appendingPathComponent(String(pattern.dropFirst(2))).path }
        else if pattern.hasPrefix("/") { path = pattern }
        else { path = sshFolder.appendingPathComponent(pattern).path }
        var matches = glob_t()
        defer { globfree(&matches) }
        guard glob(path, 0, nil, &matches) == 0 else { return [] }
        return (0..<Int(matches.gl_pathc)).compactMap { matches.gl_pathv[$0].map { String(cString: $0) } }
    }
}
