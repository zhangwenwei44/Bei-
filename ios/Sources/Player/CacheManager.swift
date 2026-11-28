import Foundation
import UIKit

/// 🔴 v3.0.14：缓存管理 —— 按用途分类统计本机占用大小，并支持逐项清理。
///
/// 分类口径（与磁盘目录一一对应，避免把用户已下载的歌曲误当成可清缓存）：
/// · 下载歌曲：Documents/Aurora Downloads（用户主动下载的音频，清理会移除歌曲本体）
/// · 图片缓存：Caches/Artwork（本地导入抽出的兜底封面/内嵌封面缓存）
/// · 播放缓存：Caches 目录下除 Artwork 外的系统/播放器临时文件 + URLCache 网络响应
/// · 其他缓存：运行日志、本地备份包、推荐页首屏快照等杂项
///
/// 所有统计/清理都在后台队列跑，纯文件 IO，不碰 @Published；UI 拉取后再回主线程刷新。
final class CacheManager: ObservableObject {
    static let shared = CacheManager()

    enum Category: String, CaseIterable, Identifiable {
        case downloads
        case images
        case playback
        case other

        var id: String { rawValue }

        var title: String {
            switch self {
            case .downloads: return "下载歌曲"
            case .images:    return "图片缓存"
            case .playback:  return "播放缓存"
            case .other:     return "其他缓存"
            }
        }

        var subtitle: String {
            switch self {
            case .downloads: return "已下载到本机的音频文件"
            case .images:    return "封面 / 歌手写真等图片缓存"
            case .playback:  return "播放临时文件与网络响应缓存"
            case .other:     return "运行日志、本地备份、推荐页快照"
            }
        }
    }

    /// 每类当前占用字节数（0 = 尚未统计完成）。
    @Published var sizes: [Category: Int64] = [:]
    @Published private(set) var refreshing = false

    private let fm = FileManager.default

    // MARK: - 目录定位

    private var downloadsDir: URL { DownloadManager.directory() }

    private var cachesDir: URL {
        fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    private var artworkDir: URL { cachesDir.appendingPathComponent("Artwork", isDirectory: true) }

    private var documentsDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: - 统计

    /// 后台重新统计所有分类大小，完成后回主线程刷新 `sizes`。
    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var result: [Category: Int64] = [:]
            result[.downloads] = Self.size(ofDirectory: self.downloadsDir)
            result[.images] = Self.size(ofDirectory: self.artworkDir)
            result[.playback] = Self.playbackCacheSize(artworkDir: self.artworkDir)
            result[.other] = Self.otherCacheSize(documentsDir: self.documentsDir)
            DispatchQueue.main.async {
                self.sizes = result
                self.refreshing = false
            }
        }
    }

    /// 某分类当前展示大小；未统计到时按 0 处理。
    func size(of category: Category) -> Int64 { sizes[category] ?? 0 }

    // MARK: - 清理

    /// 清理指定分类。完成后返回释放的字节数（估算）。
    func clear(_ category: Category) -> Int64 {
        let freed: Int64
        switch category {
        case .downloads:
            // 走 DownloadManager 正式删除流程，连同索引/侧车/曲库登记一起清掉。
            freed = Self.size(ofDirectory: downloadsDir)
            DispatchQueue.main.async { DownloadManager.shared.clearAll() }

        case .images:
            freed = Self.size(ofDirectory: artworkDir)
            Self.removeDirectoryContents(artworkDir)

        case .playback:
            freed = Self.playbackCacheSize(artworkDir: artworkDir)
            Self.removeCachesExceptArtwork(cachesDir: cachesDir, artworkDir: artworkDir)
            URLCache.shared.removeAllCachedResponses()

        case .other:
            freed = Self.otherCacheSize(documentsDir: documentsDir)
            Self.removeOtherCache(documentsDir: documentsDir)
        }
        // 清理后重新统计（后台）。
        refresh()
        return freed
    }

    // MARK: - 目录大小计算

    private static func size(ofDirectory url: URL) -> Int64 {
        guard fmSafe.fileExists(atPath: url.path) else { return 0 }
        guard let entries = try? fmSafe.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else { return 0 }
        var total: Int64 = 0
        for entry in entries {
            var isDir: ObjCBool = false
            if fmSafe.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue {
                total += size(ofDirectory: entry)
            } else if let size = try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static let fmSafe = FileManager.default

    /// 播放缓存：Caches 下除 Artwork 外的全部内容 + URLCache 磁盘/内存占用。
    private static func playbackCacheSize(artworkDir: URL) -> Int64 {
        let caches = fmSafe.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        guard let entries = try? fmSafe.contentsOfDirectory(
            at: caches, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else {
            return urlCacheSize()
        }
        var total: Int64 = urlCacheSize()
        for entry in entries {
            if entry.path == artworkDir.path { continue }
            var isDir: ObjCBool = false
            if fmSafe.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue {
                total += size(ofDirectory: entry)
            } else if let size = try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func urlCacheSize() -> Int64 {
        let cache = URLCache.shared
        return Int64(cache.currentDiskUsage) + Int64(cache.currentMemoryUsage)
    }

    /// 其他缓存：日志目录、本地备份目录、推荐页快照 json。
    private static func otherCacheSize(documentsDir: URL) -> Int64 {
        var total: Int64 = 0
        let logs = documentsDir.appendingPathComponent("Logs", isDirectory: true)
        total += size(ofDirectory: logs)
        let backups = documentsDir.appendingPathComponent("Backups", isDirectory: true)
        total += size(ofDirectory: backups)
        let feed = documentsDir.appendingPathComponent("discover_feed_cache.json")
        if let size = try? feed.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            total += Int64(size)
        }
        return total
    }

    // MARK: - 清理实现

    private static func removeDirectoryContents(_ dir: URL) {
        guard fmSafe.fileExists(atPath: dir.path) else { return }
        guard let entries = try? fmSafe.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for entry in entries { try? fmSafe.removeItem(at: entry) }
    }

    private static func removeCachesExceptArtwork(cachesDir: URL, artworkDir: URL) {
        guard let entries = try? fmSafe.contentsOfDirectory(at: cachesDir, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.path != artworkDir.path {
            try? fmSafe.removeItem(at: entry)
        }
    }

    private static func removeOtherCache(documentsDir: URL) {
        let logs = documentsDir.appendingPathComponent("Logs", isDirectory: true)
        try? fmSafe.removeItem(at: logs)
        let backups = documentsDir.appendingPathComponent("Backups", isDirectory: true)
        try? fmSafe.removeItem(at: backups)
        let feed = documentsDir.appendingPathComponent("discover_feed_cache.json")
        try? fmSafe.removeItem(at: feed)
    }

    // MARK: - 格式化

    static func formattedByteCount(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let b = Double(bytes)
        let units = ["B", "KB", "MB", "GB"]
        var value = b
        var idx = 0
        while value >= 1024, idx < units.count - 1 {
            value /= 1024
            idx += 1
        }
        if idx == 0 { return "\(Int(bytes)) B" }
        return String(format: "%.1f %@", value, units[idx])
    }
}
