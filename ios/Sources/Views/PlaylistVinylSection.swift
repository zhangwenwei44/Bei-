import SwiftUI

/// 🔴 v3.1.2：歌单版「黑胶轮播」板块 —— 与「热门歌手专辑」同一套视觉与手势：
///    左侧 148 正方形卡（当前歌单）+ 右边缘露出半张黑胶 + 右侧一排可推可点的黑胶。
///
/// 为什么单独抽成子视图：同一套版式现在要用在两处（「歌单推荐」和「我的歌单」），
/// 而且每处都要独立维护「待推队列 / 卡位索引 / 拖动位移」这些 @State。
///
/// 与上一版的两个关键修复：
///  1. 待推队列改为「推过的排到队尾」（以前用「排除当前张」实时算，推掉第二张后
///     第一张又回到列首，表现就是只有两张唱片能推进去）。
///  2. 播放钮独立成按钮（不再只是卡片上的装饰图标）：整张歌单入队播放；
///     同一张再点一次切换播放 / 暂停；拉歌单歌曲期间显示转圈。
struct PlaylistVinylSection: View {
    let title: String
    let playlists: [Playlist]
    var onMore: (() -> Void)? = nil
    /// 卡片点按后进哪个详情页（歌单广场用 PlaylistDetailView，我的歌单用 KugouPlaylistDetail）。
    let detail: (Playlist) -> AnyView
    /// 拉整张歌单的歌曲（不同来源用不同接口）。
    let songsProvider: (Playlist) async -> [Song]
    /// 🔴 v3.2.4：长按卡位（用于「私藏歌单 ⇄ 自建歌单」切换）。
    var onLongPress: (() -> Void)? = nil

    @EnvironmentObject private var store: PlayerStore
    @ObservedObject private var covers = PlaylistCoverStore.shared

    /// 卡位上的那张（nil = 还没初始化，用列表第一张）
    @State private var featureID: String?
    /// 🔴 v3.3.5：上次退出前卡位歌单的 id，冷启动恢复用（queueID 在部分入口是 feed: 前缀，
    ///    靠它匹配不到歌单时，用这个持久化的卡位 id 把上次那张恢复到卡位）。
    @AppStorage("aurora.vinyl.featureID") private var restoredFeatureID: String?
    /// 右侧黑胶列 = 待推队列（推过的排到队尾循环）
    @State private var queue: [Playlist] = []
    @GestureState private var drag: CGFloat = 0
    @State private var scrollIndex = 0
    /// 正在拉这首歌单的歌曲
    @State private var isLoading = false
    /// 🔴 v3.1.14：卡片副标题要显示「N 首 · 总时长」。时长只在可见的几张卡上懒加载
    /// （每张一次歌单接口，串行 + 间隔），避免推荐页一进来并发拉十几张歌单解析 JSON 造成卡顿。
    @State private var durations: [String: Double] = [:]
    /// 🔴 v3.1.16：可见卡的歌曲顺手缓存一份。之前点播放要现场拉歌单接口（几秒没反应，
    ///    用户会连点好几次），现在点下去直接用缓存开播。
    @State private var songCache: [String: [Song]] = [:]
    /// 🔴 v3.2.8：歌单的封面兜底键（首曲的 kg:/al: 键）。自建歌单服务端常常没有 pic，
    ///    之前卡片只能拿 `playlist.id` 去查登记表，查不到就一直停在上一张图上
    ///    （用户反馈「推别的歌单进来图片不会变」）。
    @State private var coverKeys: [String: [String]] = [:]

    /// 视觉参数与「热门歌手专辑」完全一致
    private let cardSize: CGFloat = 148
    private let discSize: CGFloat = 128
    private let discPeek: CGFloat = 58

    private var current: Playlist? {
        if let featureID, let hit = playlists.first(where: { $0.id == featureID }) { return hit }
        return playlists.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if playlists.isEmpty {
                skeleton
            } else {
                ZStack(alignment: .topLeading) {
                    vinylRow
                        .zIndex(1)
                    ZStack(alignment: .leading) {
                        peekDisc
                        if let current {
                            featureCard(current)
                                .zIndex(2)
                        }
                    }
                    .frame(width: cardSize, height: cardSize, alignment: .leading)
                    .zIndex(2)
                }
                .frame(height: cardSize)
                .padding(.horizontal, 16)
            }
        }
        .onAppear { sync() }
        .onChange(of: playlists.map(\.id)) { _ in sync() }
        // 只为当前可见的卡位 + 前两张黑胶加载时长，进页面后错峰跑，不抢首屏。
        .task(id: visibleDurationKey) {
            await loadVisibleDurations()
        }
        // 🔴 v3.3.3：详情链接挂在板块根部（与发现页 pendingArtist 同款可用写法），
        //    不能嵌进卡片的条件分支里 —— 那样链接在点开瞬间才进入层级，active 绑定
        //    先触发了，导航会被丢掉（表现就是点封面进不去列表）。
        .background(
            NavigationLink(
                isActive: Binding(
                    get: { openedPlaylist != nil },
                    set: { if !$0 { openedPlaylist = nil } }
                )
            ) {
                if let target = openedPlaylist {
                    detail(target)
                }
            } label: {
                EmptyView()
            }
        )
    }

    /// 可见卡片的 id 串（卡位 + 队列前两位）。变化时重新触发一次时长加载。
    private var visibleDurationKey: String {
        var ids: [String] = []
        if let id = current?.id { ids.append(id) }
        ids.append(contentsOf: queue.prefix(2).map(\.id))
        return ids.joined(separator: ",")
    }

    private func loadVisibleDurations() async {
        var ids: [String] = []
        if let id = current?.id { ids.append(id) }
        ids.append(contentsOf: queue.prefix(2).map(\.id))
        for id in ids where durations[id] == nil {
            guard let playlist = playlists.first(where: { $0.id == id }) else { continue }
            let songs = await songsProvider(playlist)
            guard !songs.isEmpty else { continue }
            let total = songs.reduce(0.0) { $0 + max(0, $1.duration) }
            durations[id] = total
            storeSongsCache(songs, for: id)
            // 🔴 v3.2.8：歌单没有自带封面时，用首曲封面顶上（卡片 / 黑胶中心都能出图）。
            if let first = songs.first {
                coverKeys[id] = first.coverFallbackKeys
                CoverResolver.shared.bind(from: [first], to: [playlist.id])
            }
            // 错峰：一张一张来，给主线程留出滚动/动画的余量。
            _ = try? await Task.sleep(nanoseconds: 600_000_000)
        }
    }

    /// 缓存再按（点播放要用的）歌单歌曲，只保留最近几张，避免把整页十几张歌单都堆在内存里。
    private func storeSongsCache(_ songs: [Song], for id: String) {
        songCache[id] = songs
        if songCache.count > 6, let oldest = songCache.keys.first(where: { $0 != id }) {
            songCache.removeValue(forKey: oldest)
        }
    }

    /// 「N 首 · 5 小时 12 分」；时长还没回来时先只显示数量。
    private func statsText(_ playlist: Playlist) -> String {
        let count = playlist.trackCount > 0 ? playlist.trackCount : 0
        let countText = count > 0 ? "\(count) 首" : "歌单"
        guard let seconds = durations[playlist.id], seconds > 0 else { return countText }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(countText) · \(hours) 小时 \(minutes) 分" }
        return "\(countText) · \(max(1, minutes)) 分钟"
    }

    // MARK: 头部

    private var header: some View {
        HStack {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
            Spacer()
            if let onMore {
                Button {
                    onMore()
                } label: {
                    HStack(spacing: 2) {
                        Text("更多").font(.system(size: 12))
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                    .foregroundStyle(AppStyle.tertiaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 44)
        .padding(.bottom, 10)
    }

    // MARK: 数据同步

    private func sync() {
        guard let first = playlists.first else {
            featureID = nil
            restoredFeatureID = nil
            queue = []
            scrollIndex = 0
            return
        }
        var target: String?
        if let featureID, playlists.contains(where: { $0.id == featureID }) {
            // 保留用户已经推到卡位的那张
            target = featureID
        } else if let restored = restoredFeatureID,
                  playlists.contains(where: { $0.id == restored }) {
            // 🔴 v3.3.5：冷启动 @State 已丢，先按上次退出前持久化的卡位歌单恢复。
            target = restored
        } else if let playing = playlists.first(where: { $0.id == store.queueID })
                    ?? playlists.first(where: { !(store.queueTitle?.isEmpty ?? true) && $0.name == store.queueTitle }) {
            // 正在播放的那张占住卡位；queueID 对不上时用队列标题（歌单名）再兜一次。
            target = playing.id
        } else {
            target = first.id
        }
        featureID = target
        restoredFeatureID = target
        queue = playlists.filter { $0.id != target }
        scrollIndex = min(scrollIndex, max(0, queue.count - 1))
    }

    // MARK: 卡片位

    /// 待推入详情页的歌单（由根部隐藏 NavigationLink 响应）。
    @State private var openedPlaylist: Playlist?
    /// 长按后的短暂冷却：避免抬手那一下又被当成点按进详情。
    @State private var suppressTap = false

    private func featureCard(_ playlist: Playlist) -> some View {
        cardBody(playlist)
            .overlay(alignment: .bottomTrailing) {
                playButton(playlist)
                    .padding(6)
            }
            .frame(width: cardSize, height: cardSize)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !suppressTap else { suppressTap = false; return }
                openedPlaylist = playlist
            }
            .onLongPressGesture(minimumDuration: 0.5) {
                suppressTap = true
                onLongPress?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { suppressTap = false }
            }
    }

    private func cardBody(_ playlist: Playlist) -> some View {
        let isThis = store.queueID == playlist.id
        let custom = covers.image(for: Self.listID(playlist))
        // 🔴 v3.2.8：这张歌单已经有「能出的图」（自带封面 / 自定义封面 / 首曲兜底键）时
        //    才保留上一张过渡；什么都没有就别死守旧图，否则推了新歌单卡片还是老图片。
        let hasKnownCover = custom != nil || playlist.coverURL != nil || coverKeys[playlist.id] != nil
        return ZStack(alignment: .bottom) {
            // 🔴 v3.1.7：修「黑胶卡片换卡时先闪一块白色才出图」。
            //    之前这里挂了 `.id(playlist.id)`，换卡位等于把 CoverImage 整个重建，
            //    @State 里的图被清空 → 必然先过一帧白色流光占位。
            //    现在去掉 .id，再开 retainPreviousOnUpdate：新封面上来前一直显示上一张，
            //    到位后淡入切换，中间不再有白块。
            CoverImage(url: playlist.coverURL,
                       fallbackKeys: coverKeys[playlist.id] ?? [playlist.id],
                       seed: playlist.name,
                       size: 300, corner: 5,
                       displayWidth: cardSize, displayHeight: cardSize,
                       hiRes: true,
                       retainPreviousOnUpdate: hasKnownCover,
                       overrideImage: custom)
                .frame(width: cardSize, height: cardSize)

            LinearGradient(colors: [.clear, .black.opacity(0.55)],
                           startPoint: .center, endPoint: .bottom)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    // 🔴 v3.1.3：长歌单名改成跑马灯（与歌单页/榜单卡同一套横向滚动）
                    MarqueeText(text: playlist.name, size: 13, weight: .semibold, color: .white)
                    // 🔴 v3.1.14：这张歌单就是当前播放队列时，额外显示正在播放的歌曲名；
                    //    副标题固定显示「N 首 · 总时长」（替换掉原来「我收藏的 / 宝藏歌曲收藏夹」这类没信息量的文案）。
                    Text(statsText(playlist))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                    // 🔴 v3.1.18：去掉行首的「♪」，歌曲名后面接歌手名（「歌曲 · 歌手」）。
                    if isThis, let cur = store.current {
                        MarqueeText(text: cur.artist.isEmpty ? cur.title : "\(cur.title) · \(cur.artist)",
                                    size: 10.5, weight: .regular,
                                    color: .white.opacity(0.9))
                    }
                }
                // 右下角留出播放钮的位置
                Spacer(minLength: 36)
            }
            .foregroundStyle(.white)
            .padding(10)
        }
        .frame(width: cardSize, height: cardSize)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
    }

    /// 卡片右下角的播放钮：可视 28pt，命中区 44pt。
    private func playButton(_ playlist: Playlist) -> some View {
        let isThis = store.queueID == playlist.id
        let playing = isThis && store.isPlaying
        return Button {
            Haptics.soft()
            if isThis {
                store.toggle()
            } else {
                Task { await play(playlist) }
            }
        } label: {
            // 🔴 v3.1.11：与顶部大卡完全同款 —— 播放中是**裸露的白色均衡器动态条**（不带任何圆圈底），
            //    暂停时是白色实心圆 + 黑色播放三角。之前套了一层半透明白圆，看着像卡住的按钮。
            Group {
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
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayPulseButtonStyle())
        .accessibilityLabel(playing ? "暂停" : "播放歌单")
    }

    /// 露在卡片右边缘的那半张黑胶（画在卡片下层）
    private var peekDisc: some View {
        // 🔴 v3.1.3：卡位歌单正在播放时，这张唱片要跟着转。
        // 🔴 v3.2.8：判定放宽 —— 队列来源对不上、但当前播放的歌确实属于这张歌单（有缓存）时也转。
        let spinning = currentIsPlaying
        return VinylDisc(size: discSize, isSpinning: spinning,
                  coverURL: current?.coverURL ?? store.current?.artworkURL,
                  fallbackKeys: current.map { coverKeys[$0.id] ?? [$0.id] } ?? [],
                  seed: current?.name ?? "playlist-peek",
                  hasShadow: false,
                  retainPrevious: true,
                  overrideImage: current.flatMap { covers.image(for: Self.listID($0)) })
            .frame(width: discSize, height: discSize)
            .offset(x: cardSize - discSize + discPeek)
            .animation(.spring(response: 0.34, dampingFraction: 0.8), value: current?.id)
    }

    /// 卡位歌单是否「正在播放」：队列来源命中，或当前这首歌确实属于它（已缓存过歌曲）。
    private var currentIsPlaying: Bool {
        guard store.isPlaying, let cur = current else { return false }
        if store.queueID == cur.id { return true }
        guard let playing = store.current, let cached = songCache[cur.id] else { return false }
        return cached.contains { $0.id == playing.id }
    }

    // MARK: 黑胶列

    private var vinylRow: some View {
        let step = discSize + 12
        return GeometryReader { _ in
            HStack(spacing: 12) {
                ForEach(queue) { playlist in
                    VinylDisc(size: discSize, isSpinning: false,
                              coverURL: playlist.coverURL ?? store.current?.artworkURL,
                              fallbackKeys: coverKeys[playlist.id] ?? [playlist.id],
                              seed: playlist.name,
                              hasShadow: false,
                              overrideImage: covers.image(for: Self.listID(playlist)))
                        .frame(width: discSize, height: discSize)
                        .contentShape(Circle())
                        .onTapGesture { absorb(playlist) }
                }
                // 🔴 v3.1.9：修「刚启动时歌单推荐右边没有黑胶唱片」。
                //    首屏歌单数据只回来 1 条时 queue 为空，右侧就是一块空白。
                //    这里补两枚「空唱片」占位（纯黑胶、中心深色、无封面），数据多起来后自然被真唱片替换。
                if queue.isEmpty, current != nil {
                    ForEach(0..<2, id: \.self) { i in
                        VinylDisc(size: discSize, isSpinning: false,
                                  coverURL: nil,
                                  fallbackKeys: [],
                                  seed: "empty-slot-\(i)",
                                  hasShadow: false,
                                  centerFallback: Color(white: 0.17))
                            .frame(width: discSize, height: discSize)
                            .allowsHitTesting(false)
                    }
                }
            }
            .padding(.leading, cardSize + discPeek + 8)
            .frame(height: cardSize, alignment: .center)
            .offset(x: -CGFloat(min(scrollIndex, max(0, queue.count - 1))) * step + drag)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: scrollIndex)
            .simultaneousGesture(
                // 🔴 v3.3.0：判定阈值从 8pt/40pt 放宽到 4pt/6pt。
                //    v3.2.9 之前「推一下」要滑动超过 40pt 才生效，手指稍一抖就只是
                //    一条被丢弃的拖拽，同时 TapGesture 又被拖拽抢掉 —— 表现就是「怎么推都没反应」。
                //    现在：只要手指横向动过 6pt 就当作推这一张，彻底不用「使劲甩」。
                DragGesture(minimumDistance: 4)
                    .updating($drag) { value, state, _ in
                        state = value.translation.width
                    }
                    .onEnded { g in
                        let dx = g.translation.width
                        let dy = g.translation.height
                        guard !queue.isEmpty, abs(dx) > 6, abs(dx) > abs(dy) else { return }
                        let steps = max(1, Int((abs(dx) / step).rounded()))
                        if dx < 0 {
                            let slot = min(scrollIndex, queue.count - 1)
                            absorb(queue[slot])
                            scrollIndex = max(0, min(slot + steps - 1, queue.count - 1))
                        } else {
                            scrollIndex = max(0, scrollIndex - steps)
                        }
                    }
            )
        }
        .frame(height: cardSize)
        .clipped()
    }

    /// 把一张歌单吸进卡位：被点的那张上位，原卡位排到队尾继续循环。
    /// 🔴 v3.1.5：推入后立刻播放这张歌单（之前只换卡位图、不播歌）。
    /// 🔴 v3.2.9：修「推了别的唱片，卡片还停在第一张、歌也不换」——
    ///    旧实现把被推的那张 append 到队尾，导致队列里同时存在「卡位歌单」和它自己，
    ///    队列只剩一张时还会因为 `queue.count > 1` 的拖拽守卫直接不响应。
    ///    现在：队列严格等于「除卡位之外的全部」，卡位换人时把旧卡位排到队尾。
    private func absorb(_ playlist: Playlist) {
        guard playlist.id != featureID else { return }
        // 🔴 v3.3.1：只允许推当前分组里的歌单；残留的上一分组唱片不参与卡位/开播。
        guard playlists.contains(where: { $0.id == playlist.id }) else { return }
        let oldCard = current
        var next = queue.filter { $0.id != playlist.id }
        // 旧卡位回到队尾（保持「能一直推下去」的循环），但绝不与当前卡位重复。
        if let oldCard, !next.contains(where: { $0.id == oldCard.id }) {
            next.append(oldCard)
        }
        queue = next
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            featureID = playlist.id
        }
        scrollIndex = 0
        Haptics.soft()
        Log.info("发现页", "卡位换成「\(playlist.name)」，队列 \(queue.count) 张")
        // 已经在播放这张歌单时不要再触发 play()（那会变成暂停），只有在它还不是当前队列时才取歌开播。
        if store.queueID != playlist.id || store.queue.isEmpty {
            Task { await play(playlist) }
        }
    }

    // MARK: 播放

    @MainActor private func play(_ playlist: Playlist) async {
        if store.queueID == playlist.id, !store.queue.isEmpty {
            if store.isPlaying { store.pause() } else { store.play() }
            Haptics.soft()
            return
        }
        // 已经有一个歌单在取歌中，别再叠第二个请求（叠了会互相抢 store，表现就是「点几次才播」）。
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var songs = songCache[playlist.id] ?? []
        if songs.isEmpty {
            songs = await songsProvider(playlist)
        }
        // 🔴 v3.3.4：歌单列表是倒序（后加入的在最前），详情页开播也是从列表第一首起。
        //    这里和详情页保持同一倒序基准，否则发现页推歌单会从服务端正序第一首开始播，
        //    听起来就像「不是从第一首开始放」。
        songs = Array(dedupForQueue(songs).reversed())
        if songs.isEmpty {
            // 兜底：按歌单名搜一遍（接口偶发失败时也不至于点了完全没反应）
            songs = dedupForQueue((try? await KugouClient.shared.searchSongs(keyword: playlist.name, limit: 50)) ?? [])
        }
        guard !songs.isEmpty else {
            Log.warn("发现页", "歌单「\(playlist.name)」没拉到歌曲，无法播放")
            return
        }
        storeSongsCache(songs, for: playlist.id)
        CoverResolver.shared.bind(from: songs, to: [playlist.id])
        store.setQueueOrigin(id: playlist.id, title: playlist.name)
        store.play(songs, startAt: 0)
        Haptics.soft()
        Log.info("发现页", "歌单播放「\(playlist.name)」\(songs.count) 首")
    }

    /// 歌单 id 去掉 "kugou-list:" 前缀后的 listid（自定义封面按它索引）。
    static func listID(_ playlist: Playlist) -> String {
        playlist.id.hasPrefix("kugou-list:")
            ? String(playlist.id.dropFirst("kugou-list:".count))
            : playlist.id
    }

    private func dedupForQueue(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        var out: [Song] = []
        for s in songs where seen.insert(s.id).inserted { out.append(s) }
        return out
    }

    // MARK: 占位

    private var skeleton: some View {
        SkeletonShimmer {
            ZStack(alignment: .topLeading) {
                HStack(spacing: 12) {
                    ForEach(0..<3, id: \.self) { _ in
                        SkeletonBlock(width: discSize, height: discSize, corner: discSize / 2)
                            .clipShape(Circle())
                    }
                }
                .padding(.leading, cardSize + discPeek + 8)
                .frame(height: cardSize, alignment: .center)

                ZStack(alignment: .leading) {
                    SkeletonBlock(width: discSize, height: discSize, corner: discSize / 2)
                        .clipShape(Circle())
                        .offset(x: cardSize - discSize + discPeek)
                    SkeletonBlock(width: cardSize, height: cardSize, corner: 5)
                }
                .frame(width: cardSize, height: cardSize, alignment: .leading)
            }
            .frame(height: cardSize)
            .padding(.horizontal, 16)
        }
        .frame(height: cardSize)
        .allowsHitTesting(false)
    }
}

/// 🔴 v3.1.7：歌单卡播放钮的按压动效（按下缩小回弹），替代 .plain。
struct PlayPulseButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.26, dampingFraction: 0.62), value: configuration.isPressed)
    }
}