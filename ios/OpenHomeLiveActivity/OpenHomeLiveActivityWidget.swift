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
                    }.font(.caption).foregroundStyle(.secondary)
                } else if context.attributes.provider == .auto, let detail = context.state.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                progress(context.state)
            }.padding(.horizontal, 16).padding(.vertical, 12)
                .widgetURL(moduleURL(context.attributes))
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
                    percentage(context.state).font(.caption).monospacedDigit().frame(width: 50)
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
                if context.state.progress != nil {
                    percentage(context.state).monospacedDigit().font(.caption2).frame(width: 42)
                } else { Text(context.state.state.prefix(2)).font(.caption2) }
            } minimal: {
                Image(systemName: symbol(context.attributes))
            }.widgetURL(moduleURL(context.attributes))
        }
    }

    @ViewBuilder private func progress(_ state: OpenHomeStatusAttributes.ContentState) -> some View {
        if state.progress != nil {
            ZStack {
                ProgressView(value: min(max(state.progress ?? 0, 0), 1))
                    .tint(Color.openHomeAccent).scaleEffect(x: 1, y: 4).frame(height: 20).clipShape(Capsule())
                percentage(state).font(.caption2.weight(.semibold)).monospacedDigit()
                    .frame(width: 48).minimumScaleFactor(0.75)
                    .foregroundStyle(.white).background(.black.opacity(0.75), in: Capsule())
            }
        }
    }

    @ViewBuilder private func percentage(_ state: OpenHomeStatusAttributes.ContentState) -> some View {
        if let progress = state.progress {
            Text(min(max(progress, 0), 1), format: .percent.precision(.fractionLength(0)))
        }
    }

    private func moduleURL(_ attributes: OpenHomeStatusAttributes) -> URL? {
        URL(string: attributes.provider == .living ? "openhome://module/living" : "openhome://module/auto")
    }
    private func title(_ context: ActivityViewContext<OpenHomeStatusAttributes>) -> String {
        context.attributes.provider == .living ? context.state.detail ?? context.attributes.resourceName : context.attributes.resourceName
    }
    private func symbol(_ attributes: OpenHomeStatusAttributes) -> String { attributes.provider == .auto ? "car.side" : "washer" }
}
