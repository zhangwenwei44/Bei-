import SwiftUI
import UIKit
import CoreImage
import CryptoKit

// MARK: - 🔴 SF Symbol 安全工具（防止图标在某些系统上渲染成空白）

/// SF Symbol 在低版本 iOS 上不存在时，`Image(systemName:)` 会**静默渲染成空白**
/// （不报错、不崩溃，只是图标不见了）——用户看到的就是"图标没了，只剩一个空方块"。
///
/// 真实案例（2026-11-01，用户反馈）：
/// - 底栏「我的音乐」用 `play.square.stack.fill` → 用户的系统上渲染空白；
/// - 首页入口「排行榜」用 `trophy.fill` → 同样空白，只剩黄色底色方块。
///
/// 解决：运行时探测符号是否存在，不存在就退回到备选符号；
/// 再不行就用 App 自带的 PNG 资源（见 `AppIconImage`）。
enum SafeSymbol {
    /// 探测某个符号在当前系统上是否可用（带缓存，避免每帧都查）。
    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: Bool] = [:]
        func value(for key: String) -> Bool? {
            lock.lock(); defer { lock.unlock() }
            return map[key]
        }
        func set(_ value: Bool, for key: String) {
            lock.lock(); defer { lock.unlock() }
            map[key] = value
        }
    }

    /// 该符号在当前系统可用吗？
    static func isAvailable(_ name: String) -> Bool {
        if let cached = cache.value(for: name) { return cached }
        let ok = UIImage(systemName: name) != nil
        cache.set(ok, for: name)
        return ok
    }

    /// 从候选列表里挑第一个当前系统可用的符号名；全都不行就返回 nil（调用方自己画）。
    static func firstAvailable(_ candidates: [String]) -> String? {
        for name in candidates where isAvailable(name) { return name }
        return nil
    }
}

/// 安全的 SF Symbol 图标：符号不可用时自动换备选，再不行就显示一个兜底图形。
///
/// 用法：`SafeIcon(systemName: "trophy.fill", fallback: "star.fill")`
struct SafeIcon: View {
    let systemName: String
    var fallback: String?
    var font: Font?
    var foreground: Color?

    var body: some View {
        Group {
            if let resolved = SafeSymbol.firstAvailable([systemName, fallback].compactMap { $0 }) {
                Image(systemName: resolved)
                    .font(font ?? .system(size: 17, weight: .semibold))
                    .foregroundStyle(foreground ?? Color.primary)
            } else {
                // 全部不可用：画一个实心圆点，至少不是空白
                Circle()
                    .fill(foreground ?? Color.secondary)
                    .frame(width: 14, height: 14)
            }
        }
    }
}


/// 全局配色。以酷狗音乐的蓝为主色，浅色下蓝白相间。
///
/// 所有颜色都通过 `UIColor` 的 trait 闭包做成自适应的：
/// 之前这里是写死的 `Color.white` / 近黑底，所以整个 App 只能走深色。
/// 改成语义化的自适应色之后，210 处 `AppStyle.` 引用会自动跟着系统外观切换，
/// 不用逐个视图去改。
enum AppStyle {
    /// 按当前外观取值。用 UIColor 闭包而不是 `Color.primary`，
    /// 是因为需要在浅/深两套里精确指定品牌色而不是跟随系统默认。
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
    }

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1)
    }

    /// 酷狗品牌蓝 #2CA2F9
    static let accent = dynamic(light: hex(0x2CA2F9), dark: hex(0x3EA9FF))
    /// 强调色上的文字。蓝底上用白字，深色模式下也保持白字以保证对比度
    static let onAccent = Color.white

    /// 页面底色
    static let background = dynamic(light: hex(0xF6F7F9), dark: hex(0x0E0E11))
    /// 卡片底色
    static let surface = dynamic(light: hex(0xFFFFFF), dark: hex(0x1C1C1F))
    /// 卡片上的次级块（按钮底、分隔块）
    static let surfaceHigh = dynamic(light: hex(0xEDF0F4), dark: hex(0x2A2A2E))
    /// 卡片描边，浅色下没有阴影时靠它分隔层次
    static let stroke = dynamic(light: hex(0xE3E6EB), dark: hex(0x3A3A3F))

    static let like = dynamic(light: hex(0xFF4D67), dark: hex(0xFF5C73))
    static let gold = dynamic(light: hex(0xF5A623), dark: hex(0xFFC043))

    static let primaryText = dynamic(light: hex(0x14181F), dark: hex(0xFFFFFF))
    static let secondaryText = dynamic(light: hex(0x5B6472), dark: hex(0xFFFFFF).withAlphaComponent(0.62))
    static let tertiaryText = dynamic(light: hex(0x98A1AF), dark: hex(0xFFFFFF).withAlphaComponent(0.38))

    // MARK: 🔴 v2.9.6：酷狗风格页面背景（顶部蓝色渐变 → 底部白）

    /// 页面顶部渐变的最深色。
    /// 酷狗首页顶部是**淡蓝**（不是饱和品牌蓝）—— 状态栏是深色文字，
    /// 用饱和蓝会看不清，所以这里取一个很浅的天蓝。
    static let pageGradientTop = dynamic(light: hex(0xC2DEFF), dark: hex(0x18293C))
    /// 渐变中段（过渡色），避免蓝→白断层太生硬。
    static let pageGradientMid = dynamic(light: hex(0xE7F2FF), dark: hex(0x101923))
    /// 渐变淡出后的目标色 —— 与页面底色一致，接缝看不出来。
    static let pageGradientBottom = dynamic(light: hex(0xF6F7F9), dark: hex(0x0E0E11))

    // MARK: 导航栏外观（UIKit 侧）

    /// 导航栏底色（UIKit 侧的 UIColor 版本，和 `pageGradientTop` 同值）。
    /// 用于 `UINavigationBarAppearance`。
    ///
    /// 🔴 2026-11-15 第十八轮：「主页顶栏有时候整条变黑」的 UIKit 侧根治。
    ///    原来按传入的 `trait`（= UINavigationBar 自身的 trait）解析深浅，
    ///    但沉浸式页用 `toolbarColorScheme(.dark, for:.navigationBar)` 会把导航栏
    ///    的 overrideUserInterfaceStyle 切成 dark，pop 回主页时 UIKit 偶发不还原，
    ///    全局 appearance 代理于是解析出 #18293C（近黑），而 SwiftUI 页面内容仍是
    ///    浅色 → 真机截图「顶栏黑、下面淡蓝」。
    ///    现在改成按 **App 主题设置 + 屏幕的系统外观**决定，完全忽略导航栏自身
    ///    被逐页改写的 trait：无论沉浸式页怎么切，主页面导航栏都拿不到近黑色。
    private static let navigationBarBackgroundUIColor = UIColor { _ in
        AppStyle.isDarkTheme ? hex(0x18293C) : hex(0xC2DEFF)
    }

    /// 🔴 2026-11-15 第十八轮：App 是否深色 —— **只看设置与系统外观**，
    ///    绝不看任何视图 / 导航栏自身的 trait（那些会被沉浸式页逐页改写）。
    ///    UIKit 的 appearance 代理与 SwiftUI 的 tab 行背景都用它，保证同一帧同色。
    static var isDarkTheme: Bool {
        switch ThemeSettings.mode {
        case .dark: return true
        case .light: return false
        case .system: return UIScreen.main.traitCollection.userInterfaceStyle == .dark
        }
    }

    /// 主页面 tab 行的背景色：与 `navigationBarBackgroundUIColor` 严格同源。
    /// 🔴 仍用 dynamic UIColor（主题切换时 UIKit 会重解析），但**闭包忽略传入 trait**，
    ///    只读 `AppStyle.isDarkTheme` —— 沉浸式页逐页改写导航栏 trait 时不会把 tab 行染黑。
    static var pinnedTabBarColor: Color {
        Color(uiColor: UIColor { _ in
            AppStyle.isDarkTheme ? hex(0x18293C) : hex(0xC2DEFF)
        })
    }

    /// 二级页 / 弹窗的导航栏底色（白色系）。
    ///
    /// 全局 appearance 代理刷的是酷狗淡蓝 —— 主页的导航栏必须和顶部渐变带
    /// 同色才衔接得上，但二级页（第三方音源）和弹窗（当前播放列表）没有渐变带，
    /// 蓝顶栏很突兀（用户明确要求这两处改成白色）。
    ///
    /// 浅色模式用纯白，深色模式用页面底色（#0E0E11，和 `background` 同值）。
    static let plainNavigationBarBackgroundUIColor = UIColor { trait in
        trait.userInterfaceStyle == .dark ? hex(0x0E0E11) : hex(0xFFFFFF)
    }

    /// 生成一个「实底 + 去掉系统分隔线」的导航栏外观。
    ///
    /// `shadowColor = .clear` + `shadowImage = UIImage()` 是去黑线的关键
    /// （系统导航栏自带一条底部分隔线 Hairline）。
    static func makeNavigationBarAppearance(background: UIColor) -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = background
        appearance.shadowColor = .clear
        appearance.shadowImage = UIImage()
        return appearance
    }

    /// 🔴 v2.9.6(修正)：App 启动时装一次导航栏外观 ——
    /// 背景**实色 `pageGradientTop`**（淡蓝），并把系统自带的底部分隔线（黑线）
    /// 通过 `shadowColor = .clear` 去掉。
    ///
    /// 为什么用实色而不是透明（run 537 翻车记录）：透明导航栏虽能让页面渐变透上来
    /// 颜色连成一片，但**上滑时内容会从顶栏底下穿过去** —— 设置页列表文字和标题重叠、
    /// 主页封面顶到状态栏底下。实色栏把上滑内容挡在下面。
    ///
    /// 颜色为什么不会和渐变"两种颜色"：页面渐变带（`KugouTopFade`）顶部 ~50% 高度
    /// 是**纯 pageGradientTop 色块**，和这个实色栏完全同值，从色块下沿才开始淡出 ——
    /// 无缝衔接、也看不见黑线。
    ///
    /// ⚠️ 必须在 `App.init()` 里调用（appearance 代理只对之后创建的导航栏生效）。
    /// ⚠️ 不能用 `toolbarBackground(.hidden)` 去黑线 —— 那会丢安全区（run 535 翻车）。
    static func installNavigationBarAppearance() {
        let appearance = makeNavigationBarAppearance(background: navigationBarBackgroundUIColor)
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
    }

    // MARK: 🔴 v2.9.32：底部导航栏外观（严格对齐酷狗 UI 规范 · 浅色模式）

    /// 选中态：图标 + 文字 酷狗蓝 #1E88F5（深浅同色）。
    static let tabBarSelected = Color(uiColor: hex(0x1E88F5))
    /// 未选中态：图标 + 文字 浅灰 #8892A0（深浅同色）。
    static let tabBarUnselected = Color(uiColor: hex(0x8892A0))

    /// 安装底部 TabBar 外观 —— 取代系统默认的半透明模糊栏。
    ///
    /// 规范要点（酷狗 UI 规范 · 浅色模式）：
    /// 1. 底色：纯白（深色模式跟随页面底色，不刺眼）
    /// 2. 顶部：一条 #EEEEEE 极淡发丝分割线（没有厚重阴影 / 模糊）
    /// 3. 选中：图标 + 文字 #1E88F5（酷狗蓝）
    /// 4. 未选中：图标 + 文字 #8892A0
    /// 5. 布局：图标在上、文字在下，文字 12px
    ///
    /// ⚠️ 必须在 `App.init()` 里调用（appearance 代理只对之后创建的 TabBar 生效）。
    static func installTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()

        // 底色：浅色纯白；深色跟随页面底色（#12141C，与规范深色页底同值）
        appearance.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark ? hex(0x12141C) : hex(0xFFFFFF)
        }

        // 🔴 2026-11-17：原来这里用 `hairlineImage(color: sep)` 画发丝线，
        //    但 UIImage 不随 trait 重解析：即使 sep 是动态 UIColor，生成图片时
        //    用的是浅色 trait，深色模式下就变成一条醒目的白线（用户截图实测）。
        //    底线交给底色对比即可，直接清空样式；同时兼容 iOS 15 的 legacy 路径。
        appearance.shadowImage = UIImage()
        appearance.shadowColor = .clear
        UITabBar.appearance().shadowImage = UIImage()

        let normalAttr: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor { _ in hex(0x8892A0) },
            .font: UIFont.systemFont(ofSize: 12, weight: .regular)
        ]
        let selectedAttr: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor { _ in hex(0x1E88F5) },
            .font: UIFont.systemFont(ofSize: 12, weight: .medium)
        ]

        // 图标在上、文字在下的标准堆叠布局
        let stacked = appearance.stackedLayoutAppearance
        stacked.normal.iconColor = UIColor { _ in hex(0x8892A0) }
        stacked.normal.titleTextAttributes = normalAttr
        stacked.selected.iconColor = UIColor { _ in hex(0x1E88F5) }
        stacked.selected.titleTextAttributes = selectedAttr

        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    /// 生成 1 物理像素高的纯色发丝线图片（用作 TabBar 顶部分割线）。
    private static func hairlineImage(color: UIColor) -> UIImage {
        let scale = UIScreen.main.scale
        let h = 1.0 / scale
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = scale
        return UIGraphicsImageRenderer(size: CGSize(width: 1, height: h), format: fmt).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: CGSize(width: 1, height: h)))
        }
    }
}

/// 🔴 v2.9.6：酷狗风格的顶部淡蓝 → 白色渐变带。
///
/// 酷狗首页顶部是**淡蓝 → 白色**的渐变：状态栏、顶部导航栏、搜索框那一带
/// 是淡蓝，往下渐渐淡成白色正文区。
///
/// 画在**滚动内容的底层**（`background(alignment: .top)`）：
/// - 画在底层 → 白卡片、白文字都保持原样，只有卡片之间的空隙透出淡蓝；
/// - 画在顶层 → 整片内容都被染蓝，文字和卡片全糊掉。
///
/// 而且因为它是内容的一部分，往上滑就会跟着滚走。
/// ⚠️ 这正是 v2.9.6 被用户吐槽"上滑蓝色渐变会消失"的原因。
/// 现在**页面主背景统一改用 `kugouPinnedTopFade`**（渐变挂在滚动容器背景上、钉在顶部不消失）；
/// 这里保留 `KugouTopFade` 仅作底层积木，别再直接挂到滚动内容上了。
struct KugouTopFade: View {
    /// 渐变带高度（`fill` 模式忽略此值）
    var height: CGFloat = 200
    /// true = 铺满所在容器的整个高度（用于固定顶栏那种"高度不定"的场景）
    var fill: Bool = false

    private var gradient: LinearGradient {
        // 🔴 v2.9.6(修正)：**顶部一半是纯色块**，下半段才开始淡出。
        // 原因：导航栏和主页 tab 行必须刷**实色**（挡住上滑时从顶栏底下穿过的内容），
        // 实色栏是 pageGradientTop；如果渐变从屏幕顶端立刻开始淡，
        // 实色栏和身后的渐变就会是两种颜色（run 537 实测翻车）。
        // 现在渐变带顶部 ~50% 高度保持纯 pageGradientTop（正好覆盖状态栏+导航栏+tab 行
        // 约 130~150pt 的区域），从那里开始才淡向 mid/bottom —— 实色栏与色块同色，无缝衔接。
        // （用 Gradient(stops:) 而不是 locations 参数版初始化器：那是 iOS 16+ API，
        //   部署目标是 iOS 15。）
        LinearGradient(
            gradient: Gradient(stops: [
                .init(color: AppStyle.pageGradientTop, location: 0),
                .init(color: AppStyle.pageGradientTop, location: 0.5),
                .init(color: AppStyle.pageGradientMid, location: 0.78),
                .init(color: AppStyle.pageGradientBottom, location: 1),
            ]),
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        if fill {
            gradient.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            gradient.frame(height: height).frame(maxWidth: .infinity)
        }
    }
}

extension View {
    /// 🔴 v2.9.6：在**滚动内容底层**铺一条酷狗风格的淡蓝渐变带。
    ///
    /// 挂在滚动内容容器（LazyVStack / VStack）上，渐变会跟着内容一起滚走。
    func kugouTopFade(height: CGFloat = 200) -> some View {
        background(alignment: .top) {
            KugouTopFade(height: height)
        }
    }

    /// 🔴 v2.9.6：淡蓝渐变**铺满**当前容器（用于高度不定的固定顶栏）。
    ///
    /// 固定顶栏（比如「我的音乐」的账号卡片 + 板块滑块）高度随内容变，
    /// 用固定高度的渐变带会溢出到下面的列表上，所以这里改成铺满自身高度。
    func kugouTopFadeFill() -> some View {
        background {
            KugouTopFade(fill: true)
        }
    }

    /// 🔴 v2.9.6(修正)：把淡蓝渐变**固定在页面顶部**，上滑不消失。
    ///
    /// 之前的 `kugouTopFade` 把渐变挂在「滚动内容的底层」，内容一上滑渐变就跟着滚走
    ///（用户反馈"上滑蓝色渐变会消失"）。这个版本把渐变挂到**滚动容器
    /// （ScrollView / List / 页面根 VStack）自身的背景**上 —— 背景相对可视区域是固定的，
    /// 所以渐变钉在顶部、上滑不消失。
    ///
    /// 顶部一段 `height` 高的淡蓝→白色渐变带，下面整页铺 `pageGradientBottom`（=页面底色）
    /// 一直到屏幕底；渐变带末端色与页面底色相同，所以上蓝下白无缝衔接、不会露缝。
    /// 渐变带用 `ignoresSafeArea(edges: .top)` **从屏幕最顶端铺下来**（盖住状态栏/导航栏区域），
    /// 导航栏（appearance 实色）和主页 tab 行（实色背景）与渐变带顶部的**同色纯色块**衔接 ——
    /// 颜色连成一片、没有分隔线黑边，上滑内容也被实色顶栏挡住不会穿帮。
    /// 注意：`.ignoresSafeArea` 只加在 `background` 里的背景层上，
    /// **绝不能**加在整个视图上（会把内容顶到状态栏下面）。
    func kugouPinnedTopFade(height: CGFloat = 300) -> some View {
        background {
            // 整页底色先铺满（保证渐变带下方绝不会露出别的白，和页面底色完全一致），
            // 再把淡蓝→白色渐变带钉在顶部。渐变带末端色 = pageGradientBottom = 页面底色，
            // 所以顶部蓝和底部白无缝衔接，不会出现"上下颜色不一致"的接缝。
            AppStyle.pageGradientBottom
                .overlay(alignment: .top) {
                    KugouTopFade(height: height)
                }
                .ignoresSafeArea(edges: .top)
        }
    }

    /// 🔴 2026-11-15 第十九轮：**不要给主页面加任何逐页导航栏修饰符**。
    ///
    /// 第十八轮曾在这里挂 `MainPageToolbarScheme`（`.toolbarColorScheme(_:for:)`）
    /// 想覆盖沉浸式页残留的 dark，结果真机翻车：SwiftUI 一旦接管本页导航栏外观，
    /// 就会把 `installNavigationBarAppearance()` 装的**实色 appearance 代理**换掉，
    /// 导航栏退回系统半透明材质 —— 状态栏那截变灰、上滑内容文字透过顶栏显示
    /// （用户截图 IMG_2598）。这与 `toolbarBackground` 是同一类坑。
    ///
    /// 「顶栏变黑」的正解只在 UIKit 侧：`navigationBarBackgroundUIColor` 不再按
    /// 导航栏自身 trait 解析深浅，改读 `AppStyle.isDarkTheme`（App 主题 + 系统外观）；
    /// tab 行用同源的 `pinnedTabBarColor`。两者都不看会被逐页改写的 trait，
    /// 所以 pop 回来不会残留 dark，也不需要 SwiftUI 再声明一次。
    ///
    /// ⚠️ 踩坑记录（都实测过，别再走回头路）：
    /// - `toolbarBackground(.visible, 颜色)`：系统分隔线（黑线）会跟着出现；
    /// - `toolbarBackground(.hidden)`：导航栏丢安全区，内容顶到状态栏；
    /// - `.toolbarColorScheme(_:for:)`：顶栏变回半透明，内容穿透；
    /// - appearance 代理 + `shadowColor = .clear`：布局正常 + 没有黑线，两全其美。
    ///
    /// 各页面保留这个调用只是为了语义清晰（标记"这页导航栏要酷狗淡蓝"），
    /// 实际着色由全局 appearance 完成。
    func kugouNavigationBarTint() -> some View {
        self
    }

    /// 🔴 v2.9.6(修正)：把**当前这一页**的导航栏刷成指定底色（二级页/弹窗用白色）。
    ///
    /// ## 为什么需要它
    /// 全局 appearance 代理（`installNavigationBarAppearance()`）把所有导航栏都刷成
    /// 酷狗淡蓝 `#C2DEFF` —— 主页那四个页面要靠它和顶部渐变带无缝衔接，所以是**全局**的。
    /// 但二级页（第三方音源）和弹窗（当前播放列表）本身没有渐变带，
    /// 顶上那条淡蓝很突兀（用户明确要求这两处改成白色）。
    ///
    /// ## 为什么用 UIKit 的 `navigationItem` 而不是 SwiftUI 的 `toolbarBackground`
    /// - `toolbarBackground(.hidden)` 会**丢掉导航栏安全区** → 内容顶到状态栏（run 535 翻车）；
    /// - `toolbarBackground(.visible, 色)` 虽然布局正常，但 SwiftUI 会用它自己生成的
    ///   外观覆盖 appearance 代理，系统自带分隔线（黑线）会回来（run 534 翻车）。
    ///
    /// `UINavigationItem` 的 appearance 是**逐 item** 的（iOS 13+）：
    /// 它只作用于当前显示的那个 navigation item，不影响全局代理，
    /// 也不影响同一导航栈里的其它页面 —— 正是"只改这一页"需要的语义。
    ///
    /// ⚠️ `navigationItem.standardAppearance` 等属性 iOS 13+ 可用，部署目标 15.0 没问题。
    ///
    /// - Parameter transparent: true = 完全透明（无背景无毛玻璃，`configureWithTransparentBackground`）；
    ///   false = 不透明实底。歌手页用它做「未收起 = 透明 / 收起后 = 白底」的动态切换 ——
    ///   @State 变化会触发 updateUIViewController 重新刷外观。
    func kugouNavigationBarBackground(_ color: UIColor = AppStyle.plainNavigationBarBackgroundUIColor,
                                     transparent: Bool = false,
                                     titleColor: UIColor? = nil) -> some View {
        background(NavigationBarItemAppearance(color: color, transparent: transparent, titleColor: titleColor))
    }

    /// 🔴 v2.9.7：把当前页的导航栏变成**完全透明**。
    ///
    /// 用于「歌手主页」这类想让页面大图顶到状态栏（通知栏）区域的页面：
    /// 配合页面自己把内容 `ignoresSafeArea(edges: .top)` 顶上去，
    /// 图片就能铺到屏幕最上端，导航栏的返回键浮在图片上。
    ///
    /// ⚠️ 只对**当前这一页**生效（走 navigationItem 逐项外观），
    /// 同一导航栈里的其它页面不受影响。
    func kugouTransparentNavigationBar() -> some View {
        background(NavigationBarItemAppearance(color: .clear, transparent: true))
    }
}

/// 🔴 v2.9.6(修正)：通过 `UINavigationItem` 给**当前页**的导航栏单独刷底色。
///
/// 用 `UIViewControllerRepresentable` 找到本页所属的导航控制器，
/// 给它**当前显示的那一项**（= 本页的 `UIHostingController`）的 `navigationItem` 设 appearance。
/// navigationItem 的 appearance 优先级高于导航栏本身、也高于全局 appearance 代理，
/// 所以**只影响这一页** —— 同一个导航栈里的其它页面（以及主页那四个）照旧是淡蓝。
struct NavigationBarItemAppearance: UIViewControllerRepresentable {
    let color: UIColor
    /// 🔴 v2.9.7：透明模式 —— 导航栏完全透明，让页面内容（歌手大图）透到状态栏区域。
    /// 这时必须配合页面自己把内容 `ignoresSafeArea(.top)` 顶上去。
    var transparent: Bool = false
    /// 🔴 v2.9.27：可选的标题颜色（如深色页的金色标题）。nil = 沿用全局外观的标题色。
    var titleColor: UIColor? = nil

    func makeUIViewController(context: Context) -> Controller {
        Controller(color: color, transparent: transparent, titleColor: titleColor)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.color = color
        controller.transparent = transparent
        controller.titleColor = titleColor
        controller.applyIfPossible()
    }

    final class Controller: UIViewController {
        var color: UIColor
        var transparent: Bool
        var titleColor: UIColor?

        /// 上次刷上去的样式标识 + 累计刷新次数。
        ///
        /// 🔴 v2.9.21（关键修复）：SwiftUI 每次 updateUIViewController 都会调 applyIfPossible，
        /// 而之前每次都**新建一份 UINavigationBarAppearance 赋值 + setNeedsLayout()**：
        /// UIKit 重排导航栏 → 导航栏高度/安全区变化 → SwiftUI 重新渲染这一页
        /// → 又调 updateUIViewController → 又重排 …… 形成**无限布局循环**，
        /// 主线程 100% 占满、UI 完全无响应（App 进程还活着、后台线程照跑照写日志），
        /// 表现就是「点进第三方音源页就彻底卡死、只能杀进程重进」。
        /// 现在改成「变了才刷」，把这个循环直接掐断；页面重新出现时用 force 补刷一次。
        private var appliedToken: String?
        private var applyCount = 0

        init(color: UIColor, transparent: Bool, titleColor: UIColor? = nil) {
            self.color = color
            self.transparent = transparent
            self.titleColor = titleColor
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            // 只是个"看不见的锚点"：不占布局、不参与绘制、不吃触摸
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            applyIfPossible()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // SwiftUI 可能在 navigationItem 上重设 title / 按钮，
            // 每次将要显示时再刷一遍，保证底色不会被覆盖掉。
            applyIfPossible(force: true)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyIfPossible(force: true)
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            // push 动画中，viewWillAppear 时新页面可能还没进栈
            // （topViewController 还是上一页），那时会跳过。
            // 进栈完成后这里再补一次，保证白色一定刷上。
            DispatchQueue.main.async { [weak self] in
                self?.applyIfPossible(force: true)
            }
        }

        /// 找出本页所属的导航控制器。
        ///
        /// 沿父链往上找：SwiftUI 的 `NavigationStack` 底层就是一个 `UINavigationController`，
        /// 它是各页面 `UIHostingController` 的父级 —— 所以一定能走到。
        ///
        /// ⚠️ 弹窗（当前播放列表）自带一个独立的导航控制器（它的 CompatNavigationStack），
        /// 离本页最近；设置页的二级页（第三方音源）则在设置那个 tab 的导航栈里。
        /// 两种都要保证拿到的是**本页那个**栈，不能误伤根导航栈。
        private func resolveNavigationController() -> UINavigationController? {
            var candidate: UIViewController? = parent
            while let current = candidate {
                if let nav = current as? UINavigationController { return nav }
                if let nav = current.navigationController,
                   nav.viewControllers.contains(where: { $0 === current }) {
                    return nav
                }
                candidate = current.parent
            }
            return nil
        }

        /// 找出"本页"在导航栈里对应的那一个 view controller。
        ///
        /// SwiftUI 每个被 push 的页面都各自有一个 `UIHostingController`，
        /// 它就是导航栈 `viewControllers` 里的一个 item —— UIKit 显示导航栏时
        /// 读的就是它的 `navigationItem`。
        ///
        /// ⚠️ 找不到就返回 nil（**不兜底到 topViewController**）：
        /// push 动画刚开始的那一瞬间，新页面可能还没进栈，
        /// 这时候 topViewController 还是**上一页**（设置页）——
        /// 要是把白色刷到设置页的 navigationItem 上，
        /// 返回设置页时顶栏就变白了（run 536/537 的"两种颜色"就是这么来的）。
        private func resolveItemViewController(in nav: UINavigationController) -> UIViewController? {
            var candidate: UIViewController? = parent
            while let current = candidate {
                if nav.viewControllers.contains(where: { $0 === current }) { return current }
                candidate = current.parent
            }
            return nil
        }

        func applyIfPossible(force: Bool = false) {
            MainThreadTrace.set("刷导航栏外观")
            guard let nav = resolveNavigationController() else { return }
            guard let host = resolveItemViewController(in: nav) else { return }
            // 🔴 v3.0.12：去掉「必须是栈顶才刷」的门槛 —— 那是页面切换闪一下的根因。
            // resolveItemViewController 是按父子链身份找的**本页自己的** item，
            // 绝不会写到兄弟页面（run 536/537 防的是「兜底到 topViewController」，这里没有兜底）。
            // per-item appearance 只作用于本页：转场第一帧前就刷好，UIKit 会在
            // push/pop 滑动期间对两页外观做平滑交叉过渡；以前等转场结束才补刷，
            // 顶栏颜色在动画结束瞬间从淡蓝跳变成白色/透明，就是用户看到的「闪一下」。

            // 「变了才刷」：样式没变就直接跳过，避免 UIKit 重排 → SwiftUI 重渲染
            // → 再进 updateUIViewController 的无限循环（见 appliedToken 的说明）。
            let token = "\(transparent)|\(color.description)|\(titleColor?.description ?? "-")"
            if !force, appliedToken == token, host.navigationItem.standardAppearance != nil {
                return
            }
            appliedToken = token
            applyCount += 1
            if applyCount % 200 == 0 {
                Log.warn("导航栏", "导航栏外观已重刷 \(applyCount) 次（疑似布局循环）")
            }

            let appearance: UINavigationBarAppearance
            if transparent {
                // 🔴 v2.9.7：透明模式 —— 导航栏不画任何背景，
                // 页面内容（歌手大图）直接透到状态栏那一块。
                appearance = UINavigationBarAppearance()
                appearance.configureWithTransparentBackground()
                appearance.backgroundColor = .clear
                appearance.backgroundEffect = nil
                appearance.shadowColor = .clear
                appearance.shadowImage = UIImage()
            } else {
                appearance = AppStyle.makeNavigationBarAppearance(background: color)
            }

            // 🔴 v2.9.27：可选标题颜色（深色页用金色标题）。
            if let tc = titleColor {
                let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: tc]
                appearance.titleTextAttributes = attrs
                appearance.largeTitleTextAttributes = attrs
            }

            // ① per-item：这才是"只改这一页"的正解。
            //    navigationItem 的 appearance 优先级高于导航栏本身、也高于全局代理，
            //    所以同一导航栈里的兄弟页面（设置页）照旧是淡蓝。
            // 🔴 v3.0.12：无动画写入。转场中/转场后补刷时，外观赋值默认带隐式动画，
            //    会再叠一层闪烁；performWithoutAnimation 保证颜色一次到位。
            UIView.performWithoutAnimation {
                host.navigationItem.standardAppearance = appearance
                host.navigationItem.scrollEdgeAppearance = appearance
                host.navigationItem.compactAppearance = appearance
            }

            // ② 兜底：只有当这个导航栈**就这一页**时（独立弹窗自带栈的情况，
            //    比如「当前播放」队列 sheet），整条栈都属于这一页，
            //    直接改导航栏本体最稳，不会波及其它任何页面。
            //    ⚠️ 栈里还有别的页面时绝不能走这条 —— 导航栏是整条栈共用的，
            //    显式赋值后就固定了、不再回落到 appearance 代理，
            //    会把设置页的淡蓝顶栏永久刷成白色。
            if nav.viewControllers.count <= 1 {
                nav.navigationBar.standardAppearance = appearance
                nav.navigationBar.scrollEdgeAppearance = appearance
                nav.navigationBar.compactAppearance = appearance
            }

            // 让 UIKit 立刻按新外观重排一次导航栏（同样不走隐式动画）
            UIView.performWithoutAnimation {
                nav.navigationBar.setNeedsLayout()
                nav.navigationBar.layoutIfNeeded()
            }
            MainThreadTrace.set("导航栏外观已刷")
        }
    }
}

/// 主题模式。
enum ThemeMode: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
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

/// 全局主题偏好的存取。改动后所有界面自动跟随。
enum ThemeSettings {
    private static let key = "aurora.themeMode"

    static var mode: ThemeMode {
        get {
            let raw = UserDefaults.standard.string(forKey: key)
            return raw.flatMap { ThemeMode(rawValue: $0) } ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
        }
    }
}

// MARK: - 封面

/// 🔴 v3.1.5：封面占位上的「流光」——一条半透明白光带从左扫到右，1.6 秒一轮。
/// 只在图片还没到位时存在；用 SwiftUI 动画驱动 offset，不触发 body 重算，
/// 与 `SkeletonShimmer` 同一套思路（那条光带被父视图的圆角裁掉，不会溢出）。
private struct CoverPlaceholderShimmer: View {
    @State private var sweeping = false

    var body: some View {
        GeometryReader { geo in
            let band = max(geo.size.width * 0.55, 40)
            LinearGradient(colors: [Color.white.opacity(0),
                                    Color.white.opacity(0.55),
                                    Color.white.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: band, height: geo.size.height)
                .offset(x: sweeping ? geo.size.width : -band)
                .animation(.linear(duration: 1.6).repeatForever(autoreverses: false),
                           value: sweeping)
        }
        .onAppear { sweeping = true }
        .allowsHitTesting(false)
    }
}

/// 带渐变兜底的封面图。
///
/// `fallbackKeys` 是回退实体的 id（`pl:123` / `ar:456` / `al:789`），
/// 详情页加载完后 CoverResolver 里登记了图，这里就会自动顶上。
struct CoverImage: View {
    let url: URL?
    var fallbackKeys: [String] = []
    var seed: String = "-"
    var size: CGFloat = 48
    var corner: CGFloat = 8
    /// 非正方形显示区域：传了就铺满，默认回退到 size×size
    var displayWidth: CGFloat? = nil
    var displayHeight: CGFloat? = nil
    /// 🔴 填充方式：.fill=默认铺满裁切（封面/头像）；.fit=完整显示不裁切（歌手大图不想被裁掉头部）。
    /// 仅歌手主页大图用 .fit。
    var contentMode: ContentMode = .fill
    /// 图片在显示框内的对齐方式（默认居中）。歌手大图用 .top 让头部顶到导航栏、
    /// 既铺满整框不露白边，又避免被裁掉头部（之前居中填充裁掉了头）。
    var imageAlignment: Alignment = .center
    /// 🔴 .fill 模式的兜底底色（图未加载时显示）。默认浅灰渐变；
    /// 歌手大图传入深色，避免透明导航栏区域在图加载前闪现白块。
    var fallbackColor: Color? = nil
    /// 🔴 大图（沉浸式歌单头图等）专用：跳过共享小图缓存、按大尺寸解码。
    /// 默认 false，列表 / 头像等所有既有调用点行为完全不变。
    var hiRes: Bool = false
    /// 🔴 只开启「首帧用缓存图顶上」，不改变下载链路（歌手页大图用，
    /// 它本来走共享缓存，只是 URL 升过尺寸、缓存里躺的是小尺寸版本）。
    var prefillCached: Bool = false
    /// 🔴 2026-11-25：图片到位（含缓存首帧）回调，供沉浸式大图判断顶部亮度切顶栏字色。
    /// 默认 nil，所有既有调用点行为完全不变。
    var onImageReady: ((UIImage) -> Void)? = nil
    /// 🔴 v3.0.45：换歌/换 URL 时即使新图未命中缓存也保留上一张，避免中间闪一下白底。
    /// 仅榜单大卡等「同一位置换歌」处开启；默认 false，列表/头像行为不变。
    var retainPreviousOnUpdate: Bool = false
    /// 🔴 v3.2.1：暂时还拿不到任何地址（首曲还在解析）时，不要急着上「蓝色唱片」兜底图。
    ///    否则列表行会先闪一张蓝色音符图，等真封面到了再换掉。默认 false，其它调用点不变。
    var suppressOfflineFallback: Bool = false
    /// 🔴 v3.2.4：调用方手里已经有一张现成的图（歌单自定义封面）时直接画它，
    ///    不再走 URL / 缓存 / 联网反查。默认 nil，所有既有调用点行为完全不变。
    var overrideImage: UIImage? = nil

    @State private var image: UIImage?
    @State private var resolved: URL?

    private var effectiveURL: URL? {
        url ?? resolved ?? CoverResolver.shared.firstAvailable(fallbackKeys)
    }

    /// 首选地址（原 URL / resolve 回填 / 登记表命中），不做尺寸变体展开。
    private func baseCandidates() -> [URL] {
        var base: [URL] = []
        if let url { base.append(url) }
        if let resolved { base.append(resolved) }
        if let viaKey = CoverResolver.shared.firstAvailable(fallbackKeys) { base.append(viaKey) }
        return base
    }

    /// 尺寸目录段变体（/100/ ↔ /300/ 等）。只在首选地址都没命中缓存时才展开，
    /// 避免每个可见行 body 都做十几轮字符串替换（大歌单滑动主线程开销之一）。
    private func variantCandidates() -> [URL] {
        let sizes = ["/90/", "/100/", "/120/", "/150/", "/200/", "/240/",
                     "/300/", "/400/", "/480/", "/500/", "/800/", "/1200/"]
        var variants: [URL] = []
        for u in baseCandidates() {
            let raw = u.absoluteString
            for token in sizes where raw.contains(token) {
                for alt in sizes where alt != token {
                    if let v = URL(string: raw.replacingOccurrences(of: token, with: alt)) {
                        variants.append(v)
                    }
                }
                break
            }
        }
        return variants
    }

    private static func cacheHit(_ url: URL, maxPixelSize: CGFloat) -> UIImage? {
        if let hit = CoverLoader.cachedHiRes(url, maxPixelSize: maxPixelSize) { return hit }
        return CoverCache.shared.image(for: url)
    }

    /// 🔴 2026-11-29：所有封面都先查共享内存/磁盘缓存同步顶上，避免每次切回推荐页
    ///    `.task` 重启把 @State 清空、先过一帧占位再等异步加载造成的「闪一下」。
    /// 🔴 v3.0.28：先查首选地址，未命中再展开尺寸变体；命中首选就不做变体字符串替换。
    private var cachedCover: UIImage? {
        let maxPixel = min(size * 3, 1200)
        for u in baseCandidates() {
            if let hit = Self.cacheHit(u, maxPixelSize: maxPixel) { return hit }
        }
        for u in variantCandidates() {
            if let hit = Self.cacheHit(u, maxPixelSize: maxPixel) { return hit }
        }
        return nil
    }

    /// 真正绘制的图：调用方给了封面覆盖图就先用它，否则异步请求完成前先用共享缓存里已有的同图顶上。
    private var displayImage: UIImage? {
        overrideImage ?? image ?? cachedCover
    }

    /// 🔴 2026-11-25：每次真正显示的图变化时通知（含缓存首帧 / 高清替换），
    /// 主线程回调；未传回调时零开销。
    private func notifyImageReady(_ img: UIImage?) {
        guard let img, let onImageReady else { return }
        onImageReady(img)
    }

    /// 🔴 2026-11-25(二)：显示图的身份标识。UIImage 不 Equatable，用 ObjectIdentifier。
    /// 亮度检测必须以「屏幕上真正显示的图」为准 —— 之前只挂在下载回调上，
    /// 白色封面从列表缓存直接顶上（浮层 rootView 替换）时下载回调不触发 → 顶栏不切黑。
    private var displayImageID: ObjectIdentifier? {
        displayImage.map { ObjectIdentifier($0) }
    }

    private var w: CGFloat { displayWidth ?? size }
    private var h: CGFloat { displayHeight ?? size }

    var body: some View {
        ZStack {
            // 兜底背景：.fit 模式（歌手大图）透明，让外层深色背板透出来，避免 letterbox 出现刺眼白块；
            // .fill 模式默认浅灰渐变，传入 fallbackColor 时改用该色（歌手大图传深色，图未加载也不露白）。
            if contentMode == .fit {
                Color.clear
            } else if let fc = fallbackColor {
                fc
            } else {
                // 🔴 v3.1.5：改回白色底 + 一条从左扫到右的流光（用户不喜欢蓝灰底淡蓝音符）。
                //    流光只在「图还没到位」时存在，图一到就被盖住。
                ZStack {
                    LinearGradient(colors: [Color(white: 0.97), Color(white: 0.93)],
                                   startPoint: .topLeading,
                                   endPoint: .bottomTrailing)
                    CoverPlaceholderShimmer()
                }
            }
            // 🔴 大图先显示已有缓存图，避免进页面先过一帧「黑色图片」。
            if let shown = displayImage {
                if contentMode == .fit {
                    Image(uiImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: w, height: h, alignment: imageAlignment)
                        .clipped()
                } else {
                    // 🔴 铺满 + 指定对齐：手动算缩放与偏移（见 CoverFillLayer 注释）。
                    CoverFillLayer(image: shown, width: w, height: h, alignment: imageAlignment)
                }
            } else if fallbackColor == nil {
                // 沉浸式大图（传了深色 fallbackColor）没有缓存图时只显示纯色底，
                // 不再叠一个巨大的白色音符 —— 那个组合就是用户说的「黑色图片」。
                Image(systemName: "music.note")
                    .font(.system(size: min(w, h) * 0.32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: w, height: h)
            }
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        // 🔴 2026-11-25(二)：以「真正显示的图」为准回报亮度 —— 覆盖缓存首帧、
        //    浮层 rootView 替换但 URL 未变、下载回调不触发等所有路径。
        //    onChange/onAppear 都在主线程；未传 onImageReady 时 notify 立即返回。
        .onAppear { notifyImageReady(displayImage) }
        .onChange(of: displayImageID) { _ in notifyImageReady(displayImage) }
        // 🔴 2026-11-22：换歌/换 URL（taskKey 变化）时先清空上一首的图，
        //    避免新歌联网失败时 installFallbackIfNeeded() 因 image != nil 跳过
        //    → 迷你条继续显示上一首封面。清空与加载绑在同一 task，顺序可靠。
        .task(id: taskKey) {
            // 🔴 v3.2.4：已有调用方指定的覆盖图（歌单自定义封面）时不做任何加载。
            if overrideImage != nil { return }
            // 🔴 v3.0.68：换图时先清掉上一张 resolve 回来的地址。
            //    否则 baseCandidates() 会把旧地址也算进来，命中旧图缓存 → cachedCover 非空
            //    → image 不清空 → 新专辑/新歌先照旧图，看起来就是「换了还在显示上一张」。
            if let u = url, resolved != u { resolved = nil }
            // 有缓存图就保留，不先清空占位；无缓存才清掉上一首，避免切页闪一下。
            // 🔴 v3.0.45：retainPreviousOnUpdate=true 时（榜单大卡换歌）即便无缓存也保留旧图，
            //    直到新图异步到位再换，杜绝切歌瞬间闪白底。
            if cachedCover == nil && !retainPreviousOnUpdate { image = nil }
            if let cached = cachedCover { notifyImageReady(cached) }
            await load()
        }
    }

    private var taskKey: String {
        // 只能用外部输入做 key。绝不能依赖 resolve 后回填到登记表的地址：
        // 榜单一次批量补封面会持续改登记表，导致所有行 key 集体变化、
        // 正在进行的请求被集体取消再重发，形成满屏「已取消」的请求风暴。
        // 🔴 v3.2.4：覆盖图的有无也算进 key —— 用户「恢复默认封面」后要重新走一次加载。
        let overrideMark = overrideImage != nil ? "|ov" : ""
        if let url {
            return url.absoluteString + "|" + size.description + overrideMark
        }
        return "k:" + fallbackKeys.joined(separator: ",") + "|" + size.description + overrideMark
    }

    /// 🔴 2026-11-24(六)闪退根因修复：本函数在 `.task { await load() }` 里调用，
    ///    nonisolated async 的 await 续跑在协作线程池（后台）——旧代码在后台写 `image`
    ///    (@State)，SwiftUI 从后台改 AutoLayout 引擎 → NSInternalInconsistencyException
    ///    「Modifications to the layout engine must not be performed from a background
    ///    thread」崩溃（574 首歌单海量封面补齐时必现）。标 @MainActor 让整个函数体
    ///    （含 await 续跑）都在主线程；网络/解码仍由 CoverLoader 在后台完成，不阻塞。
    @MainActor private func load() async {
        // 直连地址和登记表都没有时，尝试按 key 联网补一次（al:专辑id / kg:歌曲hash）。
        let primary = effectiveURL
        var target = primary
        if target == nil, !fallbackKeys.isEmpty {
            target = await CoverResolver.shared.resolveCover(for: fallbackKeys)
        }
        if let first = target, await loadFrom(first) { return }

        // 🔴 2026-11-13：修「歌曲列表有些歌曲获取不到歌曲图片」。
        //    旧版只要 Song 带了一个 artworkURL（哪怕 404 / 占位符没替换干净 /
        //    域名被 ATS 拦），就再也不走 fallbackKeys，卡片永远停在灰白占位。
        //    这里在首选地址失败后按歌曲 hash / 专辑 id 反查一张真实封面，
        //    并把结果登记进 CoverResolver，同一首歌在别处也能直接命中。
        guard !fallbackKeys.isEmpty else {
            installFallbackIfNeeded()
            return
        }
        guard let fallback = await CoverResolver.shared.resolveCover(for: fallbackKeys),
              fallback.absoluteString != primary?.absoluteString else {
            installFallbackIfNeeded()
            return
        }
        _ = await loadFrom(fallback)
        installFallbackIfNeeded()
    }

    /// 🔴 2026-11-19：所有歌曲列表卡片在「联网反查也拿不到图」时，
    ///    统一换成用户指定的蓝色唱片兜底图，不再留灰白音符占位块。
    ///    沉浸式大图传了 fallbackColor（深色/透明），保持原逻辑不被兜底图覆盖。
    private func installFallbackIfNeeded() {
        guard !Task.isCancelled, image == nil, fallbackColor == nil else { return }
        // 🔴 v3.2.1：调用方明确说「还在解析、先别上兜底图」时，保持流光占位即可。
        guard !suppressOfflineFallback else { return }
        image = LocalArtwork.fallbackImage()
    }

    /// 🔴 2026-11-24(六)：同 load()，写 `image`(@State) 必须在主线程，标 @MainActor。
    @MainActor private func loadFrom(_ target: URL) async -> Bool {
        // 大图解码上限 1200px：375pt@3x 约需 1125px，够清晰又不至于
        // 解出 2400px 的巨型位图（项目「大图限尺寸解码」红线）。
        let maxPixel: CGFloat = hiRes ? min(size * 3, 1200) : size * 3
        if target.isFileURL, let data = try? Data(contentsOf: target) {
            let decoded = Self.decodeImageData(data, maxPixelSize: maxPixel)
            image = decoded
            notifyImageReady(decoded) // 🔴 2026-11-25：大图浅色判据
            return decoded != nil
        }
        if let loaded = await fetch(target, maxPixelSize: maxPixel) {
            image = loaded
            notifyImageReady(loaded)
            return true
        }
        guard !Task.isCancelled else { return false }
        // 🔴 2026-11-10：弱网 / 偶发 403 时列表卡片会长期停在灰色占位块。
        //    隔 0.6s 补一次重试；CoverLoader 内部有候选 URL 与内存缓存，代价很小。
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard !Task.isCancelled else { return false }
        if let retry = await fetch(target, maxPixelSize: maxPixel) {
            image = retry
            notifyImageReady(retry)
            return true
        }
        return false
    }

    private func fetch(_ target: URL, maxPixelSize: CGFloat) async -> UIImage? {
        if hiRes {
            return await CoverLoader.downloadHiRes(target, maxPixelSize: maxPixelSize)
        }
        return await CoverLoader.download(target, maxPixelSize: maxPixelSize)
    }

    /// 在后台线程用 ImageIO 解码图片数据，避免主线程解码阻塞 120Hz。
    /// `maxPixelSize` 是缩略图的最长边像素（传 size*3 留出 3x 屏幕的清晰度）。
    static func decodeImageData(_ data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            // 兜底：直接用 UIImage 构造（SwiftUI 渲染时才真正解码，但保证有图）
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - 🔴 CoverImage 的 .fill 图层（手动算缩放与偏移，铺满画框）

/// .fill 模式下把图片**等比放大到刚好铺满** (width, height) 的图层。
///
/// ## 为什么不用 `.aspectRatio(.fill).frame(width:height:alignment:)`
/// `aspectRatio` 的 `.fill` 只做**居中**裁切，它后面的 frame `alignment`（如 `.top`）
/// 对它**完全无效** —— 结果是：
/// - ① 宽幅封面按"适配宽度"缩放、只占画框下半截，上半截透明 → 透出页面底色 = **白顶**；
/// - ② 歌手头部被居中裁掉 = **图片显示不全**。
///
/// 这里改成自己算：`scale = max(w/iw, h/ih)` 必定放大到覆盖整个画框，
/// 再按 alignment 摆放（`.top` = 头顶齐平，露头部不裁顶），最后裁切。
private struct CoverFillLayer: View {
    let image: UIImage
    let width: CGFloat
    let height: CGFloat
    let alignment: Alignment

    /// 缩放系数：取 max，必定等比放大到**覆盖**整个画框 (width, height)，不会留白边。
    private var scale: CGFloat {
        let iw = max(image.size.width, 1)
        let ih = max(image.size.height, 1)
        return max(width / iw, height / ih)
    }

    /// 缩放后的图片宽高。
    private var scaledSize: CGSize {
        CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    /// 水平偏移：永远居中。
    private var dx: CGFloat { (width - scaledSize.width) / 2 }

    /// 垂直偏移：按对齐方式（.top = 头顶齐平，露头部不裁顶）。
    private var dy: CGFloat {
        if alignment == .top { return 0 }
        if alignment == .bottom { return height - scaledSize.height }
        return (height - scaledSize.height) / 2
    }

    var body: some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: scaledSize.width, height: scaledSize.height)
                    .offset(x: dx, y: dy)
            }
            .clipped()
    }
}


/// 封面图片下载。优先 https：设备上 ATS 会拦明文 http（Info.plist 放行了也没用），
/// 所以 http 地址一律先换 https 试，https 不通再回头试原地址。
enum CoverLoader {
    // 同一时刻对同一 URL 的并发请求合并成一个任务，
    // 避免榜单/歌单几十行同时为同一张图发请求。
    // 注意：锁全部收在这个同步类内部——NSLock.lock/unlock 在 async 函数里
    // 直接调用会产生编译器警告（CI 零警告即失败）。
    private static let inflight = InflightTasks()

    /// 🔴 2026-11-15：高清大图单独一份小容量缓存。
    ///    downloadHiRes 的 useCache:false 之前「既不读也不写」缓存，导致每次进
    ///    歌单/歌手页都要重新下载 → 首帧必定是深色兜底（用户说的黑色图片）。
    ///    不写回 CoverCache 是为了不让 4MB 大图挤掉列表的 200 张小图。
    private static let hiResCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 16
        return c
    }()

    private static func hiResKey(_ url: URL, _ maxPixelSize: CGFloat) -> NSString {
        "\(url.absoluteString)#\(Int(maxPixelSize))" as NSString
    }

    static func cachedHiRes(_ url: URL, maxPixelSize: CGFloat) -> UIImage? {
        hiResCache.object(forKey: hiResKey(url, maxPixelSize))
    }

    static func download(_ url: URL, maxPixelSize: CGFloat = 300) async -> UIImage? {
        await request(url, maxPixelSize: maxPixelSize)
    }

    /// 🔴 播放页大封面 / 沉浸式歌单头图专用：按大尺寸解码 + **跳过共享缓存**。
    /// 共享缓存里通常躺的是列表页存的 150/180/300px 小图，直接复用会把
    /// 375pt 宽的大图放大成糊图（2026-11-14「歌单顶部图片模糊」真机截图实锤）。
    /// 高清图不回写缓存，免得把小图挤掉后列表又得重新下载。
    static func downloadHiRes(_ url: URL, maxPixelSize: CGFloat = 900) async -> UIImage? {
        let key = hiResKey(url, maxPixelSize)
        if let hit = hiResCache.object(forKey: key) { return hit }
        // 先试一次 CDN 的更大尺寸变体（只认明确的尺寸目录段，404 会立刻回退），
        // 拿不到就老老实实用原地址，绝不因为升级失败让大图空白。
        var result: UIImage?
        if let bigger = largerVariant(of: url) {
            result = await request(bigger, maxPixelSize: maxPixelSize, useCache: false)
        }
        if result == nil {
            result = await request(url, maxPixelSize: maxPixelSize, useCache: false)
        }
        if let result { hiResCache.setObject(result, forKey: key) }
        return result
    }

    /// 只替换 URL 里的「尺寸目录段」（/480/ → /1000/）。
    /// 🔴 文件名里恰好带 480 的地址（如 `...480001.jpg`）一律不动，
    ///    避免改成 CDN 上不存在的路径、反而让头图空白。
    /// 🔴 2026-11-19：升级目标 800 → 1000 —— 沉浸大图 ~320pt@3x≈960px，
    ///    800 仍会被放大；酷狗 stdmusic/softhead 模板实测支持 1000（真机核验），
    ///    404 会立刻回退原 URL，不会让大图空白。
    private static func largerVariant(of url: URL) -> URL? {
        let raw = url.absoluteString
        // 🔴 v3.0.40：小尺寸变体（/240//100/ 等）也升级到 /1000/，修推荐大卡封面发糊。
        for token in ["/480/", "/400/", "/300/", "/240/", "/200/", "/150/", "/120/", "/100/", "/90/"] {
            guard raw.contains(token) else { continue }
            return URL(string: raw.replacingOccurrences(of: token, with: "/1000/"))
        }
        return nil
    }

    /// 🔴 v2.6.9：歌词页写真专用 —— 按原图分辨率解码，且**不写共享缓存**。
    /// 共享缓存上限 200 张，写真每张解码后约 4MB —— 写进去会把列表封面全挤掉，
    /// 而且锐化前后的两份还会各占一份内存。写真有自己的缓存（ArtistPhotoCache）。
    static func downloadPhoto(_ url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        await request(url, maxPixelSize: maxPixelSize, useCache: false)
    }

    private static func request(_ target: URL, maxPixelSize: CGFloat,
                                useCache: Bool = true) async -> UIImage? {
        if useCache, let cached = CoverCache.shared.image(for: target) {
            return cached
        }
        // 🔴 在途合并必须把「解码尺寸 + 是否读缓存」算进 key：
        //    否则大图请求可能被合并进列表页同一 URL 的 150px 任务，拿到小图又糊掉。
        let key = target.absoluteString + "#\(Int(maxPixelSize))#\(useCache ? "c" : "n")"
        if let existing = inflight.existing(key) {
            return await existing.value
        }
        let task = Task<UIImage?, Never> {
            defer { inflight.remove(key) }
            return await performRequest(target, maxPixelSize: maxPixelSize, useCache: useCache)
        }
        inflight.insert(key, task)
        return await task.value
    }

    /// 在途请求登记表（所有方法都是同步的，锁不暴露到 async 上下文）。
    private final class InflightTasks {
        private var map: [String: Task<UIImage?, Never>] = [:]
        private let lock = NSLock()

        func existing(_ key: String) -> Task<UIImage?, Never>? {
            lock.lock(); defer { lock.unlock() }
            return map[key]
        }

        func insert(_ key: String, _ task: Task<UIImage?, Never>) {
            lock.lock(); map[key] = task; lock.unlock()
        }

        func remove(_ key: String) {
            lock.lock(); map[key] = nil; lock.unlock()
        }
    }

    /// 对任何 URL，都同时生成 https 和 http 两个候选地址，按「非 http 优先」排列。
    /// 另外 singerimg.kugou.com 在部分运营商网络下 HTTPS 全挂，自动加备用 CDN。
    private static func candidateURLs(for target: URL) -> [URL] {
        let orig = target.absoluteString
        var urls: [URL] = [target]
        if orig.hasPrefix("http://") {
            let secure = "https://" + orig.dropFirst("http://".count)
            if let u = URL(string: secure) { urls.insert(u, at: 0) }
        } else if orig.hasPrefix("https://") {
            let insecure = "http://" + orig.dropFirst("https://".count)
            if let u = URL(string: insecure) { urls.append(u) }
        }
        // singerimg.kugou.com 在部分运营商下 HTTPS 全超时 —— 加 CDN 换域名兜底
        if orig.contains("singerimg.kugou.com") {
            let alt1 = orig.replacingOccurrences(of: "singerimg.kugou.com", with: "imge.kugou.com")
            if let u = URL(string: alt1) { urls.append(u) }
            let alt2 = orig.replacingOccurrences(of: "singerimg.kugou.com", with: "mobi.kugou.com")
            if let u = URL(string: alt2) { urls.append(u) }
        }
        // 酷狗 stdmusic 的 480 大图无水印；万一某张 480 不存在，回退 300（带水印也比占位图好）
        if orig.contains("/stdmusic/480/") {
            let small = orig.replacingOccurrences(of: "/stdmusic/480/", with: "/stdmusic/300/")
            if let u = URL(string: small) { urls.append(u) }
        }
        return urls
    }

    private static func performRequest(_ target: URL, maxPixelSize: CGFloat,
                                       useCache: Bool = true) async -> UIImage? {
        // 排队期间可能已被别的任务下载好
        if useCache, let cached = CoverCache.shared.image(for: target) {
            return cached
        }
        // 🔴 v3.1.6：内存没有就翻磁盘（App 重启 / 内存被挤掉后仍然秒出图，不再重新联网）。
        // 🔴 v3.1.15：磁盘读盘与解码一律放后台，避免占着主线程让推荐页滚动掉帧。
        if let disk = await CoverDiskCache.imageAsync(for: target, maxPixel: maxPixelSize) {
            if useCache { CoverCache.shared.store(disk, for: target) }
            return disk
        }
        let urls = Self.candidateURLs(for: target)
        for url in urls {
            if let result = await downloadSingle(url, maxPixelSize: maxPixelSize) {
                // 命中后给所有候选 URL 都存一份，下次任何 scheme 进来都能命中
                if useCache { for u in urls { CoverCache.shared.store(result, for: u) } }
                return result
            }
        }
        Log.warn("封面", "所有候选 URL 都失败：\(urls.map { $0.absoluteString }.joined(separator: " | "))")
        return nil
    }

    /// 🔴 v3.1.15：JPEG 解码（ImageIO 缩略图）也搬到后台并发队列 —— 之前它跟着
    ///    `.task` 的主 actor 继承在主线程跑，一次进页面十几张图连续解码就是卡顿主因之一。
    private static let decodeQueue = DispatchQueue(label: "aurora.cover.decode",
                                                   qos: .userInitiated, attributes: .concurrent)

    static func decodeOffMain(_ data: Data, maxPixelSize: CGFloat) async -> UIImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                continuation.resume(returning: CoverImage.decodeImageData(data, maxPixelSize: maxPixelSize))
            }
        }
    }

    /// 单 URL 下载：内部 request 逻辑抽取复用。
    private static func downloadSingle(_ target: URL, maxPixelSize: CGFloat) async -> UIImage? {
        var request = URLRequest(url: target)
        request.timeoutInterval = 10
        request.setValue("AuroraMusic/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                Log.error("封面", "加载失败 HTTP \(code) / \(data.count) 字节 <- \(target.absoluteString)")
                return nil
            }
            guard let loaded = await CoverLoader.decodeOffMain(data, maxPixelSize: maxPixelSize) else {
                return nil
            }
            CoverCache.shared.store(loaded, for: target)
            // 🔴 v3.1.6：顺手落到磁盘，下次（甚至下次启动）不用再下载。
            CoverDiskCache.store(loaded, for: target, maxPixel: maxPixelSize)
            Log.info("封面", "✓ \(data.count)B \(target.scheme!)/\(target.host ?? "?")")
            return loaded
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError {
                return nil
            }
            Log.error("封面", "请求出错：\(error.localizedDescription) <- \(target.absoluteString)")
            return nil
        }
    }
}

/// 🔴 v3.1.6：封面磁盘缓存。
///
/// 内存缓存（`CoverCache` / `hiResCache`）一被挤掉、或 App 重启之后，
/// 推荐页那几张卡就得重新联网下载 —— 用户看到的就是「每次进推荐页图片又重新加载」。
/// 这里把解码后的图落到 `Caches/CoverDisk`：同一 URL + 同一解码尺寸下次直接读盘，
/// 单张 JPEG(0.72) 约 60–150KB，文件数超过 200 个按修改时间删最旧的，体积可控。
enum CoverDiskCache {
    private static let queue = DispatchQueue(label: "aurora.cover.disk", qos: .utility)

    private static let dir: URL? = {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = base.appendingPathComponent("CoverDisk", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private static func key(_ url: URL, _ maxPixel: CGFloat) -> String {
        let raw = url.absoluteString + "#" + String(Int(maxPixel))
        let digest = SHA256.hash(data: Data(raw.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
    }

    private static func fileURL(_ url: URL, _ maxPixel: CGFloat) -> URL? {
        guard let dir else { return nil }
        return dir.appendingPathComponent(key(url, maxPixel) + ".jpg")
    }

    static func image(for url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let file = fileURL(url, maxPixel),
              let data = try? Data(contentsOf: file) else { return nil }
        return CoverImage.decodeImageData(data, maxPixelSize: maxPixel)
    }

    /// 🔴 v3.1.15：磁盘读图 + 解码搬到后台串行队列。
    ///    之前 ScrollView 里每个 CoverImage 的 `.task` 都在主线程直接 `Data(contentsOf:)`
    ///    + JPEG 解码，一次进推荐页十几张图排队在主线程上跑，滚动就掉帧（用户说的「好卡」）。
    static func imageAsync(for url: URL, maxPixel: CGFloat) async -> UIImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: image(for: url, maxPixel: maxPixel))
            }
        }
    }

    static func store(_ image: UIImage, for url: URL, maxPixel: CGFloat) {
        guard let file = fileURL(url, maxPixel) else { return }
        // 🔴 v3.1.15：jpegData 压缩也是重活，从主线程挪进队列里做。
        queue.async {
            guard let data = image.jpegData(compressionQuality: 0.72) else { return }
            try? data.write(to: file, options: .atomic)
            prune()
        }
    }

    private static func prune() {
        guard let dir else { return }
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir,
                                                     includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]),
              files.count > 200 else { return }
        let sorted = files.sorted { lhs, rhs in
            let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return l < r
        }
        for f in sorted.prefix(files.count - 200) {
            try? fm.removeItem(at: f)
        }
    }
}

/// 简单的封面内存缓存。
final class CoverCache {
    static let shared = CoverCache()
    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 200
    }

    func image(for url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func store(_ image: UIImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }
}

/// 🔴 v2.6.2：歌手写真内存缓存（按歌手名）。歌词页背景用 —— 歌手写真尺寸大，
/// 每次进歌词页重新下载既慢又费流量，缓存到内存里按歌手名复用。
///
/// 🔴 v2.6.8：改成存**一组**写真（轮播用），同一歌手缓存多张。
final class ArtistPhotoCache {
    static let shared = ArtistPhotoCache()
    private let cache = NSCache<NSString, NSArray>()

    // 🔴 v2.6.8：缓存按「歌手」存一组写真，内存占用不小（每张约 3~4MB 解码后），
    // 只缓存最近 2 个歌手（每个歌手 6 张 × 约 4MB），避免长期使用把内存吃满。
    private init() { cache.countLimit = 2 }

    func images(for name: String) -> [UIImage] {
        (cache.object(forKey: name as NSString) as? [UIImage]) ?? []
    }

    func store(_ images: [UIImage], for name: String) {
        guard !images.isEmpty else { return }
        cache.setObject(images as NSArray, forKey: name as NSString)
    }
}

/// 🔴 v2.6.2：歌手写真背景（歌词页）。
/// 取到写真就全屏铺底；取不到就整层不显示，由调用方原来的取色渐变兜底。
///
/// 🔴 v2.6.7：改用酷狗官方「歌手写真」图库（KugouClient.singerPhotoURLs），
/// 不再是歌手主页的小头像；并且**不做模糊**（用户要求"写真不要模糊显示出来"）。
/// 为保证歌词可读，用「上下加重的暗色渐变」压住照片，而不是把照片本身糊掉。
///
/// 🔴 v2.6.8：
/// ① 多张写真轮播（用户要求"要几张换着显示"）——取图库里 3 张，每 8 秒淡入下一张。
/// ② 背景层**不再撑大页面布局**：原来用 `.padding(-60)` 让照片出血，
///    但这会把父级 ZStack 撑到比屏幕大 120pt（歌词页"内容被挤出屏幕"的元凶）。
///    现在照片按容器尺寸铺满 + 外层 frame/clipped 收死。
///
/// 🔴 v2.6.9：清晰度修复（用户反馈"图片模糊，好像被放大了"）：
/// · 去掉多余的 1.18 倍缩放 —— 源图 750px 宽铺满 1125pt 屏本来就要放大 1.5 倍，
///   再叠 1.18 就变成 2.16 倍，画面糊（现在只放大 1.5 倍，可见宽度从 69% 恢复到 82%）。
/// · 解码上限从 1200 提到 1600 —— 之前按 1200 解码反而把 1334 高的原图又缩小了 10%。
/// · 加一道轻锐化（CISharpenLuminance），在**原图**上锐化比放大后再锐化有效。
/// · 写真不走共享封面缓存（每张 4MB，写进去会把列表封面全挤掉）。
struct ArtistPhotoBackdrop: View {
    let artist: String
    let title: String
    /// 🔴 v2.7.5：歌曲 hash —— 用它反查精确的 singerid 取写真，
    /// 避免"苏艺馨 Chency"这类带后缀的歌手名匹配不上（用户反馈取不到写真）。
    var hash: String = ""
    /// 已加载的写真（多张轮播）
    @State private var images: [UIImage] = []
    /// 当前显示第几张
    @State private var currentIndex = 0

    /// 🔴 2026-11-18：跟沉浸封面「切歌不闪渐变」同款修法。
    /// 视图首次挂载（切到写真主题 / 进歌词页）时同步把已预取好的写真填进来，
    /// 第一帧就是写真图，不露出下面的取色渐变。
    /// 切歌时 SwiftUI 复用本视图、init 不会重跑，过渡交给 load() 处理。
    init(artist: String, title: String, hash: String = "") {
        self.artist = artist
        self.title = title
        self.hash = hash
        let key = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            let cached = ArtistPhotoCache.shared.images(for: key)
            if !cached.isEmpty {
                _images = State(initialValue: cached)
            }
        }
    }

    /// 轮播间隔（秒）
    private let rotateInterval: UInt64 = 8_000_000_000
    /// 🔴 v2.7.0：一次最多展示的写真张数（用户要求 6 张轮播；
    /// 每张解码后约 4MB，6 张 ≈ 24MB，所以歌手缓存只留最近 2 个）
    private let maxPhotos = 6

    var body: some View {
        ZStack {
            ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    // 🔴 v2.6.8：用 scaleEffect 做出血，**不改变布局尺寸**。
                    // 之前用 padding(-60) 会把背景 ZStack 撑到比屏幕大 120pt，
                    // 歌词页内容因此被挤出屏幕。
                    // 🔴 v2.6.9：去掉多余的 1.18 倍缩放 —— 源图 750px 宽铺满
                    // 1125pt 的屏本来就要放大 1.5 倍，再叠 1.18 就成了"被放大"，
                    // 画面发虚（用户反馈"图片模糊，好像被放大了"）。
                    // 出血改由 .clipped() + 父层满尺寸保证，不再二次放大。
                    .clipped()
                    // 🔴 v2.6.7：不模糊了（用户要求写真清晰显示）。
                    // 可读性靠下面这层「上下加重」的暗色渐变来保证。
                    .overlay(
                        LinearGradient(colors: [.black.opacity(0.42),
                                                .black.opacity(0.18),
                                                .black.opacity(0.52)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .opacity(index == currentIndex ? 1 : 0)
            }
        }
        // 背景层严格等于容器尺寸，不允许溢出影响页面布局
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        // 纯背景层，绝不能吃掉歌词滚动和点击
        .allowsHitTesting(false)
        // 🔴 v2.6.4：id 带上歌名 —— 同一歌手连唱多首时也要重新取图
        .task(id: artist + "|" + title + "|" + hash) { await load() }
        // 🔴 v2.6.8：写真轮播（图片数量变化时重启计时）
        .task(id: images.count) { await rotate() }
    }

    // MARK: 取图

    private func load() async {
        var key = artist.trimmingCharacters(in: .whitespaces)
        var titleKey = title
        // 🔴 v2.8.3：播放队列里的歌可能还没补上歌手名（歌单详情页的补齐是后台异步，
        // 队列是值拷贝）。artist 为空时用 hash 反查一次兜底 —— 别直接放弃写真。
        if key.isEmpty, !hash.isEmpty,
           let info = await KugouClient.shared.songInfo(hash: hash) {
            key = info.singername
            if !info.songname.isEmpty { titleKey = info.songname }
        }
        guard !key.isEmpty else { await MainActor.run { images = [] }; return }

        // 🔴 2026-11-18：切歌不再无条件 images=[] 露出底层取色渐变。
        //  ① 新歌手的写真已在内存缓存（播放时 ArtistPhotoPrefetcher 已预取）→ 同步秒显；
        //  ② 未命中 → 保留当前 images（上一首的真实写真）过渡，绝不出现渐变空层；
        //     下面的下载拿到第一张再整体替换，确实取不到才在下面清空。
        let cached = ArtistPhotoCache.shared.images(for: key)
        if !cached.isEmpty {
            images = cached
            currentIndex = 0
            return
        }

        // 🔴 v2.6.8：取多张 —— 优先酷狗「歌手写真」图库（几十~几百张），
        // 均匀抽几张（避免连着取到风格雷同的图）。
        var picked: [URL] = []
        let gallery = await KugouClient.shared.singerPhotoURLs(name: key, title: titleKey, hash: hash)
        if !gallery.isEmpty {
            picked = Self.spread(gallery, count: maxPhotos)
        }
        if picked.isEmpty,
           let fallback = await KugouClient.shared.artistPhotoStrict(name: key, title: titleKey) {
            picked = [fallback]
        }
        guard !picked.isEmpty else {
            // 确实拿不到这位歌手的写真：此刻才清空，交给调用方兜底，
            // 不永久挂着上一首的写真。
            Log.info("歌词写真", "没取到歌手写真：\(key)")
            // 🔴 2026-11-24(六)：写真解码留后台，但 @State 写入必须回主线程（后台写 → 后台改 AutoLayout → 闪退）。
            await MainActor.run { images = []; currentIndex = 0 }
            return
        }

        // 第一张先显示，其余依次补进来（不阻塞首屏）
        var loaded: [UIImage] = []
        // 一个 CIContext 处理全部写真（创建一次即可，避免每张都重建）
        let context = CIContext(options: nil)
        if let first = await CoverLoader.downloadPhoto(picked[0], maxPixelSize: Self.decodeMaxPixel) {
            let sharp = Self.sharpened(first, context: context)
            loaded.append(sharp)
            // 🔴 2026-11-24(六)：@State 写入回主线程（CI 锐化仍在后台做）。
            await MainActor.run {
                images = loaded
                // 🔴 新写真第一张到手：索引必须归零，否则沿用上一首的轮播位置会指向不存在的位置 = 空白。
                currentIndex = 0
            }
        }
        for url in picked.dropFirst() {
            guard let ui = await CoverLoader.downloadPhoto(url, maxPixelSize: Self.decodeMaxPixel) else { continue }
            loaded.append(Self.sharpened(ui, context: context))
            await MainActor.run { images = loaded }
        }
        if loaded.isEmpty {
            // 所有写真都下载失败：此刻才清空（兜底），不永久挂上一首的写真。
            await MainActor.run { images = []; currentIndex = 0 }
            return
        }
        ArtistPhotoCache.shared.store(loaded, for: key)
    }

    /// 🔴 v2.6.9：解码上限。
    /// 酷狗写真原图是 750×1334，之前按 1200 解码会被**再缩小 10%**（白白丢细节）；
    /// 按 1600 解码则保持原图不缩不放，清晰度最大化。
    private static let decodeMaxPixel: CGFloat = 1600

    /// 轻微锐化 —— 源图 750px 宽要铺满 1125pt 宽的屏，放大 1.5 倍后边缘发软；
    /// 先在**原图**上做一道轻锐化，"糊"的感觉会明显减轻（比放大后再锐化有效）。
    static func sharpened(_ image: UIImage, context: CIContext, amount: Float = 0.35) -> UIImage {
        guard let ci = CIImage(image: image),
              let filter = CIFilter(name: "CISharpenLuminance") else { return image }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(amount, forKey: "inputSharpness")
        guard let output = filter.outputImage else { return image }
        guard let cg = context.createCGImage(output, from: output.extent) else { return image }
        return UIImage(cgImage: cg)
    }

    /// 从图库里均匀抽 count 张（首尾都覆盖，风格差异大一点）
    private static func spread(_ urls: [URL], count: Int) -> [URL] {
        guard urls.count > count else { return urls }
        var result: [URL] = []
        let step = Double(urls.count) / Double(count)
        for i in 0..<count {
            let idx = min(urls.count - 1, Int((Double(i) * step).rounded()))
            let url = urls[idx]
            if !result.contains(url) { result.append(url) }
        }
        return result
    }

    // MARK: 轮播

    /// 每 8 秒淡入下一张写真；暂停/离开页面时随 task 取消而停止。
    /// 🔴 2026-11-24(六)：写 `currentIndex`(@State) 必须在主线程，标 @MainActor。
    @MainActor private func rotate() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: rotateInterval)
            } catch {
                return   // 被取消
            }
            guard !Task.isCancelled, images.count > 1 else { return }
            withAnimation(.easeInOut(duration: 1.2)) {
                currentIndex = (currentIndex + 1) % images.count
            }
        }
    }
}

// MARK: - 区块标题

struct SectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let trailing: () -> Trailing

    init(title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(AppStyle.primaryText)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

// MARK: - 正在播放的动态声波指示器

/// 三根错相位跳动的竖条：播放时循环跳动，暂停时平滑收拢静止。
struct PlayingBarsIndicator: View {
    let isPlaying: Bool
    var tint: Color = AppStyle.onAccent
    /// 整体高度（也是圆内可用高度）
    var height: CGFloat = 12

    var body: some View {
        HStack(spacing: height * 0.18) {
            // 三根竖条用不同周期（而非 delay），天然错相位，
            // 避免 repeatForever + delay 组合在部分 SwiftUI 版本下不启动、导致「不动」。
            Bar(isPlaying: isPlaying, tint: tint, maxHeight: height, speed: 0.5)
            Bar(isPlaying: isPlaying, tint: tint, maxHeight: height, speed: 0.72)
            Bar(isPlaying: isPlaying, tint: tint, maxHeight: height, speed: 0.94)
        }
        .frame(height: height)
    }

    private struct Bar: View {
        let isPlaying: Bool
        let tint: Color
        let maxHeight: CGFloat
        let speed: Double
        @State private var up = false

        private var minHeight: CGFloat { maxHeight * 0.32 }

        var body: some View {
            Capsule()
                .fill(tint)
                .frame(width: max(1.5, maxHeight * 0.18),
                       height: up ? maxHeight : minHeight)
                .animation(
                    isPlaying
                        ? .easeInOut(duration: speed).repeatForever(autoreverses: true)
                        : .easeOut(duration: 0.18),
                    value: up
                )
                .onAppear { up = isPlaying }
                .onChange(of: isPlaying) { playing in
                    up = playing
                }
        }
    }
}

/// 🔴 2026-11-15：全 App 统一的「正在播放」封面标识 —— 与播放队列列表一致：
///    半透明黑色蒙层盖住整张封面 + 中间三根白色跳动音量柱。
///    旧版是封面右下角一个「蓝色圆底 + 白柱」的小角标，用户要求全部改成队列这种。
///    暂停时柱子收拢静止（仍保留标识），播放时错相位跳动。
struct NowPlayingCoverBars: View {
    var isPlaying: Bool = true
    /// 蒙层深度（队列/列表默认 0.26，歌手圆头像可略浅）。
    var dim: CGFloat = 0.26
    @State private var animate = false

    var body: some View {
        ZStack {
            Color.black.opacity(dim)
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: (isPlaying && animate) ? 13 : 6)
                        .animation(
                            isPlaying
                                ? .easeInOut(duration: 0.48)
                                    .repeatForever(autoreverses: true)
                                    .delay(Double(i) * 0.14)
                                : .easeOut(duration: 0.18),
                            value: animate)
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear { animate = isPlaying }
        .onChange(of: isPlaying) { playing in animate = playing }
    }
}

/// 🔴 v3.0.41：推荐大卡播放键的「播放中」动效——四根跳动的均衡器柱（网易云同款），
///    不带蒙层，可放在白色圆钮上（传深色）。暂停时柱子回落静止。
///
/// 🔴 v3.1.10：改成 TimelineView + 正弦相位驱动。旧版用 `repeatForever` +
///    `.onAppear { animate = isPlaying }`，视图是「播放中才创建」时高度一上来就是赋值好的，
///    animation 没有值变化可驱动 → 柱子**静止不动**（用户看到的只是一张静态图标）。
///    现在每帧按时间算高度，4 根柱子相位错开，只要 isPlaying 就一直跳。
struct EqualizerBars: View {
    var isPlaying: Bool = true
    var color: Color = .white
    var barWidth: CGFloat = 2.5
    var maxHeight: CGFloat = 13

    /// 4 根柱子的相位差（越大越错落）
    private let phases: [Double] = [0, 1.7, 0.9, 2.4]

    /// 🔴 v3.1.12：用户觉得跳动太慢 → 角速度 2.4 提到 4.2（一圈约 1.5 秒，明显更欢快）。
    private let speed: Double = 4.2

    var body: some View {
        Group {
            if isPlaying {
                // 🔴 v3.1.14：优化推荐页卡顿 —— 30fps → 24fps。
                //    页面上同时有 4 组均衡器（顶部大卡 + 三张歌单卡）在跑，
                //    降到 24fps 视觉几乎无差，却少 20% 的重绘。
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    bars(heights: (0..<4).map { i in
                        let wave = 0.5 + 0.5 * sin(t * speed + phases[i])
                        return maxHeight * (0.28 + 0.72 * CGFloat(wave))
                    })
                }
            } else {
                bars(heights: [0.32, 0.32, 0.32, 0.32].map { maxHeight * $0 })
            }
        }
        .frame(height: maxHeight, alignment: .bottom)
        .allowsHitTesting(false)
    }

    private func bars(heights: [CGFloat]) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: barWidth, height: i < heights.count ? heights[i] : maxHeight * 0.32)
            }
        }
        .frame(height: maxHeight, alignment: .bottom)
    }
}

// MARK: - 歌曲行

/// 统一 VIP 标签：默认白字 + 淡白半透明底（小圆角、无图标、无边框）。
/// - textColor：文字颜色，默认白；迷你条传 AppStyle.secondaryText 让它与歌手名同色（灰白）。
struct VIPTag: View {
    var textColor: Color = .white
    var body: some View {
        Text("VIP")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(textColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// 🔴 3.0.0：统一「本地」标签 —— 与播放页的 VIP / 音质标签同一套视觉
///（小字号 + 与文字同色 + 淡色半透明底 + 4pt 圆角），不再是以前那种蓝色高亮。
/// 列表默认灰色（`AppStyle.secondaryText`），深色播放页传白色系即可。
struct LocalTag: View {
    var textColor: Color = AppStyle.secondaryText
    var body: some View {
        Text("本地")
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(textColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }
}

/// 🔴 2026-11-22：音源标签 —— 歌手名后面 / 迷你条里显示当前音源名。
/// 与 LocalTag / QualityTag 同款灰白小胶囊；单独成视图，避免污染 PlayerView 类型检查。
/// 🔴 2026-11-22（二）：只显示音源名前 4 个字（用户要求），过长不再整串展示。
struct SourceTag: View {
    var title: String
    var textColor: Color = AppStyle.secondaryText
    private var shortTitle: String { String(title.prefix(4)) }
    var body: some View {
        Text(shortTitle)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 72)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(textColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize(horizontal: true, vertical: false)
    }
}

/// 统一音质标签：默认与迷你播放器一致（蓝字 + 淡蓝半透明底，小圆角、无图标、无边框）。
/// - tint：可覆盖主色（如迷你播放器音质标签要黄色时传 .yellow）。
struct QualityTag: View {
    var title: String
    var tint: Color = .blue
    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

struct SongRow: View {
    let song: Song
    var isCurrent: Bool = false
    var isPlaying: Bool = false
    var showsCover: Bool = true
    /// 歌手名字号（歌单页要求 11pt，其它列表默认 13pt）
    var artistFontSize: CGFloat = 13
    var trailing: AnyView?
    /// 🔴 2026-11-24(七)：显式「行缓存令牌」。只有传了非空 token 的调用点，
    ///    `.equatable()` 才会真正跳过重建；token 必须编码 onPlay 闭包捕获的
    ///    全部易变状态（行号/多选/列表版本/排序），否则闭包过期会点错歌。
    ///    不传（空串）时保持旧行为 —— 一律不缓存，兼容其它页面。
    var rowToken: String = ""
    /// 🔴 2026-11-09(二)：播放动作改由 SongRow **内部**绑在「封面+歌名」这一块上。
    /// 之前调用方普遍在整行挂 `.onTapGesture { play(song) }`，而三点竖是 UIKit
    /// 的 Menu 交互，不消费 SwiftUI 的 TapGesture —— 点「更多」时父手势照样识别成功，
    /// 于是「弹菜单 + 立刻播放」同时发生（用户连续两轮反馈误触）。
    /// 把播放做成左侧独立 Button、行尾按钮当兄弟，两者命中区物理不重叠，
    /// 才能根治。与 DownloadsList.downloadRow（v2.9.8 实机验证）同一套结构。
    var onPlay: (() -> Void)? = nil

    var customFavState: Bool? = nil
    var customFavToggle: (() -> Void)? = nil

    init(song: Song,
         isCurrent: Bool = false,
         isPlaying: Bool = false,
         showsCover: Bool = true,
         artistFontSize: CGFloat = 13,
         trailing: AnyView? = nil,
         rowToken: String = "",
         onPlay: (() -> Void)? = nil,
         customFavState: Bool? = nil,
         customFavToggle: (() -> Void)? = nil) {
        self.song = song
        self.isCurrent = isCurrent
        self.isPlaying = isPlaying
        self.showsCover = showsCover
        self.artistFontSize = artistFontSize
        self.trailing = trailing
        self.rowToken = rowToken
        self.onPlay = onPlay
        self.customFavState = customFavState
        self.customFavToggle = customFavToggle
    }

    var body: some View {
        HStack(spacing: 14) {
            if let onPlay {
                // 不加 layoutPriority：保持和改造前完全一样的 HStack 空间分配，
                // 否则歌名可用宽度会变、长标题提前被截断。
                Button(action: onPlay) { leadingContent }
                    .buttonStyle(.plain)
            } else {
                leadingContent
            }

            Spacer(minLength: 0)

            if let trailing {
                trailing
            } else {
                RowTrailingButtons(song: song, customFavState: customFavState, customFavToggle: customFavToggle)
            }
        }
        .padding(.vertical, 10)
    }

    /// 「封面 + 歌名/歌手」这一块：唯一的播放命中区。
    @ViewBuilder
    private var leadingContent: some View {
        HStack(spacing: 14) {
            if showsCover {
                CoverImage(url: song.artworkURL,
                           fallbackKeys: song.coverFallbackKeys,
                           seed: "\(song.artist)-\(song.title)",
                           size: 50, corner: 5)
                .overlay {
                    // 🔴 2026-11-15：蓝色圆点角标 → 与播放队列一致的「整张封面压暗 + 白色三柱」。
                    //    只有当前播放的这首歌显示；暂停时柱子静止、仍保留标识。
                    if isCurrent {
                        NowPlayingCoverBars(isPlaying: isPlaying)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 4) {
                // 🔴 2026-11-12：长歌名不再截成「…」，改成 UIKit 层匀速横向滚动。
                //    只有真正超出宽度的行才启动动画，短标题与普通 Text 一样零开销。
                // 🔴 2026-11-25：任何路径漏进来的裸数据（歌名空 / 被写成歌手名）
                //    都在这里用 O(1) 档案兜底，保证列表永远显示得出歌名。
                MarqueeText(text: LibraryStore.shared.displayTitle(for: song),
                            size: 15,
                            weight: .medium,
                            color: isCurrent ? AppStyle.accent : AppStyle.primaryText)
                // 🔴 3.0.0：列表里不再显示 VIP 标签；「本地」标签从歌名行挪到歌手名后面，
                //    颜色改成与播放页 VIP / 音质标签同款的灰色胶囊。已下载的网络歌曲也显示。
                HStack(spacing: 6) {
                    Text(song.artist)
                        .font(.system(size: artistFontSize))
                        .foregroundStyle(AppStyle.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    // 🔴 2026-11-24(七)：下载订阅下沉到这个独立小视图。
                    //    之前 SongRow 自己 @ObservedObject DownloadManager ——
                    //    items 一发布（下载进度/索引重建），整行 body 全部重算
                    //    （封面、跑马灯、菜单跟着重建），大歌单滑动必掉帧。
                    //    现在只有这个小标签会刷新，行主体完全不受影响。
                    LocalTagIfNeeded(song: song)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 「本地」标签独立小视图：只有它订阅 DownloadManager。
/// 🔴 只查 O(1) 内存索引，不做磁盘 fileExists（几百首大歌单每行读磁盘会卡）。
private struct LocalTagIfNeeded: View {
    let song: Song
    @ObservedObject private var downloads = DownloadManager.shared

    var body: some View {
        if song.source == .local || downloads.isDoneFast(song) {
            LocalTag()
        }
    }
}

/// 行尾：收藏 + 三点竖「更多」（下载箭头按钮已收进菜单，2026-11-08 用户要求）。
///
/// 🔴 2026-11-08：行尾整块垫一层「吞点击」背景 —— 调用方普遍在整行挂了
/// `.onTapGesture { play(song) }`，点行尾按钮之间的空隙（或图标命中区外沿）时会
/// 穿透到整行手势，误触发播放。这层背景只在最下面吃掉空隙点击，
/// 收藏按钮 / 更多菜单在它上层，照常可点。
private struct RowTrailingButtons: View {
    let song: Song
    var customFavState: Bool? = nil
    var customFavToggle: (() -> Void)? = nil
    @ObservedObject private var library = LibraryStore.shared

    private var isFav: Bool {
        if let s = customFavState { return s }
        return library.isFavorite(song)
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if let toggle = customFavToggle {
                    toggle()
                } else {
                    _ = library.toggleFavorite(song)
                }
                Haptics.light()
            } label: {
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .font(.system(size: 16))
                    .foregroundStyle(isFav ? AppStyle.like : AppStyle.tertiaryText)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SongMoreMenu(song: song)
        }
        .background(
            Color.clear
                .frame(height: 64)
                .contentShape(Rectangle())
                .onTapGesture { }
        )
    }
}

// MARK: - 🔴 2026-11-08 歌曲行三点竖「更多」菜单（所有歌曲列表统一）

/// 🔴 2026-11-08(三)：菜单合成**一张连续卡片**（不再用 Divider 分组，下载上下没有间隙）。
/// 顺序由用户指定，固定为：① 下载（已下载=删除下载）② 加入酷狗歌单
/// ③ 下一首播放 ④ 加入播放列表（重新加回，追加到播放队列尾部）。
///
/// 🔴 误触修复：按钮命中区从 36 放大到 44，并在菜单下层垫一块**垂直加高的吞点击区**
///    （行高约 70pt，图标上下留白最容易点偏）。点在图标周围不会穿透到整行的播放手势，
///    菜单本身在上层照常弹出。
///
/// 🔴 SF Symbol 红线：这里只用项目里已验证存在的符号名（最低 iOS 15），
///    写错符号名不会报错、只会静默渲染空白。
struct SongMoreMenu: View {
    let song: Song
    var iconSize: CGFloat = 17
    var buttonSize: CGFloat = 44
    var tint: Color = AppStyle.tertiaryText

    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var kugouAuth = KugouAuth.shared
    @State private var showKugouPicker = false
    @State private var showQualityPicker = false

    /// 已下载：本地导入 / 已完成下载（三种来源都算）。
    /// 🔴 2026-11-23(四)卡顿根因：旧版 `downloads.isDownloaded(song)` 每行都做
    ///    `FileManager.fileExists`（磁盘 I/O）+ `library.downloads.contains{}`（O(n) 线性扫），
    ///    574 首歌单滚动时每个可见行 body 都跑一遍 → 主线程掉帧。
    ///    改用 O(1) 内存索引 `isDoneFast`（已覆盖 hash 变体 + 曲库登记项），零磁盘 I/O。
    private var isDownloaded: Bool {
        song.source == .local || downloads.isDoneFast(song)
    }

    var body: some View {
        Menu {
            // ① 下载 / 删除下载（不再插 Divider：整块菜单是一张连续卡片）
            if isDownloaded {
                Button(role: .destructive) {
                    downloads.delete(song)
                    Haptics.light()
                } label: {
                    Label("删除下载", systemImage: "trash")
                }
            } else if song.isRemote {
                // 🔴 2026-11-23(四)：item(for:) 是 O(n) 线性扫，换成 O(1) 内存索引。
                if downloads.isActiveFast(song) {
                    Text("下载中…")
                } else {
                    Button { startDownload() } label: {
                        // 🔴 2026-11-09：图标按用户给的图换成自绘 Lucide（文件夹+向下箭头）。
                        //    UIKit Menu 只认 Image，走 LucideMenuImage 转模板图。
                        Label(title: { Text("下载") }, icon: {
                            Image(uiImage: LucideMenuImage.image(.folderDown))
                        })
                    }
                }
            }

            // ② 加入酷狗歌单（未登录直接弹扫码登录，已登录弹账号歌单选择器）
            //    图标 = 唱片（Lucide disc-3）
            Button { addToKugouPlaylist() } label: {
                Label(title: { Text("加入酷狗歌单") }, icon: {
                    Image(uiImage: LucideMenuImage.image(.disc))
                })
            }

            // ③ 下一首播放：插到当前曲目后面，不打断当前播放（playNow 是立刻切歌，语义不同）。
            Button {
                PlayerStore.shared.insertNext([song])
                Haptics.light()
            } label: {
                // 图标 = 列表 + 播放三角（Lucide list-video）
                Label(title: { Text("下一首播放") }, icon: {
                    Image(uiImage: LucideMenuImage.image(.listVideo))
                })
            }

            // ④ 加入播放列表：追加到队列尾部（2026-11-08 用户要求加回，排第四）。
            Button {
                PlayerStore.shared.append([song])
                Haptics.light()
            } label: {
                // 图标 = 列表 + 音符（Lucide list-music）
                Label(title: { Text("加入播放列表") }, icon: {
                    Image(uiImage: LucideMenuImage.image(.listMusic))
                })
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: iconSize, weight: .medium))
                .rotationEffect(.degrees(90))
                .foregroundStyle(tint)
                // 🔴 命中区统一不小于 44×44（歌手页 / 下载列表原本传 32 / 40，太容易点偏）。
                //    44 仍小于封面 50，不会把歌曲行撑高。
                .frame(width: max(buttonSize, 44), height: max(buttonSize, 44))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 🔴 误触修复：菜单下层垫一块垂直加高的透明命中区，吃掉图标周围的点按，
        //    不让它们穿透到整行的播放手势；菜单 label 在上层，照常弹菜单。
        .background(
            // 歌手页 / 下载列表会传更小的 buttonSize（32 / 40），这里给个最小 44×64
            // 兜底，保证所有列表的「更多」周围都有足够大的吞点击区。
            Color.clear
                .frame(width: max(buttonSize, 44), height: max(buttonSize + 20, 64))
                .contentShape(Rectangle())
                .onTapGesture { }
        )
        // 🔴 只有一个酷狗歌单选择器；iOS 15 上链式叠多个 .sheet 只有最后一个生效，
        //    所以音质选择走 confirmationDialog、歌单选择走这一个 sheet，互不冲突。
        .sheet(isPresented: $showKugouPicker) {
            KugouPlaylistPicker(songs: [song], title: "加入酷狗歌单")
        }
        .confirmationDialog("选择下载音质", isPresented: $showQualityPicker, titleVisibility: .visible) {
            // 🔴 2026-11-18：下载音质选择同样移除「至臻母带/至臻2.0」。
            ForEach(MusicQuality.selectableCases) { quality in
                Button(quality.title) {
                    // 🔴 2026-11-16：显式选了音质就要真按这个档位重下。
                    //    download() 原本遇到「已下载」会直接返回旧文件，
                    //    导致「换音质下载」后文件还是原来的 1MB。force 强制重拉。
                    Task { _ = try? await downloads.download(song, quality: quality, force: true) }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    /// 🔴 2026-11-08：唯一的「加入酷狗歌单」入口。
    /// 未登录直接拉起扫码登录；已登录弹酷狗账号歌单选择器。
    private func addToKugouPlaylist() {
        Haptics.light()
        if !kugouAuth.isLoggedIn {
            NotificationCenter.default.post(name: .auroraShowKugouLogin, object: nil)
            return
        }
        // 菜单消失动画期间立刻 present sheet 会弹不出来（项目里踩过），延后一拍。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showKugouPicker = true }
    }

    private func startDownload() {
        Haptics.light()
        if downloads.defaultDownloadQuality == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showQualityPicker = true }
        } else {
            Task { _ = try? await downloads.download(song) }
        }
    }
}

// MARK: - 🔴 2026-11-08 多选「加歌单」→ 加入酷狗账号歌单（所有多选条共用）

/// 多选底部条的「加歌单」按钮。
/// 之前是本地歌单 Menu，一个本地歌单都没有时只弹「还没有歌单」；
/// 现在统一改成把选中的歌加入**酷狗账号歌单**：
/// 未登录 → 拉起扫码登录；已登录 → 弹酷狗歌单选择器。
struct AddSelectedToKugouButton<ButtonContent: View>: View {
    let songs: [Song]
    private let label: () -> ButtonContent

    init(songs: [Song], @ViewBuilder label: @escaping () -> ButtonContent) {
        self.songs = songs
        self.label = label
    }

    @ObservedObject private var kugouAuth = KugouAuth.shared
    @State private var showPicker = false

    var body: some View {
        Button {
            guard !songs.isEmpty else { return }
            Haptics.light()
            if !kugouAuth.isLoggedIn {
                NotificationCenter.default.post(name: .auroraShowKugouLogin, object: nil)
            } else {
                showPicker = true
            }
        } label: { label() }
        .buttonStyle(.plain)
        .sheet(isPresented: $showPicker) {
            KugouPlaylistPicker(songs: songs, title: "加入酷狗账号歌单")
        }
    }
}

/// 让 SongRow 支持 .equatable() —— 列表滚动时只有 song.id / isCurrent / isPlaying / showsCover 变了才重建 Cell。
/// trailing 是 AnyView 不走等式比较（trailing 频繁变化本身就是信号，说明 Cell 应该重建）。
extension SongRow: Equatable {
    static func == (lhs: SongRow, rhs: SongRow) -> Bool {
        // 🔴 2026-11-24(七) 卡顿根因：旧版「传了 onPlay 就一律返回 false」，
        //    歌单页每行都传 onPlay → `.equatable()` 完全失效。播放器状态每刷新
        //    一次 body，所有可见行（封面 / 跑马灯 UIView / 更多菜单）全部重建。
        //    现在改为：调用方显式传 rowToken（编码 index / 多选 / 列表版本 /
        //    排序方式），token 相同即认为闭包未过期 → 允许跳过重建。
        //    没传 token 的旧调用点保持「一律不缓存」，行为不变。
        if lhs.onPlay != nil || rhs.onPlay != nil {
            guard !lhs.rowToken.isEmpty, lhs.rowToken == rhs.rowToken else { return false }
        }
        return lhs.song == rhs.song
        && lhs.isCurrent == rhs.isCurrent
        && lhs.isPlaying == rhs.isPlaying
        && lhs.showsCover == rhs.showsCover
        && lhs.artistFontSize == rhs.artistFontSize
        && lhs.rowToken == rhs.rowToken
    }
}

// MARK: - 歌曲操作菜单

/// 🔴 2026-11-09：用户要求「歌曲列表长按『加入酷狗歌单』移除」。
/// 这本来就是本 modifier 唯一的一项，所以整块 contextMenu / sheet 一起拿掉：
/// 普通歌曲行长按不再弹任何菜单；加酷狗歌单仍走三点竖「更多」。
/// 保留空壳 modifier 是为了不动 8 处 `.songMenu(song)` 调用点；
/// 歌单详情页自己挂的「从歌单移除」contextMenu 不受影响（另外新增了左滑删除）。
struct SongMenu: ViewModifier {
    let song: Song

    func body(content: Content) -> some View {
        content
    }
}

extension View {
    func songMenu(_ song: Song) -> some View {
        modifier(SongMenu(song: song))
    }
}

/// 🔴 2026-11-09：多选选择框统一由「空心圆 / 实心圆对勾」改成**圆角方框**（用户要求）。
/// 4 个列表（歌单 / 专辑 / 酷狗歌单 / 搜索）共用这一个组件，外观与
/// `ImmersiveMultiSelectIcon` 里的小方框保持一致；44×44 是点击区，视觉只有 21×21。
struct MultiSelectCheckbox: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(isSelected ? AppStyle.accent : AppStyle.tertiaryText, lineWidth: 1.6)
                .frame(width: 21, height: 21)
            if isSelected {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(AppStyle.accent)
                    .frame(width: 21, height: 21)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
}

// MARK: - 卡片

struct PlaylistCard: View {
    let playlist: Playlist
    var width: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if width > 0 {
                CoverImage(url: playlist.coverURL,
                           fallbackKeys: [playlist.id],
                           seed: playlist.name,
                           size: width,
                           corner: 10)
            } else {
                // Grid 自适应：正方形封面
                GeometryReader { geo in
                    CoverImage(url: playlist.coverURL,
                               fallbackKeys: [playlist.id],
                               seed: playlist.name,
                               size: geo.size.width,
                               corner: 10)
                }
                .aspectRatio(1, contentMode: .fit)
            }
            Text(playlist.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppStyle.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if playlist.trackCount > 0 {
                Text("\(playlist.trackCount) 首")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }
        }
        .frame(maxWidth: width > 0 ? width : .infinity, alignment: .leading)
    }
}

/// 歌单卡片 + 进入详情。
struct PlaylistLink: View {
    let playlist: Playlist
    var width: CGFloat = 150

    var body: some View {
        NavigationLink {
            PlaylistDetailView(playlist: playlist)
        } label: {
            PlaylistCard(playlist: playlist, width: width)
        }
        .buttonStyle(.plain)
    }
}

struct SimpleCard: View {
    let title: String
    let subtitle: String?
    let url: URL?
    var fallbackKeys: [String] = []
    var size: CGFloat = 60

    var body: some View {
        VStack(spacing: 6) {
            CoverImage(url: url, fallbackKeys: fallbackKeys, seed: title, size: size, corner: size / 2)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(AppStyle.primaryText)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(AppStyle.tertiaryText)
                    .lineLimit(1)
            }
        }
        .frame(width: size + 16)
    }
}

// MARK: - 状态

/// 顶部数据磁贴：图标 + 数字 + 说明，点一下切换下面的分组。
struct StatTile: View {
    let icon: String
    let title: String
    let value: Int
    let tint: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isSelected ? tint : tint.opacity(0.7))
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(isSelected ? 0.18 : 0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text("\(value)")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(AppStyle.primaryText)
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? AppStyle.secondaryText : AppStyle.tertiaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? tint.opacity(0.45) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(AppStyle.tertiaryText)
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AppStyle.secondaryText)
            if let message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.tertiaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

struct LoadingRow: View {
    var body: some View {
        // 🔴 2026-11-10：加载态从「转圈菊花 + 加载中…」换成骨架屏
        //    （灰色占位块 + 一条贯穿的匀速扫光，见 SkeletonViews.swift）。
        //    这里用通用列表骨架，歌单详情 / 搜索页复用同一版式；
        //    推荐 Tab 首屏单独用 FeedSkeleton（按 banner + 入口 + 卡片摆位）。
        ListRowsSkeleton(rows: 5)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
    }
}

// MARK: - 胶囊标签

struct TagChip: View {
    let text: String
    var isSelected: Bool = false
    var action: (() -> Void)?

    var body: some View {
        Group {
            if let action {
                Button(action: action) { content }
            } else {
                content
            }
        }
    }

    private var content: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(isSelected ? AppStyle.onAccent : AppStyle.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? AppStyle.accent : AppStyle.surfaceHigh,
                        in: Capsule())
    }
}

/// 自动换行的胶囊标签流（搜索历史 / 热门搜索用）。
/// iOS 16+ 用 Layout 协议 FlowLayout，iOS 15 fallback 到 LegacyFlowChips。
struct FlowChips: View {
    let items: [String]
    var action: (String) -> Void

    var body: some View {
        if #available(iOS 16.0, *) {
            FlowLayout(spacing: 8) { chips }
        } else {
            LegacyFlowChips(items: items, action: action)
        }
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(items, id: \.self) { item in
            Button {
                Haptics.light()
                action(item)
            } label: {
                Text(item)
                    .font(.system(size: 13))
                    .foregroundStyle(AppStyle.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(AppStyle.surface, in: Capsule())
                    .overlay(Capsule().stroke(AppStyle.stroke, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
        }
    }
}

// FlowLayout 已移到 NavigationCompatibility.swift，iOS 16+ @available 包裹

// MARK: - 全局导航通知

extension Notification.Name {
    /// 外部请求导航到歌手详情页，object = Song
    static let navigateToArtist = Notification.Name("aurora.navigateToArtist")
}

// MARK: - MarqueeText 跑马灯（歌名太长时横向滚动，短则正常显示）

/// 🔴 2026-11-12 第三轮重写：用户要求「长歌名改成横向滚动显示，不要三点」。
/// 旧实现是纯 SwiftUI：GeometryReader + `withAnimation(.linear.repeatForever)`
/// 逐帧改 @State offset，几百行的大歌单里每个可见行都在跑 SwiftUI 动画 ——
/// 与「大歌单很卡 / 上滑抖动」直接冲突，所以一直没有接入。
///
/// 现在改成 **UIKit 层动画**：
///   · 只有 `文字自然宽度 > 容器宽度` 的行才启动，短标题就是一个普通 UILabel；
///   · 滚动用 CoreAnimation 的 transform 补间，不触发 SwiftUI body 重算；
///   · `lineBreakMode = .byClipping` 彻底去掉省略号；
///   · 视图离开层级时停动画，避免后台空转。
///
/// 🔴 2026-11-14 第八轮（当前定稿）：用户要「整段从左边移出，右侧紧跟显示出来，
///    第一个字到初始位置后停 6 秒又继续」。改成**两份同文首尾相接的无缝单向跑马灯**：
///      ① 第一份文字停在左侧原始位置 x=0，完整显示歌名开头，静止 6 秒；
///      ② 两份一起匀速向左移：第一份**整段**移出左边界，第二份紧贴其后从右侧进入，
///         屏幕上始终有文字，没有长时间空白，也没有「从右侧屏外开回来」的回程；
///      ③ 当第二份的第一个字正好到达 x=0（初始位置）时，一轮结束 ——
///         瞬间把整个条带复位到 0（两份文字相同，画面像素级一致，看不出跳变），
///         于是第一个字又停在初始位置，停 6 秒后继续下一轮。
///    方向始终向左、永不倒退；每轮的起点和终点都是「歌名开头左对齐」。
struct MarqueeText: View {
    let text: String
    var size: CGFloat = 15
    var weight: Font.Weight = .medium
    var color: Color = AppStyle.primaryText
    /// 🔴 v3.0.41：短文本时的对齐方式（榜单大卡标题右对齐用）。
    var alignment: Alignment = .leading
    @Environment(\.colorScheme) private var colorScheme

    private var uiFont: UIFont {
        UIFont.systemFont(ofSize: size, weight: {
            switch weight {
            case .bold: return .bold
            case .semibold: return .semibold
            case .medium: return .medium
            case .light: return .light
            default: return .regular
            }
        }())
    }

    var body: some View {
        MarqueeUILabel(text: text,
                       font: uiFont,
                       color: UIColor(color),
                       colorScheme: colorScheme,
                       rightAlign: alignment == .trailing)
            .frame(height: uiFont.lineHeight + 1)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}

private struct MarqueeUILabel: UIViewRepresentable {
    let text: String
    let font: UIFont
    let color: UIColor
    /// 仅用于深浅色切换时让 SwiftUI 重新调用 updateUIView 刷新文字色。
    let colorScheme: ColorScheme
    /// 🔴 v3.0.42：短文本不滚动时右对齐（榜单大卡标题用）。
    var rightAlign: Bool = false

    func makeUIView(context: Context) -> MarqueeLabelView { MarqueeLabelView() }

    func updateUIView(_ uiView: MarqueeLabelView, context: Context) {
        uiView.configure(text: text, font: font, color: color, rightAlign: rightAlign)
    }

    static func dismantleUIView(_ uiView: MarqueeLabelView, coordinator: Void) {
        uiView.stopScroll()
    }
}

private final class MarqueeLabelView: UIView {
    /// 🔴 2026-11-14 第八轮：两份**同文**文字装进同一个条带，动画只作用在条带的
    ///    transform 上（一个动画、一次复位，绝对同步，不会出现两份错位）。
    ///    第 1 份在 x=0，第 2 份在 x = natural + gap（紧跟在右侧）。
    private let strip = UIView()
    private let label = UILabel()
    private let trailing = UILabel()
    private var currentText = ""
    /// 🔴 v3.0.42：短文本不滚动时是否右对齐。
    private var rightAlignWhenIdle = false
    private var scrolling = false
    /// 实测文字自然宽度 / 容器宽度。
    private var naturalWidth: CGFloat = 0
    private var containerWidth: CGFloat = 0
    /// 已启动动画时的尺寸；宽度没变就不重启动画（滚动时 layoutSubviews 会被调很多次）。
    private var startedSize: (CGFloat, CGFloat) = (0, 0)
    /// 每轮的令牌：stopScroll / 重新 configure 时自增，让在途的 completion 与延时失效。
    private var cycleToken: UInt = 0
    /// 第一个字回到初始位置后停 6 秒再继续（用户指定）。
    private let pauseSeconds: TimeInterval = 6.0
    /// 两份文字之间的间隔：够小才算「右侧紧跟」，又不会把两个歌名粘成一串。
    private let gap: CGFloat = 16
    /// 匀速速度（pt/s），四舍五入后不至于长歌名飞快掠过。
    private let speed: CGFloat = 34

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear
        isUserInteractionEnabled = false

        // 🔴 anchorPoint 固定在左上角，之后只改 strip.bounds（不动 frame / center），
        //    就不会和正在跑的 transform 动画打架：父视图 transform 不影响子视图 frame，
        //    改 bounds 也不会重置 transform。这是这版能稳定无缝的关键。
        strip.backgroundColor = .clear
        strip.isUserInteractionEnabled = false
        strip.layer.anchorPoint = CGPoint(x: 0, y: 0)
        strip.layer.position = .zero
        for l in [label, trailing] {
            l.numberOfLines = 1
            l.lineBreakMode = .byClipping   // 🔴 不显示「…」
            l.textAlignment = .left
            l.baselineAdjustment = .alignCenters
            l.isUserInteractionEnabled = false
            strip.addSubview(l)
        }
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, font: UIFont, color: UIColor, rightAlign: Bool = false) {
        label.font = font
        label.textColor = color
        trailing.font = font
        trailing.textColor = color
        if rightAlignWhenIdle != rightAlign {
            rightAlignWhenIdle = rightAlign
            setNeedsLayout()
        }
        if text != currentText {
            currentText = text
            label.text = text
            trailing.text = text
            stopScroll()
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 0 else { return }
        let natural = label.sizeThatFits(
            CGSize(width: CGFloat.greatestFiniteMagnitude, height: h)).width
        naturalWidth = natural
        containerWidth = w
        strip.bounds = CGRect(x: 0, y: 0, width: natural * 2 + gap, height: h)
        // 🔴 v3.0.42：不滚动时可按右对齐摆放第一份文字（滚动时仍从 0 开始）。
        let idle = natural - w <= 2
        let idleX = (idle && rightAlignWhenIdle) ? max(0, w - natural) : 0
        label.frame = CGRect(x: idleX, y: 0, width: natural, height: h)
        trailing.frame = CGRect(x: natural + gap, y: 0, width: natural, height: h)
        // 短标题不超宽：第二份藏起来，否则它会在右边露出半截重复歌名。
        trailing.isHidden = idle
        if !idle {
            startScrollIfNeeded()
        } else {
            stopScroll()
        }
    }

    /// 只有超宽才跑；宽度没变就不重启动画（滚动时 layoutSubviews 会被调很多次）。
    private func startScrollIfNeeded() {
        guard naturalWidth > containerWidth + 2 else { return }
        if scrolling,
           abs(startedSize.0 - naturalWidth) < 0.5,
           abs(startedSize.1 - containerWidth) < 0.5 { return }
        startedSize = (naturalWidth, containerWidth)
        scrolling = true
        cycleToken &+= 1
        strip.layer.removeAllAnimations()
        // 首轮先静止显示歌名开头（不是一上来就有文字从右边走）。
        runCycle(token: cycleToken, natural: naturalWidth, initialDelay: pauseSeconds)
    }

    /// 一轮 = 【第一份首字在 x=0 静止 6 秒】→【整段向左移出左边界，
    ///        第二份紧跟从右侧进入】→【第二份首字到达 x=0】→【瞬间复位，画面不变】
    ///        →【停 6 秒再进下一轮】。
    /// 位移恰好 = natural + gap：此时第一份右边缘 = -gap（整段出左边），
    /// 第二份左边缘 = 0（第一个字正好到初始位置）。两份同文，复位后画面像素级一致。
    private func runCycle(token: UInt, natural: CGFloat, initialDelay: TimeInterval) {
        UIView.performWithoutAnimation { strip.transform = .identity }
        let travel = natural + gap
        // 不截断上限：整段移出必须走完，长歌名只是滚久一点，速度始终匀速。
        let duration = min(max(TimeInterval(travel / speed), 2.0), 20.0)
        UIView.animate(withDuration: duration,
                       delay: initialDelay,
                       options: [.curveLinear],
                       animations: {
            self.strip.transform = CGAffineTransform(translationX: -travel, y: 0)
        }, completion: { [weak self] finished in
            guard let self, finished, self.scrolling, self.cycleToken == token else { return }
            // 第二份第一个字已到初始位置 x=0。两份文字完全相同，
            // 瞬间复位后仍是「歌名开头左对齐」，看不出任何跳变。
            UIView.performWithoutAnimation { self.strip.transform = .identity }
            // 第一个字到初始位置后停 6 秒又继续。
            DispatchQueue.main.asyncAfter(deadline: .now() + self.pauseSeconds) { [weak self] in
                guard let self, self.scrolling, self.cycleToken == token else { return }
                self.runCycle(token: token, natural: natural, initialDelay: 0)
            }
        })
    }

    func stopScroll() {
        guard scrolling else { return }
        scrolling = false
        startedSize = (0, 0)
        cycleToken &+= 1
        strip.layer.removeAllAnimations()
        UIView.performWithoutAnimation { strip.transform = .identity }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            stopScroll()
        } else {
            // 重新入窗（cell 复用 / 页面返回）：系统可能已移除 layer 动画，重启一轮。
            if scrolling { stopScroll() }
            setNeedsLayout()
        }
    }
}

// MARK: - 酷狗音乐品牌登录图标（官方 Logo：蓝底白色圆环 K）

/// 酷狗登录入口专用图标，替代通用 SF Symbol（music.mic.*）。
/// 使用 Assets 里的官方 Logo 图（KugouLogo.imageset，用户提供）。
/// style 仅保留 API 兼容（早期是自绘绿圆话筒的两种样式），现在两种样式渲染相同。
struct KugouLogoIcon: View {
    enum Style { case filled, ring }

    var size: CGFloat = 24
    var style: Style = .filled

    var body: some View {
        Image("KugouLogo")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            // 官方图标本身是方角，圆一点点更贴合 App 内圆角语言
            .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
            .accessibilityLabel("酷狗音乐")
    }
}
