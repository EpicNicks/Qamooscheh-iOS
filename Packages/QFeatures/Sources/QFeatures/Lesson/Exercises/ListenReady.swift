import SwiftUI
import QDesign
#if os(iOS)
import MediaPlayer
#endif

/// Wording of the listening ready screen and the low-volume warning (features.yaml listening-ready-screen), kept out
/// of the views so swift test covers it.
public enum ListenReadyCopy {
    public static let kicker = "Listening"
    public static let lowVolumeMessage = "Your volume seems to be low. Raise it?"
    public static let ok = "Ok"
    public static let ignore = "Ignore"
    public static let ignoreTitle = "Ignore low volume warning?"
    public static let ignoreForLesson = "Ignore for rest of this lesson"

    /// "Question X": questions finished so far + 1, as the progress bar counts.
    public static func title(completed: Int) -> String { return "Question \(completed + 1)" }

    /// A practice round or checkpoint pays no XP, so its caption doesn't mention any.
    public static func caption(paysXp: Bool) -> String {
        return paysXp ? "Tap to listen. Your first play is worth the most XP." : "Tap to listen."
    }

    public static func playLabel(completed: Int) -> String { return "Play question \(completed + 1)" }
}

/// What a listening question shows before its first play: no answer box and no Check, only one big play button, which
/// is that first play (Android ListenReady.kt).
public struct ListenReadyView: View {
    private let completed: Int
    private let paysXp: Bool
    private let onPlay: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    public init(completed: Int, paysXp: Bool, onPlay: @escaping () -> Void) {
        self.completed = completed
        self.paysXp = paysXp
        self.onPlay = onPlay
    }

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        let blue = Color(argb: p.current)
        VStack(spacing: Spacing.standard.s3) {
            Spacer(minLength: 0)
            Text(ListenReadyCopy.kicker.uppercased())
                .font(.system(size: 14, weight: .heavy))
                .tracking(1.2)
                .foregroundColor(Color(argb: p.info))
            Text(ListenReadyCopy.title(completed: completed))
                .font(.system(size: 32, weight: .heavy))
                .foregroundColor(Color(argb: p.text))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, Spacing.standard.s4)
            ZStack {
                // A ring swelling off the button, to say "press me"; held still as a halo under Reduce Motion.
                Circle()
                    .fill(blue.opacity(0.3))
                    .frame(width: 148, height: 148)
                    .scaleEffect(reduceMotion ? 1.3 : (pulsing ? 1.3 : 1))
                    .opacity(reduceMotion ? 0.5 : (pulsing ? 0 : 0.9))
                    .accessibilityHidden(true)
                Button(action: onPlay) {
                    ZStack {
                        // The rim: the same blue, darker, as a pressable base.
                        Circle().fill(blue).brightness(-0.2).offset(y: 6)
                        Circle().fill(blue)
                        Image(systemName: "play.fill")
                            .font(.system(size: 60, weight: .bold))
                            .foregroundColor(.white)
                            .offset(x: 5)
                    }
                    .frame(width: 148, height: 148)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ListenReadyCopy.playLabel(completed: completed))
            }
            .frame(width: 200, height: 200)
            Text(ListenReadyCopy.caption(paysXp: paysXp))
                .font(.system(size: 17))
                .foregroundColor(Color(argb: p.textMuted))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .padding(.top, Spacing.standard.s3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.standard.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulsing = true }
        }
    }
}

/// The low-volume warning's two dialogs (features.yaml listening-low-volume-warning and -ignore). Neither choice plays:
/// the learner taps play again.
public struct VolumeWarningDialog: View {
    private let warning: VolumeWarning
    private let onOk: () -> Void
    private let onIgnore: () -> Void
    private let onIgnoreOnce: () -> Void
    private let onIgnoreForLesson: () -> Void
    private let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(warning: VolumeWarning, onOk: @escaping () -> Void, onIgnore: @escaping () -> Void, onIgnoreOnce: @escaping () -> Void, onIgnoreForLesson: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.warning = warning
        self.onOk = onOk
        self.onIgnore = onIgnore
        self.onIgnoreOnce = onIgnoreOnce
        self.onIgnoreForLesson = onIgnoreForLesson
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
            Group {
                switch warning {
                case .low: low(p)
                case .ignoreHowLong: ignoreHowLong(p)
                }
            }
            .padding(Spacing.standard.s4)
            .frame(maxWidth: 360)
            .background(RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous).fill(Color(argb: p.bg)))
            .overlay(RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous).stroke(Color(argb: p.border)))
            .padding(Spacing.standard.s4)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func low(_ p: AppPalette) -> some View {
        VStack(spacing: Spacing.standard.s3) {
            Image(systemName: "speaker.wave.1.fill")
                .font(.system(size: 28))
                .foregroundColor(Color(argb: p.current))
                .accessibilityHidden(true)
            Text(ListenReadyCopy.lowVolumeMessage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Color(argb: p.text))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // iOS lets an app show the system volume slider but not set the volume itself.
            SystemVolumeSlider()
                .frame(height: 34)
            HStack(spacing: Spacing.standard.s2) {
                Spacer()
                textButton(ListenReadyCopy.ignore, p, action: onIgnore)
                textButton(ListenReadyCopy.ok, p, action: onOk)
            }
        }
    }

    private func ignoreHowLong(_ p: AppPalette) -> some View {
        VStack(spacing: Spacing.standard.s3) {
            Text(ListenReadyCopy.ignoreTitle)
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(Color(argb: p.text))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            // Side by side where they fit, stacked where they don't.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.standard.s2) {
                    textButton(ListenReadyCopy.ignore, p, action: onIgnoreOnce)
                    textButton(ListenReadyCopy.ignoreForLesson, p, action: onIgnoreForLesson)
                }
                VStack(spacing: Spacing.standard.s1) {
                    textButton(ListenReadyCopy.ignore, p, action: onIgnoreOnce)
                    textButton(ListenReadyCopy.ignoreForLesson, p, action: onIgnoreForLesson)
                }
            }
        }
    }

    private func textButton(_ label: String, _ p: AppPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(Color(argb: p.primary))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Spacing.standard.s2)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }
}

/// The system volume slider (MPVolumeView); nothing where there is none.
struct SystemVolumeSlider: View {
    var body: some View {
        #if os(iOS)
        VolumeViewRepresentable()
        #else
        EmptyView()
        #endif
    }
}

#if os(iOS)
private struct VolumeViewRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif
