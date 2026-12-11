import UIKit
import SwiftUI

struct RootView: View {
    /// 🔴 刻意不用 @EnvironmentObject 拿 store：ObservableObject 是**整对象粒度**
    /// 订阅 —— body 里读一下（哪怕只是传引用给子层）就把 RootView 挂到了
    /// PlayerStore 的 objectWillChange 上，播放期间 RootView → MainTabs →
    /// 整棵 TabView 树跟着任何 @Published 变化重算，TabBar 手势被持续打断。
    /// 改用单例引用传递：不建立任何订阅，TabView 树在播放期间结构静止。
    /// 子层各取所需：MiniPlayerOverlay 订 mini/playback，
    /// 播放页（UIKit present 的 UIHostingController）注入 playback/lyricState。
    private var store: PlayerStore { PlayerStore.shared }
    @State private var isPlayerExpanded = false

    var body: some View {
        // 🔴 迷你播放条的挂载点：每个 Tab 的导航栈【外层】（见 MainTabs.tabRoot）。
        //
        // ## 五版血泪史（别再改回去了）
        // 1. ZStack + VStack/Spacer 浮层 → 浮层铺满全屏吃掉 TabBar 触摸
        // 2. 整层 allowsHitTesting(false) → 播放条自己也点不了（继承性）
        // 3. Color.clear 铺满当穿透底板 → Color 在命中区里，照样吃触摸
        // 4. safeAreaInset 套在 TabView【整体】上 → inset 内容被放到 TabView
        //    frame 最底边，而 TabBar 就住在那 → 播放条下坠 + 直接盖住 TabBar
        //    （图4「TabBar 显示不出来」的根因）
        // 5. ✅ 现方案：safeAreaInset 套在每个 Tab 的导航栈外层 —— 这个区域的
        //    底边就是 TabBar 上沿，播放条被布局钉在 TabBar 正上方，
        //    二者结构上不可能重叠，TabBar 由 TabView 正常渲染。
        MainTabs(store: store, isExpanded: $isPlayerExpanded)
            // 🔴 播放页改用 **UIKit 级 present()** 呈现（UIHostingController +
            // modalPresentationStyle=.fullScreen），替代 SwiftUI fullScreenCover。
            //
            // ## 为什么废弃 fullScreenCover（第七版）
            // 横屏播放器需要强制旋转界面（enterLandscape → mask + 强制旋转）。
            // SwiftUI fullScreenCover 的 presentation 容器在强制旋转后命中测试区
            // 不随旋转更新 —— 视觉正常但按钮点不到（实测：返回/收藏/列表全灭，
            // 连换 scene.screen/window bounds 几何钳制都治不好）。
            // UIKit present() 是业界标准横屏播放器方案，旋转与命中测试都由
            // UIKit 正确处理。关闭即销毁 presented VC，同样无 SwiftUI 树残留。
            .onChange(of: isPlayerExpanded) { expanded in
                if expanded {
                    PlayerPresenter.shared.present(
                        rootView: PlayerView(playback: store.playback,
                                             lyricState: store.lyricState,
                                             isExpanded: $isPlayerExpanded)
                            // cover 内容不自动继承呈现方的 environmentObject，显式注入
                            .environmentObject(store)
                    )
                } else {
                    PlayerPresenter.shared.dismiss()
                }
            }
            .onAppear {
                // 极小概率：启动即处于展开态（如进程被杀后恢复），补齐呈现
                if isPlayerExpanded {
                    PlayerPresenter.shared.present(
                        rootView: PlayerView(playback: store.playback,
                                             lyricState: store.lyricState,
                                             isExpanded: $isPlayerExpanded)
                            .environmentObject(store)
                    )
                }
            }
    }
}

/// 播放页的 UIKit 呈现器（RootView 私有）。
///
/// 🔴 主窗口按「bounds == screen 尺寸」过滤：设备上的第三方注入悬浮窗
/// （如网速悬浮球）会创建自己的 UIWindow 且可能成为 key window，
/// 绝不能拿它的 rootViewController 来 present。
final class PlayerPresenter {
    static let shared = PlayerPresenter()
    private weak var currentVC: UIViewController?
    private init() {}

    /// 尺寸等于物理屏幕的主窗口（过滤注入悬浮窗）。
    private var mainWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { w in
                let s = w.screen.bounds
                return w.bounds.width > 0
                    && abs(w.bounds.width - s.width) < 1
                    && abs(w.bounds.height - s.height) < 1
            }
    }

    private var rootViewController: UIViewController? {
        mainWindow?.rootViewController
    }

    /// 泛型入口：接受任意 SwiftUI 根视图（.environmentObject 会擦成不透明类型，
    /// 不能用 UIHostingController<PlayerView> 的具体泛型收编）。
    func present<Content: View>(rootView: Content) {
        guard currentVC == nil, let root = rootViewController,
              root.presentedViewController == nil else { return }
        let vc = PlayerHostingController(rootView: rootView)
        vc.modalPresentationStyle = .fullScreen
        vc.modalTransitionStyle = .coverVertical
        // 🔴 2026-11-10：播放页顶栏按钮恒为白色，状态栏时间/信号/电量也要白色。
        //    fullScreen 呈现默认仍由 presenting VC 管状态栏，显式接管才生效。
        //    ⚠️ 不走 .preferredColorScheme(.dark)：那会把整页 dynamic 色、
        //    confirmationDialog / 分享 sheet 一起切成深色，改动面太大。
        vc.modalPresentationCapturesStatusBarAppearance = true
        currentVC = vc
        root.present(vc, animated: true, completion: nil)
    }

    func dismiss() {
        guard let vc = currentVC else { return }
        currentVC = nil
        vc.dismiss(animated: true, completion: nil)
    }
}

/// 🔴 2026-11-22：酷狗扫码登录页的 UIKit 呈现器。
///
/// 为什么不用 SwiftUI `.sheet(isPresented:)`：登录入口遍布各 Tab 和播放页，
/// 播放页是 UIKit 全屏 present 的，盖在 TabView 上 —— 挂在 TabView 上的 sheet
/// 在播放页展开时弹不出来，且 Bool 状态卡在 true 后所有入口失效（用户反馈）。
/// 这里直接 present 到当前最顶层 VC（可能是播放页），每次都是新的 present，
/// 并用 currentVC 去重，避免重复点击叠出多个登录页。
final class KugouLoginPresenter {
    static let shared = KugouLoginPresenter()
    private weak var currentVC: UIViewController?
    private init() {}

    private var mainWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { w in
                let s = w.screen.bounds
                return w.bounds.width > 0
                    && abs(w.bounds.width - s.width) < 1
                    && abs(w.bounds.height - s.height) < 1
            }
    }

    func present() {
        // 已经有一个登录页在显示（含正在被 present 的）→ 不重复弹
        if let vc = currentVC, vc.presentingViewController != nil { return }
        guard let root = mainWindow?.rootViewController else { return }
        // 走到最顶层：播放页展开时 topmost 是 PlayerHostingController。
        var top = root
        while let presented = top.presentedViewController { top = presented }
        // 若 top 本身已经在 present（转场中），延后一拍再试，避免 present 失败。
        guard top.presentedViewController == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.present()
            }
            return
        }
        let host = UIHostingController(rootView: KugouLoginSheet())
        host.modalPresentationStyle = .pageSheet
        currentVC = host
        top.present(host, animated: true, completion: nil)
    }
}

/// 🔴 2026-12-06：全局提示弹窗的 UIKit 呈现器（下载关闭 / 无可用音源等）。
///
/// 不能用挂在 TabView 上的 SwiftUI `.alert`：播放页是 UIKit 全屏 present 盖在
/// TabView 之上，根节点的 alert 被遮住弹不出来（与登录 sheet 同一类问题）。
/// 这里直接走到最顶层 VC 弹 `UIAlertController`，播放页展开时也能盖在上面。
final class NoticePresenter {
    static let shared = NoticePresenter()
    private weak var currentAlert: UIViewController?
    private init() {}

    private var mainWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { w in
                let s = w.screen.bounds
                return w.bounds.width > 0
                    && abs(w.bounds.width - s.width) < 1
                    && abs(w.bounds.height - s.height) < 1
            }
    }

    func showDownloadDisabled() {
        show(title: "提示", message: "本应用不提供下载")
    }

    func showNoUsableSource() {
        show(title: "无法播放", message: "暂无可用音源，请先在设置里添加音源")
    }

    func show(title: String, message: String) {
        // 已经有一个提示在显示 → 不重复叠。
        if let alert = currentAlert, alert.presentingViewController != nil { return }
        guard let root = mainWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        // top 正在转场（presented 非空）→ 延后一拍再试。
        guard top.presentedViewController == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NoticePresenter.shared.show(title: title, message: message) }
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
        currentAlert = alert
        top.present(alert, animated: true, completion: nil)
    }
}

/// 🔴 2026-11-22(六)：从播放页「歌手名」进入歌手主页的呈现器。
///
/// 播放页本身是 UIKit 全屏 present 的（盖在 TabView 上），SwiftUI sheet / NavigationLink
/// 都挂在被遮住的 TabView 栈里，推出来看不见。这里直接用 UIKit present 到最顶层 VC，
/// 并套一层 `UINavigationController` —— `ArtistDetailView` 的大图浮层 / 吸顶头依赖 nav.view。
/// 歌手主页自带「返回」按钮调 `dismiss()`，模态弹出时正好关闭整个 nav。
final class ArtistPagePresenter {
    static let shared = ArtistPagePresenter()
    private weak var currentNav: UINavigationController?
    private init() {}

    private var mainWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { w in
                let s = w.screen.bounds
                return w.bounds.width > 0
                    && abs(w.bounds.width - s.width) < 1
                    && abs(w.bounds.height - s.height) < 1
            }
    }

    func present(artist: Artist) {
        // 已有一个歌手页在显示（含转场中）→ 不重复叠
        if let nav = currentNav, nav.presentingViewController != nil { return }
        guard let root = mainWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        guard top.presentedViewController == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.present(artist: artist)
            }
            return
        }
        let host = UIHostingController(rootView:
            ArtistDetailView(artist: artist, onModalDismiss: { [weak self] in self?.dismiss() })
                .environmentObject(PlayerStore.shared))
        let nav = UINavigationController(rootViewController: host)
        // 🔴 不能隐藏 nav bar —— ArtistDetailView 的返回按钮 / 更多按钮走 toolbar，
        //    大图浮层也用 `insertSubview(_:belowSubview: nav.navigationBar)` 定位。
        //    它自己已 .navigationBarBackButtonHidden + 透明背景，这里保持 nav bar 即可。
        nav.modalPresentationStyle = .fullScreen
        currentNav = nav
        top.present(nav, animated: true, completion: nil)
    }

    /// 🔴 2026-11-22(日)：歌手页由 UIKit `present()` 弹出，SwiftUI 的
    ///    `@Environment(\.dismiss)` 在这里是 no-op（presenter 不是 SwiftUI 管的），
    ///    所以返回按钮必须走这里直接 `dismiss(animated:)`，否则「返回按不到/按了没反应」。
    func dismiss() {
        guard let nav = currentNav else { return }
        currentNav = nil
        nav.dismiss(animated: true, completion: nil)
    }
}

/// 🔴 v2.6.4：播放页容器 —— 横屏播放器时隐藏系统 home 指示条（底部那条白杠）。
///
/// 为什么不用 `UIApplication.shared.isHomeIndicatorAutoHidden`：现代 iOS 由
/// **UIViewController 的 prefersHomeIndicatorAutoHidden** 决定，全局属性不生效。
/// 这里动态读 OrientationLock —— 进横屏为 true、退横屏自动恢复。
final class PlayerHostingController<Content: View>: UIHostingController<Content> {
    override var prefersHomeIndicatorAutoHidden: Bool {
        OrientationLock.shared.isLandscapePlayer
    }

    /// 🔴 2026-11-10：沉浸式封面主题的顶栏是亮色封面（返回 / 主题 / 切页按钮全白），
    ///    系统状态栏默认黑字几乎看不见 —— 统一改成 `.lightContent`（白字白图标），
    ///    与顶栏按钮同色。只作用于这个 present 出来的播放页 VC，dismiss 后
    ///    主界面状态栏自动回到系统默认，不影响任何其它页面。
    ///    ⚠️ 不能用 SwiftUI 的 `preferredColorScheme(.dark)`：那会连带把
    ///    AppStyle 的 dynamic 色、confirmationDialog、分享 sheet 全切成深色。
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 呈现动画结束后再刷一次，避免 SwiftUI 首帧把状态栏样式盖回 .default。
        setNeedsStatusBarAppearanceUpdate()
    }
}

/// 主 Tab 容器 —— 刻意不订阅 PlayerStore（store 仅作构造参数传递），
/// 避免播放进度高频更新引发整树重算。
private struct MainTabs: View {
    /// 仅用于把 store 传给各 Tab 的播放条 —— body 不读它的属性，不建立订阅。
    private let store: PlayerStore
    @Binding var isExpanded: Bool

    @State private var tab: Tab = .discover

    init(store: PlayerStore, isExpanded: Binding<Bool>) {
        self.store = store
        self._isExpanded = isExpanded
    }

    fileprivate enum Tab: Hashable {
        case discover, search, library, profile
    }

    var body: some View {
        TabView(selection: $tab) {
            tabRoot(DiscoverView())
                // 🔴 v2.9.31：四个 tab 图标全部自绘，共用同一 renderTabIcon 渲染器
                //   （28pt 画布 / 2pt 内边距 / 线宽 2.4），显示尺寸与线宽绝对一致，
                //   彻底解决「又大又小」。均 template 跟随 tab 选中色（蓝/灰）。
                .tabItem { Label { Text("主页") } icon: { HomeTabIcon() } }.tag(Tab.discover)
            tabRoot(SearchView())
                .tabItem { Label { Text("搜索") } icon: { SearchTabIcon() } }.tag(Tab.search)
            tabRoot(LibraryView())
                .tabItem { Label { Text("我的音乐") } icon: { MyMusicTabIcon() } }.tag(Tab.library)
            tabRoot(ProfileView())
                .tabItem { Label { Text("设置") } icon: { GearTabIcon() } }.tag(Tab.profile)
        }
        // 键盘弹出时不抬 TabBar/播放条（搜索页打字时保持原位，与旧版行为一致）
        .ignoresSafeArea(.keyboard)
        // 🔴 2026-11-22：登录页改用 UIKit 级 present 到最顶层 VC。
        //    旧实现是挂在 TabView 上的 `.sheet(isPresented: $showKugouLogin)`：
        //    播放页是 UIKit 全屏 present，盖在 TabView 之上 → 播放页里点收藏时
        //    登录 sheet 弹不出来，且 showKugouLogin 卡在 true → 之后所有登录入口失效。
        //    presenter 每次都真正 present 到当前 topmost（播放页或 TabView），不会卡死。
        .onReceive(NotificationCenter.default.publisher(for: .auroraShowKugouLogin)) { _ in
            KugouLoginPresenter.shared.present()
        }
        .onReceive(NotificationCenter.default.publisher(for: .auroraDownloadDisabled)) { _ in
            NoticePresenter.shared.showDownloadDisabled()
        }
        .onReceive(NotificationCenter.default.publisher(for: .auroraNoUsableSource)) { _ in
            NoticePresenter.shared.showNoUsableSource()
        }
        .tint(AppStyle.tabBarSelected)
        // 🔴 头像兜底：已登录但本地没存头像的存量用户（二维码登录响应没给、
        // 或旧版本登录的），启动时走 usercenter 补拉一次。失败静默，不影响使用。
        .task {
            let auth = KugouAuth.shared
            if auth.isLoggedIn, !auth.needsRelogin, auth.avatarURL == nil {
                await KugouClient.shared.fetchMyInfo()
            }
        }
    }

    /// 🔴 每个 Tab 的根容器：导航栈【外层】套 safeAreaInset。
    ///
    /// Tab 内容区的 bottom 安全区天然到 TabBar 上沿为止，所以播放条被布局
    /// 钉在 TabBar 正上方（底边贴住 TabBar 上沿）—— 不需要任何手动高度
    /// 计算 / allowsHitTesting 花招，命中测试由布局结构保证。
    /// 挂在导航栈外层还意味着 push 进二级页后播放条依然常驻。
    private func tabRoot<Content: View>(_ content: Content) -> some View {
        CompatNavigationStack { content }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MiniPlayerOverlay(store: store, isExpanded: $isExpanded)
            }
    }
}

/// 迷你播放条 —— 每个 Tab 导航栈外层的 bottom safeAreaInset 内容，不是浮层。
///
/// ## 为什么不用 ZStack 浮层（前三次都失败了）
///
/// 1. `VStack { Spacer(); MiniPlayer }` → 该层撑满全屏，吃掉 TabBar 的触摸。
/// 2. 整层 `.allowsHitTesting(false)` → 播放条也点不进去。
///    SwiftUI 的 allowsHitTesting 是**继承**的：父级 false 会连子级一起禁，
///    子级设 true 覆盖不了。
/// 3. `Color.clear.frame(铺满)` 当"命中穿透底板" → Color 虽透明，
///    但 frame 铺满后它自身就在命中测试区里，照样吃掉全屏触摸。
///
/// 三次都是「让浮层不吃触摸」，但浮层的布局始终铺满屏幕。
///
/// ## 第四次的错法（也别再犯）
///
/// `safeAreaInset` 套在 TabView **整体**上 —— inset 内容被放到 TabView frame
/// 的最底边，而 TabBar 就住在那里 → 播放条下坠盖住 TabBar。
///
/// ## 现在的方案：挂对宿主
///
/// safeAreaInset 套在【每个 Tab 的导航栈外层】（MainTabs.tabRoot）。
/// Tab 内容区的 bottom 安全区天然到 TabBar 上沿为止，播放条被布局钉在
/// TabBar 正上方 —— 结构上不可能重叠，命中测试由布局保证。
private struct MiniPlayerOverlay: View {
    /// 🔴 只订阅 MiniPlayerState，不订阅整个 PlayerStore。
    ///
    /// 根因：PlayerStore 里 `currentLyricIndex` 在播放时以 4fps 变化
    /// （歌词逐行高亮）。一旦订阅整个 PlayerStore，播放条每秒重算 4 次。
    @ObservedObject private var mini: MiniPlayerState
    /// 播放进度：进度条自己订阅，不经过 PlayerStore。
    @ObservedObject private var playback: PlaybackProgress
    /// 仅用于派发用户操作（toggle/step/seek），不参与 body 依赖。
    private let store: PlayerStore

    @Binding var isExpanded: Bool
    /// 🔴 2026-11-12：排序弹窗打开期间收起播放条，避免压住弹窗最后一项。
    @State private var sortSheetPresented = false
    /// 🔴 2026-11-16：下载页「多选」编辑态要露出底部的「全选 / 删除已选」条，
    ///    播放条挂在导航栈外层、层级更高会整条盖住它 → 编辑期间同样收起。
    @State private var editingSuppressed = false

    init(store: PlayerStore, isExpanded: Binding<Bool>) {
        self.store = store
        self.mini = store.mini
        self.playback = store.playback
        self._isExpanded = isExpanded
    }

    var body: some View {
        VStack(spacing: 0) {
            if mini.isVisible && !sortSheetPresented && !editingSuppressed {
                MiniPlayer(mini: mini, playback: playback, store: store, isExpanded: $isExpanded)
                    .padding(.horizontal, 10)
                    // 🔴 底边贴住 TabBar 上沿（用户明确要求的形态）。
                    // 不要再垫 padding —— 垫了就是"悬浮偏高"，用户已纠正过一次。
                    .padding(.bottom, 0)
                    .id("mini-player")
            }
        }
        // 🔴 不加全宽材质背板：播放条自己是圆角胶囊 + ultraThinMaterial，
        // 外面再糊一条全宽色带会把它变成一根"粗条"（也盖住 TabBar 上沿的层次）。
        // 隐藏时 VStack 高度为 0，inset 自动消失。
        // 播放页由 RootView 的 fullScreenCover 呈现（见 RootView.body）。
        .onReceive(NotificationCenter.default.publisher(for: .auroraPlaylistSortSheetVisibility)) { note in
            let presented = (note.userInfo?["presented"] as? Bool) ?? false
            if sortSheetPresented != presented {
                withAnimation(.easeInOut(duration: 0.2)) { sortSheetPresented = presented }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .auroraMiniPlayerSuppressed)) { note in
            let suppressed = (note.userInfo?["suppressed"] as? Bool) ?? false
            if editingSuppressed != suppressed {
                withAnimation(.easeInOut(duration: 0.2)) { editingSuppressed = suppressed }
            }
        }
        // 🔴 2026-11-13：这里原来还挂了一份 `.queueSheet()`，与播放页那份共用
        //    同一个 isPresented → 一次点击驱动两个 sheet 同时 present。
        //    iOS 27.0.1 上正是它造成「打开播放列表卡死 → 整页退回推荐页」。
        //    全 App 只保留播放页（PlayerView）上的那一份；队列入口也全在播放页内，
        //    迷你播放条层级不需要再弹一次。
    }
}

// MARK: - 迷你播放条

struct MiniPlayer: View {
    /// 🔴 3.0.0：订阅下载状态，已下载歌曲在迷你条也能显示「本地」标签。
    @ObservedObject private var downloads = DownloadManager.shared
    /// 🔴 低频状态走 mini，高频进度走 playback —— 不订阅整个 PlayerStore。
    /// 只要 body 里还读任何一个 PlayerStore 的高频属性（如 currentLyricIndex 4fps），
    /// 整个播放条就会跟着每秒重算 4 次。
    @ObservedObject var mini: MiniPlayerState
    /// 进度条专用的高频订阅对象 —— 见 PlaybackProgress 文档。
    @ObservedObject var playback: PlaybackProgress
    /// 仅用于派发用户操作（toggle/step），不参与 body 依赖。
    let store: PlayerStore
    @Binding var isExpanded: Bool

    var body: some View {
        HStack(spacing: 10) {
            // 🔴 2026-11-22(日)：把封面+文字区做成**显式 Button**，点这里必然进播放页。
            //    原先整个 HStack 挂 .onTapGesture，但内部 Button（播放/下一首）+ DragGesture
            //    会抢走点击，实测「点播放条进不去播放页」。显式 Button 的命中优先级最高。
            Button { expand() } label: {
                HStack(spacing: 10) {
                    CoverImage(url: mini.song?.artworkURL,
                               fallbackKeys: mini.song?.coverFallbackKeys ?? [],
                               seed: "\(mini.song?.artist ?? "")-\(mini.song?.title ?? "")",
                               size: 40,
                               corner: 5,
                               retainPreviousOnUpdate: true)

                    VStack(alignment: .leading, spacing: 2) {
                        // 第一行：歌曲名跑马灯；第二行：歌手名 + 紧跟其后的标签。
                        MarqueeText(text: mini.song?.title ?? "",
                                    size: 14,
                                    weight: .medium,
                                    color: AppStyle.primaryText)
                        HStack(spacing: 6) {
                            // 🔴 2026-11-22(日)：标签要**紧跟歌手名**，不能被推到最右边。
                            //    用普通 Text（按内容 hug）而不是 MarqueeText（.frame(maxWidth:.infinity)
                            //    会吃满剩余宽度把标签顶走）。歌手名本身单行即可。
                            Text(mini.song?.artist ?? "")
                                .font(.system(size: 11))
                                .foregroundStyle(AppStyle.secondaryText)
                                .lineLimit(1)
                            // 🔴 2026-11-22(日)：按用户要求移除迷你条 VIP 标签。
                            // 🔴 2026-11-22：迷你条音源标签（跟歌手名同色）。
                            if !mini.sourceName.isEmpty {
                                SourceTag(title: mini.sourceName, textColor: AppStyle.secondaryText)
                                    .fixedSize()
                            }
                            // 🔴 3.0.0：已下载的歌曲在歌手名后面补「本地」标签。
                            if let song = mini.song,
                               song.source == .local || downloads.item(for: song)?.isDone == true {
                                LocalTag().fixedSize()
                            }
                            // 已下载 / 本地歌曲的 qualityName 本身就是「本地」，上面已画 LocalTag，
                            // 再画 QualityTag 会出现「本地 本地」两个标签。这里只保留一个。
                            if !mini.qualityName.isEmpty && mini.qualityName != "本地" {
                                QualityTag(title: mini.qualityName, tint: AppStyle.secondaryText)
                                    .fixedSize()
                            }
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            if mini.isLoading {
                ProgressView()
                    .tint(AppStyle.accent)
                    .frame(width: 26, height: 26)
            } else {
                Button {
                    store.toggle()
                } label: {
                    Image(systemName: mini.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(AppStyle.primaryText)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
            }

            Button {
                store.step(1)
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(AppStyle.secondaryText)
                    .frame(width: 30, height: 36)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        // 🔴 进度条独立成子视图：播放时只重绘这 2pt 小条，
        // 不重建整个 MiniPlayer（material 背景 / CoverImage / 按钮都不动）→ 降低主线程负载
        .overlay(alignment: .bottom) {
            MiniPlayerProgressBar(playback: playback)
        }
        // 🔴 关键：clipShape 必须写在进度条 overlay 【之后】。
        //
        // SwiftUI 的 clipShape 只裁剪它【之前】的内容，之后的 overlay 不受裁剪。
        // 之前顺序是 clipShape → overlay(进度条)，进度条是全宽 GeometryReader，
        // 左右两端直接伸出圆角矩形（图2 的根因）。
        // 现在顺序是 overlay(进度条) → clipShape → overlay(描边)：
        // 进度条先画进视图层级，再被圆角整体裁住，描边最后画在裁剪结果之上。
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(AppStyle.stroke, lineWidth: 1)
        )
        // 浮在 TabBar 之上，给一点投影把层次拉开
        .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
        // 🔴 hitTest 区域严格限制在圆角矩形内，超出的地方（比如 TabBar）不拦截
        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .onTapGesture { expand() }
        .gesture(
            DragGesture(minimumDistance: 8)
                .onEnded { value in
                    if abs(value.translation.height) > 24, value.translation.height < 0 { expand() }
                }
        )
    }

    private func expand() {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { isExpanded = true }
    }
}

/// MiniPlayer 底部 2pt 进度条 —— 独立订阅 PlaybackProgress，播放时只重绘它自己，
/// 避免每 0.5s 把整个 MiniPlayer（material/封面/按钮）全部重建。
/// 🔴 订阅 progress 而非 PlayerStore：后者每 0.5s 变一次 currentTime，
/// 会连带触发四个主页面的整树重算（TabBar 卡死的根因）。
private struct MiniPlayerProgressBar: View {
    /// 进度实例由 PlayerStore 持有并注入 —— 与播放页共用同一份状态。
    /// 🔴 订阅 progress 而非 PlayerStore：后者每 0.5s 变一次 currentTime，
    /// 会连带触发四个主页面的整树重算（TabBar 卡死的根因）。
    /// （曾经这里还有一个从 environment 拿 store 的死订阅，从未读过却把
    ///  整个 PlayerStore 订了个遍 —— 已删。）
    @ObservedObject var playback: PlaybackProgress

    var body: some View {
        GeometryReader { geo in
            Capsule()
                .fill(AppStyle.accent)
                .frame(width: geo.size.width * max(0, min(1, playback.progress)), height: 2)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}


// MARK: - 底栏图标（来自 Lucide，见 LucideTabIcons.swift）

// 🔴 四个 tab 图标（HomeTabIcon / SearchTabIcon / MyMusicTabIcon / GearTabIcon）
// 及其统一渲染器 renderTabIcon 已迁移到 LucideTabIcons.swift，
// 由 lucide_to_swift.py 从 lucide-icons 仓库生成（house / search / list-music / settings）。
// 本文件仅引用这些结构体（见下方 TabView 的 .tabItem）。
