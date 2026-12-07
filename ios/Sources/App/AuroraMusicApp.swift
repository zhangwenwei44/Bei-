import AVFoundation
import SwiftUI

@main
struct AuroraMusicApp: App {
    /// 🔴 必须指向 PlayerStore.shared —— RootView/MainTabs 用单例引用拿 store
    /// （避免 @EnvironmentObject 的整对象订阅把 TabView 树拖进重算风暴）。
    /// 两处必须是同一个实例，environmentObject 注入仍照常供深层视图使用。
    @StateObject private var store = PlayerStore.shared
    @StateObject private var auth = AuthService.shared
    // 🔴 v2.5.50：启动检查更新 —— 检测到新版本弹全屏强制更新浮层（不可关闭）
    @StateObject private var updater = AppUpdater.shared
    // 🔴 v2.9.0：一机一码授权 —— 未激活时在整 App 之上盖授权锁屏
    @StateObject private var license = SessionVault.shared
    // 🔴 v2.5.41：用户要求移除「启动公告」与「免责声明」——App 直接进入主界面。
    /// 🔴 注入 AppDelegate：接管 supportedInterfaceOrientations，配合 OrientationLock
    /// 实现「平时锁竖屏、横屏播放器时强制横屏」。
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// 🔴 v2.6.5：回到前台时再查一次更新 —— 之前只在冷启动查一次，
    /// App 挂在后台期间发布的新版本，回到前台也收不到推送。
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 必须最先装：播放闪退时全靠它把现场写进运行日志
        CrashGuard.install()
        // 🔴 2026-11-20：下载歌曲按字母排序默认关闭。
        // 只在用户没手动改过这个开关时回落到关闭，不覆盖用户自己的选择。
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "aurora.downloadSortUserSet") {
            defaults.set(false, forKey: "aurora.downloadAlphabeticalSort")
        }
        HighRefreshController.shared.install()
        Log.info("启动", "App 启动，版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")), iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        AudioSessionController.activate()
        // 混淆脚本的 JSContext 很占内存，和 AVPlayer 叠加容易触发 jetsam。
        // 收到内存警告就先把缓存丢掉。
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            ScriptSourceRunner.shared.handleMemoryWarning()
        }
        // 预先建好目录，否则「文件」App 里看不到这个文件夹，用户没法往里放音源
        SourceStore.prepareImportDirectory()
        // 首次启动把随包发布的音源装上，用户不用再手动导入
        let installed = BundledSources.installMissing()
        Log.info("启动", "内置音源安装完成，本次装了 \(installed) 个")

        // 🔴 v2.9.6(修正)：导航栏刷实色酷狗淡蓝（挡住上滑内容）+ 去掉系统自带的
        // 底部分隔线（黑线）。页面渐变带顶部是同色纯色块，颜色无缝衔接。
        // 必须在 init 里装，appearance 代理只对之后创建的导航栏生效。
        AppStyle.installNavigationBarAppearance()
        // 🔴 v2.9.32：底部 TabBar 严格对齐酷狗 UI 规范（浅色：纯白底 + #EEEEEE 发丝线，
        // 选中蓝 #1E88F5 / 未选中灰 #8892A0，文字 12px，去掉系统模糊与阴影）。
        AppStyle.installTabBarAppearance()

        // 恢复用户登录态
        if let user = auth.currentUser {
            LibraryStore.shared.switchUser(userId: user)
            Log.info("启动", "恢复用户 \(user) 的数据")
        }

        // 🔴 v3.3.17：Aurora 云账号（Supabase）服务器已下线，不再启动云端会话 / 收藏歌单专辑同步。

        // 🔴 v2.9.8：恢复 Aurora 云账号会话（Supabase），有会话会自动拉取云端收藏/歌单
        // CloudAccount.shared.configure()

        // 🔴 启动即检测音源健康：后台跑，绿点=可用 / 红点=无用，不影响启动速度
        Task { await SourceHealth.shared.checkStale() }

        // 🔴 主线程看门狗：UI 冻住时（点进某页就卡死、连按钮都点不动）
        // 光看日志根本抓不到现场，这个能在日志里直接记下「主线程卡了多久」。
        MainThreadWatchdog.shared.start()
    }

    /// 🔴 2026-11-08：启动 splash —— 系统启动图经常 <1 秒就被撤掉，
    /// 进 App 后再铺一层同样的启动图，满 1 秒淡出（用户要求从 2 秒改成 1 秒）。
    /// 放在 ForceUpdateView overlay 之上（后写的 overlay 在上层）。
    @State private var splashVisible = true

    var body: some Scene {
        WindowGroup {
            // 🔴 不再有启动公告 / 免责声明拦截：直接进主界面。
            RootView()
                .environmentObject(store)
                .environmentObject(auth)
                .preferredColorScheme(ThemeSettings.mode.colorScheme)
                .onAppear {
                    store.bootstrap()
                    // 🔴 2026-11-27：授权改回纯本地 —— 启动后重跑一次本地校验（不发网络请求）。
                    Task { await license.bootstrapAsync() }
                }
                // 🔴 v2.5.50：启动后台查一次版本，有新版 → 全屏强制更新浮层（无关闭按钮）
                .task { await updater.checkForLaunch() }
                .overlay {
                    if updater.forceUpdateActive {
                        ForceUpdateView()
                            .transition(.opacity)
                    }
                }
                // 🔴 2026-11-08：启动图显示 1 秒
                .overlay {
                    if splashVisible {
                        LaunchSplashView()
                            .transition(.opacity)
                            .zIndex(100)
                    }
                }
                // 🔴 2026-11-08：启动图停留 1 秒后淡出（原为 2 秒，用户要求改 1 秒）
                .task {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    withAnimation(.easeOut(duration: 0.35)) { splashVisible = false }
                }
                // 🔴 v2.9.0：授权锁屏 —— 等启动图淡出后再盖，避免遮住启动海报；
                // 强制更新浮层优先级更高（先更新再激活）。
                .overlay {
                    if !splashVisible && !updater.forceUpdateActive && !license.unsealed {
                        LockScreenView()
                            .transition(.opacity)
                            .zIndex(300)
                    }
                }
                // 🔴 v2.6.5：前台回来补一次更新检查（自带 5 分钟节流）
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        Task { await updater.checkOnForeground() }
                        // 🔴 2026-11-27：回前台重检完整性 + 本地授权码（纯离线，不联网）。
                        Task { await license.revalidate() }
                    } else if phase == .background {
                        // 🔴 2026-11-10：退出 / 切后台时把播放头与队列落盘，
                        //    下次冷启动 restoreSession() 恢复列表，点播放从这里继续。
                        store.savePlaybackPosition()
                    }
                }
                // 🔴 2026-11-27：启动后延迟重检（躲过「只在启动时 patch 检测」的改包）。
                .task {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    await license.revalidate()
                    try? await Task.sleep(nanoseconds: 11_000_000_000)
                    await license.revalidate()
                }
        }
    }
}

/// 🔴 v2.6.3：启动 splash 层 —— 与 LaunchScreen.storyboard 同款视觉
/// （蓝色底 + LaunchImage），衔接系统启动图不跳变。
/// 🔴 v2.8.5：改回全屏铺满（scaledToFill + 固定屏幕尺寸 + clipped）——
/// 用户要求海报铺满整个屏幕、不要上下蓝边。之前 v2.8.3 的「挤出屏幕」
/// 其实是 scaledToFill 无尺寸约束导致布局膨胀，这次用 GeometryReader
/// 锁死屏幕尺寸再裁切，视觉与 storyboard 的 aspectFill 完全一致。
private struct LaunchSplashView: View {
    var body: some View {
        ZStack {
            Color(red: 0.291, green: 0.552, blue: 0.983).ignoresSafeArea()
            if let ui = UIImage(named: "LaunchImage") {
                GeometryReader { geo in
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                .ignoresSafeArea()
            }
        }
        .transition(.opacity)
    }
}

enum AudioSessionController {
    static func activate() {
        apply()
        // 蓝牙插拔、A2DP/HFP 切换后系统可能把输出留在扬声器或通话窄带通道，
        // 路由一变就重压一次配置，保证听歌始终走 A2DP。
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                               object: nil,
                                               queue: .main) { _ in
            apply()
        }
        // 🔴 v3.0.11：音频服务被系统重置（来电、系统音频进程重启）后会话对象
        // 虽然还在、但已失活，必须重新配置，否则后续所有播放都静默无声。
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                               object: nil,
                                               queue: .main) { _ in
            Log.warn("播放", "音频服务被系统重置，重新配置会话")
            apply()
        }
    }

    /// 统一的音频会话配置：只走 .playback，允许蓝牙 A2DP 与 AirPlay。
    /// 🔴 v3.0.10：去掉 .mixWithOthers / .duckOthers / .defaultToSpeaker
    /// - .mixWithOthers：允许别的 App 继续占着输出设备，蓝牙耳机被占住时
    ///   本 App 就是「在播但要不到播放头 / 没声音」；独占才能把路由抢回来。
    /// - .defaultToSpeaker：这是 .playAndRecord 专属选项，配在 .playback 上
    ///   部分机型会直接抛 561017449 错误；setCategory 一失败，类别就停在默认
    ///   .soloAmbient，A2DP 根本不会被选中 —— 这正是插了蓝牙却没声音的元凶。
    static func apply() {
        let session = AVAudioSession.sharedInstance()
        do {
            // 🔴 v3.0.12：-50 根因同上，.playback 不允许携带 A2DP/AirPlay 选项（那是
            // .playAndRecord 专属），空 options 即默认支持蓝牙 A2DP / AirPlay。
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true, options: [])
            let route = session.currentRoute.outputs
                .map { "\($0.portType.rawValue)/\($0.portName)" }
                .joined(separator: ",")
            Log.info("播放", "音频会话就绪 outputs=[\(route)]")
        } catch {
            Log.error("播放", "音频会话配置失败：\(error.localizedDescription)")
        }
    }
}
