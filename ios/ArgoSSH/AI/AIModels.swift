import Foundation

// MARK: - 服务商预设

enum AIProviderKind: String, Codable, CaseIterable, Identifiable {
    case openAIOAuth, openAI, deepSeek, openRouter, siliconFlow, anthropic, zhipu, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openAIOAuth: return "OpenAI (OAuth)"
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .openRouter: return "OpenRouter"
        case .siliconFlow: return "SiliconFlow"
        case .anthropic: return "Anthropic"
        case .zhipu: return "Zhipu GLM"
        case .custom: return "自定义"
        }
    }
    var defaultBaseURL: String {
        switch self {
        case .openAIOAuth, .openAI: return "https://api.openai.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .siliconFlow: return "https://api.siliconflow.cn/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .custom: return "https://"
        }
    }
    var defaultModels: [String] {
        switch self {
        case .openAIOAuth, .openAI: return ["gpt-4o", "gpt-4o-mini"]
        case .deepSeek: return ["deepseek-chat", "deepseek-reasoner"]
        case .openRouter: return ["openai/gpt-4o-mini"]
        case .siliconFlow: return ["deepseek-ai/DeepSeek-V3"]
        case .anthropic: return ["claude-sonnet-4-5", "claude-haiku-4-5"]
        case .zhipu: return ["glm-4-plus", "glm-4-flash"]
        case .custom: return []
        }
    }
    var isAnthropicProtocol: Bool { self == .anthropic }
    var isOAuth: Bool { self == .openAIOAuth }
    var defaultProtocol: AIProtocolKind { self == .anthropic ? .anthropicMessages : .openAIChat }
}

enum AIProtocolKind: String, Codable, CaseIterable, Identifiable {
    case openAIChat, openAIResponses, anthropicMessages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openAIChat: return "OpenAI Chat Completions"
        case .openAIResponses: return "OpenAI Responses"
        case .anthropicMessages: return "Anthropic Messages"
        }
    }
    var chatEndpointPath: String {
        switch self {
        case .openAIChat: return "chat/completions"
        case .openAIResponses: return "responses"
        case .anthropicMessages: return "messages"
        }
    }
}

struct AIProviderConfig: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: AIProviderKind
    var name: String
    var baseURL: String
    var models: [String]
    var selectedModel: String
    var protocolKind: AIProtocolKind = .openAIChat

    static func preset(_ kind: AIProviderKind) -> AIProviderConfig {
        AIProviderConfig(kind: kind, name: kind.title, baseURL: kind.defaultBaseURL,
                         models: kind.defaultModels, selectedModel: kind.defaultModels.first ?? "",
                         protocolKind: kind.defaultProtocol)
    }
    /// 拼接口地址：baseURL 已带 /v1 等路径时直接接 endpoint。
    var chatEndpointPreview: String { endpoint(protocolKind.chatEndpointPath)?.absoluteString ?? baseURL }
    func endpoint(_ path: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: base + "/" + path)
    }
}

// MARK: - 聊天设置

enum AIReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case off, minimal, low, medium, high, xhigh, max
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "关闭"; case .minimal: return "最小"; case .low: return "低"
        case .medium: return "中"; case .high: return "高"; case .xhigh: return "超高"; case .max: return "最大值"
        }
    }
    var apiValue: String? { self == .off ? nil : rawValue }
    /// Anthropic extended thinking 预算（token）；关闭为 nil。
    var anthropicThinkingBudget: Int? {
        switch self {
        case .off: return nil
        case .minimal: return 1024
        case .low: return 2048
        case .medium: return 4096
        case .high: return 8192
        case .xhigh: return 16384
        case .max: return 32768
        }
    }
}

/// 命令确认策略：普通命令多久确认一次。破坏性命令永远标红二次确认，
/// 拦截名单永远拒绝，只读巡检永远不确认——这三条不随策略变。
enum AICommandConfirmMode: String, Codable, CaseIterable, Identifiable {
    case everyTime        // 每次确认
    case oncePerTurn      // 每轮对话确认一次（默认）
    case destructiveOnly  // 仅破坏性确认
    var id: String { rawValue }
    var title: String {
        switch self {
        case .everyTime: return "每次确认"
        case .oncePerTurn: return "每轮对话确认一次"
        case .destructiveOnly: return "仅破坏性确认"
        }
    }
    var detail: String {
        switch self {
        case .everyTime: return "每条普通命令执行前都弹窗确认。"
        case .oncePerTurn: return "同一轮对话第一条普通命令确认后，本轮后续普通命令自动执行；发新消息的下一轮重新确认。"
        case .destructiveOnly: return "普通命令直接执行，只有破坏性命令才弹窗。"
        }
    }
}

/// 确认决策（纯逻辑，可单测）
enum AIConfirmPolicy {
    enum Decision: Equatable {
        case execute            // 直接执行
        case confirm            // 普通确认弹窗
        case confirmDestructive // 标红二次确认
    }

    static func decide(mode: AICommandConfirmMode,
                       isReadOnly: Bool,
                       isDestructive: Bool,
                       alreadyConfirmedThisTurn: Bool) -> Decision {
        if isDestructive { return .confirmDestructive }
        if isReadOnly { return .execute }
        switch mode {
        case .everyTime: return .confirm
        case .oncePerTurn: return alreadyConfirmedThisTurn ? .execute : .confirm
        case .destructiveOnly: return .execute
        }
    }
}

/// 回到底部浮钮可见性（纯逻辑，可单测）：只看距底部距离，不看跟随状态。
/// 滞回防闪烁：离底超过 90 才显示，回到 30 以内才隐藏，
/// 流式增长/键盘弹出造成的中间距离不会让按钮反复出现消失。
enum AIScrollBottomLogic {
    static let showThreshold: Double = 90
    static let hideThreshold: Double = 30

    static func isNearBottom(distanceFromBottom: Double, wasNearBottom: Bool) -> Bool {
        if distanceFromBottom <= hideThreshold { return true }
        if distanceFromBottom >= showThreshold { return false }
        return wasNearBottom
    }

    static func showsBackToBottomButton(distanceFromBottom: Double, wasNearBottom: Bool) -> Bool {
        !isNearBottom(distanceFromBottom: distanceFromBottom, wasNearBottom: wasNearBottom)
    }
}

struct AIChatSettings: Codable, Equatable {
    var systemPrompt: String = "你是 ArgoSSH 内置的服务器运维助手。回答简洁准确；涉及服务器操作时先说明再执行，优先只读巡检。"
    var temperatureEnabled: Bool = true
    var temperature: Double = 0.8
    var maxOutputTokens: Int = 0               // 0 = 无限制；可选 500/2000/8000
    var reasoningEffort: AIReasoningEffort = .medium
    var replyLanguage: String = "自动"
    var confirmMode: AICommandConfirmMode = .oncePerTurn  // 命令确认策略，默认每轮一次
    /// 旧版开关（兼容解码/降级）：true=要确认，false=仅破坏性。confirmMode 为准。
    var confirmCommands: Bool = true
    var commandTimeoutSeconds: Int = 180       // 执行超时，默认 3 分钟
    var browserSkillEnabled: Bool = false      // 浏览器技能，默认关
    var maxToolRounds: Int = 50                // 工具轮数上限
    var userAgentMode: String = "默认"          // 默认 / 自定义
    var customUserAgent: String = ""
    var socks5Enabled: Bool = false
    var socks5Selection: String = "无"          // 无 / 自定义 SOCKS5
    var socks5Host: String = ""
    var socks5Port: Int = 1080
    var socks5Username: String = ""
    // SOCKS5 密码存 Keychain，不进设置 JSON

    static let maxOutputOptions = [0, 500, 2000, 8000]
    static let timeoutOptions = [60, 120, 180, 300, 600, 1200, 1800]
    static let toolRoundOptions = [10, 25, 50, 100, 200, 500]
    static let languageOptions = ["自动", "英语", "中文", "日语", "韩语", "西班牙语", "法语", "德语"]
}

extension AIChatSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AIChatSettings()
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? d.systemPrompt
        temperatureEnabled = try c.decodeIfPresent(Bool.self, forKey: .temperatureEnabled) ?? d.temperatureEnabled
        temperature = min(max(try c.decodeIfPresent(Double.self, forKey: .temperature) ?? d.temperature, 0), 1)
        let maxOut = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? d.maxOutputTokens
        maxOutputTokens = Self.maxOutputOptions.contains(maxOut) ? maxOut : 0
        reasoningEffort = try c.decodeIfPresent(AIReasoningEffort.self, forKey: .reasoningEffort) ?? d.reasoningEffort
        replyLanguage = try c.decodeIfPresent(String.self, forKey: .replyLanguage) ?? d.replyLanguage
        if !Self.languageOptions.contains(replyLanguage) { replyLanguage = "自动" }
        let legacyConfirm = try c.decodeIfPresent(Bool.self, forKey: .confirmCommands)
        if let mode = try c.decodeIfPresent(AICommandConfirmMode.self, forKey: .confirmMode) {
            confirmMode = mode
        } else if legacyConfirm == false {
            confirmMode = .destructiveOnly   // 旧版关了确认开关
        } else {
            confirmMode = .oncePerTurn       // 旧版开着/无字段 → 新默认每轮一次，不再每条弹窗
        }
        confirmCommands = confirmMode != .destructiveOnly
        commandTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .commandTimeoutSeconds) ?? d.commandTimeoutSeconds
        browserSkillEnabled = try c.decodeIfPresent(Bool.self, forKey: .browserSkillEnabled) ?? d.browserSkillEnabled
        maxToolRounds = try c.decodeIfPresent(Int.self, forKey: .maxToolRounds) ?? d.maxToolRounds
        userAgentMode = try c.decodeIfPresent(String.self, forKey: .userAgentMode)
            ?? ((try c.decodeIfPresent(String.self, forKey: .customUserAgent) ?? "").isEmpty ? "默认" : "自定义")
        customUserAgent = try c.decodeIfPresent(String.self, forKey: .customUserAgent) ?? d.customUserAgent
        socks5Enabled = try c.decodeIfPresent(Bool.self, forKey: .socks5Enabled) ?? d.socks5Enabled
        socks5Selection = try c.decodeIfPresent(String.self, forKey: .socks5Selection)
            ?? (socks5Enabled ? "自定义 SOCKS5" : "无")
        socks5Host = try c.decodeIfPresent(String.self, forKey: .socks5Host) ?? d.socks5Host
        socks5Port = try c.decodeIfPresent(Int.self, forKey: .socks5Port) ?? d.socks5Port
        socks5Username = try c.decodeIfPresent(String.self, forKey: .socks5Username) ?? d.socks5Username
    }
}

// MARK: - 消息 / 会话 / 用量

enum AIMessageRole: String, Codable { case user, assistant, tool, system }

struct AIAttachment: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case image, file, video }
    var id: UUID = UUID()
    var kind: Kind
    var name: String
    var mimeType: String = "application/octet-stream"
    var base64: String? = nil      // 图片随消息发给视觉模型
    var textContent: String? = nil // 文件文本注入
    var note: String? = nil        // 视频等占位说明
}

struct AIMessage: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var role: AIMessageRole
    var content: String
    var toolName: String? = nil
    var date: Date = Date()
    var attachments: [AIAttachment] = []
    /// 模型思考过程（reasoning），UI 灰色斜体可折叠展示，不发回模型
    var reasoning: String? = nil
    /// 工具消息：实际执行的命令/URL（「运行脚本」卡展示）
    var toolCommand: String? = nil
    /// 工具消息：执行耗时（秒，「运行脚本 x.xs」）
    var toolDurationSeconds: Double? = nil
    /// 工具消息：是否成功（绿色勾 / 红色叉）
    var toolSucceeded: Bool? = nil
    /// 本地命令消息（/help、/usage 等 App 自己生成的提示）：只展示，不进模型历史
    var isLocalOnly: Bool = false
}

extension AIMessage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decode(AIMessageRole.self, forKey: .role)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        attachments = try c.decodeIfPresent([AIAttachment].self, forKey: .attachments) ?? []
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        toolCommand = try c.decodeIfPresent(String.self, forKey: .toolCommand)
        toolDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .toolDurationSeconds)
        toolSucceeded = try c.decodeIfPresent(Bool.self, forKey: .toolSucceeded)
        isLocalOnly = try c.decodeIfPresent(Bool.self, forKey: .isLocalOnly) ?? false
    }
}

struct AISentMessage: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var text: String
    var date: Date = Date()
}

struct TokenUsage: Codable, Equatable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cachedInputTokens: Int = 0
    /// Anthropic 缓存写入 token（cache_creation_input_tokens）；已计入 inputTokens，仅作明细
    var cacheCreationTokens: Int = 0
    var requestCount: Int = 0
    var totalTokens: Int { inputTokens + outputTokens }
    mutating func add(_ other: TokenUsage) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        cachedInputTokens += other.cachedInputTokens
        cacheCreationTokens += other.cacheCreationTokens
        requestCount += max(other.requestCount, 1)
    }
    static func format(_ n: Int) -> String {
        if n >= 1000 { return String(format: "%.1fK", Double(n) / 1000) }
        return "\(n)"
    }
    /// 精确数字（千分位），用量详情用，不用 K 缩写糊弄
    static func exact(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

struct AIConversation: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "新聊天"
    var messages: [AIMessage] = []
    var usage: TokenUsage = TokenUsage()
    var serverID: UUID? = nil
    /// 本对话记忆开关（/memory），默认关：关时不读取也不写入记忆库
    var memoryEnabled: Bool = false
    var updatedAt: Date = Date()
    var contextTokens: Int = 0   // 最近一次请求的输入 token（当前上下文）
    var summary: String {
        messages.last { $0.role == .assistant && !$0.content.isEmpty }?.content
            .replacingOccurrences(of: "\n", with: " ") ?? ""
    }
}

extension AIConversation {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "新聊天"
        messages = try c.decodeIfPresent([AIMessage].self, forKey: .messages) ?? []
        usage = try c.decodeIfPresent(TokenUsage.self, forKey: .usage) ?? TokenUsage()
        serverID = try c.decodeIfPresent(UUID.self, forKey: .serverID)
        memoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .memoryEnabled) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        contextTokens = try c.decodeIfPresent(Int.self, forKey: .contextTokens) ?? 0
    }
}

// MARK: - 记忆库（/memory）

struct AIMemoryEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var content: String
    var date: Date = Date()
}

enum AIMemoryLogic {
    /// 面板/命令说明（动态）：说清开和关分别意味着什么。
    static func description(enabled: Bool) -> String {
        enabled
            ? "记忆已开启：本对话会读取记忆库，AI 也能把值得长期记住的事写入记忆。轻点关闭。"
            : "记忆已关闭：本对话不读取也不写入记忆。轻点开启。"
    }

    /// 开启时注入系统提示词的记忆段；关闭或无条目返回 nil（不读取）。
    static func systemPromptSection(entries: [AIMemoryEntry], enabled: Bool,
                                    allowWrite: Bool = true) -> String? {
        guard enabled else { return nil }
        var lines = [allowWrite
            ? "长期记忆已开启。用户提到值得长期记住的偏好、服务器情况、约定等，用 save_memory 工具写入记忆库（只记事实，不记密码/token/UUID 等凭据）。"
            : "长期记忆已开启（计划模式下只读取、不写入）。"]
        if entries.isEmpty {
            lines.append("记忆库目前是空的。")
        } else {
            lines.append("已有记忆：")
            lines += entries.map { "- \(AISecretRedactor.redacted($0.content))" }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 对话压缩（/compact）

enum AICompactLogic {
    static let summaryInstruction = "把下面这段对话历史压缩成一份简洁完整的摘要，保留：用户目标、已确认的事实与结论、服务器与协议等关键信息（凭据已脱敏，保持脱敏）、已执行的操作与结果、未解决的问题和下一步。只输出摘要本身，不要寒暄。"

    /// 拼给模型的对话原文（全角色先脱敏含已知凭据、思考不带、附件只留名称、本地命令消息不带）。
    static func transcript(messages: [AIMessage], maxCharacters: Int = 80_000,
                           knownSecrets: [String] = []) -> String {
        let lines = messages.compactMap { m -> String? in
            guard !m.isLocalOnly else { return nil }
            let rawBody = m.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawBody.isEmpty else { return nil }
            let body = AISecretRedactor.redacted(rawBody, knownSecrets: knownSecrets)
            switch m.role {
            case .user:
                let names = m.attachments.map(\.name).joined(separator: "、")
                return "用户：\(body)" + (names.isEmpty ? "" : "\n[附件：\(names)，内容不带入摘要]")
            case .assistant: return "助手：\(body)"
            case .tool: return "工具\(m.toolName.map { "（\($0)）" } ?? "")输出：\(body)"
            case .system: return nil
            }
        }
        let full = lines.joined(separator: "\n\n")
        guard full.count > maxCharacters else { return full }
        return "（更早的历史已截断）\n" + String(full.suffix(maxCharacters))
    }

    static func canCompact(messages: [AIMessage]) -> Bool {
        messages.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count >= 2
    }

    /// 压缩成功后替换历史：一条摘要消息继续聊。
    static func replacedMessages(summary: String) -> [AIMessage] {
        [AIMessage(role: .assistant,
                   content: "📦 对话已压缩成摘要，后续基于摘要继续：\n\n\(summary.trimmingCharacters(in: .whitespacesAndNewlines))")]
    }
}

// MARK: - 技能

struct AISkill: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var description: String
    var instructions: String
    var isBuiltIn: Bool = false
    var isEnabled: Bool = true

    static func isValidName(_ name: String) -> Bool {
        name.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*$"#, options: .regularExpression) != nil
    }

    /// 保存前校验：重名（不分大小写，排除自身）/空描述/空指令都拒绝。返回错误文案，nil=可保存。
    static func validationError(name: String, description: String, instructions: String,
                                existing: [AISkill], excludingID: UUID? = nil) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "技能名称不能为空。" }
        if !isValidName(n) { return "名称只能用小写字母、数字和连字符，如 deploy-check。" }
        if existing.contains(where: { $0.id != excludingID
            && $0.name.lowercased() == n.lowercased() }) {
            return "已有名为「\(n)」的技能，换个名称（同名不会覆盖）。"
        }
        if description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "描述不能为空：说明用途和触发时机。"
        }
        if instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "指令不能为空。"
        }
        return nil
    }

    static let skillCreator = AISkill(
        name: "skill-creator",
        description: "Create new skills or improve existing ones. Use this skill whenever the user wants to create or edit a skill.",
        instructions: "当用户想新建或改进技能时：先问清用途与触发场景，拟好技能名称（小写字母、数字、连字符）、一句话描述和完整指令文本，向用户确认后调用 create_skill 工具直接落库（同名自建技能会更新，内置技能不能覆盖），不要让用户去「技能」页手动粘贴。指令要具体、可执行、带边界条件；指令里不要写密码/token 等凭据。",
        isBuiltIn: true, isEnabled: true)
}

// MARK: - 快捷提问

struct AIQuickPrompt: Identifiable {
    let id = UUID()
    let icon: String
    let text: String
    static let all: [AIQuickPrompt] = [
        .init(icon: "internaldrive", text: "检查磁盘使用情况并找出最大的目录"),
        .init(icon: "gauge.with.dots.needle.67percent", text: "为什么现在负载很高？"),
        .init(icon: "shippingbox", text: "列出运行中的 Docker 容器及其内存占用"),
        .init(icon: "doc.text.magnifyingglass", text: "显示 nginx 错误日志的最后 50 行"),
    ]
}

// MARK: - 斜杠命令

enum AISlashCommand: Equatable {
    case help, newChat, clear, compact, memory(Bool?), thinking(AIReasoningEffort?)
    case plan(Bool?), usage, model, server, skills
    case skill(name: String, rest: String)
    case unknown(String)
    /// 已知命令但参数非法：报错且不切换任何状态
    case invalid(String)

    /// 只解析已知命令：/etc/hosts、/usr/bin/x 这类路径和未知 /xxx 都当普通消息，不误判。
    static func parse(_ text: String) -> AISlashCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = (parts.first ?? "").lowercased()
        let rest = (parts.count > 1 ? parts[1] : "")
            .trimmingCharacters(in: .whitespaces)
        func noArg(_ command: AISlashCommand) -> AISlashCommand {
            rest.isEmpty ? command
                : .invalid("/\(cmd) 不带参数，你写了「\(rest)」，没有执行。")
        }
        switch cmd {
        case "help", "帮助": return noArg(.help)
        case "new", "新聊天": return noArg(.newChat)
        case "clear", "清空": return noArg(.clear)
        case "compact", "压缩": return noArg(.compact)
        case "memory", "记忆":
            switch rest.lowercased() {
            case "": return .memory(nil)
            case "on", "开": return .memory(true)
            case "off", "关": return .memory(false)
            default: return .invalid("/memory 参数只能是 on/off（开/关），你写了「\(rest)」，记忆状态没有改变。")
            }
        case "thinking", "思考":
            switch rest.lowercased() {
            case "": return .thinking(nil)
            case "off", "关": return .thinking(.off)
            case "minimal", "最小": return .thinking(.minimal)
            case "low", "低": return .thinking(.low)
            case "medium", "中": return .thinking(.medium)
            case "high", "高": return .thinking(.high)
            case "xhigh", "超高": return .thinking(.xhigh)
            case "max", "最大", "最大值": return .thinking(.max)
            case "on", "开": return .thinking(.high)
            default: return .invalid("/thinking 参数只能是 关/低/中/高/超高/最大，你写了「\(rest)」，推理强度没有改变。")
            }
        case "plan", "计划":
            switch rest.lowercased() {
            case "": return .plan(nil)
            case "on", "开": return .plan(true)
            case "off", "关": return .plan(false)
            default: return .invalid("/plan 参数只能是 on/off（开/关），你写了「\(rest)」，计划模式没有改变。")
            }
        case "usage", "用量": return noArg(.usage)
        case "model", "模型": return noArg(.model)
        case "server", "服务器": return noArg(.server)
        case "skills", "技能": return noArg(.skills)
        case "skill":
            let sub = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard let name = sub.first, !name.isEmpty else {
                return .invalid("/skill 后面要写技能名称，如 /skill skill-creator 帮我做个巡检技能。")
            }
            return .skill(name: name, rest: sub.count > 1 ? sub[1] : "")
        default: return nil   // 未知 /xxx 与 /路径 一律当普通消息发送
        }
    }

    static let helpText = """
    可用斜杠命令：
    /clear 清空本次对话的全部消息，用量同时清零
    /compact 把对话历史压缩成摘要，省 Token 继续聊
    /memory 开关长期记忆（本对话读取/写入记忆库）
    /thinking 开关深度思考，可加 低/中/高/超高/最大（如 /thinking 高）
    /new 新聊天 · /plan 开关计划模式（只出方案不执行）
    /model 模型设置 · /server 选择目标服务器 · /skills 技能
    /skill <名称> <问题> 用已启用的指定技能提问 · /usage 查看 Token 用量
    """
}

// MARK: - 服务商保存校验 / 模型列表合并（纯逻辑）

enum AIProviderValidation {
    /// 保存前校验，返回错误文案（nil=可保存）。不校验 API Key 是否有效（那是测试连接的事）。
    static func error(name: String, baseURL: String, models: [String],
                      selectedModel: String, kind: AIProviderKind) -> String? {
        if kind.isOAuth { return "OpenAI (OAuth) 暂未接入，不能保存为可用服务商，请改用 API Key 服务商。" }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "名称不能为空。" }
        let urlText = baseURL.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: urlText),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            return "Base URL 不合法：要以 http:// 或 https:// 开头并带主机名，如 https://api.openai.com/v1。"
        }
        let cleaned = AIModelList.dedup(models)
        if cleaned.isEmpty { return "还没有模型：先同步模型列表或手动添加一个，再保存。" }
        if selectedModel.trimmingCharacters(in: .whitespaces).isEmpty {
            return "还没选使用中的模型，点一个模型设为使用中再保存。"
        }
        if !cleaned.contains(selectedModel) {
            return "使用中的模型「\(selectedModel)」不在模型列表里，重新选一个再保存。"
        }
        return nil
    }
}

enum AIModelList {
    /// 去空白、去空、去重（保序）。
    static func dedup(_ models: [String]) -> [String] {
        var seen = Set<String>()
        return models.compactMap { raw in
            let m = raw.trimmingCharacters(in: .whitespaces)
            guard !m.isEmpty, seen.insert(m).inserted else { return nil }
            return m
        }
    }

    /// 同步合并：拉取的在前（去重），本地手动加的、不在拉取结果里的保留在后，不被同步冲掉。
    static func merged(existing: [String], fetched: [String]) -> [String] {
        let fetchedClean = dedup(fetched)
        let manual = dedup(existing).filter { !fetchedClean.contains($0) }
        return fetchedClean + manual
    }
}

// MARK: - 危险命令拦截

enum DangerCommandGuard {
    /// 长选项归一化：--recursive/--force/--flush 等与短选项同等对待，
    /// 免得换个写法就绕过拦截/破坏性标红。破坏性守卫也共用这一份。
    static func normalized(_ command: String) -> String {
        var c = command.lowercased()
        let map: [(String, String)] = [
            ("--recursive", "-r"), ("--force", "-f"), ("--flush", "-F"),
            ("--in-place", "-i"), ("--no-preserve-root", "--no-preserve-root"),
            ("--verbose", ""), ("--interactive", "-i"),
        ]
        for (long, short) in map {
            c = c.replacingOccurrences(of: long, with: short)
        }
        return c
    }

    /// 按 ; && || | & 换行 切段（单 & 后台执行也切，免得 `ls & rm x` 混进免确认）。
    static func segments(_ command: String) -> [String] {
        command
            .replacingOccurrences(of: "&&", with: ";")
            .replacingOccurrences(of: "||", with: ";")
            .split(whereSeparator: { ";|&\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 一段命令的词（去引号粗切；只用于守卫判断，不做真 shell 解析）。
    static func words(_ segment: String) -> [String] {
        segment.split(whereSeparator: { " \t".contains($0) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            .filter { !$0.isEmpty }
    }

    static func baseName(_ word: String) -> String {
        (word as NSString).lastPathComponent.lowercased()
    }

    /// 返回拦截原因；nil = 放行（仍可能需要用户确认）。
    static func blockReason(for command: String) -> String? {
        let c = normalized(command)
        // rm 递归强制删根/家目录：短选项合并、分开、长选项归一后都查
        for segment in segments(c) {
            let ws = words(segment)
            guard let first = ws.first else { continue }
            let cmd = baseName(first)
            let rest = Array(ws.dropFirst())
            if cmd == "rm" {
                var flags = ""
                var targets: [String] = []
                for w in rest {
                    if w.hasPrefix("-"), w.count > 1, targets.isEmpty {
                        flags += String(w.dropFirst())
                    } else { targets.append(w) }
                }
                let dangerous: Set<String> = ["/", "/*", "~", "~/", "$home", "$home/",
                                              ".", "..", "/etc", "/usr", "/var", "/boot"]
                if flags.contains("r"), flags.contains("f"),
                   targets.contains(where: { dangerous.contains($0) }) {
                    return "递归强制删除根目录/家目录"
                }
                if targets.contains(where: { $0 == "/" || $0 == "/*" }),
                   flags.contains("r") {
                    return "递归删除根目录"
                }
            }
            if cmd == "iptables" || cmd == "ip6tables" {
                if rest.contains("-F") || rest.contains("--flush") {
                    return "清空防火墙规则"
                }
            }
            if ["mke2fs", "mkswap", "wipefs", "blkdiscard"].contains(cmd)
                || cmd.hasPrefix("mkfs") {
                return "格式化/擦除文件系统"
            }
            if cmd == "dd", rest.contains(where: {
                $0.hasPrefix("of=/dev/") && isBlockDevice(String($0.dropFirst(3)))
            }) {
                return "dd 直写磁盘设备"
            }
        }
        let patterns: [(String, String)] = [
            (#">\s*/dev/(sd|nvme|vd|hd|mmcblk|xvd|loop|ram|nbd)"#, "重定向写磁盘设备"),
            (#":\(\)\s*\{\s*:\|:"#, "fork 炸弹"),
            (#"\b(shutdown|poweroff|halt)\b"#, "关机"),
            (#"\breboot\b"#, "重启服务器"),
            (#"\binit\s+[06]\b"#, "关机/重启"),
            (#"\bsystemctl\s+(poweroff|reboot|halt)\b"#, "关机/重启"),
            (#"chmod\s+(-r\s+)?777\s+/(\s|$)"#, "给根目录 777 权限"),
            (#"\b(userdel|deluser)\b.*\broot\b"#, "删除 root 用户"),
            (#">\s*/etc/(passwd|shadow|sudoers)"#, "覆写系统账号文件"),
            (#"\bnft\s+flush\s+ruleset\b"#, "清空防火墙规则"),
            // 下载直接执行：管道给 shell/python/perl/ruby/node、进程替换、eval/source
            (#"\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(ba|z|da)?sh\b"#, "下载脚本直接管道执行"),
            (#"\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(python3?|perl|ruby|node)\b"#, "下载脚本直接管道执行"),
            (#"\b(ba|z|da)?sh\s+<\(\s*(curl|wget)"#, "下载脚本直接执行（进程替换）"),
            (#"\b(source|\.)\s+<\(\s*(curl|wget)"#, "下载脚本直接执行（进程替换）"),
            (#"\beval\b[^|;]*\$\(\s*(curl|wget)"#, "执行远程下载的代码"),
            (#"\b(python3?|perl|ruby|node)\s+<\(\s*(curl|wget)"#, "下载脚本直接执行（进程替换）"),
        ]
        for (pattern, reason) in patterns {
            if c.range(of: pattern, options: .regularExpression) != nil {
                return reason
            }
        }
        return nil
    }

    static func isBlockDevice(_ path: String) -> Bool {
        let prefixes = ["/dev/sd", "/dev/nvme", "/dev/vd", "/dev/hd", "/dev/mmcblk",
                        "/dev/xvd", "/dev/loop", "/dev/ram", "/dev/nbd", "/dev/disk"]
        return prefixes.contains { path.lowercased().hasPrefix($0) }
    }

    /// 只读巡检命令（inspect_server 只允许这类，且免确认）。
    /// 收紧口径：env/curl/mount/date/hostname 这类能执行/能改状态的一律不在白名单；
    /// 前导环境赋值、重定向、命令替换、写参数（-o/-K/--vacuum 等）一律不算只读；
    /// 按 ; && || | & 换行切段逐段验，防链式混入。
    static func isReadOnly(_ command: String) -> Bool {
        if command.contains(">") || command.contains("<") || command.contains("$(")
            || command.contains("`") || command.contains("$")
            || blockReason(for: command) != nil { return false }
        let allowed: Set<String> = ["df", "du", "free", "uptime", "top", "ps", "ss", "netstat",
            "systemctl", "journalctl", "docker", "ls", "cat", "tail", "head", "grep", "uname",
            "whoami", "id", "ip", "ping", "lsblk", "vmstat", "iostat",
            "echo", "printf", "wc", "sort", "stat", "file",
            "which", "readlink", "lsmod", "dmesg", "last", "w", "who"]
        // 写文件/改状态的参数，任何白名单命令带了都不算只读
        let writeParams: Set<String> = ["-o", "-O", "-K", "--in-place",
            "--output", "--output-document", "--config", "--delete", "-delete",
            "-exec", "--exec", "--rotate", "--flush", "--sync", "--clear",
            "--kill", "--relinquish-var", "--smart-relocate"]
        let segs = segments(command)
        guard !segs.isEmpty else { return false }
        for segment in segs {
            let ws = words(segment)
            guard let firstRaw = ws.first else { return false }
            // 前导环境赋值（FOO=bar cmd）拒绝：可借 LD_PRELOAD 等改行为
            if firstRaw.contains("="), !firstRaw.hasPrefix("-") { return false }
            let first = baseName(firstRaw)
            guard allowed.contains(first) else { return false }
            let args = Array(ws.dropFirst()).map { $0.lowercased() }
            for arg in args {
                let name = String(arg.split(separator: "=").first ?? "")
                if writeParams.contains(name) { return false }
                if name.hasPrefix("--vacuum") || name.hasPrefix("--output")
                    || name.hasPrefix("--config") { return false }
            }
            switch first {
            case "systemctl":
                let subs = args.filter { !$0.hasPrefix("-") }
                let ok = ["status", "is-active", "is-enabled", "is-failed",
                          "list-units", "list-unit-files", "show", "cat"]
                guard subs.isEmpty || ok.contains(subs[0]) else { return false }
            case "docker":
                let subs = args.filter { !$0.hasPrefix("-") }
                let ok = ["ps", "stats", "images", "logs", "inspect", "version", "info"]
                guard let sub = subs.first, ok.contains(sub) else { return false }
                if args.contains("-f") || args.contains("--follow") { return false }
            case "ip":
                let bad = ["add", "del", "delete", "flush", "set", "replace", "change"]
                guard !args.contains(where: { bad.contains($0) }) else { return false }
            case "ping":
                // 不带 -c 会一直 ping 到超时，不算巡检
                guard args.contains("-c") || args.contains(where: { $0.hasPrefix("-c") && $0.count > 2 })
                else { return false }
            case "top":
                guard args.contains("-b") || args.contains(where: { $0.hasPrefix("-") && $0.contains("b") })
                else { return false }
            case "dmesg":
                if args.contains("-C") || args.contains("-c") { return false }
            case "tail":
                if args.contains("-f") || args.contains("--follow") { return false }
            case "journalctl":
                if args.contains("-f") || args.contains("--follow") { return false }
            default:
                break
            }
        }
        return true
    }
}

// MARK: - Plan 模式边界

enum AIPlanGuard {
    /// Plan 模式真不执行：工具调用整体禁用；没选服务器同样禁用（纯聊天）。
    static func toolsEnabled(planMode: Bool, hasServer: Bool) -> Bool {
        hasServer && !planMode
    }
    static let blockedMessage = "计划模式下不执行命令，只出方案。关掉计划模式后再让我执行。"
}

// MARK: - 切后台断流重试决策

/// 一轮模型请求失败后怎么办。纯逻辑，可单测。
/// 关键安全边界：重试只重新发模型请求（历史里已有工具结果，模型接着续），
/// 绝不重跑已执行的服务器命令；命令执行本身失败/超时不走这里自动重试。
enum AIRetryDecision: Equatable {
    /// 回前台后自动重试一次模型请求（不重跑命令）
    case autoRetryModelOnly
    /// 不自动重试，显示「重试」按钮让用户点（同样只重试模型请求）
    case manualRetry
    /// 不重试（用户主动停止等）
    case none
}

enum AIRetryPolicy {
    /// 视为「网络中断」类、可自动重试的 URLError code
    static let networkErrorCodes: Set<Int> = [
        URLError.Code.notConnectedToInternet.rawValue,   // -1009
        URLError.Code.networkConnectionLost.rawValue,    // -1005
        URLError.Code.timedOut.rawValue,                 // -1001
        URLError.Code.cannotConnectToHost.rawValue,      // -1004
        URLError.Code.cannotFindHost.rawValue,           // -1003
        URLError.Code.dnsLookupFailed.rawValue,          // -1006
        URLError.Code.secureConnectionFailed.rawValue,   // -1200
        URLError.Code.dataNotAllowed.rawValue,           // -1020
        URLError.Code.internationalRoamingOff.rawValue,  // -1018
    ]

    static func isNetworkError(code: Int?) -> Bool {
        guard let code else { return false }
        return networkErrorCodes.contains(code)
    }

    /// - Parameters:
    ///   - errorCode: URLError code，非网络错误传 nil
    ///   - isCancellation: 用户主动停止 / 任务被取消
    ///   - alreadyAutoRetried: 本轮是否已自动重试过（只自动重试一次）
    ///   - appWasBackgrounded: 本轮期间 App 是否切过后台（断流多半因此）
    ///   - executedToolCount: 本轮已执行的服务器命令数。>0 也不影响自动重试：
    ///     重试的是模型请求，工具结果已在历史里，不会重跑命令。
    static func decide(errorCode: Int?,
                       isCancellation: Bool,
                       alreadyAutoRetried: Bool,
                       appWasBackgrounded: Bool,
                       executedToolCount: Int) -> AIRetryDecision {
        if isCancellation { return .none }
        _ = executedToolCount // 已执行命令不重跑，见上方说明
        if isNetworkError(code: errorCode), appWasBackgrounded, !alreadyAutoRetried {
            return .autoRetryModelOnly
        }
        return .manualRetry
    }

    /// 错误提示人话版：网络类说清原因和下一步，其他保留原信息。
    static func friendlyMessage(errorCode: Int?, original: String,
                                appWasBackgrounded: Bool) -> String {
        if isNetworkError(code: errorCode) {
            return appWasBackgrounded
                ? "切后台时网络连接中断了。已执行的服务器命令不会重跑，点「重试」让 AI 接着刚才的结果继续。"
                : "网络连接中断了，检查网络后点「重试」。已执行的服务器命令不会重跑。"
        }
        return original
    }
}


extension AIProviderConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(AIProviderKind.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? kind.title
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? kind.defaultBaseURL
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        selectedModel = try c.decodeIfPresent(String.self, forKey: .selectedModel) ?? ""
        protocolKind = try c.decodeIfPresent(AIProtocolKind.self, forKey: .protocolKind) ?? kind.defaultProtocol
    }
}


extension TokenUsage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        cachedInputTokens = try c.decodeIfPresent(Int.self, forKey: .cachedInputTokens) ?? 0
        cacheCreationTokens = try c.decodeIfPresent(Int.self, forKey: .cacheCreationTokens) ?? 0
        requestCount = try c.decodeIfPresent(Int.self, forKey: .requestCount) ?? 0
    }
}




// MARK: - 工具卡片纯逻辑（折叠/行数/耗时/成败）

enum AIToolCardLogic {
    /// 脚本卡与工具输出卡默认折叠，长输出不刷屏
    static let defaultExpanded = false
    /// 折叠时预览的行数
    static let previewLineLimit = 2

    static func lineCount(_ text: String) -> Int {
        if text.isEmpty { return 0 }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }   // 末尾换行不算一行
        return lines.count
    }

    static func preview(_ text: String, maxLines: Int = previewLineLimit) -> String {
        text.components(separatedBy: "\n").prefix(maxLines).joined(separator: "\n")
    }

    static func durationText(_ seconds: Double?) -> String {
        guard let seconds else { return "" }
        return String(format: "%.1fs", seconds)
    }

    /// 工具名 → 卡片标题
    static func scriptTitle(toolName: String?) -> String {
        switch toolName {
        case "inspect_server": return "巡检脚本"
        case "browser_open": return "打开网页"
        default: return "运行脚本"
        }
    }

    /// 由工具结果文本判断成败（引擎内部的拦截/拒绝/超时文案算失败）
    static func isFailureResult(_ result: String) -> Bool {
        let prefixes = ["已拦截", "用户拒绝", "inspect_server 只允许", "没找到这台服务器",
                        "没有选目标服务器", "工具参数里没有命令", "执行超时",
                        "浏览器技能未启用", "URL 不合法", "打开网页失败",
                        "计划模式下不执行"]
        if prefixes.contains(where: { result.hasPrefix($0) }) { return true }
        return result.contains("\n[失败]") || result.hasPrefix("[失败]")
    }
}
