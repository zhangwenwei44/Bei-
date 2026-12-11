import Foundation
import UIKit
import CommonCrypto
import Security

extension Notification.Name {
    /// 🔴 v3.1.12：酷狗账号的云歌单发生变化（新建 / 收藏 / 取消收藏 / 删除）。
    /// 「我的私藏歌单」和曲库「收藏歌单」收到后重新拉一次列表，收藏完立刻能看到。
    static let kugouPlaylistsDidChange = Notification.Name("aurora.kugouPlaylistsDidChange")
}

/// 酷狗音乐直连接口。搜索 / 歌词 / 榜单 / 封面都走这里。
///
/// 播放地址的 `v5/url` 需要设备指纹（mid / dfid / clientver 组合），无设备态下
/// 官方会返回 `err clientver or mid or dfid or clienttime`，所以直连只作为
/// 「顺手一试」；真正的地址由第三方音源解析（洛雪脚本那套）兜住。
final class KugouClient {
    static let shared = KugouClient()

    // 签名常量（公开客户端参数）
    private let gateway = "https://gateway.kugou.com"
    private let appID = "1005"
    private let signSalt = "OIlwieks28dk2k092lksi2UIkp"
    private let clientVersion = "20489"
    private let songClientVersion = "11430"
    private let searchSalt = "y9tjae~n)k)vn[8"
    private let playKeySalt = "57ae12eb6890223e355ccfcb74edf70d"
    private let webSalt = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"
    private let androidSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"

    // 🔴 gateway.kugou.com 接口专用 —— 完全照搬 Beans！
    private let gatewayAppID = "3116"        // ← Beans 用这个！不是 1005
    private let gatewayClientVer = "11440"   // ← Beans 用这个！不是 20489
    private let gatewayUA = "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi"

    private let session: URLSession
    /// 歌手写真缓存（NSCache 线程安全）。key 是歌手名。
    private let photoCache = NSCache<NSString, NSURL>()
    /// 专辑封面缓存。key 是 albumID（String）。
    private let albumCoverCache = NSCache<NSString, NSURL>()
    /// 专辑封面正在进行的请求 — actor 内部维护，async-safe。
    private actor AlbumInflight {
        private var set = Set<String>()
        func contains(_ id: String) -> Bool { set.contains(id) }
        func insert(_ id: String) { set.insert(id) }
        func remove(_ id: String) { set.remove(id) }
    }
    private let albumCoverInFlight = AlbumInflight()
    private let browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    private let searchUA = "IPhone-20549-Search#183534257/723988397/625045823/284854956-SearchGeneralInfoWithKeyWordV8"

    // 🔴 mid/dfid 实时从 KugouAuth 读 —— registerDevice 拿到真实 dfid 后全局立即生效
    private var mid: String { KugouAuth.shared.mid }
    private var dfid: String { KugouAuth.shared.dfid }

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        // 🔴 v2.8.2：资源超时 30s → 120s。30s 是「从建任务到整个请求完成」的总预算，
        // 后台补齐歌手/封面占满 5 路连接时，刷新歌单的请求排队一起算进去，
        // 很容易被这个总预算杀掉（表现为「加载失败：已取消」）。
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 🔴 对齐 Beans：禁用 URLSession 自动 Cookie 管理！
        // 登录接口的 Set-Cookie 会被自动存进共享 cookieStore，之后请求 gateway 时
        // 系统会把脏 cookie 与我们手动拼的 Cookie 头合并/覆盖，导致签名设备态对不上 → 20017/20006
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        // 限流：全站最多 5 个并发 HTTP 请求（默认 6，iOS 16 上也够用）。
        // 酷狗 CDN 很稳但 DNS 解析偶发慢，太多并发会同时打 DNS / TLS 握手，
        // 反而让首批请求全部卡在握手阶段。
        config.httpMaximumConnectionsPerHost = 5
        session = URLSession(configuration: config)
    }

    // MARK: - 签名

    /// 参数按 key 排序后拼接，两端拼盐再 MD5。
    private func sign(_ params: [String: String], salt: String, data: String = "") -> String {
        let body = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return Data("\(salt)\(body)\(data)\(salt)".utf8).md5Hex()
    }

    // MARK: - 搜索

    /// 搜索歌曲。返回空数组表示没搜到。
    ///
    /// 用酷狗官方歌曲搜索接口 `/api/v3/search/song`（之前的 mixedSearch cursor 参数是搜索建议用的，
    /// 对同一关键词无论 cursor=1/2/3/4 都返回相同的第一页，翻页完全不生效）。
    /// 这个新接口有真正的 `page` 和 `pagesize` 参数，每页固定 30 首，可连续翻页。
    ///
    /// 调用方并行翻 4 页（共 120 首），合并去重后返回。
    func searchSongs(keyword: String, page: Int = 1, limit: Int = 500) async throws -> [Song] {
        let json = try? await searchSongJSON(keyword: keyword, page: page, pageSize: 30)
        var songs: [Song] = []
        if let info = json?["data"] as? [String: Any],
           let rows = info["info"] as? [[String: Any]] {
            songs = rows.compactMap { Song(kugouJSON: $0) }
        }
        // 搜索接口完全没封面字段，用 album_id 异步补封面
        var albumIDs = Set<String>()
        for s in songs where s.artworkURL == nil && !s.kugouAlbumID.isEmpty {
            albumIDs.insert(s.kugouAlbumID)
        }
        if !albumIDs.isEmpty {
            Log.info("搜索", "keyword=\(keyword) 补封面 \(albumIDs.count) 个 album_id")
            try await withThrowingTaskGroup(of: (String, URL?).self) { group in
                for aid in albumIDs {
                    group.addTask { [weak self] in
                        let cover = await self?.albumCover(albumID: aid)
                        return (aid, cover)
                    }
                }
                for try await (aid, cover) in group {
                    if let cover {
                        for i in songs.indices where songs[i].kugouAlbumID == aid {
                            songs[i].artworkURL = cover
                        }
                    }
                }
            }
        }
        Log.info("搜索", "keyword=\(keyword) page=\(page) 返回 \(songs.count) 首")
        return songs
    }

    /// 歌曲搜索专用接口。支持 `page` 真正翻页，每页 `pageSize` 首。
    private func searchSongJSON(keyword: String, page: Int, pageSize: Int = 30) async throws -> [String: Any] {
        let params: [String: String] = [
            "showtype": "14",
            "highlight": "em",
            "pagesize": String(pageSize),
            "tag_aggr": "1",
            "tagtype": "全部",
            "plat": "0",
            "sver": "5",
            "keyword": keyword,
            "correct": "1",
            "api_ver": "1",
            "version": "9108",
            "page": String(page),
            "area_code": "1",
            "tag": "1",
            "with_res_tag": "1",
        ]
        // 用 mobiles.kugou.com 的 https 接口，msearchcdn 域名可能 ATS 拦截
        return try await getJSON(path: "/api/v3/search/song",
                                 host: "https://mobiles.kugou.com",
                                 params: params,
                                 headers: [
                                     "User-Agent": searchUA,
                                     "Referer": "https://www.kugou.com/",
                                 ])
    }

    /// 签名后的混合搜索请求。歌曲搜索和歌手写真都从这里拿数据。
    private func mixedSearchJSON(keyword: String, cursor: Int) async throws -> [String: Any] {
        var params: [String: String] = [
            "ab_tag": "1",
            "ability": "57343",
            "albumhide": "1",
            "apiver": "22",
            "appid": "1000",
            "area_code": "1",
            "clienttime": String(Int(Date().timeIntervalSince1970)),
            "clientver": "20549",
            "com_user_type": "0",
            "cursor": String(cursor),
            "dfid": dfid,
            "is_gpay": "0",
            "iscorrection": "1",
            "keyword": keyword,
            "mid": mid,
            "mode_ability": "0",
            "nocollect": "0",
            "osversion": "16.0",
            "platform": "IOSFilter",
            "recver": "2",
            "req_ai": "1",
            "search_ability": "31",
            "search_source": "搜索",
            "sec_aggre": "1",
            "sec_aggre_bitmap": "22",
            "style_type": "3",
            "tag": "em",
            "token": "",
            "userid": "0",
            "uuid": mid,
        ]
        params["signature"] = sign(params, salt: searchSalt)

        return try await getJSON(path: "/complexsearch/v3/search/mixed",
                                 host: gateway,
                                 params: params,
                                 headers: [
                                     "User-Agent": searchUA,
                                     "KG-RF": "D4407D2505656C0FDC1621BA6FA3FEB5",
                                     "KG-FAKE": "359933394",
                                     "KG-FAKE-TYPE": "29,1",
                                     "KG-RC": "1",
                                     "UNI-UserAgent": "iOS16.0-Phone-1009-0-WiFi",
                                 ])
    }

    // MARK: - 封面与歌手写真

    /// 专辑封面。榜单页的歌曲节点不带任何图片字段、只带 album_id，
    /// 所以榜单里的小图要靠这个接口按专辑补。{size} 占位统一换成 480（300 及以下尺寸酷狗 CDN 会合成左下角播放水印）。
    /// 用 https 的 mobiles 域名：http 在设备上会被 ATS 拦，
    /// 而 mobilecdn 这个老域名不支持 https，mobiles 是同一套 v3 接口的 https 入口。
    func albumCover(albumID: String) async -> URL? {
        guard let id = Int(albumID), id > 0 else { return nil }
        // 缓存命中直接返回
        if let cached = albumCoverCache.object(forKey: albumID as NSString) {
            return cached as URL
        }
        // 同一 albumID 的请求已经在飞 — 不重复发，让正在飞的那个回来后写缓存
        let alreadyFlying = await albumCoverInFlight.contains(albumID)
        if !alreadyFlying { await albumCoverInFlight.insert(albumID) }
        if alreadyFlying {
            // 不发请求但等一下 — 其他并发请求结束后缓存就有了
            // 最多等 2 秒，超时直接返回 nil 让调用方下次再来
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 80_000_000) // 80ms
                if let cached = albumCoverCache.object(forKey: albumID as NSString) {
                    return cached as URL
                }
            }
            return nil
        }
        defer {
            Task { await albumCoverInFlight.remove(albumID) }
        }
        guard let json = try? await getJSON(path: "/api/v3/album/info",
                                            host: "https://mobiles.kugou.com",
                                            params: ["albumid": String(id)],
                                            headers: [:]),
              let data = json["data"] as? [String: Any],
              let raw = KugouClient.string(data["imgurl"]) else { return nil }
        let fixed = raw.replacingOccurrences(of: "{si}", with: "480")
            .replacingOccurrences(of: "{size}", with: "480")
        guard let url = URL(string: fixed) else { return nil }
        albumCoverCache.setObject(url as NSURL, forKey: albumID as NSString)
        return url
    }

    /// 🔴 2026-11-13：按歌曲 hash 反查封面（修「歌曲列表有些歌曲获取不到歌曲图片」）。
    /// 本地收藏 / 云歌单里常有个别条目 artworkURL 为空或已失效，`song/info` 返回的
    /// `imgurl` 是权威封面；imgurl 缺失时退回按 album_id 查专辑封面。
    func coverForHash(_ hash: String) async -> URL? {
        let h = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard h.count >= 16 else { return nil }
        guard let info = await songInfo(hash: h) else { return nil }
        let raw = info.imgURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
            let fixed = raw.replacingOccurrences(of: "{size}", with: "480")
                .replacingOccurrences(of: "{si}", with: "480")
                .replacingOccurrences(of: "{sizetype}", with: "4")
            let final: String
            if fixed.hasPrefix("//") { final = "https:" + fixed }
            else if fixed.hasPrefix("http://") {
                final = fixed.replacingOccurrences(of: "http://", with: "https://")
            } else { final = fixed }
            if let url = URL(string: final), !final.isEmpty { return url }
        }
        if !info.albumID.isEmpty {
            return await albumCover(albumID: info.albumID)
        }
        return nil
    }

    /// 歌手写真。三路兜底：
    /// 1) mixedSearchJSON 里找 type=4 歌手卡片（imgurl / first_frame_image）
    /// 2) mixedSearchJSON 里找歌曲节点的 singerimg 字段（最稳，酷狗必返回）
    /// 3) 兜底 MV 抽帧
    func artistPhoto(name: String, title: String = "") async -> URL? {
        if let cached = photoCache.object(forKey: name as NSString) { return cached as URL }
        let lead = name.components(separatedBy: CharacterSet(charactersIn: "、/&，,"))
            .first?.trimmingCharacters(in: .whitespaces) ?? name
        if let url = await artistPhoto(name: name, keyword: lead) {
            photoCache.setObject(url as NSURL, forKey: name as NSString)
            return url
        }
        // 歌名兜底
        let trimmedTitle = title.trimmingCharacters(in: .whitespaces)
        if !trimmedTitle.isEmpty,
           let url = await artistPhoto(name: name, keyword: trimmedTitle) {
            photoCache.setObject(url as NSURL, forKey: name as NSString)
            return url
        }
        return nil
    }

    /// 🔴 v2.6.2：严格版歌手写真 —— 优先「歌手名精确匹配」的结果。
    /// 🔴 v2.6.3：纯严格导致大多数歌手精确匹配不上、返回 nil，歌词页永远是
    /// 取色渐变（用户反馈"歌词页显示不出歌手写真"）。改为：精确匹配失败时
    /// 回退宽松版 artistPhoto（它优先 exact 歌手卡 / singerimg，拿不到才用
    /// 兜底图）—— 宁可图不够"纯"，也不能一直没图。
    func artistPhotoStrict(name: String, title: String = "") async -> URL? {
        let lead = name.components(separatedBy: CharacterSet(charactersIn: "、/&，,"))
            .first?.trimmingCharacters(in: .whitespaces) ?? name
        guard !lead.isEmpty else { return nil }
        let key = (lead + "#strict") as NSString
        if let cached = photoCache.object(forKey: key) { return cached as URL }
        // ① 精确匹配歌手写真
        if let url = await artistPhoto(name: lead, keyword: lead, strict: true) {
            photoCache.setObject(url as NSURL, forKey: key)
            return url
        }
        // ② 回退宽松版（优先 exact 匹配，仅在没有精确结果时用兜底图）
        if let url = await artistPhoto(name: name, title: title) {
            photoCache.setObject(url as NSURL, forKey: key)
            return url
        }
        return nil
    }

    /// 🔴 2026-11-19：搜索框输入联想。用正式搜索接口第 1 页取前几条歌名，
    /// 只用 songname（轻量、不补封面），输入时防抖调用。返回去重后的联想词（最多 8 条）。
    func searchSuggestions(keyword: String) async -> [String] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let json = try? await searchSongJSON(keyword: trimmed, page: 1, pageSize: 12),
              let info = json["data"] as? [String: Any],
              let rows = info["info"] as? [[String: Any]] else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        for row in rows {
            guard let rawName = Self.string(row["songname"]), !rawName.isEmpty else { continue }
            // 🔴 2026-11-20：搜索接口 highlight=em 会在 songname 里塞 <em> 高亮标签，
            //    联想区直接显示会露出「<em>爱</em>」——这里剥掉标签，同时把 HTML 实体解码成正常字符。
            let name = Song.stripHighlight(rawName)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            if seen.insert(key).inserted { result.append(name) }
            if result.count >= 8 { break }
        }
        return result
    }

    /// 核心实现：只翻 mixedSearch 第 1 页。
    /// cursor=1/2/3 在 mixedSearch 上返回的是完全相同的第一页数据（酷狗把 cursor 用在
    /// 搜索建议而非正式搜索），之前翻 3 页纯属浪费请求和发热，现在砍到只翻 1 页。
    /// 12 个热门歌手头像直接省掉 24 个无用请求。
    /// 🔴 strict=true：不用任何 fallback（只认精确匹配的歌手写真）。
    private func artistPhoto(name: String, keyword: String, strict: Bool = false) async -> URL? {
        let lead = name.components(separatedBy: CharacterSet(charactersIn: "、/&，,"))
            .first?.trimmingCharacters(in: .whitespaces) ?? name
        guard !keyword.isEmpty else { return nil }

        // 内存缓存命中直接返回（NSCache 线程安全）
        // 🔴 strict 模式不读这份缓存：它里面可能存着宽松模式留下的 fallback（非歌手写真），
        // 歌词页背景会因此糊上一张别人的图。strict 结果单独存在 "名字#strict" 键下。
        if !strict, let cached = photoCache.object(forKey: keyword as NSString) as URL? {
            return cached
        }

        var fallbackURL: URL?
        guard let json = try? await mixedSearchJSON(keyword: keyword, cursor: 1),
              let data = json["data"] as? [String: Any],
              let groups = data["lists"] as? [[String: Any]] else {
            Log.info("歌手头像", "keyword=\(keyword) mixedSearch 无数据 fallback=\(fallbackURL?.absoluteString ?? "nil")")
            if let fallback = fallbackURL {
                photoCache.setObject(fallback as NSURL, forKey: keyword as NSString)
            }
            return fallbackURL
        }

        for group in groups {
            let nodes = group["lists"] as? [[String: Any]] ?? []
            for node in nodes {
                let extra = node["extra"] as? [String: Any]

                // 🔴 v2.6.4：节点里的歌手名统一取一份（节点名可能是歌名，
                // 只有当节点本身就是歌手卡片/歌曲节点时才算命中）。
                // 🔴 拆成两段 —— ?? 链太长（9 个）会让 Swift 类型检查器超时
                // （CI 报 unable to type-check this expression in reasonable time）。
                let nameA: String? = Self.string(node["singername"])
                    ?? Self.string(extra?["singername"])
                    ?? Self.string(node["SingerName"])
                    ?? Self.string(node["singer_name"])
                let nameB: String? = Self.string(node["artistname"])
                    ?? Self.string(node["ArtistName"])
                    ?? Self.string(node["artist"])
                    ?? Self.string(node["Singers"])
                    // 歌手卡片的歌名位放的是歌手名（type=4 节点）
                    ?? Self.string(node["title"])
                let nameHit = Self.nameMatches(nameA ?? nameB, lead)

                // 路径 1（主）：歌曲节点的 singerimg —— 酷狗每首歌都带，最稳。
                // 🔴 v2.6.4：这一路径提到最前面。原来它在 anyImageURL 之后，
                // 而 anyImageURL 的字段表里也含 singerimg → 节点只要有图就被
                // 路径 1（歌手卡片）抢先处理并 continue，歌曲节点的 singerimg
                // 永远轮不到，strict 模式下常常直接返回 nil（歌词页没有写真）。
                if nameHit {
                    for field in ["singerimg", "singerImg", "singer_img", "SingerImg", "singermid"] {
                        if let raw = Self.string(node[field]) {
                            let fixed = raw.replacingOccurrences(of: "{size}", with: "480")
                                .replacingOccurrences(of: "{si}", with: "480")
                            if let url = URL(string: fixed), Self.looksLikeImage(url) {
                                photoCache.setObject(url as NSURL, forKey: keyword as NSString)
                                Log.info("歌手头像", "keyword=\(keyword) exact=singerimg")
                                return url
                            }
                        }
                    }
                }

                // 路径 2：任何节点只要有 imgurl/Pic/ErectPic 就尝试当歌手卡片
                if let portrait = Self.anyImageURL(node: node, extra: extra) {
                    if nameHit {
                        // 找到 exact 就立即缓存返回
                        photoCache.setObject(portrait as NSURL, forKey: keyword as NSString)
                        Log.info("歌手头像", "keyword=\(keyword) exact=hit")
                        return portrait
                    } else if fallbackURL == nil, !strict {
                        fallbackURL = portrait
                    }
                    continue
                }

                // 路径 3：兜底 —— 专辑封面（AlbumImage/AlbumImg/Image）
                // 虽然是专辑不是歌手，但比首字占位好
                if fallbackURL == nil, !strict {
                    for field in ["AlbumImage", "albumImage", "AlbumImg", "albumImg", "Image"] {
                        if let raw = Self.string(node[field]) {
                            let fixed = raw.replacingOccurrences(of: "{size}", with: "480")
                                .replacingOccurrences(of: "{si}", with: "480")
                            if let url = URL(string: fixed), Self.looksLikeImage(url) {
                                fallbackURL = url
                                break
                            }
                        }
                    }
                }
            } // for node
        } // for group
        Log.info("歌手头像", "keyword=\(keyword) strict=\(strict) fallback=\(fallbackURL?.absoluteString ?? "nil")")
        guard !strict else { return nil }
        if let fallback = fallbackURL {
            photoCache.setObject(fallback as NSURL, forKey: keyword as NSString)
        }
        return fallbackURL
    }

    /// 🔴 v2.6.4：歌手名匹配（容错版）。
    ///
    /// 原来用 `==` 严格比较，导致大量本该命中的情况失配：
    /// - 多人合唱："周杰伦、方文山" vs 主歌手 "周杰伦"
    /// - 前后空格 / 全角空格
    /// - 英文歌手大小写差异（"Taylor Swift" vs "taylor swift"）
    /// 结果 strict 模式经常返回 nil → 歌词页永远回退取色渐变（用户反馈没有写真）。
    static func nameMatches(_ raw: String?, _ lead: String) -> Bool {
        guard let raw else { return false }
        let a = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = lead.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        // 多人合唱：拆开后看是否包含主歌手
        let parts = a.components(separatedBy: CharacterSet(charactersIn: "、/&，,;；|｜ "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.contains { $0.caseInsensitiveCompare(b) == .orderedSame }
    }

    /// 🔴 v2.6.7：歌手写真（酷狗官方图库，**多张**）。
    ///
    /// 用户反馈："我要的是酷狗音乐歌手写真的图片，不是歌手主页的歌手图片"。
    /// 之前拿的是 mixedSearch 里的歌手头像（softhead 小头像），不是写真。
    ///
    /// 两步走：
    /// ① /api/v3/search/singer 按歌手名拿 singerid（精确匹配名字）
    /// ② openapicdnretry.kugou.com/kmr/v1/author/extend 拿该歌手的**全部写真**
    ///    （authorimg_type=4,5 = 手机端写真；实测周深 207 张、周杰伦 268 张，
    ///     单张 750×1333 竖版大图，imge.kugou.com 域名）
    ///
    /// 选图策略：按「歌手+歌名」哈希稳定挑一张 —— 同一首歌每次进歌词页是同一张，
    /// 不同歌会挑到不同写真，不会每首歌都糊同一张脸。
    func singerPhotoURLs(name: String, title: String = "", hash: String = "") async -> [URL] {
        let artist = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty else { return [] }

        // 缓存：歌手名 → 写真列表（URL 数组）
        if let cached = photoGalleryCache.object(forKey: artist as NSString) as? [URL] {
            return cached
        }

        // 🔴 v2.7.5：优先用**歌曲 hash 反查**出的 singerid —— 精确、无歧义。
        // 之前只按歌手名去 search/singer 搜，遇到"苏艺馨 Chency"这类带后缀的
        // 名字就匹配不上 → 取不到写真（用户反馈"两个歌手的歌曲取不到写真"）。
        var resolvedID: String?
        if !hash.isEmpty, let info = await songInfo(hash: hash), !info.singerid.isEmpty {
            resolvedID = info.singerid
        }
        if resolvedID == nil {
            resolvedID = await singerID(for: artist)
        }
        guard let singerID = resolvedID else {
            Log.info("歌手写真", "搜不到歌手 id：\(artist)")
            return []
        }
        let urls = await photoURLs(forSingerID: singerID)
        if !urls.isEmpty {
            photoGalleryCache.setObject(urls as NSArray, forKey: artist as NSString)
        }
        return urls
    }

    /// ① 歌手名 → singerid（精确匹配；同名的取粉丝/命中最靠前的）
    private func singerID(for name: String) async -> String? {
        let params: [String: String] = [
            "keyword": name,
            "page": "1",
            "pagesize": "10",
            "version": "9108",
            "plat": "0",
            "area_code": "1",
            "api_ver": "1",
            "correct": "1",
            "with_res_tag": "1",
        ]
        guard let json = try? await getJSON(path: "/api/v3/search/singer",
                                            host: "https://mobiles.kugou.com",
                                            params: params,
                                            headers: [
                                                "User-Agent": searchUA,
                                                "Referer": "https://www.kugou.com/",
                                            ]),
              let rows = json["data"] as? [[String: Any]] else { return nil }
        for row in rows {
            guard let singerName = Self.string(row["singername"]) else { continue }
            if Self.nameMatches(singerName, name) {
                return Self.string(row["singerid"]) ?? Self.string(row["author_id"])
            }
        }
        // 没有精确匹配就取第一个（同名歌手很多时也不至于取不到）
        return Self.string(rows.first?["singerid"]) ?? Self.string(rows.first?["author_id"])
    }

    // 🔴 v2.7.5：singerid → 写真图片列表的实现已并入 photoURLs(forSingerID:)，
    // 避免两份重复代码。（按歌手名取写真时也统一走它。）

    /// 🔴 2026-11-08：歌手简介缓存（singerid → 正文）。
    private let artistIntroCache = NSCache<NSString, NSString>()

    /// 歌手主页的「歌手简介」。
    ///
    /// 数据源：`mobiles.kugou.com/api/v3/singer/info?singerid=xxx` 的 `data.profile`
    /// （纯文本、带空行分段；没有时退回旧版 `intro` 并清掉 HTML 标签）。
    /// 🔴 `Artist.id` 有两种来源：歌手列表给的是数字 singerid，从歌曲/搜索点进来是 `kw:名字`，
    ///    后者要先按名字反查 singerid 才查得到简介。
    func artistIntro(name: String, artistID: String) async -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = artistID.trimmingCharacters(in: .whitespacesAndNewlines)
        let sid: String
        if !rawID.isEmpty && rawID.allSatisfy({ $0.isNumber }) {
            sid = rawID
        } else {
            guard let resolved = await singerID(for: trimmedName), !resolved.isEmpty else { return "" }
            sid = resolved
        }
        if let cached = artistIntroCache.object(forKey: sid as NSString) {
            return cached as String
        }
        guard let json = try? await getJSON(path: "/api/v3/singer/info",
                                            host: "https://mobiles.kugou.com",
                                            params: ["singerid": sid],
                                            headers: ["User-Agent": searchUA]),
              let data = json["data"] as? [String: Any] else { return "" }
        var text = Self.string(data["profile"]) ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = Self.string(data["intro"]) ?? ""
        }
        let cleaned = Self.cleanArtistIntro(text)
        guard !cleaned.isEmpty else { return "" }
        artistIntroCache.setObject(cleaned as NSString, forKey: sid as NSString)
        return cleaned
    }

    /// 简介清洗：去 HTML 标签 / 常见实体，逐行去空白，连续空行压成一段。
    private static func cleanArtistIntro(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "\n", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&quot;", "\""),
            ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&ldquo;", "“"), ("&rdquo;", "”"),
        ]
        for (from, to) in entities { s = s.replacingOccurrences(of: from, with: to) }
        let lines = s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        var previousBlank = false
        for line in lines {
            if line.isEmpty {
                if previousBlank || out.isEmpty { continue }
                previousBlank = true
                out.append("")
            } else {
                previousBlank = false
                out.append(line)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 🔴 v2.6.7：歌手写真图库缓存（歌手名 → 写真 URL 数组）。
    private let photoGalleryCache = NSCache<NSString, NSArray>()

    /// 统一判断 URL 看起来是图片（扩展名或域名）
    private static func looksLikeImage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp", "gif", "bmp"].contains(ext) { return true }
        let host = url.host ?? ""
        return host.contains("kugou") || host.contains("singerimg") || host.contains("imge")
            || host.contains("mdpfile") || host.contains("bdycdn")
    }

    /// 从任何节点（歌手卡、MV 节点、歌曲节点）里抓图片 URL。
    /// 字段优先级：imgurl > first_frame_image > Pic > ErectPic > ThumbGif > ThumbMp4(封面)
    private static func anyImageURL(node: [String: Any], extra: [String: Any]?) -> URL? {
        let fields: [String] = [
            "imgurl", "first_frame_image", "Pic", "ErectPic",
            "ThumbGif", "ThumbMp4", "AlbumImage", "AlbumImg", "Image",
            "singerimg", "singerImg", "singer_img", "singermid", "SingerImg"
        ]
        for field in fields {
            for value in [node[field], extra?[field]] {
                guard let raw = Self.string(value) else { continue }
                let fixed = raw.replacingOccurrences(of: "{size}", with: "480")
                    .replacingOccurrences(of: "{si}", with: "480")
                if let url = URL(string: fixed), Self.looksLikeImage(url) {
                    return url
                }
            }
        }
        return nil
    }

    /// 从歌手卡片里抠出头像地址。优先 imgurl（正式歌手头像），
    /// first_frame_image 是 MV 抽帧，经常是怼脸的奇怪截图，只做兜底。
    /// 域名不再硬卡 singerimg：酷狗不同板块可能走 imge.kugou.com / special.kgou.org
    /// 等不同 CDN，只要 URL 像图片（.jpg/.png/.jpeg）就接受。
    private static func portraitURL(node: [String: Any], extra: [String: Any]?) -> URL? {
        let raw = KugouClient.string(node["imgurl"])
            ?? KugouClient.string(extra?["imgurl"])
            ?? KugouClient.string(node["first_frame_image"])
            ?? KugouClient.string(extra?["first_frame_image"])
        guard let raw,
              let fixed = URL(string: raw.replacingOccurrences(of: "{size}", with: "480")
                                 .replacingOccurrences(of: "{si}", with: "480")),
              ["jpg", "jpeg", "png", "webp"].contains(fixed.pathExtension.lowercased()) ||
              fixed.absoluteString.contains("singerimg") ||
              fixed.absoluteString.contains("kugou") else { return nil }
        return fixed
    }

    // MARK: - 歌词

    /// 歌词。缺 Referer 会 400。用 https：http 版会被设备上的 ATS 拦。
    func lyric(hash: String, duration: Double) async -> String? {
        let upper = hash.uppercased()
        let millis = Int(duration * 1000)
        let searchParams: [String: String] = [
            "ver": "1", "man": "yes", "client": "pc",
            "hash": upper, "duration": String(millis),
        ]
        guard let search = try? await getJSON(path: "/search",
                                              host: "https://lyrics.kugou.com",
                                              params: searchParams,
                                              headers: ["Referer": "https://www.kugou.com/"]),
              let candidates = search["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let id = first["id"],
              let accessKey = first["accesskey"] else { return nil }

        let downloadParams: [String: String] = [
            "ver": "1", "client": "pc", "id": "\(id)",
            "accesskey": "\(accessKey)", "fmt": "lrc", "charset": "utf8",
        ]
        guard let download = try? await getJSON(path: "/download",
                                                host: "https://lyrics.kugou.com",
                                                params: downloadParams,
                                                headers: ["Referer": "https://www.kugou.com/"]),
              let content = download["content"] as? String,
              let data = Data(base64Encoded: content.replacingOccurrences(of: "\n", with: "")),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    // MARK: - 播放地址

    /// /v5/url 从 v1.3.0 起就一直返回 85 字节错误体（errcode + errmsg + status），
    /// 设备指纹/盐/版本号任何一个对不上服务端都会拒绝。每次切歌都白白发 3 次
    /// 请求再失败、再落到第三方音源，用户多等 1 秒。这里加一个进程内熔断：
    /// 连续失败超过阈值就不再试，直到 App 重启或某次成功后清零。
    /// 阈值留 3 次：太低误杀偶发抖动，太高失去熔断意义。
    ///
    /// 用 actor 而不是 NSLock：NSLock 在 async 上下文里会被 Swift 6 严格并发
    /// 检查警告「lock is unavailable from asynchronous contexts」，CI 的
    /// 「Fail on compiler warnings」步骤会把警告当 error 直接终止构建。
    /// actor 是 Swift Concurrency 原生的 async-safe 同步原语，没有这个问题。
    static let failureThreshold = 3
    private actor FailureCounter {
        static let shared = FailureCounter()
        private(set) var count = 0
        private var trippedLogged = false
        func increment() -> Int {
            count += 1
            return count
        }
        /// 返回当前 count，超过阈值后第一次调用返回 true，之后返回 false。
        /// 用方法封装，actor 的 stored property 不能直接 await 访问。
        func checkAndMarkTripped(threshold: Int) -> (isTripped: Bool, shouldLog: Bool) {
            let isTripped = count >= threshold
            let shouldLog = isTripped && !trippedLogged
            if isTripped { trippedLogged = true }
            return (isTripped, shouldLog)
        }
        func reset() {
            count = 0
            trippedLogged = false
        }
    }
    private static let failures = FailureCounter.shared

    /// 直连播放地址。设备指纹过不了时返回 nil，交给第三方音源。
    ///
    /// ⛔️ v2.5.0 起永久禁用 —— gateway.kugou.com/v5/url 自 v1.3.0 起 errcode=20006 鉴权失效，
    /// 所有调用点都已在 SourceResolver.resolve 里短路。保留函数体和熔断声明以防未来万一接口恢复。
    func songURL(hash: String,
                 audioID: String?,
                 albumID: String?,
                 quality: MusicQuality) async -> String? {
        // 永久禁用：v5/url errcode=20006 鉴权失效，所有调用方（SourceResolver.resolve）都已跳过此链路。
        // 官方榜单搜索 / lyrics / 封面（m.kugou.com / lyrics.kugou.com）不走这个函数，不受影响。
        // 熔断逻辑（FailureCounter actor）保留声明但不再触发 —— App 重启就清零的进程内熔断没意义。
        /*
        // 熔断中：之前已经连续失败超过阈值，本次运行期不再试。
        let (isTripped, shouldLog) = await Self.failures.checkAndMarkTripped(threshold: Self.failureThreshold)
        if isTripped {
            if shouldLog {
                Log.info("音乐接口", "/v5/url 已熔断（连续失败，跳过直连，交给第三方音源）")
            }
            return nil
        }

        // ... 原始网关 v5/url 请求逻辑保留在此，见 git history ...
        */
        return nil
    }

    // MARK: - MV

    /// 热门 MV 榜单（空搜索 / 首屏展示）。
    func trendingMVs(page: Int = 1, pageSize: Int = 20) async -> [MVItem] {
        guard let json = try? await getJSON(path: "/api/v5/video/list",
                                           host: "https://mobilecdnbj.kugou.com",
                                           params: ["version": "9108", "plat": "0", "pagesize": "\(pageSize)", "id": "0", "page": "\(page)", "sort": "4", "short": "0"],
                                           headers: [:]),
              let info = json["data"] as? [String: Any],
              let list = info["info"] as? [[String: Any]] else { return [] }
        return list.compactMap { Self.mvItem(from: $0, hashKey: "mvhash", titleKey: "videoname", artistKey: "singername", coverKey: "img", durationMs: true) }
    }

    /// 搜索 MV。返回空数组表示没搜到。
    func searchMV(keyword: String, page: Int = 1, pageSize: Int = 20) async -> [MVItem] {
        guard let json = try? await getJSON(path: "/api/v3/search/mv",
                                           host: "https://mobiles.kugou.com",
                                           params: ["keyword": keyword, "page": "\(page)", "pagesize": "\(pageSize)"],
                                           headers: [:]),
              let info = json["data"] as? [String: Any],
              let list = info["info"] as? [[String: Any]] else { return [] }
        return list.compactMap { Self.mvItem(from: $0, hashKey: "hash", titleKey: "filename", artistKey: "singername", coverKey: "imgurl", durationMs: false) }
    }

    /// MV 解析结果：url 可用时 error 为 nil；否则 error 为可直接展示的失败原因。
    struct MVResolveResult {
        let url: URL?
        let error: String?
    }

    /// MV 清晰度候选：label 展示名，url 播放地址。
    struct MVQuality: Identifiable {
        let id: String
        let label: String
        let url: URL
    }

    /// 解析某支 MV 的全部可用清晰度（按 超清→高清→标清→流畅→低清 排序），取不到返回空。
    func mvQualityOptions(hash: String) async -> [MVQuality] {
        let key = Self.md5Hex("\(hash)kugoumvcloud")
        let query = "cmd=100&pid=6&ext=mp4&hash=\(hash)&quality=-1&key=\(key)&backupdomain=1"
        let manifestURLs = [
            URL(string: "https://trackermv.kugou.com/interface/index?\(query)"),
            URL(string: "http://trackermv.kugou.com/interface/index?\(query)"),
        ].compactMap { $0 }

        let qualityMeta: [(code: String, label: String)] = [
            ("sq", "超清"), ("hd", "高清"), ("sd", "标清"), ("rq", "流畅"), ("le", "低清"),
        ]
        for manifest in manifestURLs {
            let json: [String: Any]
            do {
                json = try await fetchJSON(url: manifest)
            } catch {
                Log.error("MV", "manifest \(manifest.scheme) 请求失败：\(error.localizedDescription)")
                continue
            }
            guard let mvdata = json["mvdata"] as? [String: Any] else { return [] }
            var options: [MVQuality] = []
            for meta in qualityMeta {
                guard let group = mvdata[meta.code] as? [String: Any] else { continue }
                var candidates: [String] = []
                if let down = Self.string(group["downurl"]) { candidates.append(down) }
                if let backups = group["backupdownurl"] as? [String] { candidates.append(contentsOf: backups) }
                if let first = candidates.compactMap({ URL(string: $0) }).first {
                    options.append(MVQuality(id: meta.code, label: meta.label, url: first))
                }
            }
            return options
        }
        return []
    }

    /// 取 MV 播放地址（trackermv，key = md5(hash + "kugoumvcloud")，无需设备签名/账号）。优先高清，依次降级。
    func mvVideoURL(hash: String) async -> MVResolveResult {
        let key = Self.md5Hex("\(hash)kugoumvcloud")
        let query = "cmd=100&pid=6&ext=mp4&hash=\(hash)&quality=-1&key=\(key)&backupdomain=1"
        // 先 https，失败再 http：部分网络/机型对明文 http 有限制，CDN 两种都放。
        let manifestURLs = [
            URL(string: "https://trackermv.kugou.com/interface/index?\(query)"),
            URL(string: "http://trackermv.kugou.com/interface/index?\(query)"),
        ].compactMap { $0 }

        var lastError: Error?
        for manifest in manifestURLs {
            let json: [String: Any]
            do {
                json = try await fetchJSON(url: manifest)
            } catch {
                lastError = error
                Log.error("MV", "manifest \(manifest.scheme) 请求失败：\(error.localizedDescription)")
                continue
            }
            // 鉴权失败 / 坏 key 等：接口直接回 errcode + error（如 Bad key）。
            if let errcode = Self.intValue(json["errcode"]), errcode != 0,
               let msg = Self.string(json["error"]) {
                Log.error("MV", "errcode=\(errcode) error=\(msg)")
                return MVResolveResult(url: nil, error: "解析失败：\(msg)")
            }
            guard let mvdata = json["mvdata"] as? [String: Any] else {
                return MVResolveResult(url: nil, error: "暂无可用 MV 源")
            }
            // 每组主地址 + 备用地址都作为候选，优先高清依次降级。
            for quality in ["hd", "sq", "sd", "rq", "le"] {
                guard let group = mvdata[quality] as? [String: Any] else { continue }
                var candidates: [String] = []
                if let down = Self.string(group["downurl"]) { candidates.append(down) }
                if let backups = group["backupdownurl"] as? [String] { candidates.append(contentsOf: backups) }
                for candidate in candidates {
                    if let video = URL(string: candidate) {
                        return MVResolveResult(url: video, error: nil)
                    }
                }
            }
            return MVResolveResult(url: nil, error: "暂无可用 MV 源")
        }
        if let lastError {
            return MVResolveResult(url: nil, error: "网络异常：\(lastError.localizedDescription)")
        }
        return MVResolveResult(url: nil, error: "暂无可用 MV 源")
    }

    /// CC_MD5 十六进制（小写）。直接用 CommonCrypto，避免自实现摘要在签名/鉴权接口上出偏差。
    private static func md5Hex(_ text: String) -> String {
        let data = Data(text.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = data.withUnsafeBytes { buf in
            CC_MD5(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func fetchJSON(url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        let (data, _) = try await session.data(for: request)
        let raw = String(decoding: data, as: UTF8.self)
        var candidates: [String] = [raw]
        if (try? JSONSerialization.jsonObject(with: data)) == nil {
            var s = raw
            s = s.replacingOccurrences(of: #"<!--[^>]*-->"#, with: "", options: .regularExpression)
            candidates.append(s)
        }
        for s in candidates {
            if let obj = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] { return obj }
        }
        throw KugouError.decoding
    }

    private static func mvItem(from dict: [String: Any], hashKey: String, titleKey: String, artistKey: String, coverKey: String, durationMs: Bool) -> MVItem? {
        guard let hash = string(dict[hashKey]), !hash.isEmpty else { return nil }
        let title = string(dict[titleKey]) ?? "MV"
        let artist = string(dict[artistKey]) ?? ""
        var cover = string(dict[coverKey])
        cover = cover?.replacingOccurrences(of: "{size}", with: "480")
        let rawDur = intValue(dict["duration"]) ?? 0
        let duration = durationMs ? rawDur / 1000 : rawDur
        let playCount = intValue(dict["playcount"]) ?? intValue(dict["historyheat"]) ?? 0
        return MVItem(id: hash,
                      hash: hash,
                      title: title,
                      artist: artist,
                      coverURL: cover.flatMap { URL(string: $0) },
                      duration: duration,
                      playCount: playCount)
    }

    // MARK: - 榜单

    /// 酷狗排行榜列表。
    func topLists() async -> [Playlist] {
        guard let json = try? await getJSON(path: "/rank/list?json=true",
                                            host: "https://m.kugou.com",
                                            params: [:],
                                            headers: [:]),
              let rank = json["rank"] as? [String: Any],
              let list = rank["list"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> Playlist? in
            let rankID = KugouClient.string(item["rankid"]) ?? KugouClient.string(item["id"]) ?? ""
            guard !rankID.isEmpty else { return nil }
            let name = KugouClient.string(item["rankname"]) ?? "榜单"
            // 实测字段是 img_9 下划线，不是 img9；写错会静默变成 nil，榜单全没封面
            var cover = KugouClient.string(item["img_9"])
                ?? KugouClient.string(item["img9"])
                ?? KugouClient.string(item["imgurl"])
            // 酷狗的封面地址带 {size} 占位
            if let raw = cover {
                cover = raw.replacingOccurrences(of: "{si}", with: "480")
                    .replacingOccurrences(of: "{size}", with: "480")
            }
            return Playlist(id: "kg-rank:\(rankID)",
                            name: name,
                            coverURL: cover.flatMap { URL(string: $0) },
                            // songcount 字段实际不存在，songinfo 只有 3 条推荐位——
                            // 之前拿 songinfo.count 当曲目数，结果所有榜单都显示「3 首」。
                            // 真实总数在榜单页的 global.total 里，由 rankTotal() 异步补。
                            trackCount: 0,
                            creatorName: "酷狗音乐",
                            source: .kugou,
                            kugouRankID: rankID,
                            updateFrequency: KugouClient.string(item["update_frequency"]) ?? "",
                            playCount: KugouClient.intValue(item["play_times"]) ?? 0)
        }
    }

    /// 🔴 2026-11-14：酷狗官方「新歌榜」真实新歌推荐（rankid=74534，每日更新）。
    /// 一次 `/rank/info` 请求返回 30 首，字段 `album_sizable_cover` 自带专辑封面
    /// （Song(kugouJSON:) 的 coverKeys 已收录），所以不用再逐个 album/info 补图。
    /// 榜单顺序就是官方推荐顺序，调用方不要再 shuffle。
    func newSongRecommendations(limit: Int = 28) async -> [Song] {
        guard let json = try? await getJSON(path: "/rank/info",
                                           host: "https://m.kugou.com",
                                           params: ["rankid": "74534",
                                                    "page": "1",
                                                    "json": "true"],
                                           headers: [:]),
              let songs = json["songs"] as? [String: Any],
              let list = songs["list"] as? [[String: Any]] else {
            Log.warn("榜单", "新歌榜 74534 请求失败或结构变化")
            return []
        }
        let result = Array(list.compactMap { Song(kugouJSON: $0) }.prefix(limit))
        Log.info("榜单", "新歌榜 74534 返回 \(list.count) 条 -> \(result.count) 首，"
                 + "带封面 \(result.filter { $0.artworkURL != nil }.count) 首")
        return result
    }

    /// 🔴 v3.0.28：抖音热歌推荐 —— 酷狗「短视频热歌榜」（rankid=52144，每日更新）。
    /// 与新歌榜同一套 `/rank/info` JSON 接口，一次请求拿真实榜单前若干首，自带封面。
    func douyinRecommendations(limit: Int = 28) async -> [Song] {
        guard let json = try? await getJSON(path: "/rank/info",
                                           host: "https://m.kugou.com",
                                           params: ["rankid": "52144",
                                                    "page": "1",
                                                    "json": "true"],
                                           headers: [:]),
              let songs = json["songs"] as? [String: Any],
              let list = songs["list"] as? [[String: Any]] else {
            Log.warn("榜单", "短视频热歌榜 52144 请求失败或结构变化")
            return []
        }
        let result = Array(list.compactMap { Song(kugouJSON: $0) }.prefix(limit))
        Log.info("榜单", "短视频热歌榜 52144 返回 \(list.count) 条 -> \(result.count) 首，"
                 + "带封面 \(result.filter { $0.artworkURL != nil }.count) 首")
        return result
    }

    // MARK: - 推荐歌单

    /// 网络歌单推荐。走 m.kugou.com/plist/index?json=true，
    /// 返回 user 精选歌单（specialid 歌单），每页 30 个，全库共 600 个。
    /// - Returns: (本页歌单, 全库总数)
    func recommendedPlaylists(page: Int = 1) async -> (playlists: [Playlist], total: Int) {
        guard let json = try? await getJSON(path: "/plist/index",
                                            host: "https://m.kugou.com",
                                            params: ["json": "true",
                                                     "page": String(page)],
                                            headers: [:]),
              let outer = json["plist"] as? [String: Any],
              let list = outer["list"] as? [String: Any],
              let infos = list["info"] as? [[String: Any]] else { return ([], 0) }

        let total = KugouClient.intValue(list["total"]) ?? 0
        let playlists = infos.compactMap { item -> Playlist? in
            guard let specialID = KugouClient.string(item["specialid"]), !specialID.isEmpty else { return nil }
            let name = KugouClient.string(item["specialname"]) ?? "精选歌单"
            var cover = KugouClient.string(item["imgurl"]) ?? ""
            if cover.hasPrefix("http://") { cover = "https://" + cover.dropFirst("http://".count) }
            cover = cover.replacingOccurrences(of: "{si}", with: "480")
                .replacingOccurrences(of: "{size}", with: "480")
            let count = KugouClient.intValue(item["songcount"]) ?? 0
            let creator = KugouClient.string(item["username"]) ?? "酷狗音乐"
            return Playlist(id: "kg-special:\(specialID)",
                            name: name,
                            coverURL: URL(string: cover),
                            trackCount: count,
                            creatorName: creator,
                            source: .kugou,
                            kugouRankID: nil,
                            updateFrequency: "")
        }
        return (playlists, total)
    }

    /// 歌单搜索（歌单页搜索框）。/api/v3/search/special，每页 30 个。
    /// 实测字段：data.info[] = specialid / specialname / imgurl({size} 模板) / songcount / nickname。
    func searchPlaylists(keyword: String, page: Int = 1) async -> (playlists: [Playlist], total: Int) {
        guard !keyword.isEmpty else { return ([], 0) }
        let hosts = ["http://mobilecdn.kugou.com",
                     "https://mobiles.kugou.com",
                     "http://mobiles.kugou.com"]
        for host in hosts {
            guard let json = try? await getJSON(path: "/api/v3/search/special",
                                                host: host,
                                                params: ["format": "json",
                                                         "keyword": keyword,
                                                         "page": String(page),
                                                         "pagesize": "30"],
                                                headers: [:]),
                  let data = json["data"] as? [String: Any],
                  let infos = data["info"] as? [[String: Any]] else { continue }

            let total = KugouClient.intValue(data["total"]) ?? 0
            let playlists = infos.compactMap { item -> Playlist? in
                guard let specialID = KugouClient.string(item["specialid"]), !specialID.isEmpty else { return nil }
                let name = KugouClient.string(item["specialname"]) ?? "歌单"
                var cover = KugouClient.string(item["imgurl"]) ?? ""
                cover = cover.replacingOccurrences(of: "{size}", with: "480")
                    .replacingOccurrences(of: "{si}", with: "480")
                if cover.hasPrefix("http://") { cover = "https://" + cover.dropFirst("http://".count) }
                let count = KugouClient.intValue(item["songcount"]) ?? 0
                let creator = KugouClient.string(item["nickname"]) ?? "酷狗音乐"
                // 🔴 v3.1.13：收藏歌单需要创建者 uid + 全局 id，搜索结果里直接带着。
                let creatorUID = KugouClient.intValue(item["suid"]) ?? 0
                let gid = KugouClient.string(item["gid"]) ?? ""
                return Playlist(id: "kg-special:\(specialID)",
                                name: name,
                                coverURL: URL(string: cover),
                                trackCount: count,
                                creatorName: creator,
                                source: .kugou,
                                kugouRankID: nil,
                                updateFrequency: "",
                                kugouCreatorUserID: creatorUID,
                                kugouGlobalCollectionID: gid)
            }
            if !playlists.isEmpty || total > 0 {
                Log.info("歌单", "搜索「\(keyword)」\(host) 第\(page)页 \(playlists.count)/\(total)")
                return (playlists, total)
            }
        }
        return ([], 0)
    }

    /// 🔴 v2.9.16：专辑搜索（搜索页「专辑」类型用）。
    /// mobiles.kugou.com `/api/v3/search/album`，解析 `data.info` 为 Album。
    func searchAlbums(keyword: String, page: Int = 1) async -> [Album] {
        guard !keyword.isEmpty else { return [] }
        let hosts = ["https://mobiles.kugou.com", "http://mobiles.kugou.com"]
        for host in hosts {
            guard let json = try? await getJSON(path: "/api/v3/search/album",
                                               host: host,
                                               params: ["format": "json",
                                                        "keyword": keyword,
                                                        "page": String(page),
                                                        "pagesize": "30",
                                                        "area_code": "1"],
                                               headers: ["User-Agent": searchUA,
                                                         "Referer": "https://www.kugou.com/"]),
                  let data = json["data"] as? [String: Any],
                  let infos = data["info"] as? [[String: Any]] else { continue }
            let albums = infos.compactMap { item -> Album? in
                guard let aid = KugouClient.string(item["albumid"]) ?? KugouClient.string(item["album_id"]),
                      !aid.isEmpty else { return nil }
                let name = KugouClient.string(item["albumname"]) ?? KugouClient.string(item["album_name"]) ?? "专辑"
                var cover = KugouClient.string(item["imgurl"]) ?? KugouClient.string(item["album_img"]) ?? ""
                cover = cover.replacingOccurrences(of: "{size}", with: "480")
                    .replacingOccurrences(of: "{si}", with: "480")
                if cover.hasPrefix("http://") { cover = "https://" + cover.dropFirst("http://".count) }
                let artist = KugouClient.string(item["singername"]) ?? KugouClient.string(item["author_name"]) ?? "酷狗音乐"
                return Album(id: "kg-album:\(aid)",
                             name: name,
                             artist: artist,
                             coverURL: URL(string: cover),
                             albumID: aid)
            }
            if !albums.isEmpty {
                Log.info("搜索", "专辑搜索「\(keyword)」\(host) 第\(page)页 \(albums.count) 张")
                return albums
            }
        }
        return []
    }

    /// 普通歌单（specialid）里的歌曲。
    ///
    /// 方案 1：mobilecdn `/api/v3/special/song`（JSON，翻页，PC 实测可用）
    /// 方案 2：m.kugou.com 移动端歌单页（HTTPS，iPhone 实测域名可达），
    ///         解析页面里的 dataobj 歌曲块（覆盖 96%+ 曲目）
    func specialSongs(specialID: String, limit: Int = 500) async throws -> [Song] {
        guard Int(specialID) != nil else { throw KugouError.badURL }

        // 🔴 v3.1.3：搜索页点进歌单会「卡死」——原因是这里要串行试 4 个主机 × 最多 25 页，
        //   再兜底抓 4 个网页版地址，任何一个超时（单请求 20s）叠起来就是几分钟，
        //   页面停在转圈、看起来像卡死。这里加总时限：JSON 阶段最多 12 秒，
        //   超过就直接放弃网页兜底，快速返回空数组让详情页显示错误提示。
        let started = Date()
        let jsonBudget: TimeInterval = 12
        let hardBudget: TimeInterval = 16

        // 方案 1：special/song JSON 翻页
        // mobiles.kugou.com 设备实测可达（搜索同主机）；mobilecdn 部分网络证书不匹配
        let hosts = ["https://mobiles.kugou.com",
                     "http://mobiles.kugou.com",
                     "http://mobilecdn.kugou.com",
                     "https://mobilecdn.kugou.com"]
        for host in hosts {
            guard Date().timeIntervalSince(started) < jsonBudget else { break }
            if let songs = try? await specialSongsJSON(specialID: specialID,
                                                       host: host, limit: limit),
               !songs.isEmpty {
                Log.info("歌单", "specialid=\(specialID) JSON \(host) 拿到 \(songs.count) 首")
                return songs
            }
        }

        // 方案 2：移动端歌单整页（只试一个地址，避免继续叠加等待）
        guard Date().timeIntervalSince(started) < hardBudget else {
            Log.warn("歌单", "specialid=\(specialID) 已超过 \(Int(hardBudget))s，跳过网页兜底")
            return []
        }
        Log.info("歌单", "specialid=\(specialID) JSON 全失败，改抓移动端整页")
        for url in ["https://m.kugou.com/plist/list/\(specialID)-1.html"] {
            guard Date().timeIntervalSince(started) < hardBudget else { break }
            guard let html = try? await getRaw(path: "",
                                               host: url,
                                               params: [:],
                                               headers: [:]) else { continue }
            let songs = Self.songs(fromSpecialMobileHTML: html)
            if !songs.isEmpty {
                Log.info("歌单", "specialid=\(specialID) 整页解析 \(songs.count) 首 via \(url)")
                return Array(songs.prefix(limit))
            } else {
                Log.info("歌单", "specialid=\(specialID) \(url) 页面解析为空")
            }
        }
        Log.warn("歌单", "specialid=\(specialID) 所有来源全部失败（JSON + 整页）")
        return []
    }

    /// special/song JSON 翻页。
    private func specialSongsJSON(specialID: String, host: String,
                                  limit: Int) async throws -> [Song] {
        var all: [Song] = []
        var page = 1
        var total = Int.max
        // 🔴 v3.1.3：单主机最多翻 15 页、最多等 8 秒，超时就带着已拿到的部分返回。
        let deadline = Date().addingTimeInterval(8)
        while all.count < min(limit, total) && page <= 15 {
            if Date() > deadline { break }
            do {
                let json = try await getJSON(path: "/api/v3/special/song",
                                             host: host,
                                             params: ["specialid": specialID,
                                                      "page": String(page),
                                                      "pagesize": "30"],
                                             headers: [:])
                guard let data = json["data"] as? [String: Any],
                      let rows = data["info"] as? [[String: Any]] else {
                    Log.warn("歌单", "specialid=\(specialID) 第 \(page) 页结构不对")
                    break
                }
                total = KugouClient.intValue(data["total"]) ?? total
                all.append(contentsOf: rows.compactMap { Song(kugouJSON: $0) })
                if rows.count < 30 { break }
                page += 1
            } catch {
                Log.warn("歌单", "specialid=\(specialID) JSON \(host) 第 \(page) 页失败：\(error.localizedDescription)")
                throw error
            }
        }
        return Array(all.prefix(limit))
    }

    // MARK: - 分享链接导入

    /// 解析酷狗分享链接 / 短链 / specialid，返回歌单 + 歌曲列表。
    ///
    /// 酷狗分享链接几种格式：
    ///   1. https://t.kugou.com/abc123 —— 短链，HEAD 重定向到真实歌单页
    ///   2. https://www.kugou.com/plist/list/12345.html —— 普通歌单 specialid=12345
    ///   3. https://www.kugou.com/yy/player/share/xxx.html —— 分享页
    ///   4. 纯数字 "12345" —— 直接就是 specialid
    ///   5. 纯字母数字 "abc123" —— 当短链 code 处理
    ///   6. 粘贴文本里有多个东西（比如 App 分享带描述）—— 抠出第一个 URL
    func extractFirstURL(from text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for m in matches {
            if let range = Range(m.range, in: text) {
                let candidate = String(text[range])
                // 只返回 kugou.com 开头的 URL，避免把纯文字链接误识别
                if candidate.lowercased().contains("kugou.com") || candidate.lowercased().hasPrefix("http") {
                    return candidate
                }
            }
        }
        return nil
    }

    func fetchPlaylistByCode(_ input: String) async throws -> (Playlist, [Song]) {
        // 从粘贴文本里抠第一个 URL（酷狗 App 分享出来的链接经常裹在一段文字里）
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KugouError.badURL }
        let extractedURL = extractFirstURL(from: trimmed) ?? trimmed
        Log.info("导入", "解析输入：\(trimmed) → 提取后：\(extractedURL)")

        // 先提取 specialid / rankID
        var specialID: String? = nil
        var rankID: String? = nil

        if let url = URL(string: extractedURL), extractedURL.contains("kugou.com") {
            // 完整 URL — 尝试从路径里抠 specialid 或 rankid
            let path = url.path
            Log.info("导入", "URL 路径：\(path)")
            // /plist/list/{specialid}-1.html 或 /plist/list/{specialid}.html
            if let range = path.range(of: "/plist/list/") {
                let rest = path[range.upperBound...]
                if let dash = rest.firstIndex(of: "-"), let dot = rest.firstIndex(of: ".") {
                    let candidate = String(rest[..<min(dash, dot)])
                    if Int(candidate) != nil {
                        specialID = candidate
                        Log.info("导入", "识别为歌单 specialid=\(specialID!)")
                    } else {
                        Log.warn("导入", "plist/list 路径下抠不出数字 specialid：\(candidate)")
                    }
                } else {
                    Log.warn("导入", "plist/list 路径格式异常：\(path)")
                }
            } else if path.contains("/yy/rank/") || path.contains("/rank/") {
                // 榜单链接 /yy/rank/home/1-{rankid}.html
                let pattern = "/home/\\d+-(\\d+)"
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
                   let r = Range(match.range(at: 1), in: path) {
                    rankID = String(path[r])
                    Log.info("导入", "识别为榜单 rankid=\(rankID!)")
                } else {
                    Log.warn("导入", "榜单路径正则没匹配上：\(path)")
                }
            } else if extractedURL.contains("t.kugou.com") {
                // 短链 — GET 让 URLSession 自动跟随重定向，读最终 response.url
                let config = URLSessionConfiguration.default
                config.httpMaximumConnectionsPerHost = 1
                let session = URLSession(configuration: config)
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse,
                   let finalURL = http.url {
                    Log.info("导入", "短链 GET 重定向到 \(finalURL.absoluteString)")
                    return try await fetchPlaylistByCode(finalURL.absoluteString) // 递归解析真实 URL
                }
                Log.warn("导入", "短链 GET 没拿到重定向 URL")
            } else {
                Log.warn("导入", "不认识的 kugou.com 路径：\(path)")
            }
        } else if Int(extractedURL) != nil {
            // 纯数字 → specialid
            specialID = extractedURL
            Log.info("导入", "纯数字识别为 specialid=\(specialID!)")
        } else {
            // 纯字母数字 → 当短链 code 处理
            let guessed = "https://t.kugou.com/\(extractedURL)"
            Log.info("导入", "纯字母数字 → 尝试短链 \(guessed)")
            return try await fetchPlaylistByCode(guessed)
        }

        // 根据 specialID / rankID 加载
        if let specialID {
            let songs = try await specialSongs(specialID: specialID)

            // 关键：空结果时主动检测歌单是否真的存在
            // 精选歌单（如 8393346）API 有数据 → 正常
            // 用户歌单（如 40551393）→ API 返回 total:0
            //   1) special/info 返回 data:null → 歌单不存在/已删
            //   2) special/info 有 data → 歌单存在但是私有（需要登录）
            if songs.isEmpty {
                let infoJSON = try? await getJSON(path: "/api/v3/special/info",
                                                  host: "https://mobiles.kugou.com",
                                                  params: ["specialid": specialID],
                                                  headers: [:])
                let infoExists = infoJSON?["data"] as? [String: Any] != nil
                if infoExists {
                    throw KugouError.playlistEmpty(specialID)
                } else {
                    throw KugouError.playlistNotFound(specialID)
                }
            }

            var cover = ""
            let name: String
            if let json = try? await getJSON(path: "/api/v3/special/info",
                                             host: "https://mobiles.kugou.com",
                                             params: ["specialid": specialID],
                                             headers: [:]),
               let info = json["data"] as? [String: Any] {
                name = KugouClient.string(info["specialname"]) ?? "导入歌单"
                cover = KugouClient.string(info["imgurl"]) ?? ""
            } else {
                name = "导入歌单 #\(specialID)"
            }
            if cover.hasPrefix("http://") { cover = "https://" + cover.dropFirst("http://".count) }
            let playlist = Playlist(id: "kg-special:\(specialID)",
                                    name: name,
                                    coverURL: URL(string: cover.isEmpty ? "" : cover),
                                    trackCount: songs.count,
                                    creatorName: "酷狗导入",
                                    source: .kugou,
                                    kugouRankID: nil,
                                    updateFrequency: "")
            Log.info("导入", "歌单 \(specialID) 导入成功：\(name) \(songs.count) 首")
            return (playlist, songs)
        } else if let rankID {
            let songs = try await rankSongs(rankID: rankID, limit: 1000)
            let name = "酷狗榜单 #\(rankID)"
            let playlist = Playlist(id: "kg-rank:\(rankID)",
                                    name: name,
                                    coverURL: nil,
                                    trackCount: songs.count,
                                    creatorName: "酷狗导入",
                                    source: .kugou,
                                    kugouRankID: rankID,
                                    updateFrequency: "")
            Log.info("导入", "榜单 \(rankID) 导入成功：\(songs.count) 首")
            return (playlist, songs)
        } else {
            throw KugouError.badURL
        }
    }

    /// 热门歌手列表（按热度）。
    ///
    /// 方案 1：mobilecdn `/api/v3/singer/list?sort=1`（JSON，含粉丝数头像）
    /// 方案 2：www.kugou.com 歌手索引页（HTTPS，设备可达）
    /// 热门歌手列表（按热度，前 `count` 位）。
    ///
    /// 现在叠在单页接口 `hotArtistsPage` 之上：循环翻页直到凑够 `count` 位，
    /// 或某页返回不足一页（到底）。
    func hotArtists(count: Int = 20) async -> [Artist] {
        var result: [Artist] = []
        var seen = Set<String>()
        var page = 1
        while result.count < count {
            let batch = await hotArtistsPage(page: page, perPage: 20)
            guard !batch.isEmpty else { break }
            for a in batch where !seen.contains(a.id) {
                seen.insert(a.id)
                result.append(a)
                if result.count >= count { break }
            }
            if batch.count < 20 { break }
            page += 1
        }
        if result.isEmpty {
            // 方案 2：www 歌手索引页兜底（仅整页取一次）
            if let html = try? await getRaw(path: "/yy/singer/index/1-all-1.html",
                                            host: "https://www.kugou.com",
                                            params: [:],
                                            headers: [:]) {
                let artists = Self.artists(fromSingerIndexHTML: html)
                Log.info("歌手", "热门歌手整页解析 \(artists.count) 位")
                return artists
            }
        } else {
            Log.info("歌手", "热门歌手 JSON 累计 \(result.count) 位")
        }
        return result
    }

    /// 热门歌手单页（默认 20 条）。跨多个 host 尝试；空数组表示本页无数据 / 已到底。
    /// 给「更多」页做无限下拉刷新用。
    func hotArtistsPage(page: Int, perPage: Int = 20) async -> [Artist] {
        for host in ["https://mobiles.kugou.com",
                     "http://mobiles.kugou.com",
                     "http://mobilecdn.kugou.com",
                     "https://mobilecdn.kugou.com"] {
            if let artists = try? await hotArtistsJSON(host: host, page: page, perPage: perPage),
               !artists.isEmpty {
                Log.info("歌手", "热门歌手单页 \(host) page=\(page) \(artists.count) 位")
                return artists
            }
        }
        return []
    }

    private func hotArtistsJSON(host: String, page: Int, perPage: Int) async throws -> [Artist] {
        let json = try await getJSON(path: "/api/v3/singer/list",
                                     host: host,
                                     params: ["clientver": "9108",
                                              "page": String(page),
                                              "pagesize": String(perPage),
                                              "sort": "1",
                                              "category": "0"],
                                     headers: [:])
        guard let data = json["data"] as? [String: Any],
              let rows = data["info"] as? [[String: Any]] else { return [] }
        var result: [Artist] = []
        var seen = Set<String>()
        for row in rows {
            guard let id = KugouClient.string(row["singerid"]),
                  let name = KugouClient.string(row["singername"]),
                  !seen.contains(id) else { continue }
            seen.insert(id)
            var cover = KugouClient.string(row["imgurl"]) ?? ""
            // singer/list 的 imgurl 是模板：http://singerimg.kugou.com/uploadpic/softhead/{size}/xxx.jpg
            // {size} 需要换成实际尺寸（200 足够手机上圆形头像用）
            if cover.contains("{size}") { cover = cover.replacingOccurrences(of: "{size}", with: "200") }
            if cover.hasPrefix("http://") {
                cover = "https://" + cover.dropFirst("http://".count)
            }
            let fans = KugouClient.intValue(row["fanscount"]) ?? 0
            result.append(Artist(id: id, name: name,
                                 coverURL: URL(string: cover),
                                 fansCount: fans))
        }
        return result
    }

    /// 榜单的真实曲目总数。
    ///
    /// 榜单列表接口里没有 songcount，songinfo 只有 3 条推荐位，不能当曲目数用。
    /// 真实总数在榜单页的 `global.total` 里（TOP500 是 500，其余榜单多为 100）。
    /// 取不到就返回 nil，让界面显示「—」而不是一个错的数字。
    func rankTotal(rankID: String) async -> Int? {
        guard let numericID = Int(rankID), numericID > 0 else { return nil }
        do {
            let html = try await getRaw(path: "/yy/rank/home/1-\(numericID).html",
                                        host: "https://www.kugou.com",
                                        params: [:],
                                        headers: [:])
            // 形如 total: '500'
            guard let range = html.range(of: "total:\\s*'") else { return nil }
            let rest = html[range.upperBound...]
            guard let end = rest.firstIndex(of: "'") else { return nil }
            let digits = rest[rest.startIndex..<end]
            guard let total = Int(digits), total > 0 else { return nil }
            Log.info("榜单", "rankid=\(numericID) 真实曲目数 \(total)")
            return total
        } catch {
            Log.warn("榜单", "rankid=\(numericID) 取曲目数失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 榜单里的歌曲。
    ///
    /// 榜单页（`www.kugou.com/yy/rank/home/1-<rankid>.html`）把曲目塞在
    /// `global.features = [...]` 这个 JS 数组里，取歌只能从这儿抠。
    /// 注意 URL 用的是 `rankid` 而不是 `id`，用错会返回 "You need get the right classid!"。
    func rankSongs(rankID: String, limit: Int = 50) async throws -> [Song] {
        guard let numericID = Int(rankID), numericID > 0 else { throw KugouError.badURL }
        // 酷狗榜单每页固定 22 首（日志里 TOP500 也是每页 22 首），
        // 翻到每页返回空或 rows.count < 22 就停。
        var allRows: [[String: Any]] = []
        var page = 1
        let maxPages = 25 // 安全上限：TOP500 翻 23 页，其他榜单远少于此
        while allRows.count < limit && page <= maxPages {
            let urlPath = "/yy/rank/home/\(page)-\(numericID).html"
            let html: String
            do {
                html = try await getRaw(path: urlPath,
                                        host: "https://www.kugou.com",
                                        params: [:],
                                        headers: [:])
            } catch {
                Log.warn("榜单", "rankid=\(numericID) 翻到第 \(page) 页失败：\(error.localizedDescription)")
                break
            }
            guard let rows = Self.javascriptArray(named: "global.features", in: html), !rows.isEmpty else {
                Log.info("榜单", "rankid=\(numericID) 第 \(page) 页返回空，停止翻页")
                break
            }
            allRows.append(contentsOf: rows)
            if rows.count < 22 { break } // 最后一页不满，停止
            page += 1
        }
        let songs = Array(allRows.compactMap { Song(kugouJSON: $0) }.prefix(limit))
        Log.info("榜单", "rankid=\(numericID) 解析到 \(allRows.count) 条记录（翻了 \(page-1) 页） -> \(songs.count) 首歌")
        if songs.isEmpty {
            Log.error("榜单", "rankid=\(numericID) 有 \(allRows.count) 条记录但一首歌都没解析出来，字段名可能又变了")
        }
        return songs
    }

    /// 从 HTML 里取出 `name = [...]` 形式的 JS 数组，括号配平扫描。
    ///
    /// 扫描时跳过字符串字面量，避免歌名里的 `[` `]` 把括号计数带偏。
    /// 注意起始位置要用 `name = [` 里那个开括号本身：如果从 upperBound 之后
    /// 再找 `[`，会跳过整段数组内容、落到页面别处的方括号上，切出垃圾。
    static func javascriptArray(named name: String, in html: String) -> [[String: Any]]? {
        guard let marker = html.range(of: "\(name) = [") else { return nil }
        let start = html.index(before: marker.upperBound)

        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < html.endIndex {
            let ch = html[index]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "[" { depth += 1 }
                else if ch == "]" {
                    depth -= 1
                    if depth == 0 {
                        let slice = String(html[start...index])
                        return try? JSONSerialization.jsonObject(with: Data(slice.utf8)) as? [[String: Any]]
                    }
                }
            }
            index = html.index(after: index)
        }
        return nil
    }

    // MARK: 移动端页面解析（整页兜底方案）

    /// 从 m.kugou.com 移动端歌单页解析歌曲。
    ///
    /// 页面里每首歌（以及每组播放块）以 `dataobj='[...]'` 属性内嵌 HTML 实体
    /// 编码的 JSON。解码后括号配平扫描，去重输出。
    static func songs(fromSpecialMobileHTML html: String) -> [Song] {
        let decoded = html
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")

        var songs: [Song] = []
        var seen = Set<String>()
        let marker = "dataobj='"
        var searchFrom = decoded.startIndex
        while let blockRange = decoded.range(of: marker, range: searchFrom..<decoded.endIndex),
              let arrayEnd = endOfJSONArray(in: decoded, from: blockRange.upperBound) {
            let jsonText = String(decoded[blockRange.upperBound..<arrayEnd])
            if let rows = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [[String: Any]] {
                for row in rows {
                    if let song = Song(kugouJSON: row), !seen.contains(song.id) {
                        seen.insert(song.id)
                        songs.append(song)
                    }
                }
            }
            searchFrom = arrayEnd
        }
        return songs
    }

    /// 从 `[` 开始（或之前）括号配平扫描，返回闭 `]` 的后一个位置。
    /// 跳过双引号字符串与反斜杠转义。
    private static func endOfJSONArray(in text: String, from start: String.Index) -> String.Index? {
        guard let bracket = text.range(of: "[", range: start..<text.endIndex) else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = bracket.lowerBound
        while index < text.endIndex {
            let ch = text[index]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "[" { depth += 1 }
                else if ch == "]" {
                    depth -= 1
                    if depth == 0 { return text.index(after: index) }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// 从 www.kugou.com 歌手索引页解析热门歌手：
    /// `<a title="周杰伦" class='pic' href=".../singer/info/<id>/"><img ... _src='<头像>' />`
    static func artists(fromSingerIndexHTML html: String) -> [Artist] {
        let pattern = #"(?s)<a\s+title="([^"]+)"\s+class='pic'[^>]*href="[^"]*singer/info/([^"/]+)/"[^>]*>.*?_src='([^']*)'"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var artists: [Artist] = []
        var seen = Set<String>()
        regex.enumerateMatches(in: html, range: range) { match, _, _ in
            guard let match,
                  match.numberOfRanges >= 3,
                  let nameR = Range(match.range(at: 1), in: html),
                  let idR = Range(match.range(at: 2), in: html) else { return }
            let name = String(html[nameR])
            let id = String(html[idR])
            guard !seen.contains(id) else { return }
            seen.insert(id)
            var cover: URL?
            if match.numberOfRanges >= 4, let imgR = Range(match.range(at: 3), in: html) {
                var raw = String(html[imgR])
                if raw.hasPrefix("http://") {
                    raw = "https://" + raw.dropFirst("http://".count)
                }
                cover = URL(string: raw)
            }
            artists.append(Artist(id: id, name: name, coverURL: cover))
        }
        return artists
    }

    private func getJSON(path: String,
                         host: String,
                         params: [String: String],
                         headers: [String: String]) async throws -> [String: Any] {
        let raw = try await getRaw(path: path, host: host, params: params, headers: headers)
        // 酷狗在 /api/v3/search/song 等接口前面塞 <!--KG_TAG_RES_START--> 注释，
        // JSONSerialization 直接炸。先 try 原样 parse，失败再暴力清掉所有 HTML 注释前缀。
        var candidates: [String] = [raw]
        if (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) == nil {
            // 清掉 <!--...--> 前缀（可能多个），直到 parse 成功
            var s = raw
            var tried = Set<String>()
            tried.insert(s)
            for _ in 0..<5 {
                // 干掉所有 <!--...--> 注释（不管在开头还是中间）
                s = s.replacingOccurrences(of: #"<!--[^>]*-->"#, with: "", options: .regularExpression)
                if tried.contains(s) { break }
                tried.insert(s)
                candidates.append(s)
                // 也试一下只保留第一个 { 之后的部分
                if let idx = s.range(of: "{")?.lowerBound {
                    let fromBrace = String(s[idx...])
                    if !tried.contains(fromBrace) {
                        tried.insert(fromBrace)
                        candidates.append(fromBrace)
                    }
                }
            }
        }

        for s in candidates {
            if let obj = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] {
                return obj
            }
        }
        Log.error("网络", "JSON 解析失败，前 200 字符：\(String(raw.prefix(200)))")
        Log.error("网络", "字节数=\(raw.utf8.count) hasBOM=\(raw.first == "\u{FEFF}")")
        throw KugouError.decoding
    }

    private func getRaw(path: String,
                        host: String,
                        params: [String: String],
                        headers: [String: String]) async throws -> String {
        var components = URLComponents(string: host + path)
        if !params.isEmpty {
            components?.queryItems = params
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw KugouError.badURL }

        var request = URLRequest(url: url)
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-Hans-CN;q=1", forHTTPHeaderField: "Accept-Language")
        if headers["User-Agent"] == nil {
            request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if host.contains("kugou.com") && !path.contains("rank") && !path.isEmpty {
            request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        }

        let started = Date()
        let (data, response) = try await session.data(for: request)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        Log.info("网络", "GET \(url.absoluteString) -> \(status) / \(data.count) 字节 / \(elapsed)ms")
        guard (200...299).contains(status) else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            Log.error("网络", "HTTP \(status) \(url.absoluteString) 响应开头: \(preview)")
            throw KugouError.httpStatus(status)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 🔴 gateway.kugou.com 接口专用 GET 请求 —— Beans gatewayRequest 默认 GET！
    /// params 拼 URL query（和 login-user.kugou.com 一样），自动加风控 headers
    private func gatewayGetRaw(path: String,
                                params: [String: String],
                                headers extra: [String: String] = [:]) async throws -> String {
        // URL query 拼接
        let query = params.keys.sorted().map { k in
            "\(k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)=\((params[k] ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)"
        }.joined(separator: "&")
        let url = URL(string: "https://gateway.kugou.com\(path)?\(query)")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        // 🔴 Cookie header
        let cookie = KugouAuth.shared.cookieHeader
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        // 🔴 风控指纹 headers（Beans gatewayRequest 固定注入）
        request.setValue(dfid, forHTTPHeaderField: "dfid")
        request.setValue(mid, forHTTPHeaderField: "mid")
        request.setValue(params["clienttime"] ?? "\(Int(Date().timeIntervalSince1970))", forHTTPHeaderField: "clienttime")
        request.setValue("101", forHTTPHeaderField: "kg-rc")
        request.setValue(Data(browserUA.utf8).md5Hex(), forHTTPHeaderField: "kg-thash")

        for (k, v) in extra { request.setValue(v, forHTTPHeaderField: k) }

        let started = Date()
        let (data, response) = try await session.data(for: request)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        Log.info("网络", "GET \(path)?... params=\(params.count) -> \(status) / \(data.count)B / \(elapsed)ms")
        guard (200...299).contains(status) else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            Log.error("网络", "GET HTTP \(status): \(preview)")
            throw KugouError.httpStatus(status)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 酷狗有些接口用 JSONP 包裹。
    static func extractJSONP(_ raw: String) -> [String: Any]? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}") else { return nil }
        let slice = String(raw[start...end])
        return try? JSONSerialization.jsonObject(with: Data(slice.utf8)) as? [String: Any]
    }

    static func string(_ raw: Any?) -> String? {
        if let value = raw as? String, !value.isEmpty { return value }
        if let value = raw as? Int { return String(value) }
        if let value = raw as? NSNumber { return value.stringValue }
        return nil
    }

    static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let text = raw as? String { return Int(text) }
        return nil
    }

    /// 🔴 递归全树搜索字段（大小写不敏感，按 names 优先级取第一个命中的非空值）。
    ///
    /// 酷狗登录响应的用户字段（头像/昵称）**位置和命名都不固定** ——
    /// 精确路径（["avatar"] / ["data","avatar"]）经常全落空。
    /// Beans（能正常显示头像的参考实现）就是用这种全树搜索兜底的（deepValue），
    /// 1:1 照搬：先在本层按优先级找名字，找不到再往下钻。
    static func deepSearchString(_ obj: Any, names: [String]) -> String {
        let wanted = names.map { $0.lowercased() }
        func walk(_ value: Any) -> String? {
            if let dict = value as? [String: Any] {
                // 本层先按优先级逐个名字找（字典遍历无序，不能一次 where 全比）
                for name in wanted {
                    for (key, child) in dict where key.lowercased() == name {
                        if let s = string(child), !s.isEmpty { return s }
                    }
                }
                // 本层没有 → 深入子节点
                for child in dict.values {
                    if let found = walk(child) { return found }
                }
            } else if let array = value as? [Any] {
                for child in array {
                    if let found = walk(child) { return found }
                }
            }
            return nil
        }
        return walk(obj) ?? ""
    }

    /// 把搜到的"可能是头像"的值规范成可加载的 https URL；不是 URL 返回空串。
    /// （防止把二维码 base64 之类的杂值误当头像。）
    static func normalizeAvatarURL(_ raw: String) -> String {
        if raw.hasPrefix("https://") || raw.hasPrefix("http://") { return raw }
        if raw.hasPrefix("//") { return "https:" + raw }
        return ""
    }

    // MARK: - 酷狗扫码登录 API

    private let loginBase = "https://login-user.kugou.com"
    // 🔴 必须用 Beans 的 appid，1005/20308 拉不到二维码
    private let qrAppid = "1001"
    private let qrSrcAppid = "2919"

    struct QRLogin {
        let key: String
        let url: String
        let qrcodeImg: UIImage?
    }

    enum QRState: Equatable {
        case waiting       // 等待扫码
        case scanned       // 已扫码等确认
        case expired       // 二维码过期
        case success(String) // 成功，参数=昵称
        case error(String)  // 错误信息
    }

    /// 生成登录二维码的 key 和扫码 URL（完全照搬 Beans KugouMusicAPI.gatewayRequest 逻辑）
    func qrKey() async throws -> QRLogin {
        let clienttime = "\(Int(Date().timeIntervalSince1970))"
        // 🔴 qrcode_txt 里用 Android gateway appid=3116（照搬 Beans，常量 appid=3116，不是 1005）
        // 结尾带 & 是因为后面可能还要拼参数，纯复制 Beans 行为
        let qrcodeText = "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=\(gatewayAppID)&"

        // baseParams + 覆盖参数（和 Beans gatewayRequest 完全一致）
        var final: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": qrAppid,       // ← 业务参数用 1001（Beans qrAppid）
            "clientver": gatewayClientVer, // ← 11440（baseParams 默认，照搬 Beans）
            "clienttime": clienttime,
            "type": "1",
            "plat": "4",
            "qrcode_txt": qrcodeText,
            "srcappid": qrSrcAppid,
        ]
        final["signature"] = webSign(final)

        Log.info("酷狗登录", "qrKey 请求 appid=\(qrAppid) clienttime=\(clienttime)")
        let raw = try await getRaw(path: "/v2/qrcode",
                                    host: loginBase,
                                    params: final,
                                    headers: [
                                        "User-Agent": browserUA,
                                        "x-router": "login-user.kugou.com",
                                    ])
        let json = Self.extractJSONP(raw) ?? (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
        Log.info("酷狗登录", "qrKey 响应 raw=\(String(raw.prefix(400)))")

        // 🔴 酷狗返回格式：
        // {"status":1,"error_code":0,"data":{"qrcode":"2218895...(key)", "qrcode_img":"data:image/png;base64,..."}}
        // qrcode 就是 key 字符串，不是嵌套对象！之前错误地用 ["qrcode","key"] 路径
        let key = Self.deepString(json, path: ["data", "qrcode"]) ?? ""

        // 顺便提取 base64 图片 —— API 直接给了，省掉 CIFilter
        var qrImg: UIImage? = nil
        if let b64 = Self.deepString(json, path: ["data", "qrcode_img"]),
           let data = Self.decodeBase64Image(b64) {
            qrImg = UIImage(data: data)
            Log.info("酷狗登录", "qrKey 解析：用 API 返回的 qrcode_img 解码成功")
        }

        guard !key.isEmpty else {
            let err = Self.deepInt(json, path: ["error_code"]) ?? -1
            let msg = Self.deepString(json, path: ["error_msg"]) ?? Self.deepString(json, path: ["message"]) ?? ""
            Log.error("酷狗登录", "qrKey 解析失败 error_code=\(err) msg=\(msg) json=\(json)")
            throw KugouError.parse("二维码生成失败 (error_code=\(err))")
        }
        let url = "https://h5.kugou.com/apps/loginQRCode/html/index.html?qrcode=\(Self.urlEncode(key))"
        Log.info("酷狗登录", "QR key=\(key.prefix(12))...")
        return QRLogin(key: key, url: url, qrcodeImg: qrImg)
    }

    /// 解码酷狗返回的 data:image/png;base64,xxx 格式
    static func decodeBase64Image(_ b64: String) -> Data? {
        let clean = b64.replacingOccurrences(of: "data:image/png;base64,", with: "")
            .replacingOccurrences(of: "data:image/jpeg;base64,", with: "")
        return Data(base64Encoded: clean)
    }

    /// 轮询二维码扫描状态（完全照搬 Beans —— pollQR 用 Android gateway appid=3116/clientver=11440，
    /// 这样签发的 token 才能用于同域的 get_all_list/registerDevice，否则云歌单接口返回 20017）
    func pollQR(key: String) async throws -> QRState {
        let clienttime = "\(Int(Date().timeIntervalSince1970))"
        var final: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,   // ← 3116（Beans 常量 appid），决定 token 签发域
            "clientver": gatewayClientVer, // ← 11440
            "clienttime": clienttime,
            "plat": "4",
            "srcappid": qrSrcAppid,
            "qrcode": key,
        ]
        final["signature"] = webSign(final)

        let raw = try await getRaw(path: "/v2/get_userinfo_qrcode",
                                    host: loginBase,
                                    params: final,
                                    headers: [
                                        "User-Agent": browserUA,
                                        "x-router": "login-user.kugou.com",
                                    ])
        let json = Self.extractJSONP(raw) ?? (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
        // 🔴 800 字符：要能完整看到头像/昵称字段（300 经常被截在中间）
        Log.info("酷狗登录", "pollQR 响应 raw=\(String(raw.prefix(800)))")

        let status = Self.deepInt(json, path: ["status"]) ?? Self.deepInt(json, path: ["data", "status"]) ?? 0
        let token = Self.deepString(json, path: ["token"]) ?? Self.deepString(json, path: ["user_token"]) ?? Self.deepString(json, path: ["data", "token"]) ?? ""
        let userId = Self.deepString(json, path: ["userid"]) ?? Self.deepString(json, path: ["data", "userid"]) ?? ""

        switch status {
        case 3: return .expired
        case 2: return .scanned
        default: break
        }
        guard !token.isEmpty, !userId.isEmpty else {
            return .waiting
        }

        let nick = Self.deepString(json, path: ["nickname"]) ?? Self.deepString(json, path: ["data", "nickname"]) ?? ""
        // 🔴 头像：之前只在 ["avatar"] / ["data","avatar"] 两条精确路径找，全落空。
        // 酷狗这个接口的头像字段名/位置不固定（avatar/pic/headpic/user_pic/userpic/img），
        // Beans 用递归全树搜索兜底 —— 照搬。搜到后只认 http(s)/协议相对地址，
        // 防止把别的杂值（比如 base64）误存成头像。
        let avatarRaw = Self.deepSearchString(json, names: ["avatar", "pic", "headpic", "user_pic", "userpic", "img"])
        let avatar = Self.normalizeAvatarURL(avatarRaw)
        if avatar.isEmpty, !avatarRaw.isEmpty {
            Log.info("酷狗登录", "搜到疑似头像字段但不是 URL：\(avatarRaw.prefix(80))")
        }
        let vip = Self.deepInt(json, path: ["vip_type"]) ?? Self.deepInt(json, path: ["data", "vip_type"]) ?? 0

        KugouAuth.shared.saveLogin(userId: userId, token: token, nickname: nick, avatar: avatar, vipType: vip)
        // 🔴 登录响应里没给头像 → 走 usercenter 的 get_my_info 补拉（异步，不阻塞登录流程）
        if avatar.isEmpty {
            Task { await fetchMyInfo() }
        }
        let displayName = nick.isEmpty ? "酷狗音乐用户 \(userId)" : nick
        Log.info("酷狗登录", "成功 user=\(displayName)")
        // 🔴 登录成功立即注册设备风控（拿真实 dfid），否则 gateway 歌单 20017
        Task { await registerDevice() }
        return .success(displayName)
    }

    /// 🔴 拉取酷狗账号资料（头像兜底）。
    ///
    /// 二维码登录响应经常不含头像字段；已登录的存量用户也不会重新扫码 ——
    /// 这两类人都需要走 usercenter 主动补拉一次。
    /// 接口照搬 KuGouMusicApi user_detail 模块：
    /// `POST gateway.kugou.com/v3/get_my_info`（x-router: usercenter.kugou.com），
    /// body = {visit_time, usertype:1, p, userid}，其中
    /// p = 零填充裸 RSA(JSON{token, clienttime}) 的十六进制大写。
    /// 失败只记日志，不影响任何现有功能。
    @discardableResult
    func fetchMyInfo() async -> Bool {
        let auth = KugouAuth.shared
        guard auth.isLoggedIn, !auth.needsRelogin else { return false }
        guard let userIdNum = Int(auth.userId) else { return false }
        let token = auth.token
        let clienttime = Int(Date().timeIntervalSince1970)

        // 🔴 p 参数：JSON 键序必须和 KuGouMusicApi 的 JSON.stringify({token, clienttime})
        // 完全一致（token 在前）—— 裸 RSA 加密的是字节序列，键序变了密文就对不上。
        // token 是酷狗签发的字母数字串，这里的转义只是保险。
        let escapedToken = token
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let pPlain = "{\"token\":\"\(escapedToken)\",\"clienttime\":\(clienttime)}"
        guard let p = Self.rsaRawEncryptHex(Data(pPlain.utf8)) else {
            Log.info("酷狗", "get_my_info：RSA 加密失败")
            return false
        }

        let dataBody: [String: Any] = [
            "visit_time": clienttime,
            "usertype": 1,
            "p": p,
            "userid": userIdNum,
        ]
        // 🔴 和 Beans gatewayRequest 一样：不要 .sortedKeys
        let bodyData = (try? JSONSerialization.data(withJSONObject: dataBody)) ?? Data()
        let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""

        var final: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": "\(clienttime)",
            "plat": "1",
            "token": token,
            "userid": auth.userId,
        ]
        final["signature"] = androidSign(final, data: bodyStr)

        var comps = URLComponents(string: "https://gateway.kugou.com/v3/get_my_info")!
        comps.queryItems = final.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
        request.setValue("usercenter.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(dfid, forHTTPHeaderField: "dfid")
        request.setValue(mid, forHTTPHeaderField: "mid")
        request.setValue("\(clienttime)", forHTTPHeaderField: "clienttime")
        let cookie = auth.cookieHeader
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        do {
            let (data, resp) = try await session.data(for: request)
            let raw = String(data: data, encoding: .utf8) ?? ""
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            Log.info("酷狗", "get_my_info HTTP=\(code)/\(raw.count)B raw=\(String(raw.prefix(500)))")
            guard (200...299).contains(code) else { return false }

            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let picRaw = Self.deepSearchString(json, names: ["pic", "avatar", "headpic", "user_pic", "userpic", "img"])
            let avatar = Self.normalizeAvatarURL(picRaw)
            guard !avatar.isEmpty else {
                Log.info("酷狗", "get_my_info：响应里没有可用头像字段")
                return false
            }
            KugouAuth.shared.updateAvatar(avatar)
            return true
        } catch {
            Log.error("酷狗", "get_my_info 请求失败：\(error.localizedDescription)")
            return false
        }
    }

    /// 🔴 2026-11-13：酷狗官方「每日推荐」——与酷狗 App 每日推荐同一份真实数据。
    ///    `/everyday_song_recommend` 实测**未登录也返回当天 30 首**，所以不再设登录门槛
    ///    （旧版未登录直接 nil → 回退 TOP500，结果和「猜你喜欢」内容撞车/变成假数据）。
    ///    调用失败 / 返回空 → nil，由调用方回退 TOP500。
    func dailyRecommendSongs(limit: Int = 30) async -> [Song]? {
        return await everydayRecommendSongs(limit: limit)
    }

    /// 🔴 2026-11-11：酷狗真实推荐歌曲（gateway POST `/everyday_song_recommend`，
    /// x-router: `everydayrec.service.kugou.com`，Android 签名）。
    /// 实测**未登录也能返回** `data.song_list` 30 首（song_list_size = 30），
    /// 字段 hash / songname / author_name / sizable_cover / album_id / album_audio_id。
    /// 「猜你喜欢」用它拿到酷狗真实歌曲，数量与酷狗一致（30 首）。
    func everydayRecommendSongs(limit: Int = 30) async -> [Song]? {
        let auth = KugouAuth.shared
        let clienttime = "\(Int(Date().timeIntervalSince1970))"
        var params: [String: String] = [
            "dfid": auth.dfid,
            "mid": auth.mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "plat": "1",
            "platform": "ios",
            "token": auth.token,
            "userid": auth.userId,
        ]
        let bodyStr = ""
        params["signature"] = androidSign(params, data: bodyStr)

        var comps = URLComponents(string: "https://gateway.kugou.com/everyday_song_recommend")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyStr.data(using: .utf8)
        request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
        request.setValue("everydayrec.service.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue(Data(gatewayUA.utf8).md5Hex(), forHTTPHeaderField: "kg-thash")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(auth.dfid, forHTTPHeaderField: "dfid")
        request.setValue(auth.mid, forHTTPHeaderField: "mid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        let cookie = auth.cookieHeader
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        do {
            let (data, resp) = try await session.data(for: request)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else {
                Log.error("酷狗", "每日推荐 HTTP=\(code)")
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                Log.error("酷狗", "每日推荐 响应不是 JSON")
                return nil
            }
            let rows = Self.extractSongDicts(from: json)
            let songs = rows.compactMap { Song(kugouJSON: $0) }
            Log.info("酷狗", "每日推荐 解析到 \(songs.count) 首")
            return songs.isEmpty ? nil : Array(songs.prefix(limit))
        } catch {
            Log.error("酷狗", "每日推荐 请求失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 🔴 2026-11-13 第二轮：「猜你喜欢」只走私人 FM（登录后个性化）。
    ///    ⚠️ 这里**绝不**回退 `everyday_song_recommend`：那是「每日推荐」的数据源，
    ///    一旦回退两栏就是同一批 30 首（用户截图实锤完全重复）。
    ///    未登录 / 风控 200101 / 空 → 返回 nil，由 DiscoverView 换用酷狗真实榜单
    ///    （飙升榜 / 网络热歌榜 / DJ 热歌榜），同样是真数据但与每日推荐不同源。
    func guessYouLike(limit: Int = 30) async -> [Song]? {
        guard KugouAuth.shared.isLoggedIn else { return nil }
        guard let personalized = await personalFMSongs(limit: limit), !personalized.isEmpty else {
            return nil
        }
        Log.info("酷狗", "猜你喜欢(私人FM个性化) \(personalized.count) 首")
        return personalized
    }

    /// 私人 FM 个性化推荐：gateway POST `/personal_recommend`，
    /// x-router: `persnfm.service.kugou.com`，Android 签名。
    /// ⚠️ 实测未登录 / 设备未注册时恒返 `error_code 200101`，调用方必须再兜一层真实接口。
    private func personalFMSongs(limit: Int) async -> [Song]? {
        let auth = KugouAuth.shared
        let clienttime = "\(Int(Date().timeIntervalSince1970))"
        var params: [String: String] = [
            "dfid": auth.dfid,
            "mid": auth.mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "plat": "1",
            "platform": "ios",
            "token": auth.token,
            "userid": auth.userId,
            // 私人 FM 首次进入：action=login（续拉为 play）
            "action": "login",
            "playtime": "0",
            "mode": "normal",
            "song_pool_id": "0",
            "is_overplay": "0",
            "remain_songcnt": "0",
        ]
        let bodyStr = ""
        params["signature"] = androidSign(params, data: bodyStr)

        var comps = URLComponents(string: "https://gateway.kugou.com/personal_recommend")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyStr.data(using: .utf8)
        request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
        request.setValue("persnfm.service.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue(Data(gatewayUA.utf8).md5Hex(), forHTTPHeaderField: "kg-thash")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(auth.dfid, forHTTPHeaderField: "dfid")
        request.setValue(auth.mid, forHTTPHeaderField: "mid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        let cookie = auth.cookieHeader
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        do {
            let (data, resp) = try await session.data(for: request)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else {
                Log.error("酷狗", "猜你喜欢 HTTP=\(code)")
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                Log.error("酷狗", "猜你喜欢 响应不是 JSON")
                return nil
            }
            let rows = Self.extractSongDicts(from: json)
            let songs = rows.compactMap { Song(kugouJSON: $0) }
            Log.info("酷狗", "猜你喜欢 解析到 \(songs.count) 首")
            return songs.isEmpty ? nil : Array(songs.prefix(limit))
        } catch {
            Log.error("酷狗", "猜你喜欢 请求失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 🔴 v2.9.15：从任意 JSON 树递归抽取「歌曲节点」字典（含 hash 且有标题），
    /// 兼容 data.list[].data / data.list[] / data.info[] 等各种嵌套，避免猜错路径导致一首都解析不出。
    private static func extractSongDicts(from obj: Any) -> [[String: Any]] {
        var result: [[String: Any]] = []
        func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                let hash = string(dict["FileHash"]) ?? string(dict["Hash"]) ?? string(dict["hash"])
                let title = string(dict["songname"]) ?? string(dict["SongName"])
                    ?? string(dict["FileName"]) ?? string(dict["filename"]) ?? string(dict["song_name"])
                if let h = hash, !h.isEmpty, let t = title, !t.isEmpty {
                    result.append(dict)
                    return
                }
                for child in dict.values { walk(child) }
            } else if let arr = value as? [Any] {
                for child in arr { walk(child) }
            }
        }
        walk(obj)
        return result
    }

    /// 零填充裸 RSA（无 PKCS1 填充）→ 十六进制大写。
    /// KuGouMusicApi cryptoRSAEncrypt：数据右补零到密钥块大小（128 字节），
    /// 直接 m^e mod n，不走填充 —— 对应 Security framework 的 .rsaEncryptionRaw。
    private static func rsaRawEncryptHex(_ data: Data) -> String? {
        guard let keyData = Data(base64Encoded: kugouRSAPublicKeyBase64) else { return nil }
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 1024,
        ]
        guard let key = SecKeyCreateWithData(keyData as CFData, attrs as CFDictionary, nil) else { return nil }
        var padded = data
        if padded.count < 128 { padded = padded + Data(repeating: 0, count: 128 - padded.count) }
        guard padded.count == 128 else { return nil }   // 裸 RSA 要求输入 == 块大小
        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, padded as CFData, &error) else { return nil }
        return (encrypted as Data).map { String(format: "%02X", $0) }.joined()
    }

    /// web 端签名：MD5(salt + sortedKeyVals + salt) —— 和 gateway 签名算法相同但 salt 不同
    private func webSign(_ params: [String: String]) -> String {
        let body = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return Data("\(webSalt)\(body)\(webSalt)".utf8).md5Hex()
    }

    /// 🔴 Android 签名 —— gateway.kugou.com 接口用这个！
    /// Beans androidSignature: MD5(androidSalt + 排序key=value + data + androidSalt)
    /// gateway 接口 data 是空字符串（没有额外请求体）
    private func androidSign(_ params: [String: String], data: String = "") -> String {
        let body = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return Data("\(androidSalt)\(body)\(data)\(androidSalt)".utf8).md5Hex()
    }

    // MARK: - 酷狗设备风控注册（照搬 Beans registerDevice）
    //
    // gateway 的云歌单接口有风控：mid 必须先通过 /risk/v2/r_register_dev 绑定到账号，
    // 服务端返回真实 dfid。没注册过的设备直接调 get_all_list 会返回 20017。
    // 上报体用 AES-CBC 加密，AES 密钥用酷狗 RSA 公钥 PKCS1 加密后放在 p 参数。

    private static let kugouRSAPublicKeyBase64 =
        "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB"

    /// 登录成功后注册设备；失败不影响登录（dfid 保持 "-"）
    @discardableResult
    func registerDevice() async -> Bool {
        let auth = KugouAuth.shared
        guard auth.isLoggedIn else { return false }
        let guid = auth.guid
        let dataMap: [String: Any] = [
            "availableRamSize": 4983533568,
            "availableRomSize": 48114719,
            "availableSDSize": 48114717,
            "basebandVer": "",
            "batteryLevel": 100,
            "batteryStatus": 3,
            "brand": "Redmi",
            "buildSerial": "unknown",
            "device": "marble",
            "imei": guid,
            "imsi": "",
            "manufacturer": "Xiaomi",
            "uuid": guid,
            "accelerometer": false,
            "gyroscope": false,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: dataMap),
              let aes = Self.randomLower(6),
              let encrypted = Self.aesCBC(jsonData, encrypt: true, password: aes),
              let pData = try? JSONSerialization.data(withJSONObject: [
                  "aes": aes,
                  "uid": Int(auth.userId) ?? 0,
                  "token": auth.token,
              ]),
              let rsa = Self.rsaEncryptPKCS1(pData, publicKeyBase64: Self.kugouRSAPublicKeyBase64) else {
            Log.info("酷狗", "设备注册：加密失败")
            return false
        }

        let clienttime = "\(Int(Date().timeIntervalSince1970))"
        var final: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "token": auth.token,
            "userid": auth.userId,
            "part": "1",
            "platid": "1",
            "p": rsa.map { String(format: "%02x", $0) }.joined(),
        ]
        // Beans: body 是二进制 → String(data:.utf8) 失败 → 签名 data 用空串
        final["signature"] = androidSign(final, data: "")

        var comps = URLComponents(string: "https://userservice.kugou.com/risk/v2/r_register_dev")!
        comps.queryItems = final.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: comps.url!)
        request.httpMethod = "POST"
        request.httpBody = encrypted
        request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
        request.setValue("userservice.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(dfid, forHTTPHeaderField: "dfid")
        request.setValue(mid, forHTTPHeaderField: "mid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        let cookie = auth.cookieHeader
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                Log.info("酷狗", "设备注册：HTTP 失败")
                return false
            }
            var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if json == nil,
               let decrypted = Self.aesCBC(data, encrypt: false, password: aes) {
                json = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any]
            }
            let newDfid = (json?["dfid"] as? String)
                ?? ((json?["data"] as? [String: Any])?["dfid"] as? String) ?? ""
            if !newDfid.isEmpty {
                auth.saveDeviceDFID(newDfid)
                Log.info("酷狗", "设备注册成功 dfid=\(newDfid)")
                return true
            }
            Log.info("酷狗", "设备注册：无 dfid 返回 raw=\(String(data: data, encoding: .utf8)?.prefix(200) ?? "?")")
            return false
        } catch {
            Log.info("酷狗", "设备注册失败：\(error.localizedDescription)")
            return false
        }
    }

    private static func randomLower(_ length: Int) -> String? {
        let chars = Array("1234567890abcdefghijklmnopqrstuvwxyz")
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    /// AES-128-CBC + PKCS7，key/iv 取密码 MD5 的前/后 16 位（照搬 Beans）
    private static func aesCBC(_ data: Data, encrypt: Bool, password: String) -> Data? {
        let digest = Data(password.utf8).md5Hex()
        let key = Data(digest.prefix(16).utf8)
        let iv = Data(digest.suffix(16).utf8)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let capacity = out.count
        var outLen = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, kCCKeySizeAES128,
                            ivPtr.baseAddress,
                            dataPtr.baseAddress, data.count,
                            outPtr.baseAddress, capacity, &outLen
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outLen
        return out
    }

    /// RSA PKCS1 公钥加密（Security framework）
    private static func rsaEncryptPKCS1(_ data: Data, publicKeyBase64: String) -> Data? {
        guard let keyData = Data(base64Encoded: publicKeyBase64) else { return nil }
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 1024,
        ]
        guard let key = SecKeyCreateWithData(keyData as CFData, attrs as CFDictionary, nil) else { return nil }
        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, &error) else { return nil }
        return encrypted as Data
    }

    // MARK: - 酷狗歌单同步

    struct KugouPlaylist: Identifiable {
        let id: String          // listid
        let name: String
        var songs: [Song]       // 歌单里的歌曲
        /// 🔴 歌单封面 URL —— 之前这个字段根本不存在，UI 只能传 nil，
        /// 导致歌单列表全是灰色占位块。
        var coverURL: String? = nil
        /// 歌单里的歌曲数（接口给的权威值，比本地解析出的准）。
        var songCount: Int = 0
        /// 🔴 v2.8.3：是否「收藏的歌单」（而非自己创建）。
        /// 🔴 v2.8.5：get_all_list 条目自带 `type`：0=自己创建，1=收藏别人的歌单。
        /// 曲库页据此把歌单拆成「自建歌单 / 收藏歌单」两个板块。
        var isFav: Bool = false
    }

    /// 拉取当前登录用户的所有歌单
    /// 🔴 1:1 照搬 Beans！POST + JSON body + androidSignature + gateway 3116 appid
    func userPlaylists() async throws -> [KugouPlaylist] {
        guard KugouAuth.shared.isLoggedIn else { return [] }
        // 🔴 老版本登录态没有 dfid —— 拉歌单前补做一次设备风控注册
        if KugouAuth.shared.dfid == "-" {
            await registerDevice()
        }
        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token

        var allItems: [[String: Any]] = []
        var seen = Set<String>()
        var page = 1
        while page <= 50 {
            let clienttime = "\(Int(Date().timeIntervalSince1970))"

            // 🔴 baseParams（完全照搬 Beans gatewayRequest）
            var final: [String: String] = [
                "dfid": dfid,
                "mid": mid,
                "uuid": "-",
                "appid": gatewayAppID,      // 3116 —— Beans 用这个！
                "clientver": gatewayClientVer, // 11440 —— Beans 用这个！
                "clienttime": clienttime,
                "token": token,             // baseParams 自动注入
                "userid": userId,           // baseParams 自动注入
            ]

            // 🔴 data body（POST JSON）
            let dataBody: [String: Any] = [
                "total_ver": 979,
                "type": 2,
                "page": page,
                "pagesize": 200,
                "userid": Int(userId) ?? 0,
                "token": token,
            ]

            // 🔴 业务 params（URL query 也带一份）
            final["total_ver"] = "979"
            final["type"] = "2"
            final["page"] = "\(page)"
            final["pagesize"] = "200"

            // 🔴 JSON body —— 和 Beans 一样！不要 .sortedKeys！
            let bodyData = try JSONSerialization.data(withJSONObject: dataBody)
            let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""

            // 🔴 androidSignature —— Beans 用这个！
            let signBody = final.keys.sorted().map { "\($0)=\(final[$0] ?? "")" }.joined()
            final["signature"] = androidSign(final, data: bodyStr)

            // 🔴 gateway.kugou.com + x-router: cloudlist.service.kugou.com（1:1 照搬 Beans gatewayRequest）
            var comps = URLComponents(string: "https://gateway.kugou.com/v7/get_all_list")!
            comps.queryItems = final.map { URLQueryItem(name: $0.key, value: $0.value) }
            let url = comps.url!
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = bodyData
            request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
            request.setValue("cloudlist.service.kugou.com", forHTTPHeaderField: "x-router")
            // 🔴 Beans gatewayRequest 不发 Content-Type！userPlaylists 走 gatewayRequest（不是 cloudlistRequest）
            request.setValue("1", forHTTPHeaderField: "kg-rc")
            request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
            request.setValue("1", forHTTPHeaderField: "kg-rec")
            request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
            request.setValue(dfid, forHTTPHeaderField: "dfid")
            request.setValue(mid, forHTTPHeaderField: "mid")
            request.setValue(clienttime, forHTTPHeaderField: "clienttime")
            let cookie = KugouAuth.shared.cookieHeader
            if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

            // 🔴 完整 debug 日志 —— 这次要看清楚
            let allHeaders = request.allHTTPHeaderFields ?? [:]
            Log.info("酷狗", "🔴 GATEWAY REQUEST: url=\(url.absoluteString)")
            Log.info("酷狗", "🔴 GATEWAY REQUEST: body=\(bodyStr)")
            Log.info("酷狗", "🔴 GATEWAY REQUEST: signInput=androidSalt + \(signBody.prefix(300)) + \(bodyStr.prefix(200)) + androidSalt")
            Log.info("酷狗", "🔴 GATEWAY REQUEST: signature=\(final["signature"] ?? "nil")")
            Log.info("酷狗", "🔴 GATEWAY REQUEST: headers=\(allHeaders)")

            let started = Date()
            let (data, resp) = try await session.data(for: request)
            let elapsed = Date().timeIntervalSince(started)
            let raw = String(data: data, encoding: .utf8) ?? ""
            let httpCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            Log.info("酷狗", "gateway userPlaylists page=\(page) HTTP=\(httpCode)/\(raw.count)B/\(Int(elapsed*1000))ms raw=\(String(raw.prefix(400)))")

            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]

            let status = Self.deepInt(json, path: ["status"]) ?? 0
            let errcode = Self.deepInt(json, path: ["error_code"]) ?? -1
            if status != 1 && status != 200 {
                let errMsg = Self.deepString(json, path: ["error_msg"]) ?? Self.deepString(json, path: ["message"]) ?? "未知错误"
                Log.error("酷狗", "gateway userPlaylists 错误 status=\(status) errcode=\(errcode) msg=\(errMsg)")
                // 🔴 20017 = 设备态/token 与请求域不匹配；20006 = token 非法/过期。
                // 这类错误重试没有意义（token 是旧域签发的），唯一出路是重新扫码 ——
                // 标记后由 UI 弹出引导，否则用户只会看到"歌单是空的"。
                if errcode == 20017 || errcode == 20006 {
                    KugouAuth.shared.markTokenRejected()
                }
                break
            }

            // 🔴 字段名以服务端实际返回为准：get_all_list 的歌单数组在 data.info，
            // 不是 data.lists。之前只找 ["lists"] / ["data","lists"] → 永远返回空数组，
            // 表现成「登录成功但拉到 0 个歌单」，而接口本身 HTTP 200 且返回了 24KB 数据。
            // 保留旧路径兜底，不同版本客户端字段名可能有差异。
            let items = Self.deepArray(json, path: ["data", "info"])
                ?? Self.deepArray(json, path: ["lists"])
                ?? Self.deepArray(json, path: ["data", "lists"])
                ?? []
            if items.isEmpty {
                // 一个都没解析出来时把顶层 key 打进日志，避免再次靠猜
                let topKeys = json.keys.sorted().joined(separator: ",")
                let dataKeys = (json["data"] as? [String: Any])?.keys.sorted().joined(separator: ",") ?? "?"
                Log.info("酷狗", "🔴 歌单解析为空：顶层 keys=[\(topKeys)] data keys=[\(dataKeys)]")
            }
            var newCount = 0
            for item in items {
                guard let listid = Self.playlistID(item) else { continue }
                if seen.insert(listid).inserted {
                    allItems.append(item)
                    newCount += 1
                }
            }

            Log.info("酷狗", "gateway page=\(page) 返回 \(items.count) 条 新增 \(newCount) 条 累计 \(allItems.count)")
            // 解析到条目但一个 id 都提取不出来 —— 说明歌单对象字段名变了，把 keys 打出来
            if !items.isEmpty, newCount == 0, page == 1 {
                Log.info("酷狗", "🔴 歌单条目取不到 id：首个对象 keys=[\(items[0].keys.sorted().joined(separator: ","))]")
            }
            if items.count < 200 || newCount == 0 { break }
            page += 1
        }

        var playlists: [KugouPlaylist] = []
        for item in allItems {
            guard let listid = Self.playlistID(item) else { continue }
            let name = Self.stripAudioExtension(
                Self.string(item["listname"])
                ?? Self.string(item["name"])
                ?? Self.string(item["list_name"])
                ?? "未命名歌单"
            )
            // 🔴 封面字段（对齐 Beans mapPlaylist）。
            // 🔴 注意：酷狗的封面 URL 模板带 `{size}` 占位符
            // （如 `.../{size}001.jpg`），不替换的话 URL 打不开、图片永远加载失败。
            let rawCover = Self.string(item["pic"])
                ?? Self.string(item["img"])
                ?? Self.string(item["cover"])
                ?? Self.string(item["sizable_cover"])
                ?? Self.string(item["list_pic"])
                ?? Self.string(item["album_sizable_cover"])
            let cover = rawCover?
                .replacingOccurrences(of: "{size}", with: "480")
                .replacingOccurrences(of: "{size}", with: "480")
            let coverURL = cover.flatMap { raw -> String? in
                if raw.isEmpty { return nil }
                // 有些接口返回协议相对路径（//imge.kugou.com/...）
                if raw.hasPrefix("//") { return "https:" + raw }
                if raw.hasPrefix("http://") { return "https://" + raw.dropFirst(7) }
                if raw.hasPrefix("https://") { return raw }
                return "https://" + raw
            }
            let songCount = Self.deepInt(item, path: ["count"])
                ?? Self.deepInt(item, path: ["song_count"])
                ?? Self.deepInt(item, path: ["total"])
                ?? Self.deepInt(item, path: ["file_count"])
                ?? 0

            // 🔴 v2.8.5：区分「自建歌单」和「收藏歌单」——决定性修复。
            // get_all_list 每个条目自带 `type` 字段：0=自己创建，1=收藏别人的歌单
            // （请求体里的 type=2 是「全量同步」语义，跟条目字段不是一回事——
            //  v2.8.4 因此把收藏的全塞进了自建）。
            // 兜底链：条目 type → 显式收藏标记 → 创建者 fuserid/create_userid 对比 → 条目 userid 对比。
            let myUID = Int(userId) ?? 0
            let entryType = Self.deepInt(item, path: ["type"])
            let favFlag = Self.deepInt(item, path: ["is_collect"])
                ?? Self.deepInt(item, path: ["collect"])
                ?? Self.deepInt(item, path: ["is_fav"])
                ?? Self.deepInt(item, path: ["is_collected"])
                ?? -1
            let creatorID = Self.deepInt(item, path: ["fuserid"])
                ?? Self.deepInt(item, path: ["f_user_id"])
                ?? Self.deepInt(item, path: ["create_userid"])
                ?? Self.deepInt(item, path: ["founder_userid"])
                ?? Self.deepInt(item, path: ["creator_userid"])
                ?? -1
            let itemUserID = Self.deepInt(item, path: ["userid"]) ?? -1
            let isFav: Bool
            if let t = entryType, t == 0 || t == 1 {
                isFav = t == 1
            } else if favFlag >= 0 {
                isFav = favFlag == 1
            } else if creatorID >= 0 && myUID > 0 {
                isFav = creatorID != myUID
            } else if itemUserID >= 0 && myUID > 0 {
                isFav = itemUserID != myUID
            } else {
                isFav = false
            }
            if playlists.isEmpty {
                let keys = item.keys.sorted().joined(separator: ",")
                Log.info("酷狗", "get_all_list 条目字段：[\(keys)] entryType=\(entryType.map(String.init) ?? "nil") favFlag=\(favFlag) creator=\(creatorID) itemUser=\(itemUserID) my=\(myUID) → isFav=\(isFav)")
            }

            playlists.append(KugouPlaylist(id: listid, name: name, songs: [], coverURL: coverURL, songCount: songCount, isFav: isFav))
        }
        Log.info("酷狗", "拉到 \(playlists.count) 个云端歌单，带封面 \(playlists.filter { $0.coverURL != nil }.count) 个")
        return playlists
    }

    /// 🔴 v2.6.4：去掉文件名/歌单名末尾的音频后缀（.mp3/.flac/…）。
    /// 酷狗云歌单里返回的 filename 常是「歌手 - 歌名.mp3」，不处理的话
    /// 歌名会带 .mp3、歌单名也会带 .mp3（用户两次反馈）。
    static func stripAudioExtension(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let exts = ["mp3", "flac", "wav", "ape", "aac", "m4a", "ogg", "wma", "aiff", "mp4"]
        for ext in exts {
            let suffix = ".\(ext)"
            if s.lowercased().hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        return s
    }

    /// 歌单 id 字段名在不同接口/版本间不一致，逐个候选匹配。
    /// `list_create_listid` 是创建者的默认歌单（=1），不能当歌单 id 用。
    private static func playlistID(_ item: [String: Any]) -> String? {
        string(item["listid"]) ?? string(item["list_id"]) ?? string(item["id"])
    }

    /// 🔴 v2.7.5：按 hash 反查歌曲信息 —— 酷狗**云歌单**的条目常常不给
    /// songname / singername / filename（只有 hash + fileid），所以歌单里
    /// 一片"未知歌手"（用户反馈"酷狗歌单获取不到歌手信息"）。
    ///
    /// `/api/v3/song/info?hash=xxx` 一次只支持一个 hash（逗号分隔会返回空），
    /// 但返回很轻（~700B），含权威的 songname / singername / **singerid**。
    /// singerid 还能直接用于取歌手写真（比按名字搜索匹配准得多）。
    /// ⚠️ 必须是 class：NSCache 的 ValueType 约束是 AnyObject，struct 存不进去。
    final class SongInfo {
        var songname = ""
        var singername = ""
        var singerid = ""
        var albumName = ""
        var albumID = ""
        var imgURL = ""

        init(songname: String = "", singername: String = "", singerid: String = "",
             albumName: String = "", albumID: String = "", imgURL: String = "") {
            self.songname = songname
            self.singername = singername
            self.singerid = singerid
            self.albumName = albumName
            self.albumID = albumID
            self.imgURL = imgURL
        }
    }

    /// 按 hash 查歌曲信息；查不到返回 nil（调用方自行决定是否降级）。
    func songInfo(hash: String) async -> SongInfo? {
        let h = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard h.count >= 16 else { return nil }
        // 内存缓存：同一首歌在多处被用到（列表/播放/写真），别反复请求
        // ⚠️ NSCache<NSString, SongInfo>.object(forKey:) 已经返回 SongInfo?，
        // 再写 `as? SongInfo` 编译器会报"conditional downcast does nothing"警告。
        if let cached = songInfoCache.object(forKey: h as NSString) {
            return cached
        }
        let params: [String: String] = [
            "hash": h,
            "version": "9108",
        ]
        guard let json = try? await getJSON(path: "/api/v3/song/info",
                                            host: "https://mobiles.kugou.com",
                                            params: params,
                                            headers: [
                                                "User-Agent": searchUA,
                                                "Referer": "https://www.kugou.com/",
                                            ]),
              let data = json["data"] as? [String: Any] else { return nil }

        let info = SongInfo(
            songname: Self.string(data["songname"]) ?? "",
            singername: Self.string(data["singername"]) ?? "",
            singerid: Self.string(data["singerid"]) ?? "",
            albumName: Self.string(data["album_name"]) ?? "",
            albumID: Self.string(data["album_id"]) ?? "",
            imgURL: Self.string(data["imgurl"]) ?? ""
        )
        guard !info.songname.isEmpty || !info.singername.isEmpty else { return nil }
        songInfoCache.setObject(info, forKey: h as NSString)
        return info
    }

    /// 🔴 v2.7.5：歌曲信息缓存（hash → SongInfo）
    private let songInfoCache = NSCache<NSString, SongInfo>()

    /// 🔴 v2.7.5：歌手写真（按歌手 id 取，精确）。
    /// 有了 song/info 返回的 singerid 就不用再靠名字搜索匹配，
    /// 之前名字对不上（比如"苏艺馨 Chency"）就会取到别人的写真或取不到。
    func photoURLs(forSingerID singerID: String) async -> [URL] {
        let sid = singerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return [] }
        if let cached = photoGalleryByIDCache.object(forKey: sid as NSString) as? [URL] {
            return cached
        }
        // 🔴 v2.7.6：磁盘缓存（写真加载慢的第一个瓶颈就在这里 ——
        // 每次冷启动都要 song/info + author/extend 两次往返才拿得到图址）。
        // 写真图址基本不变，落盘后冷启动/切歌时这一步是 0 网络开销。
        if let cached = Self.diskGallery(for: sid) {
            photoGalleryByIDCache.setObject(cached as NSArray, forKey: sid as NSString)
            return cached
        }
        let params: [String: String] = [
            "fields_pack": "allimages",
            "authorimg_type": "4,5",
            "entity_id": sid,
        ]
        guard let json = try? await getJSON(path: "/kmr/v1/author/extend",
                                            host: "https://openapicdnretry.kugou.com",
                                            params: params,
                                            headers: [
                                                "User-Agent": searchUA,
                                                "Referer": "https://www.kugou.com/",
                                            ]),
              let rows = json["data"] as? [[String: Any]] else { return [] }

        var urls: [URL] = []
        for row in rows {
            guard let imgs = row["imgs"] as? [[String: Any]] else { continue }
            for img in imgs {
                guard let file = Self.string(img["file"]) ?? Self.string(img["url"]) else { continue }
                var raw = file
                if raw.hasPrefix("//") { raw = "https:" + raw }
                else if raw.hasPrefix("http://") { raw = "https://" + raw.dropFirst(7) }
                guard let url = URL(string: raw) else { continue }
                if !urls.contains(url) { urls.append(url) }
            }
        }
        if !urls.isEmpty {
            photoGalleryByIDCache.setObject(urls as NSArray, forKey: sid as NSString)
            Self.saveDiskGallery(urls, for: sid)
        }
        return urls
    }

    /// 🔴 v2.7.5：按歌手 id 缓存的写真列表
    private let photoGalleryByIDCache = NSCache<NSString, NSArray>()

    // MARK: 写真图址磁盘缓存（🔴 v2.7.6）

    private static let galleryDiskKey = "aurora.kugou.photogallery.v1"
    /// 最多缓存多少个歌手的图址（防止 UserDefaults 无限膨胀）
    private static let galleryDiskLimit = 300

    private static func diskGallery(for singerID: String) -> [URL]? {
        guard let dict = UserDefaults.standard.dictionary(forKey: galleryDiskKey),
              let list = dict[singerID] as? [String] else { return nil }
        let urls = list.compactMap { URL(string: $0) }
        return urls.isEmpty ? nil : urls
    }

    private static func saveDiskGallery(_ urls: [URL], for singerID: String) {
        var dict = UserDefaults.standard.dictionary(forKey: galleryDiskKey) ?? [:]
        // 超限就整体清空重建 —— 图址很轻，重建代价远低于无限膨胀
        if dict.count >= galleryDiskLimit { dict = [:] }
        dict[singerID] = urls.map { $0.absoluteString }
        UserDefaults.standard.set(dict, forKey: galleryDiskKey)
    }

    /// 🔴 v2.7.5：把歌曲加入指定酷狗歌单。
    ///
    /// ## 之前为什么"保存不进去"
    /// 旧实现打的是 `GET /v5/add_song_to_list`（路由还在，但**接口早废弃**），
    /// 服务端返回 `{"status":0,"error_code":20006}`，而旧代码**只看 HTTP 状态码、
    /// 不看 body 里的 error_code** → 界面以为成功了，实际一首都没加进去（用户反馈）。
    ///
    /// ## 现在
    /// 按官方客户端的真实协议来：
    /// `POST /v4/add_song`（x-router: cloudlist.service.kugou.com）
    /// · query: last_time / last_area=gztx / userid / token
    /// · body : {userid, token, listid, list_ver:0, type:0, slow_upload:1,
    ///          scene:"false;null", data:[{number,name,hash,size,sort,timelen,bitrate,album_id,mixsongid}]}
    /// 并且**严格检查 body 里的 status/error_code**，失败就抛错（不再"假成功"）。
    func addSongToPlaylist(_ listid: String, song: Song) async throws {
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        guard !song.kugouHash.isEmpty else { throw KugouError.parse("这首歌没有酷狗 ID，加不进云歌单") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }

        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token
        let clienttime = "\(Int(Date().timeIntervalSince1970))"

        // data 每一项的字段名是酷狗定的，不能自己发挥（改了就匹配不上）
        let item: [String: Any] = [
            "number": 1,
            "name": song.cleanTitle,
            "hash": song.kugouHash,
            "size": 0,
            "sort": 0,
            "timelen": 0,                       // 不知道就填 0，酷狗按 hash 自己匹配
            "bitrate": 0,
            "album_id": Int(song.kugouAlbumID) ?? 0,
            "mixsongid": Int(song.kugouAudioID) ?? 0,
        ]
        let body: [String: Any] = [
            "userid": Int(userId) ?? 0,
            "token": token,
            "listid": Int(listid) ?? listid,
            "list_ver": 0,
            "type": 0,
            "slow_upload": 1,
            "scene": "false;null",
            "data": [item],
        ]
        let query: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "token": token,
            "userid": userId,
            "listid": listid,
            "last_time": clienttime,
            "last_area": "gztx",
        ]
        let json = try await cloudlistPost(path: "/v4/add_song", query: query, body: body)
        try Self.checkCloudlistResult(json, action: "加入歌单")
        Log.info("酷狗", "歌曲《\(song.cleanTitle)》已保存到歌单 \(listid)")
    }

    /// 🔴 v2.7.4：把歌曲从酷狗歌单里移出。
    ///
    /// ## 之前为什么报 404
    /// 旧实现打的是 `GET /v5/delete_song_from_list` —— **这个路由根本不存在**
    /// （实测 v3/v4/v5/v6 全是 404 HTML），所以必然失败。
    ///
    /// ## 现在
    /// `POST /v4/delete_songs`，body: {listid, userid, token, type:0, list_ver:0,
    /// data:[{fileid}]} —— **必须用 fileid**（不是 hash）。
    /// fileid 从云歌单歌曲接口解析时一起带出来（Song.kugouFileID）。
    func removeSongFromPlaylist(_ listid: String, song: Song) async throws {
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }

        let fileID = Int(song.kugouFileID) ?? 0
        guard fileID > 0 else {
            throw KugouError.parse("这首歌没有歌单 fileid（刷新一下歌单再试）")
        }

        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token
        let clienttime = "\(Int(Date().timeIntervalSince1970))"

        let body: [String: Any] = [
            "listid": Int(listid) ?? listid,
            "userid": Int(userId) ?? 0,
            "token": token,
            "type": 0,
            "list_ver": 0,
            "data": [["fileid": fileID]],
        ]
        let query: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "token": token,
            "userid": userId,
            "listid": listid,
        ]
        let json = try await cloudlistPost(path: "/v4/delete_songs", query: query, body: body)
        try Self.checkCloudlistResult(json, action: "移出歌单")
        Log.info("酷狗", "歌曲《\(song.cleanTitle)》已移出歌单 \(listid)")
    }

    /// 🔴 v2.7.4：云歌单写操作的统一 POST（JSON body + android 签名 + 一整套 header）。
    /// 照搬 /v4/get_list_all_file 的请求形态 —— 这套 header 缺一个就会被风控挡掉。
    private func cloudlistPost(path: String,
                               query: [String: String],
                               body: [String: Any]) async throws -> [String: Any] {
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
        var final = query
        final["signature"] = androidSign(final, data: bodyStr)

        guard let base = URL(string: "https://gateway.kugou.com\(path)") else {
            throw KugouError.parse("接口地址无效")
        }
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)
        comps?.queryItems = final.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps?.url else { throw KugouError.parse("接口地址无效") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
        request.setValue("cloudlist.service.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(dfid, forHTTPHeaderField: "dfid")
        request.setValue(mid, forHTTPHeaderField: "mid")
        request.setValue(final["clienttime"] ?? "", forHTTPHeaderField: "clienttime")
        let cookie = KugouAuth.shared.cookieHeader
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, resp) = try await session.data(for: request)
        let httpCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let raw = String(data: data, encoding: .utf8) ?? ""
        Log.info("酷狗", "\(path) HTTP=\(httpCode) body=\(String(raw.prefix(160)))")
        guard (200...299).contains(httpCode) else {
            throw KugouError.httpStatus(httpCode)
        }
        return Self.extractJSONP(raw)
            ?? (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            ?? [:]
    }

    /// 🔴 v2.7.4：云歌单接口的 body 里带 status/error_code，
    /// **HTTP 200 不代表成功**（失败也是 200 + error_code）。必须检查，否则就是"假成功"。
    private static func checkCloudlistResult(_ json: [String: Any], action: String) throws {
        let status = deepInt(json, path: ["status"]) ?? 0
        let errcode = deepInt(json, path: ["error_code"]) ?? -1
        let errmsg = deepString(json, path: ["error_msg"]) ?? deepString(json, path: ["message"]) ?? ""
        // status=1 是成功；errcode=0 也是成功
        if status == 1 || errcode == 0 { return }
        if errcode == 20006 || errcode == 20017 {
            KugouAuth.shared.markTokenRejected()
            throw KugouError.parse("\(action)失败：登录状态已失效，请重新登录酷狗")
        }
        throw KugouError.parse("\(action)失败\(errmsg.isEmpty ? "" : "：\(errmsg)")（错误码 \(errcode)）")
    }

    /// 兼容旧调用点
    func addCurrentSongToPlaylist(_ listid: String, song: Song) async throws {
        try await addSongToPlaylist(listid, song: song)
    }

    // MARK: - 酷狗歌单：新建 / 删除（🔴 v2.7.6）

    /// 新建一个酷狗云歌单，返回新歌单的 listid（接口没给就返回空串，调用方刷新列表即可）。
    ///
    /// 协议（照官方客户端）：
    /// `POST /v5/add_list`（x-router: cloudlist.service.kugou.com）
    /// · query: last_time / last_area=gztx / userid / token
    /// · body : {userid, token, total_ver:0, name, type:0, source:1, is_pri:0,
    ///           list_create_userid:0, list_create_listid:0, list_create_gid:"", from_shupinmv:0}
    ///
    /// ⚠️ 路由版本历史上有 v3/v4/v5，v5 是现在官方在用的；
    /// 老账号/老服务端可能只认低版本 —— 逐个试，第一个真正成功（error_code=0）的算数。
    func createPlaylist(name: String) async throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KugouError.parse("歌单名不能为空") }
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }

        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token
        let clienttime = "\(Int(Date().timeIntervalSince1970))"

        let body: [String: Any] = [
            "userid": Int(userId) ?? 0,
            "token": token,
            "total_ver": 0,
            "name": trimmed,
            "type": 0,                 // 0=新建（1=收藏别人的歌单）
            "source": 1,
            "is_pri": 0,                // 0=公开，1=隐私
            "list_create_userid": 0,
            "list_create_listid": 0,
            "list_create_gid": "",
            "from_shupinmv": 0,
        ]
        let query: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "token": token,
            "userid": userId,
            "last_time": clienttime,
            "last_area": "gztx",
        ]

        var lastError: Error?
        for path in ["/v5/add_list", "/cloudlist.service/v5/add_list", "/v4/add_list"] {
            do {
                let json = try await cloudlistPost(path: path, query: query, body: body)
                try Self.checkCloudlistResult(json, action: "新建歌单")
                let listid = Self.deepString(json, path: ["data", "listid"])
                    ?? Self.deepString(json, path: ["listid"])
                    ?? Self.deepString(json, path: ["data", "info", "listid"])
                    ?? ""
                Log.info("酷狗", "新建歌单成功：\(trimmed) listid=[\(listid)]")
                NotificationCenter.default.post(name: .kugouPlaylistsDidChange, object: nil)
                return listid
            } catch {
                lastError = error
                Log.error("酷狗", "新建歌单 \(path) 失败：\(error.localizedDescription)")
            }
        }
        throw lastError ?? KugouError.parse("新建歌单失败，请稍后再试")
    }

    /// 收藏别人的歌单（写进酷狗账号的「收藏歌单」）。
    ///
    /// 协议（对照 KuGouMusicApi 的 playlist_add，实网验证过）：
    /// `POST /cloudlist.service/v5/add_list`（x-router: cloudlist.service.kugou.com）
    /// body: {userid, token, total_ver:0, name, type:1, source:1, is_pri:0,
    ///        list_create_userid, list_create_listid, list_create_gid, from_shupinmv:0}
    /// ⚠️ type=1 时 query **不要**带 last_time / last_area（那是新建歌单 type=0 才用的），
    ///    否则服务端会按「新建」校验参数并返回 30202；`list_create_gid` 必须是
    ///    `collection_3_<创建者userid>_<type>_0` 这种全局 id，缺了同样报 30202。
    func collectPlaylist(listid: String,
                         name: String,
                         creatorUserID: Int = 0,
                         globalCollectionID: String = "") async throws {
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }
        let sourceID = Int(listid) ?? 0
        guard sourceID > 0 else { throw KugouError.parse("歌单 ID 无效，无法收藏") }

        // gid / 创建者 uid 缺失时，先用公开的 special/info 反查补齐（推荐流里的歌单没有带这两个字段）。
        var gid = globalCollectionID
        var uid = creatorUserID
        if gid.isEmpty || uid == 0 {
            if let info = await Self.specialCollectionInfo(specialID: String(sourceID)) {
                if gid.isEmpty { gid = info.gid }
                if uid == 0 { uid = info.userID }
            }
        }

        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token
        let clienttime = "\(Int(Date().timeIntervalSince1970))"
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)

        let body: [String: Any] = [
            "userid": Int(userId) ?? 0,
            "token": token,
            "total_ver": 0,
            "name": trimmed.isEmpty ? "收藏歌单" : trimmed,
            "type": 1,
            "source": 1,
            "is_pri": 0,
            "list_create_userid": uid,
            "list_create_listid": sourceID,
            "list_create_gid": gid,
            "from_shupinmv": 0,
        ]
        // type=1 只带基础公共参数；签名仍按 androidSign 对空 body 之外的数据算。
        let query: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "token": token,
            "userid": userId,
        ]

        var lastError: Error?
        // 官方路由就是带服务前缀的这条，优先打它。
        for path in ["/cloudlist.service/v5/add_list", "/v5/add_list", "/v3/add_list"] {
            do {
                let json = try await cloudlistPost(path: path, query: query, body: body)
                try Self.checkCloudlistResult(json, action: "收藏歌单")
                Log.info("酷狗", "收藏歌单成功：listid=\(sourceID) gid=\(gid) name=\(trimmed)")
                NotificationCenter.default.post(name: .kugouPlaylistsDidChange, object: nil)
                return
            } catch {
                lastError = error
                Log.error("酷狗", "收藏歌单 \(path) 失败：\(error.localizedDescription)")
            }
        }
        throw lastError ?? KugouError.parse("收藏歌单失败，请稍后再试")
    }

    /// 公开接口反查歌单的全局 id / 创建者 uid（不需要登录）。
    private static func specialCollectionInfo(specialID: String) async -> (gid: String, userID: Int)? {
        guard !specialID.isEmpty, let url = URL(string:
            "https://mobiles.kugou.com/api/v5/special/info?specialid=\(specialID)&format=json") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["data"] as? [String: Any] else { return nil }
        let gid = string(info["global_specialid"]) ?? ""
        let uid = intValue(info["suid"]) ?? 0
        guard !gid.isEmpty || uid > 0 else { return nil }
        return (gid, uid)
    }

    /// 删除（或取消收藏）一个酷狗云歌单。
    ///
    /// 协议：`POST /v3/delete_list`（x-router: cloudlist.service.kugou.com）
    /// body: {userid, token, listid, total_ver:0, type:0}
    /// 同样做多版本路由兜底（v3 → v2 → v5），只认 error_code=0。
    /// `type`：0=自己创建的歌单，1=收藏别人的歌单（取消收藏走 1）。
    func deletePlaylist(_ listid: String, type: Int = 0) async throws {
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }

        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token
        let clienttime = "\(Int(Date().timeIntervalSince1970))"

        let body: [String: Any] = [
            "userid": Int(userId) ?? 0,
            "token": token,
            "listid": Int(listid) ?? listid,
            "total_ver": 0,
            "type": type,               // 0=自己创建的歌单，1=收藏的歌单
        ]
        let query: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": clienttime,
            "token": token,
            "userid": userId,
            "listid": listid,
        ]

        var lastError: Error?
        for path in ["/v3/delete_list", "/cloudlist.service/v3/delete_list", "/v2/delete_list"] {
            do {
                let json = try await cloudlistPost(path: path, query: query, body: body)
                try Self.checkCloudlistResult(json, action: "删除歌单")
                Log.info("酷狗", "删除歌单成功：listid=\(listid) type=\(type)")
                NotificationCenter.default.post(name: .kugouPlaylistsDidChange, object: nil)
                return
            } catch {
                lastError = error
                Log.error("酷狗", "删除歌单 \(path) 失败：\(error.localizedDescription)")
            }
        }
        throw lastError ?? KugouError.parse("删除歌单失败，请稍后再试")
    }

    /// 🔴 v2.7.7：重命名酷狗云歌单。
    ///
    /// 协议：`POST /v4/modify_list`（x-router: cloudlist.service.kugou.com，kugou_sdk 已实网验证）。
    /// ⚠️ 这个接口的 token **不走明文**（明文会被服务端以 20010 拒掉）：
    /// · 随机 6 位种子（0-9a-zA-Z）
    /// · encstr = Base64( AES-128-CBC( {"token":"…"} ) )，key=MD5(seed)hex前16位、iv=后16位（UTF-8）
    /// · enckey = RSA PKCS#1(seed 原文) 的大写 hex —— 公钥和登录 `p` 参数用的同一把（Lite SPKI）
    /// body 其余字段：{userid, listid, total_ver:0, type:0, sort:0, tags:"", intro:"", name, is_pri:0}
    func renamePlaylist(_ listid: String, name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KugouError.parse("歌单名不能为空") }
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }

        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token

        // 种子：官方是 62 位字母数字里取 6 位；这里用现成的小写字母数字生成器（子集，服务端只按原文解密）
        guard let seed = Self.randomLower(6),
              let encstr = Self.cloudlistEncstr(token: token, seed: seed),
              let enckey = Self.cloudlistEnckey(seed: seed) else {
            throw KugouError.parse("重命名失败：本地加密出错")
        }

        let body: [String: Any] = [
            "userid": Int(userId) ?? 0,
            "listid": Int(listid) ?? listid,
            "total_ver": 0,
            "type": 0,
            "sort": 0,
            "tags": "",
            "intro": "",
            "enckey": enckey,
            "encstr": encstr,
            "name": trimmed,
            "is_pri": 0,
        ]
        let query: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": gatewayAppID,
            "clientver": gatewayClientVer,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "token": token,
            "userid": userId,
            "listid": listid,
        ]

        var lastError: Error?
        for path in ["/v4/modify_list", "/cloudlist.service/v4/modify_list", "/v3/modify_list"] {
            do {
                let json = try await cloudlistPost(path: path, query: query, body: body)
                try Self.checkCloudlistResult(json, action: "重命名歌单")
                Log.info("酷狗", "重命名歌单成功：listid=\(listid) name=\(trimmed)")
                return
            } catch {
                lastError = error
                Log.error("酷狗", "重命名歌单 \(path) 失败：\(error.localizedDescription)")
            }
        }
        throw lastError ?? KugouError.parse("重命名歌单失败，请稍后再试")
    }

    /// modify_list 的 encstr：Base64(AES-128-CBC(JSON {"token":"…"}))，
    /// key/iv = MD5(seed)hex 的前/后 16 位（UTF-8 字节）—— 复用 aesCBC（传 seed 当 password）。
    private static func cloudlistEncstr(token: String, seed: String) -> String? {
        let escaped = token
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let plain = "{\"token\":\"\(escaped)\"}"
        guard let data = aesCBC(Data(plain.utf8), encrypt: true, password: seed) else { return nil }
        return data.base64EncodedString()
    }

    /// modify_list 的 enckey：RSA PKCS#1(seed 原文) 的大写 hex。
    private static func cloudlistEnckey(seed: String) -> String? {
        guard let ct = rsaEncryptPKCS1(Data(seed.utf8), publicKeyBase64: kugouRSAPublicKeyBase64) else { return nil }
        return ct.map { String(format: "%02x", $0) }.joined().uppercased()
    }

    // MARK: - 酷狗歌单详情（拉取歌单内歌曲）

    /// 根据 listid 拉取歌单内所有歌曲（分页 + 🔴 gateway.kugou.com 接口必须带 webSign）
    /// - firstPageOnly: 只拉第一页（少量），避免为列表里几十个歌单都拉全量歌曲。
    /// - lastOnly: 🔴 2026-11-25 歌单列表缩略图专用 —— 详情页整体 `reversed()` 倒序，
    ///   「列表第一首」其实是服务端**最后一首**。逐页翻到末页，内存只留末页那一批，
    ///   返回后调用方取 `.first` 即为倒序第一首的封面。
    func playlistSongs(listid: String, firstPageOnly: Bool = false,
                       lastOnly: Bool = false) async throws -> [Song] {
        guard KugouAuth.shared.isLoggedIn else { throw KugouError.parse("请先登录酷狗") }
        if KugouAuth.shared.dfid == "-" { await registerDevice() }
        let userId = KugouAuth.shared.userId
        let token = KugouAuth.shared.token

        var allItems: [[String: Any]] = []
        var page = 1
        // 🔴 v3.1.19：收藏歌单（get_all_list 里 type=1 的那批）用 type=0 拉文件时
        //    服务端会当成本人自建歌单，返回 0 首 → 详情页「歌单是空的」。
        //    这里首轮 type=0，空页就自动换 type=1 再拉一次。
        var listType = 0
        var triedCollectType = false
        let pageSize = firstPageOnly ? 10 : 200
        let maxPage = firstPageOnly ? 1 : 50
        // 🔴 lastOnly：只为拿「倒序第一首」= 服务端最后一首。翻页到底，但每页覆盖前一批，
        //    内存里始终只留最后一批（≤200 首），不会为几百首歌单囤积全量 JSON。
        let keepLastPageOnly = lastOnly && !firstPageOnly
        while page <= maxPage {
            let clienttime = "\(Int(Date().timeIntervalSince1970))"

            // 🔴 appid/clientver 必须用 gateway 版（3116/11440）。
            // 之前这里用的是 appID(1005)/clientVersion(20489)，
            // 与 get_all_list 不一致，且 token 是 3116 域签发的 → 服务端直接 404。
            var final: [String: String] = [
                "dfid": dfid,
                "mid": mid,
                "uuid": "-",
                "appid": gatewayAppID,
                "clientver": gatewayClientVer,
                "clienttime": clienttime,
                "token": token,
                "userid": userId,
                "listid": listid,
                "page": "\(page)",
                "pagesize": "\(pageSize)",
            ]

            // 🔴 路径是 /v4/get_list_all_file，不是 /v7/get_list_song（后者 404，路由不存在）。
            // 照搬 Beans cloudlistRequest("/v4/get_list_all_file", ...) 的 POST + JSON body 形式。
            let body: [String: Any] = [
                "listid": listid,
                "page": page,
                "pagesize": pageSize,
                "area_code": 1,
                "show_relate_goods": 0,
                "allplatform": 1,
                "show_cover": 1,
                "type": listType,
                "userid": Int(userId) ?? 0,
                "token": token,
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: body)
            let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
            final["signature"] = androidSign(final, data: bodyStr)

            var comps = URLComponents(string: "https://gateway.kugou.com/v4/get_list_all_file")!
            comps.queryItems = final.map { URLQueryItem(name: $0.key, value: $0.value) }
            var request = URLRequest(url: comps.url!)
            request.httpMethod = "POST"
            request.httpBody = bodyData
            request.setValue(gatewayUA, forHTTPHeaderField: "User-Agent")
            request.setValue("cloudlist.service.kugou.com", forHTTPHeaderField: "x-router")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "kg-rc")
            request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
            request.setValue("1", forHTTPHeaderField: "kg-rec")
            request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
            request.setValue(dfid, forHTTPHeaderField: "dfid")
            request.setValue(mid, forHTTPHeaderField: "mid")
            request.setValue(clienttime, forHTTPHeaderField: "clienttime")
            let cookie = KugouAuth.shared.cookieHeader
            if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

            let started = Date()
            let (data, resp) = try await session.data(for: request)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let httpCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let raw = String(data: data, encoding: .utf8) ?? ""
            Log.info("酷狗", "gateway 歌单详情 listid=\(listid) page=\(page) HTTP=\(httpCode)/\(data.count)B/\(elapsed)ms raw=\(String(raw.prefix(200)))")

            guard (200...299).contains(httpCode) else {
                throw KugouError.httpStatus(httpCode)
            }
            let json = Self.extractJSONP(raw)
                ?? (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
                ?? [:]

            let status = Self.deepInt(json, path: ["status"]) ?? 0
            let errcode = Self.deepInt(json, path: ["error_code"]) ?? -1
            if status != 1 && status != 200 && errcode != 0 {
                Log.error("酷狗", "歌单详情错误 listid=\(listid) status=\(status) errcode=\(errcode)")
                if errcode == 20017 || errcode == 20006 {
                    KugouAuth.shared.markTokenRejected()
                }
                break
            }

            // 🔴 字段名以 Beans 的候选列表为准：songs / songlist / list / info / files
            let items = Self.deepArray(json, path: ["songs"])
                ?? Self.deepArray(json, path: ["songlist"])
                ?? Self.deepArray(json, path: ["data", "songs"])
                ?? Self.deepArray(json, path: ["data", "songlist"])
                ?? Self.deepArray(json, path: ["data", "info"])
                ?? Self.deepArray(json, path: ["data", "files"])
                ?? []
            if items.isEmpty && page == 1 {
                let topKeys = json.keys.sorted().joined(separator: ",")
                let dataKeys = (json["data"] as? [String: Any])?.keys.sorted().joined(separator: ",") ?? "?"
                Log.info("酷狗", "🔴 歌单详情解析为空：listid=\(listid) type=\(listType) 顶层 keys=[\(topKeys)] data keys=[\(dataKeys)]")
                // 自建歌单口径空了 → 换成收藏歌单口径（type=1）重试一次。
                if listType == 0 && !triedCollectType {
                    triedCollectType = true
                    listType = 1
                    Log.info("酷狗", "歌单 \(listid) type=0 拿不到歌，改用收藏歌单口径 type=1 重试")
                    continue
                }
            }

            if keepLastPageOnly {
                // 空页（总数刚好是 pageSize 整数倍时的最后一页）不能覆盖已有末页数据。
                if !items.isEmpty { allItems = items }
            } else {
                allItems.append(contentsOf: items)
            }
            if items.count < pageSize { break }
            page += 1
        }

        var songs: [Song] = []
        for item in allItems {
            // 🔴 字段候选对齐 Beans mapTrack —— 云歌单的歌曲对象在不同接口/版本下
            // 字段名差异很大：搜索接口给 songname，歌单接口常常只给 filename。
            let hash = Self.string(item["hash"])
                ?? Self.string(item["Hash"])
                ?? Self.string(item["file_hash"])
                ?? Self.string(item["FileHash"])
                ?? Self.string(item["audio_hash"])
                ?? ""
            let filename = Self.string(item["filename"]) ?? Self.string(item["FileName"]) ?? ""
            let extra = item["extra"] as? [String: Any]

            var title = Self.string(item["songname"])
                ?? Self.string(item["song_name"])
                ?? Self.string(item["name"])
                ?? Self.string(item["title"])
                ?? ""
            // 🔴 v2.6.4：歌手名字段候选补全 —— 云歌单接口常常不给 singername，
            // 放在 author_name / author / singer / extra 里，导致歌单里歌手列全空。
            // 🔴 拆成两段 —— ?? 链太长（11 个）会让 Swift 类型检查器超时。
            let artistA: String? = Self.string(item["singername"])
                ?? Self.string(item["singer_name"])
                ?? Self.string(item["singerName"])
                ?? Self.string(item["author_name"])
                ?? Self.string(item["author"])
            let artistB: String? = Self.string(item["singer"])
                ?? Self.string(item["artist"])
                ?? Self.string(item["album_author"])
                ?? Self.string(extra?["singername"])
                ?? Self.string(extra?["singer_name"])
                ?? Self.string(extra?["author_name"])
            var artist: String = artistA ?? artistB ?? ""
            // 数组型歌手（Singers / SingerName 是数组时）
            if artist.isEmpty {
                if let names = item["Singers"] as? [String] {
                    artist = names.joined(separator: " / ")
                } else if let names = item["SingerName"] as? [String] {
                    artist = names.joined(separator: " / ")
                } else if let names = item["singers"] as? [String] {
                    artist = names.joined(separator: " / ")
                }
            }

            // 🔴 关键兜底：filename 形如「歌手 - 歌名(.mp3)」，
            // 歌单接口常常不单独给 songname/singername，全靠这里拆出来。
            if !filename.isEmpty {
                // 先去掉 .mp3 之类的后缀，再按分隔符拆 —— 分隔符兼容
                // " - " / " – " / "—" / "－" / "_"（不同接口版本用的都不一样）。
                let cleanName = Self.stripAudioExtension(filename)
                let separators = [" - ", " – ", " — ", "—", "－", "－ ", "_", " -"]
                var parts: [String] = []
                for sep in separators {
                    let comps = cleanName.components(separatedBy: sep)
                    if comps.count >= 2 { parts = comps; break }
                }
                if parts.count >= 2 {
                    if artist.isEmpty {
                        artist = Self.stripAudioExtension(parts[0].trimmingCharacters(in: .whitespaces))
                    }
                    if title.isEmpty || title == filename {
                        title = parts.dropFirst().joined(separator: " - ")
                            .trimmingCharacters(in: .whitespaces)
                    }
                } else if title.isEmpty {
                    title = cleanName
                }
            }
            if artist.isEmpty {
                artist = Self.string(item["h5_author_name"])
                    ?? Self.string(item["authors"])
                    ?? Self.string(item["author_name"])
                    ?? ""
            }
            // 🔴 v2.6.4：歌名末尾的 .mp3 一律去掉（接口直给的 songname 也可能带）
            title = Self.stripAudioExtension(title)
            artist = Self.stripAudioExtension(artist)

            // 🔴 v2.8.4：有的接口把「歌手 - 歌名」整串塞进 name/title 字段（songname 为空），
            // 结果列表第一行显示成「歌手名 歌名」、下面歌手列反而空着。两步规整：
            // ① artist 已知且标题以「artist + 分隔符」开头 → 剥掉前缀，标题只留歌名；
            // ② artist 为空且标题恰好按分隔符拆成两段 → 前段归 artist、后段归 title
            //    （只在两段时拆，避免误伤本来就带分隔符的混音版歌名）。
            if !artist.isEmpty {
                for sep in [" - ", " – ", " — ", "—", "－", "_"] {
                    if title.hasPrefix(artist + sep) {
                        let rest = title.dropFirst(artist.count + sep.count)
                            .trimmingCharacters(in: .whitespaces)
                        if !rest.isEmpty { title = rest }
                        break
                    }
                }
            } else {
                for sep in [" - ", " – ", " — ", "—", "－"] {
                    let comps = title.components(separatedBy: sep)
                    if comps.count == 2 {
                        let a = comps[0].trimmingCharacters(in: .whitespaces)
                        let t = comps[1].trimmingCharacters(in: .whitespaces)
                        if !a.isEmpty, !t.isEmpty, a.count <= 40 {
                            artist = a
                            title = t
                        }
                        break
                    }
                }
            }

            let album = Self.string(item["album_name"])
                ?? Self.string(item["albumname"])
                ?? Self.string(item["album"])
                ?? ""
            let durationSec: Double
            if let d = Self.deepInt(item, path: ["duration"]), d > 0 {
                durationSec = Double(d) / 1000.0
            } else if let d = Self.deepInt(item, path: ["timelength"]), d > 0 {
                durationSec = Double(d) / 1000.0
            } else { durationSec = 0 }

            // 🔴 v2.7.6：歌单条目里**同时**会给出专辑图和歌手头像，
            // 之前不区分，谁在前用谁 → 歌单里显示的是「歌手照片」而不是专辑封面。
            // 现在：先把候选里的歌手头像剔掉，只保留真正的专辑图。
            let coverA: String? = Self.string(item["album_sizable_cover"])
                ?? Self.string(item["sizable_cover"])
                ?? Self.string(item["album_cover"])
                ?? Self.string(item["album_img"])
                ?? Self.string(item["cover"])
            let coverB: String? = Self.string(item["pic"])
                ?? Self.string(item["img"])
                ?? Self.string(item["image"])
                ?? Self.string(item["pic_url"])
                ?? Self.string(item["img_url"])
                ?? Self.string(extra?["cover"])
                ?? Self.string(extra?["pic"])
            let coverRaw: String? = coverA ?? coverB
            let cover = coverRaw.flatMap { Self.looksLikeSingerPortrait($0) ? nil : $0 }

            if !hash.isEmpty, !title.isEmpty {
                songs.append(Song(
                    id: "kg:\(hash)",
                    title: title,
                    artist: artist,
                    album: album,
                    url: nil,
                    tags: ["酷狗", "kugou-list:\(listid)"],
                    duration: durationSec,
                    artworkURL: cover.flatMap { URL(string: $0.hasPrefix("http") ? $0 : "https://\($0)") },
                    source: .kugou,
                    kugouHash: hash,
                    kugouAlbumID: Self.string(item["album_id"]) ?? Self.string(item["albumid"]) ?? "",
                    // 🔴 v2.7.4：歌单里的 fileid —— 从歌单移出歌曲必须用它
                    // （/v4/delete_songs 的 data[] 只认 fileid）。
                    kugouFileID: Self.string(item["fileid"])
                        ?? Self.string(item["file_id"])
                        ?? Self.string(item["FileID"])
                        ?? Self.string(item["FileId"])
                        ?? ""
                ))
            } else if songs.isEmpty {
                Log.info("酷狗", "🔴 歌单条目缺 hash 或 title：keys=[\(item.keys.sorted().joined(separator: ","))]")
            }
        }
        Log.info("酷狗", "歌单 \(listid) 解析出 \(songs.count) 首歌")

        // 🔴 v3.1.19：两种口径都空时，再试公开歌单接口（部分收藏歌单的 listid
        //    恰好就是公开 specialid）。命中就直接返回，避免详情页白屏。
        if songs.isEmpty, !lastOnly, !firstPageOnly {
            if let pub = try? await specialSongs(specialID: listid), !pub.isEmpty {
                Log.info("酷狗", "歌单 \(listid) 走公开 special 接口兜底成功：\(pub.count) 首")
                return pub
            }
        }
        // 🔴 v2.8.1：不再在这里同步补齐歌手/封面 —— 那要按 hash/albumID 逐个反查
        // （几十~上百个网络往返，受 httpMaximumConnectionsPerHost=5 限制更慢），
        // 会卡住详情页首屏。改由调用方先拿这份解析结果秒开列表，再在后台调
        // `enrichPlaylistSongs` 补齐（封面/歌手随到随填，页面不再转圈等加载）。
        return songs
    }

    /// 🔴 v2.8.1：把「解析歌单」和「补齐歌手/封面」拆开。
    /// 解析很快（一次 get_list_all_file），补齐要按 hash/albumID 逐个反查，不能挡首屏。
    /// 详情页先拿 `playlistSongs` 的解析结果秒开列表，再在后台调这个方法补齐。
    /// 🔴 v2.8.2：新增 `onBatch` —— 每反查完一小批就把当前快照回调给页面，
    /// 歌手/封面**逐批随到随填**。之前是全部批次跑完才一次性写回，
    /// 几百首的歌单要等好几分钟才看得到补齐结果，看起来就像「一直获取不到歌手名」。
    func enrichPlaylistSongs(_ songs: [Song],
                             onBatch: (@MainActor @Sendable ([Song]) -> Void)? = nil) async -> [Song] {
        // 🔴 v2.7.5：云歌单里大量条目**不给** singername（歌手栏一片空白），
        // 也有些条目的 filename 被用户改成了奇怪的内容（拆出来的"歌手"其实是歌词句）。
        // 用 hash 反查 /api/v3/song/info 拿权威的歌名/歌手补齐 —— 只查「歌手缺失」
        // 和「歌手明显可疑」的条目，失败不阻塞。
        let withArtists = await enrichSongArtists(songs, onBatch: onBatch)
        // 🔴 v2.7.6：缺封面的按专辑 id 补真正的专辑封面（不能拿歌手头像顶上）。
        let enriched = await enrichSongCovers(withArtists, onBatch: onBatch)
        Log.info("酷狗", "歌单反查补齐后：\(enriched.filter { !$0.artist.isEmpty }.count)/\(enriched.count) 首有歌手，"
                 + "\(enriched.filter { $0.artworkURL != nil }.count)/\(enriched.count) 首有封面")
        return enriched
    }

    /// 🔴 v2.7.6：按专辑 id 批量补齐歌单里缺封面的歌曲（并发 6，带缓存去重）。
    ///
    /// 「歌手头像当封面」的修复分两步：① 解析时剔除歌手头像 URL；② 这里按 album_id
    /// 走 album/info 取真实专辑封面。只有专辑 id 也没有的歌才留空（显示占位音符）。
    private func enrichSongCovers(_ songs: [Song],
                                  onBatch: (@MainActor @Sendable ([Song]) -> Void)? = nil) async -> [Song] {
        var result = songs
        var candidates: [(Int, String)] = songs.enumerated()
            .filter { $0.element.artworkURL == nil && !$0.element.kugouAlbumID.isEmpty }
            .map { ($0.offset, $0.element.kugouAlbumID) }
        guard !candidates.isEmpty else { return result }

        let maxConcurrent = 6
        while !candidates.isEmpty {
            let batch = Array(candidates.prefix(maxConcurrent))
            candidates.removeFirst(min(maxConcurrent, candidates.count))
            let updates = await withTaskGroup(of: (Int, URL?).self,
                                              returning: [(Int, URL?)].self) { group in
                for entry in batch {
                    group.addTask { [weak self] in
                        guard let self else { return (entry.0, nil) }
                        let url = await self.albumCover(albumID: entry.1)
                        return (entry.0, url)
                    }
                }
                var collected: [(Int, URL?)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            for (offset, url) in updates {
                if let url, offset < result.count, result[offset].artworkURL == nil {
                    result[offset].artworkURL = url
                }
            }
            // 🔴 v2.8.2：每批补完立刻上屏，不等全部跑完（@MainActor 闭包，跨隔离要 await）
            await onBatch?(result)
        }
        Log.info("酷狗", "封面补齐：\(result.filter { $0.artworkURL != nil }.count)/\(result.count) 首有封面")
        return result
    }

    /// 🔴 v2.7.5：用 song/info 补齐歌单歌曲的歌手（并顺带拿 singerid 供写真用）。
    private func enrichSongArtists(_ songs: [Song],
                                   onBatch: (@MainActor @Sendable ([Song]) -> Void)? = nil) async -> [Song] {
        var result = songs
        var pending: [Int] = []
        for (i, song) in songs.enumerated() {
            let artist = song.artist.trimmingCharacters(in: .whitespaces)
            if artist.isEmpty || Self.looksLikeLyric(artist) {
                pending.append(i)
            }
        }
        guard !pending.isEmpty else { return result }

        // 分批并发 4 路反查（接口很轻，但歌单可能几百首，别把并发拉满）。
        // ⚠️ 结果用 task group 的返回值收集，**不在并发任务里改捕获的数组** ——
        // Swift 并发检查会报 "mutation of captured var"，CI 零警告即失败。
        let maxConcurrent = 4
        while !pending.isEmpty {
            let batch = Array(pending.prefix(maxConcurrent))
            pending.removeFirst(min(maxConcurrent, pending.count))
            // ⚠️ 必须用 let 快照：并发任务里捕获 var 会报
            // "reference to captured var in concurrently-executing code"（Swift 6 是错误）。
            let snapshot = result
            let updates = await withTaskGroup(of: (Int, Song)?.self,
                                              returning: [(Int, Song)].self) { group in
                for i in batch {
                    group.addTask { [weak self] in
                        guard let self else { return nil }
                        let hash = snapshot[i].kugouHash
                        guard let info = await self.songInfo(hash: hash) else { return nil }
                        var song = snapshot[i]
                        // 反查结果更权威：歌手直接覆盖（连"歌词句"那种错值也一并纠正）
                        if !info.singername.isEmpty { song.artist = info.singername }
                        if song.title.isEmpty || Self.looksLikeLyric(song.title) {
                            if !info.songname.isEmpty { song.title = info.songname }
                        }
                        if song.album.isEmpty && !info.albumName.isEmpty { song.album = info.albumName }
                        if song.kugouAlbumID.isEmpty && !info.albumID.isEmpty { song.kugouAlbumID = info.albumID }
                        // 🔴 v2.7.6/v2.8.1：song/info 的 imgurl 是**歌手头像**
                        // （singerimg.kugou.com/uploadpic/softhead/...），不是专辑图，
                        // 绝不能用它补封面（否则歌单里全是歌手照片，用户反馈过）。
                        // 封面统一交给 enrichSongCovers 按 albumID 走 album/info 取，这里不碰。
                        return (i, song)
                    }
                }
                var collected: [(Int, Song)] = []
                for await update in group {
                    if let update = update { collected.append(update) }
                }
                return collected
            }
            for (i, song) in updates {
                result[i] = song
            }
            // 🔴 v2.8.2：每批反查完立刻上屏，不等全部跑完（@MainActor 闭包，跨隔离要 await）
            await onBatch?(result)
        }
        return result
    }

    /// 🔴 v2.7.5：判断一个字符串"像不像歌词句"而不是歌手名。
    /// 特征：偏长（>8 字）、含中文标点/问号叹号、或整句是歌词。
    private static func looksLikeLyric(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.count > 8 { return true }
        if t.contains(where: { "，,。.！!？?、；;\"'“”‘’（）()".contains($0) }) { return true }
        return false
    }

    /// 🔴 v2.7.6：判断一个封面地址是不是「歌手头像」而不是专辑图。
    ///
    /// 酷狗很多接口（尤其是 `song/info` 的 `imgurl`、云歌单条目里的 `pic`）
    /// 在拿不到专辑图时会塞一张歌手头像回来，域名/路径特征非常固定：
    /// · `singerimg.kugou.com` —— 歌手图片专用域名
    /// · 路径里带 `softhead` / `authorhead` / `uploadpic`
    /// 之前不区分 → 歌单列表显示的是「歌手照片」而不是专辑封面（用户反馈）。
    static func looksLikeSingerPortrait(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty else { return true }
        if t.contains("singerimg.kugou.com") { return true }
        if t.contains("softhead") || t.contains("authorhead") { return true }
        if t.contains("/uploadpic/") { return true }
        return false
    }

    // MARK: - 深值提取工具（简化版，支持 a.b.c 路径链式取值）

    static func deepString(_ json: [String: Any], path: [String]) -> String? {
        var current: Any? = json
        for key in path {
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else {
                return nil
            }
        }
        if let s = current as? String, !s.isEmpty { return s }
        if let n = current as? NSNumber { return n.stringValue }
        return nil
    }

    static func deepInt(_ json: [String: Any], path: [String]) -> Int? {
        var current: Any? = json
        for key in path {
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else {
                return nil
            }
        }
        if let i = current as? Int { return i }
        if let n = current as? NSNumber { return n.intValue }
        if let s = current as? String { return Int(s) }
        return nil
    }

    static func deepArray(_ json: [String: Any], path: [String]) -> [[String: Any]]? {
        var current: Any? = json
        for key in path {
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else {
                return nil
            }
        }
        return current as? [[String: Any]]
    }

    private static func urlEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }

    /// 通用分页拉取工具 —— 直到返回数组少于 pageSize
    private func fetchAllPages(basePath: String,
                                host: String,
                                pageSize: Int,
                                extractItems: @escaping ([String: Any]) -> [[String: Any]],
                                paramsForPage: @escaping (Int) -> [String: String]) async throws -> [[String: Any]] {
        var all: [[String: Any]] = []
        for page in 1...50 {
            let params = paramsForPage(page)
            let raw = try await getRaw(path: basePath, host: host, params: params, headers: [:] as [String: String])
            let json = Self.extractJSONP(raw) ?? (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:] as [String: Any]
            let items = extractItems(json)
            all.append(contentsOf: items)
            if items.count < pageSize { break }
        }
        return all
    }
}

enum KugouError: LocalizedError {
    case badURL
    case httpStatus(Int)
    case decoding
    case parse(String)
    case playlistNotFound(String)
    case playlistEmpty(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "请求地址无效"
        case .httpStatus(let code): return "酷狗接口返回 \(code)"
        case .decoding: return "酷狗返回的数据解析失败"
        case .parse(let detail): return detail
        case .playlistNotFound(let id): return "歌单 \(id) 不存在或已被酷狗删除"
        case .playlistEmpty(let id): return "歌单 \(id) 是空歌单或私有歌单（需要登录酷狗才能导入）"
        }
    }
}

/// MV 条目（搜索 / 热门榜单统一模型）。
struct MVItem: Identifiable {
    let id: String
    let hash: String
    let title: String
    let artist: String
    let coverURL: URL?
    /// 时长（秒）
    let duration: Int
    let playCount: Int
}
