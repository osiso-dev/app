import SwiftUI

/// 刻录前的最后确认。
///
/// **为什么要有这一步**:刻录是不可逆的 —— 盘上的东西擦掉就没了。
/// 界面必须把"要擦的是哪一块盘"**原样摆出来**,
/// 让人有机会在按下按钮之前喊停。
///
/// **按 Etcher 的做法**:危险的方向要**弱化** ——
/// "取消"是显眼的那一个,"确认刻录"是描边弱化的那一个。
/// 人的直觉是点最显眼的按钮,所以显眼的那个应该是安全的那个。
///
/// **什么时候必须弹**:只要是破坏性写入,就弹。
/// 不看盘的大小,不看型号 —— 一次都不例外。
struct ConfirmBurnSheet: View {
    let device: Device
    let image: ChosenImage
    /// 盘大得不像 U 盘 —— 上面可能有数据,要多说一句。
    let large: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Color.line)
            details
            Divider().overlay(Color.line)
            footer
        }
        .frame(width: 480)
        .background(Color.bg)
        .environment(\.colorScheme, .dark)
    }

    // MARK: 头

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundColor(Color.warn)
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t("cf.title"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color.ink)
                Text(L.t("cf.subtitle"))
                    .font(.system(size: 12))
                    .foregroundColor(Color.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
    }

    // MARK: 详情

    private var details: some View {
        VStack(alignment: .leading, spacing: 9) {
            row(L.t("cf.target"), device.model, mono: false)
            row(L.t("cf.path"), device.path, mono: true)
            row(L.t("cf.capacity"), device.sizeText, mono: false)
            row(L.t("cf.image"), image.displayName, mono: false)
            row(L.t("cf.imageSize"), Fmt.size(image.size), mono: false)

            if large {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(Color.warn)
                    Text(L.t("cf.large", device.sizeText))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.warn.opacity(0.12)))
                .padding(.top, 3)
            }
        }
        .padding(18)
    }

    private func row(_ label: String, _ value: String, mono: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Color.ink3)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: mono ? .monospaced : .default))
                .foregroundColor(Color.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    // MARK: 底

    private var footer: some View {
        HStack(spacing: 10) {
            Text(L.t("cf.irreversible"))
                .font(.system(size: 11))
                .foregroundColor(Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            // 安全的那个按钮更实 —— 人的直觉是点最显眼的。
            Button(action: onCancel) {
                Text(L.t("cf.cancel"))
            }
            .buttonStyle(SoftStyle(tint: .ink))
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("cf.cancel")

            // 破坏性的那一个:描边的,轻的。
            // **不给回车键** —— 不可逆的操作不该一个回车就触发。
            Button(action: onConfirm) {
                Text(L.t("cf.confirm"))
            }
            .buttonStyle(OutlineStyle(tint: .danger))
            .accessibilityIdentifier("cf.confirm")
        }
        .padding(18)
    }
}
