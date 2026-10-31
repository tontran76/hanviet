//
//  licenses_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Pins the third-party license texts the app ships and the way
//  `LicensesView` loads them:
//
//   1. every `Entry(id:)` in hanviet/LicensesView.swift has a bundled file,
//      and every bundled file is reachable from the screen (no dead rows, no
//      orphan files);
//   2. the texts are real (not empty, not a placeholder);
//   3. when a built .app is passed, `Bundle(path:)` resolves each one the same
//      way the view does — `Licenses` subdirectory first, then flattened — and
//      returns byte-identical text.
//
//      scripts/licenses_test.sh [path/to/hanviet.app]
//

import Foundation

var failures = 0

func check(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok  - \(message)")
    } else {
        print("not ok - \(message)")
        failures += 1
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: licenses_test <repo-root> [app-bundle]")
    exit(2)
}
let root = arguments[1]
let appPath = arguments.count >= 3 ? arguments[2] : ""
let folder = root + "/hanviet/Licenses"
let manager = FileManager.default

// ---------------------------------------------------------------- 1. rows
let view = (try? String(contentsOfFile: root + "/hanviet/LicensesView.swift",
                        encoding: .utf8)) ?? ""
check(!view.isEmpty, "LicensesView.swift found")

var ids: [String] = []
for line in view.split(separator: "\n") {
    guard let start = line.range(of: "Entry(id: \"") else { continue }
    let rest = line[start.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { continue }
    ids.append(String(rest[..<end]))
}
check(ids.count >= 10, "LicensesView lists \(ids.count) license files")
check(Set(ids).count == ids.count, "no duplicate rows")

// The view also links the master attribution list, which is not an Entry.
let referenced = Set(ids + ["ATTRIBUTION.txt"])

for id in ids.sorted() {
    let path = folder + "/" + id
    guard let data = manager.contents(atPath: path) else {
        check(false, "\(id) is bundled")
        continue
    }
    let text = String(decoding: data, as: UTF8.self)
    check(text.count > 200, "\(id) is bundled and not a stub (\(text.count) chars)")
    check(!text.contains("TODO") && !text.contains("License text unavailable"),
          "\(id) has no placeholder text")
}

// ------------------------------------------------------------- 2. orphans
let bundled = (try? manager.contentsOfDirectory(atPath: folder)) ?? []
let orphans = bundled.filter { !referenced.contains($0) }.sorted()
check(orphans.isEmpty,
      orphans.isEmpty ? "every bundled file is reachable from the screen"
                      : "orphan files: \(orphans)")

// ---------------------------------------------------------- 3. app bundle
if appPath.isEmpty {
    print("  ok  - app bundle check skipped (no .app path given)")
} else if let bundle = Bundle(path: appPath) {
    /// The same lookup `LicensesView.load` performs.
    func load(_ file: String) -> String? {
        let url = bundle.url(forResource: file, withExtension: nil,
                             subdirectory: "Licenses")
            ?? bundle.url(forResource: file, withExtension: nil)
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    for id in (ids + ["ATTRIBUTION.txt"]).sorted() {
        let onDisk = (try? String(contentsOfFile: folder + "/" + id,
                                  encoding: .utf8)) ?? ""
        let loaded = load(id)
        check(loaded == onDisk,
              loaded == nil
                ? "\(id) loads from the app bundle"
                : "\(id) loads from the app bundle unchanged "
                  + "(a mismatch can also mean the app predates the edit — "
                  + "rebuild it)")
    }
} else {
    check(false, "app bundle at \(appPath) could not be opened")
}

print(failures == 0 ? "ALL LICENSE TESTS PASSED"
                    : "LICENSE TESTS FAILED: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
