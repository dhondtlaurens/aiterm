import Foundation

/// Whether a worker's last message asks a question, and the question itself.
public enum WorkerTurn {
    /// The most of a worker's question `run_status` carries.
    public static let questionLimit = 300

    /// How `WorkerTurn` classifies a worker's last message:
    /// - `.question`: authoritative or high-confidence actionable question awaiting an answer.
    /// - `.suspected`: uncertain question-like signal worth Operator inspection, never an automatic question binding or authorization.
    /// - `.none`: normal completion or status text with no pending question.
    public enum Classification: Equatable, Sendable {
        case none
        case question(String)
        case suspected(String)
    }

    private struct Block {
        let lines: [String]
        let isCode: Bool
    }

    /// Characters stripped from the end of a question line when checking whether it terminates at `?`.
    private static let trailingAfterQuestion = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "*_`~)]\"”'’!."))
    private static let leadingMarkdown = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "#*_~"))
    /// Leading characters that mark a paragraph as quoted text or inline code rather than an authoritative marker.
    private static let nonAuthoritativeOpeners: Set<Character> = ["\"", "“", "'", "‘", "`", ">"]

    /// Whether the worker left a pending question: an explicit Question marker, a scope decision
    /// it stopped for, or an actionable final-paragraph question (with optional answer choices or brief explanation).
    /// Trailing status does not answer a marked question.
    public static func endsWithQuestion(_ lastMessage: String?) -> Bool {
        if case .question = classify(lastMessage) { return true }
        return false
    }

    /// A suspected missed question when detection is uncertain, clipped to `questionLimit`; nil otherwise.
    public static func suspectedQuestion(_ lastMessage: String?) -> String? {
        if case .suspected(let text) = classify(lastMessage) { return text }
        return nil
    }

    /// Classifies `lastMessage` into `.question`, `.suspected`, or `.none`.
    public static func classify(_ lastMessage: String?) -> Classification {
        guard let message = lastMessage else { return .none }
        let blocks = splitBlocks(message)
        guard !blocks.isEmpty else { return .none }

        let paragraphs = blocks.filter { !$0.isCode }.map(\.lines)
        guard !paragraphs.isEmpty else { return .none }

        let lower = message.lowercased()
        let scopeStop = (lower.contains("scope rule") && lower.contains("stop"))
            || lower.contains("outside the authorized scope") || lower.contains("out-of-scope")
            || lower.contains("stopped at a spec question")

        // 1. Authoritative markers: explicit Question: paragraphs and scope-stop questions survive trailing status output.
        for index in paragraphs.indices.reversed() {
            let lines = paragraphs[index]
            guard !isBlockquote(lines), !isIndentedCodeBlock(lines) else { continue }
            let paragraph = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = paragraph.first, nonAuthoritativeOpeners.contains(first) { continue }
            // Never strip backticks here: inline code such as `` `Question: ...` `` is quoted/code text.
            let bare = paragraph.trimmingCharacters(in: CharacterSet(charactersIn: "#*_~ "))
            let explicit = bare.range(of: #"^question(?:\*\*|__|\*|_|~)?\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil
            let permission = scopeStop && bare.hasPrefix("May I ") && lastUnmaskedQuestionIndex(in: paragraph) != nil
            let scopeChoice = scopeStop && bare.hasPrefix("Should ")
                && (lastUnmaskedQuestionIndex(in: paragraph) != nil || bare.hasSuffix(":"))
            guard explicit || permission || scopeChoice else { continue }
            var chosen = lines
            for options in paragraphs.dropFirst(index + 1) {
                guard let first = options.first?.trimmingCharacters(in: .whitespaces), isOptionLine(first) else { break }
                chosen += [""] + options
            }
            return .question(clip(chosen))
        }

        // Without an authoritative marker or scope stop, a trailing fenced code block is usually status/output.
        // Surface an immediately preceding actionable question ending in `?` (e.g., "May I run this?\n```bash...```")
        // as suspected for inspection rather than discarding it silently.
        if blocks.last?.isCode == true {
            if blocks.count >= 2, !blocks[blocks.count - 2].isCode {
                let prev = blocks[blocks.count - 2].lines
                if !isBlockquote(prev) {
                    let prevText = nonBlockquoteLines(prev).joined(separator: " ")
                    let prevChars = Array(prevText)
                    let prevMasked = maskNonProseChars(prevChars)
                    if let qIdx = prevMasked.lastIndex(of: "?") {
                        let after = String(prevChars[(qIdx + 1)...]).trimmingCharacters(in: trailingAfterQuestion)
                        let sentence = extractQuestionSentence(orig: prevChars, masked: prevMasked, questionOffset: qIdx)
                        if after.isEmpty, isActionableQuestion(sentence), !isRhetoricalQuestion(sentence) {
                            return .suspected(clip(prev))
                        }
                    }
                }
            }
            return .none
        }

        // 2. Analyze the final non-code paragraph, attaching trailing pure option-list paragraphs ONLY when
        //    those option lines do not themselves ask a question and do not report completed work answering
        //    an investigative question (preserves list-style questions while rejecting "Why did CI fail?\n\n- Fixed...").
        var optionParagraphs: [[String]] = []
        var candidateIndex = paragraphs.count - 1
        while candidateIndex > 0,
              isPureOptionParagraph(paragraphs[candidateIndex]),
              !paragraphHasUnmaskedQuestionMark(paragraphs[candidateIndex]),
              !isCompletedWorkList(paragraphs[candidateIndex], following: paragraphs[candidateIndex - 1]) {
            optionParagraphs.insert(paragraphs[candidateIndex], at: 0)
            candidateIndex -= 1
        }
        let finalParagraph = paragraphs[candidateIndex]
        guard !isBlockquote(finalParagraph) else { return .none }

        var chosen = finalParagraph
        for options in optionParagraphs { chosen += [""] + options }

        let (proseLines, inlineOptionLines) = splitInlineOptions(finalParagraph)
        let scanLines = nonBlockquoteLines(proseLines)
        guard !scanLines.isEmpty else { return .none }

        let proseText = scanLines.joined(separator: " ")
        let origChars = Array(proseText)
        let maskedChars = maskNonProseChars(origChars)

        if let qOffset = maskedChars.lastIndex(of: "?") {
            let questionSentence = extractQuestionSentence(orig: origChars, masked: maskedChars, questionOffset: qOffset)
            let rawAfterChars = Array(origChars[(qOffset + 1)...])
            let rawAfter = String(rawAfterChars)
            let trimmedAfter = rawAfter.trimmingCharacters(in: trailingAfterQuestion)

            if isRhetoricalQuestion(questionSentence) {
                return .none
            }

            // Ends directly at `?` (with optional markdown/closing punctuation and optional answer choices).
            if trimmedAfter.isEmpty {
                return .question(clip(chosen))
            }

            // Question followed by explanatory sentences within the final paragraph.
            let maskedAfter = String(maskNonProseChars(rawAfterChars))
            if looksLikeExplicitSelfAnswer(maskedAfter) {
                return .none
            }
            if isDirectDecisionQuestion(questionSentence) {
                if looksLikeAwaitingInput(maskedAfter) {
                    return .question(clip(chosen))
                }
                if looksLikeUnambiguousSelfDecision(maskedAfter) {
                    return .none
                }
                if looksLikeAmbiguousPrerequisiteOrSettled(maskedAfter) {
                    return .suspected(clip(chosen))
                }
                if isBriefExplanation(maskedAfter) {
                    return .question(clip(chosen))
                }
                // Longer non-self-answered explanation after a direct decision question surfaces for inspection.
                return .suspected(clip(chosen))
            }
            if looksLikeCompletedWork(maskedAfter) || looksLikeUnambiguousSelfDecision(maskedAfter) {
                return .none
            }
            if isImpersonalShouldQuestion(questionSentence), isBriefExplanation(maskedAfter) {
                return .question(clip(chosen))
            }
            if isInvestigativeOrExplanatoryQuestion(questionSentence) {
                return .none
            }
            if isBriefExplanation(maskedAfter) {
                return .suspected(clip(chosen))
            }
            return .none
        }

        // No prose `?` in the final paragraph: surface explicit awaiting-approval/confirmation phrasing as suspected
        // (checked on the final sentence so prerequisite notes like "All tests passed. Production is awaiting your approval." still surface),
        // or a preceding actionable question (with optional choice lines) followed by a brief non-completion paragraph as suspected.
        let maskedString = String(maskedChars)
        if inlineOptionLines.isEmpty, optionParagraphs.isEmpty {
            let finalSentence = lastSentence(in: maskedString)
            if looksLikeAwaitingInput(finalSentence), !looksLikeCompletedWork(finalSentence) {
                return .suspected(clip(finalParagraph))
            }
            if candidateIndex > 0, !looksLikeExplicitSelfAnswer(maskedString), !looksLikeCompletedWork(maskedString),
               isBriefExplanation(maskedString) {
                // Skip an intervening pure option-list paragraph (e.g. question -> blank line -> choices -> blank line -> recommendation).
                var prevIndex = candidateIndex - 1
                var interveningOptions: [[String]] = []
                while prevIndex > 0,
                      isPureOptionParagraph(paragraphs[prevIndex]),
                      !paragraphHasUnmaskedQuestionMark(paragraphs[prevIndex]) {
                    interveningOptions.insert(paragraphs[prevIndex], at: 0)
                    prevIndex -= 1
                }
                let previous = paragraphs[prevIndex]
                if !isBlockquote(previous), !isIndentedCodeBlock(previous) {
                    let (prevProseLines, _) = splitInlineOptions(previous)
                    let prevText = nonBlockquoteLines(prevProseLines).joined(separator: " ")
                    let prevChars = Array(prevText)
                    let prevMasked = maskNonProseChars(prevChars)
                    if let prevQ = prevMasked.lastIndex(of: "?") {
                        let prevAfter = String(prevChars[(prevQ + 1)...])
                            .trimmingCharacters(in: trailingAfterQuestion)
                        let prevSentence = extractQuestionSentence(orig: prevChars, masked: prevMasked, questionOffset: prevQ)
                        if prevAfter.isEmpty, isActionableQuestion(prevSentence), !isRhetoricalQuestion(prevSentence) {
                            var excerpt = previous
                            for opts in interveningOptions { excerpt += [""] + opts }
                            excerpt += [""] + finalParagraph
                            return .suspected(clip(excerpt))
                        }
                    }
                }
            }
        }

        return .none
    }

    /// The question and any answer choices, cut to the tool's display limit.
    public static func question(_ lastMessage: String) -> String {
        if case .question(let text) = classify(lastMessage) { return text }
        let lines = lastMessage.components(separatedBy: .newlines)
        var paragraph: [String] = []
        for line in lines.reversed() {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, !paragraph.isEmpty { break }
            if !blank { paragraph.insert(line, at: 0) }
        }
        return clip(paragraph)
    }

    private static func clip(_ lines: [String]) -> String {
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > questionLimit ? String(text.prefix(questionLimit - 1)) + "…" : text
    }

    /// Splits `message` into fenced code blocks and prose paragraphs separated by blank lines.
    private static func splitBlocks(_ message: String) -> [Block] {
        let lines = message.components(separatedBy: .newlines)
        var blocks: [Block] = []
        var current: [String] = []
        var fence: (char: Character, count: Int)?

        func flush(isCode: Bool) {
            if !current.isEmpty {
                blocks.append(Block(lines: current, isCode: isCode))
                current = []
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                current.append(line)
                if isClosingFence(trimmed, char: open.char, count: open.count) {
                    flush(isCode: true)
                    fence = nil
                }
                continue
            }
            if let opened = openingFence(trimmed) {
                flush(isCode: false)
                fence = opened
                current.append(line)
                continue
            }
            if trimmed.isEmpty {
                flush(isCode: false)
            } else {
                current.append(line)
            }
        }
        flush(isCode: fence != nil)
        return blocks
    }

    private static func openingFence(_ trimmed: String) -> (char: Character, count: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = trimmed.dropFirst(count)
        // CommonMark: backtick fence info strings cannot contain backticks (prevents inline ```foo``` from opening a fence).
        if first == "`", rest.contains("`") { return nil }
        return (first, count)
    }

    private static func isClosingFence(_ trimmed: String, char: Character, count: Int) -> Bool {
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0 == char }) else { return false }
        return trimmed.count >= count
    }

    private static func isBlockquote(_ lines: [String]) -> Bool {
        let nonEmpty = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !nonEmpty.isEmpty && nonEmpty.allSatisfy { $0.hasPrefix(">") }
    }

    /// Markdown 4-space or tab-indented code block (every non-empty line indented by >= 4 spaces or a tab).
    private static func isIndentedCodeBlock(_ lines: [String]) -> Bool {
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return !nonEmpty.isEmpty && nonEmpty.allSatisfy { $0.hasPrefix("    ") || $0.hasPrefix("\t") }
    }

    /// Excludes quoted `>` lines inside mixed paragraphs so quoted questions never bind as real questions.
    private static func nonBlockquoteLines(_ lines: [String]) -> [String] {
        lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
    }

    private static func isOptionLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ")
            || trimmed.range(of: #"^\d+[.)]\s"#, options: .regularExpression) != nil
    }

    private static func isPureOptionParagraph(_ lines: [String]) -> Bool {
        let nonEmpty = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !nonEmpty.isEmpty && nonEmpty.allSatisfy(isOptionLine)
    }

    private static func paragraphHasUnmaskedQuestionMark(_ lines: [String]) -> Bool {
        let text = nonBlockquoteLines(lines).joined(separator: " ")
        return lastUnmaskedQuestionIndex(in: text) != nil
    }

    /// Only treats a trailing list as completed-work bullets when it answers an investigative question
    /// (e.g. "Why did CI fail?\n\n- Fixed the stale lockfile."), never when it lists choices for a decision question
    /// (e.g. "How should I proceed?\n\n- Revert the merged commit\n- Fix forward").
    private static func isCompletedWorkList(_ options: [String], following preceding: [String]) -> Bool {
        let prevText = nonBlockquoteLines(preceding).joined(separator: " ")
        let prevChars = Array(prevText)
        let prevMasked = maskNonProseChars(prevChars)
        if let qIdx = prevMasked.lastIndex(of: "?") {
            let sentence = extractQuestionSentence(orig: prevChars, masked: prevMasked, questionOffset: qIdx)
            if isInvestigativeOrExplanatoryQuestion(sentence) { return true }
        }
        return false
    }

    /// Separates trailing answer-choice lines (e.g. `- Option A\n- Option B`) from the preceding prose lines of a paragraph.
    /// Never peels a list line that itself contains an unmasked `?` or completed-work bullet answers to an investigative question.
    private static func splitInlineOptions(_ lines: [String]) -> (prose: [String], options: [String]) {
        var splitIndex = lines.count
        while splitIndex > 0 {
            let line = lines[splitIndex - 1]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard isOptionLine(trimmed), lastUnmaskedQuestionIndex(in: line) == nil else { break }
            splitIndex -= 1
        }
        if splitIndex == 0 || splitIndex == lines.count { return (lines, []) }
        let prose = Array(lines[..<splitIndex])
        let options = Array(lines[splitIndex...])
        if isCompletedWorkList(options, following: prose) {
            return (lines, [])
        }
        return (prose, options)
    }

    private static func lastUnmaskedQuestionIndex(in text: String) -> Int? {
        maskNonProseChars(Array(text)).lastIndex(of: "?")
    }

    /// Masks inline code spans, URLs, and balanced quoted spans with ASCII spaces in a `[Character]` array
    /// of identical length to `origChars`, ensuring 1:1 Character-index correspondence even with multi-byte UTF-8.
    private static func maskNonProseChars(_ origChars: [Character]) -> [Character] {
        var chars = origChars
        let count = chars.count
        var i = 0

        // 1. Mask inline code spans (`...`, ``...``, etc.).
        while i < count {
            if chars[i] == "`" {
                let start = i
                var ticks = 0
                while i < count, chars[i] == "`" { ticks += 1; i += 1 }
                var j = i
                var closed = false
                while j < count {
                    if chars[j] == "`" {
                        var closeTicks = 0
                        let closeStart = j
                        while j < count, chars[j] == "`" { closeTicks += 1; j += 1 }
                        if closeTicks == ticks {
                            for k in start..<j { chars[k] = " " }
                            i = j
                            closed = true
                            break
                        }
                        if closeStart == j { j += 1 }
                    } else {
                        j += 1
                    }
                }
                if !closed { i = start + ticks }
            } else {
                i += 1
            }
        }

        // 2. Mask URLs (https://... or http://...) using character offsets, leaving trailing sentence punctuation,
        //    Markdown emphasis, and closing quotes unmasked so questions like "**Should I merge https://.../42?**" keep their `?`.
        let urlTerminators: Set<Character> = [")", "]", ">", "\""]
        let trailingOutsideURL: Set<Character> = [".", "?", "!", ",", ";", ":", "*", "_", "~", "'", "’", "”"]
        i = 0
        while i < count {
            if startsWithHTTP(chars, at: i) {
                var j = i
                while j < count, !chars[j].isWhitespace, !urlTerminators.contains(chars[j]) {
                    j += 1
                }
                while j > i, trailingOutsideURL.contains(chars[j - 1]) {
                    j -= 1
                }
                for k in i..<j { chars[k] = " " }
                i = j
            } else {
                i += 1
            }
        }

        // 3. Mask balanced quoted spans ("...", “...”, and '...' not preceded by a letter/digit contraction).
        i = 0
        while i < count {
            let ch = chars[i]
            let closing: Character?
            if ch == "\"" {
                closing = "\""
            } else if ch == "“" {
                closing = "”"
            } else if ch == "'" || ch == "‘" {
                let prevIsWord = i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                closing = prevIsWord ? nil : (ch == "'" ? "'" : "’")
            } else {
                closing = nil
            }
            if let endChar = closing {
                var j = i + 1
                var foundEnd: Int?
                while j < count {
                    if chars[j] == "\\" { j += 2; continue }
                    if chars[j] == endChar {
                        // Avoid treating an apostrophe inside a contraction (e.g. `I'll`) as a closing single quote.
                        let nextIsWord = (endChar == "'") && (j + 1 < count) && chars[j + 1].isLetter
                        if !nextIsWord {
                            foundEnd = j
                            break
                        }
                    }
                    j += 1
                }
                if let end = foundEnd {
                    for k in i...end { chars[k] = " " }
                    i = end + 1
                    continue
                }
            }
            i += 1
        }
        return chars
    }

    private static func startsWithHTTP(_ chars: [Character], at index: Int) -> Bool {
        let http: [Character] = ["h", "t", "t", "p", ":", "/", "/"]
        let https: [Character] = ["h", "t", "t", "p", "s", ":", "/", "/"]
        func matches(_ prefix: [Character]) -> Bool {
            guard index + prefix.count <= chars.count else { return false }
            for offset in 0..<prefix.count {
                if chars[index + offset].lowercased() != String(prefix[offset]) { return false }
            }
            return true
        }
        return matches(https) || matches(http)
    }

    /// Extracts the single sentence ending at `questionOffset` using sentence boundaries in `masked` (1:1 Character offsets).
    private static func extractQuestionSentence(orig: [Character], masked: [Character], questionOffset: Int) -> String {
        var start = 0
        var idx = 0
        while idx < questionOffset {
            let ch = masked[idx]
            if (ch == "." || ch == "!" || ch == "?"), idx + 1 < questionOffset, masked[idx + 1].isWhitespace {
                // Skip numbered list prefixes such as `1. Should I...` right at the start of a sentence.
                let tokenStart = start
                let isNumberPrefix = ch == "." && idx > tokenStart && orig[tokenStart..<idx].allSatisfy(\.isNumber)
                if !isNumberPrefix {
                    start = idx + 2
                }
            }
            idx += 1
        }
        guard start <= questionOffset else { return "" }
        return String(orig[start...questionOffset]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedQuestionLead(_ sentence: String) -> String {
        var text = sentence.trimmingCharacters(in: leadingMarkdown).lowercased()
        // Strip leading list marker when a question is written as a bullet or numbered item.
        if let range = text.range(of: #"^(?:[-*•]\s+|\d+[.)]\s+)"#, options: .regularExpression) {
            text = String(text[range.upperBound...]).trimmingCharacters(in: leadingMarkdown)
        }
        // Strip optional short lead-in phrases before the actual question clause.
        let leadIns = [
            #"^(?:before i (?:continue|proceed|start|deploy|run|merge)|next|lastly|finally|if so|otherwise|to confirm|please confirm|one question|quick question)[,:]\s+"#,
            #"^(?:so|and|but|or)[,\s]+"#,
        ]
        for pattern in leadIns {
            if let range = text.range(of: pattern, options: .regularExpression) {
                text = String(text[range.upperBound...]).trimmingCharacters(in: leadingMarkdown)
            }
        }
        return text
    }

    private static func isDirectDecisionQuestion(_ sentence: String) -> Bool {
        let lead = normalizedQuestionLead(sentence)
        let patterns = [
            #"^(?:should|shall|may|can|could)\s+(?:i|we)\b"#,
            #"^(?:do|would|will)\s+you\s+(?:want|like|prefer|approve|mind|confirm)\b"#,
            #"^(?:can|could)\s+you\s+(?:approve|confirm|review|let\s+me\s+know)\b"#,
            #"^(?:do|would)\s+we\s+(?:want|need)\b"#,
            #"^want\s+me\s+to\b"#,
            #"^(?:are\s+you\s+(?:okay|ok|ready|good)|are\s+we\s+(?:ready|good)|is\s+it\s+(?:okay|ok|fine|good|alright))\b"#,
            #"^(?:ready\s+(?:to|for)|ok\s+to|okay\s+to|proceed\s+with|go\s+ahead\s+(?:with|and)|approve\b|confirm\b)"#,
            #"^(?:which|what)\s+.{0,80}\b(?:should\s+(?:i|we)|do\s+you\s+(?:want|prefer)|would\s+you\s+(?:like|prefer))\b"#,
            #"^how\s+(?:should\s+(?:i|we)|would\s+you\s+(?:like|prefer)|do\s+you\s+want)\b"#,
        ]
        return patterns.contains { lead.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isImpersonalShouldQuestion(_ sentence: String) -> Bool {
        let lead = normalizedQuestionLead(sentence)
        let patterns = [
            #"^should\s+(?:this|that|these|those|the|it|all|each|any)\b"#,
            #"^should\s+`[^`]+`"#,
        ]
        return patterns.contains { lead.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isActionableQuestion(_ sentence: String) -> Bool {
        isDirectDecisionQuestion(sentence) || isImpersonalShouldQuestion(sentence)
    }

    private static func isRhetoricalQuestion(_ sentence: String) -> Bool {
        let lead = normalizedQuestionLead(sentence)
        let patterns = [
            #"^who\s+(?:knew|cares|would have thought)\b"#,
            #"^what\s+could\s+go\s+wrong\b"#,
            #"^(?:isn't|aren't|wasn't|weren't|doesn't|don't)\s+(?:that|this|it)\s+(?:cleaner|nicer|better|simpler|neat|great|obvious)\b"#,
            #"^right\?$"#,
        ]
        return patterns.contains { lead.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isInvestigativeOrExplanatoryQuestion(_ sentence: String) -> Bool {
        let lead = normalizedQuestionLead(sentence)
        let patterns = [
            #"^why\s+(?:did|was|were|is|are|does|do)\b"#,
            #"^what\s+(?:changed|happened|caused|is\s+this|was\s+that)\b"#,
            #"^how\s+(?:did|does|was|is)\b"#,
        ]
        return patterns.contains { lead.range(of: $0, options: .regularExpression) != nil }
    }

    private static func looksLikeExplicitSelfAnswer(_ maskedAfter: String) -> Bool {
        let trimmed = maskedAfter
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "([—–-:*_`~")))
            .lowercased()
        let patterns = [
            // Match standalone "Yes," / "No," / "Yes —" / "No —" self-answers, NOT determiners like "No files will be deleted."
            #"^(?:yes|no|nope)(?:\s*[—–-]|[,.:;]|$)"#,
            #"^(?:turns out|because|it was|they were|answer\s*:)\b"#,
            #"^the\s+(?:cause|issue|reason|fix)\s+(?:is|was)\b"#,
            #"^actually,\s*(?:yes|no|it)\b"#,
        ]
        return patterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    /// Unambiguous self-decided choice where the worker already selected an option on its own.
    private static func looksLikeUnambiguousSelfDecision(_ maskedAfter: String) -> Bool {
        let lower = maskedAfter.lowercased()
        let patterns = [
            #"\b(?:i|we)\s+(?:went\s+with|decided(?:\s+(?:on|to|against))?|chose|picked|opted(?:\s+(?:for|to))?)\b"#,
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    /// Ambiguous prerequisite/settlement wording (`I used`, `I kept`, `I skipped`, `already ...`) after a direct decision
    /// question: surface as `.suspected` rather than dropping silently or blindly confirming.
    private static func looksLikeAmbiguousPrerequisiteOrSettled(_ maskedAfter: String) -> Bool {
        let trimmed = maskedAfter
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "([—–-:*_`~")))
            .lowercased()
        let patterns = [
            #"^already\b"#,
            #"\b(?:i|we)\s+(?:used|kept|skipped)\b"#,
            #"\bi\s+(?:have\s+)?already\s+(?:fixed|committed|pushed|merged|deployed|updated|patched|resolved|invalidated|done)\b"#,
            #"\balready\s+(?:covers|covered|fixed|handled|done|committed|invalidated|resolved)\b"#,
        ]
        return patterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    private static func lastSentence(in masked: String) -> String {
        let trimmed = masked.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let chars = Array(trimmed)
        var start = 0
        var i = 0
        while i + 1 < chars.count {
            if (chars[i] == "." || chars[i] == "!" || chars[i] == "?"), chars[i + 1].isWhitespace {
                start = i + 2
            }
            i += 1
        }
        return String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeCompletedWork(_ maskedAfter: String) -> Bool {
        let lower = maskedAfter.lowercased()
        let patterns = [
            #"\b(?:fixed(?:\s+(?:it|the|this|that)\b|[.!;,])|i\s+fixed\b)"#,
            #"\b(?:committed|pushed|merged|resolved|stabilized|patched)\b"#,
            #"\b(?:all\s+)?tests?\s+pass(?:ed|ing)?\b"#,
            #"\ball\s+(?:checks\s+are\s+)?green\b"#,
            #"\balready\s+(?:covers|covered|fixed|handled|done|committed|merged|invalidated|resolved)\b"#,
            #"\bit\s+works\s+now\b"#,
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func looksLikeAwaitingInput(_ masked: String) -> Bool {
        let lower = masked.lowercased()
        let patterns = [
            #"\b(?:needs?|awaiting|waiting\s+(?:on|for)|pending)\s+your\s+(?:approval|decision|confirmation|go-ahead|input|sign-off)\b"#,
            #"\bplease\s+(?:confirm|advise|let\s+me\s+know|approve)\b"#,
            #"\blet\s+me\s+know\s+(?:if|whether)\s+(?:i\s+should|we\s+should|you\s+want\s+me\s+to|to\s+(?:proceed|deploy|merge|run|continue|apply|push|commit))\b"#,
            #"\b(?:on\s+hold|stopped)\s+(?:pending|awaiting|waiting\s+(?:on|for))\s+your\b"#,
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isBriefExplanation(_ maskedAfter: String) -> Bool {
        let trimmed = maskedAfter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 600 else { return false }
        let regex = try? NSRegularExpression(pattern: #"[.!?](?:\s|$)"#)
        let sentences = regex?.numberOfMatches(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)) ?? 0
        return sentences <= 3
    }
}
