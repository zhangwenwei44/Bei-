import Foundation

/// 歌单。酷狗这边在线的是榜单，本地的是用户自建歌单。
/// 🔴 2026-11-13：加 Codable —— 首屏快照要把它落盘（启动时不再闪骨架屏）。
struct Playlist: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var coverURL: URL?
    var trackCount: Int
    var creatorName: String = ""
    var source: SongSource = .kugou
    /// 酷狗榜单 ID（`kg-rank:` 前缀的条目用）。
    var kugouRankID: String?
    var updateFrequency: String = ""
    /// 播放量（榜单卡片左下角角标，rank/list 的 play_times 字段）。
    var playCount: Int = 0
    /// 🔴 v3.1.13：收藏歌单要用的两个字段 —— 创建者 uid 与全局 collection id
    /// （`collection_3_<userid>_<type>_0`）。搜索结果里都有，缺了就收藏不了（30202）。
    /// 用 Optional：老的本地快照 JSON 没有这两个 key，非可选会在解码时直接失败。
    var kugouCreatorUserID: Int? = nil
    var kugouGlobalCollectionID: String? = nil

    init(id: String, name: String, coverURL: URL?, trackCount: Int,
         creatorName: String = "", source: SongSource = .kugou,
         kugouRankID: String? = nil, updateFrequency: String = "",
         playCount: Int = 0,
         kugouCreatorUserID: Int? = nil,
         kugouGlobalCollectionID: String? = nil) {
        self.id = id
        self.name = name
        self.coverURL = coverURL
        self.trackCount = trackCount
        self.creatorName = creatorName
        self.source = source
        self.kugouRankID = kugouRankID
        self.updateFrequency = updateFrequency
        self.playCount = playCount
        self.kugouCreatorUserID = kugouCreatorUserID
        self.kugouGlobalCollectionID = kugouGlobalCollectionID
    }
}

/// 歌手。酷狗的搜索结果里没有独立歌手实体，歌手页用搜索代替。
struct Artist: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var coverURL: URL?
    var source: SongSource = .kugou
    var fansCount: Int = 0

    init(id: String, name: String, coverURL: URL? = nil, source: SongSource = .kugou, fansCount: Int = 0) {
        self.id = id
        self.name = name
        self.coverURL = coverURL
        self.source = source
        self.fansCount = fansCount
    }
}

extension Artist {
    /// 取歌手名首字母（A-Z），用于「热门歌手」右侧英文选择条。
    /// 中文名用拼音首字母（周杰伦 → Z），数字/符号等非字母归到 #。
    var initialLetter: String {
        let name = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "#" }
        let upper = name.uppercased()
        if let first = upper.first, first.isASCII, first.isLetter {
            return String(first)
        }
        // 中文/日文等先转拉丁字母拼音，再取首字母
        let cf = NSMutableString(string: name) as CFMutableString
        CFStringTransform(cf, nil, kCFStringTransformToLatin, false)
        CFStringTransform(cf, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (cf as String).uppercased()
        if let first = latin.first, first.isASCII, first.isLetter {
            return String(first)
        }
        return "#"
    }
}

/// 专辑。酷狗搜索结果里没有独立专辑实体，从歌曲的专辑名聚合。
struct Album: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var artist: String
    var coverURL: URL?
    var albumID: String = ""

    init(id: String, name: String, artist: String, coverURL: URL? = nil, albumID: String = "") {
        self.id = id
        self.name = name
        self.artist = artist
        self.coverURL = coverURL
        self.albumID = albumID
    }

    enum CodingKeys: String, CodingKey {
        case id, name, artist, coverURL, albumID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 容错：单条记录里某个字段（尤其旧数据里的封面链接）损坏时，
        // 不能让整批收藏专辑解码失败、启动后整块变空。
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "专辑"
        artist = (try? c.decodeIfPresent(String.self, forKey: .artist)) ?? ""
        albumID = (try? c.decodeIfPresent(String.self, forKey: .albumID)) ?? ""
        if let urlString = try? c.decodeIfPresent(String.self, forKey: .coverURL),
           let url = URL(string: urlString) {
            coverURL = url
        } else if let url = try? c.decodeIfPresent(URL.self, forKey: .coverURL) {
            coverURL = url
        } else {
            coverURL = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encode(albumID, forKey: .albumID)
        try c.encodeIfPresent(coverURL, forKey: .coverURL)
    }
}

/// 搜索结果聚合。
struct SearchResults {
    var songs: [Song] = []
    var playlists: [Playlist] = []
    var artists: [Artist] = []
    var albums: [Album] = []

    var isEmpty: Bool { songs.isEmpty && playlists.isEmpty && artists.isEmpty && albums.isEmpty }
}

/// 首页聚合数据。
/// 🔴 2026-11-13：加 Codable 供首屏本地快照持久化。
struct DiscoverFeed: Codable {
    var topLists: [Playlist] = []

    var isEmpty: Bool { topLists.isEmpty }
}

// MARK: - 酷狗 JSON 解析

extension Song {
    /// 封面回退键。`kg:<hash>` 命中详情页反查登记，`al:<专辑id>` 交给
    /// CoverResolver 联网按专辑补图（榜单歌曲节点不带图，只有专辑 id）。
    var coverFallbackKeys: [String] {
        var keys: [String] = []
        if !kugouHash.isEmpty { keys.append("kg:\(kugouHash)") }
        if !kugouAlbumID.isEmpty { keys.append("al:\(kugouAlbumID)") }
        return keys
    }

    /// 解析酷狗歌曲节点。搜索、榜单共用一套解析。
    ///
    /// 不同接口字段名不一样，都在这里兜住：
    /// - 搜索 / v3：`FileHash`、`Duration`(秒)、`SingerName`、`AlbumName`、`Image`
    /// - 榜单页 `global.features`：`Hash`、`timeLen`(秒)、`author_name`、`album_id`
    ///
    /// 另外搜索结果的歌名 / 歌手名带 `<em>` 高亮标签，必须剥掉，
    /// 否则播放页会直接显示 `<em>周杰伦</em>`。
    init?(kugouJSON json: [String: Any]) {
        let hash = KugouClient.string(json["FileHash"])
            ?? KugouClient.string(json["Hash"])
            ?? KugouClient.string(json["hash"])
            ?? ""
        guard !hash.isEmpty else { return nil }

        // 优先用 songname / singername（搜索接口直接分开），其次才用 FileName 或 filename（可能带歌手名拼接）
        let songName = KugouClient.string(json["songname"])
            ?? KugouClient.string(json["SongName"])
            ?? ""
        let rawName = KugouClient.string(json["FileName"])
            ?? KugouClient.string(json["filename"])
            ?? ""
        let titleRaw = !songName.isEmpty ? songName : rawName
        var title = Song.stripHighlight(titleRaw)
        guard !title.isEmpty else { return nil }

        let rawArtist = KugouClient.string(json["singername"])
            ?? KugouClient.string(json["SingerName"])
            ?? KugouClient.string(json["author_name"])
            ?? KugouClient.string(json["Singer"])
            ?? ""
        var artist = Song.stripHighlight(rawArtist)

        // 🔴 兜底：special/song、部分榜单接口常常不给 singername，
        // 而是把「歌手 - 歌名」塞在 filename / FileName 里。不拆出来就会显示「未知歌手」。
        if !rawName.isEmpty {
            let parts = rawName.components(separatedBy: " - ")
            if parts.count >= 2 {
                if artist.isEmpty { artist = parts[0].trimmingCharacters(in: .whitespaces) }
                // 标题只拿到 filename（形如「歌手 - 歌名」）时，也一并拆干净
                if title == rawName {
                    title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
                }
            }
        }
        let album = Song.stripHighlight(
            KugouClient.string(json["album_name"])
                ?? KugouClient.string(json["AlbumName"])
                ?? ""
        )

        var cover: URL?
        // 酷狗各接口可能的封面字段
        let coverKeys = ["Image", "AlbumImage", "img", "Img", "album_img", "pic",
                    "cover", "image_url", "thumb", "icon", "album_image",
                    "album_pic", "pic_url", "pic_medium", "pic_small", "pic_big",
                    "pic_slarge", "pic_xlarge", "pic_xxlarge", "AlbumImg", "song_img",
                    "albumImg", "cover_url", "Cover", "coverImg",
                    "album_sizable_cover", "album_sizable_cover_1",
                    // 🔴 2026-11-13：song/info、部分云歌单节点用 imgurl / image 返回封面，
                    //    旧列表没这几个 key → 这些歌曲在列表里显示成灰白占位。
                    "imgurl", "img_url", "image", "singer_cover",
                    // 🔴 2026-11-11：酷狗真实推荐接口（everyday_song_recommend）
                    // 的封面字段是 sizable_cover（形如 .../stdmusic/{size}/xxx.jpg），
                    // 不在旧列表里 → 30 首歌全部没封面、卡片掉成灰块。
                    "sizable_cover"]
        for key in coverKeys {
            if let raw = KugouClient.string(json[key]), !raw.isEmpty {
                let fixed = raw.replacingOccurrences(of: "{si}", with: "480")
                    .replacingOccurrences(of: "{size}", with: "480")
                    .replacingOccurrences(of: "{sizetype}", with: "4")
                let finalURL: String
                if fixed.hasPrefix("//") {
                    finalURL = "https:" + fixed
                } else if fixed.hasPrefix("http://") {
                    finalURL = fixed.replacingOccurrences(of: "http://", with: "https://")
                } else {
                    finalURL = fixed
                }
                if let u = URL(string: finalURL) {
                    cover = u
                    break
                }
            }
        }
        // special/song 等接口把封面塞在 trans_param.union_cover 里
        if cover == nil, let trans = json["trans_param"] as? [String: Any] {
            for key in ["union_cover", "union_cover_url"] {
                if let raw = KugouClient.string(trans[key]), !raw.isEmpty {
                    let fixed = raw.replacingOccurrences(of: "{size}", with: "480")
                    let finalURL = fixed.hasPrefix("http://")
                        ? fixed.replacingOccurrences(of: "http://", with: "https://")
                        : fixed
                    if let u = URL(string: finalURL) { cover = u; break }
                }
            }
        }
        // 如果还没命中，打印全部 key 帮助排查 —— 但 DEBUG 刷屏很厉害，
        // 搜索/榜单接口经常不给标准 cover 字段（塞在 trans_param / album 里），
        // 每次解析都打 2 条 DEBUG 日志 → 日志文件爆炸。留作注释，需要排查再打开。
        if cover == nil {
            // Log.debug("Catalog", "封面未命中! 全部keys: \(json.keys.sorted())")
            // 尝试 album 嵌套
            if let album = json["album"] as? [String: Any] {
                // Log.debug("Catalog", "album子keys: \(album.keys.sorted())")
                for key in coverKeys {
                    if let raw = KugouClient.string(album[key]), !raw.isEmpty {
                        let fixed = raw.replacingOccurrences(of: "{si}", with: "480")
                            .replacingOccurrences(of: "{size}", with: "480")
                        let finalURL = fixed.hasPrefix("//") ? "https:" + fixed : fixed
                        if let u = URL(string: finalURL) { cover = u; break }
                    }
                }
            }
        }

        var duration: Double = 0
        if let seconds = KugouClient.intValue(json["Duration"])
            ?? KugouClient.intValue(json["timeLen"])
            ?? KugouClient.intValue(json["time_length"]) {
            duration = Double(seconds)
        }
        // 新搜索接口的 duration 是秒（如254），老接口可能是毫秒（如254000）
        if duration == 0, let raw = KugouClient.intValue(json["duration"]) {
            duration = raw > 10_000 ? Double(raw) / 1000.0 : Double(raw)
        }

        var tags: [String] = []
        let payType = KugouClient.intValue(json["PayType"])
            ?? KugouClient.intValue(json["pay_type"])
            ?? 0
        if payType > 0 { tags.append("VIP") }
        let ext = KugouClient.string(json["ExtName"])
            ?? KugouClient.string(json["extname"])
        if let ext, !ext.isEmpty { tags.append(ext.uppercased()) }
        let isOriginal = KugouClient.intValue(json["IsOriginal"])
            ?? KugouClient.intValue(json["isnew"])
            ?? 0
        if isOriginal == 1 { tags.append("原唱") }

        self.init(id: "kg:\(hash)",
                  title: title,
                  artist: artist.isEmpty ? "未知歌手" : artist,
                  album: album,
                  tags: tags,
                  duration: duration,
                  artworkURL: cover,
                  source: .kugou,
                  kugouHash: hash,
                  kugouAudioID: KugouClient.string(json["album_audio_id"])
                      ?? KugouClient.string(json["Audioid"])
                      ?? KugouClient.string(json["audioid"])
                      ?? "",
                  kugouAlbumID: KugouClient.string(json["album_id"])
                      ?? KugouClient.string(json["AlbumID"])
                      ?? KugouClient.string(json["albumId"])
                      ?? "")
    }

    /// 剥掉酷狗搜索结果里的 `<em>` 高亮标签，并解码常见 HTML 实体。
    static func stripHighlight(_ text: String) -> String {
        // 🔴 2026-11-20：搜索联想也复用本方法，歌名可能带 &amp; / &quot; 等实体。
        var out = ""
        var inside = false
        for ch in text {
            if ch == "<" { inside = true; continue }
            if ch == ">" { inside = false; continue }
            if !inside { out.append(ch) }
        }
        // 常见实体解码（歌名里最常出现的是 & 与引号）。
        out = out.replacingOccurrences(of: "&amp;", with: "&")
        out = out.replacingOccurrences(of: "&quot;", with: "\"")
        out = out.replacingOccurrences(of: "&#39;", with: "'")
        out = out.replacingOccurrences(of: "&apos;", with: "'")
        out = out.replacingOccurrences(of: "&lt;", with: "<")
        out = out.replacingOccurrences(of: "&gt;", with: ">")
        out = out.replacingOccurrences(of: "&nbsp;", with: " ")
        return out.trimmingCharacters(in: .whitespaces)
    }
}

extension Playlist {
    init?(kugouJSON json: [String: Any]) {
        guard let rankID = KugouClient.string(json["rankid"]) ?? KugouClient.string(json["id"]),
              !rankID.isEmpty else { return nil }
        let name = KugouClient.string(json["rankname"]) ?? "榜单"
        var cover = KugouClient.string(json["img9"]) ?? KugouClient.string(json["imgurl"])
        if let raw = cover {
            cover = raw.replacingOccurrences(of: "{si}", with: "480")
                .replacingOccurrences(of: "{size}", with: "480")
        }
        self.init(id: "kg-rank:\(rankID)",
                  name: name,
                  coverURL: cover.flatMap { URL(string: $0) },
                  trackCount: KugouClient.intValue(json["songcount"]) ?? 0,
                  creatorName: "酷狗音乐",
                  source: .kugou,
                  kugouRankID: rankID,
                  updateFrequency: KugouClient.string(json["update_frequency"]) ?? "")
    }
}
