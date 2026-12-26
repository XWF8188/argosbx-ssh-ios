import SwiftUI
import WebKit
import UIKit
import UniformTypeIdentifiers

// MARK: - Open Chats（多会话后台切换）

struct AIOpenChatsView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    var currentID: UUID
    var onPick: (AIConversation) -> Void
    var onNew: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if ai.openConversations.isEmpty {
                        GlassCard { Text("没有打开的聊天。").foregroundStyle(.secondary) }
                    }
                    ForEach(ai.openConversations) { conversation in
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
                                if conversation.id == currentID {
                                    Text("当前").font(.caption).foregroundStyle(GlassTheme.accent)
                                }
                                Button {
                                    ai.closeChat(conversation.id)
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
                            row("缓存输入", conversation.usage.cachedInputTokens)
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
                                Text(TokenUsage.format(conversation.contextTokens)).monospacedDigit()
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
            Text(TokenUsage.format(value)).monospacedDigit()
        }
    }
}

// MARK: - / 技能面板

struct AISkillPanelView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    var onPickSkill: (AISkill) -> Void
    var onPickCommand: (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    Text("技能").font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(ai.skills) { skill in
                        GlassCard {
                            HStack(spacing: 10) {
                                Image(systemName: "star.fill").foregroundStyle(GlassTheme.accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(skill.name).font(.headline)
                                    Text(skill.description)
                                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                Text(skill.isEnabled ? "已启用" : "未启用")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onPickSkill(skill)
                                dismiss()
                            }
                        }
                    }
                    Text("斜杠命令").font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(["/new 新聊天", "/clear 清空当前对话", "/plan 计划模式",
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

// MARK: - 内置浏览器

struct AIBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State var urlText: String
    @State private var currentURL: URL?

    init(initialURL: String = "") {
        _urlText = State(initialValue: initialURL)
        _currentURL = State(initialValue: URL(string: initialURL))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("输入网址，如 https://example.com", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .glassField()
                        .onSubmit { open() }
                    Button("打开") { open() }
                        .buttonStyle(.glass)
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, 10)
                if let currentURL {
                    AIWebView(url: currentURL)
                } else {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "globe").font(.largeTitle).foregroundStyle(.secondary)
                        Text("输入网址打开，或让 AI 用 browser_open 打开页面。")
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func open() {
        var text = urlText.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        currentURL = URL(string: text)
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

/// AI browser_open 工具：抓页面文本摘要（不执行 JS）。
enum AIBrowserTool {
    static func fetchText(urlString: String) async -> String {
        var text = urlString.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return "URL 不合法：\(urlString)"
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
            return "[\(url.absoluteString) HTTP \(status)]\n" + String(plain.prefix(8000))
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
        if let text = String(data: data.prefix(200_000), encoding: .utf8),
           !text.contains("\0") {
            return AIAttachment(kind: .file, name: name, mimeType: "text/plain",
                                textContent: String(text.prefix(60_000)))
        }
        return AIAttachment(kind: .file, name: name,
                            note: "已复制到 AI 工作目录（二进制文件，\(data.count) 字节），内容未注入对话。")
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
