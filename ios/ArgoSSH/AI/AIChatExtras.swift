import SwiftUI
import WebKit
import CoreFoundation
import UIKit
import UniformTypeIdentifiers

// MARK: - Open Chats（多会话后台切换）

struct AIOpenChatsView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    var currentID: UUID
    var onPick: (AIConversation) -> Void
    var onNew: () -> Void
    /// 生成中/待确认徽标（引擎状态，聊天页传入）
    var badge: (UUID) -> String? = { _ in nil }
    /// 关闭会话时处理引擎（停流/切走当前会话）
    var onClose: (AIConversation) -> Void = { _ in }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if ai.openConversations.isEmpty {
                        GlassCard { Text("没有打开的聊天。").foregroundStyle(.secondary) }
                    }
                    ForEach(ai.openConversations, id: \.id) { (conversation: AIConversation) in
                        GlassCard {
                            HStack(spacing: 10) {
                                Image(systemName: conversation.id == currentID
                                      ? "bubble.left.fill" : "bubble.left")
                                    .foregroundStyle(GlassTheme.accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(conversation.title).font(.headline).lineLimit(1)
                                    Text("\(conversation.messages.count) 条 · \(TokenUsage.format(conversation.usage.totalTokens)) tokens · \(conversation.updatedAt.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let badgeText = badge(conversation.id) {
                                    Text(badgeText)
                                        .font(.caption.bold())
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(Capsule().fill(
                                            badgeText == "待确认"
                                                ? Color.orange.opacity(0.25)
                                                : GlassTheme.accent.opacity(0.2)))
                                        .foregroundStyle(badgeText == "待确认" ? .orange : GlassTheme.accent)
                                }
                                if conversation.id == currentID {
                                    Text("当前").font(.caption).foregroundStyle(GlassTheme.accent)
                                }
                                Button {
                                    ai.closeChat(conversation.id)
                                    onClose(conversation)
                                } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.glass)
                                .accessibilityLabel("关闭这个聊天（不删历史）")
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
            .navigationTitle("Open Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { onNew(); dismiss() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新聊天")
                }
            }
        }
    }
}

// MARK: - 已发送消息

struct AISentMessagesView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var onPick: (String) -> Void

    private var filtered: [AISentMessage] {
        search.isEmpty ? ai.sentMessages
            : ai.sentMessages.filter { $0.text.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if filtered.isEmpty {
                        GlassCard {
                            Text(ai.sentMessages.isEmpty ? "还没有已发送消息。" : "没有匹配的消息。")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(filtered) { message in
                        GlassCard {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(message.text).lineLimit(3)
                                    Text(message.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    ai.deleteSent(message)
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.glass)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onPick(message.text)
                                dismiss()
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("已发送消息")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索已发送消息")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Token 用量详情

struct AIUsageDetailView: View {
    @Environment(\.dismiss) private var dismiss
    var conversation: AIConversation

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "Token 用量") {
                        VStack(spacing: 10) {
                            row("总计", conversation.usage.totalTokens)
                            GlassDivider()
                            row("输入", conversation.usage.inputTokens)
                            row("缓存读取（已含在输入内）", conversation.usage.cachedInputTokens)
                            row("缓存写入（已含在输入内）", conversation.usage.cacheCreationTokens)
                            row("输出", conversation.usage.outputTokens)
                            GlassDivider()
                            HStack {
                                Text("请求数")
                                Spacer()
                                Text("\(conversation.usage.requestCount)").monospacedDigit()
                            }
                            HStack {
                                Text("当前上下文")
                                Spacer()
                                Text(TokenUsage.exact(conversation.contextTokens)).monospacedDigit()
                            }
                            if conversation.usage.requestCount == 0 {
                                Text("服务商未返回 usage（或还没发过消息），这里的 0 不代表没消耗。")
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("用量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, _ value: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(TokenUsage.exact(value)).monospacedDigit()
        }
    }
}

// MARK: - / 技能面板

struct AISkillPanelView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    var memoryEnabled: Bool = false
    var thinkingEffort: AIReasoningEffort = .medium
    var onPickSkill: (AISkill) -> Void
    var onPickCommand: (String) -> Void
    var onRunCommand: (String) -> Void = { _ in }
    var onSetThinking: (AIReasoningEffort) -> Void = { _ in }

    @State private var localMemoryEnabled: Bool?
    @State private var localThinking: AIReasoningEffort?

    private var memoryOn: Bool { localMemoryEnabled ?? memoryEnabled }
    private var thinking: AIReasoningEffort { localThinking ?? thinkingEffort }

    private func commandRow(icon: String, title: String, detail: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3).foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    Text("技能").font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(ai.skills, id: \.id) { (skill: AISkill) in
                        GlassCard {
                            HStack(spacing: 10) {
                                Image(systemName: "star.fill").foregroundStyle(GlassTheme.accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(skill.name).font(.headline)
                                    Text(skill.description)
                                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                Text(skill.isEnabled ? "已启用" : "已禁用，不能调用")
                                    .font(.caption)
                                    .foregroundStyle(skill.isEnabled ? Color.secondary : Color.orange)
                            }
                            .opacity(skill.isEnabled ? 1 : 0.55)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard skill.isEnabled else { return }
                                onPickSkill(skill)
                                dismiss()
                            }
                        }
                    }
                    Text("斜杠命令").font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    GlassCard {
                        VStack(alignment: .leading, spacing: 16) {
                            commandRow(icon: "trash", title: "/clear",
                                       detail: "清空本次对话的全部消息，用量同时清零") {
                                onRunCommand("/clear")
                                dismiss()
                            }
                            commandRow(icon: "arrow.down.right.and.arrow.up.left",
                                       title: "/compact",
                                       detail: "把对话历史压缩成摘要，省 Token 继续聊") {
                                onRunCommand("/compact")
                                dismiss()
                            }
                            commandRow(icon: "brain.head.profile", title: "/memory",
                                       detail: AIMemoryLogic.description(enabled: memoryOn)) {
                                localMemoryEnabled = !memoryOn
                                onRunCommand("/memory")
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "lightbulb.max")
                                        .font(.title3)
                                        .foregroundStyle(thinking == .off ? Color.secondary : GlassTheme.accent)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("/thinking").font(.headline)
                                            .foregroundStyle(thinking == .off ? Color.primary : GlassTheme.accent)
                                        Text("开关深度思考，思考越深越准，也越耗 Token")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if thinking != .off {
                                        Button("关闭") {
                                            localThinking = .off
                                            onSetThinking(.off)
                                        }
                                        .font(.footnote)
                                    }
                                }
                                Picker("深度思考", selection: Binding(
                                    get: {
                                        switch thinking {
                                        case .off: return AIReasoningEffort.off
                                        case .minimal, .low: return .low
                                        case .medium, .high, .xhigh: return .high
                                        case .max: return .max
                                        }
                                    },
                                    set: { localThinking = $0; onSetThinking($0) })) {
                                    Text("低").tag(AIReasoningEffort.low)
                                    Text("高").tag(AIReasoningEffort.high)
                                    Text("最大").tag(AIReasoningEffort.max)
                                }
                                .pickerStyle(.segmented)
                            }
                            Divider()
                            ForEach(["/new 新聊天", "/plan 计划模式（只出方案不执行）",
                                     "/model 模型设置", "/server 选择目标服务器",
                                     "/skills 技能", "/usage 查看 Token 用量", "/help 帮助"],
                                    id: \.self) { line in
                                Button(line) {
                                    onPickCommand(String(line.split(separator: " ").first ?? ""))
                                    dismiss()
                                }
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("技能与命令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 记忆库

struct AIMemoryLibraryView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if ai.memories.isEmpty {
                        GlassCard {
                            VStack(spacing: 8) {
                                Image(systemName: "brain.head.profile")
                                    .font(.largeTitle).foregroundStyle(.secondary)
                                Text("记忆库是空的").font(.headline)
                                Text("在对话里用 /memory 开启记忆，AI 会把值得长期记住的事写到这里。")
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        ForEach(ai.memories, id: \.id) { (entry: AIMemoryEntry) in
                            GlassCard {
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entry.content)
                                            .textSelection(.enabled)
                                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        ai.deleteMemory(entry)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .accessibilityLabel("删除这条记忆")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle("记忆库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 内置浏览器（多标签）

struct AIBrowserTab: Identifiable, Equatable {
    var id: UUID = UUID()
    var url: URL
    var title: String { url.host ?? url.absoluteString }
}

/// 浏览器标签库：手动打开与 AI browser_open 打开的页面都进这里。
@MainActor
final class AIBrowserTabs: ObservableObject {
    static let shared = AIBrowserTabs()
    @Published private(set) var tabs: [AIBrowserTab] = []
    @Published var selectedID: UUID?

    var selectedTab: AIBrowserTab? { tabs.first { $0.id == selectedID } }

    /// 打开 URL：已有同址标签则选中它，否则新建标签并选中。
    func open(_ url: URL) {
        if let existing = tabs.first(where: { $0.url == url }) {
            selectedID = existing.id
            return
        }
        let tab = AIBrowserTab(url: url)
        tabs.append(tab)
        selectedID = tab.id
    }

    func close(_ tab: AIBrowserTab) {
        tabs.removeAll { $0.id == tab.id }
        if selectedID == tab.id {
            selectedID = tabs.last?.id
        }
    }

    func closeAll() {
        tabs = []
        selectedID = nil
    }
}

struct AIBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var browserTabs = AIBrowserTabs.shared
    @State private var urlText: String
    @State private var addressError: String?

    init(initialURL: String = "") {
        _urlText = State(initialValue: initialURL)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("https://example.com", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .glassField()
                        .onSubmit { openFromAddressBar() }
                    Button("打开") { openFromAddressBar() }
                        .buttonStyle(.glass)
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.top, 10)
                if let addressError {
                    Label(addressError, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, GlassTheme.pagePadding)
                        .padding(.top, 6)
                }
                Text("AI 用 browser_open 时会打开网页并读取渲染后文本（不能点击/填表）。")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, GlassTheme.pagePadding)
                    .padding(.vertical, 8)

                if !browserTabs.tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(browserTabs.tabs) { tab in
                                HStack(spacing: 6) {
                                    Image(systemName: "globe").font(.caption)
                                    Text(tab.title).lineLimit(1)
                                    Button {
                                        browserTabs.close(tab)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                    }
                                    .accessibilityLabel("关闭标签 \(tab.title)")
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Capsule().fill(
                                    browserTabs.selectedID == tab.id
                                        ? GlassTheme.accent.opacity(0.35)
                                        : Color.primary.opacity(0.08)))
                                .contentShape(Capsule())
                                .onTapGesture {
                                    browserTabs.selectedID = tab.id
                                    urlText = tab.url.absoluteString
                                }
                            }
                        }
                        .padding(.horizontal, GlassTheme.pagePadding)
                    }
                    .padding(.bottom, 8)
                }

                if let tab = browserTabs.selectedTab {
                    AIWebView(url: tab.url)
                        .id(tab.id)
                } else {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "safari.fill")
                            .font(.system(size: 54))
                            .foregroundStyle(.white)
                            .frame(width: 92, height: 92)
                            .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(LinearGradient(
                                    colors: [.blue, .cyan],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                        Text("暂无浏览器标签页").font(.title3.bold())
                        Text("在此打开网址，或让 AI 调用 browser_open。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    Spacer()
                }
            }
            .glassPage()
            .navigationTitle("浏览器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("全部关闭") { browserTabs.closeAll() }
                        .disabled(browserTabs.tabs.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                if let tab = browserTabs.selectedTab {
                    urlText = tab.url.absoluteString
                } else if !urlText.isEmpty {
                    openFromAddressBar()
                }
            }
        }
    }

    private func openFromAddressBar() {
        switch AIBrowserURL.validate(urlText) {
        case .success(let url):
            addressError = nil
            urlText = url.absoluteString
            browserTabs.open(url)
        case .failure(let error):
            addressError = error.message
        }
    }
}

struct AIWebView: UIViewRepresentable {
    var url: URL
    func makeUIView(context: Context) -> WKWebView { WKWebView() }
    func updateUIView(_ webView: WKWebView, context: Context) {
        if webView.url != url {
            webView.load(URLRequest(url: url))
        }
    }
}

/// AI browser_open 工具：用 WKWebView 真加载页面并运行 JavaScript，
/// 取渲染后的正文文本（innerText）交回助手；失败时回退抓 HTML 剥文本。
/// 地址栏 / browser_open 共用的 URL 校验：只许 http/https 且带主机名。
enum AIBrowserURL {
    struct Failure: Error, Equatable { var message: String }
    static func validate(_ raw: String) -> Result<URL, Failure> {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(Failure(message: "先输入网址。")) }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased() else {
            return .failure(Failure(message: "网址不合法：\(raw)"))
        }
        guard ["http", "https"].contains(scheme) else {
            return .failure(Failure(message: "只支持 http/https 网址，不打开 \(scheme):// 这类链接。"))
        }
        guard let host = url.host, !host.isEmpty else {
            return .failure(Failure(message: "网址缺少主机名：\(raw)"))
        }
        return .success(url)
    }

    /// 回传文本截断并标注（先由调用方脱敏，这里只截断标注）。
    static func truncated(_ text: String, limit: Int = 8000) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit))
            + "\n[已截断：页面文本共 \(text.count) 字，只回传前 \(limit) 字]"
    }
}

enum AIBrowserTool {
    static func fetchText(urlString: String) async -> String {
        let url: URL
        switch AIBrowserURL.validate(urlString) {
        case .success(let valid): url = valid
        case .failure(let error): return "URL 不合法：\(error.message)"
        }
        // AI 打开的页面进浏览器标签列表，用户可在浏览器页查看
        await MainActor.run { AIBrowserTabs.shared.open(url) }
        if let rendered = await AIBrowserRenderer.shared.renderText(url: url),
           !rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "[\(url.absoluteString)]\n" + AIBrowserURL.truncated(rendered)
        }
        do {
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let html = String(decoding: data.prefix(400_000), as: UTF8.self)
            let plain = stripHTML(html)
            return "[\(url.absoluteString) HTTP \(status)]\n" + AIBrowserURL.truncated(plain)
        } catch {
            return "打开网页失败：\(error.localizedDescription)"
        }
    }

    static func stripHTML(_ html: String) -> String {
        var text = html
        for pattern in [#"(?is)<script.*?</script>"#, #"(?is)<style.*?</style>"#,
                        #"(?is)<noscript.*?</noscript>"#, #"(?s)<[^>]+>"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}

/// 后台 WKWebView 渲染器：加载页面、等 JS 跑完、取 document.body.innerText。
@MainActor
final class AIBrowserRenderer: NSObject, WKNavigationDelegate {
    static let shared = AIBrowserRenderer()
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String?, Never>?
    private var timeoutTask: Task<Void, Never>?

    func renderText(url: URL) async -> String? {
        finish(nil)   // 上一个未完成的先收尾，避免 continuation 泄漏
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                             configuration: config)
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15"
        view.navigationDelegate = self
        webView = view
        return await withCheckedContinuation { cont in
            continuation = cont
            timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                self.finish(nil)
            }
            view.load(URLRequest(url: url, timeoutInterval: 25))
        }
    }

    private func finish(_ text: String?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView = nil
        continuation?.resume(returning: text)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 给页面 JS 一点时间渲染动态内容，再取正文
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard self.webView === webView else { return }
            let result = try? await webView.evaluateJavaScript(
                "document.body ? document.body.innerText : ''")
            self.finish(result as? String)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(nil)
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(nil)
    }
}

// MARK: - 相机

struct AICameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    var onImage: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: AICameraPicker
        init(_ parent: AICameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - 附件加载

enum AIAttachmentLoader {
    /// 图片压缩到最长边 1568 后 JPEG base64，随消息发给视觉模型。
    static func imageAttachment(_ image: UIImage, name: String = "photo.jpg") -> AIAttachment? {
        let maxSide: CGFloat = 1568
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        guard let data = resized.jpegData(compressionQuality: 0.8) else { return nil }
        return AIAttachment(kind: .image, name: name, mimeType: "image/jpeg",
                            base64: data.base64EncodedString())
    }

    /// 文件：复制到 AI 工作目录（Documents/AIWorkspace），文本文件读内容注入。
    static func fileAttachment(url: URL) -> AIAttachment {
        let name = url.lastPathComponent
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        copyToWorkspace(url: url, name: name)
        let data = (try? Data(contentsOf: url)) ?? Data()
        let ext = url.pathExtension.lowercased()
        let imageExts = ["jpg", "jpeg", "png", "gif", "webp", "heic"]
        if imageExts.contains(ext), let image = UIImage(data: data),
           let att = imageAttachment(image, name: name) {
            return att
        }
        if let text = decodeText(data), !text.contains("\0") {
            var content = String(text.prefix(60_000))
            if text.count > 60_000 || data.count > 200_000 {
                content += "\n[附件已截断：文件 \(data.count) 字节 / 文本 \(text.count) 字，只注入前 60000 字]"
            }
            return AIAttachment(kind: .file, name: name, mimeType: "text/plain",
                                textContent: content)
        }
        return AIAttachment(kind: .file, name: name,
                            note: "已复制到 AI 工作目录（二进制文件，\(data.count) 字节），内容未注入对话。")
    }

    /// 文本解码依次试 UTF-8、UTF-16、GB18030（兼容 GBK 中文文件），都不行算二进制。
    static func decodeText(_ data: Data) -> String? {
        let slice = data.prefix(200_000)
        if let text = String(data: slice, encoding: .utf8) { return text }
        // UTF-16 只认 BOM，免得把 GBK 字节误解成 UTF-16 乱码
        if slice.starts(with: [0xFF, 0xFE]) || slice.starts(with: [0xFE, 0xFF]),
           let text = String(data: slice, encoding: .utf16) { return text }
        let gb18030 = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: slice, encoding: gb18030)
    }

    static func copyToWorkspace(url: URL, name: String) {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return }
        let dir = docs.appendingPathComponent("AIWorkspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: url, to: dest)
    }
}
