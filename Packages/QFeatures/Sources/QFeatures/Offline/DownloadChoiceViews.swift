import SwiftUI
import QModel
import QData
import QDesign

/// One download modal: the title and body, for audio the voice checkboxes and "Select all", then the three choices
/// with their sizes, and "Not now". Shown as a sheet the app stays usable behind; dismissing it saves nothing.
public struct DownloadChoiceSheet: View {
    @ObservedObject private var model: DownloadChoiceModel
    private let onDone: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(model: DownloadChoiceModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.standard.s3) {
                Text(model.kind.title)
                    .font(.title3.weight(.bold))
                    .foregroundColor(Color(argb: p.text))
                    .accessibilityAddTraits(.isHeader)
                Text(model.kind.body)
                    .font(.callout)
                    .foregroundColor(Color(argb: p.text))
                    .fixedSize(horizontal: false, vertical: true)
                if model.kind == .audio {
                    Text(DownloadChoiceOptions.audioNote)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Color(argb: p.textMuted))
                    voices(p)
                }
                if !model.loaded {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(model.options) { option in
                    optionButton(option, p)
                }
                Button(DownloadChoiceOptions.notNow, action: onDone)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(Spacing.standard.s4)
        }
        .background(Color(argb: p.bg).ignoresSafeArea())
        .task { await model.load() }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    @ViewBuilder
    private func voices(_ p: AppPalette) -> some View {
        if !model.voices.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                checkbox(DownloadChoiceOptions.selectAll, ticked: model.allTicked, p) { model.selectAll() }
                ForEach(model.voices, id: \.id) { voice in
                    checkbox(voice.name, ticked: model.isTicked(voice.id), p) { model.toggle(voice.id) }
                }
            }
        }
    }

    private func checkbox(_ label: String, ticked: Bool, _ p: AppPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.standard.s2) {
                Image(systemName: ticked ? "checkmark.square.fill" : "square")
                    .foregroundColor(Color(argb: ticked ? p.primary : p.textMuted))
                Text(label).foregroundColor(Color(argb: p.text))
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ticked ? .isSelected : [])
    }

    private func optionButton(_ option: DownloadChoiceOption, _ p: AppPalette) -> some View {
        let selected = model.saved == option.scope
        let shape = RoundedRectangle(cornerRadius: Radii.standard.md)
        return Button {
            model.choose(option.scope)
            onDone()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(option.label)
                        .font(.body.weight(.semibold))
                        .foregroundColor(Color(argb: p.text))
                    Spacer(minLength: Spacing.standard.s2)
                    if let size = option.size {
                        Text(size)
                            .font(.callout)
                            .foregroundColor(Color(argb: p.textMuted))
                    }
                }
                if let subtext = option.subtext {
                    Text(subtext)
                        .font(.footnote)
                        .foregroundColor(Color(argb: p.textMuted))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Spacing.standard.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color(argb: p.surface)))
            .overlay(shape.stroke(Color(argb: selected ? p.current : p.border), lineWidth: 2))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!model.canChoose)
        .opacity(model.canChoose ? 1 : 0.5)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Settings' Downloads section: the saved content and audio choices, each opening its modal to change it.
public struct DownloadSettingsSection: View {
    private let context: DownloadChoiceContext
    @State private var open: DownloadChoiceModel?
    @State private var choice: OfflineDownloadChoice?

    @Environment(\.colorScheme) private var colorScheme

    public init(context: DownloadChoiceContext) {
        self.context = context
        _choice = State(initialValue: context.savedChoice)
    }

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        VStack(alignment: .leading, spacing: Spacing.standard.s2) {
            Text("Downloads")
                .font(.headline)
                .foregroundColor(Color(argb: p.text))
                .accessibilityAddTraits(.isHeader)
            row("Course content", DownloadChoiceOptions.summary(choice?.text), p) { open = context.model(.content) }
            row("Course audio", DownloadChoiceOptions.summary(choice?.audio), p) { open = context.model(.audio) }
        }
        .sheet(item: $open, onDismiss: { choice = context.savedChoice }) { model in
            DownloadChoiceSheet(model: model, onDone: { open = nil })
        }
    }

    private func row(_ title: String, _ value: String, _ p: AppPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundColor(Color(argb: p.text))
                Spacer()
                Text(value).foregroundColor(Color(argb: p.textMuted))
                Image(systemName: "chevron.right").foregroundColor(Color(argb: p.textMuted))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
