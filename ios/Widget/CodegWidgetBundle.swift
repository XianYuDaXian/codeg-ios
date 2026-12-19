import ActivityKit
import ActivityKit
import SwiftUI
import WidgetKit

// Widget target Info.plist needs NSSupportsLiveActivities = YES.
// This extension does not register a push token and sends nothing.
@main
struct CodegWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodegLiveActivityWidget()
    }
}

struct CodegLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CodegActivityAttributes.self) { context in
            CodegLockScreenView(context: context)
                .widgetURL(CodegActivityLink.url(
                    sessionId: context.attributes.sessionId,
                    serverId: context.attributes.serverId,
                    turnId: context.state.turnId
                ))
        } dynamicIsland: { context in
            let link = CodegActivityLink.url(
                sessionId: context.attributes.sessionId,
                serverId: context.attributes.serverId,
                turnId: context.state.turnId
            )
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("Codeg")
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(CodegActivityState.compact(for: context.state.activityState))
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    CodegActivityStatusText(context: context)
                }
            } compactLeading: {
                Image(systemName: CodegActivityState.symbol(for: context.state.activityState))
            } compactTrailing: {
                Text(context.isStale
                    ? "Old"
                    : CodegActivityState.compact(for: context.state.activityState))
            } minimal: {
                Image(systemName: context.isStale
                    ? "clock"
                    : CodegActivityState.symbol(for: context.state.activityState))
            }
            .widgetURL(link)
        }
    }
}

private struct CodegLockScreenView: View {
    let context: ActivityViewContext<CodegActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Codeg")
                    .font(.headline)
                Spacer()
                Text(CodegActivityState.compact(for: context.state.activityState))
                    .font(.subheadline)
            }
            CodegActivityStatusText(context: context)
        }
        .padding(.horizontal, 2)
    }
}

private struct CodegActivityStatusText: View {
    let context: ActivityViewContext<CodegActivityAttributes>

    var body: some View {
        if context.isStale {
            Text("Out of date — open Codeg to refresh")
                .font(.caption)
        } else if showsTimer {
            Text(timerInterval: timerRange, countsDown: false)
                .font(.title3.monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(CodegActivityState.title(for: context.state.activityState))
                .font(.caption)
        }
    }

    private var showsTimer: Bool {
        let state = context.state.activityState
        return state == CodegActivityState.running || state == CodegActivityState.waiting
    }

    private var timerRange: ClosedRange<Date> {
        let start = Date(timeIntervalSince1970: context.state.updatedAt / 1000)
        let begin = min(start, Date())
        return begin...begin.addingTimeInterval(24 * 60 * 60)
    }
}
