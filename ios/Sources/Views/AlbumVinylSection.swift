import SwiftUI

/// 🔴 v3.3.9：收藏专辑版「黑胶轮播」板块 —— 与歌单黑胶（PlaylistVinylSection）同一套视觉与手势：
///    左侧 148 正方形卡（当前专辑）+ 右边缘露出半张黑胶 + 右侧一排可推可点的黑胶。
///
/// 与歌单版的差别：数据模型是 `Album`（无曲目数 / 时长 / 自定义封面），
///    副标题只显示歌手；点播放按专辑名 + 歌手搜歌入队；点卡片进轻量专辑详情。
struct AlbumVinylSection: View {
    let title: String
    let albums: [Album]
    /// 卡片点按后进哪个详情页。
    let detail: (Album) -> AnyView
    /// 拉整张专辑的歌曲（由外层注入，复用与详情页一致的解析规则）。
    let songsProvider: (Album) async -> [Song]
    /// 🔴 长按卡位（用于「私藏歌单 ⇄ 自建歌单 ⇄ 收藏专辑」切换）。
    var onLongPress: (() -> Void)? = nil

    @EnvironmentObject private var store: PlayerStore

    /// 卡位上的那张（nil = 还没初始化，用列表第一张）
    @State private var featureID: String?
    /// 右侧黑胶列 = 待推队列（推过的排到队尾循环）
    @State private var queue: [Album] = []
    @GestureState private var drag: CGFloat = 0
    @State private var scrollIndex = 0
    /// 正在拉这张专辑的歌曲
    @State private var isLoading = false
    /// 可见专辑的歌曲缓存（点播放直接用，避免现场拉接口几秒没反应）。
    @State private var songCache: [String: [Song]] = [:]

    /// 视觉参数与歌单黑胶 / 热门歌手专辑完全一致
    private let cardSize: CGFloat = 148
    private let discSize: CGFloat = 128
    private let discPeek: CGFloat = 58

    private var current: Album? {
        if let featureID, let hit = albums.first(where: { $0.id == featureID }) { return hit }
        return albums.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if albums.isEmpty {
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
        .onChange(of: albums.map(\.id)) { _ in sync() }
        // 🔴 详情链接挂在板块根部（与歌单黑胶同款可用写法），不能嵌进条件分支里。
        .background(
            NavigationLink(
                isActive: Binding(
                    get: { openedAlbum != nil },
                    set: { if !$0 { openedAlbum = nil } }
                )
            ) {
                if let target = openedAlbum {
                    detail(target)
                }
            } label: {
                EmptyView()
            }
        )
    }

    // MARK: 头部

    private var header: some View {
        HStack {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 44)
        .padding(.bottom, 10)
    }

    // MARK: 数据同步

    private func sync() {
        guard let first = albums.first else {
            featureID = nil
            queue = []
            scrollIndex = 0
            return
        }
        var target: String?
        if let featureID, albums.contains(where: { $0.id == featureID }) {
            target = featureID
        } else if let playing = albums.first(where: { $0.id == store.queueID })
                    ?? albums.first(where: { !(store.queueTitle?.isEmpty ?? true) && $0.name == store.queueTitle }) {
            target = playing.id
        } else {
            target = first.id
        }
        featureID = target
        queue = albums.filter { $0.id != target }
        scrollIndex = min(scrollIndex, max(0, queue.count - 1))
    }

    // MARK: 卡片位

    /// 待推入详情页的专辑（由根部隐藏 NavigationLink 响应）。
    @State private var openedAlbum: Album?
    /// 长按后的短暂冷却：避免抬手那一下又被当成点按进详情。
    @State private var suppressTap = false

    private func featureCard(_ album: Album) -> some View {
        cardBody(album)
            .overlay(alignment: .bottomTrailing) {
                playButton(album)
                    .padding(6)
            }
            .frame(width: cardSize, height: cardSize)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !suppressTap else { suppressTap = false; return }
                openedAlbum = album
            }
            .onLongPressGesture(minimumDuration: 0.5) {
                suppressTap = true
                onLongPress?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { suppressTap = false }
            }
    }

    private func cardBody(_ album: Album) -> some View {
        let isThis = store.queueID == album.id
        let aid = album.albumID
        return ZStack(alignment: .bottom) {
            CoverImage(url: album.coverURL,
                       fallbackKeys: aid.isEmpty ? [] : ["al:\(aid)"],
                       seed: album.name,
                       size: 300, corner: 5,
                       displayWidth: cardSize, displayHeight: cardSize,
                       hiRes: true,
                       retainPreviousOnUpdate: true)
                .frame(width: cardSize, height: cardSize)

            LinearGradient(colors: [.clear, .black.opacity(0.55)],
                           startPoint: .center, endPoint: .bottom)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(text: album.name, size: 13, weight: .semibold, color: .white)
                    Text(album.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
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
    private func playButton(_ album: Album) -> some View {
        let isThis = store.queueID == album.id
        let playing = isThis && store.isPlaying
        return Button {
            Haptics.soft()
            if isThis {
                store.toggle()
            } else {
                Task { await play(album) }
            }
        } label: {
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
        .accessibilityLabel(playing ? "暂停" : "播放专辑")
    }

    /// 露在卡片右边缘的那半张黑胶（画在卡片下层）
    private var peekDisc: some View {
        let spinning = currentIsPlaying
        let aid = current?.albumID ?? ""
        return VinylDisc(size: discSize, isSpinning: spinning,
                  coverURL: current?.coverURL,
                  fallbackKeys: aid.isEmpty ? [] : ["al:\(aid)"],
                  seed: current?.name ?? "album-peek",
                  hasShadow: false,
                  retainPrevious: true)
            .frame(width: discSize, height: discSize)
            .offset(x: cardSize - discSize + discPeek)
            .animation(.spring(response: 0.34, dampingFraction: 0.8), value: current?.id)
    }

    /// 卡位专辑是否「正在播放」：队列来源命中，或当前这首歌确实属于它（已缓存过歌曲）。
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
                ForEach(queue) { album in
                    let aid = album.albumID
                    VinylDisc(size: discSize, isSpinning: false,
                              coverURL: album.coverURL,
                              fallbackKeys: aid.isEmpty ? [] : ["al:\(aid)"],
                              seed: album.name,
                              hasShadow: false)
                        .frame(width: discSize, height: discSize)
                        .contentShape(Circle())
                        .onTapGesture { absorb(album) }
                }
                // 只有一张收藏专辑时补两枚空唱片占位，右侧不出现空白。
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

    /// 把一张专辑吸进卡位：被点的那张上位，原卡位排到队尾继续循环。
    private func absorb(_ album: Album) {
        guard album.id != featureID else { return }
        guard albums.contains(where: { $0.id == album.id }) else { return }
        let oldCard = current
        var next = queue.filter { $0.id != album.id }
        if let oldCard, !next.contains(where: { $0.id == oldCard.id }) {
            next.append(oldCard)
        }
        queue = next
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            featureID = album.id
        }
        scrollIndex = 0
        Haptics.soft()
        if store.queueID != album.id || store.queue.isEmpty {
            Task { await play(album) }
        }
    }

    // MARK: 播放

    @MainActor private func play(_ album: Album) async {
        if store.queueID == album.id, !store.queue.isEmpty {
            if store.isPlaying { store.pause() } else { store.play() }
            Haptics.soft()
            return
        }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var songs = songCache[album.id] ?? []
        if songs.isEmpty {
            songs = await songsProvider(album)
        }
        // 🔴 v3.3.14：按专辑列表原序开播，从第一首起播（之前 reversed 导致从最后一首开始）。
        songs = dedupForQueue(songs)
        if songs.isEmpty {
            Log.warn("发现页", "专辑「\(album.name)」没拉到歌曲，无法播放")
            return
        }
        songCache[album.id] = songs
        store.setQueueOrigin(id: album.id, title: album.name)
        store.play(songs, startAt: 0)
        Haptics.soft()
        Log.info("发现页", "专辑播放「\(album.name)」\(songs.count) 首")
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
