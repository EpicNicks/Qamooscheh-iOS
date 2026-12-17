import XCTest
import QModel
@testable import QData

final class DownloadSizesTests: XCTestCase {
    /// Five units of 100, 200, 300, 400, 500 text bytes; voice a has 10x and voice b 1x each unit's number in audio.
    private func manifest(sized: Bool = true) -> CourseManifest {
        let units = (1...5).map { n in
            ManifestRef(
                id: "u\(n)", path: "units/u\(n).json",
                bytes: sized ? Int64(n * 100) : nil,
                audioBytes: sized ? ["a": Int64(n * 10), "b": Int64(n)] : nil)
        }
        return CourseManifest(
            courseCode: "fa", version: 3, units: units, lexemeIndexPath: "lexemes.json",
            sizes: sized ? ManifestSizes(indexBytes: 10_000, themeLessonBytes: 7, themeLessonAudioBytes: ["a": 3]) : nil)
    }

    private let voices = [
        AudioVoiceEntry(id: "a", name: "Setareh", recordings: 10, bytes: 1_000),
        AudioVoiceEntry(id: "b", name: "Hooman", recordings: 10, bytes: 500),
    ]

    // MARK: Window

    func testWindowIsCurrentUnitAndNextTwoClampedToTheCourse() {
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .currentAndNextTwo, currentIndex: 1, unitCount: 5), [1, 2, 3])
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .currentAndNextTwo, currentIndex: 4, unitCount: 5), [4])
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .currentUnit, currentIndex: 2, unitCount: 5), [2])
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .wholeCourse, currentIndex: 2, unitCount: 3), [0, 1, 2])
        // Unknown or stale positions count as the first unit.
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .currentUnit, currentIndex: nil, unitCount: 5), [0])
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .currentUnit, currentIndex: 9, unitCount: 5), [0])
        XCTAssertEqual(DownloadWindow.unitIndices(scope: .currentUnit, currentIndex: 0, unitCount: 0), [])
    }

    func testSelectionFollowsTheChoiceAndTheCurrentUnit() {
        let ids = ["u1", "u2", "u3", "u4", "u5"]
        // No choice yet: the current unit's text, no recordings.
        XCTAssertEqual(
            DownloadWindow.selection(choice: nil, unitIds: ids, currentUnitKey: "u2"),
            DownloadSelection(text: .units(["u2"])))
        let choice = OfflineDownloadChoice(text: .currentAndNextTwo, audio: .currentUnit, voices: ["a"])
        XCTAssertEqual(
            DownloadWindow.selection(choice: choice, unitIds: ids, currentUnitKey: "u2"),
            DownloadSelection(text: .units(["u2", "u3", "u4"]), audio: .units(["u2"]), voices: ["a"]))
        // Completing a unit moves the window.
        XCTAssertEqual(
            DownloadWindow.selection(choice: choice, unitIds: ids, currentUnitKey: "u3"),
            DownloadSelection(text: .units(["u3", "u4", "u5"]), audio: .units(["u3"]), voices: ["a"]))
        let whole = OfflineDownloadChoice(text: .wholeCourse, audio: .wholeCourse, voices: ["a", "b"])
        XCTAssertEqual(
            DownloadWindow.selection(choice: whole, unitIds: ids, currentUnitKey: "u3"),
            DownloadSelection(text: .whole, audio: .whole, voices: ["a", "b"]))
        // An audio choice with no voice ticked downloads no recordings.
        XCTAssertEqual(
            DownloadWindow.selection(choice: OfflineDownloadChoice(text: .currentUnit, audio: .wholeCourse, voices: []), unitIds: ids, currentUnitKey: nil),
            DownloadSelection(text: .units(["u1"])))
    }

    // MARK: Journey Basics

    func testJourneyBasicsCountsInEveryWindow() {
        var m = manifest()
        m.sizes?.basicsBytes = 40
        m.sizes?.basicsAudioBytes = ["a": 20]
        XCTAssertEqual(DownloadSizes.text(manifest: m, scope: .currentUnit, currentIndex: 1), DownloadSize(bytes: 10_240))
        var here = OnDeviceContent()
        func audio(_ scope: DownloadScope, recordings: [UnitRecordingCount]? = nil) -> DownloadSize? {
            DownloadSizes.audio(
                manifest: m, voices: voices, ticked: ["a", "b"], scope: scope, currentIndex: 1, onDevice: here, recordings: recordings)
        }
        XCTAssertEqual(audio(.currentUnit), DownloadSize(bytes: 20 + 2 + 20))
        XCTAssertEqual(audio(.wholeCourse), DownloadSize(bytes: 1_500), "already in the voices' totals")
        here.basicsAudioShare = ["a": 0.5]
        XCTAssertEqual(audio(.currentUnit), DownloadSize(bytes: 20 + 2 + 10, approximate: true))
        here.basicsAudioShare = ["a": 1]
        XCTAssertEqual(audio(.currentUnit), DownloadSize(bytes: 22))
    }

    // MARK: Text

    func testTextWindowSumsIndexesAndTheWindowsUnits() {
        let m = manifest()
        XCTAssertEqual(DownloadSizes.text(manifest: m, scope: .currentAndNextTwo, currentIndex: 1), DownloadSize(bytes: 10_000 + 200 + 300 + 400))
        XCTAssertEqual(DownloadSizes.text(manifest: m, scope: .currentUnit, currentIndex: 1), DownloadSize(bytes: 10_200))
        // Near the end the window is shorter.
        XCTAssertEqual(DownloadSizes.text(manifest: m, scope: .currentAndNextTwo, currentIndex: 4), DownloadSize(bytes: 10_500))
    }

    func testTextWholeCourseAddsEveryUnitAndTheThemeLessons() {
        XCTAssertEqual(
            DownloadSizes.text(manifest: manifest(), scope: .wholeCourse, currentIndex: 2),
            DownloadSize(bytes: 10_000 + 1_500 + 7))
    }

    func testTextLeavesOutWhatIsAlreadyOnTheDevice() {
        let onDevice = OnDeviceContent(indexes: true, unitText: ["u2"], themeLessons: true)
        XCTAssertEqual(
            DownloadSizes.text(manifest: manifest(), scope: .currentAndNextTwo, currentIndex: 1, onDevice: onDevice),
            DownloadSize(bytes: 300 + 400))
        XCTAssertEqual(
            DownloadSizes.text(manifest: manifest(), scope: .wholeCourse, currentIndex: 1, onDevice: onDevice),
            DownloadSize(bytes: 1_500 - 200))
        let all = OnDeviceContent(indexes: true, unitText: ["u1", "u2", "u3", "u4", "u5"], themeLessons: true)
        XCTAssertEqual(DownloadSizes.text(manifest: manifest(), scope: .wholeCourse, currentIndex: 0, onDevice: all), DownloadSize(bytes: 0))
    }

    func testTextWithoutSizesHasNoFigure() {
        XCTAssertNil(DownloadSizes.text(manifest: manifest(sized: false), scope: .currentUnit, currentIndex: 0))
        XCTAssertNil(DownloadSizes.text(manifest: manifest(sized: false), scope: .wholeCourse, currentIndex: 0))
    }

    // MARK: Audio

    func testAudioWindowCountsOnlyTheTickedVoices() {
        let m = manifest()
        XCTAssertEqual(
            DownloadSizes.audio(manifest: m, voices: voices, ticked: ["a"], scope: .currentAndNextTwo, currentIndex: 0),
            DownloadSize(bytes: 10 + 20 + 30))
        XCTAssertEqual(
            DownloadSizes.audio(manifest: m, voices: voices, ticked: ["a", "b"], scope: .currentAndNextTwo, currentIndex: 0),
            DownloadSize(bytes: 60 + 6))
        XCTAssertEqual(
            DownloadSizes.audio(manifest: m, voices: voices, ticked: ["b"], scope: .currentUnit, currentIndex: 3),
            DownloadSize(bytes: 4))
        XCTAssertEqual(
            DownloadSizes.audio(manifest: m, voices: voices, ticked: [], scope: .wholeCourse, currentIndex: 0),
            DownloadSize(bytes: 0))
    }

    func testAudioWholeCourseIsEachTickedVoicesTotal() {
        XCTAssertEqual(
            DownloadSizes.audio(manifest: manifest(), voices: voices, ticked: ["b"], scope: .wholeCourse, currentIndex: 0),
            DownloadSize(bytes: 500))
        XCTAssertEqual(
            DownloadSizes.audio(manifest: manifest(), voices: voices, ticked: ["a", "b"], scope: .wholeCourse, currentIndex: 0),
            DownloadSize(bytes: 1_500))
    }

    func testAudioLeavesOutRecordingsAlreadyOnTheDevice() {
        let onDevice = OnDeviceContent(unitAudio: ["a": ["u1", "u2"]], voiceShare: ["a": 0.25, "b": 1])
        XCTAssertEqual(
            DownloadSizes.audio(manifest: manifest(), voices: voices, ticked: ["a"], scope: .currentAndNextTwo, currentIndex: 0, onDevice: onDevice),
            DownloadSize(bytes: 30))
        // Part of a voice on the device: an estimate by the share of its recordings there.
        XCTAssertEqual(
            DownloadSizes.audio(manifest: manifest(), voices: voices, ticked: ["a", "b"], scope: .wholeCourse, currentIndex: 0, onDevice: onDevice),
            DownloadSize(bytes: 750, approximate: true))
    }

    func testAudioWithoutUnitSizesIsApproximatedFromTheVoiceTotal() {
        let m = manifest(sized: false)
        // Three of five units of voice a's 1000 bytes.
        XCTAssertEqual(
            DownloadSizes.audio(manifest: m, voices: voices, ticked: ["a"], scope: .currentAndNextTwo, currentIndex: 0),
            DownloadSize(bytes: 600, approximate: true))
        XCTAssertEqual(
            DownloadSizes.audio(manifest: m, voices: voices, ticked: ["a"], scope: .wholeCourse, currentIndex: 0),
            DownloadSize(bytes: 1_000))
        // No voice totals either: no figure, and nothing throws.
        let silent = [AudioVoiceEntry(id: "a", name: "Setareh")]
        XCTAssertNil(DownloadSizes.audio(manifest: m, voices: silent, ticked: ["a"], scope: .currentUnit, currentIndex: 0))
        XCTAssertNil(DownloadSizes.audio(manifest: m, voices: [], ticked: ["a"], scope: .wholeCourse, currentIndex: 0))
    }

    // MARK: Copy

    func testFormat() {
        XCTAssertNil(DownloadSizes.format(nil))
        XCTAssertEqual(DownloadSizes.format(DownloadSize(bytes: 0)), "Already on this device")
        XCTAssertEqual(DownloadSizes.format(DownloadSize(bytes: 1_200)), "1 KB")
        XCTAssertEqual(DownloadSizes.format(DownloadSize(bytes: 17_662_164)), "17.7 MB")
        XCTAssertEqual(DownloadSizes.format(DownloadSize(bytes: 230_600_000)), "231 MB")
        XCTAssertEqual(DownloadSizes.format(DownloadSize(bytes: 12_400_000, approximate: true)), "about 12 MB")
    }

    func testOptionsCarryTheExactCopyAndSizes() {
        let info = DownloadSizingInfo(manifest: manifest(), voices: voices, currentIndex: 0)
        let content = DownloadChoiceOptions.content(info)
        XCTAssertEqual(content.map { $0.label }, ["Current unit and next 2 units", "Current unit only", "Whole Course"])
        XCTAssertEqual(content.map { $0.subtext }, [
            "updates as you complete units, removing old course data from device",
            "updates as you complete units, removing old course data from device",
            nil,
        ])
        XCTAssertEqual(content.map { $0.size }, ["11 KB", "10 KB", "12 KB"])
        let audio = DownloadChoiceOptions.audio(info, ticked: ["b"])
        XCTAssertEqual(audio.map { $0.size }, ["1 KB", "1 KB", "1 KB"])
        XCTAssertEqual(DownloadChoiceOptions.content(nil).map { $0.size }, [nil, nil, nil])
        XCTAssertEqual(DownloadChoiceOptions.contentTitle, "Download Course Content?")
        XCTAssertEqual(
            DownloadChoiceOptions.contentBody,
            "Downloading course content will allow you to do lessons offline but will take up some additional storage space on your device")
    }

    func testInitialVoicesAreSavedElsePreferredElseTheDefault() {
        XCTAssertEqual(DownloadChoiceOptions.initialVoices(saved: nil, preferred: nil, voices: voices), ["a"])
        XCTAssertEqual(DownloadChoiceOptions.initialVoices(saved: nil, preferred: "b", voices: voices), ["b"])
        XCTAssertEqual(DownloadChoiceOptions.initialVoices(saved: ["b", "gone"], preferred: "a", voices: voices), ["b"])
        XCTAssertEqual(DownloadChoiceOptions.initialVoices(saved: [], preferred: "gone", voices: voices), ["a"])
        XCTAssertEqual(DownloadChoiceOptions.initialVoices(saved: nil, preferred: nil, voices: []), [])
    }

    func testUpdateSizeCountsTheSavedChoice() {
        let info = DownloadSizingInfo(manifest: manifest(), voices: voices, currentIndex: 0)
        XCTAssertEqual(DownloadChoiceOptions.updateSize(info, choice: nil), DownloadSize(bytes: 10_100))
        let choice = OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["a"])
        XCTAssertEqual(DownloadChoiceOptions.updateSize(info, choice: choice), DownloadSize(bytes: 10_110))
        XCTAssertNil(DownloadChoiceOptions.updateSize(DownloadSizingInfo(manifest: manifest(sized: false), voices: voices), choice: choice))
        XCTAssertEqual(DownloadChoiceOptions.updateSizeLine(DownloadSize(bytes: 31_200_000)), "Download size: 31.2 MB")
        XCTAssertNil(DownloadChoiceOptions.updateSizeLine(nil))
    }

    func testUpdateAudioLeavesOutRecordingsAlreadyOnTheDevice() {
        let info = DownloadSizingInfo(manifest: manifest(), voices: voices, currentIndex: 0)
        let choice = OfflineDownloadChoice(text: .currentUnit, audio: .currentAndNextTwo, voices: ["a"])
        // Units 1 to 3, voice a: 10 + 20 + 30 bytes if every recording had to be fetched.
        XCTAssertEqual(DownloadChoiceOptions.updateSize(info, choice: choice), DownloadSize(bytes: 10_160))
        // The window's lessons name only recordings the device holds: the text is unchanged and the audio is nothing.
        let held = ["u1", "u2", "u3"].map { UnitRecordingCount(unitId: $0, voice: "a", total: 4, missing: 0) }
        XCTAssertEqual(DownloadChoiceOptions.updateSize(info, choice: choice, recordings: held), DownloadSize(bytes: 10_100))
        // One recording of unit 2 changed: only that share of the unit is counted.
        var changed = held
        changed[1].missing = 1
        XCTAssertEqual(
            DownloadChoiceOptions.updateSize(info, choice: choice, recordings: changed), DownloadSize(bytes: 10_105, approximate: true))
        // Everything missing counts in full and stays exact.
        let none = held.map { UnitRecordingCount(unitId: $0.unitId, voice: "a", total: 4, missing: 4) }
        XCTAssertEqual(DownloadChoiceOptions.updateSize(info, choice: choice, recordings: none), DownloadSize(bytes: 10_160))
    }

    func testUpdateAudioCountsOnlyTickedVoicesAndFallsBackToAnApproximateEstimate() {
        let info = DownloadSizingInfo(manifest: manifest(), voices: voices, currentIndex: 0)
        let choice = OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["a", "b"])
        let counts = [
            UnitRecordingCount(unitId: "u1", voice: "a", total: 2, missing: 0),
            UnitRecordingCount(unitId: "u1", voice: "b", total: 2, missing: 2),
        ]
        XCTAssertEqual(DownloadChoiceOptions.updateSize(info, choice: choice, recordings: counts), DownloadSize(bytes: 10_101))
        // The lessons couldn't be read: the unit's audioBytes, marked approximate.
        XCTAssertEqual(
            DownloadChoiceOptions.updateSize(info, choice: choice, estimated: true), DownloadSize(bytes: 10_111, approximate: true))
        // A manifest without sizes still has no figure.
        XCTAssertNil(DownloadChoiceOptions.updateSize(
            DownloadSizingInfo(manifest: manifest(sized: false), voices: voices), choice: choice, recordings: counts, estimated: true))
    }

    // MARK: Policy and storage

    func testUpdatesDownloadSilentlyOnWiFiOnly() {
        XCTAssertEqual(UpdateDownloadPolicy.decide(firstDownload: false, network: .unmetered), .download)
        XCTAssertEqual(UpdateDownloadPolicy.decide(firstDownload: false, network: .metered), .ask)
        XCTAssertEqual(UpdateDownloadPolicy.decide(firstDownload: false, network: .unknown), .ask)
        XCTAssertEqual(UpdateDownloadPolicy.decide(firstDownload: false, network: .offline), .wait)
        // A first download never asks.
        XCTAssertEqual(UpdateDownloadPolicy.decide(firstDownload: true, network: .metered), .download)
    }

    func testChoicesAreSavedPerCourseOnTheDevice() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "download-choice-\(UUID().uuidString)"))
        let store = UserDefaultsDownloadChoiceStore(defaults: defaults)
        XCTAssertNil(store.choice(courseCode: "fa"))
        let choice = OfflineDownloadChoice(text: .wholeCourse, audio: .currentUnit, voices: ["a"])
        store.save(choice, courseCode: "fa")
        XCTAssertEqual(store.choice(courseCode: "fa"), choice)
        XCTAssertNil(store.choice(courseCode: "ja"))
        // A dismissed audio modal leaves the content choice alone.
        store.save(OfflineDownloadChoice(text: .currentUnit), courseCode: "ja")
        XCTAssertEqual(store.choice(courseCode: "ja")?.audio, nil)
    }
}
