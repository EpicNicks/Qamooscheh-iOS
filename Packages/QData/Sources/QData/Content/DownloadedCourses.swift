import Foundation
import QModel

/// Which versions of a course can be used on this device (see `ContentStoreKeys.isUsable`).
public enum DownloadedCourses {
    /// True when `course`'s version can be opened on this device: its base is on disk and, when an older version is
    /// on the device too (an update), the plan's selection is in as well.
    public static func isDownloaded(_ course: CourseRef, store: ContentFileStore) -> Bool {
        ContentStoreKeys.isUsable(store, courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256)
    }

    /// The newest usable version of `code` below `version`, or nil when none is on disk. A version whose base is in
    /// but whose update is not whole is passed over for an older one; the oldest version on the device is usable once
    /// its base is in.
    public static func newest(code: String, below version: Int, store: ContentFileStore) -> CourseRef? {
        var lowest: CourseRef?
        var candidate = version - 1
        while candidate >= 0 {
            let key = ContentStoreKeys.completeMarker(courseCode: code, version: candidate)
            if let data = try? store.read(key), let sha = String(data: data, encoding: .utf8), !sha.isEmpty {
                let ref = CourseRef(code: code, version: candidate, manifestSha256: sha)
                if ContentStoreKeys.hasUsableMarker(store, courseCode: code, version: candidate, manifestSha256: sha) { return ref }
                lowest = ref
            }
            candidate -= 1
        }
        return lowest
    }

    /// The version a lesson plays from (Android ContentRepository.contentCourse): the pin when it is usable, else the
    /// newest usable older version, else the pin.
    public static func contentCourse(_ pinned: CourseRef, store: ContentFileStore) -> CourseRef {
        if isDownloaded(pinned, store: store) { return pinned }
        return newest(code: pinned.code, below: pinned.version, store: store) ?? pinned
    }
}
