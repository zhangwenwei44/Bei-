import SwiftUI

/// 收藏的在线歌单（只记 ID，够用即可）。
enum CollectionState {
    private static let key = "aurora.collected.playlists"

    static func isCollected(_ id: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id)
    }

    static func set(_ collected: Bool, for id: String) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        list.removeAll { $0 == id }
        if collected { list.insert(id, at: 0) }
        UserDefaults.standard.set(list, forKey: key)
    }
}

/// 🔴 v3.1.12：歌单「收藏」按钮 —— 直接写进酷狗账号的收藏歌单，不是只记本地。
/// 搜索结果列表每行右侧、搜索歌单详情页顶栏都用它。
struct KugouPlaylistCollectButton: View {
    let listid: String
    let name: String
    var creatorUserID: Int = 0
    var globalCollectionID: String = ""
    var size: CGFloat = 36

    @State private var collected = false
    @State private var busy = false
    @State private var notice: String?
    @State private var showNotice = false

    private var cacheKey: String { "kg-special:\(listid)" }

    var body: some View {
        Button {
            Task { await toggle() }
        } label: {
            Image(systemName: collected ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(collected ? AppStyle.accent : AppStyle.secondaryText)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .task { collected = CollectionState.isCollected(cacheKey) }
        .alert("收藏歌单", isPresented: $showNotice) {
            Button("好", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }

    private func toggle() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if collected {
                try await KugouClient.shared.deletePlaylist(listid, type: 1)
            } else {
                try await KugouClient.shared.collectPlaylist(
                    listid: listid,
                    name: name,
                    creatorUserID: creatorUserID,
                    globalCollectionID: globalCollectionID)
            }
            collected.toggle()
            CollectionState.set(collected, for: cacheKey)
            Haptics.light()
            notice = collected ? "已收藏到酷狗账号的「收藏歌单」" : "已取消收藏"
        } catch {
            Log.error("酷狗", "收藏歌单失败：\(error.localizedDescription)")
            notice = error.localizedDescription
        }
        showNotice = true
    }
}

/// 通用歌曲列表页：用于「全部 XX」和本地歌单。
struct SongListView: View {
    let title: String
    let songs: [Song]
    var subtitle: String?

    @EnvironmentObject private var store: PlayerStore

    var body: some View {
        VStack(spacing: 0) {
            if songs.isEmpty {
                EmptyStateView(icon: "music.note.list", title: "这里还没有歌曲")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        // 副标题行
                        HStack {
                            Text(subtitle ?? "\(songs.count) 首")
                                .font(.system(size: 12))
                                .foregroundStyle(AppStyle.tertiaryText)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 4)

                        ForEach(songs) { song in
                            SongRow(song: song,
                                    isCurrent: store.current?.id == song.id,
                                    isPlaying: store.isPlaying,
                                    rowToken: song.id,
                                    onPlay: { play(song) })
                                .equatable()
                                .songMenu(song)
                                Divider().padding(.leading, 80).padding(.trailing, 28)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .background(AppStyle.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // 🔴 v2.9.6(修正)：二级页/弹窗的导航栏统一改成白色（主页那四个保持淡蓝渐变）
        .kugouNavigationBarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.setQueueOrigin(id: "list:\(title)", title: title)
                    store.play(songs)
                } label: {
                    Image(systemName: "play.fill")
                }
                .disabled(songs.isEmpty)
            }
        }
    }

    private func play(_ song: Song) {
        guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return }
        store.setQueueOrigin(id: "list:\(title)", title: title)
        store.play(songs, startAt: index)
        Haptics.soft()
    }
}

/// 🔴 v3.1.4：搜索页歌单专用的轻量详情页。
///
/// 之前搜索页点歌单直接推 `PlaylistDetailView`（沉浸式大容器 + 多来源兜底抓取），
/// 真机上经常整页冻住、连返回都点不动。这里换成最朴素的 ScrollView 列表：
///   · 取歌带硬超时（10 秒），超时就报错，绝不无限转圈；
///   · 不做沉浸式头图 / 排序缓存 / 批量补封面，页面结构极简，主线程没有重活。
struct SearchPlaylistDetailView: View {
    let playlist: Playlist

    @EnvironmentObject private var store: PlayerStore
    @State private var songs: [Song] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                if isLoading {
                    LoadingRow()
                        .padding(.top, 20)
                } else if let errorMessage, songs.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle",
                                   title: "歌单加载失败",
                                   message: errorMessage)
                        .frame(minHeight: 260)
                } else if songs.isEmpty {
                    EmptyStateView(icon: "music.note.list",
                                   title: "歌单里还没有歌曲",
                                   message: "换个歌单试试")
                        .frame(minHeight: 260)
                } else {
                    ForEach(songs) { song in
                        SongRow(song: song,
                                isCurrent: store.current?.id == song.id,
                                isPlaying: store.isPlaying,
                                artistFontSize: 11,
                                onPlay: { play(song) })
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                        Divider()
                            .padding(.leading, 80)
                            .padding(.trailing, 16)
                    }
                }
            }
            // 🔴 v3.3.11：详情页在导航栈内，底部迷你播放条盖在列表上，补底内边距。
            .padding(.bottom, 90)
        }
        .background(AppStyle.background)
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .kugouNavigationBarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // 🔴 v3.1.12：详情页也能收藏（写进酷狗账号）。
                KugouPlaylistCollectButton(listid: PlaylistDetailView.kugouListID(from: playlist.id),
                                           name: playlist.name,
                                           creatorUserID: playlist.kugouCreatorUserID ?? 0,
                                           globalCollectionID: playlist.kugouGlobalCollectionID ?? "")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    playAll()
                } label: {
                    Image(systemName: "play.fill")
                }
                .disabled(songs.isEmpty)
            }
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            CoverImage(url: playlist.coverURL,
                       fallbackKeys: [playlist.id],
                       seed: playlist.name,
                       size: 120, corner: 8,
                       displayWidth: 88, displayHeight: 88)
            VStack(alignment: .leading, spacing: 5) {
                Text(playlist.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(2)
                Text(playlist.creatorName.isEmpty ? "酷狗音乐" : playlist.creatorName)
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.secondaryText)
                    .lineLimit(1)
                Text(songs.isEmpty ? (isLoading ? "正在加载…" : "暂无歌曲") : "\(songs.count) 首")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func play(_ song: Song) {
        guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return }
        store.setQueueOrigin(id: playlist.id, title: playlist.name)
        store.play(songs, startAt: index)
        Haptics.soft()
    }

    private func playAll() {
        guard !songs.isEmpty else { return }
        store.setQueueOrigin(id: playlist.id, title: playlist.name)
        store.play(songs, startAt: 0)
        Haptics.light()
    }

    @MainActor private func load() async {
        guard songs.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        guard let specialID = Self.specialID(from: playlist.id) else {
            errorMessage = "这个歌单没有可用的数据源 ID，无法加载歌曲。"
            return
        }
        let fetched = await Self.fetchWithTimeout(specialID: specialID)
        guard !Task.isCancelled else { return }
        if let fetched {
            songs = fetched
            if fetched.isEmpty {
                errorMessage = "歌单接口没有返回歌曲（specialid \(specialID)），可能已失效或无版权。"
            }
        } else {
            errorMessage = "加载超时，请稍后重试。"
        }
    }

    private static func specialID(from id: String) -> String? {
        let prefix = "kg-special:"
        let raw = id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
        return Int(raw) != nil ? raw : nil
    }

    /// 取歌 + 硬超时：谁先完成用谁，超时直接返回 nil（不会把页面永远挂在转圈上）。
    private static func fetchWithTimeout(specialID: String) async -> [Song]? {
        await withTaskGroup(of: [Song]?.self) { group in
            group.addTask {
                (try? await KugouClient.shared.specialSongs(specialID: specialID, limit: 200)) ?? []
            }
            group.addTask {
                _ = try? await Task.sleep(nanoseconds: 10_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// 🔴 v3.3.8：搜索 / 收藏专辑点进来的轻量专辑详情 —— 与 SearchPlaylistDetailView 同款
/// 普通 ScrollView + 10 秒硬超时，避开沉浸式大容器（亮度探针 / UIKit 浮层 / 手势接管）
/// 在弱网或老机型上整页冻住的问题。
struct SearchAlbumDetailView: View {
    let album: Album

    @EnvironmentObject private var store: PlayerStore
    @ObservedObject private var library = LibraryStore.shared
    @State private var songs: [Song] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                if isLoading {
                    LoadingRow().padding(.top, 20)
                } else if let errorMessage, songs.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle",
                                   title: "专辑加载失败",
                                   message: errorMessage)
                        .frame(minHeight: 260)
                } else if songs.isEmpty {
                    EmptyStateView(icon: "music.note.list",
                                   title: "专辑里还没有歌曲",
                                   message: "可能这个专辑在酷狗上的信息较少")
                        .frame(minHeight: 260)
                } else {
                    ForEach(songs) { song in
                        SongRow(song: song,
                                isCurrent: store.current?.id == song.id,
                                isPlaying: store.isPlaying,
                                artistFontSize: 11,
                                onPlay: { play(song) })
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                        Divider()
                            .padding(.leading, 80)
                            .padding(.trailing, 16)
                    }
                }
            }
            // 🔴 v3.3.11：详情页在导航栈内，底部迷你播放条盖在列表上，
            //    补一块底内边距，保证最后一首歌能完整滚出来。
            .padding(.bottom, 90)
        }
        .background(AppStyle.background)
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .kugouNavigationBarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    _ = library.toggleAlbumFavorite(album)
                    Haptics.light()
                } label: {
                    Image(systemName: library.isAlbumFavorite(album) ? "heart.fill" : "heart")
                        .foregroundStyle(library.isAlbumFavorite(album) ? AppStyle.like : AppStyle.tertiaryText)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { playAll() } label: {
                    Image(systemName: "play.fill")
                }
                .disabled(songs.isEmpty)
            }
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            CoverImage(url: album.coverURL,
                       fallbackKeys: album.albumID.isEmpty ? [] : ["al:\(album.albumID)"],
                       seed: album.name, size: 120, corner: 8,
                       displayWidth: 88, displayHeight: 88)
            VStack(alignment: .leading, spacing: 5) {
                Text(album.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(2)
                Text(album.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.secondaryText)
                    .lineLimit(1)
                Text(songs.isEmpty ? (isLoading ? "正在加载…" : "暂无歌曲") : "\(songs.count) 首")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func play(_ song: Song) {
        guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return }
        store.setQueueOrigin(id: album.id, title: album.name)
        store.play(songs, startAt: index)
        Haptics.soft()
    }

    private func playAll() {
        guard !songs.isEmpty else { return }
        store.setQueueOrigin(id: album.id, title: album.name)
        store.play(songs, startAt: 0)
        Haptics.light()
    }

    @MainActor private func load() async {
        guard songs.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        let fetched = await Self.fetchWithTimeout(album: album)
        guard !Task.isCancelled else { return }
        if let fetched {
            songs = fetched
            if fetched.isEmpty { errorMessage = "专辑里没找到相关歌曲" }
        } else {
            errorMessage = "加载超时，请稍后重试。"
        }
    }

    /// 取专辑歌曲 + 硬超时：谁先完成用谁，超时直接返回 nil（不会把页面永远挂在转圈上）。
    private static func fetchWithTimeout(album: Album) async -> [Song]? {
        await withTaskGroup(of: [Song]?.self) { group in
            group.addTask { await resolveSongs(album: album) }
            group.addTask {
                _ = try? await Task.sleep(nanoseconds: 10_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func resolveSongs(album: Album) async -> [Song] {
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
}

/// 歌单详情：在线歌单加载曲目，本地歌单直接展示。
struct PlaylistDetailView: View {
    let playlist: Playlist
    var localPlaylist: LibraryStore.UserPlaylist?
    /// 页面外部已经加载好的歌曲列表 —— 传了就跳过网络请求，直接用。
    /// 场景：DiscoverView 的「新歌推荐」板块，
    ///       歌曲已经搜索好了，点"更多"push 进来时直接复用，省一次网络请求。
    var initialSongs: [Song]? = nil

    @EnvironmentObject private var store: PlayerStore
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var songs: [Song] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isCollected = false
    @State private var didLoadCollection = false
    /// 🔴 v3.1.12：收藏歌单是网络写操作 —— 防连点 + 失败要有提示（以前只有 haptic，失败完全无感）。
    @State private var collectBusy = false
    @State private var collectNotice: String?
    @State private var showCollectNotice = false

    // 多选
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    /// 🔴 2026-11-07：沉浸式头部状态（容器与 toolbar 共用，顶栏配色才能随滚动同步）。
    @StateObject private var headerState = ImmersiveHeaderState()

    // 🔴 2026-11-11：歌单排序（酷狗同款 7 种方式）。
    @State private var showSortSheet = false
    @AppStorage("aurora.playlist.sortMode") private var sortModeRaw = PlaylistSortMode.custom.rawValue
    private var sortMode: PlaylistSortMode { PlaylistSortMode(rawValue: sortModeRaw) ?? .custom }
    private var sortListKey: String {
        if let localPlaylist { return "local:\(localPlaylist.id)" }
        return "pl:\(playlist.id)"
    }

    /// 🔴 2026-11-11：所有展示 / 播放 / 多选 / 下载一律走这份排序后的数组，一处排序处处生效。
    private var displaySongs: [Song] {
        let base: [Song] = localPlaylist.map { library.songs(in: $0) } ?? songs
        return PlaylistSortMemo.shared.result(songs: base, mode: sortMode,
                                              listKey: sortListKey, originalIsNewestFirst: false)
    }

    /// 🔴 2026-11-12：A–Z 排序时的右侧字母索引 + 每组第一首歌的滚动锚点。
    private var letterIndexInfo: (letters: [String], anchors: [String: String], rowLetters: [String]) {
        PlaylistSortMemo.shared.index(songs: displaySongs, mode: sortMode, listKey: sortListKey)
    }

    /// 🔴 5 个推荐板块没有自己的封面 → 用第一首歌的封面放大当大图；
    /// 歌单/专辑有自己的封面就用自己的。
    private var heroURL: URL? {
        playlist.coverURL ?? displaySongs.first?.artworkURL
    }

    /// 🔴 v3.0.41：榜单歌曲节点无直连图 → 用首曲 hash/专辑id 反查，修顶图空白。
    private var heroFallbackKeys: [String] {
        displaySongs.first?.coverFallbackKeys ?? [playlist.id]
    }

    var body: some View {
        ImmersiveSongListContainer(
            state: headerState,
            // 🔴 歌曲异步加载完 URL 才出现 → 用身份串让大图浮层刷新一次 rootView。
            heroKey: "\(heroURL?.absoluteString ?? "-")|\(heroFallbackKeys.joined(separator: ","))|\(playlist.name)|\(displaySongs.count)",
            hero: {
                ImmersiveCoverHero(
                    url: heroURL,
                    fallbackKeys: heroFallbackKeys,
                    seed: playlist.name,
                    title: playlist.name,
                    subtitle: playlist.creatorName.isEmpty ? nil : playlist.creatorName,
                    detail: displaySongs.isEmpty ? nil : "\(displaySongs.count) 首",
                    headerHeight: headerState.headerHeight,
                    onHeroLight: { headerState.setHeroLight($0) }
                )
            },
            sticky: { actionBar },
            content: {
                // 🔴 只算一次：ForEach 里逐行再算会让大歌单的排序缓存比较被执行几百遍。
                let letterInfo = letterIndexInfo
                if isLoading, displaySongs.isEmpty {
                    LoadingRow()
                } else if let errorMessage, displaySongs.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "加载失败", message: errorMessage)
                } else if displaySongs.isEmpty {
                    EmptyStateView(icon: "music.note.list",
                                   title: "歌单里还没有歌曲",
                                   message: "重新下拉试试，或换一个榜单")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(displaySongs) { song in
                            let selected = selectedIDs.contains(song.id)
                            if PlaylistLetterIndex.isActive(sortMode),
                               let letter = letterInfo.anchors[song.id] {
                                Color.clear.frame(height: 0)
                                    .id(PlaylistLetterIndex.anchorID(letter))
                            }
                            let row = HStack(spacing: 0) {
                                if isSelecting {
                                    Button {
                                        if selected { selectedIDs.remove(song.id) } else { selectedIDs.insert(song.id) }
                                    } label: {
                                        MultiSelectCheckbox(isSelected: selected)
                                    }
                                    .buttonStyle(.plain)
                                }
                                SongRow(song: song,
                                        isCurrent: store.current?.id == song.id,
                                        isPlaying: store.isPlaying,
                                        artistFontSize: 11,
                                        // 🔴 2026-11-29：显式 rowToken 让 .equatable() 真正生效。
                                        //    之前每行都传 onPlay 却没传 token → 等式比较一律返回 false，
                                        //    播放器状态一刷新，整张大歌单所有可见行（封面/跑马灯/菜单）
                                        //    全部重建，长列表滑动掉帧。token 编码了闭包捕获的
                                        //    多选开关/选中态/排序方式，任一变化才重建该行。
                                        rowToken: "\(song.id)|\(isSelecting ? 1 : 0)|\(selected ? 1 : 0)|\(sortMode.rawValue)|\(displaySongs.count)",
                                        onPlay: {
                                            if isSelecting {
                                                if selected { selectedIDs.remove(song.id) } else { selectedIDs.insert(song.id) }
                                            } else { play(song) }
                                        })
                                    .equatable()
                                    .songMenu(song)
                                    .padding(.leading, 16)
                                    // 🔴 A–Z 字母条常显占 24pt：行尾按钮保持 32pt 让位不动；
                                    //    其余排序只有滚动时才淡入的 3pt 灰条，无需让位 → 按钮右移到 16pt。
                                    .padding(.trailing, PlaylistLetterIndex.isSlider(sortMode) ? 16 : 32)
                                    .contextMenu {
                                        if let localPlaylist {
                                            Button(role: .destructive) {
                                                library.remove(song, fromPlaylist: localPlaylist.id)
                                            } label: {
                                                Label("从歌单移除", systemImage: "minus.circle")
                                            }
                                        }
                                    }
                            }
                            // 🔴 2026-11-09：新增左滑从歌单移除（原来只有长按菜单）。
                            //    本地自建歌单 → 持久化删除；在线 / 推荐歌单 → 从当前列表移除（本次会话）。
                            SwipeToDeleteRow(
                                onDelete: {
                                    if let localPlaylist {
                                        library.remove(song, fromPlaylist: localPlaylist.id)
                                    } else {
                                        songs.removeAll { $0.id == song.id }
                                    }
                                    Haptics.light()
                                },
                                title: "移除"
                            ) {
                                row
                            }
                            // 🔴 2026-11-15：新歌推荐 / 每日推荐 / 猜你喜欢 / 经典推荐
                            //    这些「更多」列表之前完全没有下划线，与「我的音乐」
                            //    的歌单列表不一致。统一成左侧避开封面(80)、右侧
                            //    给索引/滑动条留 28pt 的短分隔线。
                            if song.id != displaySongs.last?.id {
                                Divider()
                                    .padding(.leading, 80)
                                    .padding(.trailing, 28)
                            }
                        }
                    }
                }
                // 🔴 底部留白：让最后一首歌能滚到迷你播放条上方（2026-11-08 用户反馈被遮挡）。
                Color.clear.frame(height: ImmersiveStyle.listBottomInset)
            }
        )
        .navigationBarTitleDisplayMode(.inline)
        // 🔴 系统返回按钮的 chevron 是全局蓝色，改不了逐页颜色 → 隐藏后自绘。
        .navigationBarBackButtonHidden(true)
        // 🔴 大图在顶（深色）= 白字状态栏；收起后毛玻璃浅底 = 黑字状态栏。
        .compatToolbarDynamicScheme(dark: headerState.navUsesDarkChrome)
        .kugouNavigationBarBackground(.clear, transparent: true)
        .onChange(of: isSelecting) { newValue in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                store.isAnyMultiSelecting = newValue
            }
        }
        .onDisappear { store.isAnyMultiSelecting = false }
        .safeAreaInset(edge: .bottom) {
            if isSelecting, !selectedIDs.isEmpty {
                let selected = displaySongs.filter { selectedIDs.contains($0.id) }
                HStack(spacing: 0) {
                    Button {
                        store.setQueueOrigin(id: playlist.id, title: playlist.name)
                        store.play(selected); Haptics.soft()
                        isSelecting = false; selectedIDs.removeAll()
                    } label: {
                        VStack(spacing: 4) { Image(systemName: "play.fill").font(.system(size: 18)); Text("播放").font(.system(size: 11)) }
                            .foregroundStyle(AppStyle.primaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }.buttonStyle(.plain)
                    Divider().frame(height: 24)
                    Button {
                        Task { for song in selected { if song.isRemote { _ = try? await downloads.download(song) } } }
                        Haptics.soft(); isSelecting = false; selectedIDs.removeAll()
                    } label: {
                        VStack(spacing: 4) { Image(systemName: "arrow.down.circle").font(.system(size: 18)); Text("下载").font(.system(size: 11)) }
                            .foregroundStyle(AppStyle.primaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }.buttonStyle(.plain)
                    Divider().frame(height: 24)
                    // 🔴 2026-11-08：不再提示「还没有歌单」，改成把选中歌曲加入酷狗账号歌单。
                    AddSelectedToKugouButton(songs: selected) {
                        VStack(spacing: 4) { Image(systemName: "text.badge.plus").font(.system(size: 18)); Text("加歌单").font(.system(size: 11)) }
                            .foregroundStyle(AppStyle.primaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                }
                .background(AppStyle.surface)
                .overlay(Rectangle().fill(AppStyle.stroke).frame(height: 0.5), alignment: .top)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                if isSelecting {
                    Text("已选 \(selectedIDs.count) 首")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(headerState.navContentColor)
                } else {
                    ImmersiveNavTitle(title: playlist.name,
                                      color: headerState.navContentColor,
                                      opacity: headerState.navFrostOpacity)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if isSelecting {
                    Button {
                        if selectedIDs.count == displaySongs.count { selectedIDs.removeAll() }
                        else { selectedIDs = Set(displaySongs.map(\.id)) }
                    } label: {
                        Text(selectedIDs.count == displaySongs.count ? "取消全选" : "全选")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(headerState.navContentColor)
                    }
                } else {
                    // 🔴 2026-11-08：收藏蓝胶囊移除，右上角只留三点竖；
                    // 收藏 / 下载全部 / 多选下载统一收进菜单，功能不丢。
                    Menu {
                        if localPlaylist == nil {
                            Button {
                                // 🔴 v3.1.12：以前只写本地 CollectionState，酷狗账号根本没收到 →
                                //    「收藏了但我的收藏歌单里没有」。现在真的调云歌单收藏接口。
                                Task { await toggleCollect() }
                            } label: {
                                Label(isCollected ? "取消收藏" : "收藏歌单",
                                      systemImage: isCollected ? "heart.slash" : "heart")
                           }
                            .disabled(collectBusy)
                        }
                        Button { Task { await downloadAllSongs() } } label: {
                            Label("下载全部", systemImage: "arrow.down.circle")
                        }
                        Button { isSelecting = true; selectedIDs.removeAll() } label: {
                            Label("多选下载", systemImage: "checkmark.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .rotationEffect(.degrees(90))
                            .foregroundStyle(headerState.navContentColor)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                if isSelecting {
                    Button { isSelecting = false; selectedIDs.removeAll() } label: {
                        Text("完成")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(headerState.navContentColor)
                    }
                } else {
                    ImmersiveBackButton(color: headerState.navContentColor)
                }
            }
        }
        .alert("收藏歌单", isPresented: $showCollectNotice) {
            Button("好", role: .cancel) {}
        } message: {
            Text(collectNotice ?? "")
        }
        // 🔴 2026-11-11：排序弹窗走自定义 overlay（iOS 15 链式 .sheet 只有最后一个生效）。
        .overlay(alignment: .bottom) {
            if showSortSheet {
                PlaylistSortSheet(
                    current: sortMode,
                    songs: displaySongs,
                    listKey: sortListKey,
                    onSelect: { picked in
                        sortModeRaw = picked.rawValue
                        showSortSheet = false
                        Haptics.light()
                    },
                    onClose: { showSortSheet = false }
                )
                .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeInOut(duration: 0.26), value: showSortSheet)
        // 🔴 2026-11-12：A–Z 排序时右侧字母条，点字母跳到该首字母第一首歌。
        .overlay(alignment: .bottomTrailing) {
            if PlaylistLetterIndex.isActive(sortMode), !showSortSheet, !isSelecting {
                let info = letterIndexInfo
                if !info.letters.isEmpty {
                    // 🔴 2026-11-14：A–Z 排序 = 字母索引条；其余排序 = 真滑动条。
                    //    两者都走同层 UIKit 浮层（z 序高于大图浮层）。
                    PlaylistLetterIndexOverlay(letters: info.letters,
                                               rowLetters: info.rowLetters,
                                               isSlider: PlaylistLetterIndex.isSlider(sortMode),
                                               mode: headerState.letterIndexMode) { letter in
                        headerState.scrollProxy?.scrollTo(
                            PlaylistLetterIndex.anchorID(letter),
                            anchor: PlaylistLetterIndex.scrollAnchor)
                    }
                }
            }
        }
        .task {
            if !didLoadCollection {
                didLoadCollection = true
                isCollected = CollectionState.isCollected(playlist.id)
            }
            await load()
        }
    }

    /// 🔴 v3.1.12：真的把歌单收藏进酷狗账号（而非只改本地状态）。
    ///    成功会等「我的私藏歌单」「曲库-收藏歌单」收到通知后自动刷新，用户立刻能看到。
    private func toggleCollect() async {
        guard !collectBusy else { return }
        collectBusy = true
        defer { collectBusy = false }
        let listid = Self.kugouListID(from: playlist.id)
        do {
            if isCollected {
                try await KugouClient.shared.deletePlaylist(listid, type: 1)
            } else {
                try await KugouClient.shared.collectPlaylist(
                    listid: listid,
                    name: playlist.name,
                    creatorUserID: playlist.kugouCreatorUserID ?? 0,
                    globalCollectionID: playlist.kugouGlobalCollectionID ?? "")
            }
            isCollected.toggle()
            CollectionState.set(isCollected, for: playlist.id)
            Haptics.light()
            collectNotice = isCollected ? "已收藏到酷狗账号，可在「我的私藏歌单 / 曲库-收藏歌单」看到" : "已取消收藏"
        } catch {
            Log.error("酷狗", "收藏歌单失败：\(error.localizedDescription)")
            collectNotice = error.localizedDescription
        }
        showCollectNotice = true
    }

    /// 各种来源的歌单 id → 酷狗云歌单 listid。
    static func kugouListID(from raw: String) -> String {
        for prefix in ["kg-special:", "kugou-list:"] where raw.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count))
        }
        return raw
    }

    /// 🔴 吸顶行：蓝色圆钮 ▶ + 播放全部 + 曲目数 + 新建歌单 + 排序 + 多选。
    ///    「下载全部」收在顶栏三点竖菜单里。2026-11-12 新建歌单按钮放在排序按钮前面。
    private var actionBar: some View {
        HStack(spacing: 12) {
            ImmersivePlayAllButton(count: displaySongs.count) {
                store.setQueueOrigin(id: playlist.id, title: playlist.name)
                store.play(displaySongs)
                Haptics.light()
            }

            Spacer(minLength: 0)

            PlaylistCreateButton(color: AppIconSpec.actionTint)

            Button {
                showSortSheet = true
            } label: {
                ImmersiveSortIcon(color: AppIconSpec.actionTint)
                    .frame(width: AppIconSpec.actionHit, height: AppIconSpec.actionHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                isSelecting = true
                selectedIDs.removeAll()
            } label: {
                ImmersiveMultiSelectIcon(color: AppIconSpec.actionTint)
                    .frame(width: AppIconSpec.actionHit, height: AppIconSpec.actionHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private func play(_ song: Song) {
        guard let index = displaySongs.firstIndex(where: { $0.id == song.id }) else { return }
        store.setQueueOrigin(id: playlist.id, title: playlist.name)
        store.play(displaySongs, startAt: index)
        Haptics.soft()
    }

    /// 一键下载歌单全部歌曲（队列走 DownloadManager）
    private func downloadAllSongs() async {
        let remote = displaySongs.filter { $0.isRemote }
        Log.info("下载", "歌单下载全部：\(remote.count) 首")
        for s in remote {
            _ = try? await downloads.download(s)
        }
        Haptics.soft()
    }

    /// 🔴 2026-11-24(六)：await 后续跑在后台，写 @State 会触发后台 AutoLayout 崩溃 → @MainActor。
    @MainActor private func load() async {
        if localPlaylist != nil { return }
        if let initialSongs, !initialSongs.isEmpty {
            songs = initialSongs
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            if let rankID = playlist.kugouRankID {
                // 🔴 v3.0.40：拉酷狗榜单真实歌曲数量（不再截 50 首）。
                songs = try await KugouClient.shared.rankSongs(rankID: rankID, limit: 1000)
                if songs.isEmpty { errorMessage = "榜单接口返回了 0 首歌，可能是 rankid \(rankID) 已失效。" }
            } else if playlist.id.hasPrefix("kg-special:") {
                // 普通歌单：specialid
                let specialID = String(playlist.id.dropFirst("kg-special:".count))
                songs = try await KugouClient.shared.specialSongs(specialID: specialID)
                if songs.isEmpty { errorMessage = "歌单接口返回了 0 首歌，specialid \(specialID) 可能已失效。" }
            } else {
                errorMessage = "这个歌单没有可用的数据源 ID，无法加载歌曲。"
                return
            }
        } catch {
            // 之前这里直接吞成空数组，歌单空白查不到原因
            errorMessage = error.localizedDescription
        }
        // 没封面时用第一首歌的专辑图顶上
        CoverResolver.shared.bind(from: songs, to: [playlist.id])
        // 榜单接口的曲目不带图，只有专辑 id。这里不等用户滚到哪儿补到哪儿，
        // 直接并发把整页封面拉齐，边拉边刷列表（最多 6 路并发，别把接口打疼）。
        await enrichCovers()
    }

    /// 按专辑 id 补齐没封面的歌。补到一个刷一个。
    private func enrichCovers() async {
        let candidates = songs.enumerated()
            .filter { $0.element.artworkURL == nil && !$0.element.kugouAlbumID.isEmpty }
            .map { ($0.offset, $0.element.kugouAlbumID) }
        guard !candidates.isEmpty else { return }

        var queue = candidates.makeIterator()
        await withTaskGroup(of: (Int, URL?).self) { group in
            var inFlight = 0
            func refill() {
                while inFlight < 6, let next = queue.next() {
                    group.addTask {
                        let url = await KugouClient.shared.albumCover(albumID: next.1)
                        return (next.0, url)
                    }
                    inFlight += 1
                }
            }
            refill()
            for await (offset, url) in group {
                inFlight -= 1
                if let url, offset < songs.count, songs[offset].artworkURL == nil {
                    songs[offset].artworkURL = url
                }
                refill()
            }
        }
    }
}

// MARK: - 专辑详情

struct AlbumDetailView: View {
    let album: Album

    @EnvironmentObject private var store: PlayerStore
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var songs: [Song] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    // 🔴 2026-11-08：与歌单详情页一致，多选入口移到吸顶行右侧。
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    /// 🔴 2026-11-07：与歌单详情共用沉浸式头部状态。
    @StateObject private var headerState = ImmersiveHeaderState()

    // 🔴 2026-11-11：歌单排序（酷狗同款 7 种方式）。
    @State private var showSortSheet = false
    @AppStorage("aurora.playlist.sortMode") private var sortModeRaw = PlaylistSortMode.custom.rawValue
    private var sortMode: PlaylistSortMode { PlaylistSortMode(rawValue: sortModeRaw) ?? .custom }
    private var sortListKey: String { "al:\(album.albumID.isEmpty ? album.name : album.albumID)" }
    private var displaySongs: [Song] {
        PlaylistSortMemo.shared.result(songs: songs, mode: sortMode,
                                       listKey: sortListKey, originalIsNewestFirst: false)
    }

    /// 🔴 2026-11-12：A–Z 排序时的右侧字母索引 + 每组第一首歌的滚动锚点。
    private var letterIndexInfo: (letters: [String], anchors: [String: String], rowLetters: [String]) {
        PlaylistSortMemo.shared.index(songs: displaySongs, mode: sortMode, listKey: sortListKey)
    }

    private var isFavorited: Bool { library.isAlbumFavorite(album) }

    private var heroURL: URL? { album.coverURL ?? songs.first?.artworkURL }

    var body: some View {
        ImmersiveSongListContainer(
            state: headerState,
            heroKey: "\(heroURL?.absoluteString ?? "-")|\(album.name)|\(songs.count)",
            hero: {
                ImmersiveCoverHero(
                    url: heroURL,
                    fallbackKeys: album.albumID.isEmpty ? [] : ["al:\(album.albumID)"],
                    seed: album.name,
                    title: album.name,
                    subtitle: album.artist,
                    detail: songs.isEmpty ? nil : "\(songs.count) 首",
                    headerHeight: headerState.headerHeight,
                    onHeroLight: { headerState.setHeroLight($0) }
                )
            },
            sticky: { actionBar },
            content: {
                // 🔴 只算一次：ForEach 里逐行再算会让排序缓存比较被执行几百遍。
                let letterInfo = letterIndexInfo
                if isLoading, displaySongs.isEmpty {
                    LoadingRow()
                } else if let errorMessage, displaySongs.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "加载失败", message: errorMessage)
                } else if displaySongs.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: "专辑里没找到歌曲", message: "可能这个专辑在酷狗上的信息较少")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(displaySongs) { song in
                            let selected = selectedIDs.contains(song.id)
                            if PlaylistLetterIndex.isActive(sortMode),
                               let letter = letterInfo.anchors[song.id] {
                                Color.clear.frame(height: 0)
                                    .id(PlaylistLetterIndex.anchorID(letter))
                            }
                            HStack(spacing: 0) {
                                if isSelecting {
                                    Button {
                                        if selected { selectedIDs.remove(song.id) } else { selectedIDs.insert(song.id) }
                                    } label: {
                                        MultiSelectCheckbox(isSelected: selected)
                                    }
                                    .buttonStyle(.plain)
                                }
                                SongRow(song: song,
                                        isCurrent: store.current?.id == song.id,
                                        isPlaying: store.isPlaying,
                                        rowToken: "\(song.id)|\(isSelecting ? 1 : 0)|\(selected ? 1 : 0)|\(sortMode.rawValue)|\(displaySongs.count)",
                                        onPlay: {
                                            if isSelecting {
                                                if selected { selectedIDs.remove(song.id) } else { selectedIDs.insert(song.id) }
                                            } else { play(song) }
                                        })
                                    .equatable()
                                    .songMenu(song)
                                    .padding(.leading, 16)
                                    // 🔴 A–Z 字母条常显占 24pt：行尾按钮保持 32pt 让位不动；
                                    //    其余排序只有滚动时才淡入的 3pt 灰条，无需让位 → 按钮右移到 16pt。
                                    .padding(.trailing, PlaylistLetterIndex.isSlider(sortMode) ? 16 : 32)
                            }
                            if song.id != displaySongs.last?.id {
                                Divider()
                                    .padding(.leading, 80)
                                    .padding(.trailing, 28)
                            }
                        }
                    }
                }
                // 🔴 底部留白：让最后一首歌能滚到迷你播放条上方（2026-11-08 用户反馈被遮挡）。
                Color.clear.frame(height: ImmersiveStyle.listBottomInset)
            }
        )
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .compatToolbarDynamicScheme(dark: headerState.navUsesDarkChrome)
        .kugouNavigationBarBackground(.clear, transparent: true)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if isSelecting {
                    Text("已选 \(selectedIDs.count) 首")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(headerState.navContentColor)
                } else {
                    ImmersiveNavTitle(title: album.name,
                                      color: headerState.navContentColor,
                                      opacity: headerState.navFrostOpacity)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if isSelecting {
                    Button {
                        if selectedIDs.count == displaySongs.count { selectedIDs.removeAll() }
                        else { selectedIDs = Set(displaySongs.map(\.id)) }
                    } label: {
                        Text(selectedIDs.count == displaySongs.count ? "取消全选" : "全选")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(headerState.navContentColor)
                    }
                } else {
                    // 🔴 2026-11-08：收藏蓝胶囊移除，右上角只留三点竖。
                    Menu {
                        Button {
                            _ = library.toggleAlbumFavorite(album)
                            Haptics.light()
                        } label: {
                            Label(isFavorited ? "取消收藏" : "收藏专辑",
                                  systemImage: isFavorited ? "heart.slash" : "heart")
                        }
                        Button { Task { await downloadAllAlbumSongs() } } label: {
                            Label("下载全部", systemImage: "arrow.down.circle")
                        }
                        Button { isSelecting = true; selectedIDs.removeAll() } label: {
                            Label("多选下载", systemImage: "checkmark.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .rotationEffect(.degrees(90))
                            .foregroundStyle(headerState.navContentColor)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                if isSelecting {
                    Button { isSelecting = false; selectedIDs.removeAll() } label: {
                        Text("完成")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(headerState.navContentColor)
                    }
                } else {
                    ImmersiveBackButton(color: headerState.navContentColor)
                }
            }
        }
        .onChange(of: isSelecting) { newValue in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                store.isAnyMultiSelecting = newValue
            }
        }
        .onDisappear { store.isAnyMultiSelecting = false }
        .safeAreaInset(edge: .bottom) {
            if isSelecting, !selectedIDs.isEmpty {
                let selected = displaySongs.filter { selectedIDs.contains($0.id) }
                HStack(spacing: 0) {
                    Button {
                        store.setQueueOrigin(id: album.id, title: album.name)
                        store.play(selected); Haptics.soft()
                        isSelecting = false; selectedIDs.removeAll()
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(AppStyle.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }.buttonStyle(.plain)
                    Divider().frame(height: 24)
                    Button {
                        Task { for song in selected { if song.isRemote { _ = try? await downloads.download(song) } } }
                        Haptics.soft(); isSelecting = false; selectedIDs.removeAll()
                    } label: {
                        Label("下载", systemImage: "arrow.down.circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(AppStyle.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }.buttonStyle(.plain)
                }
                .background(AppStyle.surface)
                .overlay(Rectangle().fill(AppStyle.stroke).frame(height: 0.5), alignment: .top)
            }
        }
        // 🔴 2026-11-11：排序弹窗走自定义 overlay（iOS 15 链式 .sheet 只有最后一个生效）。
        .overlay(alignment: .bottom) {
            if showSortSheet {
                PlaylistSortSheet(
                    current: sortMode,
                    songs: displaySongs,
                    listKey: sortListKey,
                    onSelect: { picked in
                        sortModeRaw = picked.rawValue
                        showSortSheet = false
                        Haptics.light()
                    },
                    onClose: { showSortSheet = false }
                )
                .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeInOut(duration: 0.26), value: showSortSheet)
        // 🔴 2026-11-12：A–Z 排序时右侧字母条，点字母跳到该首字母第一首歌。
        .overlay(alignment: .bottomTrailing) {
            if PlaylistLetterIndex.isActive(sortMode), !showSortSheet, !isSelecting {
                let info = letterIndexInfo
                if !info.letters.isEmpty {
                    // 🔴 2026-11-14：A–Z 排序 = 字母索引条；其余排序 = 真滑动条。
                    //    两者都走同层 UIKit 浮层（z 序高于大图浮层）。
                    PlaylistLetterIndexOverlay(letters: info.letters,
                                               rowLetters: info.rowLetters,
                                               isSlider: PlaylistLetterIndex.isSlider(sortMode),
                                               mode: headerState.letterIndexMode) { letter in
                        headerState.scrollProxy?.scrollTo(
                            PlaylistLetterIndex.anchorID(letter),
                            anchor: PlaylistLetterIndex.scrollAnchor)
                    }
                }
            }
        }
        .task { await load() }
    }

    /// 🔴 吸顶行：蓝色圆钮 + 播放全部 + 数量 + 新建歌单 + 排序 + 多选。
    ///    「下载全部」移到顶栏三点竖菜单。2026-11-12 新建歌单按钮放在排序按钮前面。
    private var actionBar: some View {
        HStack(spacing: 12) {
            ImmersivePlayAllButton(count: displaySongs.count) {
                store.setQueueOrigin(id: album.id, title: album.name)
                store.play(displaySongs)
                Haptics.light()
            }

            Spacer(minLength: 0)

            PlaylistCreateButton(color: AppIconSpec.actionTint)

            Button {
                showSortSheet = true
            } label: {
                ImmersiveSortIcon(color: AppIconSpec.actionTint)
                    .frame(width: AppIconSpec.actionHit, height: AppIconSpec.actionHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                isSelecting = true
                selectedIDs.removeAll()
            } label: {
                ImmersiveMultiSelectIcon(color: AppIconSpec.actionTint)
                    .frame(width: AppIconSpec.actionHit, height: AppIconSpec.actionHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private func play(_ song: Song) {
        guard let index = displaySongs.firstIndex(where: { $0.id == song.id }) else { return }
        store.setQueueOrigin(id: album.id, title: album.name)
        store.play(displaySongs, startAt: index)
        Haptics.soft()
    }

    private func downloadAllAlbumSongs() async {
        let remote = displaySongs.filter { $0.isRemote }
        Log.info("下载", "专辑下载全部：\(remote.count) 首")
        for s in remote { _ = try? await downloads.download(s) }
        Haptics.soft()
    }

    /// 🔴 2026-11-24(六)：await 后续跑在后台，写 @State 会触发后台 AutoLayout 崩溃 → @MainActor。
    @MainActor private func load() async {
        isLoading = true
        defer { isLoading = false }
        // 用 "{artist} {album}" 组合关键词搜索，从结果里过滤出专辑名精确匹配的歌曲
        // artist 里可能带 "、" 分隔多个歌手，取第一个
        let leadArtist = album.artist.components(separatedBy: CharacterSet(charactersIn: "、/,")).first?.trimmingCharacters(in: .whitespaces) ?? album.artist
        let keyword = "\(leadArtist) \(album.name)"
        async let p1 = try? KugouClient.shared.searchSongs(keyword: keyword, page: 1)
        async let p2 = try? KugouClient.shared.searchSongs(keyword: keyword, page: 2)
        var found: [Song] = []
        found.append(contentsOf: await p1 ?? [])
        found.append(contentsOf: await p2 ?? [])
        var seen = Set<String>()
        found = found.filter { seen.insert($0.id).inserted }
        // 优先用 album_id 精确匹配（如果有），否则用专辑名模糊匹配
        let filtered: [Song]
        if !album.albumID.isEmpty {
            filtered = found.filter { $0.kugouAlbumID == album.albumID }
        } else {
            filtered = found.filter {
                let songAlbum = $0.album.trimmingCharacters(in: .whitespaces)
                return !songAlbum.isEmpty && songAlbum.localizedCaseInsensitiveContains(album.name)
            }
        }
        songs = filtered.isEmpty ? found : filtered
        if songs.isEmpty { errorMessage = "没找到专辑相关的歌曲" }
    }
}
