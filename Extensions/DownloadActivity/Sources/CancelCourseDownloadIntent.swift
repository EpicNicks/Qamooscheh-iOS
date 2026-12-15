import AppIntents
import QActivity

/// The Live Activity's Cancel (Android `CourseDownloadCancelReceiver`). Compiled into the app and the widget extension;
/// as a LiveActivityIntent it runs in the app, which cancels the course's download until it is next opened.
struct CancelCourseDownloadIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Cancel"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Course")
    var courseCode: String

    @Parameter(title: "Version")
    var version: Int

    @Parameter(title: "Manifest")
    var manifestSha256: String

    init() {}

    init(courseCode: String, version: Int, manifestSha256: String) {
        self.courseCode = courseCode
        self.version = version
        self.manifestSha256 = manifestSha256
    }

    func perform() async throws -> some IntentResult {
        let code = courseCode
        let version = version
        let sha = manifestSha256
        await MainActor.run {
            CourseDownloadCancel.cancel(courseCode: code, version: version, manifestSha256: sha)
        }
        return .result()
    }
}
