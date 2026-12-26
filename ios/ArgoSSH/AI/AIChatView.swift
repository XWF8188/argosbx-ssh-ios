import SwiftUI

// MARK: - 聊天引擎

@MainActor
final class AIChatEngine: ObservableObject {
    @Published var conversation: AIConversation
    @Published var isStreaming = false
    @Published var planMode = false
    @Published var pendingCommand: PendingCommand?
    @Published var errorMessage: String?

    struct PendingCommand: Identifiable {
        let id = UUID()
        let toolName: String
        let command: String
        let serverName: String
    }

    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var streamTask: Task<Void, Never>?

    init(conversation: AIConversation) {
        self.conversation = conversation
    }

    func stop() {
        streamTask?.cancel()
        isStreaming = false
        resolveConfirm(false)
    }

    func resolveConfirm(_ approved: Bool) {
        confirmContinuation?.resume(returning: approved)
        confirmContinuation = nil
        pendingCommand = nil
    }

    private func askConfirm(tool: String, command: String, server: ServerProfile) async -> Bool {
        pendingCommand = PendingCommand(toolName: tool, command: command, serverName: server.displayName)
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    /// 发送一轮：流式回复 + 工具调用循环（上限 settings.maxToolRounds）。
    func send(text: String, ai: AIStore, server: ServerProfile?, extraSystem: String? = nil) {
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = "还没配置模型，先到「模型设置」添加服务商并选模型。"
            return
        }
        conversation.messages.append(AIMessage(role: .user, content: text))
        conversation.serverID = server?.id
        ai.upsertConversation(conversation)
        isStreaming = true
        errorMessage = nil

        streamTask = Task {
            defer { isStreaming = false }
            let client = AIClient(provider: provider, apiKey: ai.apiKey(for: provider),
                                  settings: ai.settings, socks5Password: ai.socks5Password)
            let system = buildSystemPrompt(ai: ai, server: server, extra: extraSystem)
            var rounds = 0
            while rounds <= ai.settings.maxToolRounds {
                rounds += 1
                var assistantText = ""
                var toolCalls: [AIToolCall] = []
                let assistantIndex = conversation.messages.count
                conversation.messages.append(AIMessage(role: .assistant, content: ""))
                do {
                    let toolsEnabled = AIPlanGuard.toolsEnabled(planMode: planMode, hasServer: server != nil)
                    for try await event in client.streamChat(system: system,
                                                             history: Array(conversation.messages.dropLast()),
                                                             toolsEnabled: toolsEnabled) {
                        switch event {
                        case .textDelta(let delta):
                            assistantText += delta
                            conversation.messages[assistantIndex].content = assistantText
                        case .toolCalls(let calls):
                            toolCalls = calls
                        case .usage(let usage):
                            conversation.usage.add(usage)
                        case .finished:
                            break
                        }
                    }
                } catch {
                    if assistantText.isEmpty {
                        conversation.messages.remove(at: assistantIndex)
                    }
                    if !(error is CancellationError) {
                        errorMessage = error.localizedDescription
                    }
                    ai.upsertConversation(conversation)
                    return
                }
                if assistantText.isEmpty, toolCalls.isEmpty {
                    conversation.messages.remove(at: assistantIndex)
                }
                ai.upsertConversation(conversation)

                guard let server, !toolCalls.isEmpty, !planMode else { return }
                for call in toolCalls {
                    let result = await runTool(call, ai: ai, server: server)
                    conversation.messages.append(AIMessage(role: .tool, content: result, toolName: call.name))
                    ai.upsertConversation(conversation)
                }
                if rounds > ai.settings.maxToolRounds {
                    conversation.messages.append(AIMessage(
                        role: .assistant,
                        content: "已达到工具轮数上限（\(ai.settings.maxToolRounds)），先暂停。发送新消息即可继续。"))
                    ai.upsertConversation(conversation)
                    return
                }
            }
        }
    }

    private func buildSystemPrompt(ai: AIStore, server: ServerProfile?, extra: String?) -> String {
        var parts = [ai.settings.systemPrompt,
                     "回复语言：\(ai.settings.replyLanguage)。"]
        if planMode {
            parts.append("当前是计划模式：只给出分析与执行计划，不要调用工具，不要真的执行命令。")
        } else if let server {
            parts.append("目标服务器：\(server.displayName)（\(server.username)@\(server.host):\(server.port)）。需要查看或操作服务器时用 inspect_server（只读巡检）/ execute_script（执行命令）工具。")
        } else {
            parts.append("当前没有选目标服务器，只能纯聊天，不能执行服务器命令。")
        }
        for skill in ai.enabledSkills {
            parts.append("技能「\(skill.name)」：\(skill.description)\n\(skill.instructions)")
        }
        if let extra { parts.append(extra) }
        return parts.joined(separator: "\n\n")
    }

    private func runTool(_ call: AIToolCall, ai: AIStore, server: ServerProfile) async -> String {
        // Plan 模式硬边界：即使模型硬发工具调用也直接拒绝，绝不执行
        guard !planMode else { return AIPlanGuard.blockedMessage }
        let command = call.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return "工具参数里没有命令。" }
        if let reason = DangerCommandGuard.blockReason(for: command) {
            return "已拦截危险命令（\(reason)）：\(command)"
        }
        if call.name == "inspect_server", !DangerCommandGuard.isReadOnly(command) {
            return "inspect_server 只允许只读命令，这条不算只读，已拒绝：\(command)。需要改状态请用 execute_script。"
        }
        if ai.settings.confirmCommands {
            let approved = await askConfirm(tool: call.name, command: command, server: server)
            guard approved else { return "用户拒绝执行：\(command)" }
        }
        guard let password = KeychainStore.password(for: server.id) else {
            return "没找到这台服务器保存的 SSH 密码，先在服务器列表编辑里补上。"
        }
        return await executeSSH(command: command, server: server, password: password,
                                timeout: ai.settings.commandTimeoutSeconds)
    }

    private func executeSSH(command: String, server: ServerProfile, password: String, timeout: Int) async -> String {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var output = ""
                for await event in SSHService.run(server: server, password: password, command: command) {
                    switch event {
                    case .log(let text): output += text
                    case .failed(let message): output += "\n[失败] \(message)"
                    case .notice, .finished: break
                    }
                    if output.count > 12000 { break }
                }
                return output.isEmpty ? "（无输出）" : String(output.prefix(12000))
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 1)) * 1_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? "执行超时（\(timeout) 秒），已放弃等待。服务器上命令可能还在跑。"
        }
    }
}

// MARK: - 聊天页

struct AIChatView: View {
    @EnvironmentObject private var ai: AIStore
    @EnvironmentObject private var serverStore: ServerStore
    @StateObject private var engine: AIChatEngine
    @State private var input: String = ""
    @State private var showHistory = false
    @State private var showServerPicker = false
    @State private var showModelSettings = false
    @State private var showChatSettings = false
    @State private var showSkills = false
    @State private var selectedServerID: UUID?

    init(conversation: AIConversation = AIConversation(), preselectedServer: ServerProfile? = nil) {
        _engine = StateObject(wrappedValue: AIChatEngine(conversation: conversation))
        _selectedServerID = State(initialValue: preselectedServer?.id ?? conversation.serverID)
    }

    private var selectedServer: ServerProfile? {
        serverStore.servers.first { $0.id == selectedServerID }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: GlassTheme.cardSpacing) {
                        if engine.conversation.messages.isEmpty {
                            emptyState
                        }
                        ForEach(engine.conversation.messages) { message in
                            messageRow(message).id(message.id)
                        }
                        if engine.isStreaming {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(engine.planMode ? "计划中…" : "思考中…")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                        if let error = engine.errorMessage {
                            GlassCard {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.footnote).foregroundStyle(.red)
                            }
                        }
                    }
                    .padding(.horizontal, GlassTheme.pagePadding)
                    .padding(.vertical, GlassTheme.cardSpacing)
                }
                .onChange(of: engine.conversation.messages.count) { _, _ in
                    if let last = engine.conversation.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            if engine.planMode {
                Label("计划模式：只出方案，不执行任何服务器命令", systemImage: "list.bullet.clipboard")
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(GlassTheme.accent.opacity(0.85))
            }
            inputBar
        }
        .glassPage()
        .navigationTitle(ai.activeProvider?.selectedModel ?? "AI 聊天")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newChat() } label: { Label("新聊天", systemImage: "plus.circle") }
                    Button { showHistory = true } label: { Label("聊天历史", systemImage: "clock.arrow.circlepath") }
                    Divider()
                    Button { showModelSettings = true } label: { Label("模型设置", systemImage: "cpu") }
                    Button { showChatSettings = true } label: { Label("聊天设置", systemImage: "slider.horizontal.3") }
                    Button { showSkills = true } label: { Label("技能", systemImage: "sparkles") }
                    Divider()
                    Section("Token 用量") {
                        Text("总计：\(TokenUsage.format(engine.conversation.usage.totalTokens))")
                        Text("输入：\(TokenUsage.format(engine.conversation.usage.inputTokens))")
                        Text("缓存输入：\(TokenUsage.format(engine.conversation.usage.cachedInputTokens))")
                        Text("输出：\(TokenUsage.format(engine.conversation.usage.outputTokens))")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showHistory) {
            AIHistoryView { conversation in
                engine.conversation = conversation
                selectedServerID = conversation.serverID
            }
        }
        .sheet(isPresented: $showServerPicker) {
            AIServerPickerView(selectedServerID: $selectedServerID)
        }
        .sheet(isPresented: $showModelSettings) {
            NavigationStack { AIModelSettingsView() }
        }
        .sheet(isPresented: $showChatSettings) {
            NavigationStack { AIChatSettingsView() }
        }
        .sheet(isPresented: $showSkills) {
            NavigationStack { AISkillsView() }
        }
        .confirmationDialog("在 \(engine.pendingCommand?.serverName ?? "") 上执行命令？",
                            isPresented: Binding(get: { engine.pendingCommand != nil },
                                                 set: { if !$0 { engine.resolveConfirm(false) } }),
                            titleVisibility: .visible) {
            Button("执行") { engine.resolveConfirm(true) }
            Button("拒绝", role: .cancel) { engine.resolveConfirm(false) }
        } message: {
            Text(engine.pendingCommand.map { "[\($0.toolName)] \($0.command)" } ?? "")
        }
    }

    private var emptyState: some View {
        VStack(spacing: GlassTheme.cardSpacing) {
            VStack(spacing: 6) {
                Text("需要我帮你处理什么？").font(.title3.bold())
                Text(selectedServer == nil
                     ? "在下方选择服务器后我可以直接巡检和执行命令，或直接提问纯聊天。"
                     : "已选目标服务器：\(selectedServer?.displayName ?? "")，可以直接让我巡检或执行。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 24)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: GlassTheme.cardSpacing) {
                ForEach(AIQuickPrompt.all) { prompt in
                    Button {
                        engine.send(text: prompt.text, ai: ai, server: selectedServer)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: prompt.icon)
                                .foregroundStyle(GlassTheme.accent)
                            Text(prompt.text)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(GlassTheme.cardPadding)
                        .glassEffect(.regular.interactive(),
                                     in: .rect(cornerRadius: GlassTheme.cardRadius))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: AIMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.content)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(GlassTheme.accent.opacity(0.85)))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
            }
        case .assistant:
            GlassCard {
                Text(markdown(message.content.isEmpty ? "…" : message.content))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        case .tool:
            GlassCard(title: "工具 · \(message.toolName ?? "")") {
                Text(message.content)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        case .system:
            EmptyView()
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private var inputBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("消息（/ 查看斜杠命令）", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .glassField()
                if engine.isStreaming {
                    Button { engine.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.title2)
                    }
                    .accessibilityLabel("停止")
                } else {
                    Button { submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("发送")
                }
            }
            HStack(spacing: 8) {
                Button { newChat() } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.glass)
                .accessibilityLabel("新聊天")
                Button { input = "/" } label: {
                    Text("/").font(.headline)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("斜杠命令")
                Button {
                    engine.planMode.toggle()
                } label: {
                    Label("计划", systemImage: "list.bullet.clipboard")
                        .foregroundStyle(engine.planMode ? .white : .primary)
                }
                .buttonStyle(.glass)
                .background(engine.planMode
                            ? RoundedRectangle(cornerRadius: 999).fill(GlassTheme.accent)
                            : RoundedRectangle(cornerRadius: 999).fill(Color.clear))
                Button { showServerPicker = true } label: {
                    Label(selectedServer?.displayName ?? "Select Server",
                          systemImage: "server.rack")
                        .lineLimit(1)
                }
                .buttonStyle(.glass)
                Spacer()
                Text(TokenUsage.format(engine.conversation.usage.totalTokens))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.subheadline)
        }
        .padding(.horizontal, GlassTheme.pagePadding)
        .padding(.vertical, 10)
    }

    private func newChat() {
        engine.stop()
        engine.conversation = AIConversation()
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        if let command = AISlashCommand.parse(text) {
            handleSlash(command, raw: text)
            return
        }
        engine.send(text: text, ai: ai, server: selectedServer)
    }

    private func handleSlash(_ command: AISlashCommand, raw: String) {
        switch command {
        case .help:
            appendLocal(AISlashCommand.helpText)
        case .newChat:
            newChat()
        case .clear:
            engine.conversation.messages = []
            engine.conversation.usage = TokenUsage()
            ai.upsertConversation(engine.conversation)
        case .plan(let value):
            engine.planMode = value ?? !engine.planMode
            appendLocal(engine.planMode ? "计划模式已开：只出计划，不执行命令。" : "计划模式已关。")
        case .usage:
            let u = engine.conversation.usage
            appendLocal("Token 用量：总计 \(TokenUsage.format(u.totalTokens)) · 输入 \(TokenUsage.format(u.inputTokens)) · 缓存输入 \(TokenUsage.format(u.cachedInputTokens)) · 输出 \(TokenUsage.format(u.outputTokens))")
        case .model:
            showModelSettings = true
        case .server:
            showServerPicker = true
        case .skills:
            showSkills = true
        case .skill(let name, let rest):
            guard let skill = ai.skills.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                appendLocal("没有名为「\(name)」的技能，/skills 查看。")
                return
            }
            let question = rest.isEmpty ? "请按技能「\(skill.name)」处理。" : rest
            engine.send(text: question, ai: ai, server: selectedServer,
                        extraSystem: "本次必须使用技能「\(skill.name)」：\(skill.instructions)")
        case .unknown(let cmd):
            appendLocal("未知命令 /\(cmd)。\n\(AISlashCommand.helpText)")
        }
    }

    private func appendLocal(_ text: String) {
        engine.conversation.messages.append(AIMessage(role: .assistant, content: text))
        ai.upsertConversation(engine.conversation)
    }
}

// MARK: - 历史 / 目标服务器

struct AIHistoryView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    var onPick: (AIConversation) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if ai.conversations.isEmpty {
                        GlassCard { Text("还没有聊天历史。").foregroundStyle(.secondary) }
                    }
                    ForEach(ai.conversations) { conversation in
                        GlassCard {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(conversation.title).font(.headline).lineLimit(1)
                                    Text("\(conversation.messages.count) 条 · \(TokenUsage.format(conversation.usage.totalTokens)) tokens")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    ai.deleteConversation(conversation)
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.glass)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onPick(conversation)
                                dismiss()
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("聊天历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct AIServerPickerView: View {
    @EnvironmentObject private var serverStore: ServerStore
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedServerID: UUID?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard {
                        Label(selectedServerID == nil
                              ? "Nothing selected — the assistant can only chat."
                              : "已选目标服务器，AI 可经 SSH 巡检/执行命令。",
                              systemImage: "bubble.left.and.bubble.right")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("服务器").font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(serverStore.servers) { server in
                        GlassCard {
                            HStack(spacing: 10) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(GlassTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.displayName).font(.headline)
                                    Text(verbatim: "\(server.username)@\(server.host):\(server.port)")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).minimumScaleFactor(0.5)
                                }
                                Spacer()
                                Image(systemName: selectedServerID == server.id
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedServerID == server.id
                                                     ? GlassTheme.accent : .secondary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedServerID = selectedServerID == server.id ? nil : server.id
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("目标服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("清空") { selectedServerID = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
