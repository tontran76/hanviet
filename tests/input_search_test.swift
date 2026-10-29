//
//  input_search_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/InputSearch.swift and
//  hanviet/DictionaryDatabase.swift unchanged and pins the romanised-input
//  search: the key normalisation shared with scripts/gen_sqlite.py, and the
//  real queries the candidate sheet makes against the bundled dictionary.db
//  (exact-before-prefix ordering, corpus-frequency ranking, deduplication,
//  tone handling, Hán-Việt with its đ).
//  Run with: scripts/input_search_test.sh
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
struct InputSearchTest {
    static func main() {
        // Positional arg [0]: the bundled dictionary.db.
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let path = arguments.first, !path.isEmpty else {
            print("not ok - no dictionary.db path given")
            exit(1)
        }

        // ---------------------------------------------------------------
        print("1) Key normalisation (the build applies the same rule)")
        // ---------------------------------------------------------------
        func key(_ text: String, _ kind: InputKind) -> String {
            InputSearch.key(for: text, kind: kind)
        }
        expect(key("xuexi", .pinyin) == "xuexi", "xuexi -> xuexi")
        expect(key("Xué Xí", .pinyin) == "xuexi",
               "Xué Xí -> xuexi (case + marks folded)")
        expect(key("xue2 xi2", .pinyin) == "xuexi",
               "xue2 xi2 -> xuexi (tone digits dropped)")
        expect(key("nv3", .pinyin) == "nu", "nv3 -> nu (v is ü)")
        expect(key("nu:3", .pinyin) == "nu", "nu:3 -> nu (u: is ü)")
        expect(key("Xi'an", .pinyin) == "xian",
               "Xi'an -> xian (apostrophe dropped)")
        expect(key("học tập", .hanviet) == "hoctap", "học tập -> hoctap")
        expect(key("việt", .hanviet) == "viet",
               "việt -> viet (Hán-Việt keeps its v)")
        expect(key("đạo", .hanviet) == "dao", "đạo -> dao (đ folds to d)")
        expect(key("Hán-Việt", .hanviet) == "hanviet",
               "Hán-Việt -> hanviet (hyphen dropped)")
        expect(key("  ", .pinyin).isEmpty, "separators only -> empty key")
        expect(!InputSearch.isSearchable("y", kind: .pinyin),
               "one letter is not searched")
        expect(InputSearch.isSearchable("yi", kind: .pinyin),
               "two letters are searched")

        // ---------------------------------------------------------------
        print("2) Real dictionary queries (dictionary.db)")
        // ---------------------------------------------------------------
        let database = DictionaryDatabase(path: path)

        let xuexi = database.candidates(matching: "xuexi", kind: .pinyin)
        expect(xuexi.first?.simplified == "学习",
               "xuexi -> 学习 first (got \(xuexi.first?.simplified ?? "-"))")
        expect(xuexi.first?.pinyin == "xué xí",
               "the row keeps its display pinyin (got \(xuexi.first?.pinyin ?? "-"))")
        expect(xuexi.first?.hanviet.joined(separator: " ") == "học tập",
               "the row keeps its Hán-Việt reading")
        expect(xuexi.first?.readings == "xué xí · học tập",
               "readings format xué xí · học tập (got \(xuexi.first?.readings ?? "-"))")
        expect(xuexi.first?.spelling(in: .traditional) == "學習",
               "the traditional spelling is along for the ride")

        let toned = database.candidates(matching: "xué xí", kind: .pinyin)
        let numbered = database.candidates(matching: "xue2xi2", kind: .pinyin)
        expect(toned.first?.id == xuexi.first?.id
               && numbered.first?.id == xuexi.first?.id,
               "xué xí and xue2xi2 resolve to the same headword")

        let xue = database.candidates(matching: "xue", kind: .pinyin)
        expect(xue.contains { $0.simplified == "学" },
               "xue lists 学 among its candidates")

        let ma = database.candidates(matching: "ma", kind: .pinyin)
        expect(ma.first?.simplified == "吗",
               "ma -> 吗 first, the most frequent exact match (got \(ma.first?.simplified ?? "-"))")

        let yi = database.candidates(matching: "yi", kind: .pinyin)
        expect(yi.first?.simplified == "一",
               "yi -> 一 first (frequency beats dictionary order)")

        let hocTap = database.candidates(matching: "hoc tap", kind: .hanviet)
        expect(hocTap.first?.simplified == "学习",
               "hoc tap -> 学习 first (got \(hocTap.first?.simplified ?? "-"))")

        let trung = database.candidates(matching: "trung", kind: .hanviet)
        expect(trung.first?.simplified == "中",
               "trung -> 中 first (got \(trung.first?.simplified ?? "-"))")

        let viet = database.candidates(matching: "việt", kind: .hanviet)
        expect(viet.first?.simplified == "越",
               "việt -> 越 first (got \(viet.first?.simplified ?? "-"))")

        let dao = database.candidates(matching: "dao", kind: .hanviet)
        expect(dao.contains { $0.simplified == "道" },
               "dao finds 道 (đ folded to d)")

        // An unmarked Hán-Việt syllable is the level (ngang) tone, so the
        // readings spelled exactly so lead — not the most frequent other tone.
        let phong = database.candidates(matching: "phong", kind: .hanviet)
        let phongTop = phong.prefix(2).map(\.simplified)
        expect(phongTop == ["风", "封"],
               "phong -> 风, 封 first, the ngang-tone readings (got \(phongTop))")
        let phongOther = phong.firstIndex { $0.simplified == "放" }
        expect(phongOther.map { $0 > 1 } ?? true,
               "phong puts 放 (phóng, the wrong tone) below them, not on top")
        expect(phong.contains { $0.hanviet.joined().lowercased() == "phóng" },
               "phong still lists the other tones, just lower")

        // ---------------------------------------------------------------
        print("3) Shape of a candidate list")
        // ---------------------------------------------------------------
        expect(database.candidates(matching: "zzzz", kind: .pinyin).isEmpty,
               "a nonsense query has no candidates")
        expect(database.candidates(matching: "zzzz", kind: .hanviet).isEmpty,
               "nor any Hán-Việt candidates")
        expect(database.candidates(matching: "x", kind: .pinyin).isEmpty,
               "a one-letter query is not searched")
        expect(ma.count <= 40, "the list is capped (got \(ma.count))")
        expect(Set(ma.map(\.simplified)).count == ma.count,
               "no spelling is offered twice")
        expect(ma.allSatisfy { $0.simplified.count <= 8 },
               "candidates fit the 8-character input cap")
        expect(ma.allSatisfy { $0.kind == .pinyin },
               "candidates carry the kind that matched")

        // ---------------------------------------------------------------
        print("4) The request groups only the kinds that matched")
        // ---------------------------------------------------------------
        let request = InputCandidateRequest(query: "xuexi",
                                           pinyin: xuexi,
                                           hanviet: [])
        expect(request.sections.count == 1
               && request.sections.first?.kind == .pinyin,
               "an empty section is not listed")
        expect(!request.isEmpty, "the request is not empty")

        // ---------------------------------------------------------------
        print("5) Which romanisation the marks point at")
        // ---------------------------------------------------------------
        func romanization(_ text: String) -> String {
            InputSearch.romanization(for: text).label
        }
        expect(romanization("hải") == "hanviet",
               "hải -> Hán-Việt only (hook-above is not a pinyin mark)")
        expect(romanization("học") == "hanviet", "học -> Hán-Việt only (dot below)")
        expect(romanization("đạo") == "hanviet", "đạo -> Hán-Việt only (đ)")
        expect(romanization("việt") == "hanviet", "việt -> Hán-Việt only (ệ)")
        expect(romanization("hǎo") == "pinyin", "hǎo -> pinyin only (caron)")
        expect(romanization("nǚ") == "pinyin", "nǚ -> pinyin only (diaeresis)")
        expect(romanization("xuexi") == "both", "unmarked xuexi -> both")
        expect(romanization("hoc tap") == "both", "unmarked hoc tap -> both")
        expect(romanization("xué") == "both",
               "xué -> both (the acute is shared by the two systems)")
        expect(romanization("hải nǚ") == "both",
               "marks from both systems -> both, nothing is dropped")
        expect(romanization("guan4li4") == "pinyin",
               "tone digits -> pinyin (Vietnamese has no digit tones)")

        // ---------------------------------------------------------------
        print("6) Toned queries keep their tones; untoned ones list variants")
        // ---------------------------------------------------------------
        expect(InputSearch.isAccented("hải") && !InputSearch.isAccented("hai"),
               "isAccented only fires when a mark is typed")
        expect(InputSearch.isToned("guan4li4", kind: .pinyin),
               "tone digits count as tones for pinyin")
        expect(InputSearch.isToned("hải", kind: .hanviet),
               "Vietnamese marks count as tones for Hán-Việt")
        expect(!InputSearch.isToned("hai", kind: .hanviet)
               && !InputSearch.isToned("guanli", kind: .pinyin),
               "an unmarked query is not toned")
        expect(InputSearch.tonedKey(for: "học tập", kind: .hanviet) == "họctập",
               "tonedKey strips separators but keeps marks")
        expect(InputSearch.tonedKey(for: "Hải", kind: .hanviet) == "hải",
               "tonedKey folds case")
        expect(InputSearch.numberedToDiacritics("guan4li4") == "guànlì",
               "guan4li4 -> guànlì (got \(InputSearch.numberedToDiacritics("guan4li4")))")
        expect(InputSearch.numberedToDiacritics("xue2xi2") == "xuéxí",
               "xue2xi2 -> xuéxí")
        expect(InputSearch.numberedToDiacritics("hao3") == "hǎo", "hao3 -> hǎo")
        expect(InputSearch.numberedToDiacritics("gui3") == "guǐ",
               "gui3 -> guǐ (ui marks the i)")
        expect(InputSearch.numberedToDiacritics("liu2") == "liú",
               "liu2 -> liú (iu marks the u)")
        expect(InputSearch.numberedToDiacritics("lv4") == "lǜ", "lv4 -> lǜ")
        expect(InputSearch.numberedToDiacritics("nu:3") == "nǚ", "nu:3 -> nǚ")
        expect(InputSearch.numberedToDiacritics("ma5") == "ma",
               "ma5 -> ma (neutral tone leaves no mark)")

        func folded(_ reading: String) -> String {
            reading.replacingOccurrences(of: " ", with: "").lowercased()
        }
        let haiToned = database.candidates(matching: "hải", kind: .hanviet)
        expect(haiToned.first?.simplified == "海",
               "hải -> 海 first (got \(haiToned.first?.simplified ?? "-"))")
        expect(haiToned.allSatisfy {
            $0.hanviet.joined().lowercased().hasPrefix("hải")
        }, "every hải result reads hải… (no hài/hại)")
        expect(!haiToned.isEmpty, "hải finds Vietnamese readings")

        let haiPlain = database.candidates(matching: "hai", kind: .hanviet)
        expect(haiPlain.contains {
            let reading = $0.hanviet.joined().lowercased()
            return reading.hasPrefix("hài") || reading.hasPrefix("hại")
        }, "unmarked hai still lists the other tones (hài, hại)")

        let haoToned = database.candidates(matching: "hǎo", kind: .pinyin)
        expect(haoToned.first?.simplified == "好",
               "hǎo -> 好 first (got \(haoToned.first?.simplified ?? "-"))")
        expect(haoToned.allSatisfy { folded($0.pinyin).hasPrefix("hǎo") },
               "every hǎo result reads hǎo… (no hào/hāo)")
        let haoPlain = database.candidates(matching: "hao", kind: .pinyin)
        expect(haoPlain.contains { folded($0.pinyin).hasPrefix("hào") },
               "unmarked hao still lists hào")

        // The reported case: numbered pinyin is toned pinyin, so guan4li4
        // (guàn lì) must open on 惯例 — not on 管理 (guǎn lǐ), whose tones differ.
        let guanli = database.candidates(matching: "guan4li4", kind: .pinyin)
        expect(guanli.first?.simplified == "惯例",
               "guan4li4 -> 惯例 first (got \(guanli.first?.simplified ?? "-"))")
        expect(guanli.allSatisfy { folded($0.pinyin).hasPrefix("guànlì") },
               "only guànlì readings — 管理's guǎnlǐ is not one")
        let guanliPlain = database.candidates(matching: "guanli", kind: .pinyin)
        expect(guanliPlain.first?.simplified == "管理",
               "unmarked guanli still opens on 管理 (frequency)")

        if failures > 0 {
            print("INPUT SEARCH TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL INPUT SEARCH TESTS PASSED")
    }
}
