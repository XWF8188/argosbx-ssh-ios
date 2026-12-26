import SwiftUI
import WebKit
import UIKit

// MARK: - Markdown 块解析（纯逻辑，可单测）

enum AIMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list(items: [String], ordered: Bool)
    case quote(String)
    case code(language: String, code: String)
    case table(headers: [String], rows: [[String]])
    case rule
}

enum AIMarkdownParser {
    static func parse(_ text: String) -> [AIMarkdownBlock] {
        var blocks: [AIMarkdownBlock] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0
        var paragraph: [String] = []

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 代码围栏
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let language = String(trimmed.dropFirst(3))
                    .trimmingCharacters(in: .whitespaces).lowercased()
                var codeLines: [String] = []
                i += 1
                while i < lines.count,
                      !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1   // 跳过结束围栏（流式未闭合时 i 越界也安全）
                blocks.append(.code(language: language,
                                    code: codeLines.joined(separator: "\n")))
                continue
            }

            // 表格：当前行含 | 且下一行是分隔行 |---|---|
            if trimmed.contains("|"), i + 1 < lines.count,
               isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let headers = tableCells(line)
                var rows: [[String]] = []
                i += 2
                while i < lines.count,
                      lines[i].contains("|"),
                      !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(tableCells(lines[i]))
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // 分隔线
            if ["---", "***", "___"].contains(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            // 标题
            if let heading = headingLine(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            // 引用
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    quoteLines.append(String(t.dropFirst())
                        .trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quoteLines.joined(separator: "\n")))
                continue
            }

            // 列表（连续同类行合并）
            if let item = listItem(trimmed) {
                flushParagraph()
                var items = [item.text]
                let ordered = item.ordered
                i += 1
                while i < lines.count,
                      let next = listItem(lines[i].trimmingCharacters(in: .whitespaces)),
                      next.ordered == ordered {
                    items.append(next.text)
                    i += 1
                }
                blocks.append(.list(items: items, ordered: ordered))
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix("-") else { return false }
        let cells = tableCells(line)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let c = cell.replacingOccurrences(of: ":", with: "")
            return !c.isEmpty && c.allSatisfy { $0 == "-" }
        }
    }

    static func tableCells(_ line: String) -> [String] {
        var cells = line.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return cells
    }

    private static func headingLine(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level),
              trimmed.dropFirst(level).hasPrefix(" ") else { return nil }
        return (level, String(trimmed.dropFirst(level + 1))
            .trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ trimmed: String) -> (text: String, ordered: Bool)? {
        for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
            return (String(trimmed.dropFirst(2)), false)
        }
        // 有序：1. / 2) 等
        let digits = trimmed.prefix(while: { $0.isNumber })
        if !digits.isEmpty {
            let rest = trimmed.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return (String(rest.dropFirst(2)), true)
            }
        }
        return nil
    }
}

// MARK: - 行内样式（行内代码紫色高亮底）

enum AIInlineMarkdown {
    static func attributed(_ text: String, baseFont: Font = .body) -> AttributedString {
        var attr = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in attr.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                attr[run.range].foregroundColor = Color(red: 0.72, green: 0.62, blue: 1.0)
                attr[run.range].backgroundColor = GlassTheme.accent.opacity(0.22)
                attr[run.range].font = .system(.callout, design: .monospaced)
            }
        }
        return attr
    }
}

// MARK: - 复制按钮

struct AICopyButton: View {
    var text: String
    var label: String = "复制"
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                copied = false
            }
        } label: {
            Label(copied ? "已复制" : label,
                  systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(copied ? .green : GlassTheme.accent)
        .accessibilityLabel(copied ? "已复制" : label)
    }
}

// MARK: - Markdown 渲染（最终回复）

struct AIMarkdownView: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(AIMarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: AIMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            AISelectableText(markdownInline: text,
                             baseFont: level <= 1 ? AIFont.title3Bold()
                                 : (level == 2 ? AIFont.headline() : AIFont.subheadlineBold()),
                             baseColor: .label)
        case .paragraph(let text):
            AISelectableText(markdownInline: text, baseFont: AIFont.body(), baseColor: .label)
        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .top, spacing: 7) {
                        Text(ordered ? "\(index + 1)." : "•")
                            .foregroundStyle(GlassTheme.accent)
                            .font(.body.bold())
                        AISelectableText(markdownInline: item, baseFont: AIFont.body(),
                                         baseColor: .label)
                    }
                }
            }
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(GlassTheme.accent.opacity(0.7))
                    .frame(width: 3)
                AISelectableText(markdownInline: text, baseFont: AIFont.footnoteItalic(),
                                 baseColor: .secondaryLabel)
            }
        case .code(let language, let code):
            AICodeBlockView(language: language, code: code)
        case .table(let headers, let rows):
            AITableView(headers: headers, rows: rows)
        case .rule:
            GlassDivider()
        }
    }
}

// MARK: - 表格

struct AITableView: View {
    var headers: [String]
    var rows: [[String]]

    private var columnCount: Int {
        max(headers.count, rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<columnCount, id: \.self) { col in
                        cell(col < headers.count ? headers[col] : "", header: true)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { col in
                            cell(col < row.count ? row[col] : "",
                                 header: false, alternate: rowIndex % 2 == 1)
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(GlassTheme.accent.opacity(0.35), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func cell(_ text: String, header: Bool, alternate: Bool = false) -> some View {
        Text(AIInlineMarkdown.attributed(text))
            .font(header ? .subheadline.bold() : .subheadline)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(header ? GlassTheme.accent.opacity(0.20)
                        : (alternate ? Color.primary.opacity(0.05) : Color.clear))
            .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
    }
}

// MARK: - 代码块（深色等宽卡 + 复制；mermaid 全屏渲染）

struct AICodeBlockView: View {
    var language: String
    var code: String
    @State private var showMermaid = false

    private var isMermaid: Bool { language == "mermaid" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "代码" : language)
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if isMermaid {
                    Button {
                        showMermaid = true
                    } label: {
                        Label("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(GlassTheme.accent)
                }
                AICopyButton(text: code)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            AISelectableText(text: code, font: AIFont.monoCallout(),
                             color: UIColor.white.withAlphaComponent(0.92))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color(red: 0.07, green: 0.07, blue: 0.12)))
        .sheet(isPresented: $showMermaid) {
            AIMermaidView(code: code)
        }
    }
}

// MARK: - Mermaid 全屏（WKWebView + CDN 渲染，离线回退源码）

struct AIMermaidView: View {
    @Environment(\.dismiss) private var dismiss
    var code: String
    @State private var showSource = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AIMermaidWebView(code: code)
                if showSource {
                    ScrollView {
                        AISelectableText(text: code, font: AIFont.monoCallout(),
                                         color: .label)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .frame(maxHeight: 220)
                }
                Text("图由内置浏览器联网加载 mermaid 渲染；没网时点「源码」看原文。")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
            .navigationTitle("流程图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 14) {
                        AICopyButton(text: code)
                        Button(showSource ? "隐藏源码" : "源码") {
                            showSource.toggle()
                        }
                    }
                }
            }
        }
    }
}

struct AIMermaidWebView: UIViewRepresentable {
    var code: String

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // 代码经 JSON 编码进 JS 字符串，避免引号/反斜杠破页面
        let json = (try? JSONSerialization.data(withJSONObject: [code]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;background:transparent;font-family:-apple-system}
        #diagram{display:flex;justify-content:center;padding:12px}
        #diagram svg{max-width:100%;height:auto}</style></head>
        <body><div id="diagram">渲染中…</div>
        <script type="module">
        import mermaid from 'https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.esm.min.mjs';
        mermaid.initialize({startOnLoad:false, theme:'dark', securityLevel:'loose'});
        const code = \(json)[0];
        try {
          const {svg} = await mermaid.render('graph', code);
          document.getElementById('diagram').innerHTML = svg;
        } catch (e) {
          document.getElementById('diagram').textContent = '渲染失败：' + e.message;
        }
        </script></body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://cdn.jsdelivr.net"))
    }
}
