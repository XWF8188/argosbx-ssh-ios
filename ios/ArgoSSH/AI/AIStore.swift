import Foundation

/// AI 数据存储：服务商/设置/会话/技能存 UserDefaults JSON，API Key 只进 Keychain。
@MainActor
final class AIStore: ObservableObject {
    @Published var providers: [AIProviderConfig] = []
    @Published var activeProviderID: UUID?
    @Published var settings = AIChatSettings()
    @Published var conversations: [AIConversation] = []
    @Published var skills: [AISkill] = []
    @Published var sentMessages: [AISentMessage] = []
    @Published var openChatIDs: [UUID] = []   // Open Chats：后台打开的会话
    @Published var memories: [AIMemoryEntry] = []   // 长期记忆库（/memory）

    private let defaults = UserDefaults.standard

    init() { load() }

    var activeProvider: AIProviderConfig? {
        providers.first { $0.id == activeProviderID } ?? providers.first
    }
    var enabledSkills: [AISkill] { skills.filter(\.isEnabled) }

    func apiKey(for provider: AIProviderConfig) -> String {
        KeychainStore.aiCredential(account: "apikey.\(provider.id.uuidString)") ?? ""
    }
    func setAPIKey(_ key: String, for provider: AIProviderConfig) {
        KeychainStore.saveAICredential(key, account: "apikey.\(provider.id.uuidString)")
    }
    var socks5Password: String {
        get { KeychainStore.aiCredential(account: "socks5.password") ?? "" }
        set { KeychainStore.saveAICredential(newValue, account: "socks5.password") }
    }

    func upsertProvider(_ provider: AIProviderConfig) {
        if let i = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[i] = provider
        } else {
            providers.append(provider)
        }
        if activeProviderID == nil { activeProviderID = provider.id }
        save()
    }

    func deleteProvider(_ provider: AIProviderConfig) {
        providers.removeAll { $0.id == provider.id }
        KeychainStore.deleteAICredential(account: "apikey.\(provider.id.uuidString)")
        if activeProviderID == provider.id { activeProviderID = providers.first?.id }
        save()
    }

    func selectModel(providerID: UUID, model: String) {
        guard let i = providers.firstIndex(where: { $0.id == providerID }) else { return }
        providers[i].selectedModel = model
        if !providers[i].models.contains(model) { providers[i].models.append(model) }
        activeProviderID = providerID
        save()
    }

    func upsertConversation(_ conversation: AIConversation) {
        var c = conversation
        c.updatedAt = Date()
        if c.title == "新聊天", let first = c.messages.first(where: { $0.role == .user }) {
            c.title = String(first.content.prefix(24))
        }
        if let i = conversations.firstIndex(where: { $0.id == c.id }) {
            conversations[i] = c
        } else {
            conversations.insert(c, at: 0)
        }
        conversations.sort { $0.updatedAt > $1.updatedAt }
        save()
    }

    func deleteConversation(_ conversation: AIConversation) {
        conversations.removeAll { $0.id == conversation.id }
        openChatIDs.removeAll { $0 == conversation.id }
        save()
    }

    // MARK: - 已发送消息 / Open Chats

    func recordSent(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, sentMessages.first?.text != t else { return }
        sentMessages.insert(AISentMessage(text: t), at: 0)
        if sentMessages.count > 200 { sentMessages = Array(sentMessages.prefix(200)) }
        save()
    }

    func deleteSent(_ message: AISentMessage) {
        sentMessages.removeAll { $0.id == message.id }
        save()
    }

    func markOpen(_ conversationID: UUID) {
        if !openChatIDs.contains(conversationID) {
            openChatIDs.append(conversationID)
            save()
        }
    }

    func closeChat(_ conversationID: UUID) {
        openChatIDs.removeAll { $0 == conversationID }
        save()
    }

    var openConversations: [AIConversation] {
        openChatIDs.compactMap { id in conversations.first { $0.id == id } }
    }

    func upsertSkill(_ skill: AISkill) {
        if let i = skills.firstIndex(where: { $0.id == skill.id }) {
            skills[i] = skill
        } else {
            skills.append(skill)
        }
        save()
    }

    func deleteSkill(_ skill: AISkill) {
        guard !skill.isBuiltIn else { return }
        skills.removeAll { $0.id == skill.id }
        save()
    }

    func saveSettings() { save() }

    // MARK: - 长期记忆库

    /// AI 通过 save_memory 写入：先脱敏再存，凭据不进记忆库；去重、上限 200 条。
    @discardableResult
    func addMemory(_ content: String) -> Bool {
        let cleaned = AISecretRedactor.redacted(content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        guard !memories.contains(where: { $0.content == cleaned }) else { return true }
        memories.insert(AIMemoryEntry(content: cleaned), at: 0)
        if memories.count > 200 { memories = Array(memories.prefix(200)) }
        save()
        return true
    }

    func deleteMemory(_ entry: AIMemoryEntry) {
        memories.removeAll { $0.id == entry.id }
        save()
    }

    // MARK: - 持久化

    private func load() {
        if let data = defaults.data(forKey: "ai.providers.v1"),
           let decoded = try? JSONDecoder().decode([AIProviderConfig].self, from: data) {
            providers = decoded
        }
        if let raw = defaults.string(forKey: "ai.activeProviderID") {
            activeProviderID = UUID(uuidString: raw)
        }
        if let data = defaults.data(forKey: "ai.settings.v1"),
           let decoded = try? JSONDecoder().decode(AIChatSettings.self, from: data) {
            settings = decoded
        }
        if let data = defaults.data(forKey: "ai.conversations.v1"),
           let decoded = try? JSONDecoder().decode([AIConversation].self, from: data) {
            conversations = decoded
        }
        if let data = defaults.data(forKey: "ai.skills.v1"),
           let decoded = try? JSONDecoder().decode([AISkill].self, from: data), !decoded.isEmpty {
            skills = decoded
            if !skills.contains(where: { $0.name == AISkill.skillCreator.name }) {
                skills.insert(.skillCreator, at: 0)
            }
        } else {
            skills = [.skillCreator]
        }
        if let data = defaults.data(forKey: "ai.sentMessages.v1"),
           let decoded = try? JSONDecoder().decode([AISentMessage].self, from: data) {
            sentMessages = decoded
        }
        if let data = defaults.data(forKey: "ai.memories.v1"),
           let decoded = try? JSONDecoder().decode([AIMemoryEntry].self, from: data) {
            memories = decoded
        }
        if let data = defaults.data(forKey: "ai.openChatIDs.v1"),
           let decoded = try? JSONDecoder().decode([UUID].self, from: data) {
            openChatIDs = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(providers) {
            defaults.set(data, forKey: "ai.providers.v1")
        }
        defaults.set(activeProviderID?.uuidString, forKey: "ai.activeProviderID")
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: "ai.settings.v1")
        }
        if let data = try? JSONEncoder().encode(conversations) {
            defaults.set(data, forKey: "ai.conversations.v1")
        }
        if let data = try? JSONEncoder().encode(skills) {
            defaults.set(data, forKey: "ai.skills.v1")
        }
        if let data = try? JSONEncoder().encode(sentMessages) {
            defaults.set(data, forKey: "ai.sentMessages.v1")
        }
        if let data = try? JSONEncoder().encode(memories) {
            defaults.set(data, forKey: "ai.memories.v1")
        }
        if let data = try? JSONEncoder().encode(openChatIDs) {
            defaults.set(data, forKey: "ai.openChatIDs.v1")
        }
    }
}
