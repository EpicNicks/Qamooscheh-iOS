import SwiftUI
import QDesign
import QData

/// A round audio button (Android `AudioButton`): `fill` behind a glyph, labelled for VoiceOver.
struct RoundAudioButton<Content: View>: View {
    let size: CGFloat
    let fill: Color
    let label: String
    let action: () -> Void
    let content: Content

    init(size: CGFloat, fill: Color, label: String, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.size = size
        self.fill = fill
        self.label = label
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(fill)
                content
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Plays the prompt's recording (web PlayAudioButton): the big speaker, or with `slow` the smaller turtle that replays at Recordings.slowRate.
public struct PlayAudioButton: View {
    private let slow: Bool
    private let palette: AppPalette?
    private let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(slow: Bool = false, palette: AppPalette? = nil, action: @escaping () -> Void) {
        self.slow = slow
        self.palette = palette
        self.action = action
    }

    public var body: some View {
        let p = palette ?? (colorScheme == .dark ? AppPalette.dark : AppPalette.light)
        if slow {
            RoundAudioButton(size: 40, fill: Color(argb: p.current).opacity(0.75), label: TypeInModel.playSlowLabel, action: action) {
                Text("\u{1F422}").font(.system(size: 20))
            }
        } else {
            RoundAudioButton(size: 48, fill: Color(argb: p.current), label: TypeInModel.playLabel, action: action) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }
}

/// The audio row above a native-script prompt: play and play-slowly, only when the prompt has a recording (there is no
/// text-to-speech, so an unrecorded prompt shows no buttons).
public struct PromptAudioControls: View {
    private let hasRecording: Bool
    private let palette: AppPalette?
    private let onPlay: () -> Void
    private let onPlaySlow: () -> Void

    public init(
        hasRecording: Bool,
        palette: AppPalette? = nil,
        onPlay: @escaping () -> Void,
        onPlaySlow: @escaping () -> Void
    ) {
        self.hasRecording = hasRecording
        self.palette = palette
        self.onPlay = onPlay
        self.onPlaySlow = onPlaySlow
    }

    public var body: some View {
        HStack(spacing: Spacing.standard.s2) {
            if hasRecording {
                PlayAudioButton(palette: palette, action: onPlay)
                PlayAudioButton(slow: true, palette: palette, action: onPlaySlow)
            }
        }
    }
}
