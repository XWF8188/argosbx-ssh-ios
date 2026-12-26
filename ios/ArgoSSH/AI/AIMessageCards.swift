import SwiftUI

// MARK: - 思考卡（灰色斜体小字，可折叠，默认折叠）

struct AIReasoningView: View {
    var text: String
    var isStreaming: Bool = false
    @State private var expanded = AIToolCardLogic.defaultExpanded

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(.caption)
                    Text(isStreaming ? "思考中…" : "思考过程")
                        .font(.caption.bold())
                    Text("· \(AIToolCardLogic.lineCount(text)) 行")
                        .font(.caption)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Text(text)
                    .font(.footnote)
                    .italic()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - 工具卡片（运行脚本 + 工具输出，NeoServer 样式 / Liquid Glass 主题）

struct AIToolCardsView: View {
    var message: AIMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let command = message.toolCommand, !command.isEmpty {
                AIScriptCard(toolName: message.toolName,
                             command: command,
                             durationSeconds: message.toolDurationSeconds,
                             succeeded: message.toolSucceeded ?? true)
            }
            AIToolOutputCard(output: message.content,
                             succeeded: message.toolSucceeded ?? true)
        }
    }
}

/// 「运行脚本 x.xs」卡：绿色终端图标+成功勾，折叠显示脚本前两行，
/// 展开显示「脚本」区 + 复制 + 等宽代码块。默认折叠。
struct AIScriptCard: View {
    var toolName: String?
    var command: String
    var durationSeconds: Double?
    var succeeded: Bool
    @State private var expanded = AIToolCardLogic.defaultExpanded

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "terminal.fill")
                            .font(.body)
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.green.opacity(0.85)))
                        Image(systemName: succeeded
                              ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(succeeded ? .green : .red)
                            .background(Circle().fill(Color(.systemBackground)))
                            .offset(x: 4, y: 4)
                    }
                    Text(AIToolCardLogic.scriptTitle(toolName: toolName))
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    let duration = AIToolCardLogic.durationText(durationSeconds)
                    if !duration.isEmpty {
                        Text(duration)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                HStack {
                    Text(toolName == "browser_open" ? "网址" : "脚本")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    AICopyButton(text: command)
                }
                Text(command)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.07, green: 0.07, blue: 0.12)))
            } else {
                Text(AIToolCardLogic.preview(command))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(AIToolCardLogic.previewLineLimit)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(GlassTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: GlassTheme.cardRadius))
    }
}

/// 「工具输出 · 行数」卡：左竖线，折叠/展开，复制按钮，等宽灰字。默认折叠。
struct AIToolOutputCard: View {
    var output: String
    var succeeded: Bool
    @State private var expanded = AIToolCardLogic.defaultExpanded

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill((succeeded ? Color.green : Color.red).opacity(0.55))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "list.bullet")
                                .font(.caption.bold())
                            Text("工具输出")
                                .font(.subheadline.bold())
                            Text("· \(AIToolCardLogic.lineCount(output))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    if expanded {
                        AICopyButton(text: output)
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "折叠工具输出" : "展开工具输出")
                }
                Text(expanded ? output : AIToolCardLogic.preview(output))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(expanded ? nil : AIToolCardLogic.previewLineLimit)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(GlassTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: GlassTheme.cardRadius))
    }
}
