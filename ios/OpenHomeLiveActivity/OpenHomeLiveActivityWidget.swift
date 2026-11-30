import ActivityKit
import SwiftUI
import WidgetKit

struct OpenHomeLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OpenHomeStatusAttributes.self) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: symbol(context.attributes))
                    Text(title(context)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(context.state.state).font(.caption).foregroundStyle(.secondary)
                }
                if let end = context.state.expectedEnd {
                    HStack {
                        Text("预计 \(end, format: .dateTime.hour().minute()) 结束")
                        Spacer()
                        Text(timerInterval: timerRange(ending: end), countsDown: true).monospacedDigit().multilineTextAlignment(.trailing)
                    }.font(.caption).foregroundStyle(.secondary)
                } else if context.attributes.provider == .auto, let detail = context.state.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                progress(context.state)
            }.padding(.horizontal, 16).padding(.vertical, 12)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: symbol(context.attributes)) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(title(context)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(context.state.state).font(.caption).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let end = context.state.expectedEnd {
                        Text(timerInterval: timerRange(ending: end), countsDown: true).monospacedDigit().font(.caption)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        progress(context.state)
                        if let end = context.state.expectedEnd {
                            Text("预计 \(end, format: .dateTime.hour().minute()) 结束").font(.caption).foregroundStyle(.secondary)
                        } else if context.attributes.provider == .auto, let detail = context.state.detail {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: symbol(context.attributes))
            } compactTrailing: {
                if let end = context.state.expectedEnd {
                    Text(timerInterval: timerRange(ending: end), countsDown: true).monospacedDigit().font(.caption2).frame(width: 50)
                } else { Text(context.state.state.prefix(2)).font(.caption2) }
            } minimal: {
                Image(systemName: symbol(context.attributes))
            }
        }
    }

    @ViewBuilder private func progress(_ state: OpenHomeStatusAttributes.ContentState) -> some View {
        if let start = state.startedAt, let end = state.expectedEnd, start < end {
            ProgressView(timerInterval: start...end, countsDown: false).labelsHidden().tint(.teal)
        } else if let progress = state.progress {
            ProgressView(value: min(max(progress, 0), 1)).tint(.teal)
        }
    }
    private func title(_ context: ActivityViewContext<OpenHomeStatusAttributes>) -> String {
        context.attributes.provider == .living ? context.state.detail ?? context.attributes.resourceName : context.attributes.resourceName
    }
    private func symbol(_ attributes: OpenHomeStatusAttributes) -> String { attributes.provider == .auto ? "car.side" : "washer" }
    private func timerRange(ending end: Date) -> ClosedRange<Date> { let now = Date(); return now...max(now, end) }
}
