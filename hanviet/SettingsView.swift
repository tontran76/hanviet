//
//  SettingsView.swift
//  hanviet
//
//  Layer 1 — settings screen, presented as a sheet from the header's gear
//  button (which took over the space the latency chip used to occupy).
//
//  A Form in a NavigationStack, sectioned so more settings can be appended
//  later without reshuffling the screen:
//    * Diagnostics — the per-stage latency the header chip used to show,
//      kept here so removing the chip does not lose the numbers.
//    * History — last, because it grows with every lookup and would push the
//      fixed-size settings down the screen if it sat on top: the last 50
//      successful dictionary lookups, newest first, each row re-runs its
//      lookup when tapped (the sheet dismisses first, so the results screen
//      lands on top of the main screen). A Clear row empties the store; an
//      empty history shows a placeholder instead.
//
//  There is no "default script" setting anymore: one recognition model reads
//  both scripts, and each lookup's script is derived from its text
//  (`ScriptDetector.derivedScript`), so there is nothing left to choose.
//

import SwiftUI

struct SettingsView: View {
    /// Owned by `RecognitionModel`, observed so rows appear as lookups land.
    @ObservedObject var history: LookupHistoryStore

    /// Runs when a history row is tapped — ContentView restores the text and
    /// the recorded script, dismisses this sheet and re-runs the lookup.
    var onSelect: (HistoryEntry) -> Void

    /// Last recognition's per-stage latency, for the Diagnostics section
    /// (moved here from the header chip).
    var latencyMs: Double?
    var preprocessMs: Double?
    var inferenceMs: Double?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                diagnosticsSection
                // History last: it grows with every lookup, and at the top it
                // would push the fixed-size settings down the screen.
                historySection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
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
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var historySection: some View {
        Section {
            if history.entries.isEmpty {
                Text("No lookups yet")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(history.entries) { entry in
                    Button {
                        dismiss()
                        onSelect(entry)
                    } label: {
                        historyRow(entry)
                    }
                    .buttonStyle(.plain)
                }
                Button("Clear History", role: .destructive) {
                    history.clear()
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        } header: {
            Text("History")
        } footer: {
            Text("Last \(LookupHistoryStore.limit) lookups. Tap one to look it up again.")
                .multilineTextAlignment(.leading)
        }
    }

    private func historyRow(_ entry: HistoryEntry) -> some View {
        HStack {
            Text(entry.text)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.script.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(entry.date.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityLabel("\(entry.text), \(entry.script.label), \(entry.date.formatted(.relative(presentation: .named)))")
    }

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
}
