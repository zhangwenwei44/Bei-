import Foundation
import UIKit

/// 🔴 v3.2.4：自建歌单「自定义封面」。
///
/// 酷狗云端歌单封面由服务端按首曲/算法生成，没有开放写接口，所以这里做**本机自定义**：
/// 用户从相册选一张图 → 居中裁成正方形 → 压成 600px JPEG 存进 Caches/PlaylistCovers，
/// 按歌单 listid 索引。列表行、歌单详情大图、推荐页歌单卡都优先用它。
///
/// 用 Caches 目录而不是 Documents：封面是可以随时重新选的资源，不参与 iCloud 备份。
final class PlaylistCoverStore: ObservableObject {
    static let shared = PlaylistCoverStore()

    /// 变更计数：任何一张封面被设置/移除都 +1，观察者据此重绘。
    @Published private(set) var version: Int = 0

    private let dir: URL
    private var ids: Set<String> = []
    private var memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 80
        return c
    }()

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = caches.appendingPathComponent("PlaylistCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        ids = Set(names.compactMap { name -> String? in
            name.hasSuffix(".jpg") ? String(name.dropLast(4)) : nil
        })
    }

    // MARK: 读取

    func hasCover(for listid: String) -> Bool {
        ids.contains(Self.fileKey(listid))
    }

    /// 取自定义封面（内存命中直接返回，否则同步读盘一次并缓存）。
    /// 图都是 600px 的 JPEG（几十 KB），列表行同步读一次可接受；之后走内存。
    func image(for listid: String) -> UIImage? {
        let key = Self.fileKey(listid)
        guard ids.contains(key) else { return nil }
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let url = dir.appendingPathComponent(key + ".jpg")
        guard let data = try? Data(contentsOf: url),
              let img = UIImage(data: data) else { return nil }
        memory.setObject(img, forKey: key as NSString)
        return img
    }

    /// 换了封面后用来打破封面缓存 / 视图 identity 的短标记。
    func token(for listid: String) -> String {
        guard ids.contains(Self.fileKey(listid)) else { return "-" }
        let url = dir.appendingPathComponent(Self.fileKey(listid) + ".jpg")
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return String(Int(date))
    }

    // MARK: 写入 / 移除

    func set(_ image: UIImage, for listid: String) {
        let side: CGFloat = 600
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let square = renderer.image { _ in
            let w = max(1, image.size.width)
            let h = max(1, image.size.height)
            let scale = max(side / w, side / h)
            let dw = w * scale
            let dh = h * scale
            image.draw(in: CGRect(x: (side - dw) / 2, y: (side - dh) / 2, width: dw, height: dh))
        }
        guard let data = square.jpegData(compressionQuality: 0.86) else { return }
        let key = Self.fileKey(listid)
        let url = dir.appendingPathComponent(key + ".jpg")
        do {
            try data.write(to: url, options: .atomic)
            ids.insert(key)
            memory.setObject(square, forKey: key as NSString)
            version &+= 1
            Log.info("歌单封面", "已设置自定义封面 listid=\(listid) \(data.count)B")
        } catch {
            Log.warn("歌单封面", "写盘失败 listid=\(listid)：\(error.localizedDescription)")
        }
    }

    func remove(for listid: String) {
        let key = Self.fileKey(listid)
        let url = dir.appendingPathComponent(key + ".jpg")
        try? FileManager.default.removeItem(at: url)
        ids.remove(key)
        memory.removeObject(forKey: key as NSString)
        version &+= 1
        Log.info("歌单封面", "已恢复默认封面 listid=\(listid)")
    }

    /// listid 里可能有 `/`、`:` 等文件名非法字符 → 统一转成十六进制串。
    private static func fileKey(_ listid: String) -> String {
        listid.unicodeScalars.map { String($0.value, radix: 16) }.joined()
    }
}
