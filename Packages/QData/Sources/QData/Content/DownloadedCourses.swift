import Foundation
import QModel

/// Which versions of a course are whole on this device (each version's `.complete` marker holds its manifest hash).
public enum DownloadedCourses {
    /// True when `course`'s version can be opened on this device (its base is on disk; see `ContentStoreKeys.completeMarker`).
    public static func isDownloaded(_ course: CourseRef, store: ContentFileStore) -> Bool {
        ContentStoreKeys.isComplete(store, courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256)
    }

    /// The newest complete version of `code` below `version`, or nil when none is on disk.
    public static func newest(code: String, below version: Int, store: ContentFileStore) -> CourseRef? {
        var candidate = version - 1
        while candidate >= 0 {
            let key = ContentStoreKeys.completeMarker(courseCode: code, version: candidate)
            if let data = try? store.read(key), let sha = String(data: data, encoding: .utf8), !sha.isEmpty {
                return CourseRef(code: code, version: candidate, manifestSha256: sha)
            }
            candidate -= 1
        }
        return nil
    }

    /// The version a lesson plays from (Android ContentRepository.contentCourse): the pin when it is downloaded,
    /// else the newest complete older version, else the pin.
    public static func contentCourse(_ pinned: CourseRef, store: ContentFileStore) -> CourseRef {
        if isDownloaded(pinned, store: store) { return pinned }
        return newest(code: pinned.code, below: pinned.version, store: store) ?? pinned
    }
}
