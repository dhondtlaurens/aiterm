import Foundation
import Testing

/// No agent knowledge outside `AiTermCore/Harnesses/` (and `AiTerm/Snapshots/`): every harness's
/// CLI flags, paths, parsers, and rules live in its adapter under `AiTermCore/Harnesses/`.
///
/// Mirrors `daemon/tests/test_agent_boundary.py`: scans every `.swift` source under
/// `app/Sources/AiTermCore/` and `app/Sources/AiTerm/` outside `AiTermCore/Harnesses/` and
/// `AiTerm/Snapshots/` (skipping `//` and `/* */` comments, and ignoring math `Double.pi`,
/// `CGFloat.pi`, and arithmetic `* .pi`) for four token kinds:
///
/// - `enum:.<agent>` — an agent enum or member literal (`.claude`, `.codex`, `.agy`, `.pi`);
/// - `switch:agent` — a `switch` statement whose `case` labels name an agent literal (enum or string);
/// - `str:<value>` — a string literal whose words include an agent name (`claude`, `codex`, `agy`,
///   `antigravity`, `pi`);
/// - `name:<identifier>` — an identifier whose camelCase or `_` segments include an agent name
///   (`isUncorroboratedAgy`, `claudeConfig`, `CodexAppServer`; not `pid`, `api`, `spin`).
///
/// `allowed` is what may remain, by file under `Sources/`, with each token's exact count. Any new
/// token or higher count fails, and so does any entry higher than what the scan finds, so each
/// slice must shrink it (docs/plans/2026-12-06-harness-adapters/5-app-adapter.md).
@Suite struct AgentBoundaryTests {
    static let agentWords: Set<String> = ["claude", "codex", "agy", "antigravity", "pi"]
    static let agentMembers: Set<String> = ["claude", "codex", "agy", "pi"]
    static let mathPiReceivers: Set<String> = ["Double", "CGFloat", "Float", "Float32", "Float64"]
    private static let segmentRegex = try! NSRegularExpression(pattern: #"[A-Z]+(?![a-z])|[A-Z]?[a-z]+|\d+"#)

    static func words(in text: String) -> Set<String> {
        var found: Set<String> = []
        for part in text.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }) {
            let ns = String(part) as NSString
            for match in segmentRegex.matches(in: String(part), range: NSRange(location: 0, length: ns.length)) {
                found.insert(ns.substring(with: match.range).lowercased())
            }
        }
        return found
    }

    private enum Token {
        case ident(String)
        case dot
        case string(String)
        case op(Character)
        case openBrace
        case closeBrace
        case colon
        case other
    }

    /// Lexes Swift source into code tokens while skipping comments and recursing into `\(...)`
    /// string interpolations so neither comments nor interpolations hide or fabricate hits.
    private static func lex(_ source: String) -> [Token] {
        let chars = Array(source)
        var tokens: [Token] = []
        var i = 0
        lexRange(chars, from: &i, stopAtCloseParen: false, into: &tokens)
        return tokens
    }

    private static func lexRange(_ chars: [Character], from i: inout Int, stopAtCloseParen: Bool, into tokens: inout [Token]) {
        var parenDepth = 0
        let n = chars.count
        while i < n {
            let c = chars[i]
            if c == "/", i + 1 < n, chars[i + 1] == "/" {
                i += 2
                while i < n, chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/", i + 1 < n, chars[i + 1] == "*" {
                var depth = 1
                i += 2
                while i < n, depth > 0 {
                    if chars[i] == "/", i + 1 < n, chars[i + 1] == "*" { depth += 1; i += 2 }
                    else if chars[i] == "*", i + 1 < n, chars[i + 1] == "/" { depth -= 1; i += 2 }
                    else { i += 1 }
                }
                continue
            }
            if c == "#" || c == "\"" {
                var hashes = 0
                while i + hashes < n, chars[i + hashes] == "#" { hashes += 1 }
                if i + hashes < n, chars[i + hashes] == "\"" {
                    i += hashes
                    let multiline = i + 2 < n && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\""
                    i += multiline ? 3 : 1
                    var literal = ""
                    while i < n {
                        // Interpolation: `\` followed by `hashes` `#`s and `(`
                        if chars[i] == "\\", i + 1 + hashes < n,
                           (0..<hashes).allSatisfy({ chars[i + 1 + $0] == "#" }),
                           chars[i + 1 + hashes] == "(" {
                            if !literal.isEmpty { tokens.append(.string(literal)); literal = "" }
                            i += 2 + hashes
                            lexRange(chars, from: &i, stopAtCloseParen: true, into: &tokens)
                            continue
                        }
                        if hashes == 0, chars[i] == "\\", i + 1 < n {
                            literal.append(chars[i])
                            literal.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        if multiline {
                            if i + 2 + hashes < n, chars[i] == "\"", chars[i + 1] == "\"", chars[i + 2] == "\"",
                               (0..<hashes).allSatisfy({ chars[i + 3 + $0] == "#" }) {
                                i += 3 + hashes
                                break
                            }
                        } else if chars[i] == "\"", i + hashes < n,
                                  (0..<hashes).allSatisfy({ chars[i + 1 + $0] == "#" }) {
                            i += 1 + hashes
                            break
                        }
                        literal.append(chars[i])
                        i += 1
                    }
                    tokens.append(.string(literal))
                    continue
                }
            }
            if stopAtCloseParen {
                if c == "(" { parenDepth += 1; tokens.append(.other); i += 1; continue }
                if c == ")" {
                    if parenDepth == 0 { i += 1; return }
                    parenDepth -= 1
                    tokens.append(.other)
                    i += 1
                    continue
                }
            }
            if c.isWhitespace { i += 1; continue }
            if c == "." { tokens.append(.dot); i += 1; continue }
            if c == "{" { tokens.append(.openBrace); i += 1; continue }
            if c == "}" { tokens.append(.closeBrace); i += 1; continue }
            if c == ":" { tokens.append(.colon); i += 1; continue }
            if c == "*" || c == "/" || c == "+" || c == "-" { tokens.append(.op(c)); i += 1; continue }
            if c == "_" || (c.isASCII && c.isLetter) {
                let start = i
                i += 1
                while i < n, chars[i] == "_" || (chars[i].isASCII && (chars[i].isLetter || chars[i].isNumber)) { i += 1 }
                tokens.append(.ident(String(chars[start..<i])))
                continue
            }
            if c.isASCII && c.isNumber {
                while i < n, chars[i] == "_" || (chars[i].isASCII && (chars[i].isLetter || chars[i].isNumber)) { i += 1 }
                tokens.append(.other)
                continue
            }
            tokens.append(.other)
            i += 1
        }
    }

    /// Every agent token in one Swift file's source, counted by key.
    static func scanSource(_ source: String) -> [String: Int] {
        let tokens = lex(source)
        var counts: [String: Int] = [:]
        func add(_ key: String) { counts[key, default: 0] += 1 }

        // Track switch-statement brace nesting so each `switch` with an agent `case` counts once.
        var switchDepths: [(braceDepth: Int, sawAgentCase: Bool)] = []
        var braceDepth = 0
        var waitingForSwitchBrace = false
        var inCaseLabel = false

        for idx in tokens.indices {
            let token = tokens[idx]
            let prev: Token? = idx > 0 ? tokens[idx - 1] : nil
            let prev2: Token? = idx > 1 ? tokens[idx - 2] : nil

            switch token {
            case .ident("switch"):
                waitingForSwitchBrace = true
            case .ident("case"):
                if !switchDepths.isEmpty, switchDepths.last?.braceDepth == braceDepth {
                    inCaseLabel = true
                }
            case .openBrace:
                braceDepth += 1
                inCaseLabel = false
                if waitingForSwitchBrace {
                    switchDepths.append((braceDepth: braceDepth, sawAgentCase: false))
                    waitingForSwitchBrace = false
                }
            case .closeBrace:
                if let last = switchDepths.last, last.braceDepth == braceDepth {
                    if last.sawAgentCase { add("switch:agent") }
                    switchDepths.removeLast()
                }
                braceDepth = max(0, braceDepth - 1)
                inCaseLabel = false
            case .colon:
                inCaseLabel = false
            default:
                break
            }

            switch token {
            case .ident(let name):
                if case .dot = prev {
                    if agentMembers.contains(name) {
                        let isMathPi: Bool = {
                            guard name == "pi" else { return false }
                            if case .ident(let receiver) = prev2, mathPiReceivers.contains(receiver) { return true }
                            if case .op = prev2 { return true }
                            return false
                        }()
                        if !isMathPi {
                            add("enum:.\(name)")
                            if inCaseLabel, !switchDepths.isEmpty {
                                switchDepths[switchDepths.count - 1].sawAgentCase = true
                            }
                        }
                    } else if !words(in: name).isDisjoint(with: agentWords) {
                        add("name:\(name)")
                    }
                } else if !words(in: name).isDisjoint(with: agentWords) {
                    add("name:\(name)")
                }
            case .string(let value):
                if !words(in: value).isDisjoint(with: agentWords) {
                    let key = value.replacingOccurrences(of: "\n", with: "\\n")
                    add("str:\(key)")
                    if inCaseLabel, agentMembers.contains(value.lowercased()), !switchDepths.isEmpty {
                        switchDepths[switchDepths.count - 1].sawAgentCase = true
                    }
                }
            default:
                break
            }
        }
        return counts
    }

    static func scan() throws -> [String: [String: Int]] {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var result: [String: [String: Int]] = [:]
        var scannedCount = 0
        for module in ["AiTermCore", "AiTerm"] {
            let root = sources.appendingPathComponent(module)
            let enumerator = try #require(FileManager.default.enumerator(atPath: root.path))
            for case let relative as String in enumerator where relative.hasSuffix(".swift") {
                let path = "\(module)/\(relative)"
                if path.hasPrefix("AiTermCore/Harnesses/") || path.hasPrefix("AiTerm/Snapshots/") { continue }
                scannedCount += 1
                let found = scanSource(try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8))
                if !found.isEmpty { result[path] = found }
            }
        }
        #expect(scannedCount > 50, "the boundary scan did not read AiTermCore and AiTerm")
        return result
    }

    @Test func noAgentKnowledgeOutsideHarnessesBeyondTheAllowlist() throws {
        let found = try Self.scan()
        var problems: [String] = []
        for file in Set(found.keys).union(Self.allowed.keys).sorted() {
            let have = found[file] ?? [:], allow = Self.allowed[file] ?? [:]
            for token in Set(have.keys).union(allow.keys).sorted() {
                let h = have[token] ?? 0, a = allow[token] ?? 0
                if h > a {
                    problems.append("\(file): \(token) appears \(h)x, allowed \(a)x")
                } else if h < a {
                    problems.append("\(file): \(token) is allowed \(a)x but appears \(h)x: shrink the allowlist")
                }
            }
        }
        #expect(problems.isEmpty, "\n\(problems.joined(separator: "\n"))")
    }

    @Test func theScannerCatchesEachKindOfTokenAndSkipsCommentsAndMathPi() {
        let sample = """
        // Claude and Codex in a comment; .agy and switch agent { case .pi: }
        /* Block comment mentioning Antigravity and claudeConfig */
        let angle = 2 * .pi + Double.pi + CGFloat.pi
        func check(pid: Int, api: String, spin: Bool) -> String {
            let x = session.isUncorroboratedAgy
            let y = "/hook/claude"
            let z = #"Antigravity \\#(agent == .codex)"#
            switch agent {
            case .claude: return "ok"
            case .pi: return "ok"
            default: return ""
            }
            switch tool {
            case "codex": return ""
            default: return ""
            }
        }
        """
        let found = Self.scanSource(sample)
        #expect(found == [
            "name:isUncorroboratedAgy": 1,
            "str:/hook/claude": 1,
            "str:Antigravity ": 1,
            "enum:.codex": 1,
            "enum:.claude": 1,
            "enum:.pi": 1,
            "str:codex": 1,
            "switch:agent": 2,
        ])
    }

    static let allowed: [String: [String: Int]] = [
        "AiTerm/DaemonConnection.swift": [
            "name:claudeConfigDirectory": 8,
        ],
        "AiTerm/HarnessSettingsModel.swift": [
            "enum:.agy": 2,
            "enum:.claude": 2,
            "enum:.codex": 2,
            "enum:.pi": 2,
            "name:agy": 2,
            "name:claude": 2,
            "name:codex": 2,
            "name:pi": 2,
            "str:Latest Claude model": 1,
            "str:Latest Codex model": 1,
            "str:openai-codex / gpt-5.6-sol": 1,
            "str:openai-codex/gpt-5.6-sol": 1,
        ],
        "AiTerm/HelperLink.swift": [
            "enum:.claude": 1,
            "name:ClaudeConfig": 1,
            "name:claudeConfig": 3,
            "name:claudeConfigDirectory": 1,
            "name:claudeDirectory": 3,
        ],
        "AiTerm/Views/VendorMark.swift": [
            "enum:.agy": 2,
            "enum:.claude": 3,
            "enum:.codex": 1,
            "enum:.pi": 4,
            "name:agy": 1,
            "name:antigravity": 1,
            "name:pi": 1,
            "name:piBadge": 1,
            "switch:agent": 1,
        ],
        "AiTermCore/Daemon/DaemonClient.swift": [
            "name:claudeConfigDirectory": 7,
            "str:The helper did not acknowledge Claude’s configuration directory": 1,
        ],
        "AiTermCore/Daemon/DaemonTypes.swift": [
            "name:claudeConfigDirectory": 1,
        ],
        "AiTermCore/LoginShellLocator.swift": [
            "name:claudeConfigDirectory": 2,
            "name:claudeMarker": 3,
            "str:--aiterm-claude-config-dir--": 1,
            #"str:print -r -- "${CLAUDE_CONFIG_DIR-}"; "#: 1,
        ],
        "AiTermCore/Models.swift": [
            "name:agy": 2,
            "name:claude": 2,
            "name:codex": 2,
            "name:pi": 2,
        ],
        "AiTermCore/Operators/OperatorProfile.swift": [
            "enum:.codex": 1,
        ],
        "AiTermCore/Operators/Signals/OperatorLaunch.swift": [
            "enum:.claude": 2,
            "name:ClaudeConfig": 1,
            "name:claude": 3,
            "name:claudeConfig": 3,
            "str:is busy in another Claude session. Try opening the Operator again": 1,
        ],
        "AiTermCore/Updates/Scripts/Update2_0_0.swift": [
            "str:claude": 2,
            "str:codex": 1,
            "str:pi": 1,
        ],
    ]
}
