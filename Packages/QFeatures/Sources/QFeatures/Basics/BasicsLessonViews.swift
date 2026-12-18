import SwiftUI
import QModel
import QDomain
import QDesign
import QData

// One Journey Basics lesson (web BasicsLessonPage, Android BasicsLessonScreen): a few cards, then questions answered with
// a tap. A miss comes back at the end, so there is no failing. Answers are checked here, by option; nothing leaves the
// device but the finish.

struct BasicsLessonActions {
    var onNextCard: () -> Void = {}
    var onPick: (Int) -> Void = { _ in }
    var onContinue: () -> Void = {}
    var onSkip: () -> Void = {}
    var onPlay: (AudioMap?) -> Void = { _ in }
    var onExit: () -> Void = {}
    var onNextLesson: () -> Void = {}
    var onOpenGuide: () -> Void = {}
    var onBackToJourney: () -> Void = {}
}

/// Runs one lesson over the Learn tab. "Next lesson" goes through `onNextLesson`, which shows it in this one's place.
struct BasicsLessonScreen: View {
    @ObservedObject var model: BasicsModel
    let lessonKey: String
    let glossary: Glossary
    let onNextLesson: (String) -> Void
    let onExit: () -> Void
    /// Closes the lesson and the Basics list, back to the Journey: the closing screen's way out.
    let onBackToJourney: () -> Void
    @State private var run: BasicsRun?
    /// Whether completing this lesson finishes Basics, decided when it opens: the completion itself changes the statuses.
    @State private var endsBasics: Bool?
    @State private var result: BasicsResult?
    @State private var showingGuide = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            screen
                #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
                #endif
                .navigationDestination(isPresented: $showingGuide) { guide }
        }
        .onDisappear { model.stopPlaying() }
    }

    @ViewBuilder
    private var guide: some View {
        if case .ready(let content, _) = model.state, let lesson = content.lessons.first(where: { $0.key == lessonKey }) {
            GlossaryPageView(courseCode: content.course.code, glossary: glossary, path: basicsGlossaryPath(lesson.glossaryRef))
        }
    }

    @ViewBuilder
    private var screen: some View {
        switch model.state {
        case .loading:
            ProgressView("Opening the lesson…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            BasicsLessonUnavailable(message: "This course has no Journey Basics.", onExit: onExit)
        case .failed:
            BasicsLessonUnavailable(message: "Couldn't load this lesson.", onExit: onExit)
        case .ready(let content, let statuses):
            if let lesson = content.lessons.first(where: { $0.key == lessonKey }) {
                let next = basicsLessonAfter(lessonKey, in: content.lessons, statuses: statuses)?.key
                let playing = run ?? BasicsRun(lesson: lesson)
                let ends = endsBasics ?? finishesBasics(content.lessons, statuses: statuses, key: lessonKey)
                BasicsLessonContent(
                    run: playing,
                    result: result,
                    skippable: statuses[lessonKey] == nil,
                    hasNext: next != nil,
                    guideTitle: basicsGlossaryPage(glossary, courseCode: content.course.code, ref: lesson.glossaryRef)?.title,
                    actions: BasicsLessonActions(
                        onNextCard: { change(playing) { $0.nextCard() } },
                        onPick: { option in
                            guard playing.picked == nil else { return }
                            let correct = option == playing.question?.answerIndex
                            change(playing) { $0.pick(option) }
                            Task { await model.answered(correct: correct) }
                        },
                        onContinue: { change(playing) { $0.continueOn() } },
                        onSkip: {
                            model.skip(lessonKey)
                            leave(to: next)
                        },
                        onPlay: { model.play($0) },
                        onExit: onExit,
                        onNextLesson: { leave(to: next) },
                        onOpenGuide: { showingGuide = true },
                        onBackToJourney: {
                            model.stopPlaying()
                            onBackToJourney()
                        }),
                    endsBasics: ends)
                    // The first sight of the lesson starts it, so its options keep their order.
                    .onAppear {
                        if run == nil { run = playing }
                        if endsBasics == nil { endsBasics = ends }
                    }
            } else {
                BasicsLessonUnavailable(message: "This lesson doesn't exist.", onExit: onExit)
            }
        }
    }

    private func leave(to next: String?) {
        model.stopPlaying()
        if let next = next { onNextLesson(next) } else { onExit() }
    }

    private func change(_ current: BasicsRun, _ step: (inout BasicsRun) -> Void) {
        var changed = current
        step(&changed)
        run = changed
        guard changed.finished, !current.finished else { return }
        model.stopPlaying()
        Task { result = await model.record(lessonKey, completed: true) }
    }
}

struct BasicsLessonUnavailable: View {
    let message: String
    let onExit: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        VStack(spacing: Spacing.standard.s3) {
            Text(message).font(.system(size: 16, weight: .semibold)).foregroundColor(Color(argb: p.danger))
            PathPopupButton(text: "All lessons", kind: .secondary, palette: p, action: onExit)
        }
        .padding(Spacing.standard.s3)
        .frame(maxWidth: 420, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(Color(argb: p.bg).ignoresSafeArea())
    }
}

struct BasicsLessonContent: View {
    let run: BasicsRun
    let result: BasicsResult?
    /// Neither finished nor skipped yet: only then is there anything to skip.
    let skippable: Bool
    let hasNext: Bool
    /// The glossary page that says more.
    let guideTitle: String?
    var actions = BasicsLessonActions()
    /// Completing this lesson leaves every lesson completed: it ends on the closing screen.
    var endsBasics = false
    /// For the showcase: the "Learn more" text starts unfolded.
    var moreOpen = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        Group {
            if run.finished && endsBasics { allDone(p) } else if run.finished { finished(p) } else { playing(p) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(argb: p.bg).ignoresSafeArea())
    }

    // MARK: Playing

    private func playing(_ p: AppPalette) -> some View {
        VStack(spacing: 0) {
            BasicsTopBar(
                done: run.done, total: run.total, closeLabel: "Close lesson", palette: p,
                onSkip: skippable ? actions.onSkip : nil, onExit: actions.onExit)
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.standard.s4) {
                    if let card = run.card {
                        cardBody(card, p)
                    } else if let question = run.question {
                        questionBody(question, p)
                    }
                }
                .padding(Spacing.standard.s3)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            // A new card or question starts at its top.
            .id(run.step)
            VStack(alignment: .leading, spacing: Spacing.standard.s2) {
                if run.card != nil {
                    PathPopupButton(text: run.isLastCard ? "Try it" : "Next", kind: .primary, palette: p, action: actions.onNextCard)
                } else if let question = run.question, run.picked != nil {
                    verdict(question, p)
                    PathPopupButton(text: "Continue", kind: .primary, palette: p, action: actions.onContinue)
                }
            }
            .padding(Spacing.standard.s3)
            .frame(maxWidth: 640)
        }
    }

    @ViewBuilder
    private func cardBody(_ card: BasicsCard, _ p: AppPalette) -> some View {
        Text(card.text)
            .font(.system(size: 20))
            .lineSpacing(5)
            .foregroundColor(Color(argb: p.text))
            .fixedSize(horizontal: false, vertical: true)
        ForEach(Array(card.examples.enumerated()), id: \.offset) { _, example in
            let shape = RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous)
            HStack(spacing: Spacing.standard.s3) {
                BasicsScriptText(show: example.show, highlight: example.highlight, size: 40, palette: p)
                VStack(alignment: .leading, spacing: 2) {
                    if let romanization = example.romanization {
                        // Italic, so a macron (ī) can't be read as a Persian mark (ledger `basics-romanization-face`).
                        Text(romanization).font(.system(size: 17, weight: .semibold)).italic().foregroundColor(Color(argb: p.text))
                    }
                    if let meaning = example.meaning {
                        Text(meaning).font(.system(size: 15)).foregroundColor(Color(argb: p.textMuted))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                playButton(example.audio, p)
            }
            .padding(.horizontal, Spacing.standard.s3)
            .padding(.vertical, Spacing.standard.s2)
            .background(shape.fill(Color(argb: p.surface)))
            .overlay(shape.strokeBorder(Color(argb: p.border), lineWidth: 1))
        }
        if let more = card.more {
            BasicsLearnMore(text: more, palette: p, open: moreOpen)
        }
    }

    /// Plays a recording. Nothing at all when it isn't recorded yet.
    @ViewBuilder
    private func playButton(_ audio: AudioMap?, _ p: AppPalette) -> some View {
        if let audio = audio, audio.values.contains(where: { !$0.isEmpty }) {
            Button(action: { actions.onPlay(audio) }) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 22))
                    .foregroundColor(Color(argb: p.primary))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play")
        }
    }

    @ViewBuilder
    private func questionBody(_ question: BasicsQuestion, _ p: AppPalette) -> some View {
        Text(question.prompt)
            .font(.system(size: 22, weight: .semibold))
            .foregroundColor(Color(argb: p.text))
            .fixedSize(horizontal: false, vertical: true)
        if let show = question.show {
            HStack {
                BasicsScriptText(show: show, highlight: question.highlight, size: 64, palette: p)
                playButton(question.audio, p)
            }
            .frame(maxWidth: .infinity)
        }
        let columns = basicsOptionColumns(question)
        VStack(spacing: Spacing.standard.s3) {
            ForEach(Array(stride(from: 0, to: run.order.count, by: columns)), id: \.self) { start in
                HStack(spacing: Spacing.standard.s3) {
                    ForEach(start..<(start + columns), id: \.self) { slot in
                        if slot < run.order.count {
                            optionTile(question, option: run.order[slot], p)
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func optionTile(_ question: BasicsQuestion, option: Int, _ p: AppPalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous)
        let text = question.options[option]
        let right = run.picked != nil && option == question.answerIndex
        let wrong = run.picked == option && !right
        return Button(action: { actions.onPick(option) }) {
            Group {
                if hasLatinLetters(text) {
                    Text(text)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(Color(argb: p.text))
                        .multilineTextAlignment(.center)
                } else {
                    BasicsScriptText(show: text, highlight: nil, size: 34, palette: p)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: .infinity)
            .background(shape.fill(Color(argb: right ? p.successBg : wrong ? p.dangerBg : p.surface)))
            .overlay(shape.strokeBorder(Color(argb: right ? p.success : wrong ? p.danger : p.border), lineWidth: 2))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .opacity(run.picked == nil || right || wrong ? 1 : 0.5)
        .allowsHitTesting(run.picked == nil)
    }

    private func verdict(_ question: BasicsQuestion, _ p: AppPalette) -> some View {
        let text = run.correct ? "Correct!" : "Not quite. This one will come back."
        return VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(Color(argb: run.correct ? p.success : p.danger))
            if run.correct, let note = question.note {
                Text(note).font(.system(size: 16)).foregroundColor(Color(argb: p.text)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onAppear { announce(run.correct ? [text, question.note].compactMap { $0 }.joined(separator: " ") : text) }
    }

    // MARK: Finished

    private func finished(_ p: AppPalette) -> some View {
        BasicsFinished(
            title: run.lesson.title, result: result, palette: p,
            guide: guideTitle.map { BasicsGuideLink(title: $0, open: actions.onOpenGuide) }
        ) {
            if hasNext {
                PathPopupButton(text: "Next lesson", kind: .primary, palette: p, action: actions.onNextLesson)
            }
            PathPopupButton(text: "All lessons", kind: .secondary, palette: p, action: actions.onExit)
        }
    }

    /// The closing screen, once, on the completion that leaves every lesson completed (ledger `basics-finish-screen`).
    private func allDone(_ p: AppPalette) -> some View {
        VStack(spacing: Spacing.standard.s3) {
            BasicsFinished(title: "You've finished the basics!", result: result, palette: p) {
                Text("Well done. You can read the script now, letters, vowel marks and all. That's a real step, and it will make every Parsle easier.")
                    .font(.system(size: 16))
                    .foregroundColor(Color(argb: p.text))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Head back to the Journey and keep going. Basics stays here whenever you'd like to go over a letter or a mark again.")
                    .font(.system(size: 16))
                    .foregroundColor(Color(argb: p.textMuted))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, Spacing.standard.s2)
                PathPopupButton(text: "Back to the Journey", kind: .primary, palette: p, action: actions.onBackToJourney)
                PathPopupButton(text: "All lessons", kind: .secondary, palette: p, action: actions.onExit)
            }
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The way out, how far along it is, and "Skip" where there is something to skip.
struct BasicsTopBar: View {
    let done: Int
    let total: Int
    let closeLabel: String
    let palette: AppPalette
    var onSkip: (() -> Void)?
    let onExit: () -> Void

    var body: some View {
        HStack(spacing: Spacing.standard.s2) {
            Button(action: onExit) {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Color(argb: palette.textMuted))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(closeLabel)
            SessionProgressBar(completed: done, total: total)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(done) of \(total) done")
            if let onSkip = onSkip {
                Button(action: onSkip) {
                    Text("Skip")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(argb: palette.textMuted))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Spacing.standard.s2)
        .padding(.vertical, Spacing.standard.s1)
    }
}

/// A card's longer explanation, folded until asked for (ledger `basics-learn-more`).
struct BasicsLearnMore: View {
    let text: String
    let palette: AppPalette
    @State private var open: Bool

    init(text: String, palette: AppPalette, open: Bool = false) {
        self.text = text
        self.palette = palette
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.standard.s2) {
            Button(action: { open.toggle() }) {
                Text(open ? "Show less" : "Learn more")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(Color(argb: palette.primary))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                let shape = RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous)
                Text(text)
                    .font(.system(size: 17))
                    .lineSpacing(4)
                    .foregroundColor(Color(argb: palette.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Spacing.standard.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(shape.fill(Color(argb: palette.successBg)))
                    .overlay(shape.strokeBorder(Color(argb: palette.primary), lineWidth: 1))
            }
        }
    }
}

struct BasicsGuideLink {
    let title: String
    let open: () -> Void
}

/// The end of a lesson or a drawing: what it earned, and where to go from here.
struct BasicsFinished<Buttons: View>: View {
    let title: String
    let result: BasicsResult?
    var refused = basicsLessonRefused
    let palette: AppPalette
    var guide: BasicsGuideLink?
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(spacing: Spacing.standard.s3) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(Color(argb: palette.text))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            resultText.frame(minHeight: 48)
            if let guide = guide {
                Button(action: guide.open) {
                    Text("Read more: \(guide.title)")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(argb: palette.primary))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            VStack(spacing: Spacing.standard.s2) { buttons() }
                .frame(maxWidth: 420)
        }
        .padding(Spacing.standard.s4)
        .onChange(of: result) { _, now in
            if let text = basicsResultText(now, refused: refused) { AccessibilityNotification.Announcement(text).post() }
        }
    }

    @ViewBuilder
    private var resultText: some View {
        if let text = basicsResultText(result, refused: refused) {
            switch result {
            case .sent:
                Text(text).font(.system(size: 32, weight: .heavy)).foregroundColor(Color(argb: palette.primary))
            case .refused:
                Text(text).font(.system(size: 16)).foregroundColor(Color(argb: palette.danger)).multilineTextAlignment(.center)
            default:
                Text(text).font(.system(size: 16)).foregroundColor(Color(argb: palette.textMuted)).multilineTextAlignment(.center)
            }
        } else {
            Color.clear.frame(width: 1, height: 1)
        }
    }
}

let basicsLessonRefused = "This lesson couldn't be saved."

/// What the end says about the finish: nothing while it is being sent, or for a replay that paid no XP.
func basicsResultText(_ result: BasicsResult?, refused: String = basicsLessonRefused) -> String? {
    switch result {
    case .sent(let xp): return xp > 0 ? "+\(xp) XP" : nil
    case .kept: return "Saved on this device. Any XP will be added when you're back online."
    case .refused: return refused
    case nil: return nil
    }
}

/// How many options share a row: a long one needs the whole width, and up to three in a fixed order sit side by side.
func basicsOptionColumns(_ question: BasicsQuestion) -> Int {
    if question.options.contains(where: { $0.count > 22 }) { return 1 }
    if question.fixedOrder && question.options.count <= 3 { return max(1, question.options.count) }
    return 2
}

/// `show` with its highlighted part recoloured, so its letters stay joined.
func basicsScript(_ show: String, highlight: String?, color: Color) -> AttributedString {
    var text = AttributedString(show)
    if let range = basicsHighlight(show, highlight) {
        let scalars = text.unicodeScalars
        let start = scalars.index(scalars.startIndex, offsetBy: range.lowerBound)
        let end = scalars.index(scalars.startIndex, offsetBy: range.upperBound)
        text[start..<end].foregroundColor = color
    }
    return text
}

/// A piece of script exactly as published, vowel marks and all: unlike every other lesson text it ignores the "Show vowel
/// marks" setting, since the marks are what is being taught.
struct BasicsScriptText: View {
    let show: String
    let highlight: String?
    let size: CGFloat
    let palette: AppPalette

    var body: some View {
        Text(basicsScript(show, highlight: highlight, color: Color(argb: palette.primary)))
            .font(ScriptFonts().font(.persian, size: size))
            .foregroundColor(Color(argb: palette.text))
            .multilineTextAlignment(.center)
            .directionalText(rtl: true)
    }
}
