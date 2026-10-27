//
//  script_detector_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift and
//  hanviet/ScriptDetector.swift unchanged and verifies the simplified /
//  traditional classification that derives each lookup's script (and the
//  Look up gate it feeds). Run with: scripts/script_detector_test.sh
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
        print("3) Mixed scripts: valid, but decisive for nothing")
        // ---------------------------------------------------------------
        // One model reads both scripts, so a mixed input is a normal thing to
        // look up — each box on the results screen then follows its own text.
        expect(ScriptDetector.classify("学發") == .mixed,
               "学發 -> mixed (valid)")
        expect(ScriptDetector.classify("學習国") == .mixed,
               "學習国 -> mixed (valid)")
        expect(InputScript.mixed.script == nil,
               "mixed names no single script")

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
        expect(InputScript.traditional.script == .traditional,
               "traditional.script == .traditional")
        expect(InputScript.ambiguous.script == nil,
               "ambiguous.script == nil")
        expect(InputScript.empty.isInvalid == false,
               "empty is not marked invalid (button disabled by emptiness)")
        expect(InputScript.invalid(.nonChinese).isInvalid
               && InputScript.invalid(.nonChinese).problem == .nonChinese,
               "invalid(.nonChinese) exposes its problem")

        // The Look up gate (`isLookupable`) and the derived target
        // (`derivedScript`), the two rules RecognitionModel draws from the
        // classification.
        expect(InputScript.ambiguous.isLookupable,
               "ambiguous is lookupable (valid in both scripts)")
        expect(InputScript.mixed.isLookupable,
               "mixed is lookupable (one model reads both)")
        expect(InputScript.simplified.isLookupable,
               "simplified is lookupable")
        expect(InputScript.traditional.isLookupable,
               "traditional is lookupable")
        expect(InputScript.empty.isLookupable == false,
               "empty is not lookupable")
        expect(InputScript.invalid(.nonChinese).isLookupable == false,
               "non-Chinese is not lookupable")

        // ---------------------------------------------------------------
        print("9) derivedScript: decisive text wins, else the sticky fallback")
        // ---------------------------------------------------------------
        expect(ScriptDetector.derivedScript(for: "学习", fallback: .traditional)
               == .simplified,
               "decisive text overrides the fallback")
        expect(ScriptDetector.derivedScript(for: "你好", fallback: .traditional)
               == .traditional,
               "neutral text keeps the fallback")
        expect(ScriptDetector.derivedScript(for: "学發", fallback: .simplified)
               == .simplified,
               "mixed text keeps the fallback")
        expect(ScriptDetector.derivedScript(for: "", fallback: .traditional)
               == .traditional,
               "empty keeps the fallback")
        expect(ScriptDetector.derivedScript(for: "中", fallback: .simplified)
               == .simplified,
               "中 is neutral, so the fallback decides")

        // ---------------------------------------------------------------
        print("10) Characters CFStringTransform reads as traditional-only")
        // ---------------------------------------------------------------
        // Not a rule the app enforces anymore (there is no mode to fight
        // over), but pinned so a future Unicode shift is caught here: these
        // four classify traditional, which is what makes them the tricky
        // cases for the derived script (a simplified-session user who draws
        // 乾 gets a traditional-target box — correct, since that is the
        // character they drew).
        for character in ["乾", "俱", "著", "藉"] {
            expect(ScriptDetector.classify(character) == .traditional,
                   "\(character) reads as traditional")
        }

        if failures > 0 {
            print("SCRIPT DETECTOR TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL SCRIPT DETECTOR TESTS PASSED")
    }
}
