import AVFoundation
import MediaPlayer
import Network
import SwiftUI
import UIKit

/// 播放核心：队列、在线地址解析、歌词、锁屏控制、历史。
final class PlayerStore: ObservableObject {
    // MARK: 队列

    @Published private(set) var queue: [Song] = [] {
        didSet {
            mini.song = current
            scheduleSessionSave()
            syncQueueSnapshot()
        }
    }
    // 🔴 currentIndex 变化即代表「换歌」，同步给迷你播放条。
    // 覆盖所有场景：play / step / 上一首下一首 / 随机播放 / 队列去重。
    @Published private(set) var currentIndex: Int = -1 {
        didSet {
            if currentIndex != oldValue {
                mini.song = current
                // 🔴 2026-11-11：歌单「按播放量高–低 / 低–高排序」的本地播放次数。
                //    切歌即记一次；PlayCountTracker 内部只做内存自增 + 1s 去抖写盘，
                //    绝不在 didSet 里同步写 UserDefaults（主线程卡顿红线）。
                if let song = current { PlayCountTracker.shared.record(song.id) }
            }
            scheduleSessionSave()
            syncQueueSnapshot()
        }
    }
    @Published var queueID: String? = nil { didSet { scheduleSessionSave() } }
    /// 🔴 2026-11-15 第十六轮：播放队列的「来源名称」（歌单名 / 推荐板块名 / 歌手名）。
    ///    播放列表来源行不再写死「来自：播放队列」，而是显示这个名字。
    @Published var queueTitle: String? = nil {
        didSet { scheduleSessionSave(); syncQueueSnapshot() }
    }

    /// 设置队列来源。只在「整批替换队列」的入口调用；
    /// 队列内切歌 / 插队 / 追加都不要调，来源应保持不变。
    func setQueueOrigin(id: String?, title: String?) {
        queueID = id
        queueTitle = title
    }
    @Published var mode: PlaybackMode = .order {
        didSet { scheduleSessionSave(); syncQueueSnapshot() }
    }

    // MARK: - 播放会话记忆（2026-11-10：退出 App 再进来继续上次的播放列表）
    private enum SessionKey {
        static let queue = "aurora.session.queue"
        static let index = "aurora.session.index"
        static let mode = "aurora.session.mode"
        static let queueID = "aurora.session.queueID"
        static let queueTitle = "aurora.session.queueTitle"
        static let position = "aurora.session.position"
    }
    /// 队列 / 索引 / 模式变化很密集（append、insertNext、拖动排序…），
    /// 用 0.6s 去抖，避免每次 didSet 都把整份 JSON 写进 UserDefaults。
    private var sessionSaveWork: DispatchWorkItem?
    /// 恢复后首次播放要跳回的进度；只对恢复时那首歌生效，切歌不会误跳。
    private var pendingResumeTime: Double = 0
    private var pendingResumeSongID: String?

    // MARK: 播放状态
    //
    // 🔴 isPlaying / isLoading / sourceName 带 didSet 同步到 mini（迷你播放条的独立状态）。
    // 用 didSet 而不是手动调用 syncMiniState()，是为了覆盖所有赋值点
    // （播放/暂停/解析完成/切歌/换源都有赋值，漏一处就表现为播放条状态不更新）。
    @Published private(set) var isPlaying = false {
        didSet {
            if isPlaying != oldValue { mini.isPlaying = isPlaying }
            syncQueueSnapshot()
        }
    }
    @Published private(set) var isLoading = false {
        didSet { if isLoading != oldValue { mini.isLoading = isLoading } }
    }
    /// 播放中缓冲等待（有 URL 但还没足够数据开始播/继续播）。
    /// 和 isLoading 区别：isLoading = 解析 URL，isBuffering = AVPlayer 在等网络数据。
    @Published private(set) var isBuffering = false
    @Published private(set) var playbackError: String?
    @Published private(set) var sourceName: String = "" {
        didSet { if sourceName != oldValue { mini.sourceName = sourceName } }
    }
    @Published private(set) var bitrateLabel: String = "" {
        didSet { if bitrateLabel != oldValue { mini.qualityName = bitrateLabel } }
    }

    // MARK: 高频播放进度（已拆到独立对象，避免拖慢四个主页面）

    /// 播放进度独立成对象 —— currentTime 每 0.5s 变一次，
    /// 若与队列/收藏挤在同一个 PlayerStore 里，四个主页面会跟着整树重算（TabBar 卡死）。
    /// 详见 PlaybackProgress 的文档注释。
    let playback = PlaybackProgress()

    /// 兼容旧调用点：内部逻辑仍可用 `store.currentTime` 读取。
    /// 🔴 注意这些是**转发计算属性**，本身不触发 SwiftUI 订阅 ——
    /// 需要 0.5s 级刷新的 UI 必须订阅 `store.playback`，而不是 PlayerStore。
    var currentTime: Double { playback.currentTime }
    var duration: Double { playback.duration }
    var bufferedFraction: Double { playback.bufferedFraction }
    var progress: Double { playback.progress }

    /// 🔴 卡拉OK逐字专用：实时精确播放头（直接读 AVPlayer，完全绕开 0.25s
    /// 时间观察器与 @Published 发布链路的延迟）。KaraokeLine 在 TimelineView
    /// 每帧读它，填充位置与实际唱到的字严格同步 —— 「逐字跟不上」的根治方案。
    /// 暂停时 AVPlayer 播放头静止 → 逐字填充自然冻结，无需额外状态。
    /// 每帧读 1-4 次 currentTime() 开销可忽略（微秒级属性读取）。
    var preciseTime: Double {
        let t = player.currentTime().seconds
        return (t.isFinite && t >= 0) ? t : playback.currentTime
    }

    // MARK: - 歌词时间校准（v2.5.39）

    /// 歌词整体微调（秒）：正数 = 歌词**延后**显示，负数 = **提前**。
    /// 不同音源下发的 LRC 时间戳可能整首偏早/偏晚，用户可在播放页「更多」里校准。
    /// 持久化到 UserDefaults，跨会话保留。
    var lyricOffsetSeconds: Double {
        get { UserDefaults.standard.double(forKey: "aurora.lyricOffsetSeconds") }
        set {
            UserDefaults.standard.set(newValue, forKey: "aurora.lyricOffsetSeconds")
            refreshLyric()
        }
    }

    func adjustLyricOffset(by delta: Double) {
        // 限制在 ±3s，避免误触把歌词推得太离谱
        let next = min(3, max(-3, lyricOffsetSeconds + delta))
        lyricOffsetSeconds = next
    }

    func resetLyricOffset() { lyricOffsetSeconds = 0 }

    /// 🔴 匹配歌词行/驱动卡拉OK填充统一使用的"歌词时间" = 实时播放头 − 用户微调。
    /// 延后 0.5s 时，同一句歌词要在播放头多走 0.5s 后才高亮/开始填充。
    var lyricDisplayTime: Double {
        // seek 未落到目标前用目标时间，避免逐字填充被旧播放头拖回去。
        let base = lyricSeekTarget ?? preciseTime
        return base - lyricOffsetSeconds
    }

    /// 迷你播放条专用状态 —— 第二个高频隔离对象。
    ///
    /// 🔴 为什么还需要它：只拆 currentTime 是不够的。PlayerStore 里还有
    /// `currentLyricIndex` 在播放时以 **4fps** 变化（歌词逐行高亮，refreshLyric 每次
    /// 扫一遍歌词表）。只要 MiniPlayerLayer 用 @EnvironmentObject 订阅了整个
    /// PlayerStore，这 4fps 就会把浮层每秒重算 4 次 —— 表现为
    /// 「播放时底部 TabBar 点不动，暂停就能点」（暂停后歌词不再刷新，重算停止）。
    ///
    /// 这里只暴露浮层真正需要的低频状态（切歌/播放暂停时才变），
    /// 与 PlaybackProgress 一起构成完整的隔离层。
    let mini = MiniPlayerState()

    /// 歌词高亮行 —— 第三个高频隔离对象。
    ///
    /// 🔴 currentLyricIndex 之前是 PlayerStore 的 @Published —— ObservableObject
    /// 是**整对象粒度**通知，它一变，所有订阅 PlayerStore 的视图（RootView →
    /// 整棵 TabView 树、四个主页面）全部 4fps 重建，UITabBar 手势识别被持续
    /// 打断（「关闭播放页后 TabBar 点不动，暂停就能点」的根因）。
    /// 拆出来后只有播放页的歌词视图订阅它。详见 LyricState 文档。
    let lyricState = LyricState()

    /// 🔴 2026-11-20：seek 期间用目标时间锁住歌词高亮与逐字填充，
    /// 防止 AVPlayer 异步 seek 未完成时 10fps 观察器把旧播放头时间重新写回。
    private var lyricSeekTarget: Double?
    private var lyricSeekDeadline: Date?
    private var seekSerial: UInt64 = 0

    /// 兼容旧读取点：内部逻辑仍可用 `store.currentLyricIndex`。
    /// 🔴 转发计算属性，不触发 PlayerStore 的订阅刷新 ——
    /// 需要跟着歌词高亮刷新的 UI 必须订阅 `store.lyricState`。
    var currentLyricIndex: Int? { lyricState.currentIndex }

    /// 全局单例 —— RootView / App 用它取实例。
    /// 🔴 存在的意义：RootView 若用 @EnvironmentObject 拿 store，body 里读一下
    /// 就等于订阅了整个 PlayerStore（对象粒度），播放期间整棵 TabView 树跟着
    /// PlayerStore 的任何 @Published 变化重算。用单例引用传递则完全不建立订阅，
    /// TabView 树的结构在播放期间保持静止。App 的 @StateObject 也必须指向同一实例。
    static let shared = PlayerStore()

    /// 网络状态：true=有网，false=断网。
    @Published private(set) var isNetworkAvailable = true
    /// true=弱网（cellular/expensive + high latency），UI 可以给个提示但不强制降级。
    @Published private(set) var isWeakNetwork = false
    /// true=WiFi 且非低数据模式 → 允许自动预缓存；蜂窝/低数据模式 → 关闭预缓存防偷流量。
    @Published private(set) var isWiFiNetwork = true
    /// 断网前是否在播放 —— 恢复时据此自动恢复播放。
    private var wasPlayingBeforeNetworkLoss = false

    // MARK: 歌词与视觉

    @Published private(set) var lyrics: [LyricLine] = []
    /// 从歌词剥离出来的词曲/编曲/制作人等元数据。
    @Published private(set) var lyricMetadata: [String: String] = [:]
    // 🔴 currentLyricIndex 已拆到 lyricState（4fps 高频，见 LyricState 文档）
    @Published private(set) var artwork: UIImage?
    /// 当前歌手的写真，播放页背景用。拿不到时界面自己兜底。
    @Published private(set) var artistPhoto: UIImage?
    @Published private(set) var currentPalette = ArtworkPaletteEngine.palette(for: nil, seed: "-")
    @Published var showTranslation = false

    // MARK: - 多选共享状态

    /// 任何页面进入多选模式时置 true —— RootView 据此隐藏浮动 MiniPlayer，避免遮挡底部操作栏。
    @Published var isAnyMultiSelecting = false {
        didSet { if isAnyMultiSelecting != oldValue { mini.isMultiSelecting = isAnyMultiSelecting } }
    }

    // MARK: 交互

    @Published private(set) var isLiked = false
    /// 🔴 2026-11-13：播放列表的呈现状态已拆到 `QueuePresentation`（独立轻量对象）。
    ///    不要再加回本类 —— 这里每一次 @Published 发布都会让 SwiftUI 重新评估
    ///    sheet 绑定，iOS 27 上会与全屏播放页的呈现动画撞车导致卡死 / 退回推荐页。
    /// 睡眠定时结束时间，nil 表示未设置。
    @Published var sleepTimerEnd: Date?
    /// 🔴 2026-11-15 第二十三轮：「调速·升降调」的真实倍速。
    ///    AVPlayer.rate 会同时改变播放速度与音调，切歌后由 play()/prepare() 重新套用。
    @Published var playbackRate: Float = 1.0

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var observers: [NSObjectProtocol] = []
    /// 每个 AVPlayerItem 的 KVO 观察 token（替换 item 时必须先 invalidate，不然会 crash）。
    private var itemObservers: [NSKeyValueObservation] = []
    private var shuffleHistory: [Int] = []
    private var failedHosts = Set<String>()
    /// 换源重试限制：同一首歌最多自动重试 1 次，防止把音源打熔断
    private var recoverySongID: String?
    private var recoveryAttempts = 0
    /// 🔴 v2.9.8：连续「播不了就跳过」的次数 —— 防止整个队列都坏时无限跳歌。
    /// 真正开始出声（播放头推进）后清零。
    private var consecutiveSkipFailures = 0
    /// 🔴 v2.9.26：用 **失败 item 的身份** 去重（不是 3 秒时间窗）。
    /// 旧逻辑用时间窗：重试 prepare 命中缓存 → 重新 attach 同一个坏 URL → 再次失败，
    /// 但这次失败离上一次不到 3 秒，被「忽略本次」吞掉 → 既不重试也不跳下一首 → 永久卡死。
    /// 改成「同一个 AVPlayerItem 只处理一次」：真正重试后的新 item 失败不会被吞，会走到 skip。
    private var lastHandledFailedItem: AVPlayerItem?
    /// 🔴 v3.0.14：对当前这首歌是否已经做过「https 证书失败 → 回退 http」重试，
    ///    防止回退后再次失败陷入 https/http 来回切换的死循环。
    private var httpsFallbackSongID: String?
    /// prepare() 开始时间戳 —— 后台超时兜底用
    private var lastPrepareStart: TimeInterval = 0
    private var preparingTask: Task<Void, Never>?
    /// 下一首预加载（只创建 AVPlayerItem 让 AVAsset 建立连接，不 attach，不耗太多带宽）。
    private var preloadedItem: AVPlayerItem?
    private var preloadedForSongID: String?
    private var lastPreloadTriggerTime: Double = 0
    /// 解析过的播放地址缓存（key = song.id, value = (url, thirdParty, timestamp, quality)）。
    /// 同一首歌在短时间内被 prepare 多次（AVPlayer stall 重试、SwiftUI body 重新计算等）
    /// 时直接用缓存，不再重复走 SourceResolver。
    /// 🔴 CDN URL token 过期策略：stall 恢复时强制清缓存，保证拿到新鲜地址
    /// 🔴 2026-11-17：**缓存必须带音质维度**。以前只按 song.id 存，用户在音质页把
    ///    「高品音质」切成「至臻2.0」后，installQualityMonitor 调 prepare() 重解析，
    ///    却在这里命中了 15 分钟内的旧档位 URL 直接返回 —— 切换音质看起来完全没反应。
    ///    现在命中时先比对档位，档位不同就当作未命中，重新走 SourceResolver。
    private struct ResolvedEntry {
        let url: URL
        let thirdParty: Bool
        let at: Date
        let quality: MusicQuality
    }
    private var resolvedURLCache: [String: ResolvedEntry] = [:]
    private let resolvedURLCacheTTL: TimeInterval = 15 * 60  // 15 分钟
    private var artworkTaskID: String?
    private var artistPhotoTaskID: String?
    private var lyricTaskID: String?
    private var lastNowPlayingSecond = -1
    /// bufferedFraction 改由 AVPlayerItem KVO loadedTimeRanges 驱动（不再轮询），此变量已弃用。
    // private var lastPublishedQuarterSecond = -1
    /// stall 自动恢复定时器 — 15 秒内没恢复就重新 attach
    private var stallRecoveryTimer: Timer?
    private var routeChangeDebounceTimer: Timer?
    private var stalledSongID: String?

    var current: Song? { queue.indices.contains(currentIndex) ? queue[currentIndex] : nil }

    /// 🔴 v2.8.3：今日听歌首数去重用的「上一首已计数」id。
    /// 同一首歌在暂停/续播、单曲循环时不重复计数；换歌才 +1。
    private var lastCountedSongID: String?

    var sleepTimerRemaining: TimeInterval? {
        guard let sleepTimerEnd else { return nil }
        return max(0, sleepTimerEnd.timeIntervalSinceNow)
    }

    init() {
        player.actionAtItemEnd = .pause
        // 🔴 开启自动等待以最小化卡顿：让 AVPlayer 先按 preferredForwardBufferDuration
        // 攒够缓冲再开始播，弱网/锁屏下不会"有一点就播"然后频繁 rebuffer 卡顿。
        player.automaticallyWaitsToMinimizeStalling = true
        installTimeObserver()
        installNotifications()
        installRemoteCommands()
        installNetworkMonitor()
        installQualityMonitor()
        installSoundEffectObserver()
        installFavoriteObserver()
    }

    /// 🔴 2026-11-22(五)：任意页面收藏增删后，若影响的是当前歌，立刻刷新红心。
    ///    之前 isLiked 只在切歌/自己 toggle 时更新，收藏列表里取消收藏后播放页/迷你条红心还亮。
    private func installFavoriteObserver() {
        let token = NotificationCenter.default.addObserver(
            forName: .auroraFavoriteDidChange, object: nil, queue: .main) { [weak self] note in
                guard let self, let changedID = note.object as? String,
                      let current = self.current, current.id == changedID else { return }
                self.isLiked = LibraryStore.shared.isFavorite(current)
            }
        observers.append(token)
    }

    /// 🔴 音效：监听预设变化 —— 用户切了音效预设，立刻把新的 audioMix 挂到当前曲目。
    private func installSoundEffectObserver() {
        let token = NotificationCenter.default.addObserver(
            forName: SoundEffectSetting.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.applySoundEffect()
            }
        observers.append(token)
    }

    /// 🔴 把当前音效预设实时挂到正在播放的 item（切了预设立刻生效，不重启曲目）。
    private func applySoundEffect() {
        guard let item = player.currentItem else { return }
        let preset = SoundEffectSetting.shared.current
        item.audioMix = SoundEffectEngine.audioMix(for: preset)
        Log.info("音效", "应用音效预设：\(preset.title)，audioMix=\(item.audioMix != nil ? "已挂载" : "nil(关闭)")")
        // 🔴 v2.9.26：已播放的 item 上直接改 audioMix，在部分 iOS 版本不会立即重建渲染链，
        // 表现就是「切了音效听不到变化」。用一次「同位置精确 seek」强制解码管线重新走新的 tap，
        // 确保音效立刻生效；精确容差保证一定会重新解码，不是 no-op。
        if player.rate > 0 {
            let t = player.currentTime()
            player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        itemObservers.forEach { $0.invalidate() }
        pathMonitor.cancel()
    }

    // MARK: - 网络监听

    private let pathMonitor = NWPathMonitor()

    private func installNetworkMonitor() {
        pathMonitor.start(queue: .global(qos: .utility))
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let isAvailable = path.status == .satisfied
            let isExpensive = path.isExpensive  // cellular/personal hotspot
            // WiFi 门控：必须是 WiFi 接口 + 非低数据模式 → 才允许自动预缓存
            let isWiFi = path.usesInterfaceType(.wifi) && !path.isConstrained
            let isWeak = isExpensive || path.availableInterfaces.count <= 0

            Task { @MainActor in
                if isAvailable != self.isNetworkAvailable {
                    if !isAvailable {
                        // 断网 → 记住状态，暂停
                        self.wasPlayingBeforeNetworkLoss = self.isPlaying
                        if self.isPlaying { self.pause() }
                        self.isBuffering = false
                        Log.warn("网络", "网络中断，暂停播放")
                    } else {
                        // 恢复 → 如果断网前在播，自动恢复
                        if self.wasPlayingBeforeNetworkLoss, self.player.currentItem != nil {
                            self.resumePlayback()
                            Log.info("网络", "网络恢复，自动续播")
                        }
                        self.wasPlayingBeforeNetworkLoss = false
                    }
                }
                self.isNetworkAvailable = isAvailable
                self.isWeakNetwork = isAvailable && isWeak
                self.isWiFiNetwork = isAvailable && isWiFi
            }
        }
    }

    // MARK: - 音质切换

    /// 待恢复的 seek 位置（mid-song 音质切换时设置，attach 后 item readyToPlay 时消费）。
    /// 不用硬编码 sleep —— AVPlayerItem 真正 ready 了才 seek，避免弱网下 seek 失败或覆盖用户手动操作。
    private var pendingQualitySwitchSeek: Double?

    /// 监听 SourceStore.quality 变化，正在播放就用新音质重新解析当前歌曲。
    private func installQualityMonitor() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var lastQuality = SourceStore.shared.quality
            for await newQuality in SourceStore.shared.$quality.values {
                // 跳过初始化时的第一次（和当前值相同）
                guard newQuality != lastQuality else { continue }
                lastQuality = newQuality
                // 🔴 2026-11-17：以前这里只调 prepare()，但 prepare 开头会命中
                //    resolvedURLCache（按 song.id 存的旧档位 URL）直接 return，
                //    重解析根本没发生 → 用户看到的就是「切换音质不生效」。
                //    现在切档时先让全部解析缓存与预加载 item 失效，再重新解析。
                self.resolvedURLCache.removeAll()
                self.preloadedItem = nil
                self.preloadedForSongID = nil
                Log.info("播放", "音质切换 → \(newQuality.title)，清空解析缓存")
                if self.current != nil, self.player.currentItem != nil, !self.isLoading {
                    Log.info("播放", "音质切换，重新解析当前歌曲 URL")
                    self.pendingQualitySwitchSeek = self.currentTime
                    self.prepare(autoplay: self.isPlaying)
                    // attach 完成后 item readyToPlay 时自动消费 pendingQualitySwitchSeek
                }
            }
        }
    }

    /// App 启动时调用。
    func bootstrap() {
        DownloadManager.shared.bootstrap()
        restoreSession()
    }

    // MARK: - 播放会话记忆

    private func scheduleSessionSave() {
        sessionSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveSession() }
        sessionSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// 🔴 2026-11-13：把队列相关的低频状态同步给 `QueueSnapshot`。
    /// 只写**另一个** ObservableObject，不改本类任何 @Published → 不会递归触发 didSet。
    /// 队列视图因此不用订阅 PlayerStore 的 30+ 个高频状态。
    private func syncQueueSnapshot() {
        let s = queue, i = currentIndex, p = isPlaying, m = mode, t = queueTitle
        if Thread.isMainThread {
            QueueSnapshot.shared.update(songs: s, currentIndex: i, isPlaying: p, mode: m, title: t)
        } else {
            DispatchQueue.main.async {
                QueueSnapshot.shared.update(songs: s, currentIndex: i, isPlaying: p, mode: m, title: t)
            }
        }
    }

    /// 把队列 / 当前曲目 / 播放模式 / 队列来源落盘。
    /// 🔴 每首歌的 `url` 清空：那是带签名的一次性 CDN 地址，重启后已过期，
    ///    留着会让 prepare 以为「已有地址」直接挂上去播失败；恢复后统一重新解析。
    private func saveSession() {
        let defaults = UserDefaults.standard
        guard !queue.isEmpty else {
            defaults.removeObject(forKey: SessionKey.queue)
            defaults.removeObject(forKey: SessionKey.position)
            return
        }
        do {
            var clean = queue
            for i in clean.indices { clean[i].url = nil }
            defaults.set(try JSONEncoder().encode(clean), forKey: SessionKey.queue)
            defaults.set(currentIndex, forKey: SessionKey.index)
            defaults.set(mode.rawValue, forKey: SessionKey.mode)
            if let queueID { defaults.set(queueID, forKey: SessionKey.queueID) }
            else { defaults.removeObject(forKey: SessionKey.queueID) }
            if let queueTitle { defaults.set(queueTitle, forKey: SessionKey.queueTitle) }
            else { defaults.removeObject(forKey: SessionKey.queueTitle) }
        } catch {
            Log.error("播放", "保存播放队列失败：\(error.localizedDescription)")
        }
    }

    /// App 退到后台时调用：记下当时的播放头，下次点播放从这里继续。
    func savePlaybackPosition() {
        guard !queue.isEmpty else { return }
        let t = player.currentTime().seconds
        if t.isFinite, t > 0 {
            UserDefaults.standard.set(t, forKey: SessionKey.position)
        }
        saveSession()
    }

    /// 冷启动恢复：只还原队列与当前曲目，**不自动播放、不预解析 URL**。
    /// 用户点播放时 `play()` 发现没有 currentItem，会自己走 prepare(autoplay:true)。
    private func restoreSession() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: SessionKey.queue),
              let songs = try? JSONDecoder().decode([Song].self, from: data),
              !songs.isEmpty else { return }
        queue = songs
        currentIndex = min(max(0, defaults.integer(forKey: SessionKey.index)), songs.count - 1)
        if let raw = defaults.object(forKey: SessionKey.mode) as? Int,
           let saved = PlaybackMode(rawValue: raw) { mode = saved }
        queueID = defaults.string(forKey: SessionKey.queueID)
        queueTitle = defaults.string(forKey: SessionKey.queueTitle)
        pendingResumeTime = max(0, defaults.double(forKey: SessionKey.position))
        pendingResumeSongID = current?.id
        if let song = current {
            isLiked = LibraryStore.shared.isFavorite(song)
            refreshArtwork(for: song)
        }
        Log.info("播放", "恢复上次播放队列：\(songs.count) 首，当前 \(current?.title ?? "-")，进度 \(pendingResumeTime)s")
    }

    // MARK: - 队列操作

    /// 用一批歌曲替换队列并从指定位置开始播放。
    func play(_ songs: [Song], startAt index: Int = 0) {
        guard !songs.isEmpty else { return }
        queue = songs
        currentIndex = min(max(0, index), songs.count - 1)
        shuffleHistory = []
        prepare(autoplay: true)
    }

    func append(_ songs: [Song]) {
        queue.append(contentsOf: songs)
    }

    /// 🔴 2026-11-08：歌曲行「下一首播放」——插到当前曲目后面，**不打断当前播放**。
    /// `playNow` 是「立刻切过去播」，语义不同，别混用。队列为空时没有「下一首」，
    /// 这时退化为直接播放这一首。
    func insertNext(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        if queue.isEmpty || currentIndex < 0 {
            play(songs)
            return
        }
        let position = min(currentIndex + 1, queue.count)
        queue.insert(contentsOf: songs, at: position)
    }

    // MARK: 🔴 v2.8.3 播放队列元数据补齐

    /// 已经反查过元数据的歌曲 id（每个 id 只查一次，songInfo 另有内存缓存）
    private var metadataEnrichedSongIDs = Set<String>()

    /// 按 hash 反查歌曲信息，把歌手名/歌名/专辑/封面补进队列里所有同 id 的歌。
    /// 补齐后再触发一次写真预取（第一次因 artist 为空被跳过了）。
    private func enrichQueueMetadata(for song: Song) {
        guard metadataEnrichedSongIDs.insert(song.id).inserted else { return }
        let hash = song.kugouHash
        Task { [weak self] in
            guard let self else { return }
            guard let info = await KugouClient.shared.songInfo(hash: hash) else { return }
            // song/info 的 imgurl 是歌手头像，不能当封面；封面走 albumID 反查真专辑图
            var cover: URL?
            if !info.albumID.isEmpty {
                cover = await KugouClient.shared.albumCover(albumID: info.albumID)
            }
            self.applyMetadata(songID: song.id,
                               artist: info.singername,
                               title: info.songname,
                               album: info.albumName,
                               albumID: info.albumID,
                               cover: cover)
            // 元数据补齐后重新预取写真（这次 artist 非空，不会再被跳过）
            if !info.singername.isEmpty {
                ArtistPhotoPrefetcher.shared.prefetch(artist: info.singername,
                                                      title: info.songname,
                                                      hash: hash)
            }
        }
    }

    /// 把反查结果写回队列（current 由 queue 派生，同步生效；queue didSet 会刷新迷你播放条）。
    private func applyMetadata(songID: String,
                               artist: String,
                               title: String,
                               album: String,
                               albumID: String,
                               cover: URL?) {
        var changed = false
        var newQueue = queue
        for i in newQueue.indices where newQueue[i].id == songID {
            var s = newQueue[i]
            if !artist.isEmpty { s.artist = artist }
            if !title.isEmpty && s.title != title { s.title = title }
            if !album.isEmpty && s.album.isEmpty { s.album = album }
            if !albumID.isEmpty && s.kugouAlbumID.isEmpty { s.kugouAlbumID = albumID }
            if let cover, s.artworkURL == nil { s.artworkURL = cover }
            if s != newQueue[i] {
                newQueue[i] = s
                changed = true
            }
        }
        guard changed else { return }
        queue = newQueue
        // 当前正在播的这首歌元数据变了：刷新收藏态 / 封面取色 / 歌词
        if let idx = queue.firstIndex(where: { $0.id == songID }), idx == currentIndex {
            let s = queue[idx]
            isLiked = LibraryStore.shared.isFavorite(s)
            refreshArtwork(for: s)
            loadLyrics(for: s)
        }
    }

    func playNow(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        let position = currentIndex >= 0 ? currentIndex + 1 : 0
        queue.insert(contentsOf: songs, at: position)
        currentIndex += 1
        prepare(autoplay: true)
    }

    func remove(at offsets: IndexSet) {
        for offset in offsets.sorted(by: >) where queue.indices.contains(offset) {
            queue.remove(at: offset)
            if offset < currentIndex { currentIndex -= 1 }
        }
        if queue.isEmpty { stopAll(); return }
        if !queue.indices.contains(currentIndex) {
            currentIndex = min(max(0, currentIndex), queue.count - 1)
            prepare(autoplay: false)
        }
    }

    func move(from offsets: IndexSet, to destination: Int) {
        queue.move(fromOffsets: offsets, toOffset: destination)
        if let first = offsets.first {
            if currentIndex == first { currentIndex = destination > first ? destination - 1 : destination }
            else if currentIndex > first, currentIndex < destination { currentIndex -= 1 }
            else if currentIndex < first, currentIndex >= destination { currentIndex += 1 }
        }
    }

    func clear() {
        stopAll()
    }

    func stopAll() {
        preparingTask?.cancel()
        preloadedItem = nil
        preloadedForSongID = nil
        itemObservers.forEach { $0.invalidate() }
        itemObservers.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        currentIndex = -1
        isPlaying = false
        isLoading = false
        isBuffering = false
        playback.reset()
        lyrics = []
        lyricState.currentIndex = nil
        playbackError = nil
        sourceName = ""
        artwork = nil
        artistPhoto = nil
        currentPalette = ArtworkPaletteEngine.palette(for: nil, seed: "-")
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - 加载与播放

    /// 一次播放地址解析的结果。
    private struct Outcome {
        var url: URL?
        var name: String
        var label: String
        var isThirdParty: Bool
    }

    private func prepare(autoplay: Bool) {
        guard let song = current else { return }
        // 🔴 2026-11-17：把本次请求的音质冻结成 Sendable 局部值，供缓存判定、
        //    detached 解析闭包、缓存写入三处共用。以前 detached 闭包里直接读
        //    SourceStore.shared.effectiveQuality，既跨线程，又可能和缓存判定用的
        //    档位不是同一个值（用户切档瞬间）。MusicQuality 已声明 Sendable。
        let requestedQuality = SourceStore.shared.effectiveQuality
        preparingTask?.cancel()
        lastPrepareStart = Date().timeIntervalSince1970

        lyrics = []
        lyricState.currentIndex = nil
        playback.reset(duration: song.duration)
        bitrateLabel = ""
        playbackError = nil
        isLiked = LibraryStore.shared.isFavorite(song)
        isLoading = true
        isBuffering = false
        artistPhoto = nil
        // 🔴 切歌瞬间先把旧曲目停下来：解析下一首 URL 期间旧 item 还挂在 player 上，
        //    若不立即暂停，就会出现「封面/歌词已经切到新歌，听到的还是上一首」。
        //    新 URL attach 后会按 autoplay 重新起播。
        if autoplay {
            player.pause()
            isPlaying = false
        }
        refreshArtwork(for: song)
        loadLyrics(for: song)
        // 🔴 v2.7.6：一开始播就把歌手写真预取下来 —— 用户切到歌词页时直接命中缓存，
        // 不再先显示一会「专辑取色背景」才慢慢浮出写真。
        ArtistPhotoPrefetcher.shared.prefetch(artist: song.artist,
                                              title: song.title,
                                              hash: song.kugouHash)
        // 🔴 v2.8.3：云歌单解析出来的歌可能**没有歌手名**（接口只给 filename，
        // 很多条目连 filename 都拆不出来）。歌单详情页的后台补齐只更新视图数组，
        // 播放队列是**值拷贝**，拿不到补齐结果 —— 结果写真的预取因 artist 为空
        // 直接跳过，歌词页永远只有专辑取色背景。
        // 播放时按 hash 反查一次（songInfo 自带缓存），把结果补进 current + 整个队列。
        if song.artist.trimmingCharacters(in: .whitespaces).isEmpty, !song.kugouHash.isEmpty {
            enrichQueueMetadata(for: song)
        }

        // 缓存命中 —— 短时间内切回来或 stall 后重试同一首歌，不再重新解析
        // 🔴 2026-11-17：必须同时比对档位。切了音质后旧缓存直接作废，
        //    否则「切换音质不生效」：prepare 被 installQualityMonitor 调起来，
        //    却在这里命中旧档位 URL 直接 attach，SourceResolver 根本没跑。
        let now = Date()
        if let cached = resolvedURLCache[song.id],
           cached.quality == requestedQuality,
           now.timeIntervalSince(cached.at) < resolvedURLCacheTTL {
            Log.info("播放", "缓存命中（\(requestedQuality.title)），直接用上次解析的 URL（\(song.title.prefix(20))）")
            isLoading = false
            attach(url: cached.url, thirdParty: cached.thirdParty, autoplay: autoplay)
            return
        }

        let excluded = failedHosts
        // ⚠️ 用 detached + .high 优先级 —— 锁屏/后台时 iOS 可能降低默认 Task 优先级
        // 导致网络请求被大幅延迟或完全 suspend，下一首就接不上。
        // detached 不继承父 actor 的 executor，直接跑在全局 high-priority executor 上。
        // 🔴 同时申请后台任务：锁屏/后台时系统会挂起普通异步网络请求，
        // 导致「播几首就停」—— 下一首的 URL 解析一直不返回。后台任务保活让解析能跑完。
        let bgTask = UIApplication.shared.beginBackgroundTask { }
        let task = Task.detached(priority: .high) { [weak self] in
            // 🔴 UIApplication.shared 是 @MainActor 隔离的，detached 闭包里直接调会报
            // 「expression is 'async' but is not marked with 'await'」，
            // 统一用 DispatchQueue.main 跳回主线程结束后台任务。
            guard let self else {
                DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(bgTask) }
                return
            }
            // 任何退出路径都结束后台任务，避免被系统回收
            defer { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(bgTask) } }
            // 解析结果在这里算完并冻结成 let，再交给后面的闭包。
            // 之前是一组 var 局部变量被 MainActor.run 闭包捕获，
            // 并发检查报「reference to captured var」，Swift 6 语言模式下直接是错误。
            let outcome: Outcome
            if let local = DownloadManager.shared.localURL(for: song) {
                outcome = Outcome(url: local, name: "已下载", label: "本地", isThirdParty: false)
            } else if let audio = await SourceResolver.resolve(song: song,
                                                                 // 🔴 v2.7.4：蜂窝网络下按设置降档
                                                                 // 🔴 2026-11-17：用上面冻结的档位，不再在 detached 里读共享对象
                                                                 quality: requestedQuality,
                                                                 excludedHosts: excluded) {
                outcome = Outcome(url: audio.url,
                                  name: audio.sourceName,
                                  label: audio.quality.title,
                                  isThirdParty: audio.isThirdParty)
            } else {
                outcome = Outcome(url: nil, name: "", label: "", isThirdParty: false)
            }

            guard !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    guard let self, self.current?.id == song.id else { return }
                    self.isLoading = false
                }
                return
            }
            // 音源吐回来的 http 地址在设备上会被 ATS 直接拦掉（表现就是
            // 「解析成功却播放失败」），能升级 https 的先升级。
            // 注意 MainActor.run 的闭包里不能 await，升级要在进主线程之前做完。
            let finalURL: URL?
            if let url = outcome.url, !url.isFileURL {
                finalURL = await Self.upgradeToHTTPS(url)
            } else {
                finalURL = outcome.url
            }
            await MainActor.run { [weak self] in
                guard let self, self.current?.id == song.id else { return }
                self.isLoading = false
                self.sourceName = outcome.name
                self.bitrateLabel = outcome.label
                guard let url = finalURL else {
                    self.playbackError = "这首歌暂时无法播放，自动跳下一首"
                    self.player.pause()
                    self.isPlaying = false
                    // 🔴 v3.3.11：一个可用音源都没配置时，不再一首接一首跳，
                    //    直接弹窗提示「无法播放，无可用音源」并停下。
                    if SourceStore.shared.enabledSources.isEmpty {
                        self.playbackError = "无法播放，无可用音源"
                        NotificationCenter.default.post(name: .auroraNoUsableSource, object: nil)
                        return
                    }
                    // 🔴 v2.9.8：解析失败统一走「自动跳过」逻辑
                    // （含单曲循环 / 单曲队列 / 连续失败上限三重保护，见 skipToNextAfterFailure）
                    if autoplay {
                        self.skipToNextAfterFailure(reason: "URL 解析失败")
                    }
                    return
                }
                self.attach(url: url, thirdParty: outcome.isThirdParty, autoplay: autoplay)
                // 解析成功，写入缓存（CDN 分时 token 15 分钟内不会过期）
                // 🔴 2026-11-17：连同本次请求的档位一起存，供下次命中比对。
                self.resolvedURLCache[song.id] = ResolvedEntry(url: url,
                                                               thirdParty: outcome.isThirdParty,
                                                               at: Date(),
                                                               quality: requestedQuality)
                // 缓存只留最近 10 条，防止内存泄漏
                if self.resolvedURLCache.count > 10 {
                    let oldest = self.resolvedURLCache.sorted { $0.value.at < $1.value.at }.first?.key
                    if let oldest { self.resolvedURLCache.removeValue(forKey: oldest) }
                }
            }
        }
        preparingTask = task
    }

    /// https → http 回退（证书/TLS 校验失败时使用）。
    private static func toHTTP(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        return URL(string: url.absoluteString.replacingOccurrences(of: "https://", with: "http://"))
    }

    /// http → https 升级。先用 Range GET 探测 https 是否可用（HEAD 有一部分 CDN 不支持），
    /// 通了就换 https；不通保留原地址交给 AVPlayer，不额外增加失败面。
    private static func upgradeToHTTPS(_ url: URL) async -> URL {
        guard url.scheme?.lowercased() == "http",
              let secure = URL(string: url.absoluteString.replacingOccurrences(of: "http://", with: "https://")) else {
            return url
        }
        var request = URLRequest(url: secure)
        request.httpMethod = "GET"
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        request.timeoutInterval = 6
        if let (_, response) = try? await URLSession.shared.data(for: request),
           let code = (response as? HTTPURLResponse)?.statusCode,
           code == 200 || code == 206 {
            Log.info("音源解析", "播放地址已从 http 升级为 https：\(secure.host ?? "")")
            return secure
        }
        Log.warn("音源解析", "https 探测不通（\(secure.host ?? "")），保留原 http 地址")
        return url
    }

    private func attach(url: URL, thirdParty: Bool, autoplay: Bool) {
        itemObservers.forEach { $0.invalidate() }
        itemObservers.removeAll()
        // 🔴 v2.9.26：新 item 挂上来，清掉上一次失败的 item 引用，避免跨歌误去重
        lastHandledFailedItem = nil

        // 如果刚好有 preloaded item 对应当前歌曲（切到了被预加载的那首），直接用它 ——
        // AVAsset 已经预建 CDN 连接，切歌更快；preloadedItem 还没 attach 给任何 player，可以安全复用。
        let item: AVPlayerItem
        if let preloadedItem, preloadedForSongID == current?.id {
            item = preloadedItem
            self.preloadedItem = nil
            self.preloadedForSongID = nil
            Log.info("预加载", "复用预加载好的 item，跳过新建")
        } else {
            item = AVPlayerItem(url: url)
            // 🔴 前置缓冲 30 秒（之前 20 秒）—— 让 AVPlayer 攒够一段数据再开始播，弱网/锁屏下不再频繁 stall
            item.preferredForwardBufferDuration = 30
        }

        // 🔴 音效：把当前预设的 audioMix 挂到 item（默认「关闭」时返回 nil，不挂、零影响）
        item.audioMix = SoundEffectEngine.audioMix(for: SoundEffectSetting.shared.current)

        player.replaceCurrentItem(with: item)
        itemThirdParty = thirdParty
        // 🔴 v3.0.13：这里原来无条件 `failedHosts = []`。但 handlePlaybackFailure 是
        // 「拉黑 host → prepare → attach」三步，拉黑结果在 attach 这一步就被清掉，
        // 下一轮 resolve 的 excludedHosts 又是空集 → 永远解析回同一个坏节点，
        // 「换源重试」形同虚设。改为由 prepare 入口按歌曲维度管理（见 step/play 入口）。

        // 🔴 会话恢复后的首次播放：把播放头跳回退出前的位置。
        //    只对恢复时那首歌生效；切歌 / 换源自动重试不会误跳。
        if pendingResumeTime > 0 {
            let matches = pendingResumeSongID == nil || pendingResumeSongID == current?.id
            let target = pendingResumeTime
            pendingResumeTime = 0
            pendingResumeSongID = nil
            UserDefaults.standard.removeObject(forKey: SessionKey.position)
            if matches {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, self.player.currentItem === item else { return }
                    let total = item.duration.seconds
                    let t = (total.isFinite && total > 1) ? min(target, total - 1) : max(0, target)
                    self.player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600))
                    Log.info("播放", "恢复播放进度 -> \(t)s")
                }
            }
        }

        // KVO: 缓冲状态 — Swift 6 strict concurrency：KVO 闭包非隔离，[weak self] 捕获后不能在 Task 内直接用 self，
        // 必须先在闭包内 guard 解包再传给 Task。
        // KVO: loadedTimeRanges —— 缓冲范围变化时才计算 bufferedFraction，
        // 不再在 time observer 里每 0.25s 轮询 loadedTimeRanges（主线程开销）
        itemObservers.append(item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            Task { @MainActor in
                let total = item.duration.seconds
                if total.isFinite, total > 0 {
                    let range = item.loadedTimeRanges.first?.timeRangeValue
                    let buffer = range.map { Double($0.duration.seconds / total) } ?? 0
                    self.playback.bufferedFraction = buffer.isFinite ? max(0, min(1, buffer)) : 0
                }
            }
        })
        itemObservers.append(item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            Task { @MainActor in
                // 🔴 v2.5.41 关键修复（横屏「播放/暂停按一下就卡住」的真凶）：
                // 暂停时 AVPlayerItem 的 isPlaybackLikelyToKeepUp 会变成 false（rate==0，
                // 系统不再为"继续播放"做预读），旧代码无条件把 isBuffering 置 true →
                // 播放按钮从此一直显示 ProgressView 转圈、永远回不到图标，用户体感就是
                // "按一下就卡住"。只有**正在播放**时等待网络数据才算 buffering。
                let waiting = item.isPlaybackBufferEmpty || !(item.isPlaybackLikelyToKeepUp)
                self.isBuffering = waiting && self.isPlaying
            }
        })
        itemObservers.append(item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            Task { @MainActor in
                if item.isPlaybackLikelyToKeepUp { self.isBuffering = false }
            }
        })
        itemObservers.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            Task { @MainActor in
                if item.status == .failed {
                    // 🔴 v2.9.8：item 加载失败（地址失效 / 403 / 404 / 证书问题）
                    // 原来**完全没有处理** —— 表现就是「卡在这一首不动、也不会跳过」。
                    // 现在按播放失败处理：能换源就换源，换不了就自动跳下一首。
                    Log.error("播放", "item 加载失败：\(item.error?.localizedDescription ?? "未知错误")")
                    self.handlePlaybackFailure()
                    return
                }
                if item.status == .readyToPlay {
                    self.isBuffering = false
                    // 音质切换 mid-song 场景：attach 完成 + item ready → 恢复 seek 位置
                    if let pending = self.pendingQualitySwitchSeek, pending > 0 {
                        self.player.seek(to: CMTime(seconds: pending, preferredTimescale: 600))
                        self.playback.setCurrentTime(pending)
                        self.pendingQualitySwitchSeek = nil
                        Log.info("播放", "音质切换 seek 恢复到 \(pending)s")
                    }
                    // 🔴 2026-11-18（二改）：用户要求音质标签改回显示音质名称，不再显示
                    //    「实测 XXX kbps」。因此实测码率探测只保留为诊断日志，不再覆盖
                    //    bitrateLabel —— 它保持 outcome.label（在线=音源实际档位名，
                    //    本地="本地"），迷你条/播放页/音质页统一显示音质名称。
                    //    探测仍能发现「标称高、实际低」的音源问题，只是不写 UI。weak + 切歌校验防串台。
                    let probeURL = url
                    let probeIsLocal = url.isFileURL
                    Task { @MainActor [weak self] in
                        guard let self, self.player.currentItem === item else { return }
                        // readyToPlay 瞬间 item.duration 可能还没就绪（尤其本地文件），
                        // 回退用歌曲元数据里的时长，保证估算有有效分母。
                        var duration = item.duration.seconds
                        if !duration.isFinite || duration <= 0 {
                            duration = self.current?.duration ?? 0
                        }
                        let bps: Int?
                        if probeIsLocal {
                            bps = AudioQualityProbe.bitrate(fileURL: probeURL, duration: duration)
                        } else {
                            bps = await AudioQualityProbe.bitrate(remote: probeURL, duration: duration)
                        }
                        guard let bps, self.player.currentItem === item else { return }
                        if probeIsLocal {
                            // 🔴 2026-11-19：本地导入歌曲按实测码率显示真实音质档位
                            //    （旧代码写死「本地」，用户看不到真实音质）。
                            let realQuality = AudioQualityProbe.qualityLabel(bps: bps)
                            if !realQuality.isEmpty { self.bitrateLabel = realQuality }
                        }
                        Log.info("播放", "实测码率 \(bps) bps（\(self.current?.title ?? "")）")
                    }
                }
            }
        })

        if autoplay {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        updateNowPlaying()
        triggerNextSongPreload()
    }

    private var itemThirdParty = false

    // MARK: - 下一首预加载（内存临时，退出清空；仅 WiFi 非低数据模式）

    /// 自动预加载下一首音频到内存，不写磁盘 —— App 退出/杀后台自动清空。
    /// 触发时机：当前歌曲剩余 <= 8 秒（二次校验点），如果还没预加载好就触发。
    /// 门控顺序：用户手动开关（@AppStorage）→ WiFi 非低数据模式 —— 关任何一个都跳过。
    /// 只预加载 1 首，控制内存。切歌时 attach() 会优先复用预加载好的 item 实现无缝。
    private func triggerNextSongPreload() {
        // 0. 用户手动开关（优先级最高）
        let defaults = UserDefaults.standard
        let userEnabled = defaults.object(forKey: "aurora.autoPrecache") as? Bool ?? true
        guard userEnabled else { return }
        // 🔴 v2.9.8：放开「仅 WiFi 预加载」限制 —— 锁屏/后台（尤其蜂窝通勤时）如果下一首
        // 没预热，切歌瞬间没有可复用的 item，会明显卡顿/断层。预加载本质就是「提前缓冲下一首」，
        // 数据量等同正常播放，不算额外偷流量。本地歌曲不走网络，跳过。
        // 仅预加载 1 首（内存临时），如果已经在预加载同一首就跳过
        guard queue.indices.contains(currentIndex + 1),
              let next = queue[currentIndex + 1] as Song?,
              !next.isLocal else { return }  // 本地歌曲不用预加载
        if preloadedForSongID == next.id { return }  // 已经预加载好了

        // 触发时机：剩余 <= 25 秒（之前 8/15 秒，脚本音源首次解析要重 JS + 连通性探测，
        // 慢的时候要好几秒，临到头才预热经常赶不上，表现为「上一首播完停几秒才接下一首」）
        let remaining = duration - currentTime
        guard duration > 0, remaining <= 25, remaining >= 0 else { return }
        // 防频繁触发：同一首下一首 1.5 秒内只触发一次
        let now = currentTime
        if now - lastPreloadTriggerTime < 1.5 { return }
        lastPreloadTriggerTime = now

        // 有 URL 缓存直接用（CDN 分时 token 15 分钟内有效）
        // 🔴 2026-11-17：切过音质后旧档位的预加载缓存必须作废，
        //    否则下一首歌切过去时会直接用旧码率 URL，切档看起来又「不生效」。
        let requestedQuality = SourceStore.shared.effectiveQuality
        if let cached = resolvedURLCache[next.id],
           cached.quality == requestedQuality,
           Date().timeIntervalSince(cached.at) < resolvedURLCacheTTL {
            preloadedItem = AVPlayerItem(url: cached.url)
            preloadedItem?.preferredForwardBufferDuration = 30  // 跟 attach 里一致，让 AVAsset 预建足够连接
            preloadedItem?.audioMix = SoundEffectEngine.audioMix(for: SoundEffectSetting.shared.current)
            preloadedForSongID = next.id
            Log.info("预加载", "命中缓存，下一首预热：\(next.title.prefix(20))")
            return
        }
        // 档位已变（或缓存过期）：丢掉旧的预加载 item，按新档位重新预热
        preloadedItem = nil
        preloadedForSongID = nil

        // 没有缓存 → 异步解析。
        // 🔴 v2.9.8：高优先级 + 后台任务 —— 锁屏/后台时 iOS 会大幅降权甚至挂起低优先级网络请求，
        // .utility 的任务经常跑不完，导致下一首预热失败、切歌卡顿。这里对齐 prepare() 的做法
        // （.high + beginBackgroundTask），保证切歌前把下一首的 item 建好、可无缝复用。
        let bgTask = UIApplication.shared.beginBackgroundTask { }
        Task.detached(priority: .high) { [weak self] in
            guard let self else {
                DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(bgTask) }
                return
            }
            // 任何退出路径都结束后台任务，避免被系统回收
            defer { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(bgTask) } }
            guard let audio = await SourceResolver.resolve(
                song: next,
                // 🔴 v2.7.4：蜂窝网络下按设置降档
                // 🔴 2026-11-17：用外层冻结的档位，detached 闭包不读共享对象
                quality: requestedQuality,
                excludedHosts: self.failedHosts
            ) else {
                Log.warn("预加载", "下一首 URL 解析失败：\(next.title.prefix(20))")
                return
            }
            let assetURL: URL
            if !audio.url.isFileURL {
                assetURL = await Self.upgradeToHTTPS(audio.url)
            } else {
                assetURL = audio.url
            }
            await MainActor.run {
                // 先把解析结果写进 URL 缓存：即使预热完成时已经切歌/插队，
                // 下一次 prepare 命中缓存就不用再临场解析，避免重复等脚本音源。
                self.resolvedURLCache[next.id] = ResolvedEntry(url: assetURL,
                                                               thirdParty: audio.isThirdParty,
                                                               at: Date(),
                                                               quality: requestedQuality)
                // 只有它仍是当前队列的下一首，才把 AVPlayerItem 挂成可复用的预加载项
                guard self.currentIndex + 1 < self.queue.count,
                      self.queue[self.currentIndex + 1].id == next.id else {
                    Log.info("预加载", "预热完成时已切歌，URL 仅入缓存：\(next.title.prefix(20))")
                    return
                }
                self.preloadedItem = AVPlayerItem(url: assetURL)
                self.preloadedItem?.preferredForwardBufferDuration = 30
                self.preloadedItem?.audioMix = SoundEffectEngine.audioMix(for: SoundEffectSetting.shared.current)
                self.preloadedForSongID = next.id
                Log.info("预加载", "下一首预热完成：\(next.title.prefix(20))")
            }
        }
    }

    func play() {
        // 🔴 v3.0.9：点播放前先确保 AVAudioSession 处于激活的 .playback 状态。
        // App 冷启动、来电/Siri 打断后、长时间后台挂起，session 都可能已失活或类别被复位，
        // 此时 player.play() 会静默不推进播放头 —— 现象就是「点了播放没反应、进度条不动」。
        // 每次 play() 前重新配置一次是安全的（同类别重复 setCategory 不会打断现有输出）。
        configureAudioSession()
        guard player.currentItem != nil else {
            prepare(autoplay: true)
            return
        }
        player.play()
        player.rate = playbackRate
        isPlaying = true
        // 🔴 乐观清掉缓冲态：真实缺数据会由上面的 KVO 立刻重新置位，
        // 但不会再出现"暂停留下的旧 buffering 一直挂着"的情况。
        isBuffering = false
        updateNowPlaying()
        // 🔴 v3.0.10：蓝牙兜底。session 抢路由是异步的，偶发 player.play() 后
        // timeControlStatus 仍停在 paused（听感就是「连了耳机却没声音」）。
        // 1.2s 后复查一次，没真正播起来就重配会话再起播。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.isPlaying, self.player.timeControlStatus != .playing else { return }
            Log.warn("播放", "播放未真正启动（timeControlStatus=\(self.player.timeControlStatus.rawValue)），重新激活音频会话后重试")
            self.configureAudioSession()
            self.player.play()
            self.player.rate = self.playbackRate
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
        // 🔴 必须主动清：暂停后 isPlaybackLikelyToKeepUp 会转 false，
        // 若沿用旧值，播放按钮会一直卡在转圈（详见 isPlaybackBufferEmpty 观察器注释）。
        isBuffering = false
        updateNowPlaying()
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    /// 退出 MV 等覆盖层后，把迷你条快照从当前歌曲重新刷一遍，避免残留旧状态。
    func refreshMiniSnapshot() {
        mini.song = current
        mini.isPlaying = isPlaying
        mini.isLoading = isBuffering
        mini.sourceName = sourceName
        mini.qualityName = bitrateLabel
    }

    /// 🔴 自动续播统一入口（来电/Siri 打断结束、网络恢复、蓝牙路由回来）。
    ///
    /// 此前这几条恢复路径只调用 `player.play()`，没有把 `isPlaying` 复位为 true：
    /// 结果音频已经在走，但播放页大按钮和底部迷你条仍停在「三角播放（未播放）」图标。
    /// 这里和 `play()` 保持同一套状态写入：会话激活 → 起播 → 复位播放/缓冲态 → 刷新锁屏。
    private func resumePlayback() {
        guard player.currentItem != nil else { return }
        configureAudioSession()
        player.play()
        player.rate = playbackRate
        isPlaying = true
        isBuffering = false
        updateNowPlaying()
    }

    func seek(to seconds: Double) {
        let upper = duration > 0 ? duration : seconds
        let target = max(0, min(seconds, upper))

        // 🔴 2026-11-20：拖动/快进后歌词不同步的根治。
        // AVPlayer 的 seek 是异步的：旧代码刚把进度条设到 target、歌词高亮算到 target，
        // 下一个 0.1s 观察器就可能拿到还没跳过去的旧播放头，把高亮又拉回旧行。
        // 这里用 seekSerial + lyricSeekTarget 做门闩，直到 seek 完成（或超时）前，
        // 进度条和歌词都只认 target。
        seekSerial &+= 1
        let serial = seekSerial
        lyricSeekTarget = target
        lyricSeekDeadline = Date().addingTimeInterval(2.5)

        playback.setCurrentTime(target)
        refreshLyric(at: target)

        let time = CMTime(seconds: target, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard finished else { return }
            DispatchQueue.main.async {
                guard let self, self.seekSerial == serial else { return }
                self.lyricSeekTarget = nil
                self.lyricSeekDeadline = nil
                self.playback.setCurrentTime(target)
                self.refreshLyric(at: target)
            }
        }
        // 极端情况（seek 完成回调没来 / 暂停中观察器不推进）也要解除门闩，
        // 否则 lyricDisplayTime 会一直停在 target。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.seekSerial == serial, self.lyricSeekTarget != nil else { return }
            self.lyricSeekTarget = nil
            self.lyricSeekDeadline = nil
            self.playback.setCurrentTime(target)
            self.refreshLyric(at: target)
        }
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func step(_ direction: Int, automatic: Bool = false) {
        guard !queue.isEmpty else { return }
        let dirName = direction > 0 ? "下一首" : "上一首"
        Log.info("播放", "step(\(dirName), automatic=\(automatic)) 当前 index=\(currentIndex) queue.count=\(queue.count) mode=\(mode)")
        if automatic, mode == .single {
            seek(to: 0)
            play()
            return
        }
        if mode == .shuffle, queue.count > 1 {
            if automatic, let last = shuffleHistory.last {
                shuffleHistory.removeLast()
                currentIndex = last
                Log.info("播放", "step 随机恢复历史 index=\(currentIndex)")
                prepare(autoplay: true)
                return
            }
            if !automatic { shuffleHistory.append(currentIndex) }
            var candidate = currentIndex
            while candidate == currentIndex { candidate = Int.random(in: 0..<queue.count) }
            currentIndex = candidate
            Log.info("播放", "step 随机选 index=\(currentIndex)")
            prepare(autoplay: true)
            return
        }
        let count = queue.count
        currentIndex = (currentIndex + direction + count) % count
        Log.info("播放", "step 顺序前进 index=\(currentIndex) song=\(queue[currentIndex].title)")
        prepare(autoplay: true)
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        prepare(autoplay: true)
    }

    // MARK: - 收藏

    func toggleFavorite() {
        guard let song = current else { return }
        let wasLiked = isLiked
        let nowLiked = LibraryStore.shared.toggleFavorite(song)
        isLiked = nowLiked
        // 未登录点收藏时 LibraryStore 会拉起登录且状态不变，此时不给"切换成功"的震动反馈
        if nowLiked != wasLiked { Haptics.light() }
    }

    // MARK: - 睡眠定时

    func setSleepTimer(minutes: Int) {
        if minutes <= 0 {
            sleepTimerEnd = nil
        } else {
            sleepTimerEnd = Date().addingTimeInterval(TimeInterval(minutes * 60))
        }
    }

    /// 🔴 第二十三轮：播放器「更多 → 调速·升降调」的真实倍速控制。
    ///    只在 0.5~2.0 之间取值（AVPlayer 对普通音频可支持该区间）。
    func setPlaybackRate(_ rate: Float) {
        let clamped = min(2.0, max(0.5, rate))
        playbackRate = clamped
        if isPlaying, player.currentItem != nil {
            player.rate = clamped
        }
        updateNowPlaying()
    }

    // MARK: - 歌词

    private func loadLyrics(for song: Song) {
        lyricTaskID = song.id
        // 🔴 v2.9.3：离线优先读本地歌词侧车（已下载歌曲断网也能看词）。
        if let lrcURL = DownloadManager.shared.localLyricsURL(for: song),
           let data = try? Data(contentsOf: lrcURL),
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            let result = LRCParser.parse(text, songTitle: song.cleanTitle, songArtist: song.artist)
            if !result.lines.isEmpty {
                let lines = result.lines
                let metadata = result.metadata
                Task { [weak self] in
                    guard let self else { return }
                    await MainActor.run {
                        self.lyrics = lines
                        self.lyricMetadata = metadata
                        self.refreshLyric()
                    }
                }
                return
            }
            // 侧车存在但解析不出有效行（备份恢复时可能拷到空文件）→ 继续走在线兜底。
        }
        guard !song.kugouHash.isEmpty else { return }
        Task { [weak self] in
            let lrc = await KugouClient.shared.lyric(hash: song.kugouHash, duration: song.duration)
            guard let lrc, !lrc.isEmpty else { return }
            // 🔴 v2.6.6：把歌曲本身的歌名/歌手交给解析器 —— 酷狗大量 LRC 没有
            // [ti:]/[ar:] 头信息，之前标题行（"歌名 - 歌手"）全部漏网，
            // 会在歌词页首屏用大字高亮显示（用户截图实测）。
            let result = LRCParser.parse(lrc,
                                         songTitle: song.cleanTitle,
                                         songArtist: song.artist)
            guard !result.lines.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self, self.lyricTaskID == song.id else { return }
                self.lyrics = result.lines
                self.lyricMetadata = result.metadata
                self.refreshLyric()
            }
        }
    }

    private func refreshLyric() {
        refreshLyric(at: currentTime)
    }

    /// 直接用传入的时间，不依赖 @Published currentTime —— 时间观察器里用这个保持精准对齐。
    /// 🔴 v2.5.39：统一减去用户微调 lyricOffsetSeconds，让「高亮行」与「逐字填充」
    /// 走同一个校准后的时间轴（否则两者会差一个 offset）。
    private func refreshLyric(at time: Double) {
        let found = LRCParser.index(at: time - lyricOffsetSeconds, in: lyrics)
        if found != lyricState.currentIndex {
            lyricState.currentIndex = found
            // 🔴 v2.5.48：歌词换行时同步刷新锁屏 / CarPlay 标题（标题=当前句）
            updateNowPlayingLyricTitle()
        }
    }

    /// 只刷新标题字段，不重置整份 nowPlayingInfo（避免清掉进度/封面/速率）。
    private func updateNowPlayingLyricTitle() {
        guard current != nil else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = nowPlayingDisplayTitle
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - 封面与取色

    /// 拉当前歌手的写真给播放页当背景。多人合唱只搜主歌手；
    /// 失败就静默，播放页退回封面取色渐变。
    private func loadArtistPhoto(for song: Song) {
        artistPhotoTaskID = song.id
        let lead = song.artist.components(separatedBy: CharacterSet(charactersIn: "、/&，,"))
            .first?
            .trimmingCharacters(in: .whitespaces) ?? song.artist
        guard !lead.isEmpty else { return }
        // 🔴 v2.9.3：离线优先读本地写真侧车（已下载歌曲断网也能看歌手写真）。
        if let photoURL = DownloadManager.shared.localArtistPhotoURL(for: song),
           let image = UIImage(contentsOfFile: photoURL.path) {
            Task { [weak self] in
                guard let self else { return }
                await MainActor.run {
                    self.artistPhoto = image
                }
            }
            return
        }
        Task { [weak self] in
            guard let url = await KugouClient.shared.artistPhoto(name: lead, title: song.title) else { return }
            guard let image = await CoverLoader.download(url) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.artistPhotoTaskID == song.id else { return }
                self.artistPhoto = image
            }
        }
    }

    private func refreshArtwork(for song: Song) {
        let isNewSong = artworkTaskID != song.id
        artworkTaskID = song.id
        let seed = "\(song.artist)-\(song.title)"
        if isNewSong {
            // 🔴 2026-11-18：修「切歌闪一下取色渐变才出封面」。
            //    旧代码在这里无条件 artwork=nil 且把色板重置成空色，沉浸封面层整层为空 →
            //    露出外层取色渐变，等联网反查到封面才出图 = 用户看到的「闪一下渐变」。
            //    现在切歌瞬间：① 新歌封面已在共享缓存（从列表滑进播放页时通常已缓存）
            //    → 同步秒显真实图，无缝切歌；② 没缓存 → 保留上一首真实图过渡，绝不露出
            //    渐变空层。色板同理保持旧值。真正的替换统一放到加载完成后；只有加载
            //    失败（这首确实拿不到封面）才在下面清空，杜绝「永久卡住显示上一首」。
            //    只从内存缓存取已加载过的图，不发任何网络请求（与已撤销的"按歌名补图"无关）。
            var quickImage: UIImage?
            if let songArt = song.artworkURL {
                quickImage = CoverCache.shared.image(for: songArt)
            }
            if quickImage == nil {
                // 搜索 / 第三方音源歌曲 artworkURL 常为空，但列表页滑进来时封面反查
                // 结果已按 fallback key 登记 —— 同步取回该 URL 再命中图片缓存即可秒显。
                for key in song.coverFallbackKeys {
                    if let resolved = CoverResolver.shared.url(for: key),
                       let cached = CoverCache.shared.image(for: resolved) {
                        quickImage = cached
                        break
                    }
                }
            }
            if let cached = quickImage {
                artwork = cached
                currentPalette = ArtworkPaletteEngine.palette(for: cached, seed: seed)
            }
        }
        Task { [weak self] in
            let image = await Self.loadArtwork(for: song)
            await MainActor.run { [weak self] in
                guard let self, self.artworkTaskID == song.id else { return }
                guard let image else {
                    // 🔴 2026-11-19：新歌所有反查都失败时，用用户指定的兜底图
                    //    （LocalImportFallback 蓝色音符唱片），而不是清空/沿用上一首。
                    //    这样播放页 / 沉浸大图 / 歌词页都统一显示兜底图，不再空白。
                    let fallback = LocalArtwork.fallbackImage()
                    self.artwork = fallback
                    self.currentPalette = ArtworkPaletteEngine.palette(for: fallback, seed: seed)
                    return
                }
                self.artwork = image
                withAnimation(.easeInOut(duration: 0.5)) {
                    self.currentPalette = ArtworkPaletteEngine.palette(for: image, seed: seed)
                }
                self.updateNowPlaying()
            }
        }
    }

    private static func loadArtwork(for song: Song) async -> UIImage? {
        // 🔴 2026-11-19：修「已下载歌曲封面模糊」。
        //    下载时侧车 art.png 是 CoverLoader.download 默认 300px 小图；旧逻辑一命中
        //    侧车就 return，永远走不到下面的 downloadHiRes(900) → 沉浸大图放大 300px
        //    就成了糊图（"时间你慢些走 FLAC 24bit"真机实锤）。
        //    新顺序：先尝试联网取高清（有 artworkURL / 按 key 反查），拿到就用高清；
        //    只有联网失败或无地址时，才回退本地侧车（断网仍有图，不空白）。
        //    内嵌封面仍作最后兜底。
        var url = song.artworkURL
        // 🔴 2026-11-19：修「已下载歌曲封面仍然模糊」（上一轮只改了顺序没生效）。
        //    下载歌曲从磁盘重建时 artworkURL 指向本地 300px 侧车（file://），
        //    它非空 → 旧的 `if url == nil` 永远不进反查分支 → downloadHiRes(file://)
        //    无法升级尺寸，直接返回 300px 侧车 → 沉浸大图放大成糊图。
        //    本地侧车一律当作「没有远程高清地址」，先按 hash/albumID 联网反查真实封面
        //    （酷狗 stdmusic/softhead 的 {size} 模板可到 1000px），拿到用高清；
        //    反查失败再在下面回退本地侧车，离线仍有图。
        if url?.isFileURL ?? true {
            url = await CoverResolver.shared.resolveCover(for: song.coverFallbackKeys)
        }
        if let url, let hi = await CoverLoader.downloadHiRes(url) {
            return hi
        }
        // 高清拿不到（离线 / 反查失败）→ 回退本地侧车，保证已下载歌曲离线不空白。
        if let local = DownloadManager.shared.localArtworkURL(for: song),
           let img = UIImage(contentsOfFile: local.path) {
            return img
        }
        guard let fileURL = DownloadManager.shared.localURL(for: song) else { return nil }
        let asset = AVURLAsset(url: fileURL)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in metadata where item.commonKey == .commonKeyArtwork {
            if let value = try? await item.load(.value), let image = value as? UIImage {
                return image
            }
        }
        return nil
    }

    // MARK: - 进度与通知

    private func installTimeObserver() {
        // ⚠️ 从 0.05s → 0.25s（4fps）—— 歌词 4fps 视觉完全流畅，
        // 但主线程工作量立刻砍掉 4×。之前 0.05s × 每秒 20 次回调里：
        // refreshLyric 每次扫完 100 行歌词（O(n)）+ bufferedFraction 读 loadedTimeRanges
        // + currentTime 节流桶比较 —— 叠加起来和 ScrollGesture 渲染抢 CPU 就卡顿。
        // 0.25s 足够歌词精准对齐（每首歌每行歌词持续至少 0.5s）。
        // 🔴 v2.5.39：观察器从 0.25s（4fps）提到 0.1s（10fps）——
        // 「歌词对不上」的一大来源就是**换行的量化误差**：4fps 时一行歌词的切换
        // 最多晚 250ms（叠加旧的 0.25s 提前高亮容差 → 最多早/晚半秒）。
        // refreshLyric 是二分查找 O(log n)，10fps 下开销仍可忽略；
        // 但 currentTime 的发布仍按 ~0.2s 节流（见下方判断），进度条不会跟着抖到 10fps。
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let rawTime = time.seconds.isFinite ? max(0, time.seconds) : 0

            // 🔴 2026-11-20：seek 未真正落到目标前，AVPlayer 可能仍报旧播放头。
            // 这时进度条和歌词都只认 seek 目标，避免「快进后歌词跳回旧行」。
            var syncTime = rawTime
            if let target = self.lyricSeekTarget {
                let reached = abs(rawTime - target) <= 0.30
                let expired = (self.lyricSeekDeadline?.timeIntervalSinceNow ?? -1) <= 0
                if reached || expired {
                    self.lyricSeekTarget = nil
                    self.lyricSeekDeadline = nil
                    syncTime = reached ? rawTime : target
                } else {
                    syncTime = target
                }
            }

            // 🔴 v2.9.8：真的开始出声了 → 「连续播不了就跳过」计数清零。
            // 这样只有真正连续的坏歌才会触发上限，正常歌播起来就恢复计数。
            if rawTime > 0.3, self.consecutiveSkipFailures > 0 {
                self.consecutiveSkipFailures = 0
            }

            // 🔴 逐字歌词同步修复：currentTime 改为每拍（0.25s 原始时间）即时发布，
            // 不再按 0.5s 桶节流。旧逻辑会让值滞后最多 0.5s，导致「新切到的当前句」
            // 在初始化（onAppear / syncBase）时读到一个落后的 currentTime → 逐字
            // 填充从一开始就慢半拍、整句都跟不上演唱。改为 4fps 即时发布后，新句
            // 初始化拿到的就是当前真实播放位置，填充起点精准。
            // 发布频率仍是 4fps，且仅 playback 订阅者（进度条 + 歌词）重算；
            // 四个主页面订阅的是 PlayerStore，不受 currentTime 影响（见 PlaybackProgress 文档）。
            // 🔴 观察器提到 10fps 后，currentTime 的发布仍按 ~0.2s 节流：
            // 进度条/缓冲条不需要 10fps，节流后主线程重建工作量不上升。
            if abs(syncTime - self.playback.currentTime) > 0.2 {
                self.playback.setCurrentTime(syncTime)
            }

            // duration：AVPlayerItem ready 后才会有精准值，即时 publish（变化只在切歌时发生一次）
            if let item = self.player.currentItem {
                let total = item.duration.seconds
                if total.isFinite, total > 0, total != self.playback.duration {
                    self.playback.duration = total
                }
            }

            // 歌词刷新用对齐后的时间（seek 门闩期间为 target）—— LRCParser.index 是二分 O(log n)，
            // 10fps 下每次只做 7 次比较（100 行歌词），完全不是瓶颈
            self.refreshLyric(at: syncTime)

            // 🔴 v2.8.3：今日听歌统计 —— 正在播放就按 tick（0.1s）累加时长，
            // 切换到一首新歌时首数 +1。「当前歌曲 id」变化即视为换歌，
            // 覆盖 play / 上一首下一首 / 随机 / 单曲循环各种路径。
            // 累加放进独立对象 TodayListenStats，避免每拍触发 PlayerStore 主树重算（TabBar 卡死）。
            if self.isPlaying {
                TodayListenStats.shared.addPlaying(0.1)
                if self.current?.id != self.lastCountedSongID {
                    self.lastCountedSongID = self.current?.id
                    TodayListenStats.shared.addSong()
                }
            }

            if let end = self.sleepTimerEnd, Date() >= end {
                self.sleepTimerEnd = nil
                self.pause()
            }
            // 每秒刷新一次锁屏信息 + 检查下一首预加载
            let wholeSecond = Int(rawTime)
            if wholeSecond != self.lastNowPlayingSecond {
                self.lastNowPlayingSecond = wholeSecond
                self.updateNowPlaying()
                self.triggerNextSongPreload()

                // 🛡️ 锁屏兜底：如果 player 意外停了（DidPlayToEndTime 可能被 iOS 吞掉），
                // rate==0 + 队列还有下一首 + 不是主动 pause + 不在 buffering → 自动前进
                if self.player.rate == 0,
                   self.queue.count > 1,
                   self.currentIndex < self.queue.count - 1,
                   !self.isBuffering,
                   self.duration > 0,
                   rawTime > self.duration - 2 {
                    Log.warn("播放", "锁屏兜底：检测到 player.rate==0 但还有下一首，自动 step(1)")
                    self.step(1, automatic: true)
                }

                // 🛡️ 后台 prepare 超时兜底：如果 URL 解析或 attach 卡了 >10s，强制跳下一首
                if self.isLoading,
                   self.queue.count > 1,
                   self.currentIndex < self.queue.count - 1 {
                    let now = Date().timeIntervalSince1970
                    if self.lastPrepareStart + 10 < now {
                        Log.warn("播放", "锁屏兜底：isLoading 超过 10s，自动 step(1)")
                        self.isLoading = false
                        self.step(1, automatic: true)
                    }
                }
            }
        }
    }


    // v3.0.7 新增：配置音频会话，支持蓝牙A2DP输出（小爱音箱/蓝牙耳机）
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // 🔴 v3.0.14：分步容错。iOS 27 上 setCategory 偶发抛 OSStatus -50（参数错误），
        //    旧版把 setCategory / setActive 包在同一个 do-catch 里，分类一旦设置失败，
        //    后面的 setActive 也被跳过，会话停在未激活 → 蓝牙无声。这里拆开：
        //    分类失败不再阻断激活，并把当前类别/输出打出来便于定位。
        do {
            // 🔴 v3.1.20：设置页「与其他音频同时播放」开关（默认关闭）。
            //    开启后用 mixWithOthers，本 App 的音量走 player.volume，互不干扰。
            let mix = UserDefaults.standard.bool(forKey: "aurora.mixWithOthers")
            try session.setCategory(.playback, mode: .default,
                                    options: mix ? [.mixWithOthers] : [])
        } catch {
            Log.error("播放", "setCategory 失败：\(error.localizedDescription)，当前类别=\(session.category.rawValue)")
        }
        // 单独的音量（0~1），与系统音量相加生效。
        player.volume = Self.outputVolumeFromDefaults()
        do {
            try session.setActive(true, options: [])
            let route = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            Log.info("播放", "AVAudioSession 配置完成，输出=[\(route)]")
        } catch {
            Log.error("播放", "setActive 失败：\(error.localizedDescription)")
        }
    }

    /// 🔴 v3.1.20：单独调节音量（设置页滑块 / 混音模式用），持久化在 UserDefaults。
    static func outputVolumeFromDefaults() -> Float {
        guard let v = UserDefaults.standard.object(forKey: "aurora.playerVolume") as? Double else { return 1 }
        return Float(max(0, min(1, v)))
    }

    /// 设置页改音量/混音开关后调用：立即生效，不用等下一次播放。
    func applyAudioOutputSettings() {
        configureAudioSession()
    }

    func setOutputVolume(_ volume: Double) {
        let clamped = max(0, min(1, volume))
        UserDefaults.standard.set(clamped, forKey: "aurora.playerVolume")
        player.volume = Float(clamped)
    }

    private func installNotifications() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                            object: nil,
                                            queue: .main) { [weak self] notification in
            guard let self, let item = notification.object as? AVPlayerItem, item === self.player.currentItem else { return }
            Log.info("播放", "AVPlayerItemDidPlayToEndTime — 自动前进下一首")
            self.recordHistory()
            self.step(1, automatic: true)
        })

        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: nil,
                                            queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            // 🔴 v3.0.11：以前只处理「旧设备移除」，蓝牙刚连上时走的是 .newDeviceAvailable，
            // 系统会把输出留在扬声器 —— 观感就是「连了耳机还是外放/没声」。
            // 这里先重压 A2DP 配置，再看播放头有没有被系统重置成 paused，续上。
            if reason == .newDeviceAvailable {
                self.routeChangeDebounceTimer?.invalidate()
                self.routeChangeDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    self.configureAudioSession()
                    let route = AVAudioSession.sharedInstance().currentRoute.outputs
                        .map { "\($0.portType.rawValue)" }
                        .joined(separator: ",")
                    Log.info("播放", "新音频设备接入，当前输出=[\(route)]")
                    if self.isPlaying, self.player.timeControlStatus != .playing {
                        self.resumePlayback()
                    }
                }
                return
            }
            guard reason == .oldDeviceUnavailable, self.isPlaying else { return }
            // v3.0.7 修复：蓝牙/小爱音箱路由抖动，延迟1.2s复检路由，恢复则继续播放，不再立刻pause
            self.routeChangeDebounceTimer?.invalidate()
            self.routeChangeDebounceTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
                guard let self else { return }
                let session = AVAudioSession.sharedInstance()
                let hasBluetoothOutput = session.currentRoute.outputs.contains { out in
                    out.portType == .bluetoothA2DP || out.portType == .bluetoothHFP
                }
                if hasBluetoothOutput {
                    Log.info("播放", "蓝牙路由恢复，继续播放，不暂停")
                    self.resumePlayback()
                } else {
                    self.pause()
                }
            }
        })

        // 电话/Siri/闹钟打断 → 自动恢复
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil,
                                            queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                Log.info("播放", "AVAudioSession interruption 开始，暂停")
                if self.isPlaying { self.pause() }
            case .ended:
                let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let shouldResume = (opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue) != 0
                Log.info("播放", "AVAudioSession interruption 结束，shouldResume=\(shouldResume)")
                if shouldResume, self.current != nil {
                    try? AVAudioSession.sharedInstance().setActive(true, options: [])
                    self.resumePlayback()
                }
            @unknown default: break
            }
        })

        observers.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                            object: nil,
                                            queue: .main) { [weak self] notification in
            guard let self, let item = notification.object as? AVPlayerItem, item === self.player.currentItem else { return }
            self.handlePlaybackFailure()
        })

        observers.append(center.addObserver(forName: .AVPlayerItemPlaybackStalled,
                                            object: nil,
                                            queue: .main) { [weak self] notification in
            guard let self, let item = notification.object as? AVPlayerItem, item === self.player.currentItem else { return }
            // 🔴 stall 恢复优化：先立即 play() + seek(0) 拉 AVPlayer 重新开始，
            // 3 秒没恢复就强制重新 prepare（换源，不用旧缓存）
            Log.info("播放", "缓冲卡顿（\(self.assetHost(of: item) ?? "?")），立即 seek+play 尝试恢复")
            self.isBuffering = true
            // 先尝试 seek 到当前位置（有时 stall 后 AVPlayer 的播放指针停了，seek 能重新触发拉流）
            let currentPos = item.currentTime()
            self.player.seek(to: currentPos, toleranceBefore: .zero, toleranceAfter: .zero)
            if self.isPlaying { self.player.play() }

            self.stallRecoveryTimer?.invalidate()
            self.stalledSongID = self.current?.id
            // 🔴 3 秒（之前 8 秒）—— 用户体感"几秒就卡"，必须更快响应
            self.stallRecoveryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                nonisolated(unsafe) let captured = self
                Task { @MainActor in
                    captured?.recoverFromStall()
                }
            }
        })

        observers.append(center.addObserver(forName: .AVPlayerItemNewErrorLogEntry,
                                            object: nil,
                                            queue: .main) { [weak self] notification in
            guard let self, let item = notification.object as? AVPlayerItem, item === self.player.currentItem else { return }
            if let log = item.errorLog(), let event = log.events.first {
                Log.error("播放", "播放器错误日志: code=\(event.errorStatusCode) \(event.uri ?? "")")
            }
        })
    }

    private func assetHost(of item: AVPlayerItem) -> String? {
        (item.asset as? AVURLAsset)?.url.host?.lowercased()
    }

    /// stall 自动恢复：优先用缓存的 URL 重新 attach 一次，
    /// 没有缓存就重新 prepare（可能换源）。attach 后强制 player.play() 确保重新启动。
    /// 🔴 关键：stall 很可能是 CDN token 过期 —— 强制清掉缓存，让 prepare 重新解析 URL！
    private func recoverFromStall() {
        stallRecoveryTimer?.invalidate()
        stallRecoveryTimer = nil
        guard stalledSongID == current?.id else { return }
        // 如果 AVPlayer 已经自己恢复了播放（rate > 0），直接跳过
        guard player.rate == 0 else {
            Log.info("播放", "stall 恢复定时器触发，但 rate 已经 > 0，跳过")
            return
        }
        let wasPlaying = isPlaying || player.rate > 0

        // 🔴 清掉当前歌曲的缓存 —— stall 大概率是 token 过期，必须重新解析
        if let current { resolvedURLCache.removeValue(forKey: current.id) }
        Log.info("播放", "stall 3 秒未恢复，清缓存并重新 prepare")

        // 🔴 stall 恢复也确保 AVSession 活跃
        try? AVAudioSession.sharedInstance().setActive(true, options: [])

        prepare(autoplay: wasPlaying)
    }

    /// 播放失败：如果是第三方地址，把该域名拉黑并换源重试一次。
    /// 同一首歌最多自动重试 1 次，再多就会把音源打熔断，殃及后面所有歌。
    private func handlePlaybackFailure() {
        guard let songID = current?.id else { return }
        // 🔴 v2.9.26：用 **item 身份** 去重，而不是 3 秒时间窗（详见属性注释）。
        // 同一种失败事件来自多个通知来源时才忽略；真正重试后的新 item 失败不会被吞。
        guard let failedItem = player.currentItem else { return }
        if let last = lastHandledFailedItem, last === failedItem {
            Log.warn("播放", "同一 item 重复报错，忽略（\(songID.prefix(8))）")
            return
        }
        lastHandledFailedItem = failedItem

        // 🔴 v3.0.14：https 证书 / TLS 校验失败时，先回退 http 重试一次。
        //    日志里酷狗部分 CDN 节点 https 证书无效（"此服务器的证书无效"），
        //    旧版直接拉黑换源；其实同节点的 http 地址往往能拉通。每首歌只回退一次，
        //    不拉黑 host、不计换源次数，避免 https/http 来回切换死循环。
        if let asset0 = failedItem.asset as? AVURLAsset,
           asset0.url.scheme?.lowercased() == "https",
           httpsFallbackSongID != songID {
            let errText = (failedItem.error?.localizedDescription ?? "").lowercased()
            let certHit = errText.contains("证书") || errText.contains("certificate")
                || errText.contains("tls") || errText.contains("secure")
                || errText.contains("信任") || errText.contains("trust")
            if certHit, let http = Self.toHTTP(asset0.url) {
                httpsFallbackSongID = songID
                resolvedURLCache.removeValue(forKey: songID)
                Log.warn("播放", "https 证书不可用，回退 http 重试：\(http.host ?? "")")
                attach(url: http, thirdParty: itemThirdParty, autoplay: true)
                return
            }
        }

        guard itemThirdParty,
              let asset = failedItem.asset as? AVURLAsset,
              let host = asset.url.host?.lowercased() else {
            playbackError = "播放失败，换个音源试试"
            pause()
            // 🔴 v2.9.8：原来这里只 pause 就停住了（用户反馈"播不了的歌不会跳过"）→ 改成自动跳下一首
            skipToNextAfterFailure(reason: "非第三方地址播放失败")
            return
        }
        Log.error("播放", "播放失败（\(host)），准备换源重试")
        if recoverySongID != current?.id {
            recoverySongID = current?.id
            recoveryAttempts = 0
        }
        guard recoveryAttempts < 1 else {
            playbackError = "这首歌暂时无法播放，去「我的 - 音源」看看"
            pause()
            // 🔴 v2.9.8：换源也救不回来 → 自动跳下一首
            skipToNextAfterFailure(reason: "换源重试用尽 \(host)")
            return
        }
        recoveryAttempts += 1
        // 🔴 v2.9.26：把坏节点拉黑 + 清掉当前歌的 URL 缓存，让重试真正换源。
        // 否则 prepare 命中缓存还是同一个坏 URL（如证书无效的 fs.youthandroid2.kugou.com），
        // 重新 attach 必然再次失败，而被去重逻辑吞掉 → 卡死在这一首。
        // 🔴 v3.0.13：失败 host 拉黑数量上限从 8 改为 16，并且改为「淘汰最旧」而非
        // 「满了全清」—— 全清会把刚拉黑的坏节点也放出来，等于没拉黑。
        failedHosts.insert(host)
        if failedHosts.count > 16, let oldest = failedHosts.first {
            failedHosts.remove(oldest)
        }
        resolvedURLCache.removeValue(forKey: songID)
        playbackError = "当前节点不可用，正在换源"
        prepare(autoplay: true)
    }

    /// 🔴 v2.9.8：这首播不了 → 自动跳下一首。
    ///
    /// 之前的行为是「报错 + 停住」，用户必须手动点下一首；现在统一自动跳过。
    /// 三重保险，防止把队列快速耗光或陷入死循环：
    /// ① 连续失败超过 3 首就停下（真的整队都坏了就别再翻了）；
    /// ② 队列只有 1 首时不跳（跳了还是它）；
    /// ③ 单曲循环模式改用 automatic=false —— step() 里 automatic+single 会
    ///    「seek(0)+play」重播同一首（等于死循环），必须让它真正前进到下一首。
    private func skipToNextAfterFailure(reason: String) {
        consecutiveSkipFailures += 1
        // 🔴 v2.9.19：不再固定「连续 3 首」就停。改为把整队能播的歌都试一遍——
        // 连续失败超过【队列长度】才停（真的整队都坏了就别再翻了，避免死循环）。
        // 这样前面几首解析失败不会直接掐掉整段播放，能跳到后面可播的歌继续放。
        guard consecutiveSkipFailures <= queue.count else {
            Log.error("播放", "整队 \(queue.count) 首都播不了，停止自动跳过（\(reason)）")
            playbackError = "整队都无法播放，已停止"
            return
        }
        guard queue.count > 1 else {
            Log.warn("播放", "队列只有 1 首，不自动跳过（\(reason)）")
            return
        }
        // 随机播放用 automatic=true（不污染 shuffleHistory，回退时能回到原位）
        let automatic = (mode != .single)
        // 🔴 v3.0.14：退避从 0.4s 加大到 1.2s。音源熔断/大面积不可用时，旧版每 0.4s
        //    秒跳一首，队列在十几秒内被翻完，体感就是「一首歌接一首歌地跳、没声音」。
        //    拉长间隔给后续音源留出恢复窗口，也避免失败事件雪崩式触发。
        Log.warn("播放", "自动跳过当前歌曲（\(reason)）")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.step(1, automatic: automatic)
        }
    }

    private func recordHistory() {
        guard let song = current else { return }
        LibraryStore.shared.recordHistory(song)
    }

    // MARK: - 锁屏 / 控制中心

    /// 🔴 锁屏 / 车机（CarPlay）标题显示的文本：有歌词时 = 当前歌词行，
    /// 无歌词 / 纯音乐 / 未开始 = 歌名（回退）。
    private var nowPlayingDisplayTitle: String {
        if let idx = lyricState.currentIndex, lyrics.indices.contains(idx) {
            let line = lyrics[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { return line }
        }
        return current?.title ?? ""
    }

    private func updateNowPlaying() {
        guard let song = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            // 🔴 v2.5.48：标题改显当前歌词行（车机同款），歌手仍是副标题
            MPMediaItemPropertyTitle: nowPlayingDisplayTitle,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album.isEmpty ? "Aurora Music" : song.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.toggle()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.step(1)
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.step(-1)
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
        // 注意：±15 秒跳转命令不能注册——锁屏的传输键位是互斥的，
        // 注册了 skip 命令 iOS 就只显示 ±15，把上一首/下一首藏起来。
        // 明确禁用，锁屏才会显示 ⏮ ⏭。
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            self?.mode = event.repeatType == .one ? .single : .order
            return .success
        }
    }

    // MARK: - 播放模式

    func cycleMode() {
        mode = PlaybackMode(rawValue: (mode.rawValue + 1) % PlaybackMode.allCases.count) ?? .order
        Haptics.light()
    }
}

enum Haptics {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func soft() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - 🔴 v2.8.3 今日听歌统计

/// 今日听歌时长（秒）+ 听歌首数。
/// 独立成 ObservableObject（参照 PlaybackProgress 的设计）：累加频率是每 0.1s 一拍，
/// 若直接塞进 PlayerStore 会让四个主页面跟着整树重算（TabBar 卡死）。这里只在
/// 切歌 / 每 15s 落盘时手动发送一次 objectWillChange，UI 不会因此抖动。
/// ⚠️ seconds / songs 故意**不**用 @Published：每拍都发布会拖垮主页面，
/// 改为手动在 flush 时 objectWillChange.send()。
final class TodayListenStats: ObservableObject {
    static let shared = TodayListenStats()

    private(set) var seconds: Int = 0
    private(set) var songs: Int = 0

    private let keySec   = "aurora.todayListen.seconds"
    private let keySongs = "aurora.todayListen.songs"
    private let keyDate  = "aurora.todayListen.date"
    private var lastFlush = Date()
    /// 🔴 v2.8.6：不足 1 秒的零头（0.1s 一拍凑整用）
    private var pendingSeconds: Double = 0

    private init() { load() }

    private func load() {
        let d = UserDefaults.standard
        let today = Self.todayKey()
        let savedDate = d.string(forKey: keyDate) ?? ""
        if savedDate == today {
            seconds = d.integer(forKey: keySec)
            songs   = d.integer(forKey: keySongs)
        } else {
            // 跨天：清零并记上当天的日期戳
            seconds = 0; songs = 0
            d.set(today, forKey: keyDate)
            d.set(0, forKey: keySec)
            d.set(0, forKey: keySongs)
        }
    }

    /// 由 PlayerStore 的 0.1s 时间观察器调用：正在播放就按 tick 近似累加时长。
    /// 🔴 v2.8.6：之前 `Int(delta.rounded())` 把每拍 0.1s 取整成 0 —— 听歌时长永远 0 秒。
    /// 改成小数累加、凑满 1 秒才进整数字段。
    func addPlaying(_ delta: Double) {
        pendingSeconds += delta
        if pendingSeconds >= 1 {
            let whole = Int(pendingSeconds)
            seconds += whole
            pendingSeconds -= Double(whole)
            maybeFlush()
        }
    }

    /// 一首新歌开始播放时调用：首数 +1 并立刻落盘发布。
    func addSong() {
        songs += 1
        flush(force: true)
    }

    /// 切到后台 / 退出前手动落盘，避免统计丢失。
    func flush(force: Bool) {
        lastFlush = Date()
        let d = UserDefaults.standard
        d.set(seconds, forKey: keySec)
        d.set(songs,   forKey: keySongs)
        d.set(Self.todayKey(), forKey: keyDate)
        if force { objectWillChange.send() }
    }

    private func maybeFlush() {
        let now = Date()
        if now.timeIntervalSince(lastFlush) >= 15 {
            flush(force: true)
        }
    }

    static func todayKey() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// 形如「2 小时 13 分」/「13 分」/「45 秒」。
    var formattedDuration: String {
        let s = max(0, seconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        if h > 0 { return "\(h) 小时 \(m) 分" }
        if m > 0 { return "\(m) 分" }
        return "\(s) 秒"
    }
}
