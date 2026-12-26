import SwiftUI
import UIKit

/// SSH 执行页：实时日志滚动显示，结束后提取节点链接。
/// 日志区是深色玻璃，可读性优先；链接行玻璃化。
struct RunLogView: View {
    let server: ServerProfile
    let title: String
    let command: String
    /// 查看节点时从输出里恢复到上次完整命令后回调（没装过则不回调）
    var onRecoveredCommand: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var logText: String = ""
    @State private var isRunning = true
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var links: [String] = []
    @State private var runTask: Task<Void, Never>?
    @State private var copiedAll = false
    /// SSH 执行中切后台保活（系统给的后台时间有限，长部署仍可能被挂起）
    @State private var backgroundKeeper = BackgroundTaskKeeper()

    var body: some View {
        NavigationStack {
            VStack(spacing: GlassTheme.cardSpacing) {
                logArea
                if !links.isEmpty {
                    linksArea
                }
                if let statusMessage {
                    Label(
                        statusMessage,
                        systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(statusIsError ? .red : .green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassEffect(
                        .regular.tint((statusIsError ? Color.red : Color.green).opacity(0.18)),
                        in: .rect(cornerRadius: 18)
                    )
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
            .glassPage()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if isRunning {
                        Button("断开", role: .destructive) {
                            runTask?.cancel()
                        }
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if isRunning {
                        ProgressView()
                    } else if !links.isEmpty {
                        Button(copiedAll ? "已复制全部" : "复制全部链接") {
                            UIPasteboard.general.string = links.joined(separator: "\n")
                            copiedAll = true
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isRunning)
            .task {
                await start()
            }
            .onDisappear {
                runTask?.cancel()
            }
        }
    }

    private var logArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(logText.isEmpty ? "准备中…" : logText)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(Color(red: 0.62, green: 1.0, blue: 0.72))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
                Color.clear
                    .frame(height: 1)
                    .id("logBottom")
            }
            .background(
                RoundedRectangle(cornerRadius: GlassTheme.cardRadius, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .glassEffect(.regular, in: .rect(cornerRadius: GlassTheme.cardRadius))
            .onChange(of: logText) { _, _ in
                proxy.scrollTo("logBottom", anchor: .bottom)
            }
        }
    }

    private var linksArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("节点 / 订阅链接（\(links.count) 条，点一条复制）")
                .font(.subheadline.bold())
            ScrollView {
                GlassEffectContainer(spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(links, id: \.self) { link in
                            Button {
                                UIPasteboard.general.string = link
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption)
                                        .foregroundStyle(GlassTheme.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(LinkExtractor.annotate(link))
                                            .font(.caption.bold())
                                            .foregroundStyle(GlassTheme.accent)
                                            .multilineTextAlignment(.leading)
                                        Text(link)
                                            .font(.system(.caption, design: .monospaced))
                                            .multilineTextAlignment(.leading)
                                            .foregroundStyle(.primary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
                        }
                    }
                }
            }
            .frame(maxHeight: 190)
        }
    }

    private func start() async {
        guard let password = KeychainStore.password(for: server.id), !password.isEmpty else {
            isRunning = false
            statusIsError = true
            statusMessage = "这台服务器还没存密码。回服务器列表点编辑按钮，把 SSH 密码填上再来。"
            return
        }

        backgroundKeeper.begin(name: "SSHRun")
        defer { backgroundKeeper.end() }
        let stream = SSHService.run(server: server, password: password, command: command)
        let task = Task { @MainActor in
            for await event in stream {
                switch event {
                case .log(let text):
                    logText += stripANSI(text)
                case .notice(let text):
                    logText += "[\(text)]\n"
                case .finished:
                    isRunning = false
                    statusIsError = false
                    if let recovered = CommandParser.extractRecoveredCommand(from: logText) {
                        onRecoveredCommand?(recovered)
                        statusMessage = "执行完成。已恢复服务器上次的完整命令，关闭本页后命令预览和协议开关会同步为原设置。"
                    } else {
                        statusMessage = "执行完成。节点链接在上面，点一条复制，或点右上角复制全部。"
                    }
                case .failed(let message):
                    isRunning = false
                    statusIsError = true
                    statusMessage = message
                }
                links = LinkExtractor.extract(from: logText)
            }
            if isRunning {
                isRunning = false
            }
            links = LinkExtractor.extract(from: logText)
        }
        runTask = task
        await task.value
        // 点「断开」取消时循环直接退出，不会收到事件，这里兜底收尾
        if isRunning {
            isRunning = false
            if statusMessage == nil {
                statusIsError = true
                statusMessage = "已断开。注意：服务器上的脚本可能还在继续跑，断开只是关掉这边的连接。"
            }
        }
    }

    /// 去掉脚本输出里的 ANSI 颜色控制码，日志才看得清。
    private func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;]*[A-Za-z]",
            with: "",
            options: .regularExpression
        )
    }
}
