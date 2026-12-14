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

    /// Saves the text mode at once and sends it behind. Any failure to save it (offline, the server rejecting it, an
    /// error) puts the old mode back, as Android `saveScriptMode` does (`applyPrefs(before)`); the edit is never left pending.
    public static func saveScriptMode(_ mode: ScriptMode, sync: PrefsSync) async {
        guard let before = await sync.prefs, before.scriptMode != mode else { return }
        await sync.updateOrRevert { $0.scriptMode = mode }
    }
}
