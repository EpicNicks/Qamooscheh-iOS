import Foundation
import QModel
import QData

/// The server prefs a lesson reads and the text mode its settings save, through the course's `PrefsSync`
/// (Android LessonViewModel.serverPrefs / setScriptMode).
public enum LessonServerPrefsSync {
    /// The cached prefs, pulled once when nothing is cached yet; the defaults when neither is there.
    public static func read(_ sync: PrefsSync) async -> LessonServerPrefs {
        let cached = await sync.prefs
        if cached == nil { _ = try? await sync.sync() }
        guard let prefs = await sync.prefs else { return LessonServerPrefs() }
        return LessonServerPrefs(scriptMode: prefs.scriptMode, keyboardMode: prefs.keyboardMode, autoplayAudio: prefs.autoplayAudio)
    }

    /// Saves the text mode at once and sends it behind. A failed save (an error, or the server rejecting it) puts the
    /// old mode back; offline the edit stays pending in `PrefsSync` and is sent later.
    public static func saveScriptMode(_ mode: ScriptMode, sync: PrefsSync) async {
        guard let before = await sync.prefs, before.scriptMode != mode else { return }
        var failed = false
        do {
            let outcome = try await sync.update { $0.scriptMode = mode }
            if case .rejected = outcome { failed = true }
        } catch {
            failed = true
        }
        guard failed, let now = await sync.prefs, now.scriptMode == mode else { return }
        _ = try? await sync.update { $0.scriptMode = before.scriptMode }
    }
}
