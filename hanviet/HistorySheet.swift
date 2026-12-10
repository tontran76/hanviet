//
//  HistorySheet.swift
//  hanviet
//
//  Layer 1 (UI) — the lookup history, in its own sheet. It used to live at the
//  bottom of Settings, which put an input aid behind a gear: you reach for a
//  previous lookup while typing, not while changing diagnostics. Now the clock
//  icon inside the text box opens it and Settings is only settings.
//
//  The icon is hidden while the keyboard is up (see `ContentView.textInput`),
//  so the sheet is always opened from a clean, keyboard-free screen and the
//  text box never shows two competing affordances at once.
//
//  Tapping a row restores the lookup exactly as it was recorded: the script it
//  was rendered in, then the text, then the lookup itself (the presenter does
//  that — this view only reports the row).
//

import SwiftUI

struct HistorySheet: View {
    /// Observed rather than owned: `RecognitionModel` records into it, and a
    /// lookup that lands while the sheet is open updates the list in place.
    @ObservedObject var history: LookupHistoryStore

    /// The row that was tapped. The presenter dismisses this sheet, restores
    /// the text and the recorded script and re-runs the lookup.
    var onSelect: (HistoryEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClear = false

    var body: some View {
        NavigationStack {
            Group {
                if history.entries.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Close history")
                }
            }
            .confirmationDialog("Clear the whole history?",
                                isPresented: $confirmingClear,
                                titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { history.clear() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Every saved lookup is forgotten. This cannot be undone.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Sections

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No lookups yet", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("Every dictionary lookup is saved here — tap one to open it "
                 + "again.")
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(history.entries) { entry in
                    Button {
                        dismiss()
                        onSelect(entry)
                    } label: {
                        row(entry)
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("Last \(LookupHistoryStore.limit) lookups, newest first. "
                     + "Tap one to look it up again.")
                    .multilineTextAlignment(.leading)
            }

            Section {
                Button("Clear History", role: .destructive) {
                    confirmingClear = true
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    /// One row: the looked-up text with its readings underneath ("xué xí ·
    /// học tập") on the left, the script and the age on the right. The
    /// readings are what the lookup resolved when it ran (`LookupReadings`),
    /// so a row you no longer remember reading is recognisable at a glance —
    /// and a lookup stored before readings existed simply shows none.
    private func row(_ entry: HistoryEntry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                if !entry.readings.isEmpty {
                    Text(entry.readings)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(entry))
    }

    /// "学习, xué xí · học tập, Simplified, 2 minutes ago" — the readings only
    /// when the entry has them, so the label always matches the row.
    private static func label(_ entry: HistoryEntry) -> String {
        var values = [entry.text]
        if !entry.readings.isEmpty { values.append(entry.readings) }
        values.append(entry.script.label)
        values.append(entry.date.formatted(.relative(presentation: .named)))
        return values.joined(separator: ", ")
    }
}
