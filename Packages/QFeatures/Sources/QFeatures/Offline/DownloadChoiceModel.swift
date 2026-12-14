import Foundation
import QModel
import QData

/// Which of the two download modals (course-offline-download-choice).
public enum DownloadChoiceKind: String, Identifiable, Sendable {
    case content
    case audio

    public var id: String { rawValue }

    public var title: String {
        self == .content ? DownloadChoiceOptions.contentTitle : DownloadChoiceOptions.audioTitle
    }

    public var body: String {
        self == .content ? DownloadChoiceOptions.contentBody : DownloadChoiceOptions.audioBody
    }
}

/// What a download modal needs: the course, the learner's unit, where choices are kept and the learner's voice.
public struct DownloadChoiceContext: Sendable {
    public let offline: OfflineDownloads
    public let course: CourseRef
    public let currentUnitKey: String?
    public let preferredVoice: @Sendable () async -> String?

    public init(
        offline: OfflineDownloads, course: CourseRef, currentUnitKey: String?,
        preferredVoice: @escaping @Sendable () async -> String? = { nil }
    ) {
        self.offline = offline
        self.course = course
        self.currentUnitKey = currentUnitKey
        self.preferredVoice = preferredVoice
    }

    public var savedChoice: OfflineDownloadChoice? {
        offline.choiceStore.choice(courseCode: course.code)
    }

    @MainActor
    public func model(_ kind: DownloadChoiceKind) -> DownloadChoiceModel {
        DownloadChoiceModel(kind: kind, context: self)
    }
}

/// Drives one download modal: sizes each choice from the manifest (only the ticked voices for audio, leaving out what
/// is on the device), saves the pick on this device and starts the download in the background. A dismissed modal
/// saves nothing.
@MainActor
public final class DownloadChoiceModel: ObservableObject, Identifiable {
    public let kind: DownloadChoiceKind
    private let context: DownloadChoiceContext

    @Published public private(set) var info: DownloadSizingInfo?
    @Published public private(set) var loaded = false
    @Published public private(set) var ticked: [String] = []
    @Published public private(set) var saved: DownloadScope?

    public nonisolated var id: String { kind.rawValue }

    public init(kind: DownloadChoiceKind, context: DownloadChoiceContext) {
        self.kind = kind
        self.context = context
        let choice = context.savedChoice
        saved = kind == .content ? choice?.text : choice?.audio
    }

    public var options: [DownloadChoiceOption] {
        kind == .content ? DownloadChoiceOptions.content(info) : DownloadChoiceOptions.audio(info, ticked: ticked)
    }

    public var voices: [AudioVoiceEntry] { info?.voices ?? [] }

    public var allTicked: Bool { !voices.isEmpty && voices.allSatisfy { ticked.contains($0.id) } }

    /// The audio choices need a voice ticked.
    public var canChoose: Bool { kind == .content || !ticked.isEmpty }

    public func load() async {
        let sizing = await context.offline.sizing(course: context.course, currentUnitKey: context.currentUnitKey)
        info = sizing
        let preferred = await context.preferredVoice()
        ticked = DownloadChoiceOptions.initialVoices(
            saved: context.savedChoice?.voices, preferred: preferred, voices: sizing?.voices ?? [])
        loaded = true
    }

    public func isTicked(_ voice: String) -> Bool { ticked.contains(voice) }

    public func toggle(_ voice: String) {
        if let index = ticked.firstIndex(of: voice) {
            ticked.remove(at: index)
        } else {
            // Kept in the course's voice order.
            let order = voices.map { $0.id }
            ticked = order.filter { $0 == voice || ticked.contains($0) }
        }
    }

    /// Ticks every voice (or clears them when all are ticked).
    public func selectAll() {
        ticked = allTicked ? [] : voices.map { $0.id }
    }

    /// Saves `scope` for this modal's half of the choice and starts the download in the background.
    /// Returns the background task (tests await it).
    @discardableResult
    public func choose(_ scope: DownloadScope) -> Task<Void, Never>? {
        guard canChoose else { return nil }
        let store = context.offline.choiceStore
        var choice = store.choice(courseCode: context.course.code) ?? OfflineDownloadChoice()
        if kind == .content {
            choice.text = scope
        } else {
            choice.audio = scope
            choice.voices = ticked
        }
        store.save(choice, courseCode: context.course.code)
        saved = scope
        let offline = context.offline
        let course = context.course
        let unitKey = context.currentUnitKey
        return Task.detached(priority: .utility) {
            await offline.sync(course: course, currentUnitKey: unitKey)
        }
    }
}
