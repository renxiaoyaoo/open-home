import AVKit
import Observation
import SwiftUI
import UIKit

private struct LockDisplayCache: Codable { let devices: [LockDevice]; let selectedDeviceID: String; let detail: LockDetail }

@MainActor @Observable final class LockViewModel {
    enum RecordKind: String, CaseIterable, Identifiable { case dynamics = "锁具动态", security = "告警", operation = "操作记录"; var id: Self { self } }
    var devices: [LockDevice] = []; var selectedDeviceID = ""; var detail: LockDetail?
    var dynamics: [LockEvent] = []; var security: [LockEvent] = []; var operations: [LockEvent] = []; var captures: [LockCapture] = []
    var cursors: [RecordKind: String] = [:]; var captureCursor: String?; var temporaryPassword: LockTemporaryPassword?
    var isLoading = false; var hasFinishedInitialLoad = false; var loadingMore: String?; var isCreatingPassword = false; var message: String?; var notice: String?
    var cachedAt: Date?
    var refreshedAt: Date?
    private let provider: any LockProvider
    init(provider: any LockProvider) {
        self.provider = provider
        restoreCacheIfNeeded()
    }

    func discardDisplayedContent() {
        devices = []; selectedDeviceID = ""; detail = nil; dynamics = []; security = []; operations = []; captures = []; temporaryPassword = nil; message = nil; notice = nil
        cachedAt = nil; refreshedAt = nil; hasFinishedInitialLoad = true; DisplayCache.clear("lock")
    }

    func load() async {
        let revision = ModuleSessionState.revision
        guard !ModuleSessionState.isBlocked(.lock) else { discardDisplayedContent(); return }
        restoreCacheIfNeeded()
        guard !isLoading else { return }; isLoading = true
        defer { isLoading = false; if !Task.isCancelled { hasFinishedInitialLoad = true } }
        do {
            if devices.isEmpty { devices = try await provider.devices(); selectedDeviceID = devices.first?.id ?? "" }
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.lock) else { discardDisplayedContent(); return }
            guard !selectedDeviceID.isEmpty else { throw ProviderError.invalidResponse }
            async let nextDetail = provider.detail(deviceID: selectedDeviceID)
            async let nextDynamics = provider.dynamics(deviceID: selectedDeviceID, cursor: nil)
            async let nextSecurity = provider.securityLogs(deviceID: selectedDeviceID, cursor: nil)
            async let nextOperations = provider.operationLogs(deviceID: selectedDeviceID, cursor: nil)
            async let nextCaptures = provider.captures(deviceID: selectedDeviceID, cursor: nil)
            // Progressive first paint (12210141): detail renders as soon as it
            // arrives; records/captures fill in independently instead of the
            // slowest request blocking the whole tab. Auth failure on any
            // request still discards displayed content via the outer catch.
            let loadedDetail = try await nextDetail
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.lock) else { discardDisplayedContent(); return }
            detail = loadedDetail; cursors = [:]; captureCursor = nil; message = nil; cachedAt = nil; refreshedAt = Date()
            DisplayCache.save(LockDisplayCache(devices: devices, selectedDeviceID: selectedDeviceID, detail: loadedDetail), key: "lock")
            var firstFailure: String?
            func note(_ error: Error) throws {
                if error is CancellationError { throw error }
                if let urlError = error as? URLError, urlError.code == .cancelled { throw error }
                if let apiError = error as? APIError, case .providerAuthenticationRequired = apiError { throw error }
                if firstFailure == nil { firstFailure = error.localizedDescription }
            }
            do { let d = try await nextDynamics; dynamics = d.items; cursors[.dynamics] = d.nextCursor } catch { try note(error) }
            do { let s = try await nextSecurity; security = s.items; cursors[.security] = s.nextCursor } catch { try note(error) }
            do { let o = try await nextOperations; operations = o.items; cursors[.operation] = o.nextCursor } catch { try note(error) }
            do { let c = try await nextCaptures; captures = c.items; captureCursor = c.nextCursor } catch { try note(error) }
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.lock) else { discardDisplayedContent(); return }
            cursors = cursors.compactMapValues { $0 }
            message = firstFailure
        } catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch let error as APIError {
            if case .providerAuthenticationRequired = error { discardDisplayedContent() }
            message = error.localizedDescription
        }
        catch { message = error.localizedDescription }
        if pendingSelectReload {
            pendingSelectReload = false
            isLoading = false
            await load()
        }
    }
    // Restore synchronously at init so the first frame shows the cache
    // (or loading), never a flash of the empty state before .task runs.
    private func restoreCacheIfNeeded() {
        guard !ModuleSessionState.isBlocked(.lock), detail == nil,
              let cached = DisplayCache.load(LockDisplayCache.self, key: "lock") else { return }
        devices = cached.value.devices; selectedDeviceID = cached.value.selectedDeviceID; detail = cached.value.detail; cachedAt = cached.savedAt; refreshedAt = cached.savedAt
    }
    private var pendingSelectReload = false
    func select(_ id: String) async {
        // Task 431: cached data stays operable while a background refresh
        // runs; if a load is in flight, reload once it finishes instead
        // of refusing the tap.
        selectedDeviceID = id; detail = nil; dynamics = []; security = []; operations = []; captures = []; cursors = [:]; captureCursor = nil; temporaryPassword = nil
        if isLoading { pendingSelectReload = true } else { await load() }
    }
    func loadMore(_ kind: RecordKind) async {
        guard let cursor = cursors[kind], loadingMore == nil else { return }; loadingMore = kind.rawValue; defer { loadingMore = nil }
        do {
            let page: LockPage<LockEvent>
            switch kind { case .dynamics: page = try await provider.dynamics(deviceID: selectedDeviceID, cursor: cursor); case .security: page = try await provider.securityLogs(deviceID: selectedDeviceID, cursor: cursor); case .operation: page = try await provider.operationLogs(deviceID: selectedDeviceID, cursor: cursor) }
            let existing = Set(records(kind).map(\.id)); let additions = page.items.filter { !existing.contains($0.id) }; setRecords(kind, records(kind) + additions); cursors[kind] = additions.isEmpty || page.nextCursor == cursor ? nil : page.nextCursor; message = nil
        } catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch { message = error.localizedDescription }
    }
    func loadMoreCaptures() async {
        guard let cursor = captureCursor, loadingMore == nil else { return }; loadingMore = "captures"; defer { loadingMore = nil }
        do { let page = try await provider.captures(deviceID: selectedDeviceID, cursor: cursor); let existing = Set(captures.map(\.id)); let additions = page.items.filter { !existing.contains($0.id) }; captures += additions; captureCursor = additions.isEmpty || page.nextCursor == cursor ? nil : page.nextCursor; message = nil }
        catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch { message = error.localizedDescription }
    }
    func records(_ kind: RecordKind) -> [LockEvent] { switch kind { case .dynamics: dynamics; case .security: security; case .operation: operations } }
    private func setRecords(_ kind: RecordKind, _ value: [LockEvent]) { switch kind { case .dynamics: dynamics = value; case .security: security = value; case .operation: operations = value } }
    func copy(_ password: String) {
        UIPasteboard.general.string = password
        notice = "已复制"
        Task { try? await Task.sleep(for: .seconds(2.2)); if notice == "已复制" { notice = nil } }
    }
    func createPassword() async {
        guard !selectedDeviceID.isEmpty, !isCreatingPassword else { return }; isCreatingPassword = true; defer { isCreatingPassword = false }
        do { let value = try await provider.createTemporaryPassword(deviceID: selectedDeviceID); temporaryPassword = value; copy(value.password) }
        catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch { message = error.localizedDescription }
    }
}

struct LockView: View {
    private enum Page: String, CaseIterable, Identifiable { case security = "安防", captures = "抓拍相册"; var id: Self { self } }
    private enum Viewer: Identifiable { case image(URL), video(URL); var id: String { switch self { case .image(let url): "image:\(url)"; case .video(let url): "video:\(url)" } } }
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: LockViewModel; @State private var page = Page.security; @State private var recordKind = LockViewModel.RecordKind.dynamics; @State private var viewer: Viewer?
    init(provider: any LockProvider) { _model = State(initialValue: LockViewModel(provider: provider)) }
    var body: some View {
        Group {
            if let detail = model.detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: OpenHomeStyle.sectionSpacing) {
                        HStack {
                            OpenHomeResourceTitle(title: detail.name ?? model.devices.first(where: { $0.id == model.selectedDeviceID })?.name ?? "智能门锁", refreshedAt: model.refreshedAt)
                            Spacer()
                            if model.devices.count > 1 {
                                Menu { ForEach(model.devices) { device in Button(device.name) { Task { await model.select(device.id) } } } } label: { Image(systemName: "chevron.up.chevron.down") }
                                    .accessibilityLabel("选择门锁")
                            }
                        }
                        OpenHomePanel {
                            infoRow("Wi-Fi", detail.wifiName ?? "未知")
                            infoRow("信号", signalQuality(detail.wifiSignal), tone: statusTone(signalQuality(detail.wifiSignal)))
                            batteryRow("门锁电量", detail.battery)
                            batteryRow("猫眼电量", detail.cameraBattery)
                            infoRow("厂商更新时间", detail.batteryUpdatedAt.map { displayTime($0) } ?? "未知")
                        }
                        if let value = model.temporaryPassword {
                            OpenHomePanel {
                                LabeledContent("临时密码") { Text(value.password).font(.title2.monospaced().weight(.semibold)) }
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    let remaining = max(0, Int(value.expiresAt.timeIntervalSince(context.date)))
                                    infoRow("剩余有效时间", String(format: "%02d:%02d", remaining / 60, remaining % 60))
                                }
                                Button("复制密码", systemImage: "doc.on.doc") { model.copy(value.password) }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius))
                            }
                        }
                        Button { Task { await model.createPassword() } } label: {
                            Label(model.temporaryPassword == nil ? "查看密码" : "重新生成密码", systemImage: "key").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large).disabled(model.isCreatingPassword)
                        Picker("内容", selection: $page) { ForEach(Page.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                        if page == .security {
                            Picker("记录", selection: $recordKind) { ForEach(LockViewModel.RecordKind.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                            let records = model.records(recordKind)
                            if records.isEmpty { Text("暂无记录").foregroundStyle(.secondary).padding(.vertical, 24).frame(maxWidth: .infinity) }
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(records) { event in eventRow(event); Divider() }
                                if model.cursors[recordKind] != nil { ProgressView().frame(maxWidth: .infinity).task(id: "\(recordKind.id)|\(model.cursors[recordKind] ?? "")") { await model.loadMore(recordKind) } }
                            }
                        } else {
                            if model.captures.isEmpty { Text("暂无抓拍").foregroundStyle(.secondary).padding(.vertical, 24).frame(maxWidth: .infinity) }
                            else { captureGrid }
                            if model.captureCursor != nil { ProgressView().frame(maxWidth: .infinity).task(id: model.captureCursor) { await model.loadMoreCaptures() } }
                        }
                        if let message = model.message, !Self.isCancellation(message) { OpenHomeNotice(message: message, kind: .error) }
                    }.padding(OpenHomeStyle.pagePadding)
                }
                .background(Color.openHomeBackground)
            } else if model.isLoading || !model.hasFinishedInitialLoad { ProgressView("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { OpenHomeUnavailable(title: "暂无门锁", systemImage: "lock.shield", description: model.message, actionTitle: "重试") { Task { await model.load() } } }
        }
        .safeAreaInset(edge: .bottom) { if let notice = model.notice { OpenHomeNotice(message: notice, kind: .success).padding(OpenHomeStyle.pagePadding) } }
        .onChange(of: appModel.sessionRevision) { _, _ in model.discardDisplayedContent() }
        // Selected tab only, and 30s: one lock load is 5 parallel
        // center requests, so background polling starved other pages.
        .task(id: "\(scenePhase)-\(appModel.selectedModule == .lock)") {
            guard scenePhase == .active, appModel.selectedModule == .lock else { return }
            await model.load()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(30)); await model.load() }
        }
        .refreshable { await model.load() }.sheet(item: $viewer) { MediaViewer(item: $0) }
    }
    private func infoRow(_ title: String, _ value: String, monospaced: Bool = false, tone: Color = .secondary) -> some View {
        LabeledContent(title) {
            Text(value).font(monospaced ? .body.monospaced() : .body).multilineTextAlignment(.trailing).foregroundStyle(tone)
        }
    }
    private func batteryRow(_ title: String, _ raw: String?) -> some View {
        let digits = raw?.filter(\.isNumber)
        let percent = digits.flatMap(Int.init)
        return HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 12)
            if let percent {
                Text("\(percent)%").foregroundStyle(batteryTone(raw))
                ProgressView(value: min(max(Double(percent), 0), 100), total: 100)
                    .tint(batteryTone(raw))
                    .frame(width: 56)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }
    private static func isCancellation(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text == "canceled" || text == "cancelled"
    }
    private func eventRow(_ event: LockEvent) -> some View {
        Button { if let image = event.image { viewer = .image(image) } } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.content).font(.body).foregroundStyle(.primary).lineLimit(2)
                    Text(displayTime(event.time)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let image = event.image { captureImage(image).frame(width: 64, height: 48).clipShape(RoundedRectangle(cornerRadius: OpenHomeStyle.thumbnailCornerRadius, style: .continuous)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(event.image == nil)
    }
    private var captureGrid: some View {
        VStack(spacing: 10) {
            if model.captures.isEmpty { ContentUnavailableView("暂无抓拍", systemImage: "photo").frame(minHeight: 160) }
            else { LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) { ForEach(model.captures) { capture in Button { viewer = capture.video.map(Viewer.video) ?? .image(capture.image) } label: { VStack(alignment: .leading, spacing: 5) { ZStack { captureImage(capture.image); if capture.video != nil { Image(systemName: "play.fill").font(.headline).foregroundStyle(.white).padding(9).background(.black.opacity(0.55), in: Circle()) } }.aspectRatio(4 / 3, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: OpenHomeStyle.thumbnailCornerRadius, style: .continuous)); Text(capture.video == nil ? "照片" : "视频").font(.caption.bold()).foregroundStyle(.primary); Text(displayTime(capture.time)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) } }.buttonStyle(.plain) } } }
            if let cursor = model.captureCursor { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8).task(id: cursor) { await model.loadMoreCaptures() } }
        }
    }
    private func captureImage(_ url: URL) -> some View { RotatedCaptureImage(url: url) }
    private func displayTime(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "未知" }
        guard let date = openHomeDate(trimmed) else { return trimmed }
        return openHomeTimeText(date)
    }
    private func metric(_ label: String, _ value: String, _ symbol: String) -> some View { VStack(spacing: 5) { Image(systemName: symbol); Text(value).font(.headline); Text(label).font(.caption2).foregroundStyle(.white.opacity(0.7)) }.frame(maxWidth: .infinity) }
    private func signalQuality(_ value: String?) -> String {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "未知" }
        if raw.contains("优") || raw.contains("强") || raw.contains("好") || raw.lowercased().contains("good") { return "良好" }
        if raw.contains("中") || raw.contains("一般") || raw.lowercased().contains("fair") { return "一般" }
        if raw.contains("差") || raw.contains("弱") || raw.lowercased().contains("poor") { return "较弱" }
        let number = Double(raw.filter { $0.isNumber || $0 == "-" || $0 == "." })
        guard let number else { return "未知" }
        if number < 0 { return number >= -60 ? "良好" : number >= -75 ? "一般" : "较弱" }
        return number >= 70 ? "良好" : number >= 40 ? "一般" : "较弱"
    }

    private struct MediaViewer: View {
        let item: Viewer; @Environment(\.dismiss) private var dismiss
        var body: some View { NavigationStack { Group { switch item { case .image(let url): RotatedCaptureImage(url: url).padding(); case .video(let url): RotatedVideo(url: url) } }.background(.black).navigationTitle("抓拍").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } } } }
    }
}

private struct RotatedCaptureImage: View {
    let url: URL
    var body: some View {
        GeometryReader { proxy in
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFit()
                        .frame(width: proxy.size.height, height: proxy.size.width)
                        .rotationEffect(.degrees(90))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                } else if case .failure = phase {
                    Color.black.opacity(0.08).overlay { Image(systemName: "photo") }
                } else {
                    Color.black.opacity(0.06).overlay { ProgressView() }
                }
            }
        }.clipped()
    }
}

private struct RotatedVideo: View {
    let url: URL
    var body: some View {
        GeometryReader { proxy in
            VideoPlayer(player: AVPlayer(url: url))
                .frame(width: proxy.size.height, height: proxy.size.width)
                .rotationEffect(.degrees(90))
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(3 / 4, contentMode: .fit)
    }
}

private extension Color { static let openHomeLock = Color(red: 0.397, green: 0.438, blue: 0.333) }
