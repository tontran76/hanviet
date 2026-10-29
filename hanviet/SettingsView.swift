//
//  SettingsView.swift
//  hanviet
//
//  Layer 1 (UI) — the settings sheet behind the header's gear button. Three
//  fixed-size sections, so appending one later never reshuffles the screen:
//
//    * Diagnostics — the per-stage latency the header chip used to show,
//      kept here so removing the chip did not lose the numbers.
//    * About — what is bundled (dictionary, characters, stroke order, model),
//      the version, and the one caveat worth repeating: the Vietnamese glosses
//      are machine-translated.
//    * Licenses — a link to `LicensesView`, the third-party components and
//      their license texts.
//
//  History is deliberately *not* here any more: it is an input aid, so it moved
//  to its own sheet behind the clock icon inside the text box (`HistorySheet`).
//
//  There is no "default script" setting: one recognition model reads both
//  scripts, and each lookup's script is derived from its text
//  (`ScriptDetector.derivedScript`), so there is nothing left to choose.
//

import SwiftUI

struct SettingsView: View {
    /// Last recognition's per-stage latency, for the Diagnostics section.
    var latencyMs: Double?
    var preprocessMs: Double?
    var inferenceMs: Double?

    #if DEBUG
    /// DEBUG only: `-HCCRSettingsTest licenses` pushes the Licenses screen on
    /// appearance, so a scripted screenshot can capture it without a tap. Read
    /// from the launch arguments here rather than passed in, so the release
    /// build has no extra parameter and ContentView needs no extra state.
    var opensLicenses = ProcessInfo.processInfo.arguments
        .contains("-HCCRSettingsTest")
        && ProcessInfo.processInfo.arguments.contains("licenses")
    #endif

    @Environment(\.dismiss) private var dismiss
    /// Drives the Licenses push (a link, or the DEBUG flag above).
    @State private var showLicenses = false

    var body: some View {
        NavigationStack {
            Form {
                diagnosticsSection
                aboutSection
                licensesSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showLicenses) {
                LicensesView()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "xmark.circle")
                    }
                    .accessibilityLabel("Close settings")
                }
            }
            .onAppear {
                #if DEBUG
                // The push needs the stack to have laid out its destinations
                // first, so it is deferred by a beat rather than set inline.
                NSLog("[HCCR-SETTINGS] appear opensLicenses=%@",
                      opensLicenses ? "yes" : "no")
                if opensLicenses {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(500))
                        showLicenses = true
                        NSLog("[HCCR-SETTINGS] pushed licenses=%@",
                              showLicenses ? "yes" : "no")
                    }
                }
                #endif
            }
        }
    }

    // MARK: - Sections

    private var diagnosticsSection: some View {
        Section("Diagnostics") {
            LabeledContent("Last recognition") {
                Text(latencyMs.map { String(format: "%.2f ms", $0) } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("Preprocess") {
                Text(preprocessMs.map { String(format: "%.2f ms", $0) } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("NCNN") {
                Text(inferenceMs.map { String(format: "%.2f ms", $0) } ?? "—")
                    .monospacedDigit()
            }
        }
    }

    /// What is in the app, without opening anything. The counts are the bundled
    /// databases' row counts (`dictionary.db` 122,596 entries,
    /// `character_data.db` 14,665 characters, `stroke_data.db` 9,510) and the
    /// model's output classes (`charset.json`, 9,574) — the same figures
    /// `docs/BUILD.md` pins, so they move together.
    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            LabeledContent("Dictionary", value: "122,596 entries")
            LabeledContent("Characters", value: "14,665 · parts, radicals")
            LabeledContent("Strokes", value: "9,510 · animated order")
            LabeledContent("Model", value: "9,574 classes · INT8")
            Text("Vietnamese glosses come from CVDICT, a machine-translated "
                 + "dictionary derived from CC-CEDICT. Some translations may "
                 + "be inaccurate.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("About")
        } footer: {
            Text("Everything — dictionary, stroke data, character structure "
                 + "and the handwriting model — is bundled. Nothing is "
                 + "downloaded.")
        }
    }

    private var licensesSection: some View {
        Section("Licenses") {
            Button {
                showLicenses = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Licenses and attribution")
                            .foregroundStyle(.primary)
                        Text("CVDICT, Unihan, stroke data, ncnn and more")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Third-party components and their licenses")
        }
    }

    /// "1.0 (1)" — marketing version and build from the generated Info.plist.
    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (short?, build?) where short != build: return "\(short) (\(build))"
        case let (short?, _): return short
        case let (nil, build?): return build
        case (nil, nil): return "—"
        }
    }
}
