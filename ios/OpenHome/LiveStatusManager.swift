import ActivityKit
import Foundation

@MainActor
final class LiveStatusManager {
    private let registrar: (any LiveActivityRegistrar)?
    private var tokenTasks: [String: Task<Void, Never>] = [:]
    private var stateTasks: [String: Task<Void, Never>] = [:]
    private var pushToStartTask: Task<Void, Never>?
    private var activityUpdatesTask: Task<Void, Never>?
    private var registeredPushToStartToken: Data?
    private var watchedKeys: Set<String> = []
    private var watchAttemptAt: [String: Date] = [:]

    init(registrar: (any LiveActivityRegistrar)? = nil) {
        self.registrar = registrar
        guard registrar != nil else { return }
        // Push-to-start: register this device's push-to-start token so the
        // server cron can remotely start the dryer/vehicle island while
        // the app is closed, and observe activityUpdates so a remotely
        // started activity's update token is registered for later
        // update/end pushes. Existing activities (e.g. started remotely
        // while the app was terminated) are picked up here on launch.
        for activity in Activity<OpenHomeStatusAttributes>.activities {
            observePushToken(for: activity)
        }
        pushToStartTask = Task { [weak self] in
            for await token in Activity<OpenHomeStatusAttributes>.pushToStartTokenUpdates {
                await self?.registerPushToStart(token)
            }
        }
        activityUpdatesTask = Task { [weak self] in
            for await activity in Activity<OpenHomeStatusAttributes>.activityUpdates {
                self?.observePushToken(for: activity)
            }
        }
    }
    deinit {
        for task in tokenTasks.values { task.cancel() }
        for task in stateTasks.values { task.cancel() }
        pushToStartTask?.cancel()
        activityUpdatesTask?.cancel()
    }

    private func registerPushToStart(_ token: Data) async {
        guard let registrar, token != registeredPushToStartToken else { return }
        // The token stream may not re-emit after a failed upload (e.g.
        // server not deployed yet), so retry a few times before giving up
        // until the next launch or token rotation.
        for attempt in 0..<3 {
            do {
                try await registrar.registerPushToStart(pushToken: token)
                registeredPushToStartToken = token
                return
            } catch {
                if attempt < 2 { try? await Task.sleep(for: .seconds(30)) }
            }
        }
    }

    // Tell the server which dryer/vehicle resource to monitor for this
    // device. Called on every status refresh; deduplicated here, with a
    // 5-minute backoff after failures so a not-yet-deployed server is not
    // hit on every poll.
    func watch(provider: ProviderID, resourceID: String, resourceName: String) async {
        guard let registrar else { return }
        let key = "\(provider.rawValue)|\(resourceID)|\(resourceName)"
        guard !watchedKeys.contains(key) else { return }
        if let attempted = watchAttemptAt[key], Date().timeIntervalSince(attempted) < 5 * 60 { return }
        watchAttemptAt[key] = Date()
        do {
            try await registrar.watch(provider: provider, resourceID: resourceID, resourceName: resourceName)
            watchedKeys.insert(key)
        } catch {}
    }

    func removeWatch(provider: ProviderID) async {
        watchedKeys = watchedKeys.filter { !$0.hasPrefix("\(provider.rawValue)|") }
        watchAttemptAt = watchAttemptAt.filter { !$0.key.hasPrefix("\(provider.rawValue)|") }
        await registrar?.removeWatch(provider: provider)
    }

    func start(attributes: OpenHomeStatusAttributes, state: OpenHomeStatusAttributes.ContentState) async throws -> String {
        if let activity = Activity<OpenHomeStatusAttributes>.activities.first(where: { $0.attributes.provider == attributes.provider && $0.attributes.resourceID == attributes.resourceID }) {
            await activity.update(.init(state: state, staleDate: state.expectedEnd))
            observePushToken(for: activity)
            return activity.id
        }
        let activity = try Activity.request(attributes: attributes, content: .init(state: state, staleDate: state.expectedEnd), pushType: registrar == nil ? nil : .token)
        observePushToken(for: activity)
        return activity.id
    }

    @discardableResult
    func update(activityID: String, state: OpenHomeStatusAttributes.ContentState) async -> Bool {
        guard let activity = Activity<OpenHomeStatusAttributes>.activities.first(where: { $0.id == activityID }) else {
            tokenTasks.removeValue(forKey: activityID)?.cancel()
            return false
        }
        await activity.update(.init(state: state, staleDate: state.expectedEnd))
        observePushToken(for: activity)
        return true
    }

    func end(activityID: String, state: OpenHomeStatusAttributes.ContentState) async {
        guard let activity = Activity<OpenHomeStatusAttributes>.activities.first(where: { $0.id == activityID }) else { return }
        await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .immediate)
        tokenTasks.removeValue(forKey: activityID)?.cancel()
        stateTasks.removeValue(forKey: activityID)?.cancel()
        await registrar?.unregister(activityID: activityID)
    }

    func end(provider: ProviderID, resourceID: String? = nil, state: OpenHomeStatusAttributes.ContentState) async {
        for activity in Activity<OpenHomeStatusAttributes>.activities where activity.attributes.provider == provider && (resourceID == nil || activity.attributes.resourceID == resourceID) {
            await end(activityID: activity.id, state: state)
        }
    }

    private func observePushToken(for activity: Activity<OpenHomeStatusAttributes>) {
        guard let registrar else { return }
        if tokenTasks[activity.id] == nil {
            tokenTasks[activity.id] = Task {
                for await token in activity.pushTokenUpdates {
                    try? await registrar.register(activityID: activity.id, provider: activity.attributes.provider, resourceID: activity.attributes.resourceID, pushToken: token)
                }
            }
        }
        if stateTasks[activity.id] == nil {
            stateTasks[activity.id] = Task { [weak self] in
                for await state in activity.activityStateUpdates {
                    // User dismissed the island, or it ended: drop the
                    // server registration so cron stops pushing updates to
                    // a dead activity. The watch's started marker stays
                    // until the episode ends, so cron does not immediately
                    // push-to-start it again against the user's dismissal.
                    if state == .dismissed || state == .ended {
                        await registrar.unregister(activityID: activity.id)
                        self?.tokenTasks.removeValue(forKey: activity.id)?.cancel()
                        self?.stateTasks.removeValue(forKey: activity.id)?.cancel()
                        return
                    }
                }
            }
        }
    }
}
