import Observation
import SwiftUI

struct CenterAccount: Decodable, Identifiable, Sendable, Equatable {
    let id: String
    let displayName: String
}

struct CenterAccountClient: Sendable {
    private let client: APIClient
    init(client: APIClient) { self.client = client }

    func accounts(for provider: ProviderID) async throws -> [CenterAccount] {
        switch provider {
        case .gate:
            let response: Envelope<[GateAccount]> = try await client.get("accounts")
            return response.data.map { .init(id: $0.id, displayName: $0.username) }
        case .living:
            let _: Envelope<Discarded> = try await client.get("dryer/homes")
            return [try await profile(path: "dryer/profile")]
        case .lock:
            let _: Envelope<Discarded> = try await client.get("lock/devices")
            return [try await profile(path: "lock/profile")]
        case .auto:
            let _: Envelope<Discarded> = try await client.get("auto/bootstrap")
            return [try await profile(path: "auto/profile")]
        }
    }

    func requestCode(provider: ProviderID, mobile: String, accountID: String?) async throws {
        let response: Acknowledgement
        switch provider {
        case .gate:
            guard let accountID else { throw AccountError.missingAccount }
            response = try await client.send("accounts/\(accountID)/sms", method: "POST", body: ["mobile": mobile])
        case .living:
            response = try await client.send("dryer/sms", method: "POST", body: ["mobile": mobile])
        case .lock, .auto:
            throw AccountError.verificationCodeUnsupported
        }
        guard response.ok else { throw AccountError.rejected(response.message) }
    }

    func signIn(provider: ProviderID, accountID: String?, mobile: String, secret: String) async throws {
        let response: Acknowledgement
        switch provider {
        case .gate:
            guard let accountID else { throw AccountError.missingAccount }
            response = try await client.send("accounts/\(accountID)/login", method: "POST", body: ["mobile": mobile, "smsCode": secret])
        case .living:
            response = try await client.send("dryer/login", method: "POST", body: ["mobile": mobile, "code": secret])
        case .lock:
            response = try await client.send("lock/login", method: "POST", body: ["phone": mobile, "password": secret])
        case .auto:
            response = try await client.send("auto/login", method: "POST", body: ["phone": mobile, "password": secret])
        }
        guard response.ok else { throw AccountError.rejected(response.message) }
    }

    func signOut(provider: ProviderID, accountID: String) async throws {
        let response: Acknowledgement
        switch provider {
        case .gate:
            response = try await client.request("accounts/\(accountID)", method: "DELETE")
        case .living:
            response = try await client.send("dryer/logout", method: "POST", body: ["accountId": accountID])
        case .lock:
            response = try await client.send("lock/logout", method: "POST", body: ["accountId": accountID])
        case .auto:
            response = try await client.request("auto/logout", method: "POST", query: [.init(name: "accountId", value: accountID)])
        }
        guard response.ok else { throw AccountError.rejected(response.message) }
    }

    private func profile(path: String) async throws -> CenterAccount {
        let response: Envelope<Profile> = try await client.get(path)
        return .init(id: response.data.accountId, displayName: response.data.displayName ?? "账号")
    }

    private struct GateAccount: Decodable, Sendable { let id: String; let username: String }
    private struct Profile: Decodable, Sendable { let accountId: String; let displayName: String? }
    private struct Discarded: Decodable, Sendable { init(from decoder: Decoder) throws {} }
    private struct Acknowledgement: Decodable, Sendable { let ok: Bool; let message: String? }
}

private enum AccountError: LocalizedError {
    case missingAccount, verificationCodeUnsupported, rejected(String?)
    var errorDescription: String? {
        switch self {
        case .missingAccount: "账号标识无效"
        case .verificationCodeUnsupported: "该模块使用密码登录"
        case .rejected(let message): message ?? "账号操作失败"
        }
    }
}

@MainActor
@Observable
private final class CenterAccountModel {
    var accounts: [ProviderID: [CenterAccount]] = [:]
    var loadingProviders: Set<ProviderID> = []
    var isBusy = false
    var message: String?
    private let client: CenterAccountClient

    init(client: CenterAccountClient) { self.client = client }

    func load(_ provider: ProviderID) async {
        guard loadingProviders.insert(provider).inserted else { return }
        defer { loadingProviders.remove(provider) }
        do { accounts[provider] = try await client.accounts(for: provider); message = nil }
        catch APIError.unauthorized { accounts[provider] = []; message = nil }
        catch APIError.providerAuthenticationRequired { accounts[provider] = []; message = nil }
        catch { accounts[provider] = []; message = error.localizedDescription }
    }

    func requestCode(provider: ProviderID, mobile: String, accountID: String?) async -> Bool {
        await perform { try await client.requestCode(provider: provider, mobile: mobile, accountID: accountID) }
    }

    func signIn(provider: ProviderID, accountID: String?, mobile: String, secret: String) async -> Bool {
        let succeeded = await perform { try await client.signIn(provider: provider, accountID: accountID, mobile: mobile, secret: secret) }
        if succeeded { await load(provider) }
        return succeeded
    }

    func signOut(provider: ProviderID, accountID: String) async -> Bool {
        let succeeded = await perform { try await client.signOut(provider: provider, accountID: accountID) }
        if succeeded { await load(provider) }
        return succeeded
    }

    private func perform(_ operation: () async throws -> Void) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true; message = nil; defer { isBusy = false }
        do { try await operation(); return true }
        catch { message = error.localizedDescription; return false }
    }
}

struct CenterAccountManagementView: View {
    @State private var model: CenterAccountModel
    @State private var provider: ProviderID
    @State private var mobile = ""
    @State private var secret = ""
    @State private var pendingGateID: String?
    @State private var showingLogin = false
    @State private var confirmingLogout: CenterAccount?
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    private let providers: [ProviderID]

    init(client: CenterAccountClient, providers: Set<ProviderID>) {
        let ordered = ProviderID.allCases.filter(providers.contains)
        self.providers = ordered
        _provider = State(initialValue: ordered.first ?? .gate)
        _model = State(initialValue: CenterAccountModel(client: client))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OpenHomeStyle.sectionSpacing) {
                    if providers.count > 1 {
                        Picker("模块", selection: $provider) {
                            ForEach(providers, id: \.self) { Text(moduleName($0)).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    accountSection
                    if shouldShowLogin { loginSection }
                    if let message = model.message { OpenHomeNotice(message: message, kind: .error) }
                }.padding(OpenHomeStyle.pagePadding)
            }
            .background(Color.openHomeBackground)
            .navigationTitle("账号管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task(id: provider) { resetLogin(); await finishAccountLoad() }
            .refreshable { await finishAccountLoad() }
            .confirmationDialog("退出此账号？", isPresented: Binding(get: { confirmingLogout != nil }, set: { if !$0 { confirmingLogout = nil } }), titleVisibility: .visible) {
                Button("确认退出", role: .destructive) {
                    if let account = confirmingLogout {
                        Task {
                            if await model.signOut(provider: provider, accountID: account.id) {
                                let empty = model.accounts[provider]?.isEmpty != false
                                appModel.discardModuleCache(provider, blockReload: empty)
                            }
                            confirmingLogout = nil
                        }
                    }
                }
                Button("取消", role: .cancel) { confirmingLogout = nil }
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private var accountSection: some View {
        // accounts[provider] is nil until the first load finishes: show
        // loading, not the login/empty state, on the first frame.
        if model.loadingProviders.contains(provider) || model.accounts[provider] == nil {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if !currentAccounts.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("已登录").font(OpenHomeStyle.sectionTitleFont)
                ForEach(currentAccounts) { account in
                    HStack {
                        Label(account.displayName, systemImage: moduleSymbol(provider))
                        Spacer()
                        Button("退出", role: .destructive) { confirmingLogout = account }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large).disabled(model.isBusy)
                    }.padding(.vertical, 4)
                }
                if provider == .gate && !showingLogin { Button("添加账号", systemImage: "plus") { showingLogin = true }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large) }
            }
        }
    }

    @ViewBuilder private var loginSection: some View {
        // Same panel treatment as DirectLoginView (710 slice A).
        OpenHomePanel {
        VStack(alignment: .leading, spacing: 12) {
            Text(provider == .gate && !currentAccounts.isEmpty ? "添加账号" : "登录").font(.headline)
            TextField("手机号", text: $mobile)
                .keyboardType(.phonePad).textContentType(.telephoneNumber)
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
            if usesCode {
                TextField("6 位验证码", text: $secret)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                Button("获取验证码") { Task { await requestCode() } }
                    .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
                    .disabled(model.isBusy || mobile.count != 11)
            } else {
                SecureField("密码", text: $secret).textContentType(.password)
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
            }
            Button { Task { await signIn() } } label: {
                HStack { if model.isBusy { ProgressView() }; Text("登录") }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).openHomeProminent().buttonBorderShape(.roundedRectangle(radius: OpenHomeStyle.buttonCornerRadius)).controlSize(.large)
            .disabled(model.isBusy || mobile.count != 11 || secret.isEmpty)
        }
        }
    }

    private var currentAccounts: [CenterAccount] { model.accounts[provider] ?? [] }
    private var usesCode: Bool { provider == .gate || provider == .living }
    private var shouldShowLogin: Bool {
        guard !model.loadingProviders.contains(provider), model.accounts[provider] != nil else { return false }
        return provider == .gate ? showingLogin || currentAccounts.isEmpty : currentAccounts.isEmpty
    }

    private func finishAccountLoad() async {
        await model.load(provider)
        guard !model.loadingProviders.contains(provider), model.accounts[provider]?.isEmpty != false else { return }
        let message = model.message ?? ""
        guard message.isEmpty || message.contains("登录") else { return }
        appModel.discardModuleCache(provider)
    }

    private func requestCode() async {
        if provider == .gate, pendingGateID == nil { pendingGateID = "og-\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))" }
        _ = await model.requestCode(provider: provider, mobile: mobile, accountID: pendingGateID)
    }

    private func signIn() async {
        if provider == .gate, pendingGateID == nil { pendingGateID = "og-\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))" }
        if await model.signIn(provider: provider, accountID: pendingGateID, mobile: mobile, secret: secret) {
            appModel.restoreModule(provider)
            resetLogin()
        }
    }

    private func resetLogin() { mobile = ""; secret = ""; pendingGateID = nil; showingLogin = false }
    private func moduleName(_ provider: ProviderID) -> String { switch provider { case .gate: "门禁"; case .living: "智能家电"; case .lock: "智能门锁"; case .auto: "车辆" } }
    private func moduleSymbol(_ provider: ProviderID) -> String { switch provider { case .gate: "door.left.hand.open"; case .living: "washer"; case .lock: "lock.shield"; case .auto: "car.side" } }
}
