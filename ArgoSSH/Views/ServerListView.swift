import SwiftUI

struct ServerListView: View {
    @EnvironmentObject private var store: ServerStore
    @AppStorage("appearance") private var appearance: AppearanceMode = .system
    @State private var editingServer: ServerProfile?
    @State private var isAdding = false
    @State private var refreshToken = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if store.servers.isEmpty {
                        emptyState
                            .padding(.top, 60)
                    } else {
                        GlassEffectContainer(spacing: GlassTheme.cardSpacing) {
                            VStack(spacing: GlassTheme.cardSpacing) {
                                ForEach(store.servers) { server in
                                    serverRow(server)
                                }
                            }
                        }
                    }
                    Text(versionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
            .glassPage()
            .navigationTitle("ArgoSSH")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("显示模式", selection: $appearance) {
                            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                                Label(mode.title, systemImage: mode.icon).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: appearance.icon)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        refreshToken += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新全部状态")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $isAdding) {
                ServerEditView(server: ServerProfile(), isNew: true)
            }
            .sheet(item: $editingServer) { server in
                ServerEditView(server: server, isNew: false)
            }
        }
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return "ArgoSSH v\(version) (\(build))"
    }

    private var emptyState: some View {
        GlassCard {
            VStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.largeTitle)
                    .foregroundStyle(GlassTheme.accent)
                Text("还没有服务器")
                    .font(.headline)
                Text("点右上角 + 添加你的 VPS，\n之后选协议一键部署就行。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private func serverRow(_ server: ServerProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                NavigationLink {
                    DeployView(server: server)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.title3)
                            .foregroundStyle(GlassTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(verbatim: "\(server.username)@\(server.host):\(server.port)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    editingServer = server
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.glass)
                .accessibilityLabel("编辑服务器")
            }

            GlassDivider()

            ServerStatusSection(server: server, refreshToken: refreshToken)
        }
        .padding(GlassTheme.cardPadding)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: GlassTheme.cardRadius))
        .contextMenu {
            Button {
                editingServer = server
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.delete(server)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

struct ServerEditView: View {
    @EnvironmentObject private var store: ServerStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ServerProfile
    @State private var portText: String
    @State private var password: String
    @State private var errorMessage: String?

    private let isNew: Bool

    init(server: ServerProfile, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: server)
        _portText = State(initialValue: String(server.port))
        _password = State(initialValue: isNew ? "" : (KeychainStore.password(for: server.id) ?? ""))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "服务器") {
                        VStack(spacing: 10) {
                            TextField("名称（随便起，如 韩国机）", text: $draft.name)
                                .glassField()
                            TextField("主机 IP 或域名", text: $draft.host)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            HStack {
                                Text("SSH 端口")
                                Spacer()
                                TextField("22", text: $portText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 110)
                                    .glassField()
                            }
                        }
                    }

                    GlassCard(
                        title: "登录",
                        footer: "密码只存在手机 Keychain 里，不上传。v1 只支持密码登录，私钥登录后续版本再加。"
                    ) {
                        VStack(spacing: 10) {
                            TextField("用户名", text: $draft.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            SecureField("SSH 密码", text: $password)
                                .glassField()
                        }
                    }

                    if let errorMessage {
                        GlassCard {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(isNew ? "添加服务器" : "编辑服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
    }

    private func save() {
        var server = draft
        server.host = server.host.trimmingCharacters(in: .whitespaces)
        server.username = server.username.trimmingCharacters(in: .whitespaces)
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)) else {
            errorMessage = "SSH 端口要填数字，一般是 22。"
            return
        }
        server.port = port
        if let problem = server.validationError {
            errorMessage = problem
            return
        }
        if password.isEmpty {
            errorMessage = "密码不能为空，这个版本靠密码登录。"
            return
        }
        if isNew {
            store.add(server)
        } else {
            store.update(server)
        }
        KeychainStore.savePassword(password, for: server.id)
        dismiss()
    }
}
