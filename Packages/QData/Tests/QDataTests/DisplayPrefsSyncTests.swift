import XCTest
import QModel
@testable import QData

/// The backend's merge (API_SPEC.md §2.19): a field not sent keeps its value; the offer time is set once.
private actor FakeDisplayAPI: DisplayPrefsAPI {
    var server = DisplayPrefsResponse()
    var offline = false
    var puts: [UpdateDisplayPrefsRequest] = []

    func set(_ response: DisplayPrefsResponse) { server = response }
    func setOffline(_ value: Bool) { offline = value }

    func fetch() async throws -> DisplayPrefsResponse {
        if offline { throw URLError(.notConnectedToInternet) }
        return server
    }

    func update(_ request: UpdateDisplayPrefsRequest) async throws -> DisplayPrefsResponse {
        if offline { throw URLError(.notConnectedToInternet) }
        puts.append(request)
        server.showFurigana = request.showFurigana ?? server.showFurigana
        server.showRomanizationHints = request.showRomanizationHints ?? server.showRomanizationHints
        server.showTranslationHints = request.showTranslationHints ?? server.showTranslationHints
        server.showNativeHints = request.showNativeHints ?? server.showNativeHints
        server.showVowelMarks = request.showVowelMarks ?? server.showVowelMarks
        server.showSentenceRomanization = request.showSentenceRomanization ?? server.showSentenceRomanization
        if request.vowelMarksOfferAnswered == true && server.vowelMarksOfferAnsweredAt == nil {
            server.vowelMarksOfferAnsweredAt = "2026-12-14T09:00:00Z"
        }
        return server
    }
}

final class DisplayPrefsSyncTests: XCTestCase {
    private func makeStore() -> LocalPrefsStore {
        let name = "display-prefs-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return LocalPrefsStore(defaults: defaults)
    }

    func testAChangeIsMarkedPendingAndTheNextSyncSendsItAlone() async {
        let store = makeStore()
        let api = FakeDisplayAPI()
        let sync = DisplayPrefsSync(api: api, store: store)

        store.update(userId: "u") { $0.showFurigana = false }
        XCTAssertEqual(store.current(userId: "u").displayPrefsPending, ["showFurigana"])

        await sync.sync(userId: "u", courseCode: "fa")

        let puts = await api.puts
        XCTAssertEqual(puts.first, UpdateDisplayPrefsRequest(showFurigana: false))
        XCTAssertTrue(store.current(userId: "u").displayPrefsPending.isEmpty)
        XCTAssertFalse(store.current(userId: "u").showFurigana)
    }

    func testAnOfflineChangeSurvivesAPullAndIsSentFirst() async {
        let store = makeStore()
        let api = FakeDisplayAPI()
        let sync = DisplayPrefsSync(api: api, store: store)
        await sync.sync(userId: "u", courseCode: "fa")

        await api.setOffline(true)
        store.update(userId: "u") { $0.showTranslationHints = false }
        await sync.pushActive(userId: "u")
        XCTAssertEqual(store.current(userId: "u").displayPrefsPending, ["showTranslationHints"])

        await api.setOffline(false)
        await api.set(DisplayPrefsResponse(showTranslationHints: true, showNativeHints: false))
        await sync.sync(userId: "u", courseCode: "fa")

        let local = store.current(userId: "u")
        XCTAssertFalse(local.showTranslationHints, "the offline choice wins")
        XCTAssertFalse(local.showNativeHints)
        let server = await api.server
        XCTAssertEqual(server.showTranslationHints, false)
        XCTAssertTrue(local.displayPrefsPending.isEmpty)
    }

    func testTheFirstPullUploadsEarlierChoicesOnceThenNilMeansTheDefault() async {
        let store = makeStore()
        let api = FakeDisplayAPI()
        let sync = DisplayPrefsSync(api: api, store: store)
        store.updateFromSync(userId: "u") {
            $0.showVowelMarks = false
            $0.showFurigana = false
        }
        await api.set(DisplayPrefsResponse(showFurigana: true))

        await sync.sync(userId: "u", courseCode: "fa")

        let puts = await api.puts
        XCTAssertEqual(puts, [UpdateDisplayPrefsRequest(showVowelMarks: false)])
        XCTAssertFalse(store.current(userId: "u").showVowelMarks)
        XCTAssertTrue(store.current(userId: "u").showFurigana, "the server's choice wins where it has one")
        XCTAssertTrue(store.current(userId: "u").displayPrefsMigrated)

        await api.set(DisplayPrefsResponse())
        await sync.sync(userId: "u", courseCode: "ja")
        let after = await api.puts
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(store.current(userId: "u").showVowelMarks)
    }

    func testTheVowelMarksOfferIsUnknownOfflineAndAnsweredOnceForTheAccount() async {
        let store = makeStore()
        let api = FakeDisplayAPI()
        let sync = DisplayPrefsSync(api: api, store: store)

        await api.setOffline(true)
        let offline = await sync.vowelMarksOfferAnswered(userId: "u", courseCode: "fa")
        XCTAssertNil(offline)

        await api.setOffline(false)
        let online = await sync.vowelMarksOfferAnswered(userId: "u", courseCode: "fa")
        XCTAssertEqual(online, false)

        await sync.answerVowelMarksOffer(userId: "u", courseCode: "fa", turnOff: true)
        XCTAssertFalse(store.current(userId: "u").showVowelMarks)
        let answered = await sync.vowelMarksOfferAnswered(userId: "u", courseCode: "fa")
        XCTAssertEqual(answered, true)
        let server = await api.server
        XCTAssertNotNil(server.vowelMarksOfferAnsweredAt)
        XCTAssertEqual(server.showVowelMarks, false)
    }

    func testAnOfferAnsweredOnAnotherDeviceCountsAsAnswered() async {
        let store = makeStore()
        let api = FakeDisplayAPI()
        let sync = DisplayPrefsSync(api: api, store: store)
        await api.set(DisplayPrefsResponse(vowelMarksOfferAnsweredAt: "2026-12-01T00:00:00Z"))

        let answered = await sync.vowelMarksOfferAnswered(userId: "u", courseCode: "fa")
        XCTAssertEqual(answered, true)
        XCTAssertEqual(store.current(userId: "u").vowelMarksOfferAnswered, ["fa"])
    }

    func testAWholeSnapshotWriteKeepsTheSyncBookkeeping() {
        let store = makeStore()
        let snapshot = store.current(userId: "u")
        store.update(userId: "u") { $0.showFurigana = false }
        store.update(userId: "u") { $0 = snapshot.keepingSyncState(of: $0) }
        XCTAssertEqual(store.current(userId: "u").displayPrefsPending, ["showFurigana"])
    }
}
