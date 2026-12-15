import SwiftUI
import QDesign
import QFeatures
import QData
import GoogleSignIn

@main
struct QamooschehApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // w3 (reconcile with w2's app-scoped coordinator on merge; keep one): course downloads on the background session.
    private let courseDownloads: CourseDownloadCoordinator

    private let auth: AuthEnvironment

    private let onboarding: OnboardingEnvironment

    private let lessons: LessonEnvironment

    private let appEnvironment: AppEnvironment

    /// The app's one course download coordinator (course download items w2-w5 hook in `CourseDownloadsWiring`).
    private let downloads: AppCourseDownloads?
    private let downloadAlerts: CourseDownloadAlerts // w5-download-alert: finished/failed notification observer

    /// Bumped on sign-out or an expired session; recreates the gates so they read the cleared session and show login.
    @State private var sessionEpoch = 0

    init() {
        ScriptFonts.registerBundledFonts()
        // w3 (reconcile with w2 on merge): a job kept from an earlier launch resumes, reattaching to its transfers.
        let courseDownloads = CourseDownloadCoordinator.background()
        courseDownloads.resumeIfNeeded()
        self.courseDownloads = courseDownloads
        let baseURL = URL(string: "https://api.parsling.com")!
        let clientHeader = "ios/0.1.0"
        let google = LiveGoogleSignInProvider.fromInfoPlist()
        google?.configure()
        let auth = AuthEnvironment.live(baseURL: baseURL, clientHeader: clientHeader, google: google)
        self.auth = auth
        self.onboarding = OnboardingEnvironment.live(baseURL: baseURL, clientHeader: clientHeader, store: auth.store)
        // One offline queue and flusher for lessons and the Stow flow, so a queued result is never sent twice.
        let sharedQueue = SharedOfflineQueue.live(baseURL: baseURL, clientHeader: clientHeader, store: auth.store)
        let appEnvironment = AppEnvironment.live(
            baseURL: baseURL, clientHeader: clientHeader, sessions: auth.store, flushQueue: sharedQueue.flush)
        self.appEnvironment = appEnvironment
        self.downloads = CourseDownloadsWiring.make(path: appEnvironment.path)
        // The loader plans every route (cursor lessons, practice, checkpoints, stories, remixes) on the course version on disk,
        // and reads and saves the lesson's server prefs through the course's PrefsSync. The grader is the placeholder (nothing
        // graded on device) until M1 picks the runtime. Submit goes through the real offline queue.
        let currentUserId = appEnvironment.currentUserId
        let makePrefsSync = appEnvironment.makePrefsSync
        let pinnedCourse = appEnvironment.pinnedCourse
        let fetchBootstrap = appEnvironment.bootstrap
        let loader = LiveLessonSetupLoader.live(
            baseURL: baseURL, clientHeader: clientHeader, store: auth.store, pinnedCourse: pinnedCourse,
            position: { (try? await fetchBootstrap())?.position },
            prefs: {
                guard let uid = await currentUserId(), !uid.isEmpty,
                      let course = try? await pinnedCourse() else { return nil }
                return makePrefsSync(uid, course.code)
            },
            preferredVoice: { code in
                guard let uid = await currentUserId() else { return nil }
                return await makePrefsSync(uid, code).prefs?.preferredVoice
            })
        var lessonEnvironment = LessonEnvironment.live(
            baseURL: baseURL, clientHeader: clientHeader, store: auth.store, loader: loader,
            onCheckpointSubmitted: { response in CheckpointRefresh.announce(response) })
        sharedQueue.install(into: &lessonEnvironment)
        lessonEnvironment.vowelMarksOffer = appEnvironment.displayPrefs.map(VowelMarksOfferSource.sync)
        // A submitted lesson moves the cursor (and may clear a stowed lesson): tell the Learn tab.
        let submitLesson = lessonEnvironment.submit
        lessonEnvironment.submit = { userId, session in
            let result = try await submitLesson(userId, session)
            LessonSubmitRefresh.announce(result, session: session)
            return result
        }
        self.lessons = lessonEnvironment
        // w4-live-activity: the course download Live Activity. w2 merge: pass the app-scoped coordinator, drop the stand-in.
        CourseDownloadLiveActivity.observe(CourseDownloadLiveActivity.standInCoordinator())
        self.downloadAlerts = MainActor.assumeIsolated { CourseDownloadAlerts.live(coordinator: CourseDownloadAlerts.placeholderCoordinator()) } // w5: w2's merge passes the app-scoped coordinator here
    }

    var body: some Scene {
        WindowGroup {
            AuthGate(environment: auth) {
                OnboardingGate(environment: onboarding) {
                    RootTabView(
                        lessons: lessons, app: appEnvironment, onboarding: onboarding.service, downloads: downloads,
                        onSignedOut: { sessionEpoch += 1 })
                }
            }
            .id(sessionEpoch)
            .onOpenURL { url in _ = GIDSignIn.sharedInstance.handle(url) }
            .lowStorageAlert()
        }
    }
}
