//
//  InputCandidatesSheet.swift
//  hanviet
//
//  Layer 1 — the sheet Look up opens for romanised input (pinyin or Hán-Việt).
//
//  A bare reading is a *set* of possible headwords, never one answer: the
//  shipped dictionary has 194 single characters behind "yi", 101 behind "shi",
//  26 behind Hán-Việt "ma". So typing a reading produces this picker instead of
//  a dictionary screen, and what is picked there becomes ordinary Chinese input:
//  the sheet closes, the spelling lands in the text box and the normal lookup
//  runs (see RecognitionModel.lookupCandidates).
//
//  Sections group the two romanisations — a syllable like "ma" is valid in both,
//  and guessing which was meant would be wrong half the time. Exact key hits
//  come first within each section (DictionaryDatabase.candidates orders them),
//  so typing "xuexi" opens on 学习 rather than on 学习班.
//

import SwiftUI

struct InputCandidatesSheet: View {
    let request: InputCandidateRequest
    /// The script the results screen will render in — decides which spelling a
    /// row leads with (and which one lands in the text box).
    let target: ChineseScript
    /// The row that was tapped. The presenter closes the sheet and looks the
    /// candidate up.
    var onSelect: (InputCandidate) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if request.isEmpty {
                    emptyState
                } else {
                    candidateList
                }
            }
            .navigationTitle(request.query)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Close candidates")
                }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - Content

    private var candidateList: some View {
        List {
            ForEach(request.sections, id: \.kind) { section in
                Section(section.kind.label) {
                    ForEach(section.candidates) { candidate in
                        Button {
                            onSelect(candidate)
                        } label: {
                            CandidateRow(candidate: candidate, target: target)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No matches", systemImage: "character.cursor.ibeam")
        } description: {
            Text("Nothing in the dictionary starts with “\(request.query)”, "
                 + "in pinyin or in Hán-Việt.")
        }
    }
}

/// One candidate: the spelling in the session's script, its readings and the
/// start of its definition, with the other script's spelling dimmed beside it.
private struct CandidateRow: View {
    let candidate: InputCandidate
    let target: ChineseScript

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(candidate.spelling(in: target))
                .font(.system(size: 30))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: 72, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.readings)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text(candidate.definition)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)

            Text(candidate.spelling(in: target == .traditional ? .simplified
                                                               : .traditional))
                .font(.system(size: 17))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(candidate, target: target))
    }

    /// "学习, xué xí, học tập, learn, study" — the same order the row reads in.
    private static func label(_ candidate: InputCandidate,
                              target: ChineseScript) -> String {
        var values = [candidate.spelling(in: target)]
        if !candidate.readings.isEmpty { values.append(candidate.readings) }
        if !candidate.definition.isEmpty { values.append(candidate.definition) }
        return values.joined(separator: ", ")
    }
}
