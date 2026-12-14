import Foundation
import QDomain

/// Reads whether the device's media volume is too low to hear a recording (features.yaml listening-low-volume-warning).
/// iOS can read the output volume but not set it: the warning carries the system volume slider instead.
public protocol MediaVolumeReading: AnyObject {
    /// Under `Listening.lowVolumeFraction` of maximum, muted included.
    var isLow: Bool { get }
}

#if os(iOS)
import AVFoundation

/// The system output volume (`AVAudioSession.outputVolume`, 0...1).
public final class SystemMediaVolume: MediaVolumeReading {
    public init() {}

    public var isLow: Bool {
        let session = AVAudioSession.sharedInstance()
        // An inactive session can report a stale volume; the recording player sets the same category before it plays.
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        return Listening.isLowVolume(session.outputVolume)
    }
}
#endif

public enum SystemMediaVolumeSource {
    /// The device's volume where it can be read, else nil (never warns).
    public static var live: MediaVolumeReading? {
        #if os(iOS)
        return SystemMediaVolume()
        #else
        return nil
        #endif
    }
}
