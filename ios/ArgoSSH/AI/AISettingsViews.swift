import SwiftUI

// MARK: - 模型设置（独立设置页）

struct AIModelSettingsView: View {
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AIProviderConfig?
    @State private var addingKind: AIProviderKind?

    var body: some View {
        ScrollView {
            VStack(spacing: GlassTheme.cardSpacing) {
                if ai.providers.isEmpty {
                    GlassCard {
                        Text("还没有服务商，点右上角 + 添加。API Key 只存手机 Keychain。")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(ai.providers) { provider in
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(provider.name).font(.headline)
                                        Text(provider.kind.title)
                                            .font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(GlassTheme.accent.opacity(0.18)))
                                    }
                                    Text(provider.baseURL)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).minimumScaleFactor(0.6)
                                }
                                Spacer()
                                Button { editing = provider } label: {
                                    Image(systemName: "square.and.pencil")
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel("编辑服务商")
                            }
                            GlassDivider()
                            ForEach(provider.models, id: \.self) { model in
                                Button {
                                    ai.selectModel(providerID: provider.id, model: model)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isActive(provider, model)
                                              ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isActive(provider, model)
                                                             ? GlassTheme.accent : .secondary)
                                        Text(model).foregroundStyle(.primary).lineLimit(1)
                                        Spacer()
                                        if isActive(provider, model) {
                                            Text("使用中").font(.caption)
                                                .foregroundStyle(GlassTheme.accent)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 4)
                            }
                            if provider.models.isEmpty {
                                Text("还没有模型，编辑服务商后同步模型列表或手动添加。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle("模型设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(AIProviderKind.allCases) { kind in
                        Button(kind.title) { addingKind = kind }
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(item: $editing) { provider in
            AIProviderEditView(provider: provider, isNew: false)
        }
        .sheet(item: $addingKind) { kind in
            AIProviderEditView(provider: .preset(kind), isNew: true)
        }
    }

    private func isActive(_ provider: AIProviderConfig, _ model: String) -> Bool {
        ai.activeProvider?.id == provider.id && provider.selectedModel == model
    }
}

struct AIProviderEditView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State var provider: AIProviderConfig
    let isNew: Bool
    @State private var apiKey: String = ""
    @State private var newModel: String = ""
    @State private var status: String?
    @State private var busy = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "服务商") {
                        VStack(spacing: 10) {
                            TextField("名称", text: $provider.name).glassField()
                            TextField("Base URL", text: $provider.baseURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            SecureField("API Key（只存 Keychain）", text: $apiKey).glassField()
                            Text("协议：\(provider.kind.isAnthropicProtocol ? "Anthropic Messages" : "OpenAI 兼容")")
                                .font(.footnote).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    GlassCard(title: "模型") {
                        VStack(spacing: 8) {
                            ForEach(provider.models, id: \.self) { model in
                                HStack {
                                    Image(systemName: "cpu").foregroundStyle(GlassTheme.accent)
                                    Text(model).lineLimit(1)
                                    Spacer()
                                    if provider.selectedModel == model {
                                        Text("使用中").font(.caption).foregroundStyle(GlassTheme.accent)
                                    }
                                    Button(role: .destructive) {
                                        provider.models.removeAll { $0 == model }
                                    } label: { Image(systemName: "minus.circle") }
                                }
                                .padding(.vertical, 3)
                            }
                            HStack(spacing: 8) {
                                TextField("Model ID, e.g. gpt-4o", text: $newModel)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .glassField()
                                Button("添加") {
                                    let m = newModel.trimmingCharacters(in: .whitespaces)
                                    guard !m.isEmpty, !provider.models.contains(m) else { return }
                                    provider.models.append(m)
                                    if provider.selectedModel.isEmpty { provider.selectedModel = m }
                                    newModel = ""
                                }
                                .buttonStyle(.glass)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    Task { await syncModels() }
                                } label: {
                                    Label("从提供商同步模型", systemImage: "arrow.triangle.2.circlepath")
                                }
                                .buttonStyle(.glass)
                                .disabled(busy)
                                Button {
                                    Task { await test() }
                                } label: {
                                    Label("测试连接", systemImage: "bolt.horizontal.circle")
                                }
                                .buttonStyle(.glass)
                                .disabled(busy)
                            }
                            if busy { ProgressView() }
                            if let status {
                                Text(status).font(.footnote).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if !isNew {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("删除服务商", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(provider.name.isEmpty ? provider.kind.title : provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
            .confirmationDialog("删除这个服务商？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    ai.deleteProvider(provider)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("同时删掉 Keychain 里存的 API Key。")
            }
            .onAppear {
                if apiKey.isEmpty { apiKey = ai.apiKey(for: provider) }
            }
        }
    }

    private func client() -> AIClient {
        AIClient(provider: provider, apiKey: apiKey, settings: ai.settings,
                 socks5Password: ai.socks5Password)
    }

    private func syncModels() async {
        busy = true; defer { busy = false }
        do {
            let models = try await client().fetchModels()
            provider.models = models
            if !models.contains(provider.selectedModel) {
                provider.selectedModel = models.first ?? ""
            }
            status = "已同步 \(models.count) 个模型。"
        } catch {
            status = "同步失败：\(error.localizedDescription)"
        }
    }

    private func test() async {
        busy = true; defer { busy = false }
        do {
            status = try await client().testConnection()
        } catch {
            status = "连接失败：\(error.localizedDescription)"
        }
    }

    private func save() {
        ai.upsertProvider(provider)
        ai.setAPIKey(apiKey, for: provider)
        dismiss()
    }
}

// MARK: - 聊天设置

struct AIChatSettingsView: View {
    @EnvironmentObject private var ai: AIStore
    @State private var socks5Password: String = ""

    var body: some View {
        ScrollView {
            VStack(spacing: GlassTheme.cardSpacing) {
                GlassCard(title: "系统提示词") {
                    TextEditor(text: $ai.settings.systemPrompt)
                        .frame(minHeight: 90)
                        .scrollContentBackground(.hidden)
                        .glassField()
                }
                GlassCard(title: "生成参数") {
                    VStack(spacing: 12) {
                        HStack {
                            Text("温度")
                            Slider(value: $ai.settings.temperature, in: 0...2, step: 0.1)
                            Text(String(format: "%.1f", ai.settings.temperature))
                                .monospacedDigit().frame(width: 36, alignment: .trailing)
                        }
                        Stepper("最大输出 Token：\(ai.settings.maxOutputTokens)",
                                value: $ai.settings.maxOutputTokens, in: 256...65536, step: 256)
                        Picker("推理强度", selection: $ai.settings.reasoningEffort) {
                            ForEach(AIReasoningEffort.allCases) { e in
                                Text(e.title).tag(e)
                            }
                        }
                        HStack {
                            Text("回复语言")
                            Spacer()
                            TextField("简体中文", text: $ai.settings.replyLanguage)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 140)
                                .glassField()
                        }
                    }
                }
                GlassCard(title: "服务器命令", footer: "允许助手在聊天所选的服务器上使用服务器命令工具。开启后，每次运行前都会请求确认。危险命令（删根目录、格式化、关机等）始终拦截。") {
                    VStack(spacing: 12) {
                        Toggle("确认服务器命令", isOn: $ai.settings.confirmCommands)
                            .tint(GlassTheme.accent)
                        Picker("执行超时", selection: $ai.settings.commandTimeoutSeconds) {
                            Text("1 分钟").tag(60)
                            Text("3 分钟").tag(180)
                            Text("5 分钟").tag(300)
                            Text("10 分钟").tag(600)
                        }
                        Stepper("工具轮数上限：\(ai.settings.maxToolRounds)",
                                value: $ai.settings.maxToolRounds, in: 1...100, step: 1)
                    }
                }
                GlassCard(title: "User Agent", footer: "自定义 User-Agent 会随每个 AI 请求发送。部分服务商仅向特定客户端应用提供某些模型。留空为默认。") {
                    TextField("默认", text: $ai.settings.customUserAgent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .glassField()
                }
                GlassCard(title: "网络 · SOCKS5 代理", footer: "开启后 AI 请求走 SOCKS5 代理。密码只存 Keychain。") {
                    VStack(spacing: 10) {
                        Toggle("启用 SOCKS5 代理", isOn: $ai.settings.socks5Enabled)
                            .tint(GlassTheme.accent)
                        if ai.settings.socks5Enabled {
                            TextField("代理主机", text: $ai.settings.socks5Host)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            HStack {
                                Text("端口")
                                Spacer()
                                TextField("1080", value: $ai.settings.socks5Port, format: .number)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 110)
                                    .glassField()
                            }
                            TextField("用户名（可空）", text: $ai.settings.socks5Username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            SecureField("密码（可空）", text: $socks5Password).glassField()
                        }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle("聊天设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { socks5Password = ai.socks5Password }
        .onDisappear {
            ai.socks5Password = socks5Password
            ai.saveSettings()
        }
        .onChange(of: ai.settings) { _, _ in ai.saveSettings() }
    }
}

// MARK: - 技能

struct AISkillsView: View {
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AISkill?
    @State private var isAdding = false

    var body: some View {
        ScrollView {
            VStack(spacing: GlassTheme.cardSpacing) {
                GlassCard {
                    Label("已启用的技能会自动提供给助手。在聊天中输入 / 可直接使用任意技能。",
                          systemImage: "sparkles")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("已启用 \(ai.enabledSkills.count)/\(ai.skills.count)")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(ai.skills) { skill in
                    GlassCard {
                        HStack(spacing: 12) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(GlassTheme.accent)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(skill.name).font(.headline)
                                    if skill.isBuiltIn {
                                        Text("内置").font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(GlassTheme.accent.opacity(0.18)))
                                    }
                                }
                                Text(skill.description)
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { skill.isEnabled },
                                set: { var s = skill; s.isEnabled = $0; ai.upsertSkill(s) }
                            ))
                            .labelsHidden()
                            .tint(GlassTheme.accent)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !skill.isBuiltIn { editing = skill } }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle("技能")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { isAdding = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $isAdding) {
            AISkillEditView(skill: AISkill(name: "", description: "", instructions: ""), isNew: true)
        }
        .sheet(item: $editing) { skill in
            AISkillEditView(skill: skill, isNew: false)
        }
    }
}

struct AISkillEditView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State var skill: AISkill
    let isNew: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "技能") {
                        VStack(spacing: 10) {
                            TextField("名称，如 deploy-check", text: $skill.name)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            TextField("一句话描述", text: $skill.description).glassField()
                            Toggle("启用", isOn: $skill.isEnabled).tint(GlassTheme.accent)
                        }
                    }
                    GlassCard(title: "指令", footer: "启用后会拼进系统提示词；聊天里 /skill 名称 也可单独调用。") {
                        TextEditor(text: $skill.instructions)
                            .frame(minHeight: 160)
                            .scrollContentBackground(.hidden)
                            .glassField()
                    }
                    if !isNew {
                        Button(role: .destructive) {
                            ai.deleteSkill(skill)
                            dismiss()
                        } label: {
                            Label("删除技能", systemImage: "trash").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(isNew ? "新建技能" : "编辑技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        ai.upsertSkill(skill)
                        dismiss()
                    }
                    .disabled(skill.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
