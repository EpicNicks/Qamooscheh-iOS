import SwiftUI
import UIKit
import XCTest
import QFeatures
@testable import Qamooscheh

/// Every course download banner state. Extends ShellSnapshotTests so CI runs these in the snapshots job and uploads the PNGs
/// (coursedownloadbanner-*.png in App/Tests/__Snapshots__). UNVERIFIED visually: a person reviews the PNGs.
extension ShellSnapshotTests {
    func testCourseDownloadBannerLight() throws {
        try renderCourseDownloadBanner(rtl: false, name: "coursedownloadbanner-light", dark: false)
    }

    func testCourseDownloadBannerDark() throws {
        try renderCourseDownloadBanner(rtl: false, name: "coursedownloadbanner-dark", dark: true)
    }

    func testCourseDownloadBannerRtlLight() throws {
        try renderCourseDownloadBanner(rtl: true, name: "coursedownloadbanner-rtl-light", dark: false)
    }

    private func renderCourseDownloadBanner(rtl: Bool, name: String, dark: Bool) throws {
        let size = CGSize(width: 390, height: 700)
        let controller = UIHostingController(rootView: CourseDownloadBannerShowcase(rtl: rtl))
        controller.overrideUserInterfaceStyle = dark ? .dark : .light
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window: UIWindow
        if let scene = scene {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))

        let image = UIGraphicsImageRenderer(size: size).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try XCTUnwrap(image.pngData(), "PNG encoding failed")
        let file = dir.appendingPathComponent("\(name).png")
        try data.write(to: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertGreaterThan(data.count, 2000, "render looks blank")
    }
}
