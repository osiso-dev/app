import SwiftUI

// MARK: - 颜色

extension Color {
    static let bg = Color(red: 0.063, green: 0.075, blue: 0.102)
    static let panel = Color(red: 0.082, green: 0.094, blue: 0.129)
    static let card = Color(red: 0.090, green: 0.102, blue: 0.137)
    static let cardActive = Color(red: 0.118, green: 0.137, blue: 0.188)
    static let line = Color(red: 0.149, green: 0.169, blue: 0.220)
    static let accent = Color(red: 0.145, green: 0.388, blue: 0.922)
    static let accentSoft = Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.16)
    static let ink = Color(red: 0.953, green: 0.957, blue: 0.965)
    static let ink2 = Color(red: 0.612, green: 0.643, blue: 0.686)
    static let ink3 = Color(red: 0.420, green: 0.447, blue: 0.506)
    static let danger = Color(red: 0.973, green: 0.443, blue: 0.443)
    static let ok = Color(red: 0.235, green: 0.780, blue: 0.490)
    static let warn = Color(red: 0.950, green: 0.720, blue: 0.250)
}

// MARK: - 按钮样式

/// 主按钮 —— 蓝底白字。
struct PrimaryStyle: ButtonStyle {
    var enabled = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isEnabled && enabled ? Color.accent : Color.line)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

/// 次按钮 —— 深底描边。
struct SoftStyle: ButtonStyle {
    var tint: Color = .ink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.cardActive))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.line))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// 描边按钮 —— **危险的方向用它**。
///
/// 看得见,但不抢眼:破坏性的那一个不该是界面上最实的按钮。
struct OutlineStyle: ButtonStyle {
    var tint: Color = .ink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).stroke(tint.opacity(0.45)))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// 幽灵按钮 —— 只有字。
struct GhostStyle: ButtonStyle {
    var tint: Color = .ink2

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundColor(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: - 小组件

/// 页面标题区 —— 大标题 + 一句说明 + 右侧的操作。
///
/// **每一页都有它** —— 用户随时知道自己在看什么、在这一页能做什么。
struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    private let trailing: () -> Trailing

    init(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(Color.ink)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(Color.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// 一个标签。
struct Badge: View {
    let text: String
    var tint: Color = .ink3
    var filled = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(filled ? Color.bg : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(filled ? tint : tint.opacity(0.14))
            )
    }
}

/// 一块带边框的容器。
struct Panel<Content: View>: View {
    var padding: CGFloat = 14
    var fill: Color = Color.panel
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line))
    }
}

/// 标题 + 一行说明。
struct SectionHead: View {
    let title: String
    var hint: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.ink2)
            if let hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(.ink3)
            }
            Spacer(minLength: 0)
        }
    }
}

/// 一行「标题 —— 值」。
struct FieldRow: View {
    let key: String
    let value: String
    var mono = false
    var tint: Color = .ink
    var copyable = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(key)
                .font(.system(size: 11))
                .foregroundColor(.ink3)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: mono ? .monospaced : .default))
                .foregroundColor(tint)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if copyable {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundColor(.ink3)
                }
                .buttonStyle(GhostStyle())
            }
        }
    }
}

/// 进度条。
struct Bar: View {
    var fraction: Double
    var tint: Color = .accent
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(Color(red: 0.122, green: 0.141, blue: 0.188))
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(tint)
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: height)
    }
}

/// 空状态。
struct EmptyState: View {
    let icon: String
    let title: String
    var hint: String? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .foregroundColor(.ink3)
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.ink2)
            if let hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(.ink3)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

// MARK: - 写入的四个阶段

/// 刻录要走的四步 —— **让用户看得见现在到哪一步了**。
///
/// 这不是装饰:烧录是不可逆的操作,用户盯着一个不动的进度条会很慌。
/// 知道自己正卡在"卸载挂载点"还是"读回校验",完全不一样。
struct WritePhases: View {
    /// 已经走到第几步(0…4)。
    let current: Int
    /// 全部完成。
    let finished: Bool

    private static let titles = ["write.phase.unmount", "write.phase.write", "write.phase.sync", "write.phase.verify"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<4, id: \.self) { i in
                row(i)
                if i < 3 {
                    Rectangle()
                        .fill(i < current - 1 ? Color.ok.opacity(0.5) : Color.line)
                        .frame(width: 1, height: 10)
                        .padding(.leading, 7)
                }
            }
        }
    }

    private func row(_ i: Int) -> some View {
        let done = finished || i < current - 1
        let active = !finished && i == current - 1
        return HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(done ? Color.ok.opacity(0.22) : (active ? Color.accent : Color.line))
                    .frame(width: 15, height: 15)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(Color.ok)
                } else if active {
                    Circle().fill(Color.white).frame(width: 5, height: 5)
                }
            }
            .frame(width: 15, height: 15)

            Text(L.t(Self.titles[i]))
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundColor(done ? Color.ink2 : (active ? Color.ink : Color.ink3))

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}
