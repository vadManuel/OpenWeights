import Foundation
import Testing
@testable import OpenWeightsKit

struct NumberEntryTests {
    let us = NumberEntry(locale: Locale(identifier: "en_US"))

    /// Typing 1.23 one key at a time keeps the dot and ends at 1.23 (#1).
    @Test func typingADecimalKeepsThePoint() {
        var text = ""
        var value: Double?
        for key in ["1", ".", "2", "3"] {
            text = us.sanitize(text + key)
            value = us.parse(text)
        }
        #expect(text == "1.23")
        #expect(value == 1.23)
        #expect(us.parse("1.") == 1)
        #expect(us.sanitize(".") == ".") // no 0 put in front while typing: it moves the cursor
        #expect(us.parse(".") == nil)
        #expect(us.parse(".36") == 0.36)
        #expect(us.parse("0.08") == 0.08)
        #expect(us.sanitize("2.5.") == "2.5")
        #expect(us.parse("") == nil)
    }

    @Test func formatsWithoutTrailingZerosAndHonoursTheLocale() {
        #expect(us.format(1.23) == "1.23")
        #expect(us.format(2.5) == "2.5")
        #expect(us.format(80) == "80")
        #expect(us.format(nil) == "")
        let de = NumberEntry(locale: Locale(identifier: "de_DE"))
        #expect(de.sanitize("1.2") == "1,2")
        #expect(de.parse("1,23") == 1.23)
        #expect(de.format(1.5) == "1,5")
        let whole = NumberEntry(decimals: false, locale: Locale(identifier: "en_US"))
        #expect(whole.sanitize("8.5") == "85")
        #expect(whole.format(12) == "12")
    }
}
