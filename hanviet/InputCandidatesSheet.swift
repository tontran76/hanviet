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
//  The two romanisations are **separate tabs** rather than one long scroll: a
//  query that matches both ("hai", "ma") would otherwise bury the Hán-Việt list
//  under dozens of pinyin rows, and someone who meant the Vietnamese reading
//  would have to scroll past all of them. When only one romanisation matched —
//  the common case, since the marks usually say which language it is — there is
//  no picker at all, just its label over the list.
//
//  Exact key hits come first within each tab (DictionaryDatabase.candidates
//  orders them), so typing "xuexi" opens on 学习 rather than on 学习班.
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
    /// Which tab is showing when the query matched both romanisations.
    @State private var selected: InputKind

    init(request: InputCandidateRequest,
         target: ChineseScript,
         onSelect: @escaping (InputCandidate) -> Void) {
        self.request = request
        self.target = target
        self.onSelect = onSelect
        _selected = State(initialValue: request.sections.first?.kind ?? .pinyin)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if request.isEmpty {
                    emptyState
                } else {
                    if request.sections.count > 1 {
                        romanisationPicker
                    } else if let only = request.sections.first {
                        // One romanisation only: no tab bar for a single tab,
                        // just its name over the list so the language is clear.
                        Text(only.kind.label)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.top, 10)
                    }
                    candidateList(for: selected)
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

    /// The tab bar: one segment per romanisation that matched, with its hit
    /// count so the choice is informed ("Hán-Việt 26" next to "Pinyin 40").
    private var romanisationPicker: some View {
        Picker("Romanisation", selection: $selected) {
            ForEach(request.sections, id: \.kind) { section in
                Text("\(section.kind.label) \(section.candidates.count)")
                    .tag(section.kind)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func candidateList(for kind: InputKind) -> some View {
        List(candidates(for: kind)) { candidate in
            Button {
                onSelect(candidate)
            } label: {
                CandidateRow(candidate: candidate, target: target)
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
    }

    private func candidates(for kind: InputKind) -> [InputCandidate] {
        switch kind {
        case .pinyin: return request.pinyin
        case .hanviet: return request.hanviet
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No matches", systemImage: "character.cursor.ibeam")
        } description: {
            Text("Nothing in the dictionary starts with “\(request.query)”, "
                 + "in pinyin or in Hán-Việt.")
        }
        .frame(maxHeight: .infinity)
    }
}

/// One candidate, two lines: a header with the simplified spelling on the left
/// and the traditional one on the right — the same size and colour, since the
/// tab already says which script the lookup is in — then the readings and the
/// start of the definition underneath, full width.
private struct CandidateRow: View {
    let candidate: InputCandidate
    let target: ChineseScript

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(candidate.simplified)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                if candidate.traditional != candidate.simplified {
                    Text(candidate.traditional)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .font(.system(size: 17))
            .foregroundStyle(.primary)

            Text(candidate.readings)
                .font(.subheadline)
                .foregroundStyle(.primary)

            Text(candidate.definition)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(candidate, target: target))
    }

    /// "学习, 學習, xué xí, học tập, learn, study" — the same order the row reads.
    private static func label(_ candidate: InputCandidate,
                              target: ChineseScript) -> String {
        var values = [candidate.spelling(in: target)]
        let other = candidate.spelling(in: target == .traditional ? .simplified
                                                                 : .traditional)
        if other != values[0] { values.append(other) }
        if !candidate.readings.isEmpty { values.append(candidate.readings) }
        if !candidate.definition.isEmpty { values.append(candidate.definition) }
        return values.joined(separator: ", ")
    }
}
