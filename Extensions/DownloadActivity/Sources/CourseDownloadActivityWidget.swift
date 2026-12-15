import ActivityKit
import QActivity
import SwiftUI
import WidgetKit

@main
struct DownloadActivityBundle: WidgetBundle {
    var body: some Widget {
        CourseDownloadActivityWidget()
    }
}

/// The course download on the Lock Screen and in the Dynamic Island (Android's ongoing notification): the title, the
/// size and files, a progress bar and Cancel. Tapping it opens the app.
struct CourseDownloadActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CourseDownloadActivityAttributes.self) { context in
            CourseDownloadLockScreenView(attributes: context.attributes, state: context.state)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.down.circle")
                        .font(.title2)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    CourseDownloadCancelButton(attributes: context.attributes)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    CourseDownloadProgress(state: context.state)
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle")
                    .accessibilityLabel(Text(CourseDownloadActivityText.title))
            } compactTrailing: {
                CourseDownloadRing(state: context.state)
            } minimal: {
                CourseDownloadRing(state: context.state)
            }
        }
    }
}

struct CourseDownloadLockScreenView: View {
    let attributes: CourseDownloadActivityAttributes
    let state: CourseDownloadActivityContent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(state.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                CourseDownloadCancelButton(attributes: attributes)
            }
            CourseDownloadProgress(state: state)
        }
        .padding(16)
    }
}

/// The size and files line, then the bar: running without a figure until the total is known.
struct CourseDownloadProgress: View {
    let state: CourseDownloadActivityContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let text = state.text {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if state.isIndeterminate {
                ProgressView()
                    .progressViewStyle(.linear)
            } else {
                ProgressView(value: state.fraction)
                    .progressViewStyle(.linear)
            }
        }
    }
}

struct CourseDownloadRing: View {
    let state: CourseDownloadActivityContent

    var body: some View {
        if state.isIndeterminate {
            Image(systemName: "arrow.down")
                .accessibilityLabel(Text(CourseDownloadActivityText.title))
        } else {
            ProgressView(value: state.fraction)
                .progressViewStyle(.circular)
                .accessibilityLabel(Text(state.text ?? CourseDownloadActivityText.title))
        }
    }
}

struct CourseDownloadCancelButton: View {
    let attributes: CourseDownloadActivityAttributes

    var body: some View {
        Button(intent: CancelCourseDownloadIntent(
            courseCode: attributes.courseCode, version: attributes.courseVersion,
            manifestSha256: attributes.manifestSha256)) {
            Text(CourseDownloadActivityText.cancel)
        }
        .buttonStyle(.bordered)
    }
}
