import SwiftUI
import QModel
import QDomain
import QDesign
import QData

/// One drawing node (ledger `basics-drawing`, Android BasicsDrawingScreen): each form of a family of letters traced over a
/// faint guide, one after the other. Scored here; nothing leaves the device but the finish.
struct BasicsDrawingScreen: View {
    @ObservedObject var model: BasicsModel
    let drawingKey: String
    let onExit: () -> Void
    @State private var passed = 0
    @State private var result: BasicsResult?

    private var drawing: BasicsDrawing? {
        guard case .ready(let content, _) = model.state else { return nil }
        return content.lessons.flatMap { $0.drawings }.first { $0.key == drawingKey }
    }

    var body: some View {
        if let drawing = drawing, case let steps = drawingSteps(drawing), !steps.isEmpty {
            BasicsDrawingContent(
                title: drawing.title, steps: steps, passed: passed, result: result,
                onChecked: { correct in Task { await model.answered(correct: correct) } },
                onNext: {
                    passed += 1
                    guard passed == steps.count else { return }
                    Task { result = await model.record(drawingKey, completed: true) }
                },
                onExit: onExit)
        } else {
            BasicsLessonUnavailable(message: "This drawing doesn't exist.", onExit: onExit)
        }
    }
}

struct BasicsDrawingContent: View {
    let title: String
    let steps: [DrawingStep]
    let passed: Int
    let result: BasicsResult?
    var strokes: [TraceStroke] = []
    var onChecked: (Bool) -> Void = { _ in }
    var onNext: () -> Void = {}
    var onExit: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        Group {
            if passed < steps.count {
                VStack(spacing: 0) {
                    BasicsTopBar(done: passed, total: steps.count, closeLabel: "Close drawing", palette: p, onExit: onExit)
                    // A new form is a clean square.
                    BasicsTracing(step: steps[passed], palette: p, strokes: strokes, onChecked: onChecked, onNext: onNext).id(passed)
                }
            } else {
                BasicsFinished(title: title, result: result, refused: "This drawing couldn't be saved.", palette: p) {
                    PathPopupButton(text: "All lessons", kind: .primary, palette: p, action: onExit)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(argb: p.bg).ignoresSafeArea())
    }
}

/// Doesn't scroll: the square gives way instead, so a stroke is never taken for a scroll.
private struct BasicsTracing: View {
    let step: DrawingStep
    let palette: AppPalette
    @State var strokes: [TraceStroke]
    let onChecked: (Bool) -> Void
    let onNext: () -> Void
    @State private var result: TraceResult?

    var body: some View {
        let passed = result == .passed
        let place = "\(step.name), \(tracePosition(step.form))"
        VStack(spacing: Spacing.standard.s3) {
            Text("Trace the letter")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(Color(argb: palette.text))
                .accessibilityAddTraits(.isHeader)
            Text(place).font(.system(size: 18)).foregroundColor(Color(argb: palette.textMuted)).multilineTextAlignment(.center)
            TracePad(
                glyph: step.glyph, label: "Drawing area: trace \(step.name) \(tracePosition(step.form)) with your finger",
                palette: palette, locked: passed, strokes: $strokes)
            Text(result.map(traceVerdict) ?? " ")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(Color(argb: passed ? palette.success : palette.danger))
                .multilineTextAlignment(.center)
                .accessibilityHidden(result == nil)
            Spacer(minLength: 0)
            HStack(spacing: Spacing.standard.s2) {
                if passed {
                    PathPopupButton(text: "Next", kind: .primary, palette: palette, action: onNext)
                } else {
                    PathPopupButton(text: "Clear", kind: .secondary, palette: palette, action: {
                        strokes = []
                        result = nil
                    })
                    PathPopupButton(text: "Check", kind: .primary, palette: palette, action: check)
                        .disabled(strokes.isEmpty)
                        .opacity(strokes.isEmpty ? 0.5 : 1)
                }
            }
        }
        .padding(Spacing.standard.s3)
        .frame(maxWidth: 640)
        .onChange(of: strokes) { _, _ in
            // Drawing on takes back a "Not quite".
            if result != .passed { result = nil }
        }
    }

    private func check() {
        let masks = traceMasks(glyph: step.glyph, strokes: strokes)
        let checked = checkLetterTrace(letter: masks.letter, drawing: masks.drawing)
        result = checked
        onChecked(checked == .passed)
        AccessibilityNotification.Announcement(traceVerdict(checked)).post()
    }
}

func tracePosition(_ form: LetterForm) -> String {
    switch form {
    case .isolated: return "on its own"
    case .initial: return "at the start of a word"
    case .medial: return "in the middle of a word"
    case .final: return "at the end of a word"
    }
}

func traceVerdict(_ result: TraceResult) -> String {
    switch result {
    case .passed: return "Nice tracing!"
    case .partMissing: return "Almost. Part of the letter is missing."
    case .off: return "Not quite. Follow the faint letter."
    }
}
