import SwiftUI

// MARK: - 模型设置（独立设置页）

struct AIModelSettingsView: View {
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AIProviderConfig?
    @State private var addingKind: AIProviderKind?
    @State private var showOAuthNote = false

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
                                        Text(provider.protocolKind.title)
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
                        Button(kind.isOAuth ? "\(kind.title)（暂未接入）" : kind.title) {
                            if kind.isOAuth {
                                showOAuthNote = true
                            } else {
                                addingKind = kind
                            }
                        }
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
        .alert("OpenAI (OAuth) 暂未接入", isPresented: $showOAuthNote) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("OAuth 需要 ChatGPT 账号授权流程，目前不可用，不会假装已连接。请改用 OpenAI 等 API Key 服务商。")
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
    @State private var showAPIKey = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "服务商") {
                        VStack(spacing: 10) {
                            TextField("名称", text: $provider.name).glassField()
                            Picker("协议", selection: $provider.protocolKind) {
                                ForEach(AIProtocolKind.allCases) { proto in
                                    Text(proto.title).tag(proto)
                                }
                            }
                            HStack(spacing: 8) {
                                if showAPIKey {
                                    TextField("API Key（只存 Keychain）", text: $apiKey)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .glassField()
                                } else {
                                    SecureField("API Key（只存 Keychain）", text: $apiKey)
                                        .glassField()
                                }
                                Button { showAPIKey.toggle() } label: {
                                    Image(systemName: showAPIKey ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel(showAPIKey ? "隐藏 API Key" : "显示 API Key")
                            }
                            TextField("Base URL", text: $provider.baseURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            VStack(alignment: .leading, spacing: 3) {
                                Text("接口地址预览").font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: provider.chatEndpointPreview)
                                    .font(.caption.monospaced()).lineLimit(2)
                                Text(verbatim: provider.endpoint("models")?.absoluteString ?? "")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    GlassCard(title: "模型") {
                        VStack(spacing: 8) {
                            ForEach(provider.models, id: \.self) { model in
                                HStack {
                                    Image(systemName: provider.selectedModel == model
                                          ? "checkmark.circle.fill" : "cpu")
                                        .foregroundStyle(GlassTheme.accent)
                                    Text(model).lineLimit(1)
                                        .onTapGesture { provider.selectedModel = model }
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
            let fetched = try await client().fetchModels()
            let before = AIModelList.dedup(provider.models)
            let merged = AIModelList.merged(existing: provider.models, fetched: fetched)
            provider.models = merged
            if !merged.contains(provider.selectedModel) {
                provider.selectedModel = merged.first ?? ""
            }
            let manualKept = before.filter { !fetched.contains($0) }.count
            status = "已拉取 \(fetched.count) 个模型（去重后列表共 \(merged.count) 个"
                + (manualKept > 0 ? "，保留手动添加的 \(manualKept) 个" : "")
                + "），点「保存」后生效。"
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
        provider.name = provider.name.trimmingCharacters(in: .whitespaces)
        provider.baseURL = provider.baseURL.trimmingCharacters(in: .whitespaces)
        provider.models = AIModelList.dedup(provider.models)
        if let error = AIProviderValidation.error(
            name: provider.name, baseURL: provider.baseURL,
            models: provider.models, selectedModel: provider.selectedModel,
            kind: provider.kind) {
            status = error
            return
        }
        // 新增服务商保存后自动激活为使用中
        ai.upsertProvider(provider, activate: isNew)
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
            VStack(alignment: .leading, spacing: 18) {
                section("系统提示词",
                        "每次对话开始时先发给助手的一段话，用来定它的角色和规矩，比如「你是运维助手，回答简洁」。留空就用默认提示词。") {
                    GlassCard {
                        TextEditor(text: $ai.settings.systemPrompt)
                            .frame(minHeight: 90)
                            .scrollContentBackground(.hidden)
                            .glassField()
                    }
                }

                section("温度",
                        "控制回答的随机程度：数值越低越稳重、每次回答越一致；越高越发散、更有创意。关闭后不发送这个参数，用服务商默认值。注意 Anthropic 协议开启深度思考时温度不发送（接口要求固定为 1），这里的温度那时不起作用。") {
                    GlassCard {
                        VStack(spacing: 12) {
                            Toggle("启用温度", isOn: $ai.settings.temperatureEnabled)
                                .tint(GlassTheme.accent)
                            if ai.settings.temperatureEnabled {
                                HStack {
                                    Slider(value: $ai.settings.temperature, in: 0...1, step: 0.01)
                                    Text(String(format: "%.2f", ai.settings.temperature))
                                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                                }
                            }
                        }
                    }
                }

                section("最大输出",
                        "限制助手一次回复最多写多长（按 Token 算，约等于字数）。无限制就是不设上限，由模型自己决定（Anthropic 接口必填上限，按 16384 发送；开启深度思考时上限会自动抬升到思考预算+4096，避免思考把输出挤没）；设小了长回答会被截断。") {
                    GlassCard {
                        Picker("最大输出", selection: $ai.settings.maxOutputTokens) {
                            Text("无限制").tag(0)
                            Text("500").tag(500)
                            Text("2000").tag(2000)
                            Text("8000").tag(8000)
                        }
                    }
                }

                section("推理强度",
                        "让支持深度思考的模型想多久再回答：越高想得越久、通常越准，但更慢、更耗 Token。不支持思考的模型可能直接报错（不是所有服务商都会忽略），报错时把这里关掉再试。") {
                    GlassCard {
                        Picker("推理强度", selection: $ai.settings.reasoningEffort) {
                            ForEach(AIReasoningEffort.allCases) { e in
                                Text(e.title).tag(e)
                            }
                        }
                    }
                }

                section("回复语言",
                        "要求助手用什么语言回复。选「自动」时跟随你提问的语言。") {
                    GlassCard {
                        Picker("回复语言", selection: $ai.settings.replyLanguage) {
                            ForEach(AIChatSettings.languageOptions, id: \.self) { lang in
                                Text(lang).tag(lang)
                            }
                        }
                    }
                }

                section("服务器技能",
                        "允许助手在聊天所选的服务器上使用服务器命令工具。命令确认三档：每次确认是每条普通命令都弹窗；每轮对话确认一次是本轮第一条确认后后续自动执行、发新消息重新确认；仅破坏性确认是普通命令直接执行。只读巡检不确认；破坏性命令（删文件、停服务、改防火墙等）永远标红二次确认；危险命令（删根目录、格式化、关机等）始终拦截。切后台保活只有约 30 秒量级（以系统为准），超时流式可能中断，回前台可重试且不会重跑已执行的命令。") {
                    GlassCard {
                        VStack(spacing: 12) {
                            Picker("确认服务器命令", selection: $ai.settings.confirmMode) {
                                ForEach(AICommandConfirmMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .onChange(of: ai.settings.confirmMode) { _, mode in
                                ai.settings.confirmCommands = mode != .destructiveOnly
                            }
                            Text(ai.settings.confirmMode.detail)
                                .font(.footnote).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                section("执行超时",
                        "execute_script 和 inspect_server 每条命令的超时时间。命令跑超过这个时间还没结束，App 就不再等它、把超时结果交回助手；服务器上命令可能还在继续跑。") {
                    GlassCard {
                        Picker("超时", selection: $ai.settings.commandTimeoutSeconds) {
                            ForEach(AIChatSettings.timeoutOptions, id: \.self) { seconds in
                                Text("\(seconds / 60) 分钟").tag(seconds)
                            }
                        }
                    }
                }

                section("浏览器技能",
                        "允许助手打开网页并读取渲染后文本：内置浏览器加载页面、运行 JavaScript 后取正文，脱敏后交回助手。不能点击、填表或截图。默认关闭。") {
                    GlassCard {
                        Toggle("启用浏览器技能", isOn: $ai.settings.browserSkillEnabled)
                            .tint(GlassTheme.accent)
                    }
                }

                section("用户技能",
                        "创建和管理自定义技能。启用的技能每次对话都会提供给助手，聊天里输入 / 也可直接使用。") {
                    GlassCard {
                        NavigationLink {
                            AISkillsView()
                        } label: {
                            HStack {
                                Image(systemName: "wand.and.stars")
                                    .foregroundStyle(GlassTheme.accent)
                                Text("用户技能")
                                Spacer()
                                Text("已启用 \(ai.enabledSkills.count)/\(ai.skills.count)")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }

                section("工具轮数",
                        "每条消息允许的最大工具调用轮数，达到后助手会暂停。发送新消息即可继续。") {
                    GlassCard {
                        Picker("轮数", selection: $ai.settings.maxToolRounds) {
                            ForEach(AIChatSettings.toolRoundOptions, id: \.self) { rounds in
                                Text("\(rounds)").tag(rounds)
                            }
                        }
                    }
                }

                section("User Agent",
                        "自定义 User-Agent 会随每个 AI 请求发送。部分服务商仅向特定客户端应用提供某些模型，遇到模型不可用时可试着改这个。") {
                    GlassCard {
                        VStack(spacing: 10) {
                            Picker("User Agent", selection: $ai.settings.userAgentMode) {
                                Text("默认").tag("默认")
                                Text("自定义").tag("自定义")
                            }
                            if ai.settings.userAgentMode == "自定义" {
                                TextField("自定义 User Agent", text: $ai.settings.customUserAgent)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .glassField()
                            }
                        }
                    }
                }

                section("网络",
                        "适用于聊天和模型列表请求。内置浏览器不走这个代理。代理密码只存 Keychain，不进聊天记录。开启后主机为空或端口不合法（1–65535）会直接报错阻止请求，不会悄悄改走直连。") {
                    GlassCard {
                        VStack(spacing: 10) {
                            Toggle("使用 SOCKS5 代理", isOn: Binding(
                                get: { ai.settings.socks5Selection != "无" },
                                set: { ai.settings.socks5Selection = $0 ? "自定义 SOCKS5" : "无" }
                            ))
                            .tint(GlassTheme.accent)
                            .onChange(of: ai.settings.socks5Selection) { _, selection in
                                ai.settings.socks5Enabled = selection != "无"
                            }
                            if ai.settings.socks5Selection != "无" {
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
                                if ai.settings.socks5Host.trimmingCharacters(in: .whitespaces).isEmpty {
                                    Label("代理主机为空：请求会被阻止，不会改走直连。填主机或关掉 SOCKS5。",
                                          systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(.red)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else if !(1...65535).contains(ai.settings.socks5Port) {
                                    Label("端口要在 1–65535 之间，否则请求会被阻止。",
                                          systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(.red)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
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

    /// 照参考图布局：分区标题（卡外）+ 控件卡 + 下方灰色功能解释。
    @ViewBuilder
    private func section<Content: View>(_ title: String, _ explanation: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
            content()
            Text(explanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 技能

struct AISkillsView: View {
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AISkill?
    @State private var isAdding = false
    @State private var search = ""

    private var filteredSkills: [AISkill] {
        search.isEmpty ? ai.skills
            : ai.skills.filter {
                $0.name.localizedCaseInsensitiveContains(search)
                    || $0.description.localizedCaseInsensitiveContains(search)
            }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: GlassTheme.cardSpacing) {
                GlassCard {
                    Label("已启用的技能会自动提供给助手，聊天里 /skill 名称 也可调用；已禁用的技能不能调用。skill-creator 启用时助手能用 create_skill 直接创建/更新技能落库。",
                          systemImage: "sparkles")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("已启用 \(ai.enabledSkills.count)/\(ai.skills.count)")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(filteredSkills) { skill in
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

    private var validationError: String? {
        AISkill.validationError(name: skill.name, description: skill.description,
                                instructions: skill.instructions,
                                existing: ai.skills, excludingID: skill.id)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "技能") {
                        VStack(spacing: 10) {
                            TextField("名称（小写字母、数字、连字符），如 deploy-check", text: $skill.name)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            TextField("描述：说明用途和触发时机", text: $skill.description).glassField()
                            Toggle("启用", isOn: $skill.isEnabled).tint(GlassTheme.accent)
                        }
                    }
                    if let error = validationError {
                        GlassCard {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.red)
                        }
                    }
                    GlassCard(title: "指令（Markdown）", footer: "启用后会拼进系统提示词；聊天里 /skill 名称 也可单独调用。") {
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
                        if ai.upsertSkill(skill) == nil { dismiss() }
                    }
                    .disabled(validationError != nil)
                }
            }
        }
    }
}
