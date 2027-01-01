import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class GateViewModel {
    var resources: [GateResource] = []
    var isLoading = false
    var hasFinishedInitialLoad = false
    var busyID: String?
    var openingID: String?
    var passwordBusyID: String?
    var openedAt: [String: Date] = [:]
    var failedAt: [String: Date] = [:]
    var message: String?
    var passwords: [String: GatePassword] = [:]
    var needsRelogin = false
    var cachedAt: Date?
    var refreshedAt: Date?
    private let provider: any GateProvider
    private var messageGeneration = 0

    init(provider: any GateProvider) {
        self.provider = provider
        restoreCacheIfNeeded()
    }

    func discardDisplayedContent() {
        resources = []
        message = nil
        passwords = [:]
        needsRelogin = false
        cachedAt = nil
        refreshedAt = nil
        hasFinishedInitialLoad = true
        DisplayCache.clear("gate")
        GateWidgetStore.clear()
    }

    func load() async {
        guard !isLoading else { return }
        let revision = ModuleSessionState.revision
        guard !ModuleSessionState.isBlocked(.gate) else { discardDisplayedContent(); return }
        restoreCacheIfNeeded()
        isLoading = true
        defer { isLoading = false; if !Task.isCancelled { hasFinishedInitialLoad = true } }
        do {
            let value = try await provider.resources()
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.gate) else { discardDisplayedContent(); return }
            resources = value
            cachedAt = nil
            refreshedAt = Date()
            DisplayCache.save(value, key: "gate")
            GateWidgetStore.saveGates(value)
            needsRelogin = false
            if !prominentNotice { message = nil }
        }
        catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch let error as APIError {
            if case .providerAuthenticationRequired = error {
                // Provider (SMS) session expired server-side; no auto
                // renewal exists. Keep the list, say exactly what to do.
                needsRelogin = true
                loadFailed("门禁账号登录已过期，请到连接管理重新登录")
            } else { loadFailed(error.localizedDescription) }
        }
        catch is DecodingError { loadFailed("请更新 OpenHome 中心") }
        catch { loadFailed(error.localizedDescription) }
    }

    // Restore synchronously at init so the first frame shows the cache
    // (or loading), never a flash of the empty state before .task runs.
    private func restoreCacheIfNeeded() {
        guard !ModuleSessionState.isBlocked(.gate), resources.isEmpty,
              let cached = DisplayCache.load([GateResource].self, key: "gate") else { return }
        resources = cached.value; cachedAt = cached.savedAt; refreshedAt = cached.savedAt
        GateWidgetStore.saveGates(cached.value)
    }

    private func loadFailed(_ value: String) {
        messageGeneration += 1
        noticeKind = .error
        prominentNotice = false
        message = value
    }

    func open(_ resource: GateResource) async {
        guard busyID == nil else { return }
        // Duplicate-tap guard (task 482, Ren: 好像没有防止多次点击):
        // busyID only covers the in-flight request; this shared
        // cooldown also stops repeat taps right after success and
        // taps racing the widget. A failure releases it for retry.
        guard GateWidgetStore.beginOpen(gateID: resource.id) else {
            OpenHomeUnlockFeedback.rejected()
            notify("已在打开\(resource.name)，请勿重复点按")
            return
        }
        // Press-down haptic already fired in GateCardPressStyle
        // (710 slice D); here just prime success haptics + latch.
        OpenHomeUnlockFeedback.prepare()
        failedAt.removeValue(forKey: resource.id)
        openingID = resource.id
        busyID = resource.id; defer { busyID = nil; openingID = nil }
        let revision = ModuleSessionState.revision
        message = nil
        do {
            let result = try await provider.open(resourceHandle: resource.handle, idempotencyKey: UUID().uuidString)
            guard revision == ModuleSessionState.revision else { return }
            guard result.ok else {
                if result.message.contains("登录") || result.message.contains("登陆") { needsRelogin = true }
                throw APIError.server(status: 400, message: needsRelogin ? "门禁账号登录已过期，请到连接管理重新登录" : result.message)
            }
            OpenHomeUnlockFeedback.succeeded()
            failedAt.removeValue(forKey: resource.id)
            openedAt[resource.id] = Date()
            GateWidgetStore.saveOutcome(gateID: resource.id, status: .success)
            // No 已开门 notice bar (task 538, Ren): the green
            // open-lock icon on the card is the opened feedback.
        } catch {
            guard revision == ModuleSessionState.revision else { return }
            OpenHomeUnlockFeedback.failed()
            failedAt[resource.id] = Date()
            GateWidgetStore.saveOutcome(gateID: resource.id, status: .failure)
            notify(error.localizedDescription, kind: .error, prominent: true)
        }
    }

    /// Lock icon state (Ren design feedback): open lock for 30
    /// seconds after a successful open, locked otherwise.
    func isOpened(_ resource: GateResource, at date: Date = Date()) -> Bool {
        guard let opened = openedAt[resource.id] else { return false }
        return date.timeIntervalSince(opened) < 30
    }

    /// Red failure state on the card for 30 seconds (task 703 slice
    /// B), mirroring the widget outcome window.
    func isFailed(_ resource: GateResource, at date: Date = Date()) -> Bool {
        guard let failed = failedAt[resource.id] else { return false }
        return date.timeIntervalSince(failed) < 30
    }

    /// Shared outcome published by the widget intent (task 752,
    /// Ren 2027-01-01: widget opening state must sync to the app,
    /// not only app -> widget). Same 30s window as the widget.
    func sharedState(_ resource: GateResource, at date: Date = Date()) -> GateCardState? {
        guard let outcome = GateWidgetStore.loadOutcome(), outcome.gateID == resource.id,
              date.timeIntervalSince(outcome.date) < 30 else { return nil }
        switch outcome.status {
        case .opening: return .opening
        case .success: return .success
        case .failure: return .failure
        }
    }

    func showPassword(_ resource: GateResource) async {
        guard busyID == nil, passwordBusyID == nil else { return }
        passwordBusyID = resource.id; defer { passwordBusyID = nil }
        let revision = ModuleSessionState.revision
        guard !ModuleSessionState.isBlocked(.gate) else { return }
        do {
            let value = try await provider.password(resourceHandle: resource.handle)
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.gate), value.validUntil > .now else { return }
            passwords[resource.id] = value
            copy(value)
            Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, value.validUntil.timeIntervalSinceNow))) }
                catch { return }
                if self?.passwords[resource.id] == value { self?.passwords.removeValue(forKey: resource.id) }
            }
        } catch { notify(error.localizedDescription) }
    }

    func copy(_ value: GatePassword) {
        guard value.validUntil > .now else {
            passwords = passwords.filter { $0.value.validUntil > .now }
            return
        }
        UIPasteboard.general.string = value.password
        notify("已复制")
    }

    func setFavorite(_ resource: GateResource, selected: Bool) async {
        guard resource.selected != selected, busyID == nil else { return }
        busyID = resource.id
        defer { busyID = nil }
        do {
            let revision = ModuleSessionState.revision
            let value = try await provider.setSelected(resourceHandle: resource.handle, selected: selected)
            guard revision == ModuleSessionState.revision else { discardDisplayedContent(); return }
            resources = value
            refreshedAt = Date()
            DisplayCache.save(value, key: "gate")
            GateWidgetStore.saveGates(value)
            let actual = value.first { $0.id == resource.id }?.selected
            if actual == selected { notify(selected ? "已加入常用" : "已移出常用", kind: .success) }
            else { notify(actual == true ? "仍为常用" : "未加入常用") }
        } catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch { await load(); notify(error.localizedDescription, kind: .error) }
    }
    var noticeKind: OpenHomeNotice.Kind = .neutral
    var prominentNotice = false
    private func notify(_ value: String, kind: OpenHomeNotice.Kind = .neutral, prominent: Bool = false) {
        messageGeneration += 1
        let generation = messageGeneration
        noticeKind = kind
        prominentNotice = prominent
        message = value
        UIAccessibility.post(notification: .announcement, argument: value)
        Task { try? await Task.sleep(for: .seconds(prominent || kind == .error ? 6 : 3.5)); guard generation == messageGeneration else { return }; message = nil }
    }
}

/// Whole-card press feedback (tasks 482/703, strengthened 710
/// slice D): the instant a finger lands the whole card floods with
/// brand yellow, takes a full-strength 4pt accent ring, shrinks to
/// 0.94 and fires a medium impact — visual + haptic together, not
/// on release. (The widget cannot use a custom ButtonStyle, so its
/// equivalent is the strengthened opening state flood + ring.)
private struct GateCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                    .fill(Color.openHomeBrandYellow.opacity(configuration.isPressed ? 0.55 : 0))
                    .overlay {
                        RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                            .strokeBorder(Color.openHomeAccent.opacity(configuration.isPressed ? 1 : 0), lineWidth: 4)
                    }
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .medium, intensity: 1), trigger: configuration.isPressed) { _, pressed in pressed }
    }
}

struct GateView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: GateViewModel
    @State private var managingCommunity: String?
    @State private var sharingAccess = false

    init(provider: any GateProvider) { _model = State(initialValue: GateViewModel(provider: provider)) }

    var body: some View {
        Group {
            if (model.isLoading || !model.hasFinishedInitialLoad) && model.resources.isEmpty { ProgressView("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if model.resources.isEmpty {
                OpenHomeUnavailable(title: "暂无门禁", systemImage: "door.left.hand.closed", description: model.message, actionTitle: "重试") { Task { await model.load() } }
            }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(Array(communities.enumerated()), id: \.element.name) { index, group in
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    OpenHomeResourceTitle(title: group.name, refreshedAt: index == 0 ? model.refreshedAt : nil)
                                    Spacer()
                                    Button("全部") { managingCommunity = group.name }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius))
                                }
                                if group.items.isEmpty { Text("暂无常用").foregroundStyle(.secondary) }
                                ForEach(group.items) { resource in gateButton(resource) }
                            }
                        }
                    }.padding(OpenHomeStyle.pagePadding)
                }
                .background(Color.openHomeBackground)
            }
        }
        .openHomePageBackground()
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                if let message = model.message { OpenHomeNotice(message: message, kind: model.noticeKind, prominent: model.prominentNotice) }
                if appModel.connection?.mode == .center, !model.resources.isEmpty {
                    // Compact secondary action (task 482, Ren: 临时门禁
                    // 太大): no longer a full-width prominent bar.
                    HStack {
                        Spacer(minLength: 0)
                        Button { sharingAccess = true } label: {
                            Label("临时门禁", systemImage: "person.badge.key")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 6)
                                .frame(minHeight: 38)
                        }
                        .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius))
                        Spacer(minLength: 0)
                    }
                }
            }.padding(OpenHomeStyle.pagePadding)
        }
        // Only the selected tab loads/polls: background tabs hammering
        // the center made the visible page crawl (build 7 report).
        .task(id: "\(scenePhase)-\(appModel.selectedModule == .gate)") {
            guard scenePhase == .active, appModel.selectedModule == .gate else { return }
            await model.load()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(20)); await model.load() }
        }
        .refreshable { await model.load() }
        .onChange(of: appModel.sessionRevision) { _, _ in model.discardDisplayedContent() }
        .sheet(isPresented: Binding(get: { managingCommunity != nil }, set: { if !$0 { managingCommunity = nil } })) {
            if let managingCommunity { GateManagementView(model: model, community: managingCommunity) }
        }
        .sheet(isPresented: $sharingAccess) {
            if let baseURL = appModel.connection?.centerURL {
                GuestAccessManagementView(doors: model.resources, client: APIClient(baseURL: baseURL, credential: { try ConnectionStore().centerToken() }))
            }
        }
    }

    private var communities: [(name: String, items: [GateResource])] {
        grouped(model.resources).map { group in
            let visible = group.items.filter(\.selected)
            return (name: group.name, items: visible)
        }
    }

    // Balanced gate card (task 482, Ren: app门禁卡片有点空旷失衡 /
    // 字体可以再稍大一点): lock medallion on the left, larger gate
    // name with the community as a subtitle filling the middle, and
    // the password action anchored on the right, instead of one name
    // floating in a wide bordered button.
    private func gateButton(_ resource: GateResource) -> some View {
        let shown = model.passwords[resource.id]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { Task { await model.open(resource) } } label: {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let shared = model.sharedState(resource, at: context.date)
                        let state: GateCardState = model.openingID == resource.id || shared == .opening ? .opening
                            : model.isOpened(resource, at: context.date) || shared == .success ? .success
                            : model.isFailed(resource, at: context.date) || shared == .failure ? .failure : .idle
                        HStack(spacing: 14) {
                            ZStack {
                                Circle()
                                    .fill(state.medallionColor)
                                    .frame(width: 54, height: 54)
                                if state == .opening { ProgressView() }
                                else {
                                    Image(systemName: state.symbol)
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(state.iconColor)
                                }
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(resource.name)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                Text(state.statusText ?? communityName(resource))
                                    .font(.subheadline.weight(state == .idle ? .regular : .semibold))
                                    .foregroundStyle(state == .idle ? Color.secondary : state.color)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: state == .success ? "checkmark.circle.fill" : state == .failure ? "xmark.circle.fill" : state == .opening ? "ellipsis.circle.fill" : "chevron.right")
                                .font(state == .idle ? .body.weight(.semibold) : .title3)
                                .foregroundStyle(state == .idle ? Color.secondary.opacity(0.6) : state.color)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, minHeight: 82)
                        .background {
                            RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                                .fill(Color.openHomeSurface)
                                .overlay {
                                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                                        .fill(state.tintColor.opacity(state.tintOpacity))
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                                        .strokeBorder(state.color.opacity(state == .idle ? 0 : 0.95), lineWidth: 3)
                                }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous))
                    }
                }
                .buttonStyle(GateCardPressStyle())
                .disabled(model.busyID != nil && model.busyID != resource.id)
                .accessibilityLabel("打开\(resource.name)")
                if resource.passwordSupported || shown != nil {
                    Button {
                        if let shown { model.copy(shown) }
                        else { Task { await model.showPassword(resource) } }
                    } label: {
                        ZStack {
                            if model.passwordBusyID == resource.id { ProgressView() }
                            else {
                                Image(systemName: shown == nil ? "key" : "doc.on.doc")
                                    .font(.title3)
                                    .foregroundStyle(shown == nil ? Color.primary : Color.openHomeAccent)
                            }
                        }
                        // Square (task 703 slice B): width == height ==
                        // the gate card's 82pt height.
                        .frame(width: 82, height: 82)
                        .background {
                            RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                                .fill(Color.openHomeSurface)
                                .overlay {
                                    RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous)
                                        .fill(Color.openHomeBrandYellow.opacity(shown == nil ? 0 : 0.45))
                                }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: GateCardState.cornerRadius, style: .continuous))
                    }
                    .buttonStyle(GateCardPressStyle())
                    .disabled(model.busyID != nil || (model.passwordBusyID != nil && model.passwordBusyID != resource.id))
                    .accessibilityLabel(shown == nil ? "查看密码" : "复制密码")
                }
            }
            if let shown {
                OpenHomePanel {
                    LabeledContent("门禁密码") { Text(shown.password).font(.title2.monospaced().weight(.semibold)) }
                    LabeledContent("剩余有效时间") { countdown(shown.validUntil) }
                }
            }
        }
    }
    private func countdown(_ date: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(date.timeIntervalSince(context.date)))
            Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
        }
    }

    private func grouped(_ resources: [GateResource]) -> [(name: String, items: [GateResource])] {
        var groups: [(name: String, items: [GateResource])] = []
        for resource in resources {
            let name = communityName(resource)
            if let index = groups.firstIndex(where: { $0.name == name }) { groups[index].items.append(resource) }
            else { groups.append((name: name, items: [resource])) }
        }
        return groups
    }

    private func communityName(_ resource: GateResource) -> String {
        let value = resource.communityName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "其他门禁" : value
    }
}

private struct GateManagementView: View {
    let model: GateViewModel
    let community: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(community) {
                    ForEach(allDoors) { resource in managementRow(resource) }
                }
            }
            .openHomeFormBackground()
            .environment(\.defaultMinListRowHeight, 52)
            .navigationTitle("全部门禁")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var scoped: [GateResource] { model.resources.filter { $0.communityTitle == community } }
    private var allDoors: [GateResource] {
        scoped.enumerated().sorted { left, right in
            if left.element.selected != right.element.selected { return left.element.selected }
            return left.offset < right.offset
        }.map(\.element)
    }

    private func managementRow(_ resource: GateResource) -> some View {
        HStack(spacing: 12) {
            Button { Task { await model.open(resource) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: model.isOpened(resource) ? "lock.open.fill" : "lock.fill")
                        .foregroundStyle(model.isOpened(resource) ? Color.green : Color.secondary).frame(width: 28)
                    Text(resource.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                    Spacer(minLength: 8)
                }
            }
            .buttonStyle(.plain)
            if model.busyID == resource.id { ProgressView().controlSize(.small) }
            Button {
                Task {
                    await model.setFavorite(resource, selected: !resource.selected)
                }
            } label: {
                Image(systemName: resource.selected ? "star.fill" : "star")
                    .font(.title3).foregroundStyle(resource.selected ? Color.openHomeAccent : .secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .disabled(model.busyID != nil)
            .accessibilityLabel(resource.selected ? "取消常用" : "加入常用")
        }
    }
}

private extension GateResource {
    var communityTitle: String {
        let value = communityName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "其他门禁" : value
    }
}

private struct GuestDoorSelection {
    var entrance = false
    var maxUses = 2
}

private struct GuestGrantDetails: View {
    let grant: GuestGrant
    var body: some View {
        LabeledContent("有效至", value: openHomeTimeText(grant.expiry)).font(.subheadline)
        ForEach(grant.doors) { door in
            HStack(alignment: .firstTextBaseline) {
                Text(door.name + (door.entrance ? " · 一起开" : ""))
                Spacer(minLength: 12)
                Text("剩余 \(door.remaining) / \(door.maxUses) 次").foregroundStyle(.secondary)
            }.font(.subheadline)
        }
    }
}

private struct GuestLinkResultView: View {
    let grant: GuestGrant
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: OpenHomeStyle.sectionSpacing) {
            Label("已生成", systemImage: "checkmark.circle.fill")
                .font(.title2.weight(.semibold)).foregroundStyle(.green)
            OpenHomePanel { GuestGrantDetails(grant: grant) }
            if let url = grant.shareURL {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制链接", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).openHomeProminent().buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
                .accessibilityIdentifier("guest-result-copy")
                .accessibilityLabel(copied ? "已复制" : "复制链接")
            }
        }
    }
}

private struct GuestGrantEditor: View {
    let doors: [GateResource]
    let client: APIClient
    // New temporary grants are picked from favorites only; regenerating an
    // existing grant keeps its doors even if one was un-favorited since.
    private var favorites: [GateResource] { doors.filter(\.selected) }
    @Environment(\.dismiss) private var dismiss
    @State private var selection: [String: GuestDoorSelection] = [:]
    @State private var durationMinutes = 90.0
    @State private var created: GuestGrant?
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OpenHomeStyle.sectionSpacing) {
                if let created { GuestLinkResultView(grant: created) }
                else {
                    Text("选择门禁").font(.headline)
                    OpenHomePanel {
                        if favorites.isEmpty {
                            Text("暂无收藏门禁，请先在门禁页收藏门禁，再新建临时门禁。")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 24)
                                .accessibilityIdentifier("guest-no-favorites")
                        }
                        ForEach(Array(favorites.enumerated()), id: \.element.id) { index, door in
                            Button {
                                if selection[door.id] == nil { selection[door.id] = GuestDoorSelection() }
                                else { selection.removeValue(forKey: door.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selection[door.id] == nil ? "circle" : "checkmark.circle.fill")
                                        .foregroundStyle(selection[door.id] == nil ? Color.secondary : Color.openHomeAccent)
                                        .font(.title2)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(door.name).foregroundStyle(.primary)
                                        if let community = door.communityName { Text(community).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer(minLength: 0)
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("选择\(door.name)")
                            .accessibilityValue(selection[door.id] == nil ? "未选择" : "已选择")
                            .accessibilityIdentifier("guest-door-\(door.id)")
                            if selection[door.id] != nil {
                                Stepper("可开 \(selection[door.id]!.maxUses) 次", value: Binding(get: { selection[door.id]?.maxUses ?? 2 }, set: { selection[door.id]?.maxUses = $0 }), in: 1...5)
                                    .accessibilityLabel("\(door.name)可开次数")
                                    .accessibilityIdentifier("guest-uses-\(door.id)")
                                if door.canAggregate {
                                    Toggle("加入大门一起开", isOn: Binding(get: { selection[door.id]?.entrance == true }, set: { selection[door.id]?.entrance = $0 }))
                                        .font(.subheadline)
                                        .accessibilityLabel("\(door.name)，加入大门一起开")
                                        .accessibilityIdentifier("guest-entrance-\(door.id)")
                                }
                            }
                            if index < favorites.count - 1 { Divider() }
                        }
                    }
                    OpenHomePanel {
                        LabeledContent("有效期", value: "\(durationMinutes / 60) 小时")
                        Slider(value: $durationMinutes, in: 60...180, step: 30) {
                            Text("有效期")
                        } minimumValueLabel: { Text("1 小时") } maximumValueLabel: { Text("3 小时") }
                        .accessibilityValue("\(durationMinutes / 60) 小时")
                        .accessibilityIdentifier("guest-duration")
                    }
                }
                if let error { OpenHomeNotice(message: error, kind: .error) }
            }.padding(OpenHomeStyle.pagePadding)
        }
        .background(Color.openHomeBackground)
        .safeAreaInset(edge: .bottom) {
            if created == nil {
                Button { Task { await create() } } label: {
                    HStack { if busy { ProgressView() }; Text("生成链接") }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).openHomeProminent().buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
                .disabled(selection.isEmpty || favorites.isEmpty || busy)
                .accessibilityIdentifier("guest-create").accessibilityLabel("生成链接")
                .padding(OpenHomeStyle.pagePadding).background(Color.openHomeSurface)
            }
        }
        .navigationTitle(created == nil ? "新建临时门禁" : "临时门禁")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if created != nil { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy) } } }
        .navigationBarBackButtonHidden(busy || created != nil)
        .interactiveDismissDisabled(busy)
        .disabled(busy)
    }
    @MainActor private func create() async {
        guard !busy, !selection.isEmpty else { return }
        busy = true; error = nil; defer { busy = false }
        struct Choice: Encodable, Sendable { let id: String; let entrance: Bool; let maxUses: Int }
        struct Body: Encodable, Sendable { let doors: [Choice]; let durationMinutes: Int }
        do {
            let response: Envelope<GuestGrant> = try await client.send("guest-grants", method: "POST", body: Body(doors: favorites.filter { selection[$0.id] != nil }.map { Choice(id: $0.id, entrance: selection[$0.id]!.entrance, maxUses: selection[$0.id]!.maxUses) }, durationMinutes: Int(durationMinutes)))
            created = response.data
        } catch { self.error = error.localizedDescription }
    }
}

private struct GuestAccessManagementView: View {
    let doors: [GateResource]
    let client: APIClient
    @Environment(\.dismiss) private var dismiss
    @State private var grants: [GuestGrant] = []
    @State private var creating = false
    @State private var created: GuestGrant?
    @State private var audit: [String: [GuestAuditEvent]] = [:]
    @State private var copiedID: String?
    @State private var expanded: Set<String> = []
    @State private var busy = false
    @State private var message: String?
    @State private var revoking: GuestGrant?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    Button { creating = true } label: { Label("新建临时门禁", systemImage: "plus").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).openHomeProminent().buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
                        .disabled(busy)
                    if let message { OpenHomeNotice(message: message, kind: .error) }
                    if busy && grants.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                    if grants.isEmpty, !busy { Text("暂无临时门禁").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24) }
                    ForEach(grants) { grant in
                        OpenHomePanel {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(grant.stateLabel).font(.headline).foregroundStyle(grant.state == "active" && grant.expiry > .now ? Color.green : Color.secondary)
                                    Text(openHomeTimeText(Date(timeIntervalSince1970: grant.createdAt / 1000)) + " 创建").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if grant.state == "active", grant.expiry > .now {
                                    Menu("更多", systemImage: "ellipsis") { Button("设为失效", role: .destructive) { revoking = grant } }
                                        .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
                                        .accessibilityLabel("临时门禁更多操作").accessibilityIdentifier("guest-more-\(grant.id)").disabled(busy)
                                }
                            }
                            GuestGrantDetails(grant: grant)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) { recordActions(grant) }.fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: 10) { recordActions(grant) }
                            }
                            .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large).disabled(busy)
                            Divider()
                            DisclosureGroup(isExpanded: Binding(get: { expanded.contains(grant.id) }, set: { open in
                                if open {
                                    expanded.insert(grant.id)
                                    Task { await perform { let response: Envelope<[GuestAuditEvent]> = try await client.get("guest-grants/\(grant.id)/audit"); try await load(); audit[grant.id] = response.data } }
                                } else { expanded.remove(grant.id) }
                            })) {
                                ForEach(Array((audit[grant.id] ?? []).enumerated()), id: \.offset) { _, event in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(event.label)
                                        Text(openHomeTimeText(Date(timeIntervalSince1970: event.at / 1000))).font(.caption).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                                }
                            } label: { Text("操作记录").frame(minHeight: 44) }
                            .font(.subheadline).tint(.secondary).accessibilityIdentifier("guest-audit-\(grant.id)")
                        }
                        .accessibilityElement(children: .contain)
                    }
                }.padding(OpenHomeStyle.pagePadding)
            }
            .background(Color.openHomeBackground)
            .navigationTitle("临时门禁").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !creating && created == nil {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy) }
                    if busy { ToolbarItem(placement: .topBarLeading) { ProgressView() } }
                }
            }
            .interactiveDismissDisabled(busy)
            .task { await perform { try await load() } }
            .refreshable { await perform { try await load() } }
            .navigationDestination(isPresented: $creating) { GuestGrantEditor(doors: doors, client: client) }
            .onChange(of: creating) { _, value in if !value { Task { await perform { try await load() } } } }
            .navigationDestination(isPresented: Binding(get: { created != nil }, set: { if !$0 { created = nil } })) {
                if let grant = created {
                    ScrollView { GuestLinkResultView(grant: grant).padding(OpenHomeStyle.pagePadding) }
                        .background(Color.openHomeBackground)
                        .navigationTitle("临时门禁").navigationBarTitleDisplayMode(.inline)
                        .navigationBarBackButtonHidden(true)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { created = nil } } }
                }
            }
            .confirmationDialog("让链接失效？", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
                Button("确认失效", role: .destructive) {
                    guard let grant = revoking else { return }
                    Task { await perform { let _: Envelope<GuestGrant> = try await client.request("guest-grants/\(grant.id)", method: "DELETE"); try await load(); if expanded.contains(grant.id) { let events: Envelope<[GuestAuditEvent]> = try await client.get("guest-grants/\(grant.id)/audit"); audit[grant.id] = events.data }; revoking = nil } }
                }
                Button("取消", role: .cancel) { revoking = nil }
            }
        }
    }
    @ViewBuilder private func recordActions(_ grant: GuestGrant) -> some View {
        if grant.canCopy, grant.expiry > .now {
            Button(copiedID == grant.id ? "已复制" : "复制链接", systemImage: "doc.on.doc") { Task { await copy(grant) } }
                .accessibilityIdentifier("guest-copy-\(grant.id)")
        }
        Button("再次生成链接") { Task { await regenerate(grant) } }
            .accessibilityIdentifier("guest-regenerate-\(grant.id)")
    }
    @MainActor private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; message = nil; defer { busy = false }
        do { try await action() } catch { message = error.localizedDescription }
    }
    @MainActor private func load() async throws {
        let response: Envelope<[GuestGrant]> = try await client.get("guest-grants")
        grants = response.data
    }
    @MainActor private func regenerate(_ grant: GuestGrant) async {
        await perform {
            struct Body: Encodable, Sendable { let templateGrantId: String }
            let response: Envelope<GuestGrant> = try await client.send("guest-grants", method: "POST", body: Body(templateGrantId: grant.id))
            try await load(); created = response.data
        }
    }
    @MainActor private func copy(_ grant: GuestGrant) async {
        await perform {
            struct Link: Decodable, Sendable { let shareURL: URL }
            let response: Envelope<Link> = try await client.get("guest-grants/\(grant.id)")
            UIPasteboard.general.string = response.data.shareURL.absoluteString
            copiedID = grant.id
        }
    }

}
