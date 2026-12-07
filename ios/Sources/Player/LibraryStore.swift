import Combine
import Foundation

enum DownloadState: Equatable {
    case waiting
    case downloading
    case done
    case failed(String)

    var isActive: Bool { self == .waiting || self == .downloading }
}

/// 曲库（收藏 / 下载 / 本地 / 歌单 / 历史）的持久化存储。
///
/// 多用户隔离：所有 UserDefaults key 按当前 userId 加前缀
/// `aurora.user.<userId>.`。未登录（userId=nil）时用无前缀的 key，
/// 这样老用户升级后数据不会丢（默认就是游客模式）。
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var favorites: [Song] = [] {
        didSet { reindexFavorites() }
    }
    /// 🔴 2026-11-15：收藏判定改成 O(1)。默认收藏歌单 569 首全部并入本地后，
    ///    每行 SongRow 再做 `favorites.contains { }` 就是 569×569 次线性扫描（上滑掉帧）。
    private var favoriteIDs: Set<String> = []
    /// 🔴 v3.2.2：`歌名|歌手` 也是 O(1)。大歌单每次后台补齐都要过滤几百首，
    ///    旧 `favorites.contains { 歌名+歌手 }` 又是 O(n×m)，500 首的歌单一次几十万次比较。
    private var favoriteByID: [String: Song] = [:]
    private var favoriteByPair: [String: Song] = [:]
    /// 🔴 2026-11-15：用户主动取消收藏的歌。云端「默认收藏」里可能仍有它们，
    ///    每次同步时不能又加回来，否则红心「取消不掉」。按账号持久化，集合很小。
    private var excludedFavoriteIDs: Set<String> = []
    @Published private(set) var downloads: [Song] = []
    @Published private(set) var localSongs: [Song] = []
    @Published private(set) var playlists: [UserPlaylist] = []
    @Published private(set) var history: [Song] = []
    @Published private(set) var albumFavorites: [Album] = []
    @Published private(set) var artistFavorites: [Artist] = []

    private let defaults = UserDefaults.standard
    /// 「歌曲 ID → 歌曲」索引，歌单靠它还原曲目。
    private var songCache: [String: Song] = [:]

    /// 当前用户的 key 前缀。nil = 游客（无前缀，兼容老数据）。
    private(set) var userId: String?

    struct UserPlaylist: Identifiable, Codable, Hashable {
        var id = UUID().uuidString
        var name: String
        var songIDs: [String] = []
        var createdAt: Date = Date()

        var count: Int { songIDs.count }
    }

    private init() {
        reload()
    }

    // MARK: - 多用户切换

    /// 切换到指定用户的命名空间。传 nil = 切回游客（无前缀 key）。
    ///
    /// 迁移逻辑：切换到已存在的账号时，如果该账号的数据（favorites）为空，
    /// 就把游客模式下的无前缀 key 数据复制过去（幂等，已迁移过的不会重复）。
    /// 避免用户「升级 App → 注册账号 → 发现之前收藏全没了」的情况。
    func switchUser(userId: String?) {
        let targetId = userId?.lowercased()
        // 只在切到非 nil 用户时做迁移（游客模式就是无前缀 key，不需要迁移）
        if let targetId {
            migrateGuestDataIfNeeded(to: targetId)
        }
        self.userId = targetId
        reload()
        objectWillChange.send()
    }

    /// 幂等迁移：只有当目标用户的关键数据为空时，才把游客的无前缀 key 复制过去。
    /// 迁移完成后写一个标记，避免下次登录同一用户又覆盖已有数据。
    private func migrateGuestDataIfNeeded(to targetId: String) {
        let prefix = auroraUserKeyPrefix(for: targetId)
        let doneKey = prefix + "aurora.user.migration_done"
        let favoritesKey = key("favorites")
        let guestFavoritesKey = "aurora.library.favorites"

        // 已经迁移过了就跳过
        if defaults.bool(forKey: doneKey) { return }
        // 目标已经有数据了（比如这个账号之前就登录过），不要用游客数据覆盖
        if defaults.data(forKey: favoritesKey) != nil {
            defaults.set(true, forKey: doneKey)
            return
        }
        // 游客也没数据 —— 没东西可迁
        if defaults.data(forKey: guestFavoritesKey) == nil { return }

        // 迁移所有游客数据 key 到目标用户前缀下
        let guestKeys = ["aurora.library.favorites", "aurora.library.downloads",
                         "aurora.library.local", "aurora.library.playlists",
                         "aurora.library.history", "aurora.library.songTable",
                         "aurora.library.albumFavorites", "aurora.library.artistFavorites"]
        for guestKey in guestKeys {
            if let data = defaults.data(forKey: guestKey) {
                defaults.set(data, forKey: prefix + guestKey)
            }
        }
        defaults.set(true, forKey: doneKey)
        Log.info("账号", "游客数据已迁移到 \(prefix)（登录已存在账号触发）")
    }

    private func reload() {
        favorites = Self.load([Song].self, key: key("favorites")) ?? []
        excludedFavoriteIDs = Set(Self.load([String].self, key: key("favExcluded")) ?? [])
        downloads = Self.load([Song].self, key: key("downloads")) ?? []
        localSongs = Self.load([Song].self, key: key("local")) ?? []
        history = Self.load([Song].self, key: key("history")) ?? []
        playlists = Self.load([UserPlaylist].self, key: key("playlists")) ?? []
        albumFavorites = Self.load([Album].self, key: key("albumFavorites")) ?? []
        // 🔴 v3.3.16：主记录解码为空时，回退到冗余备份，避免一次坏数据导致收藏专辑整块丢失。
        if albumFavorites.isEmpty,
           let backup = Self.load([Album].self, key: key("albumFavorites") + ".backup"),
           !backup.isEmpty {
            albumFavorites = backup
            persistAlbumFavorites()
        }
        artistFavorites = Self.load([Artist].self, key: key("artistFavorites")) ?? []
        songCache = Self.load([String: Song].self, key: key("songTable")) ?? [:]
        indexAll()
    }

    /// 构造完整的 UserDefaults key：`aurora.user.<userId>.library.<suffix>` 或 `aurora.library.<suffix>`（游客）。
    private func key(_ suffix: String) -> String {
        let prefix = auroraUserKeyPrefix(for: userId)
        return prefix + "aurora.library." + suffix
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        // 之前 try? 静默丢弃：歌曲表写失败时，歌单里存的 ID 就永远还原不回歌曲，
        // 表现为「列表写着 N 首、详情页空的」。
        do {
            let data = try JSONEncoder().encode(value)
            defaults.set(data, forKey: key)
        } catch {
            Log.error("曲库", "写 \(key) 失败：\(error.localizedDescription)")
        }
    }

    /// 收藏专辑同时写主记录与冗余备份，主记录损坏时启动可从备份恢复。
    private func persistAlbumFavorites() {
        persist(albumFavorites, key: key("albumFavorites"))
        persist(albumFavorites, key: key("albumFavorites") + ".backup")
    }

    /// 收藏 / 下载 / 本地 / 听过的歌都登记进歌曲表，保证歌单能还原曲目。
    private func indexAll() {
        remember(favorites + downloads + localSongs + history)
    }

    // MARK: 歌曲权威档案

    /// 🔴 2026-11-25(一) 根因：酷狗云歌单的「裸解析」/ 后台补齐偶尔只给得出歌手名
    ///    （甚至空串），把这样的 Song 直接存进 favorites 后，列表行就只剩「贺一航」
    ///    这种歌手名、没有歌名 —— 用户反馈「取消收藏再收藏就不显示歌名，重进歌单才恢复」。
    ///    根因链路：列表行红心 → `toggleFavorite(脏Song)` → 脏实例写进收藏表 +
    ///    didAdd 通知把脏实例插到首行 + pin 住 → 后台快照被 pin 覆盖，重进页面才从
    ///    云端重新解析出干净歌名。
    ///    正解：所有进入收藏表 / 通知 / 档案的数据先过 `canonicalSong`，档案只留干净实例，
    ///    渲染层再做一个 O(1) 兜底。
    private func isDirtyTitle(_ song: Song) -> Bool {
        let t = song.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || a.isEmpty { return true }
        // 歌手名被当成歌名（含互相包含的变体，例如「贺一航」/「贺一航 - 请先说你好」）
        if t == a || a.contains(t) || t.contains(a) { return true }
        return false
    }

    /// 标题「可信度」打分：有歌名 > 歌名不像歌手名 > 有歌手名。
    private func titleScore(_ s: Song) -> Int {
        let t = s.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = s.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        var score = 0
        if !t.isEmpty { score += 2 }
        let looksLikeArtistName = !a.isEmpty && (t == a || a.contains(t) || t.contains(a))
        if !t.isEmpty && !looksLikeArtistName { score += 2 }
        if !a.isEmpty { score += 1 }
        return score
    }

    /// 同 id 的两个实例谁更权威：可信度高的 > 低的；都干净时保留附带信息更全的那个。
    private func isBetter(_ candidate: Song, than old: Song) -> Bool {
        let cDirty = isDirtyTitle(candidate)
        let oDirty = isDirtyTitle(old)
        if cDirty != oDirty { return !cDirty }
        if cDirty { return titleScore(candidate) > titleScore(old) }
        let score: (Song) -> Int = { s in
            (s.album.isEmpty ? 0 : 1) + (s.artworkURL == nil ? 0 : 1)
            + (s.duration > 0 ? 1 : 0) + (s.kugouAlbumID.isEmpty ? 0 : 1)
        }
        return score(candidate) > score(old)
    }

    /// 把脏 Song 补成已知的完整实例。只在「脏」时扫内存池，供点击收藏 / 通知这类
    /// 低频路径使用，绝不进列表每行的渲染热路径（那会变成 O(行数×收藏数)）。
    func canonicalSong(for song: Song) -> Song {
        guard isDirtyTitle(song) else { return song }
        if let cached = songCache[song.id], !isDirtyTitle(cached) { return cached }
        for pool in [favorites, history, downloads, localSongs] {
            if let hit = pool.first(where: { $0.id == song.id && !isDirtyTitle($0) }) {
                return hit
            }
        }
        return song
    }

    /// 列表行渲染用的 O(1) 兜底：只按 id 查档案字典，绝不线性扫描。
    /// 干净行直接返回自己的歌名（只有两次 trim，零额外开销）。
    func displayTitle(for song: Song) -> String {
        guard isDirtyTitle(song),
              let cached = songCache[song.id],
              !isDirtyTitle(cached) else { return song.cleanTitle }
        return cached.cleanTitle
    }

    // MARK: 收藏

    /// 重建收藏的 O(1) 索引（收藏数组每次变化才跑一次，几百首代价可忽略）。
    private func reindexFavorites() {
        var byID: [String: Song] = [:]
        var byPair: [String: Song] = [:]
        byID.reserveCapacity(favorites.count)
        byPair.reserveCapacity(favorites.count)
        for f in favorites {
            if byID[f.id] == nil { byID[f.id] = f }
            let title = f.cleanTitle
            if !title.isEmpty { byPair["\(title)|\(f.artist)"] = f }
        }
        favoriteIDs = Set(byID.keys)
        favoriteByID = byID
        favoriteByPair = byPair
    }

    /// 只读快照：歌单页批量过滤时用它做 O(1) 校准，不要在此之上修改。
    var favoriteIndex: (byID: [String: Song], byPair: [String: Song]) {
        (favoriteByID, favoriteByPair)
    }

    func isFavorite(_ song: Song) -> Bool {
        // didSet 未覆盖到的老路径（例如直接改持久化后 reload 前）兜底重建一次。
        if favoriteIDs.isEmpty, !favorites.isEmpty {
            favoriteIDs = Set(favorites.map(\.id))
        }
        return favoriteIDs.contains(song.id)
    }

    /// 🔴 2026-11-23(一)根因修复：用户主动取消过收藏的歌 id。
    ///    歌单详情页重新加载 / 后台补齐时用它过滤，避免已取消的歌从云端数据里「刷出来」。
    ///
    ///    🔴 之前只按精确 id 判定，导致反复出现的「取消后再收藏、默认收藏列表不显示」：
    ///    同一首歌在【播放页/搜索页】收藏时的 Song 实例 id 与【默认收藏歌单】里的实例 id
    ///    可能不同（一个带 hash、一个不带，或 title 带 .mp3 等变体）。取消收藏时排除的是
    ///    歌单实例 id，重新收藏时 toggleFavorite 只 `excludedFavoriteIDs.remove(song.id)`
    ///    移除播放页实例 id → 歌单里的旧 id 残留在集合里 → withoutExcludedFavorites /
    ///    didAdd 接收器的 filter 把刚收藏的这一行当成「用户取消过」过滤掉，界面不显示。
    ///
    ///    正解：排除集合是【本地收藏表】的补集 —— 只要这首歌现在在 favorites 里，
    ///    就绝不能被当成「已取消」。按 id 或「歌名+歌手」双判据命中 favorites 即返回 false。
    ///    这样无论实例 id 怎么变，重新收藏后所有页面立刻一致显示，无需重进。
    func isExcludedFavorite(_ song: Song) -> Bool {
        if favoriteIDs.isEmpty, !favorites.isEmpty { reindexFavorites() }
        // 优先：当前仍在收藏表里 → 一定不是「已取消」（同名不同 id 变体也算）。
        if favoriteIDs.contains(song.id) { return false }
        if !song.cleanTitle.isEmpty,
           favoriteByPair["\(song.cleanTitle)|\(song.artist)"] != nil { return false }
        return excludedFavoriteIDs.contains(song.id)
    }

    /// 🔴 2026-11-23(三)：按 id 或「歌名+歌手」在收藏表里找【完整实例】。
    ///    收藏时存进 favorites 的 Song 带权威 title/artist；云端歌单裸解析的 title 常为空/错，
    ///    歌单页用它顶掉裸数据，保证「取消再收藏后歌名正常」不依赖详情页接收器是否活着。
    func fullFavoriteMatch(for song: Song) -> Song? {
        if let exact = favoriteByID[song.id] { return exact }
        guard !song.cleanTitle.isEmpty else { return nil }
        return favoriteByPair["\(song.cleanTitle)|\(song.artist)"]
    }

    /// 把这首歌所有「已知 id 变体」记进排除集合：当前 id + songCache 里歌名/歌手相同的其它 id。
    /// 🔴 同一首歌在播放页 / 搜索页 / 歌单页的实例 id 可能不同，取消收藏必须把这些变体一起挡住，
    ///    否则云端歌单用另一个 id 刷出来时，`isExcludedFavorite` 判不出来又会显示（红心取消不掉）。
    private func excludeVariants(of song: Song) {
        var ids = Set<String>([song.id])
        for cached in songCache.values where !song.cleanTitle.isEmpty &&
            cached.cleanTitle == song.cleanTitle && cached.artist == song.artist {
            ids.insert(cached.id)
        }
        excludedFavoriteIDs.formUnion(ids)
        persist(Array(excludedFavoriteIDs), key: key("favExcluded"))
    }

    /// 重新收藏时把这首歌所有已知 id 变体从排除集合清掉，兼容不同页面实例 id 不一致。
    private func unexcludeVariants(of song: Song) {
        var ids = Set<String>([song.id])
        for cached in songCache.values where !song.cleanTitle.isEmpty &&
            cached.cleanTitle == song.cleanTitle && cached.artist == song.artist {
            ids.insert(cached.id)
        }
        excludedFavoriteIDs.subtract(ids)
    }

    /// 🔴 2026-11-15：酷狗云歌单「默认收藏」与本地收藏状态同步。
    ///
    ///    之前云端默认收藏（截图里 569 首）与本地 `favorites` 是两套互不相干的数据，
    ///    进歌单页看每行红心都是灰色空心 —— 明明已经是收藏的歌却显示未收藏。
    ///    这里把歌单里的歌**一次性**并入本地收藏（去重、只增不减），于是歌单页、
    ///    播放队列、搜索结果里同一首歌的红心都会跟着变成红色实心，点击取消也能立刻变灰。
    ///    ⚠️ 必须做成**幂等增量**合并：详情页先显示缓存（可能只有几十首），
    ///    随后网络拿到完整 569 首，两次都要能补进来；若第一次就写「已同步」标记，
    ///    后面那批歌的红心就永远是灰的。用户主动取消过的歌由 excludedFavoriteIDs 挡住。
    func mergeFavorites(_ songs: [Song]) {
        var ids = favoriteIDs
        if ids.isEmpty { ids = Set(favorites.map(\.id)) }
        var added: [Song] = []
        for song in songs where !excludedFavoriteIDs.contains(song.id) {
            if ids.insert(song.id).inserted { added.append(song) }
        }
        guard !added.isEmpty else { return }
        favorites = added + favorites
        persist(favorites, key: key("favorites"))
        remember(added)
    }

    @discardableResult
    func toggleFavorite(_ song: Song) -> Bool {
        // 🔴 2026-11-25：先把云端裸解析的脏实例补成档案里的完整实例。
        //    取消/再收藏时若把「只有歌手名」的 Song 写回收藏表并置顶，列表就永远
        //    显示不出歌名，必须重进歌单重新拉数据（用户连续三轮反馈的老问题）。
        let canonical = canonicalSong(for: song)
        if let index = favorites.firstIndex(where: { $0.id == song.id }) {
            // 取消收藏：本地移除 + 从酷狗「默认收藏」歌单移除（fire-and-forget）
            favorites.remove(at: index)
            persist(favorites, key: key("favorites"))
            KugouFavoriteSync.shared.songUnfavorited(canonical)
            // 🔴 2026-11-23(一)：通知带整个 Song（不再只带 id）—— 歌单页按
            //    「id / 歌名+歌手」双判据移除，兼容实例 id 不一致的变体。
            //    同时把该歌所有已知 id 变体都记进排除集合，杜绝重进后从云端刷出来。
            excludeVariants(of: canonical)
            NotificationCenter.default.post(name: .auroraFavoriteDidRemove, object: canonical)
            // 🔴 2026-11-22(五)：通知播放页/迷你条刷新当前歌红心（去掉残留红心）。
            NotificationCenter.default.post(name: .auroraFavoriteDidChange, object: song.id)
            return false
        }
        // 🔴 2026-11-22：未登录不允许点亮收藏，直接拉起扫码登录（全局监听在 RootView）。
        //    避免「没登录也能收藏」—— 收藏要跟酷狗账号的默认收藏歌单同步，必须先登录。
        guard KugouAuth.shared.isLoggedIn else {
            NotificationCenter.default.post(name: .auroraShowKugouLogin, object: nil)
            return isFavorite(song)  // 保持原状态（此处必为 false）
        }
        favorites.insert(canonical, at: 0)
        // 🔴 2026-11-23(一)：清掉这首歌所有已知 id 变体的排除标记（不同页面实例 id 不一致）。
        unexcludeVariants(of: canonical)
        persist(Array(excludedFavoriteIDs), key: key("favExcluded"))
        persist(favorites, key: key("favorites"))
        remember(canonical)
        // 🔴 v2.7.7：收藏自动同步到酷狗「默认收藏」歌单（fire-and-forget）
        KugouFavoriteSync.shared.songFavorited(canonical)
        // 🔴 2026-11-22(六)：通知「默认收藏」页把这首歌重新插回列表 + 详情缓存 ——
        //    之前取消收藏时把行从缓存里物理删除了，重新收藏只清了 excluded 集合，
        //    缓存里没有这一行 → 再进默认收藏页就不显示（用户实测反馈）。
        //    ⚠️ 2026-11-25：通知必须带 canonical，否则首行会被脏实例顶掉歌名。
        NotificationCenter.default.post(name: .auroraFavoriteDidAdd, object: canonical)
        // 🔴 2026-11-22(五)：通知播放页/迷你条刷新当前歌红心。
        NotificationCenter.default.post(name: .auroraFavoriteDidChange, object: song.id)
        return true
    }

    // MARK: 收藏歌手

    func isFavoriteArtist(_ artist: Artist) -> Bool {
        artistFavorites.contains { $0.id == artist.id }
    }

    @discardableResult
    func toggleArtistFavorite(_ artist: Artist) -> Bool {
        if let index = artistFavorites.firstIndex(where: { $0.id == artist.id }) {
            artistFavorites.remove(at: index)
            persist(artistFavorites, key: key("artistFavorites"))
            return false
        }
        artistFavorites.insert(artist, at: 0)
        persist(artistFavorites, key: key("artistFavorites"))
        return true
    }

    // MARK: 下载

    func registerDownload(_ song: Song) {
        guard !downloads.contains(where: { $0.id == song.id }) else { return }
        downloads.insert(song, at: 0)
        persist(downloads, key: key("downloads"))
        remember(song)
    }

    /// DownloadManager 启动时同步磁盘上的真实下载列表。
    func setDownloads(_ songs: [Song]) {
        downloads = songs
        persist(downloads, key: key("downloads"))
        songs.forEach { remember($0) }
    }

    func removeDownload(_ song: Song) {
        downloads.removeAll { $0.id == song.id }
        persist(downloads, key: key("downloads"))
    }

    // MARK: 本地导入

    func addLocal(_ songs: [Song]) {
        let existing = Set(localSongs.map(\.id))
        let fresh = songs.filter { !existing.contains($0.id) }
        localSongs = fresh + localSongs
        persist(localSongs, key: key("local"))
        fresh.forEach { remember($0) }
    }

    func removeLocal(id: String) {
        localSongs.removeAll { $0.id == id }
        persist(localSongs, key: key("local"))
    }

    // MARK: 歌单

    func createPlaylist(name: String) -> UserPlaylist {
        let playlist = UserPlaylist(name: name)
        playlists.insert(playlist, at: 0)
        persist(playlists, key: key("playlists"))
        return playlist
    }

    /// 从酷狗分享链接批量导入 —— 先 createPlaylist 再 add 所有歌曲。
    @discardableResult
    func importPlaylist(name: String, songs: [Song]) -> UserPlaylist {
        let playlist = createPlaylist(name: name)
        for song in songs { add(song, toPlaylist: playlist.id) }
        return playlist
    }

    func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        persist(playlists, key: key("playlists"))
    }

    func renamePlaylist(id: String, name: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = name
        persist(playlists, key: key("playlists"))
    }

    func add(_ song: Song, toPlaylist id: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        guard !playlists[index].songIDs.contains(song.id) else { return }
        playlists[index].songIDs.append(song.id)
        persist(playlists, key: key("playlists"))
        remember(song)
    }

    func remove(_ song: Song, fromPlaylist id: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].songIDs.removeAll { $0 == song.id }
        persist(playlists, key: key("playlists"))
    }

    /// 歌单里存的是歌曲 ID，这里用歌曲表把它还原成完整对象。
    ///
    /// 歌曲表和歌单是两个独立的 UserDefaults key，任一侧写失败就会出现
    /// 「列表写着 N 首、详情页却是空的」。这里对解析不出来的 ID 做一次自愈：
    /// 先查收藏/下载/本地/历史，实在找不到再从线上按 kugouHash 补回来。
    func songs(in playlist: UserPlaylist) -> [Song] {
        if playlist.songIDs.contains(where: { songCache[$0] == nil }) {
            recoverMissingSongs(for: playlist.songIDs)
        }
        return playlist.songIDs.compactMap { songCache[$0] }
    }

    /// 用历史 / 收藏 / 本地 / 下载里还在的歌曲补回丢失的条目。
    private func recoverMissingSongs(for ids: [String]) {
        let pools = [history, favorites, localSongs, downloads]
        var recovered = 0
        for id in ids where songCache[id] == nil {
            for pool in pools {
                if let song = pool.first(where: { $0.id == id }) {
                    songCache[id] = song
                    recovered += 1
                    break
                }
            }
        }
        if recovered > 0 { persist(songCache, key: key("songTable")) }
    }

    /// 内存里缓存一份歌曲表，避免每次都全量解码 UserDefaults。
    private func remember(_ song: Song) {
        remember([song])
    }

    private func remember(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        // 🔴 2026-11-25：档案只留「更完整」的实例。之前裸解析晚到会直接覆盖掉
        //    已经存好的干净歌名，导致收藏/列表随后拿到脏数据（不显示歌名）。
        var changed = false
        for song in songs {
            if let old = songCache[song.id], !isBetter(song, than: old) { continue }
            songCache[song.id] = song
            changed = true
        }
        if changed { scheduleSongCachePersist() }
    }

    /// 🔴 v3.2.2：歌曲表落盘改成「合并 + 后台编码」。
    ///    大歌单后台补齐时每批都会新增完整实例，旧代码每次都把几千首的字典在主线程
    ///    JSON 编码 + 写 UserDefaults，滚动直接被卡住。现在 1.2s 内只写一次，编码在后台。
    private var songCachePersistWork: DispatchWorkItem?

    private func scheduleSongCachePersist() {
        songCachePersistWork?.cancel()
        let snapshot = songCache
        let storageKey = key("songTable")
        let work = DispatchWorkItem {
            DispatchQueue.global(qos: .utility).async {
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                UserDefaults.standard.set(data, forKey: storageKey)
            }
        }
        songCachePersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// 详情页拿到云端完整解析 / enrich 结果后，把干净实例沉淀进档案。
    /// ⚠️ 只在主线程调用（load() 是 @MainActor，后台批次要 await MainActor.run）。
    func learnSongs(_ songs: [Song]) { remember(songs) }

    // MARK: 历史

    func recordHistory(_ song: Song) {
        history.removeAll { $0.id == song.id }
        history.insert(song, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        persist(history, key: key("history"))
        remember(song)
    }

    func clearHistory() {
        history = []
        persist(history, key: key("history"))
    }

    func removeHistory(ids: [String]) {
        history.removeAll { ids.contains($0.id) }
        persist(history, key: key("history"))
    }

    // MARK: 专辑收藏

    func isAlbumFavorite(_ album: Album) -> Bool {
        albumFavorites.contains { $0.id == album.id }
    }

    @discardableResult
    func toggleAlbumFavorite(_ album: Album) -> Bool {
        if let index = albumFavorites.firstIndex(where: { $0.id == album.id }) {
            albumFavorites.remove(at: index)
            persistAlbumFavorites()
            // 🔴 v3.3.18：从酷狗镜像云歌单移除该专辑的歌曲。
            KugouAlbumMirror.shared.albumUnfavorited(album)
            return false
        }
        albumFavorites.insert(album, at: 0)
        persistAlbumFavorites()
        // 🔴 v3.3.18：把专辑镜像进酷狗账号下固定的「收藏专辑」云歌单，随歌单云收藏持久化。
        KugouAlbumMirror.shared.albumFavorited(album)
        return true
    }

    /// 把酷狗镜像云歌单里重建出的专辑合并进本机收藏（按 id / albumID 去重）。
    func mergeRemoteAlbums(_ remote: [Album]) {
        guard !remote.isEmpty else { return }
        var existingIDs = Set(albumFavorites.map { $0.id })
        var existingAIDs = Set(albumFavorites.compactMap { $0.albumID.isEmpty ? nil : $0.albumID })
        var added: [Album] = []
        for a in remote {
            if existingIDs.contains(a.id) { continue }
            if !a.albumID.isEmpty, existingAIDs.contains(a.albumID) { continue }
            existingIDs.insert(a.id)
            if !a.albumID.isEmpty { existingAIDs.insert(a.albumID) }
            added.append(a)
        }
        if !added.isEmpty {
            albumFavorites = added + albumFavorites
            persistAlbumFavorites()
            Log.info("曲库", "从酷狗镜像云歌单恢复 \(added.count) 张收藏专辑")
        }
    }

    // MARK: - 备份导出
    /// 导出所有歌单+收藏为 JSON 数据，用于 iCloud Drive / 本地文件备份。
    /// 包含 Song + Playlist 完整结构，可跨设备迁移。
    func backupAllData() throws -> Data {
        struct BackupPackage: Codable {
            var version: Int = 1
            var exportedAt: Date
            var favorites: [Song]
            var playlists: [UserPlaylist]
            var playlistSongs: [String: [Song]] // playlistID -> songs
            var albumFavorites: [Album]
        }
        var playlistSongMap: [String: [Song]] = [:]
        for pl in playlists {
            playlistSongMap[pl.id] = songs(in: pl)
        }
        let pkg = BackupPackage(
            exportedAt: Date(),
            favorites: favorites,
            playlists: playlists,
            playlistSongs: playlistSongMap,
            albumFavorites: albumFavorites
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(pkg)
    }

    /// 从备份文件恢复。merge=true 保留现有数据；merge=false 覆盖。
    func restoreFromBackup(data: Data, merge: Bool = true) throws {
        struct BackupPackage: Codable {
            var version: Int = 1
            var exportedAt: Date
            var favorites: [Song]
            var playlists: [UserPlaylist]
            var playlistSongs: [String: [Song]]
            var albumFavorites: [Album]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pkg = try decoder.decode(BackupPackage.self, from: data)

        // 先把所有歌曲注入 songCache
        var newCache = merge ? songCache : [:]
        for song in pkg.favorites { newCache[song.id] = song }
        for songs in pkg.playlistSongs.values { for s in songs { newCache[s.id] = s } }
        songCache = newCache
        persist(songCache, key: key("songTable"))

        if merge {
            let existing = Set(favorites.map(\.id))
            favorites.append(contentsOf: pkg.favorites.filter { !existing.contains($0.id) })
            let existingAlbums = Set(albumFavorites.map(\.id))
            albumFavorites.append(contentsOf: pkg.albumFavorites.filter { !existingAlbums.contains($0.id) })
            let existingPlIDs = Set(playlists.map(\.id))
            for pl in pkg.playlists where !existingPlIDs.contains(pl.id) {
                // 🔴 恢复歌单对应的歌曲 ID 列表
                var restored = pl
                if let songs = pkg.playlistSongs[pl.id] {
                    restored.songIDs = songs.map(\.id)
                }
                playlists.insert(restored, at: 0)
            }
        } else {
            favorites = pkg.favorites
            albumFavorites = pkg.albumFavorites
            // 🔴 恢复歌单对应的歌曲 ID 列表
            playlists = pkg.playlists.map { pl in
                var restored = pl
                if let songs = pkg.playlistSongs[pl.id] {
                    restored.songIDs = songs.map(\.id)
                }
                return restored
            }
        }
        persist(favorites, key: key("favorites"))
        persistAlbumFavorites()
        persist(playlists, key: key("playlists"))
        Log.info("备份", "恢复完成 favorites=\(favorites.count) playlists=\(playlists.count) songCache=\(songCache.count)")
    }

    // MARK: - 云端合并（Supabase）

    /// 从云端恢复时调用：收藏按歌曲 id 并集；歌单按歌单 id 并集歌曲（绝不删除本地已有）。
    /// 同时把云端歌曲注入 songCache，保证歌单能还原出完整曲目。
    func mergeCloud(favorites remoteFavs: [Song],
                    playlists remotePlaylists: [UserPlaylist],
                    playlistSongs: [String: [Song]],
                    albums remoteAlbums: [Album] = []) {
        var changed = false

        // 1) 收藏并集
        let existingFavIDs = Set(favorites.map(\.id))
        let addedFavs = remoteFavs.filter { !existingFavIDs.contains($0.id) }
        if !addedFavs.isEmpty {
            favorites = addedFavs + favorites
            persist(favorites, key: key("favorites"))
            addedFavs.forEach { remember($0) }
            changed = true
        }

        // 1b) 收藏专辑并集（按专辑 id，绝不删除本地已有）
        let existingAlbumIDs = Set(albumFavorites.map(\.id))
        let addedAlbums = remoteAlbums.filter { !existingAlbumIDs.contains($0.id) }
        if !addedAlbums.isEmpty {
            albumFavorites = addedAlbums + albumFavorites
            persistAlbumFavorites()
            changed = true
        }

        // 2) 歌单并集（按歌单 id），并注入歌曲缓存
        var merged = playlists
        var songCacheUpdate = songCache
        for s in remoteFavs { songCacheUpdate[s.id] = s }
        for songs in playlistSongs.values { for s in songs { songCacheUpdate[s.id] = s } }

        for rp in remotePlaylists {
            if let idx = merged.firstIndex(where: { $0.id == rp.id }) {
                let set = Set(merged[idx].songIDs)
                let newIDs = rp.songIDs.filter { !set.contains($0) }
                if !newIDs.isEmpty {
                    merged[idx].songIDs.append(contentsOf: newIDs)
                    changed = true
                }
            } else {
                merged.insert(rp, at: 0)
                changed = true
            }
        }

        if merged != playlists {
            playlists = merged
            persist(playlists, key: key("playlists"))
        }
        songCache = songCacheUpdate
        persist(songCache, key: key("songTable"))
        if changed { objectWillChange.send() }
    }
}
