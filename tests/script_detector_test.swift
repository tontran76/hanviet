//
//  script_detector_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift and
//  hanviet/ScriptDetector.swift unchanged and verifies the simplified /
//  traditional classification that auto-syncs the Simplified/Traditional
//  switch (and locks it), and that gates the Look up button.
//  Run with: scripts/script_detector_test.sh
//

import Foundation

private var failures = 0

private func expect(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok  - \(message)")
    } else {
        failures += 1
        print("  FAIL- \(message)")
    }
}

@main
struct ScriptDetectorTest {
    static func main() {
        // ---------------------------------------------------------------
        print("1) Decisive inputs")
        // ---------------------------------------------------------------
        expect(ScriptDetector.classify("学习") == .simplified,
               "学习 -> simplified")
        expect(ScriptDetector.classify("學習") == .traditional,
               "學習 -> traditional")
        expect(ScriptDetector.classify("中国") == .simplified,
               "中国 -> simplified (国 is simplified-only)")
        expect(ScriptDetector.classify("中國") == .traditional,
               "中國 -> traditional (國 is traditional-only)")

        // ---------------------------------------------------------------
        print("2) Ambiguous inputs (same in both scripts)")
        // ---------------------------------------------------------------
        expect(ScriptDetector.classify("你好") == .ambiguous,
               "你好 -> ambiguous")
        expect(ScriptDetector.classify("中") == .ambiguous,
               "中 -> ambiguous")
        expect(ScriptDetector.classify("人山") == .ambiguous,
               "人山 -> ambiguous")

        // ---------------------------------------------------------------
        print("3) Invalid: mixed scripts")
        // ---------------------------------------------------------------
        expect(ScriptDetector.classify("学發") == .invalid(.mixed),
               "学發 -> mixed")
        expect(ScriptDetector.classify("學習国") == .invalid(.mixed),
               "學習国 -> mixed")

        // ---------------------------------------------------------------
        print("4) Invalid: non-Chinese tokens")
        // ---------------------------------------------------------------
        expect(ScriptDetector.classify("abc学习") == .invalid(.nonChinese),
               "abc学习 -> non-Chinese")
        expect(ScriptDetector.classify("123") == .invalid(.nonChinese),
               "123 -> non-Chinese")
        expect(ScriptDetector.classify("OK") == .invalid(.nonChinese),
               "OK -> non-Chinese")
        expect(ScriptDetector.classify("🤣") == .invalid(.nonChinese),
               "emoji -> non-Chinese")
        expect(ScriptDetector.classify("$100") == .invalid(.nonChinese),
               "currency symbol -> non-Chinese")

        // ---------------------------------------------------------------
        print("5) Empty and punctuation-only inputs")
        // ---------------------------------------------------------------
        expect(ScriptDetector.classify("") == .empty, "empty -> empty")
        expect(ScriptDetector.classify("   ") == .empty, "whitespace -> empty")
        expect(ScriptDetector.classify("。，、") == .empty,
               "punctuation-only -> empty")

        // ---------------------------------------------------------------
        print("6) Punctuation and whitespace are ignored inside Han text")
        // ---------------------------------------------------------------
        expect(ScriptDetector.classify("学习。") == .simplified,
               "学习。 -> simplified")
        expect(ScriptDetector.classify("學 習") == .traditional,
               "學 習 -> traditional")
        expect(ScriptDetector.classify("你好，世界") == .ambiguous,
               "你好，世界 -> ambiguous (， ignored)")

        // ---------------------------------------------------------------
        print("7) Whole-string conversion helpers")
        // ---------------------------------------------------------------
        expect(ScriptDetector.form(of: "学习", in: .traditional) == "學習",
               "学习 -> 學習")
        expect(ScriptDetector.form(of: "學習", in: .simplified) == "学习",
               "學習 -> 学习")
        expect(ScriptDetector.form(of: "中", in: .traditional) == "中",
               "中 unchanged in traditional")

        // ---------------------------------------------------------------
        print("8) InputScript helpers")
        // ---------------------------------------------------------------
        expect(InputScript.simplified.script == .simplified,
               "simplified.script == .simplified")
        expect(InputScript.ambiguous.script == nil,
               "ambiguous.script == nil")
        expect(InputScript.empty.isInvalid == false,
               "empty is not marked invalid (button disabled by emptiness)")
        expect(InputScript.invalid(.mixed).isInvalid
               && InputScript.invalid(.mixed).problem == .mixed,
               "invalid(.mixed) exposes its problem")

        // The two rules RecognitionModel derives from the classification: the
        // mode lock (`locksMode`) and the Look up gate (`isLookupable`).
        expect(InputScript.empty.locksMode == false,
               "empty box leaves the switch unlocked")
        expect(InputScript.simplified.locksMode,
               "typed text locks the switch")
        expect(InputScript.traditional.locksMode,
               "traditional text locks the switch")
        expect(InputScript.ambiguous.locksMode,
               "ambiguous text locks the switch")
        expect(InputScript.invalid(.mixed).locksMode,
               "mixed text locks the switch")
        expect(InputScript.ambiguous.isLookupable,
               "ambiguous is lookupable (valid in both scripts)")
        expect(InputScript.simplified.isLookupable,
               "simplified is lookupable")
        expect(InputScript.traditional.isLookupable,
               "traditional is lookupable")
        expect(InputScript.empty.isLookupable == false,
               "empty is not lookupable")
        expect(InputScript.invalid(.mixed).isLookupable == false,
               "mixed is not lookupable")
        expect(InputScript.invalid(.nonChinese).isLookupable == false,
               "non-Chinese is not lookupable")

        // ---------------------------------------------------------------
        print("9) Why handwriting must never auto-sync the switch")
        // ---------------------------------------------------------------
        // The simplified model's charset contains four characters that
        // CFStringTransform reads as traditional-only. If a tapped candidate
        // drove the Simplified/Traditional switch, tapping one of these would
        // flip a simplified session to Traditional — whose model cannot read
        // simplified glyph shapes at all — and recognition would look broken.
        // `RecognitionModel.select` therefore refreshes `inputScript` but never
        // touches `script`; only typing/pasting auto-syncs.
        for character in ["乾", "俱", "著", "藉"] {
            expect(ScriptDetector.classify(character) == .traditional,
                   "\(character) reads as traditional (so handwriting must not auto-sync)")
        }

        if failures > 0 {
            print("SCRIPT DETECTOR TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL SCRIPT DETECTOR TESTS PASSED")
    }
}
