import SwiftUI
import QModel
import QDomain
import QDesign

/// The rows of a word's forms sheet (ledger lexeme-counterparts word-forms-screen), decided without UI so swift test
/// proves it: the word itself, then each counterpart, every one labelled Spoken or Written with its romanization.
public struct WordFormsRows: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var label: String
        public var form: String
        public var romanization: String?
    }

    public var rows: [Row]

    public init(term: VocabTerm) {
        var rows = [Row(label: WordFormsRows.ownLabel(term), form: term.surface, romanization: term.romanization)]
        for counterpart in term.counterparts {
            rows.append(Row(label: WordFormsRows.label(counterpart.register), form: counterpart.form, romanization: counterpart.romanization))
        }
        self.rows = rows
    }

    static func label(_ register: String) -> String {
        return register == "spoken" ? "Spoken" : "Written"
    }

    /// The word's own label: its register when it is marked, otherwise the opposite of its counterparts'.
    static func ownLabel(_ term: VocabTerm) -> String {
        if term.register == .spoken { return "Spoken" }
        if term.register == .written { return "Written" }
        let registers = Set(term.counterparts.map { $0.register })
        if registers == ["spoken"] { return "Written" }
        if registers == ["written"] { return "Spoken" }
        return "Word"
    }
}

/// A word's forms in each register (web WordFormsModal, Android WordFormsSheet), laid out like the verb-forms view:
/// the word and its gloss, then a labelled row per form with its romanization above it. Spelling and half-space
/// variants aren't shown.
struct WordFormsView: View {
    let term: VocabTerm
    let courseCode: String?
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var formSize: CGFloat = 18

    var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        let model = WordFormsRows(term: term)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                RomanizedFormView(form: term.surface, romanization: term.romanization, courseCode: courseCode, size: titleSize, weight: .bold, palette: p)
                    .accessibilityAddTraits(.isHeader)
                Text(term.gloss).font(.headline).foregroundColor(Color(argb: p.text))
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                ForEach(Array(model.rows.enumerated()), id: \.offset) { item in
                    GridRow(alignment: .bottom) {
                        Text(item.element.label).font(.subheadline).foregroundColor(Color(argb: p.textMuted))
                        RomanizedFormView(
                            form: item.element.form, romanization: item.element.romanization, courseCode: courseCode,
                            size: formSize, weight: .semibold, palette: p)
                    }
                }
            }
        }
        .frame(maxWidth: vocabColumnWidth, alignment: .leading)
    }
}

/// The word-forms view in its own sheet, with a Done button.
struct WordFormsSheet: View {
    let term: VocabTerm
    let courseCode: String?
    let onDone: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        NavigationStack {
            ScrollView {
                WordFormsView(term: term, courseCode: courseCode)
                    .padding(16)
                    .frame(maxWidth: .infinity)
            }
            .background(Color(argb: p.bg))
            .navigationTitle("Word forms")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }
}

/// The word whose forms sheet is open.
struct WordFormsTarget: Identifiable, Equatable {
    var id: String { term.tag }
    let term: VocabTerm
}
