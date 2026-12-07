import SwiftUI
import UIKit

/// 发现页（新版）。Tab 栏 → 搜索框 → 2×2 宫格卡片 → 心情问候 + 歌曲列表 → 热门榜单。
struct DiscoverView: View {
    @EnvironmentObject private var store: PlayerStore
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var kugouAuth = KugouAuth.shared
    @State private var feed = DiscoverFeed()
    @State private var isLoading = false
    /// 🔴 v3.1.6：本页是否已经做过首次强制加载。之后重新进入本页不再 force 重拉，
    /// 避免「每次进推荐页图片全部重新加载」。
    @State private var didInitialLoad = false
    @State private var errorMessage: String?
    /// 🔴 2026-11-12：冷启动「一个内容都没拿到」时的自动补试次数（最多 2 轮）。
    @State private var autoRetryCount = 0
    @State private var guessSongs: [Song] = []
    /// 🔴 2026-11-13：猜你喜欢的「备用池」——去重后不足 30 首时从这里补齐，
    /// 里面全是酷狗真实榜单数据，绝不再用「每日推荐」那一批。
    @State private var guessPool: [Song] = []
    @State private var isLoadingGuess = false
    @State private var dailySongs: [Song] = []
    @State private var hotArtists: [Artist] = []
    /// 🔴 2026-11-09：新增「歌手」Tab —— 全部歌手（首页热门 + 继续分页补齐），
    /// 按英文名/拼音首字母分组 A–Z，右侧字母条快速定位。
    @State private var allArtists: [Artist] = []
    @State private var isLoadingArtists = false
    @State private var artistsLoaded = false
    /// 🔴 2026-11-12：歌手 Tab 改成「滚到底再加载下一批」，不再进 Tab 就翻完 25 页。
    @State private var artistPage = 0
    @State private var hasMoreArtists = true
    /// 🔴 2026-11-12：连续「整批都是重复歌手」的次数；连续 2 批才判定到底，
    ///    避免单次网络抖动 / 翻页偶发重复就提前结束（只显示 80 位的元凶之一）。
    @State private var artistEmptyStreak = 0
    @State private var isLoadingMoreArtists = false
    /// 🔴 2026-11-12 第三轮：歌手分组结果缓存。
    ///    `artistGroups` 原来是 computed property，页面每次 body 重算都会对
    ///    【全部 1000+ 位歌手】重新做字典分组 + 组内排序，滚动时累积成主线程卡顿。
    ///    现在只在数据 / 搜索词变化时算一次，body 只读缓存。
    @State private var artistGroupsCache: [ArtistGroup] = []
    @State private var filteredArtistGroupsCache: [ArtistGroup] = []
    /// 后台自动补齐任务只跑一条，切 Tab 回来时恢复而不重复起任务。
    @State private var artistAutoLoading = false
    /// 🔴 2026-11-09：歌手 Tab 的搜索框只过滤本页已加载的歌手，不跳全局搜索。
    @State private var artistQuery = ""
    // 🔴 v2.9.17：热门歌手专辑板块数据（歌手 + 他的一张专辑），从 hotArtists 现拉。
    @State private var artistAlbums: [ArtistAlbum] = []
    /// 🔴 v3.0.60：热门歌手专辑板块的「正方形播放器」当前专辑 + 已拉到的歌曲。
    @State private var albumPlayerPair: ArtistAlbum?
    @State private var albumPlayerSongs: [Song] = []
    @State private var isLoadingAlbumPlayer = false
    /// 🔴 v3.0.71：右侧黑胶列 = 「还没推进播放器的专辑队列」（按加载顺序）。
    ///    之前用「pairs 里排除当前那张」，推掉第二张后第一张又跑回列首，
    ///    看起来就只有两张唱片来回换。现在推过一张就从队列里真正移除。
    @State private var artistAlbumRemaining: [ArtistAlbum] = []
    /// 🔴 v3.0.61：右侧黑胶滑动列的位移/吸附索引。
    @State private var vinylIndex = 0
    /// 🔴 v3.0.67：拖拽位移改用 GestureState —— 手势被打断/取消时它自己归零，
    ///    不会再出现「拖到一半松手没反应、位置卡住不动」的状态残留。
    @GestureState private var vinylDrag: CGFloat = 0
    @State private var playingArtistID: String?
    @State private var recommendedPlaylists: [Playlist] = []
    /// 🔴 v3.1.2：「我的歌单」——登录酷狗后拉到的收藏歌单（版式与歌单推荐一致）。
    @State private var myPlaylists: [Playlist] = []
    /// 🔴 v3.2.4：同一个账号下的「自建歌单」列表（isFav == false），长按卡片时切换过去。
    @State private var myOwnPlaylists: [Playlist] = []
    /// 🔴 v3.3.6：卡位分组三态循环 —— 0 私藏歌单 / 1 自建歌单 / 2 收藏专辑。
    /// 之前是 Bool 记「是否自建」，本轮加入收藏专辑分组后改成 Int 持久化。
    @AppStorage("aurora.myPlaylistMode") private var myPlaylistMode: Int = 0
    @State private var squarePage = 1
    @State private var squareTotal = 0
    @State private var isLoadingMore = false
    @State private var selectedTab: DiscoverTab = .recommend
    @State private var pendingArtist: Artist?

    // 🔴 2026-11-12：横幅轮播的 @State / Timer 已抽到独立子视图 AdBannerCarousel。
    //    挂在整页上时，每 4 秒一次 withAnimation 都会让 DiscoverView 整页 body
    //    重算（十几个推荐板块 + 歌手 A–Z 全量分组），是主页偶发卡死的主因之一。
    // 🔴 2026-11-11：榜单卡片背景的 3 秒轮播已删除 —— 每轮换 url 都强制重建
    //    CoverImage（.id 变化 → @State 清空 → .task 重新联网），弱网下新图根本来不及
    //    加载就又换下一张，用户看到的永远是一片灰底 + 模糊，也就是「图片显示不出来 /
    //    被毛玻璃盖住」。现在固定用该榜第 1 首歌的封面，与标题图标、第 1 行小封面
    //    同源，缓存必命中，打开即显示。

    // 歌单页搜索（搜索歌单而不是歌曲）
    @State private var playlistQuery = ""
    @State private var playlistSearchResults: [Playlist] = []
    @State private var playlistSearchTotal = 0
    @State private var playlistSearchPage = 1
    @State private var isSearchingPlaylists = false
    @State private var playlistSearchExhausted = false

    // 榜单页：每个榜单的前 3 首预览（rankID → 歌曲）
    @State private var rankPreviewSongs: [String: [Song]] = [:]
    /// 顶部宫格横翻页码
    @State private var rankCardPage = 0

    // 三个新推荐板块
    @State private var ktvSongs: [Song] = []
    @State private var classicSongs: [Song] = []
    /// 🔴 v2.9.7(二)：「DJ推荐」板块数据池（经典推荐下面新加的板块）
    @State private var djSongs: [Song] = []
    @State private var newSongs: [Song] = []
    /// 🔴 2026-11-11：新歌推荐独立加载，防重入（下拉刷新与首屏 task 可能同时发起）。
    @State private var isLoadingNewSongs = false
    /// 🔴 v3.0.28：「抖音热歌推荐」板块数据（短视频热歌榜 52144）。
    @State private var douyinSongs: [Song] = []
    /// 🔴 v3.0.40：榜单推荐横滑三卡的后两张（网络热歌榜 82831 / 百万收藏榜 85432）。
    @State private var netHotSongs: [Song] = []
    @State private var millionSongs: [Song] = []
    /// 🔴 v3.0.50：榜单推荐横滑加入酷狗 TOP500 旗舰榜（排第一）。
    @State private var top500Songs: [Song] = []
    /// 🔴 v3.0.50：猜你喜欢下面「按收藏歌手推荐」板块数据。
    @State private var favArtistName: String = ""
    @State private var favArtistSongs: [Song] = []
    @State private var isLoadingFavArtist = false
    /// 🔴 v3.0.58：「喜欢听什么歌的人也喜欢听」——种子取酷狗收藏歌单里随机一首。
    @State private var peopleAlsoLikeSongs: [Song] = []
    @State private var peopleAlsoLikeSeedTitle: String = ""
    @State private var isLoadingPeopleAlsoLike = false
    /// 🔴 v3.0.58：「相似推荐」——种子取本地收藏里随机一首。
    @State private var similarLikeSongs: [Song] = []
    @State private var similarLikeSeedTitle: String = ""
    @State private var isLoadingSimilarLike = false
    @State private var rankBigCardPage = 0
    /// 🔴 v2.9.6：「至臻音质」主题歌单的歌曲（供「歌单推荐」大卡使用）
    @State private var hallSongs: [Song] = []

    /// 🔴 2026-11-13：骨架屏的「延迟许可」。
    /// 冷启动 0.4 秒内数据就回来时根本不显示骨架，避免闪一下灰块；
    /// 只有真正等得久（且本机没有任何快照）才允许出现。
    @State private var skeletonAllowed = false

    /// 🔴 2026-11-13：**启动即有内容**。
    /// 从本地快照同步恢复首屏数据（内存缓存，只有进程首次读盘，<10ms）。
    /// 这样 `feed.isEmpty == false`，启动时不会命中 `FeedSkeleton()`；
    /// 随后 `.task` 里的 `load(force: true)` 在后台静默刷新，界面不会空窗。
    init() {
        let cached = DiscoverFeedCache.shared.load()
        _feed = State(initialValue: cached?.feed ?? DiscoverFeed())
        _guessSongs = State(initialValue: cached?.guessSongs ?? [])
        _guessPool = State(initialValue: cached?.guessPool ?? [])
        _dailySongs = State(initialValue: cached?.dailySongs ?? [])
        _dailyPick = State(initialValue: cached.flatMap { $0.dailyPick })
        _guessPick = State(initialValue: cached.flatMap { $0.guessPick })
        _hotArtists = State(initialValue: cached?.hotArtists ?? [])
        _recommendedPlaylists = State(initialValue: cached?.recommendedPlaylists ?? [])
        _ktvSongs = State(initialValue: cached?.ktvSongs ?? [])
        _classicSongs = State(initialValue: cached?.classicSongs ?? [])
        _djSongs = State(initialValue: cached?.djSongs ?? [])
        _newSongs = State(initialValue: cached?.newSongs ?? [])
        _douyinSongs = State(initialValue: cached?.douyinSongs ?? [])
        _hallSongs = State(initialValue: cached?.hallSongs ?? [])
    }

    /// 榜单 Tab 展示的榜单（按酷狗「排行榜」页顺序排列）。
    /// 截图里 15 个榜：未音原创榜 / AI音乐榜 / 华语流行音乐原创榜 / 原创音乐榜
    /// 这 4 个 2026 新榜酷狗公开接口还没放出来（rank/list 只有 56 个旧榜），
    /// 等接口放出来再把 rankid 补这里即可。
    /// 旧白名单里的 18016(新歌推荐榜)/21845(华语金曲榜)/96069(会员热歌榜) 已从
    /// rank/list 下线，一并移除；真正的会员热歌榜是 35811。
    static let rankOrder: [String] = [
        "49225",  // 80后热歌榜
        "49223",  // 90后热歌榜
        "49224",  // 00后热歌榜
        "35811",  // 会员热歌榜
        "33166",  // 欧美金曲榜
        "33163",  // 影视金曲榜
        "65234",  // 儿歌榜
        "60170",  // 闽南语榜
        "46910",  // 综艺新歌榜
        "30972",  // 酷狗音乐人原创榜
        "37361",  // 酷狗识曲榜
        "82831",  // 网络热歌榜
        "6666",   // 飙升榜
        "52144",  // 短视频热歌榜
        "24971",  // DJ热歌榜
        "85432",  // 百万收藏榜
    ]

    /// 🔴 v2.5.50：热门歌手横向翻页的当前页码（每页 5 行）

    var body: some View {
        // 🔴 2026-11-09：外层包 ScrollViewReader —— 新增「歌手」板块的右侧 A–Z
        //    快速定位要 scrollTo 到分组锚点。与「我的音乐 → 下载歌曲」的
        //    DownloadIndex 同一套做法（overlay 挂在 ScrollView 上、不随内容滚）。
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // 🔴 2026-11-12：只有【所有板块】都空才展示「加载失败」。
                    //    以前只看 feed.isEmpty（= 榜单空），榜单接口偶发失败就把
                    //    已经加载好的猜你喜欢/每日推荐全部盖掉，逼用户点重试。
                    if let errorMessage,
                       feed.isEmpty,
                       guessSongs.isEmpty, dailySongs.isEmpty,
                       hotArtists.isEmpty, recommendedPlaylists.isEmpty,
                       ktvSongs.isEmpty, classicSongs.isEmpty,
                       djSongs.isEmpty, newSongs.isEmpty, hallSongs.isEmpty {
                        errorState(errorMessage)
                    } else if isLoading, feed.isEmpty, skeletonAllowed {
                        // 🔴 2026-11-10：首屏加载不再用菊花，按推荐 Tab 真内容摆骨架 + 匀速扫光。
                        // 🔴 2026-11-13：加了本地快照 + 0.4s 延迟许可后，正常启动根本走不到这里；
                        //    只有「首次安装、本机无任何快照且网络确实慢」才会出现骨架。
                        FeedSkeleton()
                    } else {
                        // 歌单 Tab：搜索框变成「搜索歌单」；其它 Tab 保持全局搜索入口
                        if selectedTab == .playlists {
                            playlistSearchBar
                        } else {
                            // 🔴 2026-11-09：推荐 Tab「横幅广告上面的搜索框」移除（用户要求）；
                            //    歌手 Tab 换成「只搜本页歌手」的本地过滤框；其余 Tab 保持全局搜索入口。
                            if selectedTab == .artists {
                                artistSearchBar
                            } else if selectedTab != .recommend {
                                searchEntry
                            }
                            // 🔴 v3.0.34：原横幅广告移除，改成图片样式的大入口卡片。
                            // 🔴 v3.0.35：下方小入口卡片移除，下载/实验室入口移入设置页。
                            if selectedTab == .recommend {
                                topEntryCards
                            }
                        }
                        tabContent
                    }
                }
                .id("tab-top")
                .padding(.bottom, 24)
                // 🔴 歌手板块右侧字母索引留出空间，避免挡住歌手行。
                .padding(.trailing, selectedTab == .artists ? 18 : 0)
            }
            // 🔴 2026-11-09：歌手板块右侧 A–Z 快速定位条（只列筛选后实际有歌手的字母）
            .overlay(alignment: .trailing) {
                if selectedTab == .artists {
                    ArtistLetterIndex(letters: filteredArtistGroups.map(\.letter), proxy: proxy)
                        .padding(.trailing, 3)
                }
            }
            .onChange(of: selectedTab) { tab in
                withAnimation { proxy.scrollTo("tab-top", anchor: .top) }
                if tab == .artists { Task { await startArtistLoading() } }
            }
            // 🔴 搜索框只过滤本页已加载歌手，词变了重算一次分组缓存。
            .onChange(of: artistQuery) { _ in refreshArtistGroups() }
            // 🔴 v3.1.8：刚开始没登录 / 登录态恢复时，补拉一次私藏歌单，避免板块整块不出现。
            .onChange(of: kugouAuth.isLoggedIn) { logged in
                if logged { Task { await loadMyPlaylists(force: true); await refreshAlbumMirror() } }
            }
            // 🔴 v3.1.12：在任何页面收藏 / 取消收藏 / 删除 / 新建了酷狗歌单后，这里跟着刷新。
            .onReceive(NotificationCenter.default.publisher(for: .kugouPlaylistsDidChange)) { _ in
                Task { await loadMyPlaylists(force: true) }
                Task { await refreshAlbumMirror() }
            }
            // 🔴 v2.9.6(修正)：酷狗风格背景 —— 顶部淡蓝渐变钉在页面顶部，上滑不消失。
            // 渐变挂在 ScrollView 自身的背景上（相对可视区域固定），而不是滚动内容里。
            .kugouPinnedTopFade(height: 280)
            .refreshable { await load(force: true) }
            .task {
                // 🔴 v3.1.6：修「每次进推荐页图片全部重新加载」。
                //    旧版每次出现都 `load(force: true)`：每日推荐/猜你喜欢/热门歌手整体重拉，
                //    数据一换 → 封面 URL 一换 → 图片重新下载 + 占位闪一下。
                //    现在只在本页首次出现时强制拉一次，之后返回本页直接复用已有数据与封面缓存；
                //    下拉刷新仍然走 refreshable 的 force 全量刷新，跨天由 load() 自己判断 dailyStale。
                if didInitialLoad { return }
                didInitialLoad = true
                // 🔴 2026-11-13：启动时不再等「feed 为空」才加载。
                //    本地快照已经让首帧有内容，这里静默刷新（force 会重拉每日推荐 /
                //    猜你喜欢 / 热门歌手，并在 load() 内并发发起新歌推荐），
                //    界面全程不空窗，也不会因为 isLoading 命中骨架屏。
                //    ⚠️ 新歌推荐仍由 load(force:) 里的非结构化 Task 并发发起
                //    （.task 随视图消失会被取消，那条链路不会）。
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    // 只有「本机无快照 + 0.4s 还没出内容」才允许显示骨架。
                    if isLoading, feed.isEmpty { skeletonAllowed = true }
                }
                await load(force: true)
                // 🔴 v3.1.8：首屏那一次拉私藏歌单偶尔会因为登录态/设备注册还没就绪而返回空，
                //    板块整块不显示。这里再补拉一次（只补一次，不循环）。
                if kugouAuth.isLoggedIn, myPlaylists.isEmpty {
                    _ = try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await loadMyPlaylists(force: true)
                }
                if kugouAuth.isLoggedIn {
                    await refreshAlbumMirror()
                }
            }
            // 🔴 2026-11-13 第二轮：这里原来还挂了两条并发链路，都是「两栏重复 / 首页卡死」的元凶：
            //    ① `Task { await loadGuess() }` —— 猜你喜欢与 load() 里的串行链抢着写 @State，
            //       常常在「两栏去重」跑完之后才把**未去重的原始数据**写回来；
            //    ② `Task { await BannerConfig.shared.pullCloud() }` 每进一次发现页就拉一遍
            //       十几 MB 的云端横幅大图，解码全压在主线程上（iPhone 14 偶发卡死）。
            //       横幅已改成本机设置、不读写服务器，这条链路整体删除。
            //    另外 `.task(id: 登录态) { await loadDailySongs() }` 也会绕过去重单独重拉每日推荐，
            //    一并移除；每日推荐由 load() 按自然日统一刷新。
            .navigationBarTitleDisplayMode(.inline)
            // 🔴 v2.9.6：状态栏/导航栏那一段刷成淡蓝，和下面的渐变带连成一片
            .kugouNavigationBarTint()
            // 🔴 2026-11-12：修「有些用户顶栏跟系统状态栏间距太大」。
            //    旧版空标题的 inline 导航栏（约 44pt）**再加**一层
            //    safeAreaInset(edge:.top) 放 tab 行，等于顶部叠了两层占位，
            //    状态栏到「推荐/歌单/榜单」之间空出一大块淡蓝。
            //    现在把 tab 行放进导航栏 principal：导航栏本来就钉在状态栏
            //    正下方、实色 appearance 会挡住上滑穿帮，既消掉多余间距，
            //    也不隐藏导航栏（不影响 push 出去的二级页）。
            .toolbar {
                ToolbarItem(placement: .principal) {
                    // 🔴 第十八轮：固定色，不受沉浸式页残留的 dark trait 影响
                    //    （与 UINavigationBar 的 appearance 代理严格同值）。
                    tabBar.background(AppStyle.pinnedTabBarColor)
                }
            }
            // 🔴 底部留白已由 RootView 的 .safeAreaInset(edge:.bottom) 统一处理
            // （播放条现在是 TabView 的 inset 内容，不是浮层）。
            // 这里再 inset 一次会变成双重留白。
            // 监听全局歌手导航通知
            .onReceive(NotificationCenter.default.publisher(for: .navigateToArtist)) { note in
                guard let song = note.object as? Song else { return }
                pendingArtist = Artist(id: "kw:\(song.artist)",
                                       name: song.artist.trimmingCharacters(in: .whitespaces),
                                       coverURL: song.artworkURL)
            }
            .background(
                NavigationLink(isActive: Binding(
                    get: { pendingArtist != nil },
                    set: { if !$0 { pendingArtist = nil } }
                )) {
                    if let artist = pendingArtist {
                        ArtistDetailView(artist: artist)
                    }
                } label: { EmptyView() }
            )
        }
    }

    // MARK: Tab 栏

    private var tabBar: some View {
        HStack(alignment: .bottom, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {  // 24→16 缩小间距
                ForEach(DiscoverTab.allCases, id: \.self) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { selectedTab = tab }
                    } label: {
                        VStack(spacing: 6) {
                            Text(tab.title)
                                .font(.system(size: 14, weight: selectedTab == tab ? .semibold : .regular))  // 16→14
                                .foregroundStyle(selectedTab == tab ? AppStyle.accent : AppStyle.primaryText)
                                .fixedSize()  // 🔴 禁止截断
                                .lineLimit(1)  // 🔴 单行
                            Capsule()
                                .fill(selectedTab == tab ? AppStyle.accent : Color.clear)
                                .frame(width: tab.title.count == 2 ? 18 : 24, height: 3)
                        }
                        .frame(minWidth: 0)  // 🔴 允许压缩
                    }
                    .buttonStyle(.plain)
                }
            }
            // 🔴 2026-11-16：与横幅广告左边缘对齐。principal 工具栏自带约 16pt
            //    左右边距，这里再垫 12pt 会让「推荐」比横幅右移 12pt。
            .padding(.leading, 0)

            Spacer(minLength: 0)

            VStack(spacing: 2) {
                // 🔴 2026-11-13：登录态标识（绿点 + 已连接）放在名字上方（kugouAvatar 内部）
                kugouAvatar
            }
            // 🔴 2026-11-15 第十八轮：用户要求「登录后的头像 / 已连接 / 名字继续往右移」。
            //    · 登录态 -6 → -14（再右移 8pt，工具栏自带约 16pt 安全边距，
            //      负 padding 是**布局内**右移，仍留约 2pt，不会越界）；
            //    · 未登录态保持 -6：窄「登录」按钮再往右就贴近边缘，第十六轮
            //      `.offset(x: 36)` 把它整块推出屏幕的教训不能重演；
            //    · 上移 `.offset(y: -4)` 保持不变（y 方向不参与布局，安全）。
            .padding(.trailing, kugouAuth.isLoggedIn ? -14 : -6)
            .offset(y: -4)
        }
        .frame(height: 40)
    }

    /// 🔴 2026-11-13 第七轮：酷狗账号登录后的「已连接」不再写死绿色，
    ///    改成接入音源健康状态（见文件末尾 `SourceStatusBadge`）：
    ///    音源列表里是绿点（可用）就绿、红点（无用）就红；发光圈也改小了。
    ///    未登录但登录了云账号时仍保留原来的「管理员」文字标识。
    @ViewBuilder
    private var accountStatusBadge: some View {
        if kugouAuth.isLoggedIn {
            SourceStatusBadge()
        }
    }

    @ViewBuilder
    private var kugouAvatar: some View {
        if kugouAuth.isLoggedIn {
            NavigationLink {
                KugouAccountCenter()
            } label: {
                HStack(spacing: 5) {
                    CoverImage(url: kugouAuth.avatarURL,
                               fallbackKeys: ["kg-user:\(kugouAuth.userId)"],
                               seed: kugouAuth.nickname,
                               size: 30, corner: 5)  // 🔴 v2.8.4 头像改方形；🔴 v3.0.15 圆角统一 5
                    // 🔴 2026-11-13：登录态显示在「名字」上方（绿点 + 已连接）
                    // 🔴 2026-11-15：整块固定宽度 78pt —— 昵称长短变化不该把
                    //    右侧这一块（连同绿点）在 Spacer 上推来推去。
                    VStack(alignment: .leading, spacing: 1) {
                        accountStatusBadge
                        Text(kugouAuth.nickname.isEmpty ? "酷狗" : kugouAuth.nickname)
                            .font(.system(size: 13, weight: .medium))  // 12→13
                            .foregroundStyle(AppStyle.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(width: 78, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
        } else {
            Button {
                NotificationCenter.default.post(name: .auroraShowKugouLogin, object: nil)
            } label: {
                HStack(spacing: 3) {
                    // 酷狗品牌登录图标（绿圆白话筒），替代通用 SF Symbol
                    KugouLogoIcon(size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        accountStatusBadge
                        Text("登录")
                            .font(.system(size: 13, weight: .medium))  // 12→13
                            .foregroundStyle(AppStyle.secondaryText)
                    }
                    // 🔴 未登录态也固定宽度，登录/登出切换时整块宽度不跳，绿点不飘。
                    .frame(width: 40, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: 搜索入口

    private var searchEntry: some View {
        NavigationLink {
            SearchView()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(AppStyle.secondaryText)
                Text("搜索歌曲、歌手、专辑")
                    .font(.system(size: 13))
                    .foregroundStyle(AppStyle.secondaryText)
                Spacer()
                Image(systemName: "mic")
                    .font(.system(size: 13))
                    .foregroundStyle(AppStyle.secondaryText.opacity(0.7))
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    // MARK: 🔴 v3.0.34 顶部入口大卡片（替代原横幅广告）

    /// 🔴 v3.0.35：顺序固定为 每日推荐 → 会员热歌榜 → 酷狗飙升榜 → 欧美金曲榜；
    /// 卡片封面用该列表第一首歌的专辑图；右下播放键可直接播放整份列表。
    private var topEntryCards: some View {
        // 🔴 v3.0.39：改用「当前播放歌是否属于本列表」判定（之前只比 queueID，
        //    从详情页播放时 queueID 是歌单 id 而非 "daily"，导致封面不跟随）。
        let dailyCurrent = store.current.flatMap { cur in dailySongs.first { $0.id == cur.id } }
        // 🔴 v3.2.4：没在播这张列表时，封面从列表里随机挑一首，不再死死钉在第一首。
        let dailyDisplay = dailyCurrent ?? entryPicks["daily"] ?? dailySongs.first
        let dailyActive = dailyCurrent != nil
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                NavigationLink {
                    PlaylistDetailView(
                        playlist: Playlist(id: "local-daily", name: "每日推荐",
                                           coverURL: dailySongs.first?.artworkURL,
                                           trackCount: dailySongs.count,
                                           creatorName: "Aurora 推荐", source: .kugou),
                        initialSongs: dailySongs)
                } label: {
                    topEntryCard(title: "每日推荐", subtitle: "今日限定好歌推荐",
                                 gradient: [Color(red: 0.16, green: 0.20, blue: 0.42),
                                            Color(red: 0.08, green: 0.10, blue: 0.24)],
                                 coverURL: dailyDisplay?.artworkURL,
                                 fallbackKeys: dailyDisplay?.coverFallbackKeys ?? [])
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottomTrailing) {
                    entryPlayButton(isPlaying: dailyActive && store.isPlaying) {
                        if dailyActive { store.toggle() } else { playDailyEntry() }
                    }
                }

                rankEntryCard(rankID: "35811", title: "会员热歌榜", subtitle: "会员专享好歌",
                              gradient: [Color(red: 0.45, green: 0.30, blue: 0.75),
                                         Color(red: 0.28, green: 0.18, blue: 0.55)])
                rankEntryCard(rankID: "6666", title: "酷狗飙升榜", subtitle: "飙升最快新歌",
                              gradient: [Color(red: 0.95, green: 0.55, blue: 0.25),
                                         Color(red: 0.85, green: 0.35, blue: 0.15)])
                rankEntryCard(rankID: "33166", title: "欧美金曲榜", subtitle: "欧美流行金曲",
                              gradient: [Color(red: 0.95, green: 0.35, blue: 0.42),
                                         Color(red: 0.80, green: 0.20, blue: 0.30)])
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        // 榜单卡片封面取首曲专辑图 → 先把这 3 个榜的前 3 首预览拉回来。
        // 🔴 v3.0.36：不再依赖 feed.topLists 是否已加载（缺失就合成榜单条目），
        //    预览为空时下次视图刷新还会重试（loadRankPreviews 不再缓存空结果）。
        .task(id: feed.topLists.map(\.id)) {
            let pls = ["35811", "6666", "33166"].map { rid in
                feed.topLists.first { $0.kugouRankID == rid }
                    ?? Playlist(id: "kg-rank:\(rid)", name: "榜单\(rid)", coverURL: nil,
                                trackCount: 0, creatorName: "酷狗音乐", source: .kugou,
                                kugouRankID: rid)
            }
            // 冷启动网络未就绪时首轮常失败 → 最多重试 3 轮，拿到封面就停。
            for attempt in 0..<3 {
                await loadRankPreviews(for: pls)
                let ready = ["35811", "6666", "33166"].allSatisfy {
                    !(rankPreviewSongs[$0] ?? []).isEmpty
                }
                if ready || Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: UInt64(2 + attempt) * 1_000_000_000)
            }
        }
        // 🔴 v3.2.4：顶部 4 张卡的「闲时随机封面」。
        //    数据一变就重挑一次；之后每 120 秒在**没播放**时换一张，播放中始终跟随当前歌。
        // 🔴 v3.3.14：轮换间隔从 45 秒加长到 120 秒（用户反馈还是换得偏快）。
        .task(id: entryPickKey) {
            refreshEntryPicks()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                if Task.isCancelled { break }
                if !store.isPlaying { refreshEntryPicks() }
            }
        }
    }

    /// 🔴 v3.2.4：顶部大卡随机封面 —— 数据指纹。任何一张卡的候选歌单数量变了就重挑。
    private var entryPickKey: String {
        let ranks = ["35811", "6666", "33166"]
            .map { "\($0):\((rankPreviewSongs[$0] ?? []).count)" }
            .joined(separator: ",")
        return "\(dailySongs.count)|\(ranks)"
    }

    /// 重新给四张卡各抽一首（尽量不抽到上次那张，保证「看得出换了」）。
    private func refreshEntryPicks() {
        var next = entryPicks
        if let pick = Self.randomPick(from: dailySongs, excluding: entryPicks["daily"]) {
            next["daily"] = pick
        }
        for rid in ["35811", "6666", "33166"] {
            if let pick = Self.randomPick(from: rankPreviewSongs[rid] ?? [], excluding: entryPicks[rid]) {
                next[rid] = pick
            }
        }
        // 只比 id：Song 全量比较没意义，还会因为封面字段变化白刷一次。
        let changed = next.mapValues { $0.id } != entryPicks.mapValues { $0.id }
        if changed { entryPicks = next }
    }

    private static func randomPick(from songs: [Song], excluding old: Song?) -> Song? {
        let pool = songs.filter { $0.id != old?.id }
        return (pool.isEmpty ? songs : pool).randomElement()
    }

    @ViewBuilder
    private func rankEntryCard(rankID: String, title: String, subtitle: String,
                               gradient: [Color]) -> some View {
        let pl = feed.topLists.first(where: { $0.kugouRankID == rankID })
            ?? Playlist(id: "kg-rank:\(rankID)", name: title, coverURL: nil,
                        trackCount: 0, creatorName: "酷狗音乐", source: .kugou,
                        kugouRankID: rankID)
        // 🔴 v3.0.37：榜单歌曲节点不带直连图（只有 hash/专辑id）。之前退回榜单
        //    自身封面（纯色文字块）导致 CoverImage 加载成功后再也不走反查 → 永远
        //    显示文字块。现在首曲存在就传 nil URL + fallbackKeys，让 CoverImage
        //    按 hash/专辑id 联网反查真实歌曲封面；首曲没回来才显示渐变底。
        let first = rankPreviewSongs[rankID]?.first
        // 🔴 v3.0.39：判定本榜是否在播——预览命中 / 顶部播放键来源 / 详情页歌单 id
        //    三者任一即算（详情页播放时 queueID 是 pl.id 而非 "feed:标题"）。
        let cur = store.current
        let inPreview = cur.flatMap { c in (rankPreviewSongs[rankID] ?? []).first { $0.id == c.id } }
        let active = inPreview != nil || store.queueID == "feed:\(title)" || store.queueID == pl.id
        // 🔴 v3.2.4：空闲时随机挑一首做封面（见 refreshEntryPicks），播放时仍跟当前歌。
        let display = (active ? cur : nil) ?? entryPicks[rankID] ?? first
        NavigationLink {
            PlaylistDetailView(playlist: pl)
        } label: {
            topEntryCard(title: title, subtitle: subtitle, gradient: gradient,
                         coverURL: display?.artworkURL,
                         fallbackKeys: display?.coverFallbackKeys ?? [])
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            entryPlayButton(isPlaying: active && store.isPlaying) {
                if active { store.toggle() } else { playRankEntry(rankID: rankID, title: title) }
            }
        }
    }

    /// 卡片右下角的圆形播放键（独立 Button，盖在 NavigationLink 上可直接点按）。
    /// 🔴 v3.0.38：本列表播放中显示暂停图标。
    private func entryPlayButton(isPlaying: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // 🔴 v3.0.45：播放中=白色均衡器柱、无白圈；暂停=白色圆底+黑播放三角（保持不动）。
            if isPlaying {
                EqualizerBars(isPlaying: true, color: .white, barWidth: 2, maxHeight: 12)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.75))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.92)))
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .padding(10)
    }

    private func playDailyEntry() {
        guard !dailySongs.isEmpty else { return }
        store.setQueueOrigin(id: "daily", title: "每日推荐")
        // 🔴 v3.2.6：卡片上随机显示的那首歌就是点播放要唱的那首（用户反馈「显示一张、播的却是别的」）。
        let start = entryPicks["daily"].flatMap { pick in
            if let idx = dailySongs.firstIndex(where: { $0.id == pick.id }) { return idx }
            return dailySongs.firstIndex(where: { !pick.kugouHash.isEmpty && $0.kugouHash == pick.kugouHash })
        } ?? 0
        store.play(dailySongs, startAt: start)
        Haptics.soft()
    }

    private func playRankEntry(rankID: String, title: String) {
        Haptics.soft()
        Task { @MainActor in
            var songs = (try? await KugouClient.shared.rankSongs(rankID: rankID, limit: 100))
                ?? rankPreviewSongs[rankID] ?? []
            guard !songs.isEmpty else { return }
            // 🔴 v3.2.6：同上，从卡片上显示的那首歌开始播。
            //    榜单完整列表偶尔不含预览那一首（分页/换榜），此时把它插到队首，保证「看到的就唱到」。
            // 🔴 v3.3.12：从卡片上显示的那首歌开始播。优先按歌曲 id，退一步按 hash 对齐；
            //    预览那首没有可用 hash（解析残缺）时不再硬插进队首——它解析不出来只会被自动跳过，
            //    表现成「点的是这张、跳成另一首」。此时直接从完整榜单第 1 首起播。
            var start = 0
            if let pick = entryPicks[rankID] {
                if let idx = songs.firstIndex(where: { $0.id == pick.id }) {
                    start = idx
                } else if let idx = songs.firstIndex(where: { !pick.kugouHash.isEmpty && $0.kugouHash == pick.kugouHash }) {
                    start = idx
                } else if !pick.kugouHash.isEmpty {
                    songs.insert(pick, at: 0)
                }
            }
            store.setQueueOrigin(id: "feed:\(title)", title: title)
            store.play(songs, startAt: start)
        }
    }

    private func topEntryCard(title: String, subtitle: String, gradient: [Color],
                              coverURL: URL? = nil, fallbackKeys: [String] = []) -> some View {
        ZStack(alignment: .bottomLeading) {
            // 🔴 v3.0.36：卡片改小（132×164）；没有直连地址但有 fallbackKeys 时
            //    也走 CoverImage（按歌曲 hash/专辑 id 联网反查封面）。
            if coverURL != nil || !fallbackKeys.isEmpty {
                // 🔴 v3.0.40：去糊——hiRes 走 CDN 大尺寸变体 + 解码上限提到 600px
                //    （132×164pt@3x≈396×492，之前 size132 只解 396 导致放大发糊）。
                CoverImage(url: coverURL, fallbackKeys: fallbackKeys, seed: title,
                           size: 200, corner: 0, displayWidth: 132, displayHeight: 164,
                           hiRes: true, retainPreviousOnUpdate: true)
                LinearGradient(colors: [Color.black.opacity(0.05), Color.black.opacity(0.55)],
                               startPoint: .center, endPoint: .bottom)
            } else {
                LinearGradient(colors: gradient,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            // 🔴 v3.0.38：标题/副标题改用歌名同款跑马灯，太长时横向滚动不再截断。
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(text: title, size: 15, weight: .bold, color: .white)
                MarqueeText(text: subtitle, size: 10, weight: .regular, color: .white.opacity(0.8))
            }
            .padding(10)
            .padding(.trailing, 40)
        }
        .frame(width: 132, height: 164)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    /// 歌单页搜索框：输入关键词搜酷狗歌单（/api/v3/search/special），清空回到推荐流
    private var playlistSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AppStyle.secondaryText)
            TextField("搜索歌单", text: $playlistQuery)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !playlistQuery.isEmpty {
                Button {
                    playlistQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(AppStyle.secondaryText.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
        // 输入防抖 350ms 后搜索；空串直接回到推荐歌单
        .task(id: playlistQuery) {
            let q = playlistQuery.trimmingCharacters(in: .whitespaces)
            if q.isEmpty {
                playlistSearchResults = []
                playlistSearchTotal = 0
                playlistSearchPage = 1
                playlistSearchExhausted = false
                return
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, q == playlistQuery.trimmingCharacters(in: .whitespaces) else { return }
            await searchPlaylists(reset: true)
        }
    }

    // MARK: Tab 内容切换

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .recommend: recommendContent
        case .ranks: ranksContent
        case .playlists: playlistsContent
        case .artists: artistsContent
        case .audiobook: audiobookContent
        }
    }

    // MARK: 🔴 2026-11-09 歌手 Tab（全部歌手按字母排序 + 右侧 A–Z 索引）

    /// 按首字母分组（A–Z；非字母归 #），组内按名字排序。
    /// `Artist.initialLetter` 已处理中文拼音首字母（周杰伦 → Z）。
    private struct ArtistGroup: Identifiable {
        let letter: String
        let artists: [Artist]
        var id: String { letter }
    }

    /// 分组逻辑抽出来：全量列表和搜索结果共用同一套 A–Z 规则。
    private func makeArtistGroups(_ source: [Artist]) -> [ArtistGroup] {
        var map: [String: [Artist]] = [:]
        for artist in source {
            map[artist.initialLetter, default: []].append(artist)
        }
        let letters = map.keys.sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs < rhs
        }
        return letters.map { letter in
            let sorted = (map[letter] ?? []).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return ArtistGroup(letter: letter, artists: sorted)
        }
    }

    private var artistGroups: [ArtistGroup] { artistGroupsCache }

    /// 数据 / 搜索词变化后显式重算一次，避免逐帧全量分组排序。
    private func refreshArtistGroups() {
        let groups = makeArtistGroups(allArtists)
        artistGroupsCache = groups
        let q = artistSearchText
        guard !q.isEmpty else {
            filteredArtistGroupsCache = groups
            return
        }
        let matched = allArtists.filter { artist in
            artist.name.localizedCaseInsensitiveContains(q)
            || artist.initialLetter.localizedCaseInsensitiveContains(q)
        }
        filteredArtistGroupsCache = makeArtistGroups(matched)
    }

    private var artistSearchText: String {
        artistQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 🔴 2026-11-09：只在本页歌手里按名字 / 拼音首字母过滤，不触发网络搜索。
    private var filteredArtistGroups: [ArtistGroup] { filteredArtistGroupsCache }

    /// 🔴 2026-11-09：歌手 Tab 专用搜索框 —— 不跳 SearchView，只改本页列表。
    private var artistSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AppStyle.secondaryText)
            TextField("搜索歌手", text: $artistQuery)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !artistQuery.isEmpty {
                Button { artistQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(AppStyle.secondaryText.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var artistsContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(allArtists.isEmpty
                     ? "歌手"
                     : (artistSearchText.isEmpty
                        ? "全部歌手 · \(allArtists.count) 位"
                        : "找到 \(filteredArtistGroups.reduce(0) { $0 + $1.artists.count }) 位歌手"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
                Spacer()
                if isLoadingArtists {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if allArtists.isEmpty {
                ListRowsSkeleton(rows: 7)
                    .padding(.vertical, 20)
            } else if filteredArtistGroups.isEmpty {
                EmptyStateView(icon: "magnifyingglass",
                               title: "没有找到相关歌手",
                               message: "换个歌手名或首字母试试")
                    .padding(.top, 40)
            } else {
                // 嵌套在页面外层 LazyVStack 里，pinnedViews 不会真的吸顶，去掉避免误导。
                LazyVStack(spacing: 0) {
                    ForEach(filteredArtistGroups) { group in
                        Section {
                            ForEach(group.artists) { artist in
                                NavigationLink {
                                    ArtistDetailView(artist: artist)
                                } label: {
                                    ArtistRow(artist: artist)
                                }
                                .buttonStyle(.plain)
                                if artist.id != group.artists.last?.id {
                                    Divider().padding(.leading, 68)
                                }
                            }
                        } header: {
                            HStack {
                                Text(group.letter)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(AppStyle.accent)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 5)
                            .background(AppStyle.background.opacity(0.94))
                        }
                        .id("artist-sec-\(group.letter)")
                    }
                    // 🔴 2026-11-12：触底哨兵放在【懒加载容器内部】，只有真正滚到
                    //    列表末尾才会出现 → 触发下一批。不再一进 Tab 就翻完 25 页。
                    if hasMoreArtists, artistSearchText.isEmpty {
                        HStack {
                            Spacer()
                            if isLoadingMoreArtists { ProgressView().controlSize(.small) }
                            Spacer()
                        }
                        .frame(height: 36)
                        // 🔴 2026-11-12：哨兵一直留在视图树里，只是被新数据推到更下面，
                        //    `.onAppear` 只触发一次 → 旧版最多两批（40+40=80 位）就停。
                        //    每批加载完换 id 重建：用户仍停在底部就继续下一批；
                        //    列表变长后哨兵离开可视区，自然停止，不会一次拉完全部。
                        .id("artist-sentinel-\(artistPage)")
                        .onAppear { Task { await startArtistLoading() } }
                    }
                }
                .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 12)
            }

            if artistsLoaded && artistSearchText.isEmpty && !allArtists.isEmpty {
                Text(hasMoreArtists
                     ? "正在加载更多歌手…"
                     : "已加载全部 \(allArtists.count) 位歌手")
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.tertiaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    /// 🔴 2026-11-12 第三轮：修「歌手页还是获取不到全部歌手」（截图停在 160 位）。
    ///
    /// 实测酷狗 `/api/v3/singer/list?sort=1&category=0`：
    ///   · page 1~75 每页都返回 20 条全新数据，`total = 2684455`；
    ///   · `pagesize` 直接给 100 / 200 / 500 也都能一次返回对应条数。
    /// 所以「只有 160 位」不是接口到底，而是代码自己提前收工：
    ///   ① 旧版 `if batch.count < 20 { reachedEnd = true }` —— 只要某一页解析
    ///      去重后不足 20 条（字段缺失 / host 降级），立刻判「已到底」；
    ///   ② 触底哨兵的 `.onAppear` 在嵌套 LazyVStack 里极不可靠，用户滚到底
    ///      也不一定再触发，加载就永远停在中途。
    ///
    /// 现在改成：**进入 Tab 后后台自动分批补齐全部**，不依赖任何 onAppear。
    ///   · 每批 2 页 × 100 = 200 位，一批只赋值一次 → 不会逐页刷新整页；
    ///   · 每批之间是网络 await，主线程完全空闲，不卡滚动；
    ///   · 全部歌手分组只算一次（refreshArtistGroups），body 只读缓存；
    ///   · 触底哨兵保留，仅作可见的「加载中」指示，不再是加载的唯一途径。
    @MainActor
    private func startArtistLoading() async {
        guard !artistAutoLoading else { return }
        artistAutoLoading = true
        defer { artistAutoLoading = false }
        // 🔴 v3.0.61：刚切到歌手 Tab 时先让首帧渲染完再拉数据，否则首次进入会明显卡一下。
        try? await Task.sleep(nanoseconds: 120_000_000)
        await loadArtistBatch(reset: true)
        // 🔴 v3.0.64：一次只补几批，剩下的交给触底哨兵继续（避免一次把 2000+ 位歌手
        //    全解析+分组塞进主线程）。哨兵每次换 id 重建，只要用户还在底部就会继续补。
        var rounds = 0
        while hasMoreArtists, selectedTab == .artists, !Task.isCancelled, rounds < 3 {
            rounds += 1
            // 🔴 v3.0.61：批与批之间主动让出一次主线程，避免连续解析+分组把首屏顶住。
            try? await Task.sleep(nanoseconds: 40_000_000)
            await loadArtistBatch(reset: false)
        }
    }

    @MainActor
    private func loadArtistBatch(reset: Bool) async {
        if reset {
            guard !artistsLoaded, !isLoadingArtists else { return }
        } else {
            guard hasMoreArtists, !isLoadingMoreArtists, !isLoadingArtists else { return }
        }
        if reset { isLoadingArtists = true } else { isLoadingMoreArtists = true }
        defer {
            if reset { isLoadingArtists = false } else { isLoadingMoreArtists = false }
        }

        let perPage = 60       // 🔴 v3.0.61：100 → 60。单批 JSON 更小，首次进 Tab 不再长时间占主线程解析
        let pageLimit = 40     // 🔴 v3.0.64：8（480 位）→ 40。之前到 480 就停，后面的歌手永远加载不出来
        var collected: [Artist] = reset ? [] : allArtists
        var seen = Set(collected.map(\.id))
        var page = reset ? 1 : artistPage + 1
        var addedTotal = 0
        var emptyStreak = reset ? 0 : artistEmptyStreak
        var reachedEnd = false

        for _ in 0..<2 {
            if page > pageLimit { reachedEnd = true; break }
            let batch = await KugouClient.shared.hotArtistsPage(page: page, perPage: perPage)
            page += 1
            // 🔴 单页空 / 单页不足 perPage **都不判到底**：弱网抖动、host 降级、
            //    字段缺失都会造成短页。连续 3 页全空才认输，且继续往下翻。
            if batch.isEmpty {
                emptyStreak += 1
                if emptyStreak >= 3 { reachedEnd = true; break }
                continue
            }
            emptyStreak = 0
            var added = 0
            for artist in batch where !seen.contains(artist.id) {
                seen.insert(artist.id)
                collected.append(artist)
                added += 1
            }
            addedTotal += added
        }
        artistPage = max(0, page - 1)
        artistEmptyStreak = emptyStreak
        if reachedEnd || artistPage >= pageLimit { hasMoreArtists = false }
        // 🔴 一批只刷新一次；分组缓存同步重算一次。
        let snapshot = collected
        allArtists = snapshot
        refreshArtistGroups()
        if reset { artistsLoaded = true }
        Log.info("歌手", "本批 +\(addedTotal)，共 \(snapshot.count) 位，page=\(artistPage)，还有=\(hasMoreArtists)")
    }

    /// 右侧 A–Z 快速定位条（只列出实际有歌手的字母，点击滚到该分组）。
    private struct ArtistLetterIndex: View {
        let letters: [String]
        let proxy: ScrollViewProxy

        var body: some View {
            VStack(spacing: 1) {
                ForEach(letters, id: \.self) { letter in
                    Button {
                        withAnimation { proxy.scrollTo("artist-sec-\(letter)", anchor: .top) }
                        Haptics.light()
                    } label: {
                        Text(letter)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(AppStyle.tertiaryText)
                            .frame(width: 16, height: 13)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: 听书 Tab — 施工中

    private var audiobookContent: some View {
        VStack {
            Spacer()
            Image(systemName: "hammer.fill")
                .font(.system(size: 50))
                .foregroundStyle(AppStyle.secondaryText)
            Text("听书板块")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
                .padding(.top, 16)
            Text("正在施工中！敬请期待！有什么好的建议请QQ群反馈！感谢！！")
                .font(.system(size: 14))
                .foregroundStyle(AppStyle.tertiaryText)
                .padding(.top, 4)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 推荐 Tab — 完整 Feed 流

    private var recommendContent: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            // 🔴 2026-11-23(二)：新歌推荐上方加「最近播放」横滑列表（与新歌推荐同款版式）。
            recentlyPlayedSection
            // 🔴 v3.1.2：「我的歌单」（登录酷狗后展示收藏歌单，黑胶版式）放在新歌速递上面。
            myPlaylistSection
            // 🔴 v3.3.6：私藏/自建歌单后面新增「收藏专辑」板块，展示本机收藏的专辑。
            favAlbumSection
            // 🔴 v3.0.58：用户要求移除「新歌推荐」板块，把「新歌速递」提到这个位置。
            newExpressSection
            // 🔴 v3.0.28：新歌推荐下面新增「抖音热歌推荐」板块（短视频热歌榜）。
            douyinSection
            // 🔴 v2.9.7(二)：用户要求「新歌推荐」下面加回「经典推荐」，
            // 经典推荐下面再加「DJ推荐」，然后才接「歌单推荐」→「专辑推荐」→「榜单推荐」。
            bigCardsGrid
            // 🔴 v3.1.1：按用户要求，经典推荐 / DJ推荐 上移到「猜你喜欢」下面。
            classicSection
            djSection
            artistGuessSection
            // 🔴 v3.0.58：新增两个按「喜欢的歌」扩散的板块。
            peopleAlsoLikeSection
            similarLikeSection
            // 🔴 v3.1.1：热门歌手（横向头像排）上移到「歌单推荐」板块上方。
            // 🔴 v3.1.15：用户要求「热门歌手专辑上面的歌单推荐板块移除」，整块下线。
            artistStripSection
            artistAlbumSection
            rankRecommendSection
        })
    }

    /// 🔴 2026-11-23(三)：最近播放 —— 取播放历史，与新歌推荐完全同款横滑歌曲卡。
    ///    🔴 用户新要求：没有最近播放就【整个 section 隐藏】（连标题都不显示），
    ///       有才显示；并且【去掉「更多」入口和列表页】，只在主页横滑展示。
    @ViewBuilder
    private var recentlyPlayedSection: some View {
        let recent = Array(library.history.prefix(20))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeader("最近播放") {}
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(recent) { song in
                            slideSongCard(song, queue: recent, size: 120, sourceName: "最近播放")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // 🔴 v3.0.58：「新歌推荐」板块按用户要求整块下线（数据仍由 loadNewSongs 供「新歌速递」使用）。

    /// 横滑歌曲卡：封面 + 歌名 + 歌手（「新歌推荐」用）。
    private func slideSongCard(_ song: Song, queue: [Song], size: CGFloat,
                               sourceName: String) -> some View {
        Button {
            guard let start = queue.firstIndex(where: { $0.id == song.id }) else { return }
            // 🔴 2026-11-15：横滑歌曲卡也登记来源名，播放列表不再写死「播放队列」。
            store.setQueueOrigin(id: "feed:\(sourceName)", title: sourceName)
            store.play(queue, startAt: start)
            Haptics.soft()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverImage(url: song.artworkURL,
                           fallbackKeys: song.coverFallbackKeys,
                           seed: "\(song.artist)-\(song.title)",
                           size: size,
                           corner: 5)
                Text(song.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
                    .lineLimit(1)
            }
            .frame(width: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 🔴 v3.1.15 「歌单推荐」板块已按用户要求从推荐页下线
    //     （版式组件 PlaylistVinylSection 仍被「我的私藏歌单」与「热门歌手专辑」使用）。

    /// 歌单广场歌单的取歌：榜单走 rankSongs，普通歌单走 specialSongs，其它按名字搜兜底。
    private func fetchPlazaPlaylistSongs(_ playlist: Playlist) async -> [Song] {
        do {
            if let rankID = playlist.kugouRankID {
                return try await KugouClient.shared.rankSongs(rankID: rankID, limit: 1000)
            }
            if playlist.id.hasPrefix("kg-special:") {
                let specialID = String(playlist.id.dropFirst("kg-special:".count))
                return try await KugouClient.shared.specialSongs(specialID: specialID)
            }
        } catch {
            Log.warn("发现页", "歌单「\(playlist.name)」取歌失败：\(error.localizedDescription)")
        }
        return (try? await KugouClient.shared.searchSongs(keyword: playlist.name, limit: 50)) ?? []
    }

    // MARK: 🔴 v3.1.2 我的歌单（登录酷狗后展示用户收藏的歌单）

    /// 「我的歌单」：登录酷狗后拉取账号里的收藏歌单，版式与「歌单推荐」完全一致。
    /// 🔴 v3.1.3：标题改成「<酷狗昵称>的私藏歌单」，昵称取不到时退回「我的私藏歌单」。
    private var myPlaylistSection: some View {
        let nick = kugouAuth.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let albums = library.albumFavorites
        let favEmpty = myPlaylists.isEmpty
        let ownEmpty = myOwnPlaylists.isEmpty
        let albumEmpty = albums.isEmpty
        let albumAvailable = kugouAuth.isLoggedIn && !albumEmpty
        // 归一化：当前模式对应分组为空时回退到非空分组，避免整块变骨架。
        var mode = myPlaylistMode
        if mode == 1 && ownEmpty { mode = favEmpty ? 2 : 0 }
        if mode == 2 && (!albumAvailable || albumEmpty) { mode = favEmpty ? 1 : 0 }
        if mode == 0 && favEmpty { mode = ownEmpty ? 2 : 1 }
        return Group {
            if mode == 2 && albumAvailable {
                AlbumVinylSection(
                    title: nick.isEmpty ? "我的收藏专辑" : "\(nick)的收藏专辑",
                    albums: albums,
                    detail: { AnyView(SearchAlbumDetailView(album: $0)) },
                    songsProvider: { await self.fetchAlbumSongs($0) },
                    onLongPress: { cycleMyPlaylistMode() }
                )
                .id("album")
            } else if !favEmpty || !ownEmpty {
                let showingOwn = mode == 1
                let boxed = showingOwn ? myOwnPlaylists : myPlaylists
                let kind = showingOwn ? "自建歌单" : "私藏歌单"
                let sectionTitle = nick.isEmpty ? "我的\(kind)" : "\(nick)的\(kind)"
                PlaylistVinylSection(
                    title: sectionTitle,
                    playlists: boxed,
                    detail: { playlist in
                        AnyView(KugouPlaylistDetail(listid: Self.kugouListID(playlist),
                                                    name: playlist.name,
                                                    coverURL: playlist.coverURL?.absoluteString))
                    },
                    songsProvider: { playlist in await self.fetchMyPlaylistSongs(playlist) },
                    onLongPress: { cycleMyPlaylistMode() }
                )
                // 🔴 v3.3.1：私藏⇄自建切换时强制重建板块 —— 否则队列/卡位这些 @State 会
                //    保留上一分组的唱片，表现就是「切到自建，右边黑胶还是私藏那几张」，
                //    推残留唱片时虽然能开播，但卡位在当前分组里找不到、卡片就一直停在第一张。
                .id(showingOwn ? "own" : "fav")
            }
        }
    }

    /// 「收藏专辑」独立板块：放在私藏/自建歌单板块后面，展示本机收藏的专辑。
    /// 当前卡位分组已经切到收藏专辑时不重复展示（歌单板块那一行即是）。
    /// 🔴 v3.3.13：未登录酷狗账号时整块隐藏，不再空出骨架/灰卡。
    private var favAlbumSection: some View {
        let albums = library.albumFavorites
        return Group {
            if kugouAuth.isLoggedIn && !albums.isEmpty && myPlaylistMode != 2 {
                AlbumVinylSection(
                    title: "收藏专辑",
                    albums: albums,
                    detail: { AnyView(SearchAlbumDetailView(album: $0)) },
                    songsProvider: { await self.fetchAlbumSongs($0) },
                    onLongPress: {}
                )
            }
        }
    }

    /// 长按卡片：私藏歌单 → 自建歌单 → 收藏专辑 → 私藏歌单。目标分组为空时跳过。
    private func cycleMyPlaylistMode() {
        let avail: [Int] = [0, 1, 2].filter { mode in
            switch mode {
            case 1: return !myOwnPlaylists.isEmpty
            case 2: return kugouAuth.isLoggedIn && !library.albumFavorites.isEmpty
            default: return !myPlaylists.isEmpty
            }
        }
        guard !avail.isEmpty else { return }
        Haptics.soft()
        let next = avail.first(where: { $0 > myPlaylistMode }) ?? avail[0]
        withAnimation(.easeInOut(duration: 0.2)) { myPlaylistMode = next }
        Log.info("发现页", "歌单卡分组循环 → \(next == 1 ? "自建歌单" : next == 2 ? "收藏专辑" : "私藏歌单")")
    }

    /// 我的歌单：listid 存在 id 的 "kugou-list:" 后面。
    private static func kugouListID(_ playlist: Playlist) -> String {
        playlist.id.hasPrefix("kugou-list:") ? String(playlist.id.dropFirst("kugou-list:".count)) : playlist.id
    }

    private func fetchMyPlaylistSongs(_ playlist: Playlist) async -> [Song] {
        let listid = Self.kugouListID(playlist)
        do {
            return try await KugouClient.shared.playlistSongs(listid: listid)
        } catch {
            Log.warn("发现页", "我的歌单「\(playlist.name)」取歌失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 收藏专辑黑胶卡位的取歌：与轻量专辑详情同一套解析规则（专辑ID 精确匹配，否则专辑名模糊匹配）。
    private func fetchAlbumSongs(_ album: Album) async -> [Song] {
        let leadArtist = album.artist.components(separatedBy: CharacterSet(charactersIn: "、/,")).first?
            .trimmingCharacters(in: .whitespaces) ?? album.artist
        let keyword = "\(leadArtist) \(album.name)"
        async let p1 = try? await KugouClient.shared.searchSongs(keyword: keyword, page: 1)
        async let p2 = try? await KugouClient.shared.searchSongs(keyword: keyword, page: 2)
        var found: [Song] = []
        found.append(contentsOf: await p1 ?? [])
        found.append(contentsOf: await p2 ?? [])
        var seen = Set<String>()
        found = found.filter { seen.insert($0.id).inserted }
        if !album.albumID.isEmpty {
            let filtered = found.filter { $0.kugouAlbumID == album.albumID }
            return filtered.isEmpty ? found : filtered
        }
        let filtered = found.filter {
            let songAlbum = $0.album.trimmingCharacters(in: .whitespaces)
            return !songAlbum.isEmpty && songAlbum.localizedCaseInsensitiveContains(album.name)
        }
        return filtered.isEmpty ? found : filtered
    }

    /// 登录后拉一次用户的收藏歌单（自建歌单不进推荐流，只看收藏）。
    /// 拉取酷狗镜像云歌单「收藏专辑」，按专辑分组合并回本机收藏专辑。
    private func refreshAlbumMirror() async {
        let remote = await KugouAlbumMirror.shared.pullRemoteAlbums()
        library.mergeRemoteAlbums(remote)
    }

    private func loadMyPlaylists(force: Bool = false) async {
        guard kugouAuth.isLoggedIn else {
            if !myPlaylists.isEmpty { myPlaylists = [] }
            if !myOwnPlaylists.isEmpty { myOwnPlaylists = [] }
            return
        }
        guard force || myPlaylists.isEmpty else { return }
        // 🔴 v3.1.8：修「私藏歌单整块不显示」。
        //    旧版 `try? await userPlaylists()` 一旦失败/返回空就直接把 myPlaylists 写成空数组，
        //    板块跟着消失，用户看到的就是「新歌速递上面那块没了」。
        //    现在：失败重试一次；仍然拿不到就保留已有数据，不清空。
        var lists: [KugouClient.KugouPlaylist] = []
        for attempt in 0..<2 {
            do {
                lists = try await KugouClient.shared.userPlaylists()
                break
            } catch {
                Log.warn("发现页", "我的歌单拉取失败(第\(attempt + 1)次)：\(error.localizedDescription)")
                if attempt == 0 { _ = try? await Task.sleep(nanoseconds: 1_200_000_000) }
            }
        }
        guard !lists.isEmpty else {
            Log.warn("发现页", "我的歌单拉取为空，保留已有 \(myPlaylists.count) 个，不清空板块")
            return
        }
        // 🔴 v3.3.19：「收藏专辑」镜像云歌单只做专辑收藏的云端载体，
        //    已在收藏专辑板块按专辑展示，这里从歌单入口列表隐藏。
        let visible = lists.filter { $0.name != KugouAlbumMirror.mirrorPlaylistName }
        let favs = visible.filter { $0.isFav }
        // 🔴 v3.2.4：自建歌单（isFav == false）单独存一份，供长按切换。
        let owns = visible.filter { !$0.isFav }
        // 收藏歌单为空（新账号 / 只有自建歌单）时退回展示全部，避免整块板块消失。
        let picks = favs.isEmpty ? visible : favs
        myPlaylists = picks.map { item in
            Playlist(id: "kugou-list:\(item.id)",
                     name: item.name,
                     coverURL: item.coverURL.flatMap { raw -> URL? in
                         let fixed = raw.hasPrefix("http://") ? "https://" + String(raw.dropFirst("http://".count)) : raw
                         return URL(string: fixed)
                     },
                     trackCount: item.songCount,
                     creatorName: favs.isEmpty ? "我的歌单" : "我收藏的",
                     source: .kugou)
        }
        myOwnPlaylists = owns.map { item in
            Playlist(id: "kugou-list:\(item.id)",
                     name: item.name,
                     coverURL: item.coverURL.flatMap { raw -> URL? in
                         let fixed = raw.hasPrefix("http://") ? "https://" + String(raw.dropFirst("http://".count)) : raw
                         return URL(string: fixed)
                     },
                     trackCount: item.songCount,
                     creatorName: "我创建的",
                     source: .kugou)
        }
        // 当前正在显示自建，但自建也没了 → 退回私藏模式，避免板块整体消失。
        if myPlaylistMode == 1, myOwnPlaylists.isEmpty { myPlaylistMode = 0 }
        Log.info("发现页", "我的歌单加载 \(myPlaylists.count)/\(lists.count) 个（收藏 \(favs.count) 个，自建 \(owns.count) 个）")
    }

    // MARK: 🔴 v2.9.17 热门歌手专辑（原「专辑推荐」板块改为展示热门歌手的专辑）

    /// 热门歌手 + 他的一张专辑（用于「热门歌手专辑」板块的卡片数据）。
    private struct ArtistAlbum: Identifiable {
        let id: String
        let artist: Artist
        let album: Album
    }

    /// 为前 16 位热门歌手各取「最新两张」专辑（v3.0.67：8 位 1 张 → 16 位 2 张，黑胶更多）。
    private func loadArtistAlbums() async {
        let picks = Array(hotArtists.prefix(16))
        guard !picks.isEmpty else { return }
        let client = KugouClient.shared
        var result: [ArtistAlbum] = []
        var seen = Set<String>()
        for artist in picks {
            let albums = await client.searchAlbums(keyword: artist.name)
            for album in albums.prefix(2) {
                // 同一歌手的两张专辑 id 不能相同（原来直接用 artist.id 会互相顶掉）。
                let key = "\(artist.id)-\(album.albumID.isEmpty ? album.name : album.albumID)"
                guard seen.insert(key).inserted else { continue }
                result.append(ArtistAlbum(id: key, artist: artist, album: album))
            }
        }
        artistAlbums = result
        // 播放器卡先摆第一张，其余进「待推队列」。
        if let first = result.first {
            if albumPlayerPair == nil { albumPlayerPair = first }
            artistAlbumRemaining = Array(result.dropFirst())
        }
        Log.info("发现页", "热门歌手专辑加载 \(artistAlbums.count)/\(picks.count * 2)")
    }


    /// 一张卡：一位热门歌手 + 他的一张专辑。
    /// 🔴 v3.0.60：首张改成「正方形播放器」，后面的专辑做成黑胶唱片；点后面的唱片会把它
    /// 🔴 v3.0.61：黑胶只保留盘面（不带封面图、不带歌名/歌手名），点一下也吸附进播放器。
    private func artistAlbumVinylOnly(_ pair: ArtistAlbum, size: CGFloat) -> some View {
        VinylDisc(size: size, isSpinning: false,
                  coverURL: pair.album.coverURL,
                  fallbackKeys: pair.album.albumID.isEmpty ? [] : ["al:\(pair.album.albumID)"],
                  seed: pair.album.name,
                  hasShadow: false)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onTapGesture {
                Task { await absorbArtistAlbum(pair) }
            }
    }

    /// 黑胶直径（比 148 的播放器卡小一圈）；露出量固定，右侧列从露出一半之后开始排，
    /// 保证「播放中的黑胶」和后面列里的黑胶既不重叠、尺寸也完全一致。
    private var albumDiscSize: CGFloat { 128 }
    private var albumDiscPeek: CGFloat { 58 }

    /// 🔴 v3.0.63：吸附进播放器的那张黑胶——从卡片右边缘露出固定的一小半，播放时整盘转动
    ///    （与「榜单推荐」大卡的黑胶一致）。画在播放器卡片下层，看起来就是滑进卡里。
    private func artistAlbumPeekDisc(_ pair: ArtistAlbum?) -> some View {
        // 🔴 v3.1.4：必须「队列来源就是热门歌手专辑」才转 —— 之前只看 albumPlayerPair 和
        //    isPlaying，播别的歌单（比如私藏歌单）时这张唱片也跟着转。
        let spinning = pair != nil
            && albumPlayerPair?.id == pair?.id
            && store.queueID == "feed:hot-artist-album"
            && store.isPlaying
        let size = albumDiscSize
        let aid = pair?.album.albumID ?? ""
        return VinylDisc(size: size, isSpinning: spinning,
                         coverURL: pair?.album.coverURL,
                         fallbackKeys: aid.isEmpty ? [] : ["al:\(aid)"],
                         seed: pair?.album.name ?? "hot-album",
                         hasShadow: false,
                         retainPrevious: true)
            .frame(width: size, height: size)
            .offset(x: 148 - size + albumDiscPeek)
            .animation(.spring(response: 0.34, dampingFraction: 0.8), value: pair?.id)
    }

    /// 正方形播放器卡：当前专辑封面 + 底部歌名/歌手 + 播放暂停键。
    private func artistAlbumPlayerCard(_ pair: ArtistAlbum?) -> some View {
        let isThis = pair != nil && albumPlayerPair?.id == pair?.id
        // 🔴 v3.1.4：暂停图标同样要校验队列来源，播私藏歌单时这张卡不该显示暂停。
        let playing = isThis && store.queueID == "feed:hot-artist-album" && store.isPlaying
        return Button {
            Task { await activateArtistAlbum(pair, toggleIfSame: true) }
        } label: {
            ZStack(alignment: .bottom) {
                CoverImage(url: pair?.album.coverURL,
                           fallbackKeys: (pair?.album.albumID ?? "").isEmpty ? [] : ["al:\(pair!.album.albumID)"],
                           seed: pair?.album.name ?? "hot-album",
                           size: 300, corner: 5,
                           displayWidth: 148, displayHeight: 148,
                           hiRes: true,
                           retainPreviousOnUpdate: true)
                    .frame(width: 148, height: 148)

                LinearGradient(colors: [.clear, .black.opacity(0.55)],
                               startPoint: .center, endPoint: .bottom)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair?.album.name ?? "热门歌手专辑")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(pair?.artist.name ?? "")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    // 🔴 v3.1.11：与顶部大卡同款 —— 播放中裸露均衡器动态条（无圆圈），暂停时白色圆 + 黑色三角。
                    if playing {
                        EqualizerBars(isPlaying: true, color: .white, barWidth: 2, maxHeight: 13)
                            .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.black.opacity(0.75))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.92)))
                    }
                }
                .foregroundStyle(.white)
                .padding(10)
            }
            .frame(width: 148, height: 148)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(alignment: .topLeading) {
                if isLoadingAlbumPlayer {
                    ProgressView().scaleEffect(0.8).padding(8).tint(.white)
                } else if isThis, store.queueID == "feed:hot-artist-album",
                          let cur = store.current, !cur.title.isEmpty {
                    // 🔴 v3.0.62：播放器卡上直接显示「正在播放的歌曲名」。
                    HStack(spacing: 4) {
                        Image(systemName: store.isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text(cur.title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.42), in: Capsule())
                    .padding(6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 「热门歌手专辑」板块：左侧固定播放器 + 右侧只有黑胶的滑动列。
    private var artistAlbumSection: some View {
        let pairs = artistAlbums
        let current = albumPlayerPair ?? pairs.first
        // 🔴 v3.0.71：右侧列直接就是「待推队列」，推掉的唱片不会绕回来。
        let others = artistAlbumRemaining
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader("热门歌手专辑") { EmptyView() }

            if pairs.isEmpty {
                // 🔴 2026-11-10：加载菊花 → 按真实卡片版式摆灰色占位块 + 匀速扫光。
                SlideCardsSkeleton()
            } else {
                // 🔴 v3.0.65：改成叠层——
                //    · 黑胶列铺满整行，首张的位置从「播放器 + 露出的黑胶」之后开始，
                //      但裁剪边在整行最左边，所以滑出去的唱片能一直滑到播放器/黑胶下面才被遮住，
                //      不再在播放位外面就被切断；
                //    · 黑胶（含露出的那张）统一垂直居中在 148 高的卡片区里。
                ZStack(alignment: .topLeading) {
                    artistAlbumVinylRow(others, leadingInset: 148 + albumDiscPeek + 8)
                        .zIndex(1)
                    ZStack(alignment: .leading) {
                        // 露出的黑胶画在卡片下层 → 吸附进来后从播放器右边缘露出半张。
                        artistAlbumPeekDisc(current)
                        artistAlbumPlayerCard(current)
                    }
                    .frame(width: 148, height: 148, alignment: .leading)
                    .zIndex(2)
                }
                .frame(height: 148)
                .padding(.horizontal, 16)
            }
        }
    }

    /// 右侧黑胶滑动列：拖动离播放器最近的那张会吸附进去（不是点击才切）。
    private func artistAlbumVinylRow(_ others: [ArtistAlbum], leadingInset: CGFloat) -> some View {
        let size: CGFloat = albumDiscSize
        let step: CGFloat = size + 12
        return GeometryReader { _ in
            HStack(spacing: 12) {
                ForEach(others) { pair in
                    artistAlbumVinylOnly(pair, size: size)
                }
            }
            .padding(.leading, leadingInset)
            // 垂直居中在 148 高的卡片区里（与露出的那张、播放器卡同一中线）。
            .frame(height: 148, alignment: .center)
            .offset(x: -CGFloat(min(vinylIndex, max(0, others.count - 1))) * step + vinylDrag)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: vinylIndex)
            // 🔴 v3.0.68：改用 simultaneousGesture —— 挂在普通 gesture 上时，外层纵向 ScrollView
            //    一旦抢手势，拖到一半就被取消（@GestureState 归零、唱片弹回），表现就是「推不进去 / 卡住」。
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .updating($vinylDrag) { value, state, _ in
                        state = value.translation.width
                    }
                    .onEnded { g in
                        let dx = g.translation.width
                        guard abs(dx) > 40, others.count > 1 else { return }
                        let steps = max(1, Int((abs(dx) / step).rounded()))
                        if dx < 0 {
                            // 🔴 v3.0.70：推入的是「原本贴在播放位旁边、被推进卡里的那一张」，
                            //    不能再用位移取整去算（那会算成补位的那张 → 推 A 播 B）。
                            //    推完之后索引前进 steps-1，列表又短了一张，正好把下一批唱片补到视野里，
                            //    所以可以一张张一直推下去（之前索引卡在 0，看起来只有两张能推）。
                            let slot = min(vinylIndex, others.count - 1)
                            let target = others[slot]
                            Log.info("发现页", "黑胶推进 \(target.album.name)（\(target.artist.name)）")
                            Task { await absorbArtistAlbum(target) }
                            vinylIndex = max(0, min(slot + steps - 1, others.count - 1))
                        } else {
                            // 往回拖：只把列表退回去看，不换播放的专辑。
                            vinylIndex = max(0, vinylIndex - steps)
                        }
                    }
            )
        }
        .frame(height: 148)
        .clipped()
    }

    /// 吸附：把专辑推进播放器位。若当时正在播放，插入后立刻切到这张专辑播放
    /// （之前只换封面不换歌，导致「插了新的还在播上一张」）；没在播放则只做准备。
    private func absorbArtistAlbum(_ pair: ArtistAlbum) async {
        guard albumPlayerPair?.id != pair.id else { return }
        let wasPlaying = store.isPlaying
        albumPlayerSongs = []
        albumPlayerPair = pair
        // 🔴 v3.0.72：推完的这张排到队列末尾（循环轮转），而不是直接删掉 ——
        //    之前推到最后一张就没了，用户要求「往前推的又排到最后」。
        if let idx = artistAlbumRemaining.firstIndex(where: { $0.id == pair.id }) {
            let item = artistAlbumRemaining.remove(at: idx)
            artistAlbumRemaining.append(item)
            vinylIndex = min(vinylIndex, max(0, artistAlbumRemaining.count - 1))
        }
        Haptics.soft()
        guard wasPlaying else { return }
        isLoadingAlbumPlayer = true
        let songs = await fetchArtistAlbumSongs(pair)
        isLoadingAlbumPlayer = false
        guard !songs.isEmpty, albumPlayerPair?.id == pair.id else { return }
        albumPlayerSongs = songs
        store.setQueueOrigin(id: "feed:hot-artist-album", title: pair.album.name)
        store.play(songs, startAt: 0)
        Haptics.soft()
        Log.info("发现页", "热门歌手专辑插入即播放 \(pair.album.name) \(songs.count) 首")
    }

    /// 选中某张专辑：拉该专辑歌曲并整张播放；重复点当前专辑则切换播放/暂停。
    private func activateArtistAlbum(_ pair: ArtistAlbum?, toggleIfSame: Bool) async {
        guard let pair else { return }
        if albumPlayerPair?.id == pair.id, toggleIfSame, !albumPlayerSongs.isEmpty {
            if store.isPlaying { store.pause() } else { store.play() }
            return
        }
        isLoadingAlbumPlayer = true
        defer { isLoadingAlbumPlayer = false }
        let songs = await fetchArtistAlbumSongs(pair)
        guard !songs.isEmpty else {
            Log.warn("发现页", "热门歌手专辑 \(pair.album.name) 没拉到歌曲")
            return
        }
        albumPlayerPair = pair
        albumPlayerSongs = songs
        store.setQueueOrigin(id: "feed:hot-artist-album", title: pair.album.name)
        store.play(songs, startAt: 0)
        Haptics.soft()
        Log.info("发现页", "热门歌手专辑播放 \(pair.album.name) \(songs.count) 首")
    }

    /// 按「歌手 + 专辑名」搜索，再用 album_id 精确过滤（与专辑详情页同一套逻辑）。
    private func fetchArtistAlbumSongs(_ pair: ArtistAlbum) async -> [Song] {
        let kw = "\(pair.artist.name) \(pair.album.name)"
        let found = (try? await KugouClient.shared.searchSongs(keyword: kw, limit: 50)) ?? []
        let filtered: [Song]
        if pair.album.albumID.isEmpty {
            filtered = found
        } else {
            filtered = found.filter { $0.kugouAlbumID == pair.album.albumID }
        }
        return dedupSongs(filtered.isEmpty ? found : filtered)
    }

    // 🔴 v2.6.7：统一板块标题（标题 + 右侧「更多」）——
    // 之前每个板块各写各的（字号 16/17 不一、上下间距 8/10/18/22/24 不一），
    // 整页看起来很乱。现在全页共用这一套。
    private func sectionHeader(_ title: String, @ViewBuilder more: () -> some View) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
            Spacer()
            more()
        }
        .padding(.horizontal, 16)
        // 🔴 v3.0.39：板块上下间距加大（标题上边距 20 → 30）。
        .padding(.top, 44)
        .padding(.bottom, 10)
    }

    // MARK: 🔴 v2.9.7 榜单推荐

    /// 「榜单推荐」要展示的榜（酷狗 rankID → 展示名）。
    /// 🔴 2026-11-23(二)：用户要求再加几个榜单 —— 从 rankOrder 里补入真实有数据的榜
    ///    （短视频热歌榜 / DJ热歌榜 / 80后热歌榜 / 90后热歌榜），与新歌推荐一样横滑展示。
    private static let recommendRankIDs: [(id: String, displayName: String)] = [
        ("35811", "会员热歌榜"),
        ("82831", "网络热歌榜"),
        ("6666", "酷狗飙升榜"),
        ("85432", "百万收藏榜"),
        ("52144", "短视频热歌榜"),
        ("24971", "DJ热歌榜"),
        ("49225", "80后热歌榜"),
        ("49223", "90后热歌榜"),
    ]

    /// 推荐页里的「榜单推荐」数据源：从已加载的榜单里挑出这 4 个。
    /// 数据复用首页已加载的 feed.topLists，不额外发列表请求。
    private var recommendRankLists: [(playlist: Playlist, displayName: String)] {
        let byID = Dictionary(grouping: feed.topLists) { $0.kugouRankID ?? "" }
        return Self.recommendRankIDs.compactMap { entry in
            guard let playlist = byID[entry.id]?.first else { return nil }
            // 展示名统一用用户指定的（接口可能返回「飙升榜」而不是「酷狗飙升榜」，
            // 同一份数据在两个板块里名字不一致会很怪）。
            // 注意：只覆盖展示用的名字，不改 Playlist 本体 —— 它还要传给详情页。
            return (playlist, entry.displayName)
        }
    }

    // MARK: 🔴 2026-11-13 榜单推荐（改成与「每日推荐」一致的单行横滑封面卡）
    //
    // 原来是一列 4 张「大卡」：整张专辑图铺底 + 榜名 + 3 首带排名的小封面，
    // 和上面的每日推荐（108pt 方形封面 + 名字 + 副标题，横滑一排）不是一套视觉。
    // 现在统一成 slideSongCard 同款版式；点卡片进榜单详情，
    // 原来大卡上的播放键 / 前 3 首在详情页里都有，功能不丢。
    private var rankRecommendSection: some View {
        let lists = recommendRankLists
        return VStack(alignment: .leading, spacing: 0) {
            // 🔴 v3.0.40：原「榜单推荐」小卡板块改名「精选榜单」，避免与新的
            //    榜单推荐横滑大卡板块重名。
            sectionHeader("精选榜单") {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedTab = .ranks }
                } label: {
                    HStack(spacing: 2) {
                        Text("更多").font(.system(size: 12))
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                    .foregroundStyle(AppStyle.tertiaryText)
                }
                .buttonStyle(.plain)
            }

            if lists.isEmpty {
                // 🔴 2026-11-10：加载菊花 → 按真实卡片版式摆灰色占位块 + 匀速扫光。
                SlideCardsSkeleton()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(lists, id: \.playlist.id) { item in
                            rankStyleCard(playlist: item.playlist, displayName: item.displayName)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
            }
            // 🔴 2026-11-23(二)：榜单推荐是推荐流最后一屏，卡片副标题（歌名/更新频率）
            //    在卡片下方，滚到底时正好压在迷你播放条上被遮住。这里单独补一段底部
            //    留白把它顶上去（只作用于本 section，不动全局 safeAreaInset，避免双重留白）。
            Color.clear.frame(height: 64)
        }
        // 这几个榜的前 3 首预览要单独拉 —— 榜单 Tab 的预拉取只在切到那个 Tab 时才跑。
        .task(id: lists.map(\.playlist.id)) {
            await loadRankPreviews(for: lists.map(\.playlist))
        }
    }

    /// 与「每日推荐」的 slideSongCard 完全同款：108pt 方形封面 + 名字 + 副标题。
    /// 封面优先取该榜第 1 首歌的专辑图（榜单自带封面常常是纯色文字块）。
    private func rankStyleCard(playlist: Playlist, displayName: String) -> some View {
        let songs = rankPreviewSongs[playlist.kugouRankID ?? ""] ?? []
        let first = songs.first
        let trackCount = playlist.trackCount > 0 ? playlist.trackCount : songs.count
        let subtitle = trackCount > 0
            ? "\(rankFrequencyText(playlist.updateFrequency)) · \(trackCount) 首"
            : rankFrequencyText(playlist.updateFrequency)
        return NavigationLink {
            PlaylistDetailView(playlist: playlist)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverImage(url: first?.artworkURL ?? playlist.coverURL,
                           fallbackKeys: first?.coverFallbackKeys ?? [],
                           seed: first.map { "\($0.artist)-\($0.title)" } ?? displayName,
                           size: 120, corner: 5)
                Text(displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
                    .lineLimit(1)
            }
            .frame(width: 120)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 🔴 v2.9.8 经典推荐 / DJ推荐 —— 改成和新歌推荐一致的「单行横滑卡片」

    /// 复用「新歌推荐」的横滑卡版式（封面 + 歌名 + 歌手，点卡即播）。
    /// 「更多」push 进完整列表页（复用已加载好的歌曲，省一次请求）。
    private func horizontalSongSection(title: String, playlistID: String, songs: [Song]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(title) {
                NavigationLink {
                    PlaylistDetailView(
                        playlist: Playlist(id: playlistID, name: title,
                                           coverURL: nil, trackCount: songs.count,
                                           creatorName: "Aurora 推荐", source: .kugou),
                        initialSongs: songs)
                } label: {
                    HStack(spacing: 2) {
                        Text("更多").font(.system(size: 12))
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                    .foregroundStyle(AppStyle.tertiaryText)
                }
                .buttonStyle(.plain)
            }

            if songs.isEmpty {
                // 🔴 2026-11-10：加载菊花 → 按真实卡片版式摆灰色占位块 + 匀速扫光。
                SlideCardsSkeleton()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(songs) { song in
                            slideSongCard(song, queue: songs, size: 120, sourceName: title)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var classicSection: some View {
        horizontalSongSection(title: "经典推荐", playlistID: "local-classic", songs: classicSongs)
    }

    private var djSection: some View {
        horizontalSongSection(title: "DJ推荐", playlistID: "local-dj", songs: djSongs)
    }

    /// 🔴 v3.0.40：板块改名「榜单推荐」，三张同款大卡横滑切换：
    ///    短视频热歌榜(52144) / 网络热歌榜(82831) / 百万收藏榜(85432)。
    private var douyinSection: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            sectionHeader("榜单推荐") { EmptyView() }
            TabView(selection: $rankBigCardPage) {
                rankCardPageView(songs: top500Songs, tag: "TOP500", sourceTitle: "酷狗TOP500",
                                 playlistID: "kg-rank:8888", pageIndex: 0,
                                 desc: "酷狗官方 TOP500 旗舰榜，实时同步全网最热 500 首金曲。")
                rankCardPageView(songs: douyinSongs, tag: "短视频热歌榜", sourceTitle: "短视频热歌榜",
                                 playlistID: "local-douyin", pageIndex: 1,
                                 desc: "当下最火的短视频流行金曲，持续同步短视频热歌榜更新。")
                rankCardPageView(songs: netHotSongs, tag: "网络热歌榜", sourceTitle: "网络热歌榜",
                                 playlistID: "kg-rank:82831", pageIndex: 2,
                                 desc: "全网热播的网络流行金曲，持续同步网络热歌榜更新。")
                rankCardPageView(songs: millionSongs, tag: "百万收藏榜", sourceTitle: "百万收藏榜",
                                 playlistID: "kg-rank:85432", pageIndex: 3,
                                 desc: "百万收藏认证的热门金曲，持续同步百万收藏榜更新。")
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 430)
        })
    }

    /// 🔴 v3.1.1：榜单推荐（大卡翻页）的占位 —— 之前复用 SlideCardsSkeleton（120 小方卡 + 两行字），
    ///    与真实大卡（190×124 区：124 封面 + 露出黑胶 + 右侧歌名/标签 + 播放圆钮 + 标签胶囊）完全不是一套版式，
    ///    用户截图说的「榜单推荐占位图还是旧版」就是这个。这里按真实大卡像素对齐摆灰块。
    private func rankBigCardSkeleton() -> some View {
        SkeletonShimmer {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    ZStack(alignment: .leading) {
                        SkeletonBlock(width: 116, height: 116, corner: 58)
                            .clipShape(Circle())
                            .offset(x: 70)
                        SkeletonBlock(width: 124, height: 124, corner: 5)
                    }
                    .frame(width: 190, height: 124, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 8) {
                        SkeletonBlock(width: 132, height: 17, corner: 4)
                        SkeletonBlock(width: 76, height: 13, corner: 4)
                        SkeletonBlock(width: 104, height: 18, corner: 6)
                        Spacer(minLength: 12)
                        HStack {
                            Spacer(minLength: 0)
                            SkeletonBlock(width: 48, height: 48, corner: 24)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    SkeletonBlock(width: 64, height: 20, corner: 6)
                    SkeletonBlock(width: 58, height: 20, corner: 6)
                    Spacer(minLength: 0)
                    SkeletonBlock(width: 52, height: 20, corner: 6)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 400, alignment: .top)
        }
        .frame(height: 400, alignment: .top)
        .allowsHitTesting(false)
    }

    // MARK: 🔴 v3.0.50 猜你喜欢下面的两个新板块（横排「歌单行」样式，对照官方图 3/4）

    private func chunk3(_ songs: [Song]) -> [[Song]] {
        var r: [[Song]] = []
        var i = 0
        while i < songs.count {
            r.append(Array(songs[i..<min(i + 3, songs.count)]))
            i += 3
        }
        return r
    }

    /// 🔴 v3.0.51：真实榜单/搜索结果可能含重复 song.id，直接喂给 ForEach 会触发
    ///    SwiftUI「重复 id」运行时崩溃。所有横排歌单行数据先按 id 保序去重。
    private func dedupSongs(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        var out: [Song] = []
        for s in songs where seen.insert(s.id).inserted { out.append(s) }
        return out
    }

    /// 单行歌曲行：小封面 + 歌名/歌手 + 收藏心；整行点击播放该队列。
    /// 🔴 v3.0.51：去掉「Button 套 Button」嵌套（易崩），改用 onTapGesture 分别处理整行播放与收藏。
    private func songListRow(_ song: Song, queue: [Song]) -> some View {
        let fav = library.isFavorite(song)
        return HStack(spacing: 12) {
            CoverImage(url: song.artworkURL,
                       fallbackKeys: song.coverFallbackKeys,
                       seed: "\(song.artist)-\(song.title)",
                       size: 56, corner: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.cleanTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.tertiaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: fav ? "heart.fill" : "heart")
                .font(.system(size: 17))
                .foregroundStyle(fav ? AppStyle.like : AppStyle.secondaryText)
                .frame(width: 30, height: 44, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture { _ = library.toggleFavorite(song) }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard let idx = queue.firstIndex(where: { $0.id == song.id }) else { return }
            store.setQueueOrigin(id: "feed:songlist", title: "歌曲列表")
            store.play(queue, startAt: idx)
            Haptics.soft()
        }
    }

    /// 横滑「歌单行」分区：标题 + ▶播放全部 + 右上更多；下面按每 3 首切成一张卡横滑。
    /// 🔴 v3.0.55：返回类型擦除为 AnyView，避免横排行组件加深 recommendContent 的类型树。
    private func songListSection(title: String,
                                 songs: [Song],
                                 sourceName: String,
                                 morePlaylist: Playlist?) -> AnyView {
        let uniq = dedupSongs(songs)
        let pages = chunk3(uniq)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                Button {
                    guard !uniq.isEmpty else { return }
                    store.setQueueOrigin(id: "feed:\(sourceName)", title: sourceName)
                    store.play(uniq, startAt: 0)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                        Text("播放全部").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(AppStyle.primaryText)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(AppStyle.surfaceHigh, in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                if let pl = morePlaylist {
                    NavigationLink {
                        PlaylistDetailView(playlist: pl, initialSongs: uniq)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(AppStyle.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 44)
            .padding(.bottom, 12)

            if uniq.isEmpty {
                SlideCardsSkeleton().padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                            VStack(alignment: .leading, spacing: 16) {
                                ForEach(page) { song in
                                    songListRow(song, queue: uniq)
                                }
                            }
                            .padding(14)
                            .frame(width: 292, alignment: .leading)
                            .background(AppStyle.surface,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                }
            }
        })
    }

    /// 🔴 v3.0.55：根因确认为类型复杂度栈溢出(已 AnyView 切断)，新歌速递恢复图样横排行组件。
    private var newExpressSection: some View {
        songListSection(
            title: "新歌速递，每天都有新鲜感",
            songs: newSongs,
            sourceName: "新歌速递",
            morePlaylist: Playlist(id: "local-new-express", name: "新歌速递",
                                   coverURL: nil, trackCount: newSongs.count,
                                   creatorName: "Aurora 推荐", source: .kugou))
    }

    /// 按喜欢的歌推荐——取收藏最多的歌手，搜其热门歌，标题「听「X」的人也在听」。
    /// 🔴 v3.0.58：收藏为空时不再整块隐藏，种子依次退回最近播放 / 猜你喜欢。
    private var artistGuessSection: some View {
        // 🔴 v3.0.58 修复：Group 里条件为空时整组没有任何子视图，挂在 Group 上的 .task 就不会执行
        //    → 数据永远拉不到。改用常驻 VStack 承载（有条件时再插入卡片），任务必定跑起来。
        VStack(alignment: .leading, spacing: 0) {
            if !favArtistName.isEmpty && !favArtistSongs.isEmpty {
                songListSection(
                    title: "听「\(favArtistName)」的人也在听",
                    songs: favArtistSongs,
                    sourceName: "听\(favArtistName)的人也在听",
                    morePlaylist: Playlist(id: "local-favartist-\(favArtistName)",
                                           name: "听「\(favArtistName)」的人也在听",
                                           coverURL: nil, trackCount: favArtistSongs.count,
                                           creatorName: favArtistName, source: .kugou))
            }
        }
        .task(id: "\(library.favorites.count)-\(library.history.count)-\(guessSongs.count)") {
            await reloadFavArtist()
        }
    }

    private func reloadFavArtist() async {
        // 🔴 v3.0.58：种子池 收藏 → 最近播放 → 猜你喜欢，避免「没有收藏就整块消失」。
        var seeds = library.favorites
        if seeds.isEmpty { seeds = Array(library.history.prefix(30)) }
        if seeds.isEmpty { seeds = guessSongs }
        guard !seeds.isEmpty else { return }
        var counts: [String: Int] = [:]
        for s in seeds {
            let a = s.artist.trimmingCharacters(in: .whitespaces)
            if a.isEmpty { continue }
            counts[a, default: 0] += 1
        }
        guard let top = counts.max(by: { $0.value < $1.value })?.key else { return }
        if favArtistName == top && !favArtistSongs.isEmpty { return }
        if isLoadingFavArtist { return }
        isLoadingFavArtist = true
        defer { isLoadingFavArtist = false }
        favArtistName = top
        let raw = (try? await KugouClient.shared.searchSongs(keyword: top, limit: 30)) ?? []
        let local = seeds.filter { $0.artist.contains(top) || top.contains($0.artist) }
        // 🔴 v3.0.60：用户要求「听 A 的人也在听」不要再推 A 自己的歌 —— 结果里剔除该歌手，
        //    不足时用热歌榜里其他歌手的歌补齐（同一位歌手只保留最多 2 首）。
        var pool = raw.filter { !$0.artist.contains(top) && !top.contains($0.artist) }
        if pool.count < 8, let ranked = try? await KugouClient.shared.rankSongs(rankID: "6666", limit: 60) {
            pool = dedupSongs(pool + ranked.filter { !$0.artist.contains(top) && !top.contains($0.artist) })
        }
        if pool.isEmpty { pool = local.filter { !$0.artist.contains(top) && !top.contains($0.artist) } }
        if pool.isEmpty { pool = Array(guessSongs.prefix(12)) }
        var perArtist: [String: Int] = [:]
        pool = pool.filter { s in
            let a = s.artist
            let n = perArtist[a, default: 0]
            if n >= 2 { return false }
            perArtist[a] = n + 1
            return true
        }
        favArtistSongs = Array(dedupSongs(pool).prefix(12))
        Log.info("发现页", "听「\(top)」的人也在听 \(favArtistSongs.count) 首（已剔除本歌手）")
    }

    // MARK: - 🔴 v3.0.58 两个「按喜欢的歌」扩散板块

    /// 喜欢听什么歌的人也喜欢听 —— 种子从酷狗「收藏歌单」里随机取一首。
    private var peopleAlsoLikeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !peopleAlsoLikeSongs.isEmpty {
                songListSection(
                    title: peopleAlsoLikeSeedTitle.isEmpty
                        ? "喜欢听什么歌的人也喜欢听"
                        : "喜欢听「\(peopleAlsoLikeSeedTitle)」的人也喜欢听",
                    songs: peopleAlsoLikeSongs,
                    sourceName: "喜欢听什么歌的人也喜欢听",
                    morePlaylist: Playlist(id: "local-people-also",
                                           name: "喜欢听什么歌的人也喜欢听",
                                           coverURL: nil, trackCount: peopleAlsoLikeSongs.count,
                                           creatorName: "Aurora 推荐", source: .kugou))
            }
        }
        .task(id: "\(KugouAuth.shared.isLoggedIn)-\(library.favorites.count)-\(guessSongs.count)") {
            await reloadPeopleAlsoLike()
        }
    }

    /// 相似推荐 —— 种子从本地收藏里随机取一首，按歌名扩散。
    private var similarLikeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !similarLikeSongs.isEmpty {
                songListSection(
                    title: similarLikeSeedTitle.isEmpty
                        ? "你可能还喜欢"
                        : "和「\(similarLikeSeedTitle)」相似推荐",
                    songs: similarLikeSongs,
                    sourceName: "相似推荐",
                    morePlaylist: Playlist(id: "local-similar-like",
                                           name: "相似推荐",
                                           coverURL: nil, trackCount: similarLikeSongs.count,
                                           creatorName: "Aurora 推荐", source: .kugou))
            }
        }
        .task(id: "\(library.favorites.count)-\(guessSongs.count)-\(dailySongs.count)") {
            await reloadSimilarLike()
        }
    }

    /// 种子：酷狗收藏歌单随机一首 → 本地收藏 → 最近播放。
    private func pickPeopleAlsoSeed() async -> Song? {
        if KugouAuth.shared.isLoggedIn,
           let lists = try? await KugouClient.shared.userPlaylists() {
            let visible = lists.filter { $0.name != KugouAlbumMirror.mirrorPlaylistName }
            let withSongs = visible.filter { !$0.songs.isEmpty }
            let favLists = withSongs.filter { $0.isFav }
            let pool = favLists.isEmpty ? withSongs : favLists
            if let picked = pool.randomElement(), let song = picked.songs.randomElement() {
                return song
            }
        }
        if let s = library.favorites.randomElement() { return s }
        if let s = Array(library.history.prefix(30)).randomElement() { return s }
        // 🔴 v3.0.58：还没登录/没收藏时，用首页已加载的歌当种子，保证板块不空着。
        if let s = guessSongs.randomElement() { return s }
        return dailySongs.randomElement()
    }

    private func reloadPeopleAlsoLike() async {
        guard !isLoadingPeopleAlsoLike else { return }
        isLoadingPeopleAlsoLike = true
        defer { isLoadingPeopleAlsoLike = false }
        guard let seed = await pickPeopleAlsoSeed(), !seed.artist.isEmpty else { return }
        peopleAlsoLikeSeedTitle = seed.cleanTitle
        let seedNorm = normalizedTitle(seed.title)
        // 🔴 v3.0.61：用户反馈「喜欢听芬芳的人也喜欢听」整版都是刘德华 —— 改成按歌名扩散，
        //    并剔除种子歌手、同名歌，每位歌手最多 2 首，不足再用飙升榜其他歌手补齐。
        let raw = (try? await KugouClient.shared.searchSongs(keyword: seed.cleanTitle, limit: 30)) ?? []
        var pool = raw.filter {
            $0.id != seed.id
                && normalizedTitle($0.title) != seedNorm
                && !$0.artist.contains(seed.artist)
                && !seed.artist.contains($0.artist)
        }
        var seenTitles = Set<String>()
        pool = pool.filter { seenTitles.insert(normalizedTitle($0.title)).inserted }
        if pool.count < 8, let ranked = try? await KugouClient.shared.rankSongs(rankID: "6666", limit: 60) {
            let others = ranked.filter {
                !$0.artist.contains(seed.artist) && !seed.artist.contains($0.artist)
                    && seenTitles.insert(normalizedTitle($0.title)).inserted
            }
            pool = dedupSongs(pool + others)
        }
        var perArtist: [String: Int] = [:]
        pool = pool.filter { s in
            let n = perArtist[s.artist, default: 0]
            if n >= 2 { return false }
            perArtist[s.artist] = n + 1
            return true
        }
        if pool.isEmpty { pool = dedupSongs(guessSongs + dailySongs) }
        guard !pool.isEmpty else { return }
        // 🔴 v3.1.10：两栏不要出现同一首歌 —— 先剔除「和…相似」那栏已经用掉的歌。
        pool = excludingSongs(pool, used: similarLikeSongs)
        peopleAlsoLikeSongs = Array(dedupSongs(pool).prefix(12))
        Log.info("发现页", "喜欢听什么歌的人也喜欢听 \(peopleAlsoLikeSongs.count) 首（种子 \(seed.title)，已剔除本歌手）")
    }

    /// 🔴 v3.1.10：去掉与另一栏重复的歌（按 id 与归一化歌名双判）。
    private func excludingSongs(_ songs: [Song], used: [Song]) -> [Song] {
        guard !used.isEmpty else { return songs }
        let ids = Set(used.map { $0.id })
        let titles = Set(used.map { normalizedTitle($0.title) })
        return songs.filter { s in
            !ids.contains(s.id) && !titles.contains(normalizedTitle(s.title))
        }
    }

    /// 歌名归一化：去掉括号里的版本信息（(DJ版)/(Live)/（伴奏）等）、空格、大小写。
    private func normalizedTitle(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "【", with: "(")
            .replacingOccurrences(of: "】", with: ")")
        if let r = t.range(of: "(") { t = String(t[..<r.lowerBound]) }
        t = t.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
            .lowercased()
        return t
    }

    private func reloadSimilarLike() async {
        guard !isLoadingSimilarLike else { return }
        isLoadingSimilarLike = true
        defer { isLoadingSimilarLike = false }
        // 🔴 v3.1.10：两张卡用的种子必须是不同的歌（之前两边随机到同一首，
        //    出现「喜欢听『一半清醒一半醉』」和「和『一半清醒一半醉』相似」两栏内容一模一样）。
        let pool: [Song] = Array(library.favorites) + Array(library.history.prefix(30)) + guessSongs + dailySongs
        let peopleSeedNorm = normalizedTitle(peopleAlsoLikeSeedTitle)
        let seed = pool.first(where: { s in
            !s.title.isEmpty && (peopleSeedNorm.isEmpty || normalizedTitle(s.title) != peopleSeedNorm)
        }) ?? library.favorites.randomElement()
                ?? Array(library.history.prefix(30)).randomElement()
                ?? guessSongs.randomElement()
                ?? dailySongs.randomElement()
        guard let seed else { return }
        similarLikeSeedTitle = seed.cleanTitle
        let seedNorm = normalizedTitle(seed.title)
        let raw = (try? await KugouClient.shared.searchSongs(keyword: seed.cleanTitle, limit: 30)) ?? []
        // 🔴 v3.0.60：用户反馈之前整版都是同一个歌名 —— 现在是「同名只留一首、且排除与原曲同名」，
        //    并按歌名归一化去重，保证列表里不再是清一色的「热血燃烧(DJ版)」。
        var list = dedupSongs(raw.filter {
            $0.id != seed.id && normalizedTitle($0.title) != seedNorm
        })
        var seenTitles = Set<String>()
        list = list.filter { seenTitles.insert(normalizedTitle($0.title)).inserted }
        let others = list.filter { !$0.artist.contains(seed.artist) && !seed.artist.contains($0.artist) }
        if !others.isEmpty { list = others }
        if list.count < 6, !seed.artist.isEmpty {
            let more = (try? await KugouClient.shared.searchSongs(keyword: seed.artist, limit: 30)) ?? []
            list = dedupSongs(list + more.filter {
                $0.id != seed.id && normalizedTitle($0.title) != seedNorm
                    && seenTitles.insert(normalizedTitle($0.title)).inserted
            })
        }
        if list.isEmpty { list = dedupSongs(guessSongs + dailySongs) }
        guard !list.isEmpty else { return }
        // 🔴 v3.1.10：剔除「喜欢听…的人也喜欢听」那栏已经出现的歌，两栏不再重复。
        list = excludingSongs(list, used: peopleAlsoLikeSongs)
        similarLikeSongs = Array(list.prefix(12))
        Log.info("发现页", "相似推荐 \(similarLikeSongs.count) 首（种子 \(seed.title)，已排除同名）")
    }

    /// 🔴 v3.0.55：返回类型擦除为 AnyView——TOP500 第 4 卡使 douyinSection 的 some View
    ///    类型树过深，运行时 demangle 递归爆栈崩溃（启动闪退）。每页擦成 AnyView 后该子树恒简单。
    private func rankCardPageView(songs: [Song], tag: String, sourceTitle: String,
                                  playlistID: String, pageIndex: Int, desc: String) -> AnyView {
        if songs.isEmpty {
            return AnyView(rankBigCardSkeleton()
                .padding(.horizontal, 16)
                .tag(pageIndex))
        } else {
            return AnyView(douyinCard(songs: songs, tag: tag, sourceTitle: sourceTitle,
                       playlistID: playlistID, pageIndex: pageIndex, desc: desc)
                .padding(.horizontal, 16)
                .tag(pageIndex))
        }
    }

    /// 榜单大卡片（与专辑/榜单详情卡同款视觉）。
    private func douyinCard(songs: [Song], tag: String, sourceTitle: String,
                            playlistID: String, pageIndex: Int, desc: String) -> some View {
        // 🔴 v3.3.14：只在「当前队列就来自本榜单」时才算本卡播放中。
        //    之前只按「当前歌在本榜歌曲里」判定，一首歌同时出现在多个榜单时，
        //    播别的榜/别处的歌，这张卡的黑胶也会跟着转。
        let originID = "feed:\(sourceTitle)"
        let sameOrigin = store.queueID == originID
        let currentInList = store.current.flatMap { cur in songs.first(where: { $0.id == cur.id }) }
        let displaySong = (sameOrigin ? currentInList : nil) ?? songs.first
        let spinning = store.isPlaying && sameOrigin
        let isActive = sameOrigin
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                ZStack(alignment: .leading) {
                    VinylDisc(size: 116, isSpinning: spinning,
                              coverURL: displaySong?.artworkURL,
                              fallbackKeys: displaySong?.coverFallbackKeys ?? [],
                              seed: displaySong.map { "\($0.artist)-\($0.title)" } ?? "douyin-hot")
                        .offset(x: spinning ? 52 : 70)
                        .animation(.easeInOut(duration: 0.5), value: spinning)
                    CoverImage(url: displaySong?.artworkURL,
                               fallbackKeys: displaySong?.coverFallbackKeys ?? [],
                               seed: displaySong.map { "\($0.artist)-\($0.title)" } ?? "douyin-hot",
                               size: 200, corner: 5,
                               displayWidth: 124, displayHeight: 124,
                               hiRes: true, retainPreviousOnUpdate: true)
                        .frame(width: 124, height: 124)
                }
                .frame(width: 190, height: 124, alignment: .leading)

                VStack(alignment: .trailing, spacing: 5) {
                    // 🔴 v3.0.41：长歌名改跑马灯（右对齐），不再截断出三点。
                    MarqueeText(text: displaySong?.cleanTitle ?? sourceTitle,
                                size: 17, weight: .bold, color: AppStyle.primaryText,
                                alignment: .trailing)
                    if let artist = displaySong?.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 13))
                            .foregroundStyle(AppStyle.secondaryText)
                            .lineLimit(1)
                            .multilineTextAlignment(.trailing)
                    }
                    if let ds = displaySong {
                        douyinTagRow(song: ds, showSource: true)
                    }
                    Spacer(minLength: 12)
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            if isActive {
                                store.toggle()
                            } else {
                                playDouyinAll(songs, sourceTitle: sourceTitle)
                            }
                            Haptics.soft()
                        } label: {
                            Image(systemName: isActive && store.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .background(AppStyle.accent, in: Circle())
                                .shadow(color: AppStyle.accent.opacity(0.3), radius: 6, y: 3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 「更多」在标签行右对齐。
            HStack(spacing: 8) {
                douyinTagPill(tag)
                douyinTagPill("每日更新")
                Spacer(minLength: 0)
                NavigationLink {
                    PlaylistDetailView(
                        playlist: Playlist(id: playlistID, name: sourceTitle,
                                           coverURL: nil, trackCount: songs.count,
                                           creatorName: "Aurora 推荐", source: .kugou),
                        initialSongs: songs)
                } label: {
                    HStack(spacing: 2) {
                        Text("更多").font(.system(size: 12))
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                    .foregroundStyle(AppStyle.tertiaryText)
                }
                .buttonStyle(.plain)
            }

            Text(desc)
                .font(.system(size: 12))
                .foregroundStyle(AppStyle.secondaryText)
                .lineLimit(1)

            VStack(spacing: 14) {
                ForEach(Array(songs.prefix(3).enumerated()), id: \.element.id) { index, song in
                    douyinPreviewRow(song: song, rank: index + 1, queue: songs, sourceTitle: sourceTitle)
                }
            }

            HStack {
                Text("\(songs.count)首歌\(douyinDurationText(songs))")
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.tertiaryText)
                Spacer()
                // 🔴 v3.0.40：分页点对应三张横滑卡片，当前页高亮。
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle().fill(i == pageIndex ? AppStyle.accent : AppStyle.tertiaryText.opacity(0.25))
                            .frame(width: 6, height: 6)
                    }
                }
            }
        }
        .padding(16)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func douyinTagPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(AppStyle.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AppStyle.surfaceHigh, in: Capsule())
    }

    /// 🔴 v3.0.38：移除 MP3/音质格式标签，只保留 VIP + 音源标签。
    @ViewBuilder
    private func douyinTagRow(song: Song, showSource: Bool) -> some View {
        HStack(spacing: 6) {
            if song.tags.contains("VIP") {
                VIPTag(textColor: AppStyle.secondaryText)
            }
            if showSource {
                SourceTag(title: song.source.title)
            }
        }
    }

    /// 卡片内前 3 首预览行：排名 + 歌名 + 标签 + 收藏心；点行播放，点心切换收藏。
    private func douyinPreviewRow(song: Song, rank: Int, queue: [Song], sourceTitle: String) -> some View {
        let fav = library.isFavorite(song)
        return HStack(spacing: 10) {
            Text(String(format: "%02d", rank))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppStyle.tertiaryText)
                .frame(width: 24)
            // 🔴 v3.0.47：预览行加歌曲封面 + 歌手名（与 SongRow 风格一致）。
            CoverImage(url: song.artworkURL,
                       fallbackKeys: song.coverFallbackKeys,
                       seed: "\(song.artist)-\(song.title)",
                       size: 132, corner: 5, displayWidth: 44, displayHeight: 44)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(text: song.cleanTitle, size: 15, weight: .medium, color: AppStyle.primaryText)
                if !song.artist.isEmpty {
                    Text(song.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(AppStyle.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            douyinTagRow(song: song, showSource: false)
            Button {
                _ = library.toggleFavorite(song)
                Haptics.light()
            } label: {
                Image(systemName: fav ? "heart.fill" : "heart")
                    .font(.system(size: 17))
                    .foregroundStyle(fav ? AppStyle.like : AppStyle.tertiaryText)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard let index = queue.firstIndex(where: { $0.id == song.id }) else { return }
            store.setQueueOrigin(id: "feed:\(sourceTitle)", title: sourceTitle)
            store.play(queue, startAt: index)
            Haptics.soft()
        }
    }

    private func playDouyinAll(_ songs: [Song], sourceTitle: String) {
        guard !songs.isEmpty else { return }
        store.setQueueOrigin(id: "feed:\(sourceTitle)", title: sourceTitle)
        store.play(songs, startAt: 0)
        Haptics.soft()
    }

    private func douyinDurationText(_ songs: [Song]) -> String {
        let total = songs.reduce(0.0) { $0 + $1.duration }
        guard total > 0 else { return "" }
        return " · \(Int(ceil(total / 60)))分钟"
    }

    // MARK: 大卡横排（每日推荐 + 猜你喜欢）+ 精选榜单每2张小卡叠加

    // MARK: 大卡横排（每日推荐 + 猜你喜欢）—— 🔴 v2.9.10：改成与「新歌推荐」一致的「单行横滑歌曲卡」
    // （封面 + 歌名 + 歌手，点卡即播；「更多」进入完整列表）。原来 2 张大卡 + 小榜卡叠加的设计一并移除。
    private var bigCardsGrid: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 🔴 v3.0.36：小卡片「每日推荐」移除（顶部大卡片已有每日推荐入口）。
            horizontalSongSection(title: "猜你喜欢", playlistID: "local-guess", songs: guessSongs)
        }
    }

    /// 酷狗 TOP500 旗舰榜单（rankid=8888）
    private var top500Playlist: Playlist? {
        feed.topLists.first { $0.kugouRankID == "8888" }
    }

    /// 🔴 v2.9.7：卡片上随机展示的那**一首**歌（用户要求：随机显示一首在卡片上面）。
    /// ⚠️ 必须用 @State 存住 —— 之前是计算属性，body 每次重算都重新洗牌，
    /// 播放/暂停一下卡片上的歌名就换，看着很跳。数据（重新）加载完成时才换。
    @State private var dailyPick: Song?
    @State private var guessPick: Song?
    /// 🔴 v3.2.4：顶部大卡「闲时随机封面」的选中歌（key = "daily" / 榜单 rankid）。
    @State private var entryPicks: [String: Song] = [:]

    private var guessSubtitle: String {
        if let pick = guessPick { return "\(pick.title) · \(pick.artist)" }
        return personalizedHint
    }

    private var dailySubtitle: String {
        if let pick = dailyPick { return "\(pick.title) · \(pick.artist)" }
        return "酷狗每日推荐 · 每天同步"
    }

    private var personalizedHint: String {
        // 🔴 2026-11-11：旧版显示「抖音热歌、华语经典」两个本地抽词，属于假数据；
        //    现在「猜你喜欢」全部来自酷狗真实推荐接口（30 首）。
        "酷狗推荐 · 每日更新"
    }

    // MARK: 心情问候

    /// 🔴 v2.6.7：热门歌手 —— 由「每页 5 行的翻页列表」改成**横向头像排**。
    ///
    /// 之前页面上同时有「歌手翻页」和「新歌翻页」两个翻页器 + 两组页码圆点，
    /// 视觉噪音很大（用户反馈"主页推荐页不好看"）。歌手用头像排更直观，
    /// 一屏能看到 7~8 个，也不用再翻页。
    private var artistStripSection: some View {
        Group {
            if !hotArtists.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    sectionHeader("热门歌手") {
                        NavigationLink {
                            MoreArtistsView(initial: hotArtists)
                        } label: {
                            HStack(spacing: 2) {
                                Text("更多").font(.system(size: 12))
                                Image(systemName: "chevron.right").font(.system(size: 10))
                            }
                            .foregroundStyle(AppStyle.tertiaryText)
                        }
                        .buttonStyle(.plain)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(hotArtists) { artist in
                                NavigationLink {
                                    ArtistDetailView(artist: artist)
                                } label: {
                                    VStack(spacing: 6) {
                                        CoverImage(url: artist.coverURL,
                                                   fallbackKeys: [artist.id],
                                                   seed: artist.name,
                                                   size: 60,
                                                   corner: 30)
                                            .overlay {
                                                // 🔴 2026-11-15：蓝色圆点角标 → 与播放队列一致的播放动效。
                                                if playingArtistID == artist.id {
                                                    NowPlayingCoverBars(isPlaying: store.isPlaying, dim: 0.32)
                                                }
                                            }
                                            .clipShape(Circle())
                                        Text(artist.name)
                                            .font(.system(size: 11))
                                            .foregroundStyle(AppStyle.primaryText)
                                            .lineLimit(1)
                                            .frame(width: 60)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                    }
                }
            }
        }
    }

    // MARK: 热门榜单

    private var hotRanksSection: some View {
        Group {
            if !filteredLists.isEmpty {
                HStack {
                    Text("热门榜单")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(AppStyle.primaryText)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 24)
                .padding(.bottom, 10)

                VStack(spacing: 0) {
                    ForEach(filteredLists.prefix(3)) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlist: playlist)
                        } label: {
                            RankRow(playlist: playlist)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 72)
                    }
                }
                .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: 榜单 Tab（参考酷狗「排行榜」页排版）

    /// 顶部宫格卡片配色（对应酷狗排行榜的彩色方块）
    private let rankCardColors: [Color] = [
        Color(red: 0.62, green: 0.36, blue: 0.90),  // 紫
        Color(red: 0.28, green: 0.75, blue: 0.52),  // 绿
        Color(red: 0.25, green: 0.62, blue: 0.95),  // 蓝
        Color(red: 0.20, green: 0.78, blue: 0.72),  // 青
        Color(red: 0.32, green: 0.33, blue: 0.40),  // 深灰
        Color(red: 0.58, green: 0.24, blue: 0.30),  // 暗红
        Color(red: 0.93, green: 0.56, blue: 0.26),  // 橙
        Color(red: 0.36, green: 0.48, blue: 0.88),  // 靛蓝
    ]

    private var ranksContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if filteredLists.isEmpty {
                SlideCardsSkeleton(count: 3)
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .top)
            } else {
                rankCardPager
                rankPreviewList
            }
        }
        .task(id: filteredLists.map(\.id)) { await loadRankPreviews() }
    }

    /// 顶部横翻宫格：每页 3×2 张彩色榜单卡，下面小圆点指示页码
    private var rankCardPager: some View {
        VStack(spacing: 10) {
            let chunks = stride(from: 0, to: filteredLists.count, by: 6).map {
                Array(filteredLists[$0..<min($0 + 6, filteredLists.count)])
            }
            TabView(selection: $rankCardPage) {
                ForEach(Array(chunks.enumerated()), id: \.offset) { pageIndex, chunk in
                    let cols = [GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 10) {
                        ForEach(Array(chunk.enumerated()), id: \.element.id) { slot, playlist in
                            NavigationLink {
                                PlaylistDetailView(playlist: playlist)
                            } label: {
                                rankCard(playlist: playlist,
                                         color: rankCardColors[(pageIndex * 6 + slot) % rankCardColors.count])
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 232)  // 两行卡(约106)+行距10
            .onChange(of: rankCardPage) { _ in Haptics.soft() }

            // 页码圆点（酷狗样式：当前页蓝色短条）
            HStack(spacing: 5) {
                ForEach(0..<max(chunks.count, 1), id: \.self) { idx in
                    Capsule()
                        .fill(idx == rankCardPage ? AppStyle.accent : AppStyle.secondaryText.opacity(0.25))
                        .frame(width: idx == rankCardPage ? 16 : 6, height: 6)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: rankCardPage)
        }
        .padding(.top, 12)
    }

    /// 单张榜单卡：彩色渐变底 + 白字榜名居中 + 左下播放量 + 右下播放键
    private func rankCard(playlist: Playlist, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(0.85), color],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(spacing: 0) {
                Spacer()
                Text(playlist.name)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 6)
                Spacer()
                HStack(alignment: .bottom) {
                    Text(Self.playCountText(playlist.playCount))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .padding(8)
        }
        .frame(height: 106)
    }

    /// 下方榜单预览大卡：榜名 + 更新频率 + 封面(播放量角标) + 前 3 首
    private var rankPreviewList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("热门榜单")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
                .padding(.horizontal, 16)
                .padding(.top, 22)
                .padding(.bottom, 10)

            VStack(spacing: 12) {
                ForEach(filteredLists) { playlist in
                    NavigationLink {
                        PlaylistDetailView(playlist: playlist)
                    } label: {
                        rankPreviewCard(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    /// 榜单预览大卡：榜名 + 更新频率 + 封面(播放量角标) + 前 3 首
    /// - Parameter displayName: 覆盖展示的榜名（nil = 用 playlist 自带的名字）。
    ///   推荐页的「榜单推荐」用它统一成用户指定的名称。
    /// - Parameter coverFromFirstSong: 封面用**第一首歌的专辑图**而不是榜单自己的封面。
    ///   榜单封面是「会员热歌榜」这种纯色文字图，看着不像歌；用首曲专辑图更像歌单。
    private func rankPreviewCard(playlist: Playlist,
                                 displayName: String? = nil,
                                 coverFromFirstSong: Bool = false) -> some View {
        let songs = rankPreviewSongs[playlist.kugouRankID ?? ""] ?? []
        // 🔴 v2.9.7：封面优先用第一首歌的专辑图（没有才退回榜单自身封面）
        let coverURL: URL? = {
            guard coverFromFirstSong else { return playlist.coverURL }
            return songs.first?.artworkURL ?? playlist.coverURL
        }()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(displayName ?? playlist.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                Spacer()
                Text(rankFrequencyText(playlist.updateFrequency))
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }

            HStack(alignment: .top, spacing: 14) {
                ZStack(alignment: .bottomLeading) {
                    CoverImage(url: coverURL,
                               fallbackKeys: [playlist.id],
                               seed: playlist.name,
                               size: 92, corner: 5)
                    // 左下播放量角标
                    Text(Self.playCountText(playlist.playCount))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.45),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(5)
                }
                .frame(width: 92, height: 92)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .padding(5)
                }

                VStack(alignment: .leading, spacing: 12) {
                    if songs.isEmpty {
                        // 预览还没拉回来：占位行
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(AppStyle.secondaryText.opacity(0.12))
                                .frame(height: 12)
                        }
                        .padding(.top, 4)
                    } else {
                        ForEach(Array(songs.prefix(3).enumerated()), id: \.element.id) { index, song in
                            Button {
                                store.setQueueOrigin(id: playlist.id, title: playlist.name)
                                store.play(rankPreviewSongs[playlist.kugouRankID ?? ""] ?? [song], startAt: index)
                                Haptics.soft()
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(index + 1)")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(AppStyle.secondaryText)
                                        .frame(width: 12)
                                    Text("\(song.title) - \(song.artist)")
                                        .font(.system(size: 13))
                                        .foregroundStyle(AppStyle.primaryText)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    /// 拉每个榜单的前 3 首做预览（并发 4，缺的才拉）
    private func loadRankPreviews() async {
        await loadRankPreviews(for: filteredLists)
    }

    /// 拉指定榜单的前 3 首做预览（并发 4，缺的才拉）。
    /// 榜单 Tab 拉全部；推荐页的「榜单推荐」只拉那 4 个，避免多打无用请求。
    private func loadRankPreviews(for lists: [Playlist]) async {
        // 🔴 v3.0.36：空结果也算缺失（冷启动首轮失败不再被永久缓存成空数组）。
        let missing = lists.filter { (rankPreviewSongs[$0.kugouRankID ?? ""] ?? []).isEmpty }
        guard !missing.isEmpty else { return }
        let client = KugouClient.shared
        typealias Hit = (String, [Song])
        var hits: [Hit] = []
        await withTaskGroup(of: Hit?.self) { group in
            let concurrency = 4
            let sem = AsyncStream.makeStream(of: Void.self)
            nonisolated(unsafe) var active = 0
            for playlist in missing {
                guard let rankID = playlist.kugouRankID else { continue }
                while active >= concurrency { _ = await sem.stream.first(where: { _ in true }) }
                active += 1
                group.addTask {
                    defer {
                        active -= 1
                        Task { sem.continuation.yield(()) }
                    }
                    let songs = (try? await client.rankSongs(rankID: rankID, limit: 3)) ?? []
                    return (rankID, songs)
                }
            }
            for await hit in group {
                if let hit { hits.append(hit) }
            }
        }
        guard !hits.isEmpty else { return }
        // 🔴 v3.0.36：逐 key 合并写回（不再整表拷贝——顶部大卡与榜单推荐两条
        //    并发预览链路会互相把对方刚写好的结果覆盖掉）；空结果不缓存。
        for (rankID, songs) in hits where !songs.isEmpty {
            if (rankPreviewSongs[rankID] ?? []).isEmpty {
                rankPreviewSongs[rankID] = songs
            }
        }
        Log.info("榜单", "预览拉取 \(hits.count) 个榜单")
    }

    private func rankFrequencyText(_ freq: String) -> String {
        let f = freq.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? "每日更新" : "\(f)更新"
    }

    /// 播放量格式化：1114932 -> 111.4万 / 89123 -> 8.9万
    static func playCountText(_ count: Int) -> String {
        guard count > 0 else { return "" }
        if count >= 10_000 {
            let w = Double(count) / 10_000
            let s = w >= 100 ? String(format: "%.0f", w) : String(format: "%.1f", w)
            let trimmed = s.hasSuffix(".0") ? String(s.dropLast(2)) : s
            return "\(trimmed)万"
        }
        return String(count)
    }

    // MARK: 歌单 Tab

    private var playlistsContent: some View {
        Group {
            let searching = !playlistQuery.trimmingCharacters(in: .whitespaces).isEmpty
            let lists = searching ? playlistSearchResults : recommendedPlaylists
            if searching ? (playlistSearchResults.isEmpty && isSearchingPlaylists)
                         : recommendedPlaylists.isEmpty {
                SlideCardsSkeleton(count: 4)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(.top, 16)
            } else if lists.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundStyle(AppStyle.tertiaryText)
                    Text("没找到相关歌单")
                        .font(.system(size: 13))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                let cols = [GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)]
                LazyVGrid(columns: cols, spacing: 12) {
                    ForEach(lists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlist: playlist)
                        } label: {
                            PlaylistCard(playlist: playlist, width: 0)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }

                    // 底部加载触发器：推荐流按 squareTotal 翻页；搜索按 playlistSearchTotal 翻页
                    if searching {
                        if !playlistSearchExhausted,
                           playlistSearchResults.count < playlistSearchTotal {
                            SkeletonInlineRow()
                                .padding(.vertical, 10)
                                .onAppear { Task { await searchPlaylists(reset: false) } }
                        }
                    } else if recommendedPlaylists.count < squareTotal {
                        SkeletonInlineRow()
                            .padding(.vertical, 10)
                            .onAppear { Task { await loadMorePlaylists() } }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
    }

    /// 歌单搜索（reset=true 从第一页重来，否则追加下一页）。
    private func searchPlaylists(reset: Bool) async {
        guard !isSearchingPlaylists else { return }
        let q = playlistQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        isSearchingPlaylists = true
        defer { isSearchingPlaylists = false }
        let page = reset ? 1 : playlistSearchPage + 1
        let result = await KugouClient.shared.searchPlaylists(keyword: q, page: page)
        guard q == playlistQuery.trimmingCharacters(in: .whitespaces) else { return } // 关键词已变，丢弃
        if reset { playlistSearchResults = [] }
        var existing = Set(playlistSearchResults.map(\.id))
        for p in result.playlists where !existing.contains(p.id) {
            playlistSearchResults.append(p)
            existing.insert(p.id)
        }
        playlistSearchPage = page
        playlistSearchTotal = result.total
        // 接口返回空页：到底了，别再重复请求
        if result.playlists.isEmpty || (result.total > 0 && playlistSearchResults.count >= result.total) {
            playlistSearchExhausted = true
        }
    }

    private var filteredLists: [Playlist] {
        // 按 rankOrder 固定排序（不再跟随接口返回顺序），同 rankid 去重取第一个
        let byID = Dictionary(grouping: feed.topLists) { $0.kugouRankID ?? "" }
        return Self.rankOrder.compactMap { byID[$0]?.first }
    }

    // MARK: 行为

    private func playGuessAll() {
        guard !guessSongs.isEmpty else { return }
        store.setQueueOrigin(id: "guess", title: "猜你喜欢")
        store.play(guessSongs, startAt: 0)
        Haptics.soft()
    }

    private func playDailyAll() {
        guard !dailySongs.isEmpty else { return }
        store.setQueueOrigin(id: "daily", title: "每日推荐")
        store.play(dailySongs, startAt: 0)
        Haptics.soft()
    }

    /// 点歌手行：搜索该歌手的歌并直接开始播放。
    private func playArtist(_ artist: Artist) {
        Haptics.soft()
        Task {
            if playingArtistID != nil { return }
            await MainActor.run { playingArtistID = artist.id }
            defer { Task { @MainActor in playingArtistID = nil } }
            guard let songs = try? await KugouClient.shared.searchSongs(
                keyword: artist.name, limit: 100), !songs.isEmpty else { return }
            store.setQueueOrigin(id: "artist:\(artist.id)", title: artist.name)
            store.play(songs, startAt: 0)
        }
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 14) {
            EmptyStateView(icon: "wifi.exclamationmark", title: "加载失败", message: message)
            Button("重试") { Task { await load() } }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AppStyle.accent)
        }
    }

    /// 🔴 v2.9.8：搜索歌单并**随机打散**。
    ///
    /// 背景：① 酷狗搜索接口一页固定 30 首（`searchSongs` 的 limit 参数不生效），
    /// 要 100 首必须自己翻页；② 用户要求「不要老是显示同样的歌在前面」，
    /// 所以每次加载都重新洗牌，配合下拉刷新能看到不同的排布。
    ///
    /// - Parameters:
    ///   - keyword: 搜索关键词
    ///   - count: 最终返回多少首
    ///   - excluding: 需要剔除的歌名关键词（子串匹配）
    private func shuffledSearchSongs(keyword: String,
                                     count: Int,
                                     excluding excludedTitles: [String] = []) async -> [Song] {
        let perPage = 30
        // 过滤会砍掉一些歌，多取一点余量，保证最终仍然能凑够 count 首
        let target = count + excludedTitles.count * 3
        var collected: [Song] = []
        var seen = Set<String>()
        var page = 1
        while collected.count < target && page <= 8 {
            let batch = (try? await KugouClient.shared.searchSongs(keyword: keyword, page: page)) ?? []
            if batch.isEmpty { break }
            for song in batch where !seen.contains(song.id) {
                seen.insert(song.id)
                collected.append(song)
            }
            page += 1
        }
        var result = collected
        if !excludedTitles.isEmpty {
            result = result.filter { song in
                !excludedTitles.contains { song.title.contains($0) }
            }
        }
        result.shuffle()
        return Array(result.prefix(count))
    }

    /// 🔴 v2.9.8：经典推荐 —— 100 首、随机顺序；《吻别》仍然排最后（之前的特例需求保留）。
    private func loadClassicSongs() async -> [Song] {
        let loaded = await shuffledSearchSongs(keyword: "华语经典 怀旧", count: 100)
        let kiss = loaded.filter { $0.title.contains("吻别") }
        let rest = loaded.filter { !$0.title.contains("吻别") }
        return rest + kiss
    }

    /// 🔴 v2.9.8：DJ推荐 —— 100 首、随机顺序。
    private func loadDJSongs() async -> [Song] {
        await shuffledSearchSongs(keyword: "热门DJ 舞曲", count: 100)
    }

    // MARK: 加载

    /// 🔴 2026-11-14：新歌推荐改接**酷狗官方「新歌榜」**（rankid=74534，每日更新）。
    /// 旧实现是 `searchSongs(keyword: "新歌榜")` —— 拿关键词去搜索接口碰运气，
    /// 返回的是歌名/歌单混杂结果，既不是真实新歌，还要为凑数串行翻页 + 逐个补封面。
    /// 现在一次 `/rank/info` 请求直接拿官方新歌榜的 30 首，自带 album_sizable_cover 封面；
    /// 保持榜单原序（真实排名），不再随机打乱、也不再用黑名单筛老歌。
    private func loadNewSongs(force: Bool = false) async {
        if isLoadingNewSongs { return }
        if !force, !newSongs.isEmpty { return }
        isLoadingNewSongs = true
        defer { isLoadingNewSongs = false }
        var picked = await KugouClient.shared.newSongRecommendations(limit: 28)
        if picked.isEmpty {
            // 弱网偶发失败：隔 0.6s 补一次，避免骨架一直挂着。
            try? await Task.sleep(nanoseconds: 600_000_000)
            picked = await KugouClient.shared.newSongRecommendations(limit: 28)
        }
        // 裁成 4 的倍数：横滑卡片每屏整整齐齐，不出现半行。
        let trimmed = Array(picked.prefix(picked.count / 4 * 4))
        guard !trimmed.isEmpty else { return }
        newSongs = trimmed
        Log.info("发现页", "新歌推荐 \(trimmed.count) 首（酷狗新歌榜 74534 真实数据）")
    }

    /// 🔴 v3.0.40：改走酷狗榜单 HTML 翻页拉「真实歌曲数量」（不再只取 /rank/info 第一页 30 首）。
    private func loadDouyinSongs() async -> [Song] {
        var picked = (try? await KugouClient.shared.rankSongs(rankID: "52144", limit: 1000)) ?? []
        if picked.isEmpty { picked = await KugouClient.shared.douyinRecommendations(limit: 1000) }
        if picked.isEmpty {
            picked = (try? await KugouClient.shared.searchSongs(keyword: "抖音热歌 热门", limit: 100)) ?? []
        }
        return picked
    }

    /// 🔴 v3.0.40：榜单推荐横滑三卡的后两张，同样拉真实歌曲数量。
    private func loadNetHotSongs() async -> [Song] {
        (try? await KugouClient.shared.rankSongs(rankID: "82831", limit: 1000)) ?? []
    }
    private func loadMillionSongs() async -> [Song] {
        (try? await KugouClient.shared.rankSongs(rankID: "85432", limit: 1000)) ?? []
    }
    /// 🔴 v3.0.50：榜单推荐第一张——酷狗 TOP500 旗舰榜（rankid=8888）。
    private func loadTop500Songs() async -> [Song] {
        (try? await KugouClient.shared.rankSongs(rankID: "8888", limit: 1000)) ?? []
    }

    private func load(force: Bool = false) async {
        guard !isLoading else { return }
        // 🔴 2026-11-13：每日推荐按「自然日」与酷狗同步，跨天自动重拉一次，
        //    即使其它板块都有缓存也不能跳过（否则每天看到的还是昨天那批歌）。
        let stale = dailyStale
        if !force, !stale,
           !feed.topLists.isEmpty, !guessSongs.isEmpty,
           !dailySongs.isEmpty, !hotArtists.isEmpty,
           !recommendedPlaylists.isEmpty {
            return
        }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        // 下拉刷新时顺手刷新「新歌推荐」。
        // ⚠️ 「猜你喜欢」不再在 force 时另起 Task：它必须与「每日推荐」串行，
        //    否则两栏同时拉取、后写的那份没法做去重，会出现一模一样的歌。
        if force {
            Task { await loadNewSongs(force: true) }
            Task { douyinSongs = await loadDouyinSongs() }
            Task { netHotSongs = await loadNetHotSongs() }
            Task { millionSongs = await loadMillionSongs() }
            Task { top500Songs = await loadTop500Songs() }
        }
        // 🔴 2026-11-13：把「每日推荐 / 猜你喜欢」提到榜单之前。
        //    topLists() 冷启动要 3 次退避重试（最多 1.8s）甚至卡更久，
        //    放在前面会拖慢首屏这两栏；现在先出歌，再补榜单。
        //    顺序固定：先拿酷狗官方每日推荐，再拉猜你喜欢（不同数据源），最后统一去重。
        if force || stale || dailySongs.isEmpty { await loadDailySongs() }
        if force || stale || guessSongs.isEmpty { await loadGuess() }
        await reconcileDailyAndGuess()
        if feed.topLists.isEmpty {
            // 🔴 2026-11-12：冷启动时网络栈刚就绪，首个 topLists() 常常直接失败。
            //    旧版一次失败就立刻把 errorMessage 摆出来并 return，用户每次开 App
            //    都要手动点「重试」才有画面。现在做 3 次退避重试；即使全失败也
            //    **不 return**，继续把其它板块拉出来，首屏不再是一片「加载失败」。
            for attempt in 0..<3 {
                let lists = await KugouClient.shared.topLists()
                if !lists.isEmpty {
                    feed.topLists = lists
                    break
                }
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(600_000_000 * (attempt + 1)))
                }
            }
        }
        if force || hotArtists.isEmpty {
            hotArtists = await KugouClient.shared.hotArtists(count: 50)
        }
        // 🔴 v2.9.17：热门歌手专辑板块 —— 取前 8 位歌手各自的一张专辑（并发拉）。
        if artistAlbums.isEmpty {
            Task { await loadArtistAlbums() }
        }
        if recommendedPlaylists.isEmpty {
            let result = await KugouClient.shared.recommendedPlaylists(page: 1)
            recommendedPlaylists = result.playlists
            squareTotal = result.total
            squarePage = 1
        }
        // 🔴 v3.1.2：登录态下补「我的歌单」（收藏歌单）。
        await loadMyPlaylists(force: force)
        // 三个新推荐板块
        if ktvSongs.isEmpty { ktvSongs = (try? await KugouClient.shared.searchSongs(keyword: "KTV必点 经典", limit: 30)) ?? [] }
        // 🔴 v2.9.8：经典推荐 / DJ推荐 各 100 首 + 随机顺序。
        // 各要翻 4 页搜索接口，串行太慢 → 并发拉取。
        async let classicTask = loadClassicSongs()
        async let djTask = loadDJSongs()
        async let douyinTask = loadDouyinSongs()
        async let netHotTask = loadNetHotSongs()
        async let millionTask = loadMillionSongs()
        async let top500Task = loadTop500Songs()
        let (loadedClassic, loadedDJ, loadedDouyin, loadedNet, loadedMillion, loadedTop500) =
            await (classicTask, djTask, douyinTask, netHotTask, millionTask, top500Task)
        if classicSongs.isEmpty { classicSongs = loadedClassic }
        if djSongs.isEmpty { djSongs = loadedDJ }
        if douyinSongs.isEmpty { douyinSongs = loadedDouyin }
        if netHotSongs.isEmpty { netHotSongs = loadedNet }
        if millionSongs.isEmpty { millionSongs = loadedMillion }
        if top500Songs.isEmpty { top500Songs = loadedTop500 }
        // 🔴 2026-11-11：新歌推荐已拆到 `loadNewSongs()`，由视图 .task 与 load() **并发**发起，
        //    不再压在这条串行链末尾（详见该方法注释）。这里保持原样，别再搬回来。
        // 🔴 v2.9.6：「至臻音质」主题歌单（供「歌单推荐」大卡用）
        if hallSongs.isEmpty {
            hallSongs = (try? await KugouClient.shared.searchSongs(keyword: "至臻音质 臻品母带", limit: 20)) ?? []
        }
        let whitelistedSlices = filteredLists
        await loadTrackCounts(for: whitelistedSlices.prefix(5))
        // 🔴 2026-11-12：只有全部板块都空，才说明这次真的一条内容都没拿到。
        //    此时不让用户点「重试」，自动再补一次（最多 2 轮）；只要有任何板块
        //    出了内容，就清掉错误态并把计数归零。
        let totallyEmpty = feed.topLists.isEmpty && guessSongs.isEmpty
            && dailySongs.isEmpty && hotArtists.isEmpty
            && recommendedPlaylists.isEmpty && ktvSongs.isEmpty
            && classicSongs.isEmpty && djSongs.isEmpty
            && newSongs.isEmpty && hallSongs.isEmpty
        if totallyEmpty {
            errorMessage = "拿不到榜单，检查一下网络或稍后再试"
            if autoRetryCount < 2 {
                autoRetryCount += 1
                Task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await load(force: true)
                }
            }
        } else {
            errorMessage = nil
            autoRetryCount = 0
            saveSnapshot()
        }
    }

    /// 🔴 2026-11-13：把这次拿到的首屏数据落盘，供下次冷启动**首帧直接出内容**。
    /// 编码在后台队列（DiscoverFeedCache），这里只做值拷贝。
    private func saveSnapshot() {
        guard !feed.topLists.isEmpty || !dailySongs.isEmpty || !guessSongs.isEmpty else { return }
        let snap = DiscoverSnapshot(feed: feed,
                                    guessSongs: guessSongs,
                                    guessPool: guessPool,
                                    dailySongs: dailySongs,
                                    dailyPick: dailyPick,
                                    guessPick: guessPick,
                                    hotArtists: hotArtists,
                                    recommendedPlaylists: recommendedPlaylists,
                                    ktvSongs: ktvSongs,
                                    classicSongs: classicSongs,
                                    djSongs: djSongs,
                                    newSongs: newSongs,
                                    douyinSongs: douyinSongs,
                                    hallSongs: hallSongs,
                                    savedAt: Date().timeIntervalSince1970)
        DiscoverFeedCache.shared.save(snap)
    }

    private static let dailyDayStoreKey = "aurora.discover.dailyDay"

    /// 本地自然日戳（不是 UTC，跨零点就换）。
    private var dayStamp: String {
        let c = Calendar(identifier: .gregorian)
        let d = c.dateComponents([.year, .month, .day], from: Date())
        return "\(d.year ?? 0)-\(d.month ?? 0)-\(d.day ?? 0)"
    }

    /// 今天还没成功同步过酷狗官方每日推荐 → 需要重拉。
    private var dailyStale: Bool {
        UserDefaults.standard.string(forKey: Self.dailyDayStoreKey) != dayStamp
    }

    private func markDailyFresh() {
        UserDefaults.standard.set(dayStamp, forKey: Self.dailyDayStoreKey)
    }

    // MARK: - 🔴 2026-11-13 第二轮：两栏重复的真正根因与统一出口
    //
    //  ① `guessYouLike()` 未登录时回退到 `everydayRecommendSongs()`，
    //     而「每日推荐」正是这个接口 —— 同一个请求、同一份 30 首，必然一模一样；
    //  ② 首屏 `.task` 里另起过一个非结构化 Task 并发跑 `loadGuess()`，
    //     常在「去重」跑完之后才把原始（未去重）数据写回 `guessSongs`；
    //  ③ `.task(id: 登录态)` 也会单独重拉每日推荐、绕过去重。
    //  现在：两栏用**不同**数据源，且所有写入路径最后都过一次 `applyDailyAndGuess()`。

    /// 歌名 + 歌手归一化：不同接口给同一首歌的 hash/id 可能不一样，双保险。
    private func songKey(_ s: Song) -> String {
        (s.cleanTitle + "|" + s.artist).lowercased().filter { !$0.isWhitespace }
    }

    private func rememberGuessCandidates(_ songs: [Song]) {
        var next = guessPool
        var seen = Set(next.map(\.id))
        for s in songs where !seen.contains(s.id) {
            next.append(s)
            seen.insert(s.id)
        }
        if next.count > 120 { next = Array(next.prefix(120)) }
        // @State 数组也整体替换，避免原地改动与 SwiftUI 遍历撞车。
        if next.count != guessPool.count { guessPool = next }
    }

    /// 唯一的上屏出口：按当前每日推荐剔除重复，不足 30 首从备用池补齐。
    /// 无论数据从哪条并发路径回来，最终展示的都是「与每日推荐不重复」的那一批。
    private func applyDailyAndGuess() {
        guard !dailySongs.isEmpty else { return }
        let dailyIDs = Set(dailySongs.map(\.id))
        let dailyKeys = Set(dailySongs.map { songKey($0) })
        var seen = Set<String>()
        var result: [Song] = []
        for s in guessSongs + guessPool {
            if dailyIDs.contains(s.id) || dailyKeys.contains(songKey(s)) { continue }
            if !seen.insert(s.id).inserted { continue }
            result.append(s)
            if result.count >= 30 { break }
        }
        // 备用池还没数据时不要硬清空界面；下面的 reconcile 会继续拉真实榜单补池。
        guard result.count >= 3 else { return }
        if result.map(\.id) != guessSongs.map(\.id) {
            guessSongs = result
            guessPick = result.first(where: { $0.artworkURL != nil }) ?? result.first
            Log.info("发现页", "两栏去重后 猜你喜欢 \(result.count) 首（每日推荐 \(dailySongs.count) 首）")
        }
    }

    /// 备用池不够时按酷狗真实榜单补齐（飙升榜 / 网络热歌榜 / TOP500）。
    private func reconcileDailyAndGuess() async {
        guard !dailySongs.isEmpty else { return }
        applyDailyAndGuess()
        if guessSongs.count < 20 {
            for rid in ["6666", "82831", "8888"] {
                guard let extra = try? await KugouClient.shared.rankSongs(rankID: rid, limit: 60),
                      !extra.isEmpty else { continue }
                rememberGuessCandidates(extra)
                applyDailyAndGuess()
                if guessSongs.count >= 20 { break }
            }
        }
    }

    /// 🔴 2026-11-13：每日推荐直接同步酷狗 App 的官方「每日推荐」（30 首、每天更新）。
    ///    旧版要求登录，未登录就整段回退 TOP500，和猜你喜欢/榜单内容撞车；
    ///    现在未登录也走官方接口（实测可用），只有接口真的失败才回退 TOP500。
    private func loadDailySongs() async {
        if let recs = await KugouClient.shared.dailyRecommendSongs(limit: 30),
           !recs.isEmpty {
            var enriched = recs
            // 推荐接口部分歌可能没封面 → 优先拿有封面的做封面卡；没封面的反查专辑补图
            var pick = enriched.first(where: { $0.artworkURL != nil }) ?? enriched.first
            if let p = pick, p.artworkURL == nil, !p.kugouAlbumID.isEmpty,
               let cover = await KugouClient.shared.albumCover(albumID: p.kugouAlbumID) {
                var fixed = p
                fixed.artworkURL = cover
                if let idx = enriched.firstIndex(where: { $0.id == p.id }) {
                    enriched[idx].artworkURL = cover
                }
                pick = fixed
            }
            dailySongs = enriched
            dailyPick = pick
            markDailyFresh()
            // 每日推荐换了 → 立刻按新列表重新给猜你喜欢去重。
            applyDailyAndGuess()
            Log.info("发现页", "每日推荐(酷狗官方同步) \(enriched.count) 首，封面：\(pick?.title ?? "-")")
            return
        }
        // 回退：酷狗 TOP500 前 30 首（同样是酷狗真实数据），补齐第一首封面。
        guard let songs = try? await KugouClient.shared.rankSongs(rankID: "8888", limit: 30),
              !songs.isEmpty else {
            Log.warn("发现页", "每日推荐 TOP500 0 首")
            return
        }
        var enriched = songs
        if enriched[0].artworkURL == nil, !enriched[0].kugouAlbumID.isEmpty,
           let cover = await KugouClient.shared.albumCover(albumID: enriched[0].kugouAlbumID) {
            enriched[0].artworkURL = cover
        }
        dailySongs = enriched
        // 🔴 v2.9.8：卡片上随机展示的那一首必须带封面，否则卡片掉成灰渐变占位（用户反馈）。
        // 优先在「已有封面」的歌里随机；若随机到的没封面、整列又没现成封面，
        // 则取第一首有 albumID 的歌反查专辑封面兜底（最多 1 次网络请求）。
        var pick = enriched.randomElement()
        if let p = pick, p.artworkURL == nil {
            if let withCover = enriched.first(where: { $0.artworkURL != nil }) {
                pick = withCover
            } else if let toEnrich = enriched.first(where: { !$0.kugouAlbumID.isEmpty }),
                      let cover = await KugouClient.shared.albumCover(albumID: toEnrich.kugouAlbumID) {
                var fixed = toEnrich
                fixed.artworkURL = cover
                if let idx = enriched.firstIndex(where: { $0.id == toEnrich.id }) {
                    enriched[idx].artworkURL = cover
                    dailySongs = enriched
                }
                pick = fixed
            }
        }
        dailyPick = pick
        applyDailyAndGuess()
        Log.info("发现页", "每日推荐(回退TOP500) \(enriched.count) 首，第一首：\(enriched[0].title) - \(enriched[0].artist)")
    }

    /// 🔴 2026-11-13 第二轮：「猜你喜欢」改用**与每日推荐不同**的酷狗真实数据源。
    ///   登录 → 私人 FM 个性化推荐（/personal_recommend）；
    ///   未登录 / 风控 200101 → 酷狗真实榜单（飙升榜 6666 → 网络热歌榜 82831 → DJ 热歌榜 24971）。
    ///   ⚠️ 绝不再回退 `/everyday_song_recommend`——那是「每日推荐」的数据源，
    ///      两栏会拿到同一批歌（用户截图里「心之火(DJ版)/DAY BY DAY/落」三首完全重复）。
    private func loadGuess() async {
        guard !isLoadingGuess else { return }
        isLoadingGuess = true
        defer { isLoadingGuess = false }

        var songs: [Song] = await KugouClient.shared.guessYouLike(limit: 30) ?? []
        if songs.isEmpty {
            for rid in ["6666", "82831", "24971", "8888"] {
                if let ranked = try? await KugouClient.shared.rankSongs(rankID: rid, limit: 30),
                   !ranked.isEmpty {
                    songs = ranked
                    Log.info("发现页", "猜你喜欢(酷狗榜单 \(rid)) \(ranked.count) 首")
                    break
                }
            }
        }
        // 🔴 v3.0.58：榜单也全挂时用每日推荐兜底，保证「猜你喜欢」板块永远有内容。
        if songs.isEmpty { songs = dailySongs }
        guard !songs.isEmpty else {
            Log.warn("发现页", "猜你喜欢 0 首")
            return
        }

        // 真实推荐接口已带 sizable_cover；这里只给个别缺图的歌按 albumID 补一次封面。
        let needCover = songs.filter { $0.artworkURL == nil && !$0.kugouAlbumID.isEmpty }
        if !needCover.isEmpty {
            await withTaskGroup(of: (String, URL?).self) { group in
                for song in needCover {
                    group.addTask { await (song.kugouAlbumID, KugouClient.shared.albumCover(albumID: song.kugouAlbumID)) }
                }
                for await (aid, cover) in group {
                    if let cover {
                        for i in songs.indices where songs[i].kugouAlbumID == aid {
                            songs[i].artworkURL = cover
                        }
                    }
                }
            }
        }

        // 先入备用池，再走统一出口：即使本方法是被并发 Task 调用的，
        // 最后一步也会按「当前每日推荐」重新去重，不会出现两栏撞车。
        rememberGuessCandidates(songs)
        guessSongs = songs
        var pick = songs.randomElement()
        if let g = pick, g.artworkURL == nil,
           let withCover = songs.first(where: { $0.artworkURL != nil }) {
            pick = withCover
        }
        guessPick = pick
        applyDailyAndGuess()
        Log.info("发现页", "猜你喜欢(酷狗真实数据) \(songs.count) 首，第一首：\(songs[0].title) - \(songs[0].artist)")
    }

    /// 歌单广场滚动加载下一页（共 20 页 600 个）
    private func loadMorePlaylists() async {
        guard !isLoadingMore, recommendedPlaylists.count < squareTotal else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let nextPage = squarePage + 1
        let result = await KugouClient.shared.recommendedPlaylists(page: nextPage)
        guard !result.playlists.isEmpty else {
            // 接口翻到底了：把 total 收口，隐藏底部加载触发器，避免反复空请求
            squareTotal = recommendedPlaylists.count
            return
        }
        var existing = Set(recommendedPlaylists.map(\.id))
        for p in result.playlists where !existing.contains(p.id) {
            recommendedPlaylists.append(p)
            existing.insert(p.id)
        }
        squarePage = nextPage
        Log.info("发现页", "歌单广场第 \(nextPage) 页，累计 \(recommendedPlaylists.count)/\(squareTotal)")
    }

    private func loadTrackCounts(for lists: ArraySlice<Playlist>) async {
        let client = KugouClient.shared
        typealias Hit = (String, String, Int, Int)
        var hits: [Hit] = []
        await withTaskGroup(of: Hit?.self) { group in
            let concurrency = 4
            let sem = AsyncStream.makeStream(of: Void.self)
            nonisolated(unsafe) var active = 0
            for (index, playlist) in lists.enumerated() {
                guard let rankID = playlist.kugouRankID else { continue }
                let pid = playlist.id
                let rid = rankID
                while active >= concurrency { _ = await sem.stream.first(where: { _ in true }) }
                active += 1
                group.addTask {
                    defer {
                        active -= 1
                        sem.continuation.yield()
                    }
                    if let total = await client.rankTotal(rankID: rid) {
                        return (pid, rid, index, total)
                    }
                    return nil
                }
            }
            for await hit in group {
                if let hit { hits.append(hit) }
            }
        }
        await MainActor.run {
            for (pid, _, _, total) in hits {
                if let idx = feed.topLists.firstIndex(where: { $0.id == pid }) {
                    feed.topLists[idx].trackCount = total
                }
            }
        }
    }
}


// MARK: - Tab 枚举

enum DiscoverTab: String, CaseIterable, Hashable {
    /// 🔴 2026-11-09：用户要求「榜单后面加一个歌手板块」—— 顺序按 allCases，
    ///    所以 artists 必须排在 ranks 之后、audiobook 之前。
    case recommend, playlists, ranks, artists, audiobook
    var title: String {
        switch self {
        case .recommend: return "推荐"
        case .ranks: return "榜单"
        case .playlists: return "歌单"
        case .artists: return "歌手"
        case .audiobook: return "听书"
        }
    }
}

// MARK: - 封面功能卡（每日推荐 / 猜你喜欢）

/// 大封面 + 标签叠加 + 底部标题副标题 + 播放按钮。
struct CoverFeatureCard: View {
    let width: CGFloat
    let height: CGFloat
    let coverURL: URL?
    let title: String
    let subtitle: String
    var isPlaying: Bool = false
    var showPlayButton: Bool = true
    var showText: Bool = true   // 小卡传 false 隐藏所有文字
    /// 🔴 v2.9.7：副标题最多显示几行（默认 1；「每日推荐」「猜你喜欢」传 3 显示多首歌）
    var subtitleLineLimit: Int = 1
    var onPlay: () -> Void = {}

    private var corner: CGFloat { 14 }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // 封面图（传完整宽高让 scaledToFill 铺满整个卡片）
            CoverImage(url: coverURL,
                       fallbackKeys: [],
                       seed: title,
                       size: min(width, height),
                       corner: corner,
                       displayWidth: width,
                       displayHeight: height)

            // 底部黑色半透明渐变遮罩（有文字才需要）
            if showText {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer()
                    LinearGradient(colors: [.clear, Color.black.opacity(0.75)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: height * 0.5)
                }
                .frame(width: width, height: height)
            }

            // 标题 + 副标题 + 播放按钮（底部）
            HStack(alignment: .bottom) {
                if showText {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: width * 0.13, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: width * 0.075))
                                .foregroundStyle(.white.opacity(0.85))
                                // 🔴 v2.9.7：副标题可以放多首歌名（多行显示），
                                // 单行时行为和以前一样。
                                .lineLimit(subtitleLineLimit)
                                .minimumScaleFactor(0.5)
                        }
                    }
                }
                if showPlayButton {
                    Spacer()
                    Button {
                        onPlay()
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.25), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .highPriorityGesture(TapGesture().onEnded { onPlay() })
                }
            }
            .padding(10)
            .frame(width: width)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

// MARK: - 纯色图标卡（百万收藏 / 新歌推荐）

/// 渐变背景 + 大图标 + 左上角标题。
struct IconFeatureCard: View {
    let width: CGFloat
    let desiredHeight: CGFloat   // 仅用于内部计算字号/图标大小，不锁死 frame
    let title: String
    let systemIcon: String
    let gradientColors: [Color]

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: gradientColors,
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)

            Text(title)
                .font(.system(size: width * 0.16, weight: .bold))
                .foregroundStyle(Color(white: 0.15))
                .padding(10)

            Image(systemName: systemIcon)
                .font(.system(size: min(width, desiredHeight) * 0.55, weight: .light))
                .foregroundStyle(Color(white: 0.45))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, width * 0.12)
                .padding(.bottom, desiredHeight * 0.18)
        }
        .frame(width: width)   // 只锁宽度，高度由外层 frame 决定
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Feed 歌曲行

struct FeedSongRow: View {
    let song: Song
    var showLimitTag: Bool = false
    @ObservedObject private var library = LibraryStore.shared

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: song.artworkURL,
                       fallbackKeys: song.coverFallbackKeys,
                       seed: "\(song.artist)-\(song.title)",
                       size: 56,
                       corner: 5)
            VStack(alignment: .leading, spacing: 6) {
                Text(song.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                // 🔴 用户要求：列表里不再显示 VIP 标签（只在迷你播放器 / 竖屏播放器保留）。
                Text(song.artist)
                    .font(.system(size: 13))
                    .foregroundStyle(AppStyle.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                _ = library.toggleFavorite(song)
                Haptics.light()
            } label: {
                Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                    .font(.system(size: 20))
                    .foregroundStyle(library.isFavorite(song) ? AppStyle.like : AppStyle.secondaryText.opacity(0.7))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: - 歌手行

struct ArtistRow: View {
    let artist: Artist
    var isPlaying: Bool = false
    @ObservedObject private var library = LibraryStore.shared

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: artist.coverURL,
                       fallbackKeys: [artist.id],
                       seed: artist.name,
                       size: 46,
                       corner: 23)
            VStack(alignment: .leading, spacing: 4) {
                Text(artist.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                Text(fansText)
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }
            Spacer()
            if isPlaying {
                ProgressView()
            }
            Button {
                _ = library.toggleArtistFavorite(artist)
                Haptics.light()
            } label: {
                Image(systemName: library.isFavoriteArtist(artist) ? "heart.fill" : "heart")
                    .font(.system(size: 18))
                    .foregroundStyle(library.isFavoriteArtist(artist) ? AppStyle.like : AppStyle.tertiaryText)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var fansText: String {
        if artist.fansCount >= 10_000 {
            return String(format: "%.1f万粉丝", Double(artist.fansCount) / 10_000)
        } else if artist.fansCount > 0 {
            return "\(artist.fansCount) 粉丝"
        }
        return "热门歌手"
    }
}

// MARK: - 更多歌手页（热门歌手"更多"入口，无限下拉刷新）

/// 热门歌手「更多」页：先展示首页已加载的歌手，再往底部滚动时逐页加载，
/// 直到接口返回不足一页（到底）。支持顶部下拉刷新（重置后从第一页重新拉取）。
struct MoreArtistsView: View {
    /// 首页推荐流里已加载的热门歌手（通常 50 位），作为首屏内容，避免重复请求。
    let initial: [Artist]

    @State private var artists: [Artist] = []
    /// 下一页要拉的页码。首页 initial 已涵盖前若干页，这里接着往后翻。
    @State private var page: Int = 1
    @State private var isLoadingMore = false
    @State private var hasMore = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if artists.isEmpty {
                    ListRowsSkeleton(rows: 8)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .padding(.top, 16)
                } else {
                    // 用 LazyVStack：只有滚到视口的行才构建，配合底部 onAppear 触发器
                    // 实现无限滚动（前面 VStack 全量渲染 50+ 行会越滚越卡）。
                    LazyVStack(spacing: 0) {
                        ForEach(artists) { artist in
                            artistRow(artist)
                                .id(artist.id)
                            if artist.id != artists.last?.id {
                                Divider().padding(.leading, 68)
                            }
                        }

                        if hasMore {
                            SkeletonInlineRow()
                                .padding(.vertical, 16)
                            // 🔴 滚到底部自动加载下一页；isLoadingMore / hasMore 双保险防重复触发
                            .onAppear { Task { await loadMore() } }
                        } else {
                            Text("已经到底啦 ~")
                                .font(.system(size: 12))
                                .foregroundStyle(AppStyle.tertiaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                        }
                    }
                    .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    // 🔴 给右侧英文选择条留白，避免挡住歌手名
                    .padding(.trailing, 18)
                }
            }
            .background(AppStyle.background)
            .overlay(alignment: .trailing) { alphabetBar(proxy: proxy) }
            .navigationTitle("热门歌手")
            .navigationBarTitleDisplayMode(.inline)
            // 🔴 v2.9.6(修正)：二级页/弹窗的导航栏统一改成白色（主页那四个保持淡蓝渐变）
            .kugouNavigationBarBackground()
            // 顶部下拉刷新：清空后从第一页重新拉取
            .refreshable { await reload() }
            .task {
                guard artists.isEmpty else { return }
                artists = initial
                // initial 已涵盖前 (initial.count/20) 页，接着往后翻
                page = initial.isEmpty ? 1 : (initial.count / 20) + 1
                await loadMore()
            }
        }
    }

    /// 右侧英文选择条：A–Z + #，点击滚到该字母第一位歌手。
    /// 只对已加载出的歌手生效（列表是无限滚动，未加载的字母点了也不跳）。
    private func alphabetBar(proxy: ScrollViewProxy) -> some View {
        // 🔴 两边都必须是 [String]：Array("ABC") 是 [Character]，[String]+[Character]
        // 类型不匹配，会把 ForEach 的泛型推断带崩（CI 上 5 个 error 全是这一行连坐）。
        let letters = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { String($0) }
        return VStack(spacing: 1) {
            ForEach(letters, id: \.self) { letter in
                Button {
                    if let target = artists.first(where: { $0.initialLetter == letter }) {
                        withAnimation { proxy.scrollTo(target.id, anchor: .top) }
                    }
                } label: {
                    Text(letter)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(hasLetter(letter)
                                        ? AppStyle.tertiaryText
                                        : AppStyle.tertiaryText.opacity(0.25))
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                .disabled(!hasLetter(letter))
            }
        }
        .padding(.trailing, 3)
        .padding(.vertical, 6)
    }

    private func hasLetter(_ letter: String) -> Bool {
        artists.contains { $0.initialLetter == letter }
    }

    private func artistRow(_ artist: Artist) -> some View {
        NavigationLink {
            ArtistDetailView(artist: artist)
        } label: {
            ArtistRow(artist: artist, isPlaying: false)
        }
        .buttonStyle(.plain)
    }

    /// 拉取下一页并追加（按 id 去重，防止 initial 与后续分页重叠）。
    private func loadMore() async {
        guard hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let batch = await KugouClient.shared.hotArtistsPage(page: page, perPage: 20)
        await MainActor.run {
            let existing = Set(artists.map(\.id))
            for a in batch where !existing.contains(a.id) {
                artists.append(a)
            }
            page += 1
            if batch.isEmpty || batch.count < 20 { hasMore = false }
            Log.info("歌手", "更多页累计 \(artists.count) 位，hasMore=\(hasMore)")
        }
    }

    private func reload() async {
        await MainActor.run {
            // 先重新铺上首页已加载的歌手（秒回首屏），再从其后继续翻页
            artists = initial
            page = initial.isEmpty ? 1 : (initial.count / 20) + 1
            hasMore = true
        }
        await loadMore()
    }
}

// MARK: - 榜单行

private struct RankRow: View {
    let playlist: Playlist
    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: playlist.coverURL,
                       fallbackKeys: [playlist.id],
                       seed: playlist.name,
                       size: 48,
                       corner: 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if playlist.trackCount > 0 {
                        Text("\(playlist.trackCount) 首")
                            .font(.system(size: 11))
                            .foregroundStyle(AppStyle.accent)
                    } else if !playlist.updateFrequency.isEmpty {
                        Text(playlist.updateFrequency)
                            .font(.system(size: 11))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                    Text("酷狗")
                        .font(.system(size: 10))
                        .foregroundStyle(AppStyle.tertiaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(AppStyle.accent.opacity(0.12), in: Capsule())
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppStyle.tertiaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: - 🔴 2026-11-13 第七轮：主页顶栏「已连接」接入当前音源状态
//
// 单独抽成一个小视图订阅 SourceHealth / SourceStore：音源检测每写完一条结果，
// 只重算这一小块，不会让 DiscoverView 整页 body 重算（主页卡顿红线）。
// 颜色规则与「第三方音源」列表里的圆点一致：音源绿=绿、音源红=红。
//   · 有任一启用音源检测为「可用（绿点）」→ 绿点 + 已连接；
//   · 一个可用都没有、且检测出了「无用（红点）」→ 红点 + 未连接；
//   · 还没检测完 / 检测被跳过 → 保持绿点 + 已连接（不误报异常）。
private struct SourceStatusBadge: View {
    @ObservedObject private var health = SourceHealth.shared
    @ObservedObject private var sourceStore = SourceStore.shared

    private var isRed: Bool {
        let enabled = sourceStore.sources.filter { $0.enabled && $0.isUsable }
        guard !enabled.isEmpty else { return false }
        var hasOK = false
        var hasBad = false
        for source in enabled {
            switch health.status(for: source.id) {
            case .ok: hasOK = true
            case .bad: hasBad = true
            default: break
            }
        }
        return !hasOK && hasBad
    }

    private var dotColor: Color {
        isRed ? Color(red: 0.90, green: 0.22, blue: 0.22)
              : Color(red: 0.16, green: 0.76, blue: 0.38)
    }

    private var textColor: Color {
        isRed ? Color(red: 0.78, green: 0.18, blue: 0.18)
              : Color(red: 0.13, green: 0.58, blue: 0.30)
    }

    var body: some View {
        HStack(spacing: 3) {
            // 🔴 发光圈改小：圆点 4pt、光晕 2.2 倍、blur 1.8（见 BreathingStatusDot）。
            BreathingStatusDot(size: 4, color: dotColor)
                .frame(width: 7, height: 7)
            Text(isRed ? "未连接" : "已连接")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(textColor)
                .frame(width: 30, alignment: .leading)
        }
        // 🔴 2026-11-15 第十七轮：绿点 / 文字 / 整块都固定宽度，且**无条件**
        //    禁用整棵子树的 SwiftUI 隐式动画（第十六轮只禁了 isRed，其它状态
        //    刷新仍可能带进布局插值）。呼吸效果已搬到 CALayer，不依赖 SwiftUI。
        .frame(width: 46, alignment: .leading)
        .animation(nil)
    }
}

/// 🔴 v3.0.30：抖音卡片封面右侧的半屏黑胶唱片。
/// 播放本列表歌曲时由 TimelineView 驱动匀速转动（24 秒一圈）；暂停/非本列表歌曲时静止。
/// 🔴 v3.0.31：唱片中心标签也嵌入当前歌曲封面。
/// 🔴 v3.0.32：中心封面放在转动层之外（静态），避免 TimelineView 每帧重建把封面加载
///    `.task` 反复取消导致中心图一直显示不出来；唱纹/底色层随唱片转动。
/// 黑胶唱片（v3.1.2 起内部可见 —— 「歌单推荐 / 我的歌单」复用同一枚唱片）。
struct VinylDisc: View {
    let size: CGFloat
    let isSpinning: Bool
    let coverURL: URL?
    let fallbackKeys: [String]
    let seed: String
    /// 🔴 v3.0.62：推荐页「热门歌手专辑」的黑胶不要投影（投影会在浅色底上糊出一块
    ///    方形色块，用户说的「方形灰色背景」）。默认 true，其它调用点不变。
    var hasShadow: Bool = true
    /// 🔴 v3.0.68：换专辑时是否保留上一张的封面图。默认保留（列表原地不动时不闪白）；
    ///    「推进播放器的那张」必须传 false —— 否则换专辑后中心封面还挂着上一张的图。
    var retainPrevious: Bool = true
    /// 🔴 v3.1.9：中心标签的兜底底色。传深色时是「空唱片」（没有封面、也不出现白色占位块），
    ///    用于歌单数据还没回来时占住右侧位置；默认 nil，所有既有调用点行为不变。
    var centerFallback: Color? = nil
    /// 🔴 v3.2.4：歌单自定义封面（传了就优先画，不再联网 resolve）。
    var overrideImage: UIImage? = nil

    /// 🔴 v3.2.5：旋转改由图层动画驱动（见 SpinningDisc）。
    ///    v3.2.3 的 SwiftUI repeatForever 会因上层重绘被打断、从 0 度重来（用户实测
    ///    「转一会又回正，一圈都转不到」），这里换成挂在下层图层上的无限动画。
    var body: some View {
        Group {
            if isSpinning {
                SpinningDisc(isSpinning: true, duration: 24, contentKey: spinContentKey) {
                    // 先栅格化成一张纹理再转：每帧只剩一次纹理旋转，GPU 开销最低。
                    discContent
                        .drawingGroup(opaque: false, colorMode: .nonLinear)
                }
            } else {
                discContent
            }
        }
        .frame(width: size, height: size)
        // 🔴 阴影放在旋转层外面，且**只在静止时画**：
        //    转起来以后圆形唱片的投影看不出变化，但每帧重算离屏模糊非常吃 GPU，
        //    两张以上同时转就会拖慢滚动。旋转时直接不要阴影。
        .shadow(color: (!isSpinning && hasShadow) ? .black.opacity(0.18) : .clear,
                radius: 6, y: 3)
    }

    /// 唱片内容指纹：封面 / 兜底底色 / 尺寸变化才需要重新灌入内容。
    private var spinContentKey: String {
        let art = coverURL?.absoluteString ?? ""
        let overlay = overrideImage.map { String(ObjectIdentifier($0).hashValue) } ?? "-"
        return "\(art)|\(fallbackKeys.joined(separator: ","))|\(seed)|\(Int(size))|\(overlay)|\(centerFallback == nil ? "c" : "d")"
    }

    private var discContent: some View {
        ZStack {
            // 🔴 v3.0.41：外圈柔和光晕 + 阴影，让唱片边缘更圆润不发硬。
            Circle()
                .stroke(Color.white.opacity(0.06), lineWidth: 3)
                .frame(width: size * 0.985, height: size * 0.985)
            Circle().fill(Color(white: 0.08))
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                .frame(width: size * 0.96, height: size * 0.96)
            // 🔴 v3.0.41：细密纹路（网易云同款多圈细纹），等间距。
            ForEach(Array(stride(from: 0.62, through: 0.92, by: 0.05)), id: \.self) { fraction in
                Circle()
                    .stroke(Color.white.opacity(0.05), lineWidth: 0.6)
                    .frame(width: size * fraction, height: size * fraction)
            }
            Circle().fill(Color(white: 0.16)).frame(width: size * 0.56, height: size * 0.56)
            CoverImage(url: coverURL,
                       fallbackKeys: fallbackKeys,
                       seed: seed,
                       size: 200, corner: 0,
                       displayWidth: size * 0.56, displayHeight: size * 0.56,
                       fallbackColor: centerFallback,
                       hiRes: true, retainPreviousOnUpdate: retainPrevious,
                       overrideImage: overrideImage)
                .frame(width: size * 0.56, height: size * 0.56)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
        }
    }
}
