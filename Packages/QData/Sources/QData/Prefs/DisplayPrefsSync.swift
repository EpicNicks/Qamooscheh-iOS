import Foundation
import QModel
import QNetwork

/// The two /v1/prefs/display calls. `DisplayPrefsRepository` is the production conformer.
public protocol DisplayPrefsAPI: Sendable {
    func fetch() async throws -> DisplayPrefsResponse
    func update(_ request: UpdateDisplayPrefsRequest) async throws -> DisplayPrefsResponse
}

/// GET/PUT /v1/prefs/display (API_SPEC.md §2.19). PUT changes only the fields it sends.
public struct DisplayPrefsRepository: DisplayPrefsAPI {
    private let client: ApiClient

    public init(client: ApiClient) {
        self.client = client
    }

    public func fetch() async throws -> DisplayPrefsResponse {
        try await client.send(.get, "/v1/prefs/display")
    }

    public func update(_ request: UpdateDisplayPrefsRequest) async throws -> DisplayPrefsResponse {
        try await client.send(.put, "/v1/prefs/display", body: request)
    }
}

/// Keeps the lesson reading aids (`DisplayField`) in step with /v1/prefs/display (ledger display-prefs-sync). Port of
/// Android DisplayPrefsRepository. `LocalPrefsStore` stays what every screen reads, so toggles work offline; this
/// sends what the learner changed and pulls what other devices chose.
///
/// - A change is marked pending by `LocalPrefsStore.update` and sent at once; if that fails it is sent before the next
///   pull, and a pull never overwrites a pending field.
/// - A field the server holds as nil was never chosen: this app's default applies.
/// - The first pull on a device uploads, once, each reading aid set away from its default before the sync existed and
///   still nil on the server.
///
/// Also answers whether the one-time vowel-marks offer (Qamooscheh-Android#180) was answered on the account.
public actor DisplayPrefsSync {
    private let api: DisplayPrefsAPI
    private let store: LocalPrefsStore
    /// The active course per user, as the shell last synced it: where a change made in between is sent.
    private var activeCourse: [String: String] = [:]
    /// "userId/courseCode" to whether the server had the offer answered, for courses read from the server in this run.
    private var offerAnswered: [String: Bool] = [:]
    /// The last queued request: each waits for the one before, so a push and a pull never interleave.
    private var tail: Task<Void, Never>?

    public init(api: DisplayPrefsAPI, store: LocalPrefsStore = LocalPrefsStore()) {
        self.api = api
        self.store = store
    }

    /// Sends a reading aid as soon as `LocalPrefsStore.update` changes it. The center keeps the observer for the
    /// life of the app; the token is only needed to stop it (tests).
    @discardableResult
    public nonisolated func observeLocalChanges(center: NotificationCenter = .default) -> NSObjectProtocol {
        center.addObserver(forName: LocalPrefsStore.displayPrefsChanged, object: nil, queue: nil) { [weak self] note in
            guard let self, let userId = note.userInfo?["userId"] as? String else { return }
            Task { await self.pushActive(userId: userId) }
        }
    }

    /// Sends anything pending, then reads `courseCode`'s values (the active course) and applies them. Quiet on failure.
    public func sync(userId: String, courseCode: String) async {
        activeCourse[userId] = courseCode
        await serialized { await self.pull(userId: userId, courseCode: courseCode) }
    }

    /// Whether the vowel-marks offer was answered on this account for `courseCode`: true if it was (here or anywhere),
    /// false only once the server has said it wasn't, and nil while that isn't known (offline).
    public func vowelMarksOfferAnswered(userId: String, courseCode: String) async -> Bool? {
        if store.current(userId: userId).vowelMarksOfferAnswered.contains(courseCode) { return true }
        let key = userId + "/" + courseCode
        if offerAnswered[key] == nil { await sync(userId: userId, courseCode: courseCode) }
        if store.current(userId: userId).vowelMarksOfferAnswered.contains(courseCode) { return true }
        return offerAnswered[key]
    }

    /// The offer was answered (dismissing it keeps the marks): recorded here at once, and on the server when it can be reached.
    public func answerVowelMarksOffer(userId: String, courseCode: String, turnOff: Bool) async {
        store.update(userId: userId) { prefs in
            if turnOff { prefs.showVowelMarks = false }
            prefs.vowelMarksOfferAnswered.insert(courseCode)
            prefs.displayPrefsPending.insert(DisplayField.offerMarker(courseCode: courseCode))
        }
        await serialized { _ = await self.push(userId: userId, courseCode: courseCode) }
    }

    /// Sends what a change left pending, to the course the shell last synced.
    public func pushActive(userId: String) async {
        guard let course = activeCourse[userId] else { return }
        await serialized { _ = await self.push(userId: userId, courseCode: course) }
    }

    private func serialized(_ work: @escaping @Sendable () async -> Void) async {
        let previous = tail
        let task = Task {
            await previous?.value
            await work()
        }
        tail = task
        await task.value
    }

    /// Sends what's pending for `courseCode`. False when there was something to send and it couldn't be.
    private func push(userId: String, courseCode: String) async -> Bool {
        let sentFrom = store.current(userId: userId)
        let fields = DisplayField.allCases.filter { sentFrom.displayPrefsPending.contains($0.rawValue) }
        let marker = DisplayField.offerMarker(courseCode: courseCode)
        let offer = sentFrom.displayPrefsPending.contains(marker)
        if fields.isEmpty && !offer { return true }
        var request = Self.request(fields, from: sentFrom)
        if offer { request.vowelMarksOfferAnswered = true }
        do {
            _ = try await api.update(request)
        } catch {
            return false
        }
        store.updateFromSync(userId: userId) { prefs in
            // A field changed again while this was in flight stays pending: what was sent is no longer its value.
            let sent = fields.filter { prefs[keyPath: $0.keyPath] == sentFrom[keyPath: $0.keyPath] }.map { $0.rawValue }
            prefs.displayPrefsPending.subtract(sent)
            prefs.displayPrefsPending.remove(marker)
        }
        return true
    }

    private func pull(userId: String, courseCode: String) async {
        guard await push(userId: userId, courseCode: courseCode) else { return }
        var server: DisplayPrefsResponse
        do {
            server = try await api.fetch()
            let local = store.current(userId: userId)
            if !local.displayPrefsMigrated {
                let upload = DisplayField.allCases.filter {
                    Self.value($0, in: server) == nil && local[keyPath: $0.keyPath] != $0.defaultValue
                }
                if !upload.isEmpty { server = try await api.update(Self.request(upload, from: local)) }
                store.updateFromSync(userId: userId) { $0.displayPrefsMigrated = true }
            }
        } catch {
            return
        }
        let pulled = server
        store.updateFromSync(userId: userId) { prefs in
            for field in DisplayField.allCases where !prefs.displayPrefsPending.contains(field.rawValue) {
                prefs[keyPath: field.keyPath] = Self.value(field, in: pulled) ?? field.defaultValue
            }
            if pulled.vowelMarksOfferAnsweredAt != nil { prefs.vowelMarksOfferAnswered.insert(courseCode) }
        }
        offerAnswered[userId + "/" + courseCode] = pulled.vowelMarksOfferAnsweredAt != nil
    }

    static func request(_ fields: [DisplayField], from prefs: LocalPrefs) -> UpdateDisplayPrefsRequest {
        var request = UpdateDisplayPrefsRequest()
        for field in fields {
            let value = prefs[keyPath: field.keyPath]
            switch field {
            case .showFurigana: request.showFurigana = value
            case .showRomanizationHints: request.showRomanizationHints = value
            case .showTranslationHints: request.showTranslationHints = value
            case .showNativeHints: request.showNativeHints = value
            case .showVowelMarks: request.showVowelMarks = value
            case .showSentenceRomanization: request.showSentenceRomanization = value
            }
        }
        return request
    }

    static func value(_ field: DisplayField, in response: DisplayPrefsResponse) -> Bool? {
        switch field {
        case .showFurigana: return response.showFurigana
        case .showRomanizationHints: return response.showRomanizationHints
        case .showTranslationHints: return response.showTranslationHints
        case .showNativeHints: return response.showNativeHints
        case .showVowelMarks: return response.showVowelMarks
        case .showSentenceRomanization: return response.showSentenceRomanization
        }
    }
}
