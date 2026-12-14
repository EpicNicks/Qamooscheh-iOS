import SwiftUI
import QDesign
import QDomain
import QData

// The one-time offer to read Persian without the short-vowel marks and the ezafe, once the learner reaches unit 2
// (Qamooscheh-Android#180, ledger vowel-marks-offer). Port of Android VowelMarksOffer.kt and LessonViewModel's
// offerBeforeParsle.

/// The dialog's wording (Android VowelMarksOfferDialog).
public enum VowelMarksOfferCopy {
    public static let title = "Read Persian the way it's written"
    public static let body = "Everyday Persian leaves out the short-vowel marks and the ezafe. You've seen enough words now to start reading without them."
    public static let withMarksLabel = "With marks"
    public static let withMarksExample = "کِتابِ مَن"
    public static let writtenLabel = "As it's written"
    public static let writtenExample = "کتاب من"
    public static let note = "You can change this any time in the lesson settings or in Settings (\"Show vowel marks and the ezafe\")."
    public static let turnOff = "Turn them off"
    public static let keep = "Keep them for now"
}

/// Where the offer's state lives: `DisplayPrefsSync` in the app.
public struct VowelMarksOfferSource: Sendable {
    /// true once answered on the account, false once the server has said it wasn't, nil when that's unknown (offline).
    public var answered: @Sendable (_ userId: String, _ courseCode: String) async -> Bool?
    /// Records the answer; `turnOff` also turns the marks off.
    public var answer: @Sendable (_ userId: String, _ courseCode: String, _ turnOff: Bool) async -> Void

    public init(
        answered: @escaping @Sendable (String, String) async -> Bool?,
        answer: @escaping @Sendable (String, String, Bool) async -> Void
    ) {
        self.answered = answered
        self.answer = answer
    }

    public static func sync(_ sync: DisplayPrefsSync) -> VowelMarksOfferSource {
        VowelMarksOfferSource(
            answered: { user, course in await sync.vowelMarksOfferAnswered(userId: user, courseCode: course) },
            answer: { user, course, turnOff in
                await sync.answerVowelMarksOffer(userId: user, courseCode: course, turnOff: turnOff)
            })
    }
}

public enum VowelMarksOfferRule {
    /// A graded journey Parsle in Persian: not practice, a test-out, a Repack, saved-words practice, a Deep Dive,
    /// a stowed lesson tried again or a story chapter.
    public static func routeQualifies(_ route: LessonRoute, setup: LessonSetup) -> Bool {
        Languages.isPersian(setup.courseCode)
            && !setup.practice && !setup.isCheckpoint && setup.story == nil
            && !route.checkpoint && !route.isRemix && route.exerciseRefs == nil && !route.stowedRetry
    }

    /// The marks are on and this device hasn't recorded an answer for the course.
    public static func stillWanted(_ prefs: LocalPrefs, courseCode: String) -> Bool {
        prefs.showVowelMarks && !prefs.vowelMarksOfferAnswered.contains(courseCode)
    }

    /// `work`'s result, or nil if it takes longer than `seconds` (the lesson doesn't wait on a slow network).
    static func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// The offer, over the lesson before its first exercise. Tapping outside keeps the marks.
public struct VowelMarksOfferDialog: View {
    private let onTurnOff: () -> Void
    private let onKeep: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(onTurnOff: @escaping () -> Void, onKeep: @escaping () -> Void) {
        self.onTurnOff = onTurnOff
        self.onKeep = onKeep
    }

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture(perform: onKeep)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.standard.s3) {
                Text(VowelMarksOfferCopy.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Color(argb: p.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(VowelMarksOfferCopy.body)
                    .font(.system(size: 16))
                    .foregroundColor(Color(argb: p.text))
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: Spacing.standard.s2) {
                    example(VowelMarksOfferCopy.withMarksLabel, VowelMarksOfferCopy.withMarksExample, p)
                    example(VowelMarksOfferCopy.writtenLabel, VowelMarksOfferCopy.writtenExample, p)
                }
                .padding(Spacing.standard.s3)
                .background(RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous).fill(Color(argb: p.surface)))
                Text(VowelMarksOfferCopy.note)
                    .font(.system(size: 14))
                    .foregroundColor(Color(argb: p.textMuted))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.standard.s2) {
                    Spacer(minLength: 0)
                    button(VowelMarksOfferCopy.keep, p, action: onKeep)
                    button(VowelMarksOfferCopy.turnOff, p, action: onTurnOff)
                }
            }
            .padding(Spacing.standard.s4)
            .frame(maxWidth: 400)
            .background(RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous).fill(Color(argb: p.bg)))
            .overlay(RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous).stroke(Color(argb: p.border)))
            .padding(Spacing.standard.s4)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func example(_ label: String, _ text: String, _ p: AppPalette) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(Color(argb: p.textMuted))
            Spacer(minLength: Spacing.standard.s2)
            Text(text)
                .font(.system(size: 22))
                .foregroundColor(Color(argb: p.text))
                .environment(\.layoutDirection, .rightToLeft)
        }
    }

    private func button(_ label: String, _ p: AppPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(Color(argb: p.primary))
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.standard.s2)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }
}
