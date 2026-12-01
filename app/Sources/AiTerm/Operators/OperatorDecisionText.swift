import Foundation
import CoreText
import AiTermCore

/// A lossless display representation; the action itself always keeps its original bytes.
struct OperatorDecisionText {
    let text: String
    let escaped: Bool

    init(_ raw: String, code: Bool = false) {
        escaped = raw.unicodeScalars.contains(where: Self.needsEscape)
            || (code && raw.utf8.contains { $0 > 0x7F }) || Self.hasRightToLeftRun(raw)
        guard escaped else { text = raw; return }
        // Escape the entire field to ASCII once needed. Doubling literal backslashes makes
        // an actual control distinct from an agent-written spelling such as \u{202E}.
        text = raw.unicodeScalars.map { scalar in
            if scalar.value == 0x5C { return "\\\\" }
            if scalar.value == 0x0A { return "\n" }
            if scalar.value < 0x20 || scalar.value > 0x7E {
                return String(format: "\\u{%04X}", scalar.value)
            }
            return String(scalar)
        }.joined()
    }
    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value == 0x0A { return false }
        return scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
            || scalar.properties.isDefaultIgnorableCodePoint
            || (scalar.properties.isWhitespace && scalar.value != 0x20)
    }
    private static func hasRightToLeftRun(_ raw: String) -> Bool {
        guard raw.utf8.contains(where: { $0 > 0x7F }) else { return false }
        // Use the platform's bidi resolution, including neutral punctuation between RTL
        // letters or numbers. Inspect every paragraph; a later line can reorder too.
        return raw.split(separator: "\n").contains { paragraph in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(paragraph)))
            return (CTLineGetGlyphRuns(line) as! [CTRun]).contains { CTRunGetStatus($0).contains(.rightToLeft) }
        }
    }
}

extension OperatorUserDecision {
    var usesEscapedText: Bool {
        [title, text, reason].contains { OperatorDecisionText($0).escaped }
            || details.contains { OperatorDecisionText($0.label).escaped || OperatorDecisionText($0.text, code: $0.code).escaped }
    }
}
