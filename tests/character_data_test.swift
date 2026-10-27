//
//  character_data_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/CharacterDataStore.swift unchanged and
//  verifies the bundled character-structure database through the same API the
//  lookup screen uses: radical + readings + stroke counts, the part list and
//  its readings, the atomic/incomplete flags, and the guarantee that no
//  component cell can leak positional information or an empty glyph.
//  Run with: scripts/character_data_test.sh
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

private func glyphs(_ parts: [CharacterPart]) -> String {
    parts.map(\.glyph).joined()
}

@main
struct CharacterDataTest {
    static func main() {
        // Positional arg [0]: the bundled character_data.db.
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let path = arguments.first, !path.isEmpty else {
            print("not ok - no character_data.db path given")
            exit(1)
        }
        let store = CharacterDataStore(path: path)

        // ---------------------------------------------------------------
        print("1) 好: radical 女 with both readings, 女 + 子 with theirs")
        // ---------------------------------------------------------------
        if let hao = store.structure(for: "好") {
            expect(hao.radicalNumber == 38, "radical number 38 (got \(hao.radicalNumber))")
            expect(hao.radical == "女", "radical as written 女 (got \(hao.radical))")
            expect(hao.radicalPinyin == "nǚ", "radical pinyin nǚ (got \(hao.radicalPinyin))")
            expect(hao.radicalHanviet == "nữ", "radical Hán-Việt nữ (got \(hao.radicalHanviet))")
            expect(hao.extraStrokes == 3 && hao.totalStrokes == 6,
                   "3 + 3 = 6 strokes (got \(hao.extraStrokes) / \(hao.totalStrokes))")
            expect(glyphs(hao.parts) == "女子",
                   "parts are 女子 in order (got \(glyphs(hao.parts)))")
            expect(hao.parts.map(\.pinyin) == ["nǚ", "zǐ"],
                   "part pinyin nǚ / zǐ (got \(hao.parts.map(\.pinyin)))")
            expect(hao.parts.map(\.hanviet) == ["nữ", "tử"],
                   "part Hán-Việt nữ / tử (got \(hao.parts.map(\.hanviet)))")
            expect(!hao.isAtomic && !hao.isIncomplete, "neither atomic nor incomplete")
        } else {
            expect(false, "好 missing from the database")
        }

        // ---------------------------------------------------------------
        print("2) 想 keeps compound parts (相 + 心), not a full flattening")
        // ---------------------------------------------------------------
        if let xiang = store.structure(for: "想") {
            expect(glyphs(xiang.parts) == "相心", "parts 相心 (got \(glyphs(xiang.parts)))")
            expect(xiang.parts.map(\.hanviet) == ["tương", "tâm"],
                   "part Hán-Việt tương / tâm (got \(xiang.parts.map(\.hanviet)))")
            expect(xiang.radical == "心" && xiang.radicalNumber == 61,
                   "radical 心 / 61 (got \(xiang.radical) / \(xiang.radicalNumber))")
        } else {
            expect(false, "想 missing from the database")
        }

        // ---------------------------------------------------------------
        print("3) 说: the radical is the abbreviated 讠, not the canonical 言")
        // ---------------------------------------------------------------
        if let shuo = store.structure(for: "说") {
            expect(shuo.radical == "讠", "radical 讠 (got \(shuo.radical))")
            expect(shuo.radicalNumber == 149, "radical number 149 (got \(shuo.radicalNumber))")
            expect(shuo.radicalPinyin == "yán", "radical pinyin yán (got \(shuo.radicalPinyin))")
            expect(glyphs(shuo.parts) == "讠兑", "parts 讠兑 (got \(glyphs(shuo.parts)))")
        } else {
            expect(false, "说 missing from the database")
        }

        // ---------------------------------------------------------------
        print("3b) 马 names itself as its radical — never the traditional 馬")
        // ---------------------------------------------------------------
        // Unihan marks a simplified/abbreviated radical form with an
        // apostrophe in kRSUnicode (马 is 187'.0), which is what keeps the
        // radical in the script the character is written in. The traditional
        // twin keeps its own form.
        if let ma = store.structure(for: "马") {
            expect(ma.radical == "马", "马's radical is 马 (got \(ma.radical))")
            expect(ma.radicalNumber == 187, "radical number 187 (got \(ma.radicalNumber))")
            expect(ma.radicalPinyin == "mǎ", "radical pinyin mǎ (got \(ma.radicalPinyin))")
            expect(ma.radicalHanviet == "mã", "radical Hán-Việt mã (got \(ma.radicalHanviet))")
        } else {
            expect(false, "马 missing from the database")
        }
        if let ma = store.structure(for: "馬") {
            expect(ma.radical == "馬", "馬's radical is 馬 (got \(ma.radical))")
        } else {
            expect(false, "馬 missing from the database")
        }
        for (character, radical) in [("贝", "贝"), ("车", "车"), ("门", "门"),
                                     ("页", "页"), ("鱼", "鱼"), ("鸟", "鸟")] {
            expect(store.structure(for: character)?.radical == radical,
                   "\(character)'s radical is \(radical) (got \(store.structure(for: character)?.radical ?? "-"))")
        }
        // A character that merely shares its radical's stroke count is not the
        // radical itself: 刁 (18.0) has no apostrophe, so it shows 刀.
        expect(store.structure(for: "刁")?.radical == "刀",
               "刁 falls back to 刀 (got \(store.structure(for: "刁")?.radical ?? "-"))")

        // ---------------------------------------------------------------
        print("4) 学 is normalized (𰃮 → 龸), so nothing undrawable leaks out")
        // ---------------------------------------------------------------
        if let xue = store.structure(for: "学") {
            expect(glyphs(xue.parts) == "龸子", "parts 龸子 (got \(glyphs(xue.parts)))")
            expect(xue.parts.first?.pinyin.isEmpty == true,
                   "龸 carries no pinyin (got '\(xue.parts.first?.pinyin ?? "?")')")
            expect(!xue.isIncomplete, "complete decomposition")
        } else {
            expect(false, "学 missing from the database")
        }

        // ---------------------------------------------------------------
        print("5) 學 loses its undrawable top part and says so")
        // ---------------------------------------------------------------
        if let xué = store.structure(for: "學") {
            expect(glyphs(xué.parts) == "子",
                   "only 子 is drawable (got \(glyphs(xué.parts)))")
            expect(xué.isIncomplete, "marked incomplete — the UI appends an ellipsis")
        } else {
            expect(false, "學 missing from the database")
        }

        // ---------------------------------------------------------------
        print("6) 一 is atomic; unknown characters have no row at all")
        // ---------------------------------------------------------------
        if let yi = store.structure(for: "一") {
            expect(yi.isAtomic, "一 is a single-unit character")
            expect(yi.parts.isEmpty, "一 has no parts")
            expect(yi.totalStrokes == 1, "一 is one stroke (got \(yi.totalStrokes))")
        } else {
            expect(false, "一 missing from the database")
        }
        expect(store.structure(for: "A") == nil, "a latin character has no row")
        expect(store.structure(for: "😀") == nil, "an emoji has no row")
        expect(store.structure(for: "") == nil, "the empty string has no row")

        // ---------------------------------------------------------------
        print("7) No cell can smuggle positions or an empty glyph")
        // ---------------------------------------------------------------
        let operators = Set("⿰⿱⿲⿳⿴⿵⿶⿷⿸⿹⿺⿻⿼⿽⿾⿿㇯")
        var badGlyph: String?
        var badPart: String?
        for character in ["好", "想", "说", "学", "愛", "鬱", "典", "書", "赢", "中"] {
            guard let structure = store.structure(for: character) else { continue }
            for part in structure.parts {
                if part.glyph.count != 1 {
                    badGlyph = "\(character): '\(part.glyph)'"
                }
                if part.glyph.contains(where: operators.contains) {
                    badPart = "\(character): '\(part.glyph)'"
                }
            }
        }
        expect(badGlyph == nil, "every part is exactly one glyph (\(badGlyph ?? "ok"))")
        expect(badPart == nil, "no part is an IDS operator (\(badPart ?? "ok"))")

        if failures > 0 {
            print("CHARACTER DATA TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL CHARACTER DATA TESTS PASSED")
    }
}
