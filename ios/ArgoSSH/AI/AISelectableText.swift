import SwiftUI
import UIKit

// MARK: - 可滑动选择复制的文本（UITextView）
//
// SwiftUI Text 的 textSelection 在真机上长按拖动选不中（卡片/玻璃背景
// 手势冲突），改用 UITextView：isSelectable=true、isEditable=false、
// 不自滚动，高度按内容自适应。长按出选择手柄，可拖动选部分文字复制。

struct AISelectableText: UIViewRepresentable {
    var attributed: NSAttributedString
    /// 0 = 不限行；折叠预览用 2
    var maxLines: Int = 0

    init(attributed: NSAttributedString, maxLines: Int = 0) {
        self.attributed = attributed
        self.maxLines = maxLines
    }

    init(text: String, font: UIFont, color: UIColor, maxLines: Int = 0) {
        self.attributed = NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: color])
        self.maxLines = maxLines
    }

    /// Markdown 行内样式（粗体/斜体/行内代码紫高亮/链接）转富文本
    init(markdownInline text: String, baseFont: UIFont, baseColor: UIColor, maxLines: Int = 0) {
        self.attributed = AIInlineMarkdown.nsAttributed(text, baseFont: baseFont, baseColor: baseColor)
        self.maxLines = maxLines
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.dataDetectorTypes = []
        textView.linkTextAttributes = [
            .foregroundColor: UIColor(red: 0.62, green: 0.50, blue: 1.0, alpha: 1),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        // 不抢外层滚动：拖动选择靠长按，普通滑动交给聊天 ScrollView
        textView.panGestureRecognizer.isEnabled = false
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        if textView.textContainer.maximumNumberOfLines != maxLines {
            textView.textContainer.maximumNumberOfLines = maxLines
            textView.textContainer.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        }
        // 内容没变不重设，避免流式渲染打断用户正在进行的选择
        if textView.attributedText != attributed {
            textView.attributedText = attributed
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // 短文本按实际宽度收缩（用户气泡不被撑满），长文本换行占满
        return CGSize(width: min(ceil(size.width), width), height: ceil(size.height))
    }
}

// MARK: - 行内 Markdown → NSAttributedString

extension AIInlineMarkdown {
    static func nsAttributed(_ text: String, baseFont: UIFont, baseColor: UIColor) -> NSAttributedString {
        guard let attr = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: text,
                                      attributes: [.font: baseFont, .foregroundColor: baseColor])
        }
        let result = NSMutableAttributedString()
        for run in attr.runs {
            let piece = String(attr[run.range].characters)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: baseColor,
            ]
            let intent = run.inlinePresentationIntent
            if let intent, intent.contains(.code) {
                attributes[.font] = UIFont.monospacedSystemFont(
                    ofSize: max(baseFont.pointSize - 1.5, 11), weight: .regular)
                attributes[.foregroundColor] = UIColor(red: 0.72, green: 0.62, blue: 1.0, alpha: 1)
                attributes[.backgroundColor] = UIColor(red: 0.55, green: 0.42, blue: 1.0, alpha: 0.22)
            } else if let intent {
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if !traits.isEmpty,
                   let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                    attributes[.font] = UIFont(descriptor: descriptor, size: baseFont.pointSize)
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            if let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self] {
                attributes[.link] = link
            }
            result.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return result
    }
}

// MARK: - 常用字体（与 SwiftUI 字号对齐，支持动态字体缩放）

enum AIFont {
    static func body() -> UIFont { .preferredFont(forTextStyle: .body) }
    static func headline() -> UIFont { .preferredFont(forTextStyle: .headline) }
    static func title3Bold() -> UIFont {
        .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title3).pointSize, weight: .bold)
    }
    static func subheadlineBold() -> UIFont {
        .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .bold)
    }
    static func footnoteItalic() -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .footnote)
        if let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: descriptor, size: base.pointSize)
        }
        return base
    }
    static func monoCallout() -> UIFont {
        .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize,
                              weight: .regular)
    }
    static func monoCaption() -> UIFont {
        .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
                              weight: .regular)
    }
}
