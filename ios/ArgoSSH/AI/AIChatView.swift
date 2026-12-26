import SwiftUI
import PhotosUI
import Combine
import UIKit
import UniformTypeIdentifiers

// MARK: - 聊天引擎

@MainActor
final class AIChatEngine: ObservableObject {
    @Published var conversation: AIConversation
    @Published var isStreaming = false
    @Published var planMode = false
    @Published var pendingCommand: PendingCommand?
    @Published var errorMessage: String?
    /// 失败后可点「重试」续接（只重试模型请求，不重跑已执行的服务器命令）
    @Published var canRetry = false
    /// /compact 压缩中（调模型生成摘要；失败保留原文）
    @Published var isCompacting = false
    /// 上一轮服务商没返回 usage（用量统计没计入，要明示不能装作 0）
    @Published var lastUsageMissing = false

    struct PendingCommand: Identifiable {
        let id = UUID()
        let toolName: String
        let command: String
        let serverName: String
        /// 破坏性命令标红原因；非空时确认弹窗红色警告 + 二次确认
        var destructiveWarnings: [String] = []
    }

    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var streamTask: Task<Void, Never>?
    private let backgroundKeeper = BackgroundTaskKeeper()
    private var lifecycleCancellables: Set<AnyCancellable> = []
    /// 本轮期间切过后台（断流多半因此，回前台自动重试一次）
    private var appWasBackgroundedThisTurn = false
    private var autoRetriedThisTurn = false
    private var pendingAutoRetry = false
    private var executedToolCountThisTurn = 0
    /// 本轮对话已确认过普通命令（每轮确认一次策略用；发新消息重置）
    private var confirmedThisTurn = false
    /// 递增令牌：用户停止/新发消息后，旧的延迟自动重试作废
    private var retryGeneration = 0

    private struct TurnContext {
        weak var ai: AIStore?
        var server: ServerProfile?
        var extraSystem: String?
    }
    private var lastContext: TurnContext?

    init(conversation: AIConversation) {
        self.conversation = conversation
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    if self.isStreaming { self.appWasBackgroundedThisTurn = true }
                }
            }
            .store(in: &lifecycleCancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    guard self.pendingAutoRetry, !self.isStreaming else { return }
                    self.pendingAutoRetry = false
                    self.retryInternal()
                }
            }
            .store(in: &lifecycleCancellables)
    }

    func stop() {
        retryGeneration += 1
        pendingAutoRetry = false
        canRetry = false
        streamTask?.cancel()
        isStreaming = false
        backgroundKeeper.end()
        resolveConfirm(false)
    }

    /// 用户点「重试」：只重新发模型请求续接，历史里的工具结果保留，
    /// 已执行的服务器命令绝不重跑。
    func retry() {
        guard !isStreaming else { return }
        pendingAutoRetry = false
        autoRetriedThisTurn = false
        appWasBackgroundedThisTurn = false
        retryInternal()
    }

    /// /compact：调当前模型把历史压成摘要，成功才替换；失败保留原文。
    func compact(ai: AIStore) {
        guard !isStreaming, !isCompacting else { return }
        guard AICompactLogic.canCompact(messages: conversation.messages) else {
            errorMessage = "对话还太短，不用压缩。"
            return
        }
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = "还没配置模型，先到「模型设置」添加服务商并选模型。"
            return
        }
        let original = conversation.messages
        isCompacting = true
        errorMessage = nil
        backgroundKeeper.begin(name: "AICompact")
        streamTask = Task {
            defer {
                isCompacting = false
                backgroundKeeper.end()
            }
            let client = AIClient(provider: provider, apiKey: ai.apiKey(for: provider),
                                  settings: ai.settings, socks5Password: ai.socks5Password)
            var summary = ""
            do {
                for try await event in client.streamChat(
                    system: AICompactLogic.summaryInstruction,
                    history: [AIMessage(role: .user,
                                        content: AICompactLogic.transcript(messages: original,
                                                           knownSecrets: knownSecrets(ai: ai, server: lastContext?.server)))],
                    toolsEnabled: false) {
                    switch event {
                    case .textDelta(let delta): summary += delta
                    case .usage(let usage): conversation.usage.add(usage)
                    default: break
                    }
                }
            } catch {
                if !(error is CancellationError) {
                    errorMessage = "压缩失败，原文已保留：\(error.localizedDescription)"
                }
                return
            }
            guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                errorMessage = "压缩失败（模型没返回摘要），原文已保留。"
                return
            }
            conversation.messages = AICompactLogic.replacedMessages(summary: summary)
            conversation.contextTokens = 0
            ai.upsertConversation(conversation)
        }
    }

    /// 本机已知真实凭据（脱敏器精确打码用）：各服务商 API Key、SOCKS5 密码、目标服务器 SSH 密码。
    /// 只在本机内存里传给脱敏器，绝不进系统提示词/模型上下文。
    private func knownSecrets(ai: AIStore, server: ServerProfile?) -> [String] {
        var secrets = ai.providers.map { ai.apiKey(for: $0) }
        secrets.append(ai.socks5Password)
        if let server, let password = KeychainStore.password(for: server.id) {
            secrets.append(password)
        }
        return secrets.filter { !$0.isEmpty }
    }

    private func retryInternal() {
        guard !isStreaming, let context = lastContext, let ai = context.ai else { return }
        // 重试是新的一轮确认：普通命令重新确认，不沿用上一轮的「已确认」
        confirmedThisTurn = false
        canRetry = false
        errorMessage = nil
        runTurn(ai: ai, server: context.server, extraSystem: context.extraSystem)
    }

    func resolveConfirm(_ approved: Bool) {
        confirmContinuation?.resume(returning: approved)
        confirmContinuation = nil
        pendingCommand = nil
    }

    private func askConfirm(tool: String, command: String, server: ServerProfile) async -> Bool {
        pendingCommand = PendingCommand(toolName: tool, command: command, serverName: server.displayName,
                                        destructiveWarnings: AIDestructiveGuard.warnings(for: command))
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    /// 发送一轮：流式回复 + 工具调用循环（上限 settings.maxToolRounds）。
    func send(text: String, attachments: [AIAttachment] = [], ai: AIStore, server: ServerProfile?, extraSystem: String? = nil) {
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = "还没配置模型，先到「模型设置」添加服务商并选模型。"
            return
        }
        conversation.messages.append(AIMessage(role: .user, content: text, attachments: attachments))
        conversation.serverID = server?.id
        ai.recordSent(text)
        ai.markOpen(conversation.id)
        ai.upsertConversation(conversation)
        retryGeneration += 1
        appWasBackgroundedThisTurn = false
        autoRetriedThisTurn = false
        pendingAutoRetry = false
        executedToolCountThisTurn = 0
        confirmedThisTurn = false
        lastUsageMissing = false
        runTurn(ai: ai, server: server, extraSystem: extraSystem)
    }

    /// 跑一轮模型请求 + 工具循环。重试也走这里：不追加用户消息，
    /// 历史（含已执行的工具结果）原样发给模型续接，不重跑命令。
    private func runTurn(ai: AIStore, server: ServerProfile?, extraSystem: String?) {
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = "还没配置模型，先到「模型设置」添加服务商并选模型。"
            canRetry = false
            return
        }
        lastContext = TurnContext(ai: ai, server: server, extraSystem: extraSystem)
        isStreaming = true
        errorMessage = nil
        canRetry = false
        // 流式回复/工具执行期间申请后台时间，切后台不立刻断流
        backgroundKeeper.begin(name: "AIChatTurn")

        streamTask = Task {
            defer {
                isStreaming = false
                backgroundKeeper.end()
                if pendingAutoRetry,
                   UIApplication.shared.applicationState == .active {
                    pendingAutoRetry = false
                    let generation = retryGeneration
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard !self.isStreaming,
                              self.retryGeneration == generation else { return }
                        self.retryInternal()
                    }
                }
            }
            let client = AIClient(provider: provider, apiKey: ai.apiKey(for: provider),
                                  settings: ai.settings, socks5Password: ai.socks5Password)
            let system = buildSystemPrompt(ai: ai, server: server, extra: extraSystem)
            var rounds = 0
            while rounds < ai.settings.maxToolRounds {
                rounds += 1
                var assistantText = ""
                var reasoningText = ""
                var toolCalls: [AIToolCall] = []
                let assistantIndex = conversation.messages.count
                conversation.messages.append(AIMessage(role: .assistant, content: ""))
                var sawUsageThisRound = false
                do {
                    let toolsEnabled = AIPlanGuard.toolsEnabled(planMode: planMode, hasServer: server != nil)
                    let secrets = knownSecrets(ai: ai, server: server)
                    // 本地命令消息不进模型历史；其余全角色（含用户消息与附件文本）
                    // 发出前脱敏，已知凭据精确打码
                    let historyForModel = conversation.messages.dropLast()
                        .filter { !$0.isLocalOnly }
                        .map { message -> AIMessage in
                            var copy = message
                            copy.content = AISecretRedactor.redacted(message.content,
                                                                     knownSecrets: secrets)
                            copy.attachments = message.attachments.map { att in
                                var a = att
                                if let text = a.textContent {
                                    a.textContent = AISecretRedactor.redacted(text, knownSecrets: secrets)
                                }
                                if let note = a.note {
                                    a.note = AISecretRedactor.redacted(note, knownSecrets: secrets)
                                }
                                return a
                            }
                            return copy
                        }
                    for try await event in client.streamChat(system: system,
                                                             history: historyForModel,
                                                             toolsEnabled: toolsEnabled,
                                                             browserEnabled: ai.settings.browserSkillEnabled && !planMode,
                                                             memoryEnabled: conversation.memoryEnabled && !planMode,
                                                             skillCreatorEnabled: !planMode && ai.enabledSkills.contains { $0.name == AISkill.skillCreator.name }) {
                        switch event {
                        case .textDelta(let delta):
                            assistantText += delta
                            conversation.messages[assistantIndex].content = assistantText
                        case .reasoningDelta(let delta):
                            reasoningText += delta
                            conversation.messages[assistantIndex].reasoning = reasoningText
                        case .toolCalls(let calls):
                            toolCalls = calls
                        case .usage(let usage):
                            sawUsageThisRound = true
                            conversation.usage.add(usage)
                            conversation.contextTokens = usage.inputTokens
                        case .finished:
                            break
                        }
                    }
                } catch {
                    // 失败的这一截回复丢弃，重试时模型重新生成，避免重复/半截
                    if conversation.messages.indices.contains(assistantIndex) {
                        conversation.messages.remove(at: assistantIndex)
                    }
                    ai.upsertConversation(conversation)
                    let isCancellation = error is CancellationError
                        || (error as? URLError)?.code == .cancelled
                    let errorCode = (error as? URLError)?.code.rawValue
                    let decision = AIRetryPolicy.decide(
                        errorCode: errorCode,
                        isCancellation: isCancellation,
                        alreadyAutoRetried: autoRetriedThisTurn,
                        appWasBackgrounded: appWasBackgroundedThisTurn,
                        executedToolCount: executedToolCountThisTurn)
                    switch decision {
                    case .none:
                        break
                    case .autoRetryModelOnly:
                        autoRetriedThisTurn = true
                        if UIApplication.shared.applicationState == .active {
                            errorMessage = "刚才切后台网络中断了，正在自动重试（已执行的命令不会重跑）…"
                            let generation = retryGeneration
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_000_000_000)
                                guard !self.isStreaming,
                                      self.retryGeneration == generation else { return }
                                self.retryInternal()
                            }
                        } else {
                            // 还在后台：等回前台再自动重试，不在后台空耗
                            pendingAutoRetry = true
                            errorMessage = "切后台时网络连接中断了，回到 App 后会自动重试。已执行的服务器命令不会重跑。"
                            canRetry = true
                        }
                    case .manualRetry:
                        errorMessage = AIRetryPolicy.friendlyMessage(
                            errorCode: errorCode,
                            original: error.localizedDescription,
                            appWasBackgrounded: appWasBackgroundedThisTurn)
                        canRetry = true
                    }
                    return
                }
                if !sawUsageThisRound { lastUsageMissing = true }
                if assistantText.isEmpty, reasoningText.isEmpty, toolCalls.isEmpty {
                    conversation.messages.remove(at: assistantIndex)
                }
                ai.upsertConversation(conversation)

                guard !toolCalls.isEmpty, !planMode,
                      server != nil || ai.settings.browserSkillEnabled
                        || conversation.memoryEnabled
                        || ai.enabledSkills.contains(where: { $0.name == AISkill.skillCreator.name })
                else { return }
                for call in toolCalls {
                    let started = Date()
                    let result = await runTool(call, ai: ai, server: server)
                    executedToolCountThisTurn += 1
                    let command = call.name == "browser_open" ? call.url
                        : (call.name == "save_memory" ? call.argument("content")
                           : (call.name == "create_skill"
                              ? "\(call.argument("name"))：\(call.argument("description"))"
                              : call.command))
                    conversation.messages.append(AIMessage(
                        role: .tool, content: result, toolName: call.name,
                        toolCommand: command.isEmpty ? nil : AISecretRedactor.redacted(command, knownSecrets: knownSecrets(ai: ai, server: server)),
                        toolDurationSeconds: Date().timeIntervalSince(started),
                        toolSucceeded: !AIToolCardLogic.isFailureResult(result)))
                    ai.upsertConversation(conversation)
                }
                if rounds >= ai.settings.maxToolRounds {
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
        AISystemPromptBuilder.build(
            userPrompt: ai.settings.systemPrompt,
            replyLanguage: ai.settings.replyLanguage,
            planMode: planMode,
            browserEnabled: ai.settings.browserSkillEnabled,
            serverName: server?.displayName,
            skills: ai.enabledSkills,
            memories: ai.memories,
            memoryEnabled: conversation.memoryEnabled,
            extra: extra)
    }

    /// 工具结果回喂模型前统一脱敏；存进历史/UI 展示的也是脱敏版。
    private func runTool(_ call: AIToolCall, ai: AIStore, server: ServerProfile?) async -> String {
        let raw = await runToolRaw(call, ai: ai, server: server)
        let secrets = knownSecrets(ai: ai, server: server)
        let result = AISecretRedactor.redact(raw, knownSecrets: secrets)
        // 先脱敏后截断并标注，免得凭据被切一半漏残片、也免得模型以为输出就这么多
        var text = AISecretRedactor.redactedTruncated(result.text, limit: 12_000)
        if result.count > 0 {
            text += "\n[已脱敏 \(result.count) 处凭据，原文未发送给模型]"
        }
        return text
    }

    private func runToolRaw(_ call: AIToolCall, ai: AIStore, server: ServerProfile?) async -> String {
        // Plan 模式硬边界：即使模型硬发工具调用也直接拒绝，绝不执行
        guard !planMode else { return AIPlanGuard.blockedMessage }
        // 未知工具名直接拒绝（模型编的工具不许落到服务器命令分支）
        let knownTools: Set<String> = ["inspect_server", "execute_script",
                                       "browser_open", "save_memory", "create_skill"]
        guard knownTools.contains(call.name) else {
            return "未知工具「\(call.name)」，已拒绝。可用工具：inspect_server / execute_script / browser_open / save_memory / create_skill（按启用情况）。"
        }
        if call.name == "create_skill" {
            guard ai.enabledSkills.contains(where: { $0.name == AISkill.skillCreator.name }) else {
                return "skill-creator 技能未启用，没有创建技能。到「技能」页启用后再试。"
            }
            return ai.createSkillFromTool(
                name: call.argument("name"),
                description: call.argument("description"),
                instructions: call.argument("instructions"),
                knownSecrets: knownSecrets(ai: ai, server: server))
        }
        if call.name == "save_memory" {
            guard conversation.memoryEnabled else {
                return "本对话记忆已关闭，没有写入。用 /memory 开启后再记。"
            }
            return ai.addMemory(call.argument("content"),
                                knownSecrets: knownSecrets(ai: ai, server: server))
                ? "已写入记忆库。"
                : "内容为空，没有写入记忆。"
        }
        if call.name == "browser_open" {
            guard ai.settings.browserSkillEnabled else { return "浏览器技能未启用。" }
            return await AIBrowserTool.fetchText(urlString: call.url)
        }
        guard let server else { return "没有选目标服务器，不能执行服务器命令。" }
        let command = call.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return "工具参数里没有命令。" }
        if let reason = DangerCommandGuard.blockReason(for: command) {
            return "已拦截危险命令（\(reason)）：\(command)"
        }
        if call.name == "inspect_server", !DangerCommandGuard.isReadOnly(command) {
            return "inspect_server 只允许只读命令，这条不算只读，已拒绝：\(command)。需要改状态请用 execute_script。"
        }
        let decision = AIConfirmPolicy.decide(
            mode: ai.settings.confirmMode,
            isReadOnly: call.name == "inspect_server",
            isDestructive: AIDestructiveGuard.isDestructive(command),
            alreadyConfirmedThisTurn: confirmedThisTurn)
        if decision != .execute {
            let approved = await askConfirm(tool: call.name, command: command, server: server)
            guard approved else { return "用户拒绝执行：\(command)" }
            if decision == .confirm { confirmedThisTurn = true }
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
                    if output.count > 200_000 { break }
                }
                if output.isEmpty { return "（无输出）" }
                // 这里只防内存爆；给模型的 12000 字截断在 runTool 脱敏后做并标注
                if output.count > 200_000 {
                    return String(output.prefix(200_000))
                        + "\n[输出过长，已在 200000 字处停止收集]"
                }
                return output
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

// MARK: - 多会话管理（Open Chats 后台切换，流式不中断）

@MainActor
final class AIChatSessionManager: ObservableObject {
    @Published private(set) var currentID: UUID
    private var engines: [UUID: AIChatEngine] = [:]
    private var cancellable: AnyCancellable?

    init(conversation: AIConversation) {
        currentID = conversation.id
        engines[conversation.id] = AIChatEngine(conversation: conversation)
        observeCurrent()
    }

    var current: AIChatEngine {
        if let engine = engines[currentID] { return engine }
        let engine = AIChatEngine(conversation: AIConversation(id: currentID))
        engines[currentID] = engine
        return engine
    }

    func switchTo(_ conversation: AIConversation) {
        if engines[conversation.id] == nil {
            engines[conversation.id] = AIChatEngine(conversation: conversation)
        }
        currentID = conversation.id
        observeCurrent()
    }

    @discardableResult
    func newChat() -> AIConversation {
        let conversation = AIConversation()
        engines[conversation.id] = AIChatEngine(conversation: conversation)
        currentID = conversation.id
        observeCurrent()
        return conversation
    }

    /// Open Chats 徽标：生成中 / 待确认（引擎还在内存里才有，关掉的没有）
    func badge(for conversationID: UUID) -> String? {
        guard let engine = engines[conversationID] else { return nil }
        if engine.pendingCommand != nil { return "待确认" }
        if engine.isStreaming || engine.isCompacting { return "生成中" }
        return nil
    }

    /// 关闭/删除会话时处理引擎：停流、拒掉待确认、移出内存；
    /// 关的是当前会话则切到另一个打开的（没有就新建空会话，不入库）。
    func closeEngine(_ conversationID: UUID, fallback: AIConversation?) {
        if let engine = engines[conversationID] {
            engine.stop()
            engines[conversationID] = nil
        }
        if currentID == conversationID {
            if let fallback, fallback.id != conversationID {
                switchTo(fallback)
            } else {
                _ = newChat()
            }
        }
    }

    private func observeCurrent() {
        cancellable = engines[currentID]?.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

// MARK: - 聊天页

struct AIChatView: View {
    @EnvironmentObject private var ai: AIStore
    @EnvironmentObject private var serverStore: ServerStore
    @StateObject private var sessions: AIChatSessionManager
    @StateObject private var voice = AIVoiceInputController()
    @State private var input: String = ""
    @State private var attachments: [AIAttachment] = []
    @State private var showHistory = false
    @State private var showOpenChats = false
    @State private var showSentMessages = false
    @State private var showUsage = false
    @State private var showSkillPanel = false
    @State private var showBrowser = false
    @State private var showServerPicker = false
    @State private var showModelSettings = false
    @State private var showChatSettings = false
    @State private var showSkills = false
    @State private var showMemories = false
    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var showVideoPicker = false
    @State private var showCamera = false
    @State private var cameraUnavailable = false
    @State private var photoItem: PhotosPickerItem?
    @State private var videoItem: PhotosPickerItem?
    @State private var selectedServerID: UUID?
    /// 自动滚动跟随：流式时跟到底；手动上滑后停，滑回底部/点浮钮恢复
    @State private var followBottom = true
    @State private var userDragging = false
    /// 是否在底部（只由滚动位置决定，浮钮可见性只看它，不看跟随状态）
    @State private var isNearBottom = true

    private var engine: AIChatEngine { sessions.current }

    init(conversation: AIConversation = AIConversation(), preselectedServer: ServerProfile? = nil) {
        _sessions = StateObject(wrappedValue: AIChatSessionManager(conversation: conversation))
        _selectedServerID = State(initialValue: preselectedServer?.id ?? conversation.serverID)
    }

    private var selectedServer: ServerProfile? {
        serverStore.servers.first { $0.id == selectedServerID }
    }

    /// 流式内容变化签名：正文/思考增长都触发跟随滚动
    private var streamSignature: Int {
        let last = engine.conversation.messages.last
        return (last?.content.count ?? 0) + (last?.reasoning?.count ?? 0)
            + engine.conversation.messages.count * 1_000_000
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
                        if engine.isStreaming || engine.isCompacting {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(engine.isCompacting ? "正在把对话压缩成摘要…"
                                     : (engine.planMode ? "计划中…" : "思考中…"))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                        if let error = engine.errorMessage {
                            GlassCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label(error, systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(.red)
                                    if engine.canRetry && !engine.isStreaming {
                                        Button {
                                            engine.retry()
                                        } label: {
                                            Label("重试（不重跑已执行的命令）",
                                                  systemImage: "arrow.clockwise")
                                        }
                                        .buttonStyle(.glass)
                                    }
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("chat-bottom")
                    }
                    .padding(.horizontal, GlassTheme.pagePadding)
                    .padding(.vertical, GlassTheme.cardSpacing)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { _ in userDragging = true }
                        .onEnded { _ in
                            // 等惯性滑动结束再放开，避免误判跟随状态
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                userDragging = false
                            }
                        })
                .onScrollGeometryChange(for: Double.self) { geo in
                    Double(geo.contentSize.height - geo.contentOffset.y
                        - geo.containerSize.height)
                } action: { _, distance in
                    // 浮钮只看距底部距离（滞回防闪烁）：不在底部就稳定显示，
                    // 手动滑动/流式增长/键盘弹出都不会让它忽隐忽现
                    let near = AIScrollBottomLogic.isNearBottom(
                        distanceFromBottom: distance, wasNearBottom: isNearBottom)
                    if near != isNearBottom { isNearBottom = near }
                    // 只有手动滑动才改变跟随状态；流式长高不算手动上滑
                    if userDragging { followBottom = near }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isNearBottom {
                        Button {
                            followBottom = true
                            isNearBottom = true
                            withAnimation { proxy.scrollTo("chat-bottom", anchor: .bottom) }
                        } label: {
                            Label("回到底部", systemImage: "arrow.down")
                                .font(.caption.bold())
                                .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                        .buttonStyle(.glass)
                        .padding(.trailing, GlassTheme.pagePadding)
                        .padding(.bottom, 10)
                        .accessibilityLabel("回到底部并恢复跟随")
                    }
                }
                .onChange(of: engine.conversation.messages.count) { _, _ in
                    if followBottom {
                        withAnimation { proxy.scrollTo("chat-bottom", anchor: .bottom) }
                    }
                }
                .onChange(of: streamSignature) { _, _ in
                    if followBottom {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    proxy.scrollTo("chat-bottom", anchor: .bottom)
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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    ForEach(ai.providers) { provider in
                        Menu(provider.name) {
                            ForEach(provider.models, id: \.self) { model in
                                Button {
                                    ai.selectModel(providerID: provider.id, model: model)
                                } label: {
                                    if ai.activeProvider?.id == provider.id,
                                       provider.selectedModel == model {
                                        Label(model, systemImage: "checkmark")
                                    } else {
                                        Text(model)
                                    }
                                }
                                .disabled(engine.isStreaming)
                            }
                            if provider.models.isEmpty {
                                Text("没有模型，先同步或手动添加")
                            }
                        }
                    }
                    if ai.providers.isEmpty {
                        Text("还没有服务商")
                    }
                    if engine.isStreaming {
                        Text("生成中：模型/服务器切换下一条消息生效")
                    }
                    Divider()
                    Button { showServerPicker = true } label: {
                        Label(selectedServer.map { "目标服务器：\($0.displayName)" } ?? "目标服务器：未选择",
                              systemImage: "server.rack")
                    }
                    .disabled(engine.isStreaming)
                    Button { showModelSettings = true } label: {
                        Label("模型设置", systemImage: "cpu")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(ai.activeProvider?.selectedModel.isEmpty == false
                             ? ai.activeProvider!.selectedModel : "AI 聊天")
                            .font(.headline).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .foregroundStyle(.primary)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newChat() } label: { Label("新聊天", systemImage: "plus.circle") }
                    Button { showOpenChats = true } label: { Label("Open Chats", systemImage: "rectangle.stack") }
                    Button { showHistory = true } label: { Label("聊天历史", systemImage: "clock.arrow.circlepath") }
                    Button { showSentMessages = true } label: { Label("已发送消息", systemImage: "paperplane") }
                    Divider()
                    Button { showModelSettings = true } label: { Label("模型设置", systemImage: "cpu") }
                    Button { showChatSettings = true } label: { Label("聊天设置", systemImage: "slider.horizontal.3") }
                    Button { showSkills = true } label: { Label("技能", systemImage: "sparkles") }
                    Button { showMemories = true } label: { Label("记忆库", systemImage: "brain.head.profile") }
                    if ai.settings.browserSkillEnabled {
                        Button { showBrowser = true } label: { Label("浏览器", systemImage: "globe") }
                    }
                    Divider()
                    Section("Token 用量") {
                        Text("总计：\(TokenUsage.exact(engine.conversation.usage.totalTokens))")
                        Text("输入：\(TokenUsage.exact(engine.conversation.usage.inputTokens))")
                        Text("缓存读取：\(TokenUsage.exact(engine.conversation.usage.cachedInputTokens))")
                        Text("缓存写入：\(TokenUsage.exact(engine.conversation.usage.cacheCreationTokens))")
                        Text("输出：\(TokenUsage.exact(engine.conversation.usage.outputTokens))")
                        Text("请求数：\(engine.conversation.usage.requestCount) · 当前上下文：\(TokenUsage.exact(engine.conversation.contextTokens))")
                        if engine.lastUsageMissing {
                            Text("上一轮服务商未返回 usage，未计入统计")
                        }
                    }
                    Button { showUsage = true } label: { Label("用量详情", systemImage: "chart.bar") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showHistory) {
            AIHistoryView(onPick: { conversation in
                sessions.switchTo(conversation)
                ai.markOpen(conversation.id)
                selectedServerID = conversation.serverID
            }, onDelete: { conversation in
                let fallback = ai.openConversations.first { $0.id != conversation.id }
                sessions.closeEngine(conversation.id, fallback: fallback)
                selectedServerID = sessions.current.conversation.serverID ?? selectedServerID
            })
        }
        .sheet(isPresented: $showOpenChats) {
            AIOpenChatsView(currentID: sessions.currentID, onPick: { conversation in
                sessions.switchTo(conversation)
                selectedServerID = conversation.serverID
            }, onNew: { newChat() },
               badge: { sessions.badge(for: $0) },
               onClose: { conversation in
                let fallback = ai.openConversations.first { $0.id != conversation.id }
                sessions.closeEngine(conversation.id, fallback: fallback)
                selectedServerID = sessions.current.conversation.serverID ?? selectedServerID
            })
        }
        .sheet(isPresented: $showSentMessages) {
            AISentMessagesView { input = $0 }
        }
        .sheet(isPresented: $showUsage) {
            AIUsageDetailView(conversation: engine.conversation)
        }
        .sheet(isPresented: $showSkillPanel) {
            AISkillPanelView(memoryEnabled: engine.conversation.memoryEnabled,
                             thinkingEffort: ai.settings.reasoningEffort,
                             onPickSkill: { skill in
                input = "/skill \(skill.name) "
            }, onPickCommand: { input = $0 },
                             onRunCommand: { text in
                if let command = AISlashCommand.parse(text) {
                    handleSlash(command, raw: text)
                }
            }, onSetThinking: { effort in
                ai.settings.reasoningEffort = effort
                ai.saveSettings()
            })
        }
        .sheet(isPresented: $showBrowser) {
            AIBrowserView()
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
        .sheet(isPresented: $showMemories) {
            AIMemoryLibraryView()
        }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                attachments += urls.map { AIAttachmentLoader.fileAttachment(url: $0) }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .photosPicker(isPresented: $showVideoPicker, selection: $videoItem, matching: .videos)
        .sheet(isPresented: $showCamera) {
            AICameraPicker { image in
                if let att = AIAttachmentLoader.imageAttachment(image, name: "camera.jpg") {
                    attachments.append(att)
                }
            }
            .ignoresSafeArea()
        }
        .alert("语音输入", isPresented: Binding(
            get: { voice.alertMessage != nil },
            set: { if !$0 { voice.alertMessage = nil } })) {
            Button("去设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                voice.alertMessage = nil
            }
            Button("知道了", role: .cancel) { voice.alertMessage = nil }
        } message: {
            Text(voice.alertMessage ?? "")
        }
        .alert("相机不可用", isPresented: $cameraUnavailable) {
            Button("好", role: .cancel) {}
        } message: {
            Text("这台设备没有可用相机（或未授权），改用照片或文件附件。")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data),
                   let att = AIAttachmentLoader.imageAttachment(image) {
                    attachments.append(att)
                }
                photoItem = nil
            }
        }
        .onChange(of: videoItem) { _, item in
            guard let item else { return }
            attachments.append(AIAttachment(
                kind: .video, name: "video.mov", mimeType: "video/quicktime",
                note: "视频附件已选入；当前模型接口不直接发送视频内容，仅作占位说明随消息发送。"))
            videoItem = nil
        }
        .sheet(item: Binding(get: { engine.pendingCommand },
                             set: { if $0 == nil { engine.resolveConfirm(false) } })) { pending in
            AIConfirmSheetView(pending: pending) { approved in
                engine.resolveConfirm(approved)
            }
                .interactiveDismissDisabled(true)
                .presentationDetents([.medium, .large])
        }
    }

    private var emptyState: some View {
        VStack(spacing: GlassTheme.cardSpacing) {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 34))
                    .foregroundStyle(GlassTheme.accent)
                    .frame(width: 76, height: 76)
                    .glassEffect(.regular, in: .circle)
                Text("需要我帮你处理什么？").font(.title3.bold())
                Text(selectedServer == nil
                     ? "在下方选择服务器后我可以直接巡检和执行命令，或直接提问纯聊天。快捷卡需要先选服务器。"
                     : "已选这台为目标服务器：\(selectedServer?.displayName ?? "")（新聊天会继承这台，可在下方切换），可以直接让我巡检或执行。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if selectedServer == nil {
                    Button { showServerPicker = true } label: {
                        Label("选择服务器", systemImage: "server.rack")
                    }
                    .buttonStyle(.glass)
                }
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
                    .disabled(selectedServer == nil)
                    .opacity(selectedServer == nil ? 0.45 : 1)
                }
            }
            if selectedServer == nil {
                Text("快捷提问会执行服务器巡检，先选服务器后可用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: AIMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(message.attachments) { att in
                        Label(att.kind == .video ? "\(att.name)（不发送内容）" : att.name,
                              systemImage: att.kind == .image
                              ? "photo" : (att.kind == .video ? "film" : "doc"))
                            .font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(GlassTheme.accent.opacity(0.18)))
                    }
                    AISelectableText(text: message.content, font: AIFont.body(),
                                     color: .white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(GlassTheme.accent.opacity(0.85)))
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    AIReasoningView(
                        text: reasoning,
                        isStreaming: engine.isStreaming
                            && engine.conversation.messages.last?.id == message.id)
                }
                if !message.content.isEmpty || message.reasoning == nil {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            if message.content.isEmpty {
                                Text("…").foregroundStyle(.secondary)
                            } else {
                                AIMarkdownView(text: message.content)
                            }
                            if !message.content.isEmpty {
                                HStack {
                                    Spacer()
                                    AICopyButton(text: message.content)
                                }
                            }
                        }
                    }
                }
            }
        case .tool:
            AIToolCardsView(message: message)
        case .system:
            EmptyView()
        }
    }

    private var inputBar: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { att in
                            HStack(spacing: 5) {
                                Image(systemName: att.kind == .image
                                      ? "photo" : (att.kind == .video ? "film" : "doc"))
                                Text(att.kind == .video ? "\(att.name)（不发送内容）" : att.name)
                                    .lineLimit(1)
                                Button {
                                    attachments.removeAll { $0.id == att.id }
                                } label: { Image(systemName: "xmark.circle.fill") }
                            }
                            .font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(GlassTheme.accent.opacity(0.18)))
                        }
                    }
                }
            }
            if voice.isRecording {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.red)
                        .symbolEffect(.variableColor.iterative, isActive: true)
                    Text("中文听写中…说完再点麦克风停止，文字可编辑，不会自动发送")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            HStack(spacing: 8) {
                TextField("消息（/ 查看斜杠命令）", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .glassField()
                Button {
                    voice.toggle(currentInput: input) { input = $0 }
                } label: {
                    Image(systemName: voice.isRecording ? "mic.fill" : "mic")
                        .font(.title3)
                        .foregroundStyle(voice.isRecording ? .red : Color.primary)
                        .scaleEffect(voice.isRecording ? 1.15 : 1)
                        .animation(voice.isRecording
                                   ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true)
                                   : .default, value: voice.isRecording)
                }
                .accessibilityLabel(voice.isRecording ? "停止语音输入" : "语音输入（中文听写）")
                if engine.isStreaming {
                    Button { engine.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.title2)
                    }
                    .accessibilityLabel("停止")
                } else {
                    Button { submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty)
                    .accessibilityLabel("发送")
                }
            }
            HStack(spacing: 8) {
                Menu {
                    Button { showFileImporter = true } label: {
                        Label("文件（文本内容随消息发送）", systemImage: "doc")
                    }
                    Button { showPhotoPicker = true } label: {
                        Label("照片", systemImage: "photo")
                    }
                    Button { showVideoPicker = true } label: {
                        Label("视频（不发送内容，仅占位）", systemImage: "film")
                    }
                    Button {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            showCamera = true
                        } else {
                            cameraUnavailable = true
                        }
                    } label: {
                        Label("相机", systemImage: "camera")
                    }
                    Divider()
                    Button { showSentMessages = true } label: {
                        Label("已发送消息", systemImage: "paperplane")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.glass)
                .accessibilityLabel("添加附件")
                Button { showSkillPanel = true } label: {
                    Text("/").font(.headline)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("技能与斜杠命令")
                Button {
                    engine.planMode.toggle()
                } label: {
                    Label("计划", systemImage: "list.bullet.clipboard")
                        .foregroundStyle(engine.planMode ? .white : Color.primary)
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
                .disabled(engine.isStreaming)
                Spacer()
                Button { showUsage = true } label: {
                    Label(TokenUsage.format(engine.conversation.usage.totalTokens),
                          systemImage: "chart.bar")
                        .font(.caption).monospacedDigit()
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Token 用量详情")
            }
            .font(.subheadline)
        }
        .padding(.horizontal, GlassTheme.pagePadding)
        .padding(.vertical, 10)
    }

    private func newChat() {
        // 空会话不入库、不进 Open Chats；发第一条消息时才存。
        // 目标服务器继承当前选择（空状态页有明示，可在下方切换）。
        _ = sessions.newChat()
        attachments = []
        input = ""
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        input = ""
        if attachments.isEmpty, let command = AISlashCommand.parse(text) {
            handleSlash(command, raw: text)
            return
        }
        let sending = attachments
        attachments = []
        engine.send(text: text.isEmpty ? "请查看附件。" : text,
                    attachments: sending, ai: ai, server: selectedServer)
    }

    private func handleSlash(_ command: AISlashCommand, raw: String) {
        switch command {
        case .help:
            appendLocal(AISlashCommand.helpText)
        case .newChat:
            newChat()
        case .clear:
            engine.stop()
            engine.conversation.messages = []
            engine.conversation.usage = TokenUsage()
            engine.conversation.contextTokens = 0
            engine.lastUsageMissing = false
            ai.upsertConversation(engine.conversation)
            appendLocal("已清空本次对话全部消息，用量已清零。")
        case .compact:
            engine.compact(ai: ai)
        case .memory(let value):
            engine.conversation.memoryEnabled = value ?? !engine.conversation.memoryEnabled
            ai.upsertConversation(engine.conversation)
            appendLocal(AIMemoryLogic.description(enabled: engine.conversation.memoryEnabled))
        case .thinking(let effort):
            if let effort {
                ai.settings.reasoningEffort = effort
            } else {
                ai.settings.reasoningEffort = ai.settings.reasoningEffort == .off ? .high : .off
            }
            ai.saveSettings()
            appendLocal(ai.settings.reasoningEffort == .off
                ? "深度思考已关：回复更快，也更省 Token。"
                : "深度思考已开（\(ai.settings.reasoningEffort.title)）：思考越深越准，也越耗 Token。")
        case .plan(let value):
            engine.planMode = value ?? !engine.planMode
            appendLocal(engine.planMode ? "计划模式已开：只出计划，不执行命令。" : "计划模式已关。")
        case .usage:
            let u = engine.conversation.usage
            var line = "Token 用量：总计 \(TokenUsage.exact(u.totalTokens)) · 输入 \(TokenUsage.exact(u.inputTokens)) · 缓存读取 \(TokenUsage.exact(u.cachedInputTokens)) · 缓存写入 \(TokenUsage.exact(u.cacheCreationTokens)) · 输出 \(TokenUsage.exact(u.outputTokens)) · 请求 \(u.requestCount) 次 · 当前上下文 \(TokenUsage.exact(engine.conversation.contextTokens))"
            if engine.lastUsageMissing || u.requestCount == 0 {
                line += "\n（服务商未返回 usage 的轮次未计入统计）"
            }
            appendLocal(line)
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
            guard skill.isEnabled else {
                appendLocal("技能「\(skill.name)」已禁用，不能调用。到「技能」页启用后再用。")
                return
            }
            let question = rest.isEmpty ? "请按技能「\(skill.name)」处理。" : rest
            engine.send(text: question, ai: ai, server: selectedServer,
                        extraSystem: "本次必须使用技能「\(skill.name)」：\(skill.instructions)")
        case .unknown(let cmd):
            appendLocal("未知命令 /\(cmd)。\n\(AISlashCommand.helpText)")
        case .invalid(let message):
            appendLocal(message)
        }
    }

    /// 本地命令提示：只展示、不进模型历史（isLocalOnly）。
    private func appendLocal(_ text: String) {
        engine.conversation.messages.append(
            AIMessage(role: .assistant, content: text, isLocalOnly: true))
        ai.upsertConversation(engine.conversation)
    }
}

// MARK: - 历史 / 目标服务器

struct AIHistoryView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var onPick: (AIConversation) -> Void
    var onDelete: (AIConversation) -> Void = { _ in }

    private var filtered: [AIConversation] {
        search.isEmpty ? ai.conversations
            : ai.conversations.filter {
                $0.title.localizedCaseInsensitiveContains(search)
                    || $0.summary.localizedCaseInsensitiveContains(search)
            }
    }
    private var today: [AIConversation] {
        filtered.filter { Calendar.current.isDateInToday($0.updatedAt) }
    }
    private var earlier: [AIConversation] {
        filtered.filter { !Calendar.current.isDateInToday($0.updatedAt) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if filtered.isEmpty {
                        GlassCard {
                            Text(ai.conversations.isEmpty ? "还没有聊天历史。" : "没有匹配的聊天。")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !today.isEmpty {
                        sectionTitle("今天")
                        ForEach(today) { row($0) }
                    }
                    if !earlier.isEmpty {
                        sectionTitle("更早")
                        ForEach(earlier) { row($0) }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("聊天历史")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索聊天")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ conversation: AIConversation) -> some View {
        GlassCard {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(conversation.title).font(.headline).lineLimit(1)
                    if !conversation.summary.isEmpty {
                        Text(conversation.summary)
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text("\(conversation.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(conversation.messages.count) 条 · \(TokenUsage.format(conversation.usage.totalTokens)) tokens")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive) {
                    ai.deleteConversation(conversation)
                    onDelete(conversation)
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

struct AIServerPickerView: View {
    @EnvironmentObject private var serverStore: ServerStore
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedServerID: UUID?
    @State private var search = ""

    private var filteredServers: [ServerProfile] {
        search.isEmpty ? serverStore.servers
            : serverStore.servers.filter {
                $0.displayName.localizedCaseInsensitiveContains(search)
                    || $0.host.localizedCaseInsensitiveContains(search)
            }
    }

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
                    ForEach(filteredServers) { server in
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
                                                     ? GlassTheme.accent : Color.secondary)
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
            .searchable(text: $search, prompt: "搜索服务器")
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


// MARK: - 命令确认弹窗（完整命令原文；破坏性命令标红 + 二次确认）

struct AIConfirmSheetView: View {
    var pending: AIChatEngine.PendingCommand
    var onResolve: (Bool) -> Void
    /// 破坏性命令第一下「执行」只进入待确认态，第二下红色按钮才真执行，防误触。
    @State private var armed = false

    private var isDestructive: Bool { !pending.destructiveWarnings.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(isDestructive ? "破坏性命令，确认在 \(pending.serverName) 上执行？"
                                : "在 \(pending.serverName) 上执行命令？",
                  systemImage: isDestructive ? "exclamationmark.triangle.fill" : "terminal")
                .font(.headline)
                .foregroundStyle(isDestructive ? .red : Color.primary)
            Text("工具：\(pending.toolName) · 确认前看清完整命令，拒绝不会执行。")
                .font(.footnote).foregroundStyle(.secondary)
            if isDestructive {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(pending.destructiveWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.octagon.fill")
                            .font(.footnote.bold())
                            .foregroundStyle(.red)
                    }
                    Text("这类操作可能删数据、停服务或断网，且通常不可恢复。需要点两次执行才会真的运行。")
                        .font(.footnote)
                        .foregroundStyle(.red.opacity(0.85))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.red.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.red.opacity(0.55), lineWidth: 1))
            }
            ScrollView {
                AISelectableText(text: pending.command, font: AIFont.monoCallout(),
                                 color: UIColor.white.withAlphaComponent(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 320)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isDestructive ? Color.red.opacity(0.7) : Color.clear, lineWidth: 1.5))
            HStack(spacing: 8) {
                AICopyButton(text: pending.command, label: "复制命令")
                Spacer()
            }
            HStack(spacing: 12) {
                Button(role: .cancel) {
                    onResolve(false)
                } label: {
                    Text("拒绝").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                if isDestructive && !armed {
                    Button {
                        armed = true
                    } label: {
                        Text("我看清了，继续").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                } else {
                    Button(role: isDestructive ? .destructive : nil) {
                        onResolve(true)
                    } label: {
                        Text(isDestructive ? "再次确认，执行破坏性命令" : "执行")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(isDestructive ? .red : GlassTheme.accent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(GlassTheme.pagePadding)
        .glassPage()
    }
}
