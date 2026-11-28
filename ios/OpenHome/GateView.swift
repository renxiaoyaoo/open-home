import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class GateViewModel {
    var resources: [GateResource] = []
    var isLoading = false
    var busyID: String?
    var message: String?
    var passwords: [String: GatePassword] = [:]
    private let provider: any GateProvider
    private var messageGeneration = 0

    init(provider: any GateProvider) {
        self.provider = provider
    }

    func discardDisplayedContent() {
        resources = []
        message = nil
        passwords = [:]
    }

    func load() async {
        guard !isLoading else { return }
        let revision = ModuleSessionState.revision
        guard !ModuleSessionState.isBlocked(.gate) else { discardDisplayedContent(); return }
        isLoading = true
        defer { isLoading = false }
        do {
            let value = try await provider.resources()
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.gate) else { discardDisplayedContent(); return }
            resources = value
            message = nil
        }
        catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch let error as APIError {
            if case .providerAuthenticationRequired = error { discardDisplayedContent() }
            loadFailed(error.localizedDescription)
        }
        catch is DecodingError { loadFailed("请更新 OpenHome 中心") }
        catch { loadFailed(error.localizedDescription) }
    }

    private func loadFailed(_ value: String) {
        messageGeneration += 1
        noticeKind = .error
        prominentNotice = false
        message = value
    }

    func open(_ resource: GateResource) async {
        guard busyID == nil else { return }
        OpenHomeUnlockFeedback.began()
        busyID = resource.id; defer { busyID = nil }
        let revision = ModuleSessionState.revision
        notify("\(resource.name)：正在开门…", prominent: true)
        do {
            let result = try await provider.open(resourceHandle: resource.handle, idempotencyKey: UUID().uuidString)
            guard revision == ModuleSessionState.revision else { return }
            guard result.ok else { throw APIError.server(status: 400, message: result.message) }
            OpenHomeUnlockFeedback.succeeded()
            notify("\(resource.name)：\(result.message.isEmpty ? "开门请求已确认" : result.message)", kind: .success, prominent: true)
        } catch {
            guard revision == ModuleSessionState.revision else { return }
            OpenHomeUnlockFeedback.failed()
            notify("\(resource.name)：\(error.localizedDescription)", kind: .error, prominent: true)
        }
    }

    func showPassword(_ resource: GateResource) async {
        guard busyID == nil else { return }
        busyID = resource.id; defer { busyID = nil }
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
        notify("密码已复制")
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
            let actual = value.first { $0.id == resource.id }?.selected
            if actual == selected { notify(selected ? "已加入常用门禁" : "已移出常用门禁", kind: .success) }
            else { notify(actual == true ? "厂商仍将此门禁列为常用" : "厂商未将此门禁加入常用") }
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
        Task { try? await Task.sleep(for: .seconds(prominent || kind == .error ? 6 : 3.5)); guard generation == messageGeneration else { return }; message = nil }
    }
}

struct GateView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: GateViewModel
    @State private var managingCommunity: String?
    @State private var sharingAccess = false

    init(provider: any GateProvider) { _model = State(initialValue: GateViewModel(provider: provider)) }

    var body: some View {
        Group {
            if model.isLoading && model.resources.isEmpty { ProgressView("正在读取门禁").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if model.resources.isEmpty {
                OpenHomeUnavailable(title: "还没有门禁", systemImage: "door.left.hand.closed", description: model.message, actionTitle: "重试") { Task { await model.load() } }
            }
            else {
                List {
                    ForEach(communities, id: \.name) { group in
                        Section {
                            if group.items.isEmpty {
                                Text("暂无常用").foregroundStyle(.secondary)
                            } else {
                                ForEach(group.items) { resource in
                                    gateButton(resource).listRowInsets(EdgeInsets())
                                }
                            }
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                OpenHomeResourceTitle(title: group.name)
                                Spacer()
                                Button("全部") { managingCommunity = group.name }.font(.body).textCase(nil)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .overlay(alignment: .bottom) { if let message = model.message { OpenHomeNotice(message: message, kind: model.noticeKind, prominent: model.prominentNotice).padding(16) } }
        .task { await model.load() }
        .refreshable { await model.load() }
        .toolbar {
            if appModel.connection?.mode == .center, !model.resources.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("临时通行", systemImage: "person.badge.key") { sharingAccess = true }
                }
            }
        }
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

    private func gateButton(_ resource: GateResource) -> some View {
        let shown = model.passwords[resource.id]
        let showsKey = resource.passwordSupported || shown != nil
        return HStack(alignment: .center, spacing: 12) {
            Button { Task { await model.open(resource) } } label: {
              HStack(spacing: 12) {
                if model.busyID == resource.id { ProgressView().frame(width: 32) }
                else { Image(systemName: "door.left.hand.open")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32) }
                Text(resource.name).font(.title2.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
              }
              .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busyID != nil)
            .accessibilityLabel("打开\(resource.name)")
            if let value = shown {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(value.password).font(.system(size: 28, weight: .semibold, design: .monospaced)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.6)
                    countdown(value.validUntil).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: showsKey ? 60 : 16))
        .overlay(alignment: .trailing) {
            if showsKey { keyButton(resource).padding(.trailing, 8) }
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
    }
    private func keyButton(_ resource: GateResource) -> some View {
        let shown = model.passwords[resource.id]
        return Button {
            if let value = shown { model.copy(value) }
            else { Task { await model.showPassword(resource) } }
        } label: {
            ZStack {
                Image(uiImage: GateSymbols.key).renderingMode(.template).opacity(shown == nil ? 1 : 0)
                Image(uiImage: GateSymbols.copy).renderingMode(.template).opacity(shown == nil ? 0 : 1)
            }
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SteadyButtonStyle())
        .accessibilityLabel(shown == nil ? "查看密码" : "复制密码")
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
                    Image(systemName: "door.left.hand.open")
                        .foregroundStyle(.secondary).frame(width: 28)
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
                    .font(.title3).foregroundStyle(resource.selected ? Color.openHomeGate : .secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .disabled(model.busyID != nil)
            .accessibilityLabel(resource.selected ? "取消常用" : "加入常用")
        }
    }
}

private enum GateSymbols {
    static let key = UIImage(systemName: "key", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular)) ?? UIImage()
    static let copy = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)) ?? UIImage()
}

private struct SteadyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private extension GateResource {
    var communityTitle: String {
        let value = communityName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "其他门禁" : value
    }
}

private extension Color { static let openHomeGate = Color(red: 0.604, green: 0.353, blue: 0.271) }

private struct GuestAccessManagementView: View {
    let doors: [GateResource]
    let client: APIClient
    @Environment(\.dismiss) private var dismiss
    @State private var selection: [String: Bool] = [:]
    @State private var grants: [GuestGrant] = []
    @State private var shareURL: URL?
    @State private var audit: [String: [GuestAuditEvent]] = [:]
    @State private var busy = false
    @State private var message: String?
    @State private var revoking: GuestGrant?
    @State private var durationMinutes = 90.0

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                Section {
                    ForEach(doors) { door in
                        Toggle(isOn: Binding(get: { selection[door.id] != nil }, set: { selected in
                            if selected { selection[door.id] = false } else { selection.removeValue(forKey: door.id) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(door.name)
                                if let community = door.communityName { Text(community).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .accessibilityIdentifier("guest-door-\(door.id)")
                        if selection[door.id] != nil {
                            Toggle("加入聚合大门", isOn: Binding(get: { selection[door.id] == true }, set: { selection[door.id] = $0 }))
                                .font(.subheadline)
                                .accessibilityLabel("\(door.name)，加入聚合大门")
                                .accessibilityIdentifier("guest-entrance-\(door.id)")
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("有效期", value: "\(durationMinutes / 60) 小时")
                        Slider(value: $durationMinutes, in: 60...180, step: 30) {
                            Text("有效期")
                        } minimumValueLabel: { Text("1 小时") } maximumValueLabel: { Text("3 小时") }
                        .accessibilityValue("\(durationMinutes / 60) 小时")
                        .accessibilityIdentifier("guest-duration")
                    }
                    Button("生成通行链接") { Task { await perform { try await create() } } }
                        .disabled(selection.isEmpty || busy)
                } header: { Text("新建通行") } footer: { Text("每扇门两次，可随时撤销。") }
                .disabled(busy)
                if let shareURL {
                    Section {
                        ShareLink("分享通行链接", item: shareURL)
                        Button("复制链接") { UIPasteboard.general.string = shareURL.absoluteString; message = "链接已复制" }
                    } footer: { Text("持有链接的人可在有效期内使用。") }.id("guest-share")
                }
                if let message { Section { Text(message).foregroundStyle(.secondary) } }
                if busy { Section { ProgressView().frame(maxWidth: .infinity) } }
                Section("通行记录") {
                    if grants.isEmpty { Text("暂无通行记录").foregroundStyle(.secondary) }
                    ForEach(grants) { grant in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack { Text(grant.stateLabel).font(.headline); Spacer(); Text(Date(timeIntervalSince1970: grant.createdAt / 1000), style: .time).foregroundStyle(.secondary) }
                            ForEach(grant.doors) { door in
                                LabeledContent(door.name + (door.entrance ? " · 大门" : "")) {
                                    Text("剩余 \(door.remaining) 次" + (door.uncertain ? " · 待确认" : "")).foregroundStyle(.secondary)
                                }
                            }
                            LabeledContent("有效期", value: "\(Double(grant.durationMinutes) / 60) 小时")
                            LabeledContent("到期", value: openHomeTimeText(grant.expiry)).foregroundStyle(.secondary)
                            Button("再次生成") { Task { await perform { try await create(templateGrantID: grant.id) } } }
                                .buttonStyle(.borderless).disabled(busy)
                                .accessibilityIdentifier("guest-regenerate-\(grant.id)")
                            HStack {
                                Button("审计日志") { Task { await perform { let response: Envelope<[GuestAuditEvent]> = try await client.get("guest-grants/\(grant.id)/audit"); audit[grant.id] = response.data } } }
                                Spacer()
                                if grant.state == "active", grant.expiry > .now { Button("立即失效", role: .destructive) { revoking = grant } }
                            }
                            .buttonStyle(.borderless).disabled(busy)
                            if let events = audit[grant.id] {
                                ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.label)
                                        Text(openHomeTimeText(Date(timeIntervalSince1970: event.at / 1000))).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }.padding(.vertical, 6)
                    }
                }
            }
            .onChange(of: shareURL) { _, value in if value != nil { proxy.scrollTo("guest-share", anchor: .top) } }
            }
            .navigationTitle("配送临时通行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .task { await perform { try await load() } }
            .refreshable { await perform { try await load() } }
            .confirmationDialog("撤销此通行？", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
                Button("立即失效", role: .destructive) {
                    guard let grant = revoking else { return }
                    Task { await perform { let _: Envelope<GuestGrant> = try await client.request("guest-grants/\(grant.id)", method: "DELETE"); try await load(); revoking = nil } }
                }
                Button("取消", role: .cancel) { revoking = nil }
            }
        }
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
    @MainActor private func create(templateGrantID: String? = nil) async throws {
        struct Choice: Encodable, Sendable { let id: String; let entrance: Bool }
        struct Body: Encodable, Sendable { let doors: [Choice]?; let durationMinutes: Int?; let templateGrantId: String? }
        let response: Envelope<GuestGrant> = try await client.send("guest-grants", method: "POST", body: Body(doors: templateGrantID == nil ? selection.map { Choice(id: $0.key, entrance: $0.value) } : nil, durationMinutes: templateGrantID == nil ? Int(durationMinutes) : nil, templateGrantId: templateGrantID))
        shareURL = response.data.shareURL; durationMinutes = Double(response.data.durationMinutes); selection = Dictionary(uniqueKeysWithValues: response.data.doors.map { ($0.id, $0.entrance) }); try await load()
    }
}
