import Foundation
import Combine
import Observation
import SwiftUI

/// 当前界面语言。
///
/// 是个可观察对象 —— 根视图观察它,切换语言时整个界面重建一次。
/// 用不着给每个视图都挂一遍观察者。
@Observable
final class LangBox {
    static let shared = LangBox()

    var lang: String {
        didSet { UserDefaults.standard.set(lang, forKey: "osiso.lang") }
    }

    private init() {
        // 环境变量优先 —— 提权跑起来的 helper 用它跟上界面的语言。
        // (helper 跑在 root 环境下,读不到用户的 UserDefaults。)
        if let e = ProcessInfo.processInfo.environment["OSISO_LANG"], !e.isEmpty {
            lang = e
        } else {
            lang = UserDefaults.standard.string(forKey: "osiso.lang") ?? "zh"
        }
    }
}

/// 界面文案 —— 从 String Catalog 取。
///
/// **目录是文案的唯一来源**:`Sources/osiso/Resources/Localizable.xcstrings`。
/// 翻译直接改那个文件;在 Xcode 里改也行(改完自动回写)。
///
/// 取值用 `bundle.localizedString(forKey:)` 而不是 `NSLocalizedString` ——
/// 后者不认我们指定的语言,运行时切语言就切不动了。
enum L {

    /// 字符串所在的 bundle。
    ///
    /// SPM 把资源打成一个单独的 bundle(`Bundle.module`);Xcode 的 app target
    /// 直接把 `.lproj` 放进 app 里(主 bundle)。
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        return .module
        #else
        return .main
        #endif
    }

    /// 应用语言 → 目录里的 locale 标识。
    ///
    /// 注意是 `zh-Hans` 不是 `zh` —— 目录里的目录名就叫这个。
    private static var localeId: String {
        switch LangBox.shared.lang {
        case "en": return "en"
        case "ja": return "ja"
        default: return "zh-Hans"
        }
    }

    /// 当前语言对应的 bundle —— 运行时切语言靠它。
    ///
    /// **必须显式指定 lproj**:直接用 bundle 的话会跟着系统语言走,
    /// 于是中文界面在英文系统上就变成英文了。
    private static var langBundle: Bundle {
        if let path = bundle.path(forResource: localeId, ofType: "lproj"),
           let b = Bundle(path: path) {
            return b
        }
        return bundle
    }

    /// 当前界面语言。
    static var lang: String { LangBox.shared.lang }

    /// 目录里条目显示用的语言 —— 有 ja 就用 ja。
    static var catalogLang: String {
        switch LangBox.shared.lang {
        case "en": return "en"
        case "ja": return "ja"
        default: return "cn"
        }
    }

    /// 取一条文案。
    static func t(_ key: String) -> String {
        langBundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// 取一条带参数的文案。
    ///
    /// 目录里的格式串用 `%@`(String Catalog 的规矩)。参数按位置对应。
    ///
    /// **参数一律转成字符串再传** —— `%@` 要的是**对象指针**,
    /// 直接把 `Int` 当 CVarArg 传进去,Foundation 会拿那个整数当指针读,
    /// **段错误**。(这条是被 XCUITest 逮到的:崩在
    /// `L.t("det.sources.count", release.sources.count)`。)
    static func t(_ key: String, _ args: CVarArg...) -> String {
        let raw = langBundle.localizedString(forKey: key, value: key, table: nil)
        guard !args.isEmpty else { return raw }
        let boxed = args.map { String(describing: $0) }
        return String(format: raw, locale: Locale(identifier: localeId), arguments: boxed)
    }

    static let available: [(String, String)] = [("zh", "中文"), ("en", "English")]
}
