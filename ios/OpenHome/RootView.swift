import SwiftUI
import UIKit
import VisionKit
import AVFoundation

/// Display name reported to the center and shown in the connection menu and
/// web admin. iOS 16+ returns the generic model name from UIDevice.name
/// unless the app carries the user-assigned-device-name entitlement, so fall
/// back to the marketing model name when only a generic name is available.
enum DeviceDisplayName {
    static var current: String {
        resolve(userAssignedName: UIDevice.current.name, machineIdentifier: machineIdentifier, genericModel: UIDevice.current.model)
    }

    static func resolve(userAssignedName: String, machineIdentifier: String, genericModel: String) -> String {
        let name = userAssignedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, !["iPhone", "iPad", "iPod touch"].contains(name) { return name }
        if let model = marketingModel(for: machineIdentifier) { return model }
        return genericModel.isEmpty ? "iPhone" : genericModel
    }

    private static var machineIdentifier: String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { cString in String(validatingCString: cString) ?? "" }
        }
    }

    private static func marketingModel(for identifier: String) -> String? {
        [
            "iPhone12,8": "iPhone SE (2nd generation)",
            "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
            "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
            "iPhone14,6": "iPhone SE (3rd generation)",
            "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
            "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
            "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus",
            "iPhone17,5": "iPhone 16e",
        ][identifier]
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmingDirectLogout = false
    @State private var confirmingDisconnect = false
    @State private var showingModules = false
    @State private var showingAccounts = false
    @State private var activationError: String?

    var body: some View {
        @Bindable var model = model
        Group {
            if model.connection == nil {
                NavigationStack { ConnectionSetupView() }
            } else if model.enabledModules.isEmpty {
                NavigationStack {
                    ContentUnavailableView {
                        Label("尚未添加模块", systemImage: "square.grid.2x2")
                    } actions: {
                        Button("添加模块", systemImage: "plus") { showingModules = true }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    .navigationTitle("OpenHome")
                    .toolbar { moduleToolbar }
                }
            } else {
                TabView(selection: $model.selectedModule) {
                    ForEach(model.enabledModules) { module in
                        NavigationStack {
                            connectedContent(module)
                                .navigationTitle("")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar { moduleToolbar }
                        }
                        .tabItem { Label(module.tabTitle, systemImage: module.symbol) }
                        .tag(module)
                    }
                }
            }
        }
        .confirmationDialog("退出当前账号？", isPresented: $confirmingDirectLogout, titleVisibility: .visible) {
            Button("确认退出", role: .destructive) { try? model.signOutSelectedDirectProvider() }
            Button("取消", role: .cancel) {}
        } message: { Text(model.selectedModule.rawValue) }
        .confirmationDialog("断开连接？", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) {
                if model.connection?.mode == .center { Task { await model.disconnectCenter() } }
                else { model.disconnect() }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("断开后需重新连接") }
        .task(id: "\(model.sessionRevision)-\(scenePhase)-\(model.enabledModules.contains(.living))") {
            guard scenePhase == .active, let dryer = model.dryerViewModel() else { return }
            await dryer.refresh(showLoading: dryer.snapshot == nil)
            while !Task.isCancelled {
                do { try await Task.sleep(for: dryer.refreshInterval) } catch { return }
                guard !Task.isCancelled else { return }
                await dryer.refresh(showLoading: false)
            }
        }
        .task(id: "\(model.sessionRevision)-\(scenePhase)-\(model.enabledModules.contains(.auto))-\(model.selectedModule == .auto)") {
            // Vehicle island from any tab (dryer parity). The vehicle tab
            // itself runs loadDetail + refresh, so skip polling there to
            // avoid duplicate snapshot requests.
            guard scenePhase == .active, model.selectedModule != .auto, let vehicle = model.vehicleViewModel() else { return }
            await vehicle.refreshStatus()
            while !Task.isCancelled {
                do { try await Task.sleep(for: vehicle.refreshInterval) } catch { return }
                guard !Task.isCancelled else { return }
                await vehicle.refreshStatus()
            }
        }
        .task(id: model.connection?.deviceCredentialID) { await model.validateCenter(deviceName: DeviceDisplayName.current) }
        .task(id: "\(model.sessionRevision)-\(scenePhase)-\(model.enabledModules.contains(.gate))") {
            // Widget self-heal (task 431): a newly added widget reads only
            // the App Group cache, which used to be written solely by the
            // gate tab, so it could sit on the empty state indefinitely.
            // On every foregrounding, wake widget timelines and refresh
            // the cache in the background (once per activation, silent on
            // failure) without requiring a visit to the gate tab.
            guard scenePhase == .active, model.enabledModules.contains(.gate),
                  !ModuleSessionState.isBlocked(.gate) else { return }
            GateWidgetStore.reloadAllTimelines()
            guard let factory = model.providerFactory(),
                  let provider = try? factory.gateProvider(),
                  let resources = try? await provider.resources() else { return }
            GateWidgetStore.saveGates(resources)
        }
        .onOpenURL { url in Task { await open(url) } }
        .alert("无法连接 OpenHome", isPresented: Binding(get: { activationError != nil }, set: { if !$0 { activationError = nil } })) {
            Button("好") { activationError = nil }
        } message: {
            Text(activationError ?? "激活失败")
        }
        .sheet(isPresented: $showingModules) { ModuleManagementView() }
        .sheet(isPresented: $showingAccounts) {
            if let connection = model.connection, connection.mode == .center, let baseURL = connection.centerURL {
                CenterAccountManagementView(client: CenterAccountClient(client: APIClient(baseURL: baseURL, credential: { try ConnectionStore().centerToken() })), providers: connection.enabledProviders)
            }
        }
    }

    @MainActor private func open(_ url: URL) async {
        if url.scheme == "openhome", url.host == "module" {
            let module: AppModel.Module? = switch url.path { case "/gate": .gate; case "/living": .living; case "/auto": .auto; default: nil }
            guard let module, model.enabledModules.contains(module) else { activationError = "此模块未启用"; return }
            model.selectedModule = module
            return
        }
        await activate(url)
    }

    @MainActor
    private func activate(_ url: URL) async {
        guard let values = URLComponents(url: url, resolvingAgainstBaseURL: false),
              url.scheme == "openhome", url.host == "activate",
              let address = values.queryItems?.first(where: { $0.name == "server" })?.value,
              let code = values.queryItems?.first(where: { $0.name == "code" })?.value,
              let baseURL = URL(string: address) else {
            activationError = "无法识别激活链接"
            return
        }
        do {
            let result = try await ActivationClient().activate(baseURL: baseURL, code: code, deviceName: DeviceDisplayName.current)
            model.connection = try ConnectionStore().saveCenter(result)
            await model.validateCenter()
            if case .connected = model.centerState { activationError = nil }
            else { activationError = "连接验证失败，请重试" }
        } catch {
            activationError = error.localizedDescription
        }
    }

    @ViewBuilder private func connectedContent(_ module: AppModel.Module) -> some View {
        if model.connection?.enabledProviders.contains(module.providerID) != true {
            ModuleUnavailableView(module: module, message: "此模块未启用")
        } else if let factory = model.providerFactory() {
            ProviderModuleView(module: module, factory: factory, directRegistry: model.connection?.mode == .direct ? model.directProviders : nil)
                .id("\(module.id)-\(model.sessionRevision)")
                .environment(model)
        } else {
            ModuleUnavailableView(module: module, message: "连接配置不可用")
        }
    }

    @ToolbarContentBuilder private var moduleToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.connection?.mode == .center {
                Button("账号管理", systemImage: "person.crop.circle") { showingAccounts = true }
            }
            connectionMenu
        }
    }

    private var connectionMenu: some View {
        ConnectionMenuView(confirmingDisconnect: $confirmingDisconnect, confirmingDirectLogout: $confirmingDirectLogout)
    }

}

private struct ConnectionMenuView: View {
    @Environment(AppModel.self) private var model
    @Binding var confirmingDisconnect: Bool
    @Binding var confirmingDirectLogout: Bool
    @State private var showingConnectionMenu = false
    @State private var pendingAction: Action?
    @State private var showingModuleSettings = false
    @State private var showingSelfTest = false
    private enum Action { case disconnect, signOut, selfTest }

    var body: some View {
        Button("连接管理", systemImage: "ellipsis.circle") { showingModuleSettings = false; showingConnectionMenu = true }
            .labelStyle(.iconOnly)
            .sheet(isPresented: $showingSelfTest) { OpenHomeSelfTestView().environment(model) }
            .popover(isPresented: $showingConnectionMenu) {
                Group {
                    if showingModuleSettings {
                        ModuleManagementView().frame(width: 320, height: 440)
                    } else { menuContent }
                }
                .presentationCompactAdaptation(.popover)
                .onDisappear {
                    let action = pendingAction; pendingAction = nil
                    switch action {
                    case .disconnect: confirmingDisconnect = true
                    case .signOut: confirmingDirectLogout = true
                    // Present the sheet only after the popover has fully
                    // dismissed; presenting both from the same button at
                    // once made the self-test exit as soon as it opened.
                    case .selfTest: showingSelfTest = true
                    case nil: break
                    }
                }
            }
    }

    private var menuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .connected(let session) = model.centerState {
                HStack(spacing: 8) {
                    Image(systemName: "iphone").foregroundStyle(.secondary)
                    Text(session.deviceName).font(.body.weight(.semibold)).lineLimit(1)
                    Text("#" + String(session.deviceId.suffix(4)).uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary).fixedSize()
                }.padding(.vertical, 4)
                Divider()
            } else if case .unavailable = model.centerState {
                Button { showingConnectionMenu = false; Task { await model.validateCenter() } } label: {
                    Label("检查连接", systemImage: "arrow.clockwise").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            } else if model.centerState == .revoked { Text("连接已失效").foregroundStyle(.secondary) }
            if model.connection?.mode == .direct {
                Button(role: .destructive) { pendingAction = .signOut; showingConnectionMenu = false } label: {
                    Label("退出账号", systemImage: "rectangle.portrait.and.arrow.right").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            Button { pendingAction = .selfTest; showingConnectionMenu = false } label: {
                Label("自测", systemImage: "stethoscope").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            Button { showingModuleSettings = true } label: {
                Label("管理模块", systemImage: "square.grid.2x2").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            Button(role: .destructive) { pendingAction = .disconnect; showingConnectionMenu = false } label: {
                Label("断开连接", systemImage: "rectangle.portrait.and.arrow.right").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.foregroundStyle(.red)
        }
        .buttonStyle(.plain).padding(12).frame(width: 280).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ModuleManagementView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(model.availableModules) { module in
                        Toggle(isOn: Binding(
                            get: { model.connection?.enabledProviders.contains(module.providerID) == true },
                            set: { enabled in
                                do { try model.setModule(module, enabled: enabled); errorMessage = nil }
                                catch { errorMessage = error.localizedDescription }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(module.tabTitle)
                                Text(module.rawValue).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }
                        }
                    }
                }
                if let errorMessage { Section { OpenHomeNotice(message: errorMessage, kind: .error) }.listRowInsets(EdgeInsets()) }
            }
            .navigationTitle("模块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ConnectionSetupView: View {
    @Environment(AppModel.self) private var model
    @State private var mode: ConnectionMode = .center
    @AppStorage("openhome.last-center-url") private var centerAddress = ""
    @State private var activationCode = ""
    @State private var isActivating = false
    @State private var errorMessage: String?
    @State private var directProviders: Set<ProviderID> = []
    @State private var showingScanner = false
    @State private var showingManualActivation = false

    var body: some View {
        Form {
            Section {
                Picker("连接方式", selection: $mode) {
                    Text("连接 OpenHome").tag(ConnectionMode.center)
                    Text("仅在此设备使用").tag(ConnectionMode.direct)
                }.pickerStyle(.segmented)
            }

            if mode == .center {
                Section {
                    Button {
                        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable { showingScanner = true }
                        else { errorMessage = "此设备当前无法使用相机扫描" }
                    } label: {
                        Label("扫描二维码", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section {
                    DisclosureGroup("手动输入", isExpanded: $showingManualActivation) {
                        VStack(spacing: 12) {
                            TextField("OpenHome 地址", text: $centerAddress)
                                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("激活码", text: $activationCode)
                                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                                .font(.system(.title3, design: .monospaced).weight(.semibold))
                                .onChange(of: activationCode) { _, value in activationCode = formattedActivationCode(value) }
                            Button(isActivating ? "正在连接…" : "连接") { Task { await activate() } }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                                .disabled(activationCode.count != 9 || isActivating)
                        }
                        .padding(.top, 8)
                    }
                }
                if let errorMessage {
                    Section { Label(errorMessage, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                }
            } else {
                Section {
                    if model.directProviders.installed.isEmpty {
                        ContentUnavailableView("没有可用的直连模块", systemImage: "shippingbox", description: Text("未安装直连模块"))
                    } else {
                        ForEach(AppModel.Module.allCases.filter { model.directProviders.installed.contains($0.providerID) }) { module in
                                let selected = directProviders.contains(module.providerID)
                            Button { if selected { directProviders.remove(module.providerID) } else { directProviders.insert(module.providerID) } } label: {
                                Label { HStack { Text(module.rawValue); Spacer(); Image(systemName: selected ? "checkmark.circle.fill" : "circle") } } icon: { Image(systemName: module.symbol) }
                            }.buttonStyle(.plain).foregroundStyle(selected ? Color.openHomeAccent : .secondary)
                        }
                    }
                }
                Section {
                    Button("继续") { do { model.connection = try ConnectionStore().saveDirect(providers: directProviders) } catch { errorMessage = error.localizedDescription } }
                        .buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(directProviders.isEmpty)
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if let errorMessage { Section { OpenHomeNotice(message: errorMessage, kind: .error) }.listRowInsets(EdgeInsets()) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("OpenHome")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { directProviders = model.directProviders.installed }
        .sheet(isPresented: $showingScanner) {
            ZStack(alignment: .topTrailing) {
                ActivationScannerView { value in
                    showingScanner = false
                    Task { await activate(scannedValue: value) }
                }
                Button { showingScanner = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(.black.opacity(0.65)).padding()
                    .accessibilityLabel("关闭扫描")
            }
            .ignoresSafeArea()
        }
    }

    @MainActor
    private func activate() async {
        isActivating = true; errorMessage = nil
        defer { isActivating = false }
        do {
            guard let baseURL = normalizedCenterURL(centerAddress) else { throw ActivationError.invalidAddress }
            let result = try await ActivationClient().activate(baseURL: baseURL, code: activationCode, deviceName: DeviceDisplayName.current)
            model.connection = try ConnectionStore().saveCenter(result)
            await model.validateCenter()
            activationCode = ""
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor private func activate(scannedValue: String) async {
        if let url = URL(string: scannedValue), url.scheme == "openhome" { await activate(url: url); return }
        activationCode = formattedActivationCode(scannedValue)
        showingManualActivation = true
    }

    @MainActor private func activate(url: URL) async {
        guard let values = URLComponents(url: url, resolvingAgainstBaseURL: false), url.scheme == "openhome", url.host == "activate",
              let address = values.queryItems?.first(where: { $0.name == "server" })?.value,
              let code = values.queryItems?.first(where: { $0.name == "code" })?.value else { errorMessage = "无法识别激活链接"; return }
        centerAddress = address
        activationCode = formattedActivationCode(code)
        await activate()
    }

    private func formattedActivationCode(_ value: String) -> String {
        let allowed = value.uppercased().filter { "23456789ABCDEFGHJKLMNPQRSTUVWXYZ".contains($0) }.prefix(8)
        return allowed.count > 4 ? "\(allowed.prefix(4))-\(allowed.dropFirst(4))" : String(allowed)
    }

    private func normalizedCenterURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"), components.host != nil else { return nil }
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty { components.path = "/api/v1" }
        else if path != "api/v1" && !path.hasSuffix("/api/v1") { components.path += "/api/v1" }
        return components.url
    }

}

private struct ActivationScannerView: UIViewControllerRepresentable {
    let onRecognized: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onRecognized: onRecognized) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], recognizesMultipleItems: false)
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onRecognized: (String) -> Void
        private var completed = false
        init(onRecognized: @escaping (String) -> Void) { self.onRecognized = onRecognized }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !completed else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    completed = true; dataScanner.stopScanning(); onRecognized(value); return
                }
            }
        }
    }
}

private struct ProviderModuleView: View {
    let module: AppModel.Module
    let factory: any ProviderFactory
    let directRegistry: DirectProviderRegistry?
    @Environment(AppModel.self) private var appModel
    @State private var authenticationRevision = 0

    @ViewBuilder
    var body: some View {
        switch module {
        case .gate:
            gateContent
        case .living:
            livingContent
        case .auto:
            autoContent
        case .lock:
            lockContent
        }
    }

    @ViewBuilder private var gateContent: some View {
        if let provider = try? factory.gateProvider() { GateView(provider: provider) } else { authenticationFallback }
    }

    @ViewBuilder private var livingContent: some View {
        if let dryer = appModel.dryerViewModel() { DryerView(model: dryer) } else { authenticationFallback }
    }

    @ViewBuilder private var autoContent: some View {
        if let vehicle = appModel.vehicleViewModel() { VehicleView(model: vehicle) } else { authenticationFallback }
    }

    @ViewBuilder private var lockContent: some View {
        if let provider = try? factory.lockProvider() { LockView(provider: provider) } else { authenticationFallback }
    }

    @ViewBuilder private var authenticationFallback: some View {
        if let authenticator = try? directRegistry?.authenticator(module.providerID) {
            DirectLoginView(module: module, authenticator: authenticator) {
                appModel.restoreModule(module.providerID)
                authenticationRevision += 1
            }
                .id(authenticationRevision)
        } else {
            ModuleUnavailableView(module: module, message: directRegistry == nil ? "连接配置不可用" : "登录组件不可用")
        }
    }
}

private struct DirectLoginView: View {
    let module: AppModel.Module
    let authenticator: any DirectProviderAuthenticator
    let onAuthenticated: () -> Void
    @State private var account = ""
    @State private var secret = ""
    @State private var method: DirectLoginMethod
    @State private var isBusy = false
    @State private var message: String?

    init(module: AppModel.Module, authenticator: any DirectProviderAuthenticator, onAuthenticated: @escaping () -> Void) {
        self.module = module
        self.authenticator = authenticator
        self.onAuthenticated = onAuthenticated
        _method = State(initialValue: authenticator.configuration.methods.first ?? .password)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: module.symbol).font(.title2).foregroundStyle(Color.openHomeAccent)
                Text("登录 \(module.rawValue)").font(.title2.bold())
                if authenticator.configuration.methods.count > 1 {
                    Picker("登录方式", selection: $method) {
                        ForEach(authenticator.configuration.methods) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }
                TextField(authenticator.configuration.accountLabel, text: $account)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    SecureField(method == .password ? "密码" : "验证码", text: $secret).textContentType(method == .password ? .password : .oneTimeCode).textFieldStyle(.roundedBorder)
                    if method == .verificationCode {
                        Button("获取验证码") { Task { await requestCode() } }.buttonStyle(.bordered).disabled(account.isEmpty || isBusy)
                    }
                }
                Button(isBusy ? "正在登录…" : "登录") { Task { await signIn() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(account.isEmpty || secret.isEmpty || isBusy)
                if let message { Text(message).font(.caption).foregroundStyle(.red) }
            }.padding(20).background(Color.openHomeSurface, in: RoundedRectangle(cornerRadius: 18)).padding(14).frame(maxWidth: 520)
        }
    }

    @MainActor private func requestCode() async {
        isBusy = true; message = nil
        defer { isBusy = false }
        do { try await authenticator.requestVerificationCode(account: account) }
        catch { message = error.localizedDescription }
    }

    @MainActor private func signIn() async {
        isBusy = true; message = nil
        defer { isBusy = false }
        do {
            let session = try await authenticator.signIn(account: account, secret: secret, method: method)
            try DirectSessionStore().save(session, provider: module.providerID)
            secret = ""
            onAuthenticated()
        }
        catch { message = error.localizedDescription }
    }
}

private struct ModuleUnavailableView: View {
    let module: AppModel.Module
    let message: String
    var body: some View {
        ContentUnavailableView(message, systemImage: module.symbol)
    }
}

struct OpenHomePanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct OpenHomeResourceTitle: View {
    let title: String
    // "刷新于 HH:mm" sits beside the device/resource name in every module
    // (Ren 2026-12-22): our server's refresh time, not the vendor's
    // in-page 更新时间. Hidden while fresh, yellow once over 5 minutes old.
    var refreshedAt: Date? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Color.primary).textCase(nil).accessibilityAddTraits(.isHeader)
            // Re-evaluate periodically so the label appears when the data
            // crosses 5 minutes even if no refresh happens meanwhile.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if let label = DisplayCache.refreshLabel(refreshedAt, now: context.date) {
                    Text(label).font(.caption.weight(.semibold)).foregroundStyle(.yellow).lineLimit(1)
                }
            }
        }
    }
}

struct OpenHomeNotice: View {
    enum Kind { case success, error, neutral }
    let message: String
    var kind: Kind = .neutral
    var prominent = false
    private var color: Color { kind == .success ? .green : kind == .error ? .red : .secondary }
    private var symbol: String { kind == .success ? "checkmark.circle.fill" : kind == .error ? "xmark.circle.fill" : "info.circle.fill" }
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(prominent ? .title : .body).foregroundStyle(color)
            Text(message).font(prominent ? .title3.weight(.semibold) : .body).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(prominent ? 18 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

@MainActor
enum OpenHomeUnlockFeedback {
    private static var player: AVAudioPlayer?
    private static var completion: Task<Void, Never>?
    static func began() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func succeeded() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        completion?.cancel()
        player?.stop()
        do {
            guard let url = Bundle.main.url(forResource: "unlock-click", withExtension: "wav") else { return }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try session.setActive(true)
            let sound = try AVAudioPlayer(contentsOf: url)
            player = sound
            guard sound.play() else { releaseAudio(); return }
            completion = Task {
                do { try await Task.sleep(for: .seconds(sound.duration + 0.1)) } catch { return }
                releaseAudio()
            }
        } catch {
            releaseAudio()
            print("OpenHome: unlock audio unavailable")
        }
    }
    private static func releaseAudio() {
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    static func failed() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

struct OpenHomeUnavailable: View {
    let title: String
    let systemImage: String
    let description: String?
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if let actionTitle, let action, let description, !description.isEmpty {
            ContentUnavailableView {
                Label("暂时无法加载", systemImage: systemImage)
            } description: {
                Text(description)
            }             actions: {
                Button(actionTitle, action: action).buttonStyle(.bordered).controlSize(.large)
            }
        } else if let actionTitle, let action {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } actions: {
                Button(actionTitle, action: action).buttonStyle(.bordered).controlSize(.large)
            }
        } else if let description, !description.isEmpty {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(description)
            }
        } else {
            ContentUnavailableView(title, systemImage: systemImage)
        }
    }
}

func statusTone(_ value: String) -> Color {
    if value.contains("异常") || value.contains("故障") || value == "离线" || value == "差" { return .red }
    if value.contains("打开") || value.contains("未锁") || value.contains("较弱") || value == "信号一般" || value == "一般" || value == "设防中" || value == "已暂停" { return .orange }
    switch value {
    case "已熄火", "已启动", "行驶中", "充电中", "已关", "已关已锁", "正常", "已设防", "点亮", "信号良好", "良好", "在线", "纯电", "混动", "正在补能", "已充满", "好", "烘干中", "已完成", "已预约", "待机":
        return .green
    default:
        return .secondary
    }
}

func levelTone(_ percent: Double?) -> Color {
    guard let percent else { return .secondary }
    if percent <= 20 { return .red }
    if percent < 50 { return .orange }
    return .green
}

func batteryTone(_ raw: String?) -> Color {
    guard let raw, let percent = Int(raw.filter(\.isNumber)) else { return .secondary }
    return levelTone(Double(percent))
}

func openHomeDate(_ value: String) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if let date = VehicleDateParsing.parse(trimmed) { return date }
    if let number = Double(trimmed), number > 1_000_000_000 {
        return Date(timeIntervalSince1970: number > 10_000_000_000 ? number / 1000 : number)
    }
    let normalized = trimmed
        .replacingOccurrences(of: "年", with: "-")
        .replacingOccurrences(of: "月", with: "-")
        .replacingOccurrences(of: "日", with: "")
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-M-d HH:mm:ss", "yyyy-M-d HH:mm", "MM-dd HH:mm:ss", "MM-dd HH:mm", "M-d HH:mm"] {
        formatter.dateFormat = format
        if let date = formatter.date(from: normalized) { return date }
    }
    return nil
}

func openHomeTimeText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter.string(from: date)
}

extension Color {
    static let openHomeBackground = Color(uiColor: .systemGroupedBackground)
    static let openHomeSurface = Color(uiColor: .secondarySystemGroupedBackground)
    static let openHomeAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.78, green: 0.74, blue: 0.68, alpha: 1) : UIColor(red: 0.435, green: 0.396, blue: 0.349, alpha: 1)
    })
}


/// App 内自测（12190456）：只读检查连接/模块/中心校验耗时，
/// 不触发开门等动作。跑完自动上传 Pi（12191831/32：只走 WG/家里
/// 内网到 192.168.10.5:18765/openhome-selftest，不开公网入口；外面
/// 没开 WG 传不了，界面明说），失败自动重试 3 次，分享导出保留后备。
private struct OpenHomeSelfTestView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [String] = []
    @State private var running = false
    @State private var uploadStatus: String?
    @State private var uploadFailed = false
    var body: some View {
        NavigationStack {
            List {
                Button(running ? "运行中…" : "运行自测") {
                    Task { await run() }
                }.disabled(running)
                ForEach(lines, id: \.self) { Text($0).font(.callout) }
                if let uploadStatus {
                    Text(uploadStatus).font(.callout)
                        .foregroundStyle(uploadFailed ? .red : .secondary)
                }
                if uploadFailed {
                    Button("重试上传") { Task { await upload() } }
                        .disabled(running)
                }
                if !lines.isEmpty {
                    ShareLink(item: lines.joined(separator: "\n")) {
                        Label("分享报告", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .navigationTitle("自测")
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() } } }
        }
    }
    @MainActor private func run() async {
        running = true; lines = []
        uploadStatus = nil; uploadFailed = false
        defer { running = false }
        let t0 = Date()
        func log(_ n: String, _ ok: Bool, _ note: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL") \(n) "
                + String(format: "%.1fs", Date().timeIntervalSince(t0))
                + (note.isEmpty ? "" : " \(note)"))
        }
        log("connection", model.connection != nil,
            model.connection.map { "\($0.mode)" } ?? "none")
        log("modules", !model.enabledModules.isEmpty,
            model.enabledModules.map(\.tabTitle).joined(separator: ","))
        log("gate-interface", model.enabledModules.contains(.gate),
            "enabled-only, no open action")
        await model.validateCenter(deviceName: DeviceDisplayName.current)
        switch model.centerState {
        case .connected(let s): log("center-validate", true, s.deviceName)
        case .disconnected: log("center-validate", model.connection?.mode == .direct, "direct/disconnected")
        case .validating: log("center-validate", false, "validating")
        case .unavailable(let e): log("center-validate", false, e)
        case .revoked: log("center-validate", false, "revoked")
        }
        if let dryer = model.dryerViewModel() {
            await dryer.refresh(showLoading: false)
            log("dryer-status", dryer.snapshot != nil)
        } else { log("dryer-status", true, "not-enabled-skip") }
        await upload()
    }
    /// 自测摘要自动上传 Pi（内网/WG only）：3 次尝试，状态界面可见。
    @MainActor private func upload() async {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"]
            as? String ?? "?"
        var text = "OpenHome self-test \(ISO8601DateFormatter().string(from: Date()))"
            + " app=\(version) (\(build)) device=\(DeviceDisplayName.current)\n"
            + lines.joined(separator: "\n") + "\n"
        if text.utf8.count > 200_000 {
            text = String(text.prefix(8_000)) + "\n...[truncated]...\n"
                + String(text.suffix(180_000))
        }
        // 首选新路由落 openhome/selftest-logs/；接收端未重启载入新
        // 路由前回退雅迪端点落 yadea/logs/（文件名区分），不丢结果。
        let urls = ["http://192.168.10.5:18765/openhome-selftest",
                    "http://192.168.10.5:18765/yadea-log"]
            .compactMap(URL.init(string:))
        uploadFailed = false
        for attempt in 1...3 {
            uploadStatus = "上传中…（\(attempt)/3）"
            for url in urls {
                var req = URLRequest(url: url, timeoutInterval: 8)
                req.httpMethod = "POST"
                req.setValue("openhome-selftest.txt", forHTTPHeaderField: "X-Log-Name")
                req.httpBody = Data(text.utf8)
                if let (_, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200 {
                    uploadStatus = "已上传到 Pi ✓"
                    return
                }
            }
            if attempt < 3 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
        }
        uploadFailed = true
        uploadStatus = "上传失败：外面需先开 WG，或回家连内网后重试"
    }
}
