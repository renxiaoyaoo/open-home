import Observation
import SwiftUI

private struct DryerDisplayCache: Codable { let snapshot: DryerSnapshot; let programs: [DryerProgram] }

@MainActor
@Observable
final class DryerViewModel {
    var snapshot: DryerSnapshot?
    var programs: [DryerProgram] = []
    var programGroup = "日常程序"
    var showsAllPrograms = false
    var scheduledStart = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: .now) ?? .now
    var parameterValues: [String: Int] = [:]
    var programPresentation: DryerProgram?
    var isLoading = false
    var hasFinishedInitialLoad = false
    var isOperating = false
    var message: String?
    var cachedAt: Date?
    var refreshedAt: Date?
    private let provider: any DryerProvider
    private let liveStatus: LiveStatusManager
    private var refreshInFlight = false

    var refreshInterval: Duration {
        switch snapshot?.state { case .running, .paused, .scheduled: return .seconds(5); default: return .seconds(30) }
    }
    var selectedProgram: DryerProgram? {
        if let programPresentation, programPresentation.value == snapshot?.programID { return programPresentation }
        return programs.first { $0.value == snapshot?.programID && ($0.group != "DIY" || snapshot?.programName == $0.name) }
    }
    var visiblePrograms: [DryerProgram] {
        let values = programs.filter { $0.group == programGroup }
        guard !showsAllPrograms, programGroup != "DIY" else { return values }
        let common = programGroup == "日常程序" ? [2, 43, 42, 26] : [6, 0, 14, 15]
        return common.compactMap { id in values.first { $0.value == id } }
    }
    var canChangeProgram: Bool {
        guard !isOperating else { return false }
        switch snapshot?.state { case .running, .scheduled: return false; default: return snapshot?.state != .off }
    }

    init(provider: any DryerProvider, liveStatus: LiveStatusManager? = nil) {
        self.provider = provider; self.liveStatus = liveStatus ?? LiveStatusManager()
        restoreCacheIfNeeded()
    }

    func discardDisplayedContent() { snapshot = nil; programs = []; message = nil; cachedAt = nil; refreshedAt = nil; hasFinishedInitialLoad = true; DisplayCache.clear("living") }

    func refresh(showLoading: Bool = true) async {
        let revision = ModuleSessionState.revision
        guard !ModuleSessionState.isBlocked(.living) else { discardDisplayedContent(); return }
        restoreCacheIfNeeded()
        guard !refreshInFlight, !isOperating else { return }
        refreshInFlight = true
        if showLoading { isLoading = true }
        defer { refreshInFlight = false; if showLoading { isLoading = false }; if !Task.isCancelled { hasFinishedInitialLoad = true } }
        do {
            // 12210141: first load fetches programs concurrently with the
            // snapshot instead of serially after it.
            async let nextPrograms: [DryerProgram]? = programs.isEmpty ? (try? await provider.programs()) : nil
            let value = try await provider.snapshot()
            guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.living) else { discardDisplayedContent(); return }
            if value.programID != snapshot?.programID { programPresentation = nil }
            snapshot = value; parameterValues = value.parameters; message = nil; cachedAt = nil; refreshedAt = Date()
            DisplayCache.save(DryerDisplayCache(snapshot: value, programs: programs), key: "living")
            await updateLiveStatus(value)
            if let available = await nextPrograms {
                guard revision == ModuleSessionState.revision, !ModuleSessionState.isBlocked(.living) else { discardDisplayedContent(); return }
                programs = available
                DisplayCache.save(DryerDisplayCache(snapshot: value, programs: available), key: "living")
                if let latest = snapshot { await updateLiveStatus(latest) }
            }
        } catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch let error as APIError {
            if case .providerAuthenticationRequired = error { discardDisplayedContent() }
            message = error.localizedDescription
        }
        catch { message = error is URLError ? "无法连接 OpenHome" : error.localizedDescription }
    }
    // Restore synchronously at init so the first frame shows the cache
    // (or loading), never a flash of the empty state before .task runs.
    private func restoreCacheIfNeeded() {
        guard !ModuleSessionState.isBlocked(.living), snapshot == nil,
              let cached = DisplayCache.load(DryerDisplayCache.self, key: "living") else { return }
        snapshot = cached.value.snapshot; programs = cached.value.programs; parameterValues = cached.value.snapshot.parameters; cachedAt = cached.savedAt; refreshedAt = cached.savedAt
    }
    func select(_ program: DryerProgram) async {
        guard canChangeProgram else { return }
        parameterValues = defaultParameters(program)
        programPresentation = program
        guard await operate(operation: { try await provider.selectProgram(program) }) else { programPresentation = nil; return }
        await confirmProgram(program)
    }
    func configure(_ program: DryerProgram, parameters: [String: Int]) async -> Bool {
        guard canChangeProgram else { return false }
        let succeeded = await operate { try await provider.configureProgram(program, parameters: parameters) }
        if succeeded { programPresentation = program; parameterValues = parameters; await confirmProgram(program) }
        return succeeded
    }
    func togglePower() async { await operate { try await provider.setPower(snapshot?.state == .off) } }
    func primaryAction() async {
        switch snapshot?.state { case .scheduled: await operate { try await provider.command(.cancelSchedule) }; case .running: await operate { try await provider.command(.pause) }; default: await operate { try await provider.command(.start) } }
    }
    func schedule() async {
        guard let program = selectedProgram else { return }
        let finish = expectedFinish(for: program) ?? .now
        let delay = max(1, Int(ceil(finish.timeIntervalSinceNow / 60)))
        await operate(extraDelay: .seconds(3)) { try await provider.command(.schedule(delayMinutes: delay)) }
    }
    func expectedFinish(for program: DryerProgram?) -> Date? {
        guard let program else { return nil }
        let calendar = Calendar.current; let now = Date(); let components = calendar.dateComponents([.hour, .minute], from: scheduledStart)
        var start = calendar.date(bySettingHour: components.hour ?? 23, minute: components.minute ?? 0, second: 0, of: now) ?? now
        if start <= now { start = calendar.date(byAdding: .day, value: 1, to: start) ?? start }
        return calendar.date(byAdding: .minute, value: duration(for: program), to: start)
    }
    func defaultParameters(_ program: DryerProgram) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: (program.parameters ?? []).compactMap { parameter in
            guard parameter.values.indices.contains(parameter.defaultIndex) else { return nil }
            return (parameter.property, parameter.values[parameter.defaultIndex].value)
        })
    }
    func duration(for program: DryerProgram) -> Int {
        program.minutes + ((parameterValues["dry_time_new"] ?? defaultParameters(program)["dry_time_new"]) ?? 0)
    }
    @discardableResult private func operate(extraDelay: Duration = .seconds(1), operation: () async throws -> Void) async -> Bool {
        guard !isOperating else { return false }
        isOperating = true; defer { isOperating = false }
        do { try await operation(); try? await Task.sleep(for: extraDelay); let value = try await provider.snapshot(); snapshot = value; message = nil; refreshedAt = Date(); await updateLiveStatus(value); return true }
        catch { message = error.localizedDescription; return false }
    }
    private func confirmProgram(_ program: DryerProgram) async {
        for _ in 0..<2 where snapshot?.programID != program.value {
            try? await Task.sleep(for: .seconds(1))
            if let value = try? await provider.snapshot() { snapshot = value; if !value.parameters.isEmpty { parameterValues = value.parameters } }
        }
        if snapshot?.programID != program.value { message = "设备未确认程序切换" }
    }
    private func updateLiveStatus(_ value: DryerSnapshot) async {
        // Keep the server watch current even while idle, so its cron can
        // push-to-start the island when drying begins with the app closed.
        await liveStatus.watch(provider: .living, resourceID: value.deviceID, resourceName: value.name)
        let active = value.state == .running || value.state == .scheduled || value.state == .paused
        let remaining = value.remainingMinutes.map { max(0, $0) }
        let total = max(remaining ?? 0, selectedProgram.map { duration(for: $0) } ?? 0)
        let progress = remaining.flatMap { total > 0 ? min(max(1 - Double($0) / Double(total), 0), 1) : nil }
        let end = value.state == .running ? value.expectedFinish : nil
        let start = end.map { $0.addingTimeInterval(TimeInterval(-total * 60)) }
        let state = OpenHomeStatusAttributes.ContentState(title: value.name, state: value.state.label, detail: value.programName, progress: progress, expectedEnd: end, startedAt: start)
        if active {
            _ = try? await liveStatus.start(attributes: .init(provider: .living, resourceID: value.deviceID, resourceName: value.name), state: state)
        } else {
            await liveStatus.end(provider: .living, resourceID: value.deviceID, state: state)
        }
    }
    func endLiveActivity() async {
        await liveStatus.end(provider: .living, state: .init(title: "干衣机", state: "已结束", detail: nil, progress: nil, expectedEnd: nil))
        await liveStatus.removeWatch(provider: .living)
    }
}

struct DryerView: View {
    @Environment(AppModel.self) private var appModel
    @State private var model: DryerViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmsPowerOff = false
    @State private var configuringProgram: DryerProgram?
    init(model: DryerViewModel) { _model = State(initialValue: model) }

    var body: some View {
        Group {
            if let value = model.snapshot {
                ScrollView {
                    VStack(alignment: .leading, spacing: OpenHomeStyle.sectionSpacing) {
                        OpenHomeResourceTitle(title: value.name, refreshedAt: model.refreshedAt)
                        OpenHomePanel {
                            infoRow("状态", value.state.label, tone: statusTone(value.state.label))
                            LabeledContent("剩余") {
                                digitalClock(value.remainingMinutes, blinking: value.state == .running || value.state == .paused || value.state == .scheduled)
                                    .font(.title2.weight(.medium)).monospacedDigit()
                            }
                            infoRow("程序", value.programName ?? "未选择程序")
                        }
                        HStack(spacing: 12) {
                            Button { if value.state == .off { Task { await model.togglePower() } } else { confirmsPowerOff = true } } label: {
                                Label(value.state == .off ? "开机" : "关机", systemImage: "power").frame(maxWidth: .infinity)
                            }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).disabled(model.isOperating)
                            Button { Task { await model.primaryAction() } } label: {
                                Label(actionTitle(value.state), systemImage: actionSymbol(value.state)).frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).openHomeProminent().buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).disabled(model.isOperating || value.state == .off)
                        }.controlSize(.large)
                        Text("程序").font(OpenHomeStyle.sectionTitleFont)
                        Picker("分类", selection: $model.programGroup) { ForEach(["日常程序", "特定材质", "DIY"], id: \.self) { Text($0).tag($0) } }
                            .pickerStyle(.segmented)
                            .onChange(of: model.programGroup) { _, _ in model.showsAllPrograms = false }
                        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) {
                            ForEach(model.visiblePrograms) { program in
                                let selected = program.value == model.snapshot?.programID && (program.group != "DIY" || program.name == model.snapshot?.programName)
                                programButton(program, selected: selected)
                            }
                        }
                        if model.programGroup != "DIY", model.programs.filter({ $0.group == model.programGroup }).count > 4 {
                            Button(model.showsAllPrograms ? "收起" : "更多") { model.showsAllPrograms.toggle() }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius))
                        }
                        if let selected = model.selectedProgram, selected.group == model.programGroup, !(selected.parameters ?? []).isEmpty, model.canChangeProgram {
                            Button("参数设置") { configuringProgram = selected }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius))
                        }
                        Text("预约").font(OpenHomeStyle.sectionTitleFont)
                        OpenHomePanel {
                            infoRow("程序", model.selectedProgram?.name ?? "请选择程序")
                            DatePicker("开始", selection: $model.scheduledStart, displayedComponents: .hourAndMinute).disabled(value.state == .scheduled || value.state == .running)
                            infoRow("预计完成", model.expectedFinish(for: model.selectedProgram)?.formatted(date: .omitted, time: .shortened) ?? "—")
                        }
                        Button { Task { await model.schedule() } } label: { Text(value.state == .scheduled ? "已预约" : "确认预约").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
                            .disabled(model.isOperating || value.state == .scheduled || model.selectedProgram == nil || value.state == .running || value.state == .off)
                        if let message = model.message { OpenHomeNotice(message: message, kind: .error) }
                    }.padding(OpenHomeStyle.pagePadding)
                }
                .background(Color.openHomeBackground)
            } else if model.isLoading || !model.hasFinishedInitialLoad { ProgressView("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { OpenHomeUnavailable(title: "暂无干衣机", systemImage: "washer", description: model.message, actionTitle: "重试") { Task { await model.refresh() } } }
        }
        .openHomePageBackground()
        .onChange(of: appModel.sessionRevision) { _, _ in model.discardDisplayedContent() }
        .refreshable { await model.refresh() }
        .confirmationDialog("关机？", isPresented: $confirmsPowerOff, titleVisibility: .visible) {
            Button("确认关机", role: .destructive) { Task { await model.togglePower() } }; Button("取消", role: .cancel) {}
        } message: { Text(model.snapshot?.state == .scheduled ? "关机会同时取消当前预约。" : "干衣机将停止运行。") }
        .sheet(item: $configuringProgram) { program in
            DryerProgramSettingsView(program: program, current: model.parameterValues.isEmpty ? model.defaultParameters(program) : model.parameterValues) { parameters in
                await model.configure(program, parameters: parameters)
            }
        }
    }

    private func programButton(_ program: DryerProgram, selected: Bool) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            Text(program.name).font(.body).lineLimit(1)
            Text("\(program.minutes) 分钟").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .padding(.horizontal, 12)
        return Group {
            if selected {
                Button { Task { await model.select(program) } } label: { label }.buttonStyle(.borderedProminent).openHomeProminent().buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).disabled(!model.canChangeProgram)
            } else {
                Button { Task { await model.select(program) } } label: { label }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).disabled(!model.canChangeProgram)
            }
        }
    }
    private func infoRow(_ title: String, _ value: String, tone: Color = .secondary) -> some View {
        LabeledContent(title) { Text(value).foregroundStyle(tone) }
    }
    private func digitalClock(_ minutes: Int?, blinking: Bool) -> some View {
        let value = max(0, minutes ?? 0); let hours = String(format: "%02d", value / 60); let remainder = String(format: "%02d", value % 60)
        return TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let bright = reduceMotion || !blinking || Int(context.date.timeIntervalSince1970 * 2) % 2 == 0
            HStack(spacing: 0) { Text(hours); Text(":").opacity(bright ? 1 : 0.18); Text(remainder) }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(hours) 小时 \(remainder) 分钟")
        }
    }
    private func actionTitle(_ state: DryerSnapshot.State) -> String { switch state { case .scheduled: "取消预约"; case .running: "暂停"; case .paused: "继续"; default: "启动" } }
    private func actionSymbol(_ state: DryerSnapshot.State) -> String { switch state { case .scheduled: "xmark"; case .running: "pause.fill"; default: "play.fill" } }

}

private struct DryerProgramSettingsView: View {
    let program: DryerProgram
    let apply: ([String: Int]) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selection: [String: Int]
    @State private var isApplying = false
    @State private var message: String?

    init(program: DryerProgram, current: [String: Int], apply: @escaping ([String: Int]) async -> Bool) {
        self.program = program; self.apply = apply; _selection = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) { Image(systemName: "slider.horizontal.3").font(.title2).foregroundStyle(Color.openHomeAccent); VStack(alignment: .leading, spacing: 2) { Text(program.name).font(.headline); Text("运行时长 \(duration) 分钟").font(.caption).foregroundStyle(.secondary) } }
                    if let description = program.description { Text(description).font(.subheadline).foregroundStyle(.secondary) }
                }
                ForEach(program.parameters ?? []) { parameter in
                    Section(parameter.name) {
                        Picker(parameter.name, selection: Binding(get: { selection[parameter.property] ?? defaultValue(parameter) }, set: { selection[parameter.property] = $0 })) {
                            ForEach(parameter.values) { option in Text(option.label).tag(option.value) }
                        }.pickerStyle(.inline).labelsHidden()
                        if let description = parameter.description { Text(description).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if let message { Section { Text(message).foregroundStyle(.red) } }
            }
            .openHomeFormBackground()
            .navigationTitle("参数设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(isApplying) }
                ToolbarItem(placement: .confirmationAction) { Button(isApplying ? "应用中…" : "应用") { Task { await submit() } }.disabled(isApplying) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var duration: Int { program.minutes + (selection["dry_time_new"] ?? 0) }
    private func defaultValue(_ parameter: DryerProgramParameter) -> Int { parameter.values.indices.contains(parameter.defaultIndex) ? parameter.values[parameter.defaultIndex].value : parameter.values.first?.value ?? 0 }
    @MainActor private func submit() async { isApplying = true; message = nil; let succeeded = await apply(selection); isApplying = false; if succeeded { dismiss() } else { message = "参数设置失败，请重试" } }
}

extension DryerSnapshot.State { var label: String { switch self { case .off: "已关机"; case .idle: "待机"; case .running: "烘干中"; case .paused: "已暂停"; case .scheduled: "已预约"; case .finished: "已完成"; case .fault: "设备故障" } } }
