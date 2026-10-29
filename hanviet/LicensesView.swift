//
//  LicensesView.swift
//  hanviet
//
//  Layer 1 (UI) — Settings → Licenses: the third-party data and code this app
//  ships, one row per component, each opening its bundled license text.
//
//  Everything shown here is offline: the texts live in `hanviet/Licenses/` and
//  are copied into the app bundle by the build (no network, no web view). The
//  master list with what each component is used for is ATTRIBUTION.txt; the
//  rows below mirror it, in the same order.
//

import SwiftUI

struct LicensesView: View {
    /// One row: the bundled file, its title, and a one-line "what and why".
    private struct Entry: Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    private static let data: [Entry] = [
        Entry(id: "CVDICT-NOTICE.txt",
              title: "CVDICT — Chinese–Vietnamese dictionary",
              detail: "CC BY-SA 4.0 · headwords, definitions, readings"),
        Entry(id: "CC-BY-SA-4.0.txt",
              title: "Creative Commons BY-SA 4.0",
              detail: "The full license, as CVDICT requires"),
        Entry(id: "hanviet-wordlist-MIT.txt",
              title: "hanviet-pinyin-wordlist",
              detail: "MIT · the Hán-Việt readings"),
        Entry(id: "BCC-WORD-FREQ-ATTRIBUTION.txt",
              title: "BCC word frequency list",
              detail: "Beijing Language and Culture University · candidate ranking"),
        Entry(id: "ARPHICPL.txt",
              title: "hanzi-writer-data (stroke outlines)",
              detail: "Arphic Public License · stroke order, Make Me a Hanzi"),
        Entry(id: "UNICODE-LICENSE.txt",
              title: "Unihan (Unicode Han Database)",
              detail: "Unicode License v3 · radicals, stroke counts, pinyin"),
        Entry(id: "BABELSTONE-IDS.txt",
              title: "BabelStone IDS.TXT",
              detail: "Free use, no attribution required · character parts")
    ]

    private static let code: [Entry] = [
        Entry(id: "hanzi-writer-MIT.txt",
              title: "Hanzi Writer (JavaScript)",
              detail: "MIT · the stroke-order animation"),
        Entry(id: "HANZIWRITERKIT-NOTICE.txt",
              title: "HanziWriterKit (our bridge)",
              detail: "Our own Swift bridge · wraps hanzi-writer (MIT)"),
        Entry(id: "ncnn-LICENSE.txt",
              title: "ncnn",
              detail: "BSD 3-Clause · the neural-network runtime"),
        Entry(id: "openmp-LLVM-LICENSE.txt",
              title: "libomp (OpenMP runtime)",
              detail: "Apache 2.0 with LLVM exceptions"),
        Entry(id: "handwritten-APACHE-2.0.txt",
              title: "Handwritten (HCCR engine)",
              detail: "Apache 2.0 · preprocessing and ncnn runner")
    ]

    var body: some View {
        List {
            Section {
                Text("This app is fully offline. The dictionary, stroke data, "
                     + "character parts and the recognition model are bundled "
                     + "with the app; nothing is fetched at runtime.")
                    .font(.footnote)
                Text("Vietnamese glosses come from CVDICT, a machine-"
                     + "translated dictionary derived from CC-CEDICT. Some "
                     + "translations may be inaccurate.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            section("Data", entries: Self.data)
            section("Code", entries: Self.code)

            Section {
                NavigationLink("Full attribution list") {
                    LicenseText(title: "Attribution",
                                text: Self.load("ATTRIBUTION.txt"))
                }
            } footer: {
                Text("SQLite, NLTokenizer, WKWebView and SwiftUI come from "
                     + "iOS and are not third party.")
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, entries: [Entry]) -> some View {
        Section(title) {
            ForEach(entries) { entry in
                NavigationLink {
                    LicenseText(title: entry.title, text: Self.load(entry.id))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                        Text(entry.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Reads a bundled license file. The build flattens `hanviet/Licenses/`
    /// into the app bundle, but a folder reference keeps the subdirectory, so
    /// both lookups are tried before giving up.
    private static func load(_ file: String) -> String {
        let bundle = Bundle.main
        let url = bundle.url(forResource: file, withExtension: nil,
                             subdirectory: "Licenses")
            ?? bundle.url(forResource: file, withExtension: nil)
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            return "License text unavailable."
        }
        return text
    }
}

/// A bundled license text, monospaced and selectable so it can be copied out.
private struct LicenseText: View {
    let title: String
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
