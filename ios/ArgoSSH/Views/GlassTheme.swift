import SwiftUI

/// Liquid Glass 主题层（iOS 26+ 原生 API）。
/// 统一尺度：页面边距 16、卡片间距 14、卡片圆角 24、卡内边距 16。
/// 原则：玻璃不叠玻璃——卡片是玻璃，卡内的输入框/代码块只用半透明填充，不再套 glassEffect。
/// 显示模式：日间 / 夜间 / 跟随系统，存 AppStorage("appearance")。
enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "日间"
        case .dark: return "夜间"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum GlassTheme {
    static let pagePadding: CGFloat = 16
    static let cardSpacing: CGFloat = 14
    static let cardRadius: CGFloat = 24
    static let cardPadding: CGFloat = 16
    static let accent = Color(red: 0.45, green: 0.35, blue: 0.95)
}

/// 全局固定背景：蓝/紫/粉光晕渐变，滚动时不跟滚，给玻璃提供折射内容。
/// 深色/浅色各一套（colorScheme 适配），浅色是淡彩光晕，深色是深蓝紫光晕。
struct GlassBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: baseColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            orb(color: .blue, size: 340, x: -120, y: -260)
            orb(color: .purple, size: 380, x: 140, y: -60)
            orb(color: .pink, size: 300, x: -140, y: 240)
            orb(color: .cyan, size: 260, x: 150, y: 380)
        }
        .ignoresSafeArea()
    }

    private var baseColors: [Color] {
        if colorScheme == .dark {
            return [
                Color(red: 0.05, green: 0.06, blue: 0.16),
                Color(red: 0.10, green: 0.07, blue: 0.24),
                Color(red: 0.16, green: 0.06, blue: 0.20)
            ]
        }
        return [
            Color(red: 0.86, green: 0.90, blue: 1.00),
            Color(red: 0.92, green: 0.87, blue: 1.00),
            Color(red: 1.00, green: 0.88, blue: 0.94)
        ]
    }

    private func orb(color: Color, size: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        Circle()
            .fill(color.opacity(colorScheme == .dark ? 0.50 : 0.38))
            .frame(width: size, height: size)
            .blur(radius: 70)
            .offset(x: x, y: y)
    }
}

/// 玻璃卡片：一个模块一个框，标题在框内顶部。
struct GlassCard<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            content
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(GlassTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: GlassTheme.cardRadius))
    }
}

/// 卡内输入框底：半透明填充 + 细边框（不是玻璃，避免玻璃叠玻璃）。
struct GlassFieldModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.65), lineWidth: 1)
            )
    }
}

extension View {
    func glassField() -> some View {
        modifier(GlassFieldModifier())
    }

    /// 页面骨架：固定光晕背景 + 内容滚动，导航栏透明让玻璃工具栏自己呈现。
    func glassPage() -> some View {
        ZStack {
            GlassBackground()
            self
        }
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// 卡内行分隔线，与玻璃协调的淡线。
struct GlassDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
    }
}
