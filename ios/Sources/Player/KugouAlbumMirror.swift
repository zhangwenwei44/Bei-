import Foundation

/// 🔴 v3.3.18：收藏专辑的酷狗云镜像。
///
/// 酷狗开放接口没有「收藏专辑」的云网关，歌曲/歌单却有。这里把收藏的专辑
/// 镜像进酷狗账号下一个固定名的自建云歌单「收藏专辑」：
///   - 收藏专辑 → 把专辑内歌曲加进这个镜像歌单；
///   - 取消收藏 → 把属于该专辑的歌曲从镜像歌单移除；
///   - 登录后拉取镜像歌单，按专辑分组重建专辑收藏，实现跨设备 / 重装恢复。
///
/// 全部 fire-and-forget：云端失败只记日志，绝不影响本机收藏操作。
final class KugouAlbumMirror {
    static let shared = KugouAlbumMirror()
    private init() {}

    /// 镜像歌单固定名（与用户可见歌单一致，便于在自建歌单里识别）。
    /// 🔴 该歌单只做云端持久化载体，已在「收藏专辑」板块按专辑展示，
    ///    自建歌单入口列表里需要把它隐藏掉。
    static let mirrorPlaylistName = "收藏专辑"

    private var cachedListID: String?
    private var cachedForUser: String?

    // MARK: 入口

    /// 本地收藏专辑成功后调用。
    func albumFavorited(_ album: Album) {
        guard KugouAuth.shared.isLoggedIn else { return }
        Task { [weak self] in await self?.mirrorAdd(album) }
    }

    /// 本地取消收藏专辑后调用。
    func albumUnfavorited(_ album: Album) {
        guard KugouAuth.shared.isLoggedIn else { return }
        Task { [weak self] in await self?.mirrorRemove(album) }
    }

    /// 登录后拉取镜像歌单，按专辑分组重建云端专辑收藏（fire-and-forget 回调给曲库合并）。
    func pullRemoteAlbums() async -> [Album] {
        guard KugouAuth.shared.isLoggedIn else { return [] }
        guard let listid = try? await mirrorListID() else {
            Log.info("酷狗", "镜像歌单：未找到也未能创建镜像歌单")
            return []
        }

        // 登录刚恢复时设备风控 / token 可能还没就绪，首轮拉空就等 2 秒重试一次。
        var songs: [Song]?
        for attempt in 0..<2 {
            if let fetched = try? await KugouClient.shared.playlistSongs(listid: listid),
               !fetched.isEmpty {
                songs = fetched
                break
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        guard let songs, !songs.isEmpty else {
            Log.info("酷狗", "镜像歌单 \(listid) 拉取歌曲为空，未重建专辑")
            return []
        }

        // 按专辑分组：优先专辑 ID，其次专辑名，最后退回歌手（兜底，避免整组被丢掉）。
        var groups: [String: [Song]] = [:]
        for song in songs {
            let key: String
            if !song.kugouAlbumID.isEmpty {
                key = "aid:" + song.kugouAlbumID
            } else if !song.album.isEmpty {
                key = "name:" + song.album
            } else {
                key = "artist:" + song.artist
            }
            groups[key, default: []].append(song)
        }

        var albums: [Album] = []
        for group in groups.values {
            guard let lead = group.first else { continue }
            let name = !lead.album.isEmpty ? lead.album : lead.artist
            guard !name.isEmpty else { continue }
            let aid = lead.kugouAlbumID
            albums.append(Album(
                id: "kg-album:\(aid.isEmpty ? name : aid)",
                name: name,
                artist: lead.artist,
                coverURL: lead.artworkURL,
                albumID: aid
            ))
        }
        Log.info("酷狗", "镜像歌单 \(listid) 共 \(songs.count) 首，重建出 \(albums.count) 张收藏专辑")
        return albums
    }

    // MARK: 镜像写入 / 移除

    private func mirrorAdd(_ album: Album) async {
        let songs = await Self.albumSongs(album)
        guard !songs.isEmpty else {
            Log.info("酷狗", "专辑《\(album.name)》没搜到歌曲，跳过镜像到云歌单")
            return
        }
        do {
            let listid = try await mirrorListID()
            var ok = 0
            for song in songs where !song.kugouHash.isEmpty {
                do {
                    try await KugouClient.shared.addSongToPlaylist(listid, song: song)
                    ok += 1
                } catch {
                    // 已在歌单里等单首失败不打断后续。
                    Log.error("酷狗", "镜像收藏《\(song.cleanTitle)》失败：\(error.localizedDescription)")
                }
            }
            if ok > 0 {
                Log.info("酷狗", "已把专辑《\(album.name)》的 \(ok)/\(songs.count) 首镜像到云歌单")
            }
        } catch {
            Log.error("酷狗", "镜像收藏专辑失败：\(error.localizedDescription)")
        }
    }

    private func mirrorRemove(_ album: Album) async {
        do {
            let listid = try await mirrorListID()
            // 以镜像歌单里现有的歌为准（带 fileid 才能删），筛出属于该专辑的。
            let remote = try? await KugouClient.shared.playlistSongs(listid: listid)
            guard let remote else { return }
            let targets = remote.filter { belongsTo($0, album: album) }
            var ok = 0
            for song in targets where !song.kugouFileID.isEmpty {
                do {
                    try await KugouClient.shared.removeSongFromPlaylist(listid, song: song)
                    ok += 1
                } catch {
                    Log.error("酷狗", "镜像移除《\(song.cleanTitle)》失败：\(error.localizedDescription)")
                }
            }
            if ok > 0 {
                Log.info("酷狗", "已从镜像云歌单移除专辑《\(album.name)》的 \(ok) 首")
            }
        } catch {
            Log.error("酷狗", "镜像取消收藏专辑失败：\(error.localizedDescription)")
        }
    }

    private func belongsTo(_ song: Song, album: Album) -> Bool {
        if !album.albumID.isEmpty, !song.kugouAlbumID.isEmpty {
            return song.kugouAlbumID == album.albumID
        }
        return song.album.trimmingCharacters(in: .whitespaces)
            == album.name.trimmingCharacters(in: .whitespaces)
    }

    // MARK: 镜像歌单解析

    /// 找到「收藏专辑」镜像歌单；账号里没有就新建一个。
    private func mirrorListID() async throws -> String {
        let auth = KugouAuth.shared
        if let cached = cachedListID, cachedForUser == auth.userId, !cached.isEmpty {
            return cached
        }
        let lists = try await KugouClient.shared.userPlaylists()
        if let hit = lists.first(where: { $0.name == Self.mirrorPlaylistName }) {
            cachedListID = hit.id
            cachedForUser = auth.userId
            return hit.id
        }
        let newID = try await KugouClient.shared.createPlaylist(name: Self.mirrorPlaylistName)
        cachedListID = newID
        cachedForUser = auth.userId
        return newID
    }

    // MARK: 专辑歌曲搜索（照搬专辑详情页策略）

    private static func albumSongs(_ album: Album) async -> [Song] {
        let leadArtist = album.artist
            .components(separatedBy: CharacterSet(charactersIn: "、/,"))
            .first?.trimmingCharacters(in: .whitespaces) ?? album.artist
        let keyword = "\(leadArtist) \(album.name)"
        async let p1 = try? KugouClient.shared.searchSongs(keyword: keyword, page: 1)
        async let p2 = try? KugouClient.shared.searchSongs(keyword: keyword, page: 2)
        var found: [Song] = []
        found.append(contentsOf: await p1 ?? [])
        found.append(contentsOf: await p2 ?? [])
        var seen = Set<String>()
        found = found.filter { seen.insert($0.id).inserted }
        if !album.albumID.isEmpty {
            return found.filter { $0.kugouAlbumID == album.albumID }
        }
        return found.filter { $0.album.trimmingCharacters(in: .whitespaces) == album.name }
    }
}
