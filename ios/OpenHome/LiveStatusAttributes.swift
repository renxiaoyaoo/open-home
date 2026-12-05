import ActivityKit
import Foundation

struct OpenHomeStatusAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let title: String
        let state: String
        let detail: String?
        let progress: Double?
        let expectedEnd: Date?
        let startedAt: Date?

        init(title: String, state: String, detail: String?, progress: Double?, expectedEnd: Date?, startedAt: Date? = nil) {
            self.title = title; self.state = state; self.detail = detail
            self.progress = progress; self.expectedEnd = expectedEnd; self.startedAt = startedAt
        }
    }

    let provider: ProviderID
    let resourceID: String
    let resourceName: String
}
