import Foundation
import Testing
@testable import AiTerm

struct OperatorDecisionTextTests {
    @Test(arguments: [UInt32(0x05D0), 0x0627, 0x0710, 0x0780, 0x07CA, 0x1E900], [false, true])
    func rightToLeftLettersCannotReorderActionPunctuation(value: UInt32, multiline: Bool) throws {
        let letter = String(try #require(Unicode.Scalar(value)))
        let prefix = multiline ? "Inspect the label.\n" : ""
        let raw = prefix + "echo " + letter + "# ;: " + letter + "; printf harmless"
        let display = OperatorDecisionText(raw)
        let escapedLetter = String(format: "\\u{%04X}", value)
        #expect(display.escaped)
        #expect(display.text == prefix + "echo " + escapedLetter + "# ;: " + escapedLetter + "; printf harmless")
        #expect(display.text.unicodeScalars.allSatisfy { $0.value == 0x0A || (0x20...0x7E).contains($0.value) })
    }
    @Test(arguments: ["./inspect --name café", "Three retries.\nThen stop.", "A literal \\u{202E} stays literal.", "日本語 😀"])
    func ordinaryTextKeepsItsReadableSpelling(raw: String) {
        let display = OperatorDecisionText(raw)
        #expect(!display.escaped && display.text.utf8.elementsEqual(raw.utf8))
    }

    @Test func codeFieldsExposeEveryNonASCIICharacterWithoutChangingReadableProse() {
        let raw = "./inspect --name café"
        let code = OperatorDecisionText(raw, code: true)
        #expect(code.escaped && code.text == "./inspect --name caf\\u{00E9}")
        #expect(!OperatorDecisionText(raw).escaped)
        #expect(OperatorDecisionText("./inspect --name literal\\ label", code: true).text == "./inspect --name literal\\ label")
    }

    @Test(arguments: [0x00, 0x09, 0x0D, 0x7F, 0x85, 0xA0, 0x034F, 0x061C, 0x200B, 0x200D, 0x2028, 0x202E, 0x2066, 0x2069, 0xFE0F, 0xE0061])
    func hiddenAndControlScalarsBecomeVisibleLosslessEscapes(value: UInt32) throws {
        let scalar = try #require(Unicode.Scalar(value))
        let raw = "café \\u{202E}\nA" + String(scalar) + "B"
        let display = OperatorDecisionText(raw)
        #expect(display.escaped)
        #expect(display.text == "caf\\u{00E9} \\\\u{202E}\nA" + String(format: "\\u{%04X}", value) + "B")
        #expect(display.text.unicodeScalars.allSatisfy { $0.value == 0x0A || (0x20...0x7E).contains($0.value) })
    }

    @Test func aHiddenScalarAndItsLiteralSpellingHaveDifferentPresentations() {
        let hidden = OperatorDecisionText("A\u{202E}B"), literal = OperatorDecisionText("A\\u{202E}B")
        #expect(hidden.escaped && !literal.escaped)
        // An escaped field also containing that literal must double the literal backslash.
        #expect(OperatorDecisionText("A\\u{202E}B\u{200B}").text == "A\\\\u{202E}B\\u{200B}")
    }
}
