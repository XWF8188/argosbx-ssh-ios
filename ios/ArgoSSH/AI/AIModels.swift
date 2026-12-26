import Foundation

// MARK: - 服务商预设

enum AIProviderKind: String, Codable, CaseIterable, Identifiable {
    case openAI, deepSeek, openRouter, siliconFlow, anthropic, zhipu, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .openRouter: return "OpenRouter"
        case .siliconFlow: return "SiliconFlow"
        case .anthropic: return "Anthropic"
        case .zhipu: return "智谱 GLM"
        case .custom: return "自定义"
        }
    }
    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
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
        case .openAI: return ["gpt-4o", "gpt-4o-mini"]
        case .deepSeek: return ["deepseek-chat", "deepseek-reasoner"]
        case .openRouter: return ["openai/gpt-4o-mini"]
        case .siliconFlow: return ["deepseek-ai/DeepSeek-V3"]
        case .anthropic: return ["claude-sonnet-4-5", "claude-haiku-4-5"]
        case .zhipu: return ["glm-4-plus", "glm-4-flash"]
        case .custom: return []
        }
    }
    var isAnthropicProtocol: Bool { self == .anthropic }
}

struct AIProviderConfig: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: AIProviderKind
    var name: String
    var baseURL: String
    var models: [String]
    var selectedModel: String

    static func preset(_ kind: AIProviderKind) -> AIProviderConfig {
        AIProviderConfig(kind: kind, name: kind.title, baseURL: kind.defaultBaseURL,
                         models: kind.defaultModels, selectedModel: kind.defaultModels.first ?? "")
    }
    /// 拼接口地址：baseURL 已带 /v1 等路径时直接接 endpoint。
    func endpoint(_ path: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: base + "/" + path)
    }
}

// MARK: - 聊天设置

enum AIReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case off, low, medium, high
    var id: String { rawValue }
    var title: String {
        switch self { case .off: return "关"; case .low: return "低"; case .medium: return "中"; case .high: return "高" }
    }
}

struct AIChatSettings: Codable, Equatable {
    var systemPrompt: String = "你是 ArgoSSH 内置的服务器运维助手。回答简洁准确；涉及服务器操作时先说明再执行，优先只读巡检。"
    var temperature: Double = 0.7
    var maxOutputTokens: Int = 4096
    var reasoningEffort: AIReasoningEffort = .medium
    var replyLanguage: String = "简体中文"
    var confirmCommands: Bool = true          // 命令确认开关，默认开
    var commandTimeoutSeconds: Int = 180       // 执行超时，默认 3 分钟
    var maxToolRounds: Int = 50                // 工具轮数上限
    var customUserAgent: String = ""           // 空 = 默认
    var socks5Enabled: Bool = false
    var socks5Host: String = ""
    var socks5Port: Int = 1080
    var socks5Username: String = ""
    // SOCKS5 密码存 Keychain，不进设置 JSON
}

// MARK: - 消息 / 会话 / 用量

enum AIMessageRole: String, Codable { case user, assistant, tool, system }

struct AIMessage: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var role: AIMessageRole
    var content: String
    var toolName: String? = nil
    var date: Date = Date()
}

struct TokenUsage: Codable, Equatable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cachedInputTokens: Int = 0
    var totalTokens: Int { inputTokens + outputTokens }
    mutating func add(_ other: TokenUsage) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        cachedInputTokens += other.cachedInputTokens
    }
    static func format(_ n: Int) -> String {
        if n >= 1000 { return String(format: "%.1fK", Double(n) / 1000) }
        return "\(n)"
    }
}

struct AIConversation: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "新聊天"
    var messages: [AIMessage] = []
    var usage: TokenUsage = TokenUsage()
    var serverID: UUID? = nil
    var updatedAt: Date = Date()
}

// MARK: - 技能

struct AISkill: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var description: String
    var instructions: String
    var isBuiltIn: Bool = false
    var isEnabled: Bool = true

    static let skillCreator = AISkill(
        name: "skill-creator",
        description: "Create new skills or improve existing ones. Use this skill whenever the user wants to create or edit a skill.",
        instructions: "当用户想新建或改进技能时：先问清用途与触发场景，再给出技能名称、一句话描述和完整指令文本，确认后提醒用户到「技能」页新建并粘贴。指令要具体、可执行、带边界条件。",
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
        .init(icon: "network", text: "检查 argosbx 节点服务是否正常运行"),
        .init(icon: "shield.lefthalf.filled", text: "巡检这台服务器的安全风险"),
    ]
}

// MARK: - 斜杠命令

enum AISlashCommand: Equatable {
    case help, newChat, clear, plan(Bool?), usage, model, server, skills
    case skill(name: String, rest: String)
    case unknown(String)

    static func parse(_ text: String) -> AISlashCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = (parts.first ?? "").lowercased()
        let rest = parts.count > 1 ? parts[1] : ""
        switch cmd {
        case "help", "帮助": return .help
        case "new", "新聊天": return .newChat
        case "clear", "清空": return .clear
        case "plan", "计划":
            if rest == "on" || rest == "开" { return .plan(true) }
            if rest == "off" || rest == "关" { return .plan(false) }
            return .plan(nil)
        case "usage", "用量": return .usage
        case "model", "模型": return .model
        case "server", "服务器": return .server
        case "skills", "技能": return .skills
        case "skill":
            let sub = rest.split(separator: " ", maxSplits: 1).map(String.init)
            return .skill(name: sub.first ?? "", rest: sub.count > 1 ? sub[1] : "")
        default: return .unknown(cmd)
        }
    }

    static let helpText = """
    可用斜杠命令：
    /new 新聊天 · /clear 清空当前对话 · /plan 开关计划模式
    /model 模型设置 · /server 选择目标服务器 · /skills 技能
    /skill <名称> <问题> 用指定技能提问 · /usage 查看 Token 用量
    """
}

// MARK: - 危险命令拦截

enum DangerCommandGuard {
    /// 返回拦截原因；nil = 放行（仍可能需要用户确认）。
    static func blockReason(for command: String) -> String? {
        let c = command.lowercased()
        let patterns: [(String, String)] = [
            (#"rm\s+(-[a-z]*r[a-z]*f|-[a-z]*f[a-z]*r)\s+(/|/\*|~|\$home)(\s|$|;)"#, "递归强制删除根目录/家目录"),
            (#"\bmkfs(\.| )"#, "格式化文件系统"),
            (#"\bdd\b[^|]*\bof=/dev/(sd|nvme|vd|hd)"#, "dd 直写磁盘设备"),
            (#">\s*/dev/(sd|nvme|vd|hd)"#, "重定向写磁盘设备"),
            (#":\(\)\s*\{\s*:\|:"#, "fork 炸弹"),
            (#"\b(shutdown|poweroff|halt)\b"#, "关机"),
            (#"\breboot\b"#, "重启服务器"),
            (#"\binit\s+[06]\b"#, "关机/重启"),
            (#"chmod\s+(-r\s+)?777\s+/(\s|$)"#, "给根目录 777 权限"),
            (#"\b(userdel|deluser)\b.*\broot\b"#, "删除 root 用户"),
            (#">\s*/etc/(passwd|shadow|sudoers)"#, "覆写系统账号文件"),
            (#"\biptables\s+-f\b"#, "清空防火墙规则"),
            (#"\bnft\s+flush\s+ruleset\b"#, "清空防火墙规则"),
            (#"curl[^|]*\|\s*(sudo\s+)?(ba)?sh"#, "下载脚本直接管道执行"),
            (#"wget[^|]*\|\s*(sudo\s+)?(ba)?sh"#, "下载脚本直接管道执行"),
        ]
        for (pattern, reason) in patterns {
            if c.range(of: pattern, options: .regularExpression) != nil {
                return reason
            }
        }
        return nil
    }

    /// 只读巡检命令（inspect_server 只允许这类开头）。
    static func isReadOnly(_ command: String) -> Bool {
        let first = command.trimmingCharacters(in: .whitespaces)
            .split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        let allowed: Set<String> = ["df", "du", "free", "uptime", "top", "ps", "ss", "netstat",
            "systemctl", "journalctl", "docker", "ls", "cat", "tail", "head", "grep", "uname",
            "hostname", "whoami", "id", "ip", "ping", "curl", "lsblk", "vmstat", "iostat", "env", "date"]
        guard allowed.contains(first) else { return false }
        // 含写重定向/管道到 shell 的不算只读
        if command.contains(">") || blockReason(for: command) != nil { return false }
        if first == "systemctl" {
            let ok = ["status", "is-active", "is-enabled", "list-units", "show"]
            return ok.contains { command.contains("systemctl \($0)") } || command == "systemctl"
        }
        if first == "docker" {
            let ok = ["ps", "stats", "images", "logs", "inspect", "version", "info"]
            return ok.contains { command.contains("docker \($0)") }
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
