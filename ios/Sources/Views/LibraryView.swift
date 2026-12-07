import SwiftUI
import AVFoundation
import UIKit
import UniformTypeIdentifiers

// MARK: - 🔴 2026-11-13：我的音乐顶部卡片自定义背景图

/// 存到 Documents，重装 / 重启 App 都还在；只放一份压缩后的 JPEG，不占多少空间。
/// 🔴 2026-11-13：不再是 `private` —— 实验室页要复用它来设置卡片背景。
final class ProfileCardBackground: ObservableObject {
    static let shared = ProfileCardBackground()

    @Published private(set) var image: UIImage?

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("profile_card_bg.jpg")
    }()

    /// 🔴 2026-11-14 第十三轮：卡片默认背景改成用户指定的那张图（随包内置）。
    ///    没换过背景 / 点「恢复默认」都用它；用户从相册选的图仍只存本机 Documents。
    static var bundledDefault: UIImage? { UIImage(named: "CardDefaultBg") }

    private init() {
        // 🔴 一次性迁移：换成这张新默认背景时，清掉可能残留的旧自定义图，
        //    保证覆盖安装后用户也能直接看到新默认（之后用户再自己选图不会被清）。
        let flagKey = "aurora.cardBg.defaultOnepieceV1"
        if !UserDefaults.standard.bool(forKey: flagKey) {
            try? FileManager.default.removeItem(at: fileURL)
            UserDefaults.standard.set(true, forKey: flagKey)
        }
        // 🔴 只解限尺寸缩略图：卡片实际只有 358×156pt，
        //    整张解 1400px JPEG 会在主线程白占几 MB（推荐页 / 我的音乐偶发卡顿）。
        image = BannerConfig.thumbnail(from: fileURL, maxPixel: 900) ?? Self.bundledDefault
    }

    func set(_ picked: UIImage) {
        let scaled = Self.scaled(picked, maxSide: 1400)
        guard let data = scaled.jpegData(compressionQuality: 0.82) else { return }
        try? data.write(to: fileURL, options: .atomic)
        image = BannerConfig.thumbnail(from: fileURL, maxPixel: 900)
                ?? UIImage(data: data) ?? Self.bundledDefault
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        image = Self.bundledDefault
    }

    /// 缩到 1400px 长边再落盘，避免 4000×3000 原图解码后占几十 MB 内存。
    private static func scaled(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide else { return image }
        let ratio = maxSide / longest
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// 🔴 2026-11-09：酷狗大歌单后台补齐时的「上屏节流器」。
/// 576 首歌单每反查完一小批（4~6 首）都会回调一次 onBatch，若每批都整体替换
/// `songs`，主线程会在几分钟内被反复打断 → 滚动掉帧。用时间戳把上屏频率压到
/// 每 interval 一次；缓存仍每批都写，结果不丢。
/// NSLock 保护（回调可能来自任意并发上下文），标 @unchecked Sendable。
private final class BatchThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastFlush: Date = .distantPast

    func shouldFlush(interval: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(lastFlush) >= interval else { return false }
        lastFlush = now
        return true
    }
}

/// 曲库页 —— 🔴 v2.7.7：顶栏「我的音乐」板块已按需求移除，只保留酷狗音乐；
/// 「下载歌曲」入口挪到歌单列表后面。
struct LibraryView: View {
    @ObservedObject private var kugouAuth = KugouAuth.shared

    var body: some View {
        KugouLibraryPage()
            .background(AppStyle.background)
            .navigationTitle("")  // 不要大字标题，保持顶栏简洁
            .navigationBarTitleDisplayMode(.inline)
            .kugouNavigationBarTint()
            // 🔴 v2.8.0：顶栏右上角的账号头像移除（和页内账号卡片重复），
            // 登录入口改由页内账号卡片承担（未登录时点卡片弹出扫码登录）。
    }
}

// MARK: - 酷狗账号卡片（🔴 v2.7.7：默认收藏上面加的用户信息卡）

private struct KugouProfileCard: View {
    @ObservedObject private var kugouAuth = KugouAuth.shared
    @ObservedObject private var cardBackground = ProfileCardBackground.shared
    // 🔴 2026-11-14：卡片左侧改显示本机设备ID + 授权激活状态（原「今日 N 首 / N 分」移除）。
    @ObservedObject private var license = SessionVault.shared
    // 🔴 2026-11-13：当前音频输出设备（蓝牙耳机图标 + 设备名）
    @ObservedObject private var audioRoute = AudioRouteMonitor.shared

    @State private var showDeviceRename = false
    @State private var deviceNameDraft = ""

    var body: some View {
        // 🔴 2026-11-13：卡片右上角的齿轮设置按钮已移除，
        //    背景设置统一搬到「推荐 → 实验室」里，实验室已开放、无需验证。
        Group {
            if kugouAuth.isLoggedIn {
                NavigationLink {
                    KugouAccountCenter()
                } label: {
                    cardLabel
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    NotificationCenter.default.post(name: .auroraShowKugouLogin, object: nil)
                } label: {
                    cardLabel
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        // 🔴 改名弹窗挂在外层 Group（不要挂在 NavigationLink 的 label 里，iOS 15 上偶尔弹不出来）。
        .alert("修改设备名称", isPresented: $showDeviceRename) {
            TextField("设备名称", text: $deviceNameDraft)
            Button("保存") { audioRoute.setDisplayName(deviceNameDraft) }
            Button("恢复默认") { audioRoute.resetDisplayName() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("只改本机显示的名字，不会修改系统蓝牙设置。")
        }
    }

    // 🔴 2026-11-13：自定义背景图上深色文字会被图吃掉（用户实测昵称 / 统计都看不清）。
    //    统一切成白字 + 深色压暗 + 文字投影；没换背景时保持原来的深色文字。
    private var onImage: Bool { cardBackground.image != nil }
    private var titleColor: Color { onImage ? .white : AppStyle.primaryText }
    private var subtitleColor: Color { onImage ? Color.white.opacity(0.90) : AppStyle.secondaryText }
    private var faintColor: Color { onImage ? Color.white.opacity(0.78) : AppStyle.tertiaryText }
    private var iconColor: Color { onImage ? .white : AppStyle.accent }
    private var chipFill: Color { onImage ? Color.black.opacity(0.32) : AppStyle.accent.opacity(0.12) }
    private var chipText: Color { onImage ? .white : AppStyle.accent }

    private var cardLabel: some View {
        // 🔴 2026-11-14 第十三轮：按用户纠正，设备ID / 已激活【改回原来的位置】
        //    （分隔线下方、卡片左侧，上下两行左对齐），不是全部挤在底部那一行。
        //    蓝牙仍在左下、左边缘与上面两行对齐（x=14），胶囊背景已移除。
        VStack(alignment: .leading, spacing: 12) {
            // 头像 + 昵称 + VIP + 副标题 + 箭头
            HStack(spacing: 12) {
                // 🔴 v2.9.3：未登录也展示酷狗品牌图标（之前 fallback 成通用音符占位）。
                if kugouAuth.isLoggedIn {
                    CoverImage(url: kugouAuth.avatarURL,
                               fallbackKeys: ["kg-avatar"],
                               seed: kugouAuth.nickname.isEmpty ? kugouAuth.userId : kugouAuth.nickname,
                               size: 54, corner: 5)
                } else {
                    Image("KugouLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .background(Color.white.opacity(0.001)) // 透明底，避免 clip 露出背景
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(kugouAuth.isLoggedIn ? (kugouAuth.nickname.isEmpty ? kugouAuth.userId : kugouAuth.nickname) : "登录酷狗账号")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                            .modifier(CardTextShadow(onImage: onImage))
                        if kugouAuth.isVip {
                            Text("VIP")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color(red: 1.0, green: 0.72, blue: 0.18), in: Capsule())
                        }
                    }
                    Text(kugouAuth.isLoggedIn ? "已登录酷狗 · 音乐随行" : "点这里扫码登录，同步酷狗歌单")
                        .font(.system(size: 11))
                        .foregroundStyle(subtitleColor)
                        .modifier(CardTextShadow(onImage: onImage))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(faintColor)
                    .modifier(CardTextShadow(onImage: onImage))
            }

            // 🔴 原「今日 N 首 / N 分」统计整块移除，左侧改成本机设备ID + 激活状态。
            //    设备ID与酷狗账号无关，未登录也常显；恢复成分隔线下方的左对齐两行。
            Divider()
                .background(onImage ? Color.white.opacity(0.45) : Color.clear)
            HStack(spacing: 10) {
                deviceStatus
                Spacer(minLength: 0)
                if kugouAuth.isVip { tagChip("会员") }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        // 🔴 2026-11-13：卡片改成与推荐页横幅**一样大**（左右各 16pt、16:7 比例）。
        //    用实测的横幅公式，换机型也不会错位；内容保持顶部对齐，多出的空间留给背景图。
        .frame(height: (UIScreen.main.bounds.width - 32) * 7 / 16, alignment: .top)
        // 🔴 `.background(_:in:)` 只收 ShapeStyle，传 ZStack 会编译失败；
        //    改用 ViewBuilder 形式 + 内部 clipShape（iOS 15 可用）。
        .background {
            ZStack {
                LinearGradient(colors: [AppStyle.accent.opacity(0.18), AppStyle.accent.opacity(0.07)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let bg = cardBackground.image {
                    GeometryReader { geo in
                        Image(uiImage: bg)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    }
                    // 🔴 白纱 + 深色文字是死路（白纱压不住深色图、白字又看不清）。
                    //    改成「上下深、中间浅」的暗色渐变 + 左侧再压一层，
                    //    保证顶部昵称 / 底部统计的白字在任何照片上都读得出来。
                    LinearGradient(colors: [Color.black.opacity(0.48),
                                            Color.black.opacity(0.16),
                                            Color.black.opacity(0.44)],
                                   startPoint: .top, endPoint: .bottom)
                    LinearGradient(colors: [Color.black.opacity(0.26), Color.clear],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(onImage ? Color.white.opacity(0.30) : AppStyle.accent.opacity(0.15), lineWidth: 1)
        )
        // 🔴 蓝牙单独放左下：左边缘 x=14 与上方设备ID / 已激活左对齐，
        //    位置更靠下（bottom 6），且已去掉胶囊底板，不会再压住「已激活 · 永久」。
        .overlay(alignment: .bottomLeading) {
            if audioRoute.isBluetoothConnected {
                bluetoothChip
                    .padding(.leading, 14)
                    .padding(.bottom, 6)
            }
        }
        .contentShape(Rectangle())
    }

    /// 🔴 蓝牙设备条（卡片左下角浮层，左边缘与上方设备ID 对齐）。
    /// 胶囊底板已整块移除，只剩呼吸蓝牙图标 + 设备名；点整条仍可改名。
    private var bluetoothChip: some View {
        HStack(spacing: 6) {
            // 呼吸图标只动绘制层（固定 frame），不会把文字推来推去。
            BreathingBluetoothIcon(size: 15, color: iconColor)
            Text(audioRoute.deviceName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(chipText)
                .lineLimit(1)
        }
        .modifier(CardTextShadow(onImage: onImage))
        .contentShape(Rectangle())
        // 整张卡片是 NavigationLink / Button 的 label，嵌套 Button 会和外链抢点击。
        .highPriorityGesture(TapGesture().onEnded {
            deviceNameDraft = audioRoute.deviceName
            showDeviceRename = true
        })
    }

    /// 🔴 设备ID + 激活状态（分隔线下方，卡片左侧，上下两行左对齐）。
    /// · 6 位数字专属 ID 由完整设备码稳定派生；「已激活 · 永久」为授权状态。
    /// · 已激活的设备在设备ID后面显示内置 VIP 标识（金色豪华 VIP，透明底）。
    /// · 点一下仍复制**完整设备码** —— 换授权码必须用完整码，6 位数只是展示。
    private var deviceStatus: some View {
        let activated = license.unsealed
        let dot = activated ? Color(red: 0.16, green: 0.76, blue: 0.38)
                            : Color(red: 1.0, green: 0.36, blue: 0.36)
        return HStack(spacing: 7) {
            Image(systemName: "shield.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(activated ? (onImage ? Color.white : dot) : dot)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text("设备ID \(license.displayMachine)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    if activated {
                        // 🔴 2026-11-15 第十七轮：用户要求「VIP 标签改小点」。
                        //    保留第十六轮的香槟金徽章观感，整体缩一档：
                        //    徽标高 14→10、内边距 6/2→4/1、描边/投影同步收细。
                        Image("VipBadge")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 10)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(
                                    LinearGradient(colors: [
                                        Color(red: 1.00, green: 0.98, blue: 0.91),
                                        Color(red: 1.00, green: 0.91, blue: 0.70)
                                    ], startPoint: .top, endPoint: .bottom)
                                )
                            )
                            .overlay(Capsule().stroke(
                                Color(red: 0.85, green: 0.68, blue: 0.32).opacity(0.85),
                                lineWidth: 0.6))
                            .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 1)
                            .accessibilityLabel("VIP")
                    }
                }
                // 🔴 2026-11-15：用户要求「已激活前面的绿色圆点不要」，只留文字。
                Text(activated ? "已激活 · 永久" : "未激活")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
            }
        }
        .modifier(CardTextShadow(onImage: onImage))
        .contentShape(Rectangle())
        // 整张卡片是 NavigationLink / Button 的 label：用高优先级手势复制，
        // 既不会和外链抢点击，也不嵌套 Button（iOS 15 上嵌套按钮容易失效）。
        .highPriorityGesture(TapGesture().onEnded {
            UIPasteboard.general.string = license.machineID
            Haptics.light()
        })
    }

    private func tagChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(chipText)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(chipFill, in: Capsule())
            .modifier(CardTextShadow(onImage: onImage))
    }
}

/// 自定义背景图上的白字投影（没换图时完全不加，保持原来的清爽观感）。
private struct CardTextShadow: ViewModifier {
    let onImage: Bool
    func body(content: Content) -> some View {
        content.shadow(color: onImage ? Color.black.opacity(0.75) : Color.clear,
                       radius: onImage ? 2 : 0, x: 0, y: 1)
    }
}

// MARK: - 🔴 v2.8.3 曲库板块（自建歌单 / 收藏歌单 / 下载歌曲）

private enum KugouSection: String, CaseIterable, Identifiable {
    case created = "自建歌单"
    case fav = "收藏歌单"
    case album = "收藏专辑"
    // 🔴 2026-11-18：用户要求我的音乐页「下载歌曲」分段显示名改成「我的音乐」。
    //    rawValue 仍保留 "下载歌曲" 作为 case 标识（内部判断不变），只改展示文案 title。
    case download = "下载歌曲"
    var id: String { rawValue }
    var title: String { self == .download ? "我的音乐" : rawValue }
}

// MARK: - 下载歌曲列表（🔴 v2.8.3：从独立页面改为可内嵌的列表，供「下载歌曲」板块直接展示）

/// 下载歌曲按首字母分组（A–Z；非字母归到 #）。
private struct SongGroup: Identifiable {
    let letter: String
    let songs: [Song]
    var id: String { letter }
}

private struct DownloadsList: View {
    @EnvironmentObject private var store: PlayerStore
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared

    /// 外部传入已分好组的歌曲（由 KugouLibraryPage 计算，便于 A–Z 索引导航）。
    let groups: [SongGroup]
    /// 播放时使用的完整队列。nil = 下载列表；本地导入页只播导入的歌。
    var playQueue: [Song]?
    var queueTitle: String = "下载歌曲"
    /// 🔴 2026-11-09：搜索无结果时不能用「还没有下载」这个文案。
    var emptyTitle: String = "还没有下载"
    var emptyMessage: String = "在歌曲菜单里选「下载」"

    init(groups: [SongGroup],
         playQueue: [Song]? = nil,
         queueTitle: String = "下载歌曲",
         emptyTitle: String = "还没有下载",
         emptyMessage: String = "在歌曲菜单里选「下载」") {
        self.groups = groups
        self.playQueue = playQueue
        self.queueTitle = queueTitle
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
    }

    var body: some View {
        if groups.isEmpty {
            EmptyStateView(icon: "arrow.down.circle", title: emptyTitle, message: emptyMessage)
                .padding(.top, 60)
        } else {
            // 🔴 v2.9.9：按用户要求改成「搜索歌曲列表样式」——每首歌是独立的白色圆角卡片、
            // 卡片之间留间距，漂浮在页面淡蓝渐变背景上（不再是一整块灰面板）。
            // A–Z 分组、带 id 的分组抬头（供右侧字母索引 scrollTo 定位）、当前播放声波全部保留。
            LazyVStack(spacing: 0) {
                ForEach(groups) { group in
                    // 🔴 v2.9.11：左侧不再显示分组字母抬头（用户要求），
                    // 仅保留右侧 A–Z 索引（id 锚点供 scrollTo 定位）。
                    VStack(spacing: 0) {
                        ForEach(group.songs) { song in
                            downloadRow(song)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 3)
                        }
                    }
                    .id("sec-\(group.letter)")
                    .padding(.top, 8)
                }
            }
        }
    }

    private func downloadRow(_ song: Song) -> some View {
        // 左滑删除（删本地文件 + 移出下载列表）
        SwipeToDeleteRow(onDelete: {
            downloads.delete(song)
            Haptics.light()
        }) {
            HStack(spacing: 12) {
                // 🔴 v2.9.8：播放只绑在「封面 + 歌名」这一块上，
                // 收藏 / 三点作为兄弟按钮（不是嵌套在播放按钮里），
                // 三者点击区域互不重叠 → 彻底杜绝误触整行播放。
                Button {
                    guard let index = (playQueue ?? library.downloads).firstIndex(where: { $0.id == song.id }) else { return }
                    store.setQueueOrigin(id: queueTitle == "本地导入" ? "local:import" : "downloads", title: queueTitle)
        store.play(playQueue ?? library.downloads, startAt: index); Haptics.soft()
                } label: {
                    HStack(spacing: 12) {
                        CoverImage(url: song.artworkURL,
                                   fallbackKeys: song.coverFallbackKeys,
                                   seed: "\(song.artist)-\(song.title)",
                                   size: 56, corner: 5)
                        // 🔴 2026-11-15：与播放队列一致的「封面压暗 + 白色三柱」播放动效。
                        .overlay {
                            if store.current?.id == song.id {
                                NowPlayingCoverBars(isPlaying: store.isPlaying)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(song.cleanTitle)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(store.current?.id == song.id ? AppStyle.accent : AppStyle.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            // 🔴 3.0.0：「本地」标签换成与播放页 VIP / 音质标签同款的灰色胶囊，
                            //    并真正紧跟歌手名字后面（歌手名不再用 maxWidth 把标签推到行尾）。
                            //    这一页本来全是已下载歌曲，直接显示，不再只认 source == .local。
                            HStack(spacing: 6) {
                                Text(song.artist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppStyle.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .layoutPriority(1)
                                LocalTag()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .layoutPriority(1)

                // 收藏（独立按钮，绝不触发播放）
                Button {
                    _ = library.toggleFavorite(song)
                    Haptics.light()
                } label: {
                    Image(systemName: library.isFavorite(song) ? "heart.fill" : "heart")
                        .font(.system(size: 16))
                        .foregroundStyle(library.isFavorite(song) ? AppStyle.like : AppStyle.tertiaryText)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)

                // 🔴 2026-11-08：和其它歌曲列表统一的三点竖「更多」菜单
                //（加入酷狗歌单 / 下载 / 下一首播放；已下载的歌带「删除下载」）。
                SongMoreMenu(song: song, buttonSize: 40, tint: AppStyle.secondaryText)
            }
            // 🔴 v2.9.9：每行是一张独立的白色圆角卡片（搜索歌曲列表样式），
            // 卡片间距由外层 .padding(.vertical, 3) 控制；圆角卡片铺满宽度，盖住身后红色删除按钮。
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppStyle.surface)
            )
        }
    }

    // MARK: 分组

    /// 按首字母分组并组内按歌名排序。
    static func makeGroups(_ songs: [Song]) -> [SongGroup] {
        var map: [String: [Song]] = [:]
        for song in songs {
            let key = Self.letter(for: song.cleanTitle)
            map[key, default: []].append(song)
        }
        let letters = map.keys.sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs < rhs
        }
        return letters.map { letter in
            let sorted = map[letter]!.sorted {
                $0.cleanTitle.localizedStandardCompare($1.cleanTitle) == .orderedAscending
            }
            return SongGroup(letter: letter, songs: sorted)
        }
    }

    /// 取首字母用于分组：拉丁字母取其大写；中文等用**拼音首字母**，
    /// 这样 A–Z 索引导航对中文歌也生效（如「大花轿」归到 D、「红日」归到 H）。
    /// 数字 / 符号 / 无法转拼音的字符才归到 #。
    static func letter(for title: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first else { return "#" }
        let s = String(first).uppercased()
        let isLatinLetter = s.rangeOfCharacter(from: .letters) != nil
            && s >= "A" && s <= "Z"
        if isLatinLetter { return s }
        // 非拉丁（中文等）：转拼音后取首字母
        let mutable = NSMutableString(string: t) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).trimmingCharacters(in: .whitespacesAndNewlines)
        if let pf = latin.first {
            let ps = String(pf).uppercased()
            if ps >= "A" && ps <= "Z" { return ps }
        }
        return "#"
    }
}

/// 下载列表右侧的 A–Z 快速索引（点击跳到对应分组）。
private struct DownloadIndex: View {
    let letters: [String]
    let proxy: ScrollViewProxy

    var body: some View {
        VStack(spacing: 2) {
            ForEach(letters, id: \.self) { letter in
                Button {
                    withAnimation { proxy.scrollTo("sec-\(letter)", anchor: .top) }
                    Haptics.light()
                } label: {
                    Text(letter)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppStyle.tertiaryText)
                        .frame(width: 16, height: 14)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - 酷狗音乐页面

private struct KugouLibraryPage: View {
    @ObservedObject private var kugouAuth = KugouAuth.shared
    @ObservedObject private var library = LibraryStore.shared
    @State private var playlists: [KugouClient.KugouPlaylist] = []
    @State private var isLoading = false
    @State private var errorMsg: String?
    // 🔴 v2.6.3：扫码登录的免责声明弹窗已移除（用户要求），
    // 点「扫码登录」直接拉起扫码页。
    // 🔴 v2.6.4：已加载标记 —— 之前每次切到「酷狗音乐」Tab 都会重新拉一遍歌单，
    // 用户反馈"每次进都刷新"。现在只有首次进入 / 登录成功 / 下拉刷新才请求。
    @State private var hasLoaded = false
    /// 🔴 v2.7.6：新建歌单（弹窗输入歌单名）
    @State private var showCreate = false
    @State private var newPlaylistName = ""
    /// 待删除的歌单（点了删除先确认）
    @State private var pendingDelete: KugouClient.KugouPlaylist?
    /// 新建/删除失败的提示
    @State private var actionError: String?
    @State private var isWorking = false
    /// 🔴 v2.7.7：重命名歌单
    @State private var renameID: String?
    @State private var renameName = ""
    /// 🔴 v2.8.3：曲库板块滑块（自建歌单 / 收藏歌单 / 下载歌曲）
    @State private var section: KugouSection = .created

    /// 下载歌曲分组：开关开启时按首字母（拼音首字母）分组 + A–Z 索引；
    /// 关闭时按下载顺序平铺（单组、无索引）。
    /// 开关只留在「设置」页；「我的音乐」这一行已按用户要求改成搜索框（2026-11-09）。
    @AppStorage("aurora.downloadAlphabeticalSort") private var downloadAlphabeticalSort = false
    /// 🔴 2026-11-09：只搜索**当前下载列表**的关键词（不触发网络搜索、不影响其它板块）。
    @State private var downloadQuery = ""
    /// 🔴 2026-11-17：导入入口合并进「下载歌曲」板块（用户要求不再单独分页）。
    @State private var importNotice: String?

    private static let importContentTypes: [UTType] = {
        var types: [UTType] = [.audio]
        for ext in ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "caf", "ogg", "opus", "ape", "wma"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }()

    // 🔴 2026-11-17：本地导入入口并入「下载歌曲」板块（设置页入口同时保留）。

    private var downloadSearchText: String {
        downloadQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按歌名 / 歌手 / 专辑过滤本地下载列表。
    private var filteredDownloads: [Song] {
        let q = downloadSearchText
        guard !q.isEmpty else { return library.downloads }
        return library.downloads.filter { song in
            song.cleanTitle.localizedCaseInsensitiveContains(q)
            || song.artist.localizedCaseInsensitiveContains(q)
            || song.album.localizedCaseInsensitiveContains(q)
        }
    }

    private var downloadGroups: [SongGroup] {
        let source = filteredDownloads
        guard !source.isEmpty else { return [] }
        // 搜索时平铺结果（不再按首字母分组，右侧索引也隐藏）；清空后恢复原排序设置。
        if !downloadSearchText.isEmpty {
            return [SongGroup(letter: "", songs: source)]
        }
        if downloadAlphabeticalSort {
            return DownloadsList.makeGroups(source)
        }
        return [SongGroup(letter: "", songs: source)]
    }

    var body: some View {
        Group {
            if kugouAuth.needsRelogin {
                // 🔴 登录态失效（旧域签发的 token / 服务端返回 20017）：
                // 不走歌单列表 —— 否则用户只会看到空列表，以为是歌单丢了。
                EmptyStateView(icon: "exclamationmark.arrow.triangle.2.circlepath",
                               title: "登录已失效",
                               message: "登录已失效，点上方卡片重新扫码，登录后这里会显示你的酷狗歌单")
                    .padding(.top, 60)
            } else {
                VStack(spacing: 0) {
                    // 🔴 v2.8.1/v2.8.4：固定顶栏（账号卡片 + 板块滑块）放在 ScrollView 外面，
                    // 不随歌单列表一起上滑，始终钉在页面顶部。
                    // 🔴 v2.9.6(修正)：整页固定渐变挂在下面这个 VStack 的背景上（kugouPinnedTopFade），
                    // 顶栏就是这一层的一部分，蓝色渐变从顶部一直铺下来、上滑不消失。
                    VStack(spacing: 0) {
                        // 🔴 v2.8.1：账号卡片改为固定顶栏 —— 放在 ScrollView 外面，
                        // 这样它不会随歌单列表一起上滑，始终钉在页面顶部。
                        KugouProfileCard()
                            // 🔴 与横幅一致：左右各 16pt，宽度 = 屏宽 - 32。
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 8)
                        // 🔴 v2.8.4：板块滑块挪到固定顶栏（ScrollView 外）——
                        // 之前放在滚动内容顶部，上滑列表时手指起点压在滑块上很容易误触切换板块；
                        // 固定后滑块不参与滚动，滑动手势不会再误触发。
                        Picker("板块", selection: $section) {
                            ForEach(KugouSection.allCases) { s in
                                Text(s.title).tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                    }

                    // 🔴 ScrollViewReader 包一层，供下载列表右侧 A–Z 索引 scrollTo 定位
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                kugouContent
                            }
                        }
                        .refreshable { await reloadPlaylists() }
                        // 🔴 下载列表右侧的 A–Z 快速索引（仅「下载歌曲」板块、开启字母排序、
                        //    且未在搜索时显示 —— 搜索结果是平铺的单组，没有字母可跳）。
                        .overlay(alignment: .trailing) {
                            if section == .download
                                && downloadAlphabeticalSort
                                && downloadSearchText.isEmpty
                                && !downloadGroups.isEmpty {
                                DownloadIndex(letters: downloadGroups.map(\.letter), proxy: proxy)
                                    .padding(.trailing, 4)
                            }
                        }
                    }
                }
                // 🔴 v2.9.6(修正)：整页固定渐变（与主页/搜索/设置一致），上滑不消失。
                // 顶栏（账号卡+板块滑块）仍是固定的、不参与滚动，蓝色渐变带从顶部一直铺下来。
                .kugouPinnedTopFade(height: 280)
                // 🔴 v3.1.12：在别处收藏 / 取消收藏 / 删除 / 新建酷狗歌单后，曲库列表自动刷新，
                //    修「详情页收藏了，收藏歌单列表里看不到」。
                .onReceive(NotificationCenter.default.publisher(for: .kugouPlaylistsDidChange)) { _ in
                    Task { await reloadPlaylists() }
                }
                // 删除歌单的确认弹窗挂在这里（和新建弹窗挂在不同节点上，
                // 同一层叠多个 alert 会出现「只有一个弹得出来」的问题）
                .alert("删除歌单",
                       isPresented: Binding(get: { pendingDelete != nil },
                                            set: { if !$0 { pendingDelete = nil } }),
                       presenting: pendingDelete) { playlist in
                    Button("删除", role: .destructive) {
                        let target = playlist
                        Task { await confirmDelete(target) }
                    }
                    Button("取消", role: .cancel) { }
                } message: { playlist in
                    Text("确定删除「\(playlist.name)」吗？歌单里的歌曲会一起移除，且不可撤销。")
                }
            }
        }
        .alert("新建歌单", isPresented: $showCreate) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") { Task { await submitCreate() } }
            Button("取消", role: .cancel) { }
        } message: {
            Text("在你的酷狗账号下创建一个新的云歌单")
        }
        .alert("重命名歌单", isPresented: Binding(get: { renameID != nil },
                                               set: { if !$0 { renameID = nil } })) {
            TextField("歌单名称", text: $renameName)
            Button("保存") {
                let id = renameID
                let name = renameName
                Task { await submitRename(listid: id, name: name) }
            }
            Button("取消", role: .cancel) { }
        }
        .alert("操作失败", isPresented: Binding(get: { actionError != nil },
                                               set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task(id: kugouAuth.isLoggedIn) {
            // 🔴 v2.6.4：只在「还没加载过」时拉一次 —— 反复切 Tab 不再重新请求。
            guard kugouAuth.isLoggedIn else {
                playlists = []
                hasLoaded = false
                return
            }
            if !hasLoaded { await reloadPlaylists() }
            // 🔴 v3.3.18：从酷狗镜像云歌单「收藏专辑」重建专辑收藏。
            let remoteAlbums = await KugouAlbumMirror.shared.pullRemoteAlbums()
            library.mergeRemoteAlbums(remoteAlbums)
        }
        .onReceive(NotificationCenter.default.publisher(for: .auroraKugouLoginSuccess)) { _ in
            // 刚登录成功：强制重拉一次
            hasLoaded = false
            Task {
                await reloadPlaylists()
                let remoteAlbums = await KugouAlbumMirror.shared.pullRemoteAlbums()
                library.mergeRemoteAlbums(remoteAlbums)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .auroraKugouPlaylistChanged)) { _ in
            // 从歌单详情页新建了云歌单 → 回曲库页要能看到
            hasLoaded = false
            Task { await reloadPlaylists() }
        }
    }

    // MARK: 歌单列表

    @ViewBuilder
    private var kugouContent: some View {
        if isLoading {
            // 🔴 2026-11-10：加载菊花 → 列表骨架 + 匀速扫光。
            ListRowsSkeleton(rows: 6).padding(.top, 20)
        } else if let err = errorMsg {
            EmptyStateView(icon: "exclamationmark.triangle", title: "加载失败", message: err).padding(.top, 60)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                // 🔴 v2.8.4：板块滑块已挪到固定顶栏（ScrollView 外），这里不再重复放
                switch section {
                case .created:
                    createdSection
                case .fav:
                    favSection
                case .album:
                    albumSection
                case .download:
                    downloadSection
                }
            }
            // 🔴 v2.7.7：底部留出迷你播放条的高度 —— 之前最后一行歌单被迷你播放条挡住
            .padding(.bottom, 110)
        }
    }

    /// 🔴 2026-11-09：原来的「按英文字母排序」开关行改成搜索框，
    /// 只过滤本页「下载歌曲」列表（歌名 / 歌手 / 专辑），不触发全局搜索。
    /// 排序开关统一收到「设置」页；开关仍决定清空搜索后的分组方式。
    @ViewBuilder
    private var downloadSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AppStyle.tertiaryText)
            TextField("搜索下载的歌曲", text: $downloadQuery)
                .font(.system(size: 14))
                .foregroundStyle(AppStyle.primaryText)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !downloadQuery.isEmpty {
                Button {
                    downloadQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)

        // 🔴 2026-11-17：导入入口合并进「下载歌曲」（本地导入歌也进这个列表）。
        Button {
            FilePicker.pick(types: Self.importContentTypes, multiple: true) { urls in
                let songs = urls.compactMap { DownloadManager.shared.importFile($0) }
                importNotice = songs.isEmpty
                    ? "没有导入可播放的音频文件"
                    : "已导入 \(songs.count) 首，已加入下载歌曲列表"
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                Text("导入本地歌曲")
                    .font(.system(size: 14, weight: .medium))
                Spacer()
            }
            .foregroundStyle(AppStyle.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)

        if let notice = importNotice {
            HStack(spacing: 8) {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.secondaryText)
                Spacer(minLength: 0)
                Button { importNotice = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }

        DownloadsList(groups: downloadGroups,
                      emptyTitle: downloadSearchText.isEmpty ? "还没有下载" : "没有找到相关歌曲",
                      emptyMessage: downloadSearchText.isEmpty ? "在歌曲菜单里选「下载」，或点上方导入本地歌曲" : "换个歌名或歌手试试")
    }

    // MARK: 🔴 v2.8.3 三个板块

    @ViewBuilder
    private var createdSection: some View {
        if !kugouAuth.isLoggedIn {
            // 🔴 v2.8.6：未登录不再整页空白 —— 顶栏卡片就是扫码入口，
            // 下载歌曲板块不登录也能用，自建/收藏板块给登录引导。
            EmptyStateView(icon: "person.crop.circle",
                           title: "未登录酷狗",
                           message: "点上方卡片扫码登录，登录后这里会显示你的酷狗歌单")
                .padding(.top, 40)
        } else {
            let created = playlists.filter { !$0.isFav }
            if created.isEmpty {
                EmptyStateView(icon: "music.note.list",
                               title: "还没有自建歌单",
                               message: "点下方「新建歌单」创建一个吧").padding(.top, 40)
            } else {
                ForEach(created) { playlist in
                    playlistRow(playlist)
                    Divider().padding(.leading, 82)
                }
            }
            // 🔴 v2.8.6：新建歌单入口从顶部标题行挪到列表底部
            newPlaylistButton
        }
    }

    @ViewBuilder
    private var favSection: some View {
        if !kugouAuth.isLoggedIn {
            EmptyStateView(icon: "person.crop.circle",
                           title: "未登录酷狗",
                           message: "点上方卡片扫码登录，登录后这里会显示你的酷狗歌单")
                .padding(.top, 40)
        } else {
            let favs = playlists.filter { $0.isFav }
            if favs.isEmpty {
                EmptyStateView(icon: "heart",
                               title: "还没有收藏歌单",
                               message: "在酷狗里收藏喜欢的歌单，会显示在这里").padding(.top, 40)
            } else {
                ForEach(favs) { playlist in
                    playlistRow(playlist)
                    Divider().padding(.leading, 82)
                }
            }
        }
    }

    /// 🔴 v3.3.7：「收藏专辑」板块 —— 展示本机收藏的专辑，点卡进专辑详情，行尾爱心取消收藏。
    @ViewBuilder
    private var albumSection: some View {
        let albums = library.albumFavorites
        if albums.isEmpty {
            EmptyStateView(icon: "heart",
                           title: "还没有收藏专辑",
                           message: "在搜索里点专辑右侧的爱心，收藏的专辑会显示在这里").padding(.top, 40)
        } else {
            ForEach(albums) { album in
                HStack(spacing: 0) {
                    NavigationLink {
                        SearchAlbumDetailView(album: album)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: album.coverURL,
                                       fallbackKeys: album.albumID.isEmpty ? [] : ["al:\(album.albumID)"],
                                       seed: album.name, size: 56, corner: 5)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(album.name)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(AppStyle.primaryText).lineLimit(1)
                                Text(album.artist)
                                    .font(.system(size: 12)).foregroundStyle(AppStyle.tertiaryText)
                            }
                            Spacer()
                        }
                        .padding(.leading, 16).padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        _ = library.toggleAlbumFavorite(album)
                        Haptics.light()
                    } label: {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(AppStyle.like)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 10)
                }
                Divider().padding(.leading, 82)
            }
        }
    }

    /// 🔴 v2.8.6：新建歌单按钮（列表底部整行，替代原顶部标题行里的 +）
    private var newPlaylistButton: some View {
        Button {
            newPlaylistName = ""
            showCreate = true
            Haptics.light()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(AppStyle.accent)
                    .frame(width: 40, height: 40)
                    .background(AppStyle.accent.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text("新建歌单")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppStyle.primaryText)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
    }

    private func playlistRow(_ playlist: KugouClient.KugouPlaylist) -> some View {
        NavigationLink {
            KugouPlaylistDetail(listid: playlist.id, name: playlist.name, coverURL: playlist.coverURL)
        } label: {
            HStack(spacing: 12) {
                // 🔴 2026-11-22(四)：封面优先用「歌单第一首歌」的专辑图，
                //    没有（懒加载失败/空歌单）才退回歌单自带的封面。
                PlaylistFirstCover(playlist: playlist)
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AppStyle.primaryText).lineLimit(1)
                    Text(playlist.songCount > 0 ? "酷狗歌单 · \(playlist.songCount) 首" : "酷狗歌单")
                        .font(.system(size: 12)).foregroundStyle(AppStyle.tertiaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppStyle.tertiaryText)
            }
            .padding(.horizontal, 16).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 🔴 v2.7.6：长按删除歌单（列表是 ScrollView，没有 List 的 swipeActions，用长按菜单）
        .contextMenu {
            Button {
                renameID = playlist.id
                renameName = playlist.name
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button(role: .destructive) {
                pendingDelete = playlist
            } label: {
                Label("删除歌单", systemImage: "trash")
            }
        }
    }

    private func reloadPlaylists() async {
        isLoading = true
        errorMsg = nil
        defer { isLoading = false }
        do {
            // 🔴 v2.8.2：网络请求放进**非结构化** Task —— .refreshable 的任务在刷新
            // 控件被收起（刷新中途滚动列表）时会被 SwiftUI 取消，取消顺着结构化并发
            // 传进 URLSession，请求被掐断报 URLError.cancelled → 页面「加载失败：已取消」。
            // 非结构化 Task 不受影响：就算刷新动画被收起，结果也照常落地。
            let task = Task { try await KugouClient.shared.userPlaylists() }
            // 🔴 v3.3.19：「收藏专辑」镜像云歌单只做云端持久化载体，从歌单列表入口隐藏。
            playlists = (try await task.value)
                .filter { $0.name != KugouAlbumMirror.mirrorPlaylistName }
            hasLoaded = true
        } catch {
            // 🔴 v2.8.2：取消类错误（用户主动收起刷新/切页）不算失败，静默处理
            let cancelled = (error as? URLError)?.code == .cancelled || error is CancellationError
            if !cancelled, !Task.isCancelled {
                errorMsg = error.localizedDescription
            }
        }
    }

    // MARK: 🔴 v2.7.6 新建 / 删除歌单

    private func submitCreate() async {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await KugouClient.shared.createPlaylist(name: name)
            newPlaylistName = ""
            Haptics.light()
            await reloadPlaylists()
        } catch {
            actionError = error.localizedDescription
            Log.error("酷狗", "新建歌单失败：\(error.localizedDescription)")
        }
    }

    private func submitRename(listid: String?, name: String) async {
        guard let listid else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await KugouClient.shared.renamePlaylist(listid, name: trimmed)
            Haptics.light()
            await reloadPlaylists()
        } catch {
            actionError = error.localizedDescription
            Log.error("酷狗", "重命名歌单失败：\(error.localizedDescription)")
        }
    }

    private func confirmDelete(_ playlist: KugouClient.KugouPlaylist) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await KugouClient.shared.deletePlaylist(playlist.id)
            Haptics.light()
            await reloadPlaylists()
        } catch {
            actionError = error.localizedDescription
            Log.error("酷狗", "删除歌单失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 酷狗歌单详情

struct KugouPlaylistDetail: View {
    let listid: String
    let name: String
    /// 🔴 从列表页传进来 —— 之前详情页封面硬编码 nil，一直是灰色占位块。
    var coverURL: String? = nil
    @EnvironmentObject private var store: PlayerStore
    @State private var songs: [Song] = []
    @State private var isLoading = false
    @State private var errorMsg: String?
    /// 🔴 v2.6.4：把这首歌加入我的其它酷狗歌单
    @State private var showKugouPicker = false
    /// 🔴 v2.6.4：移出歌单失败的提示
    @State private var removeError: String?
    /// 🔴 v2.7.6：歌单内「下载全部」
    @State private var isDownloading = false
    @State private var downloadDone = 0
    @State private var downloadTotal = 0
    @State private var downloadFinished = false
    @State private var downloadResult: String?

    // 🔴 2026-11-08：与「新歌推荐」共用沉浸式头部。
    @StateObject private var headerState = ImmersiveHeaderState()
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []

    /// 🔴 v3.2.4：歌单自定义封面（本机保存，见 PlaylistCoverStore）。
    @ObservedObject private var playlistCovers = PlaylistCoverStore.shared
    @State private var showCoverPicker = false

    // 🔴 2026-11-11：歌单排序（酷狗同款 7 种方式）。偏好全局记住，
    //    自定义顺序按歌单 id 单独存，互不影响。
    @State private var showSortSheet = false
    @AppStorage("aurora.playlist.sortMode") private var sortModeRaw = PlaylistSortMode.custom.rawValue
    private var sortMode: PlaylistSortMode { PlaylistSortMode(rawValue: sortModeRaw) ?? .custom }
    private var sortListKey: String { "kg:\(listid)" }
    /// 🔴 2026-11-24(七)：列表内容版本号。每次 `songs` 被替换/删改都 +1，
    ///    作为 SongRow.rowToken 的一部分，让 `.equatable()` 在闭包捕获的
    ///    displaySongs 快照过期时强制重建对应行（不会点第二首播第一首）。
    @State private var listVersion = 0
    /// 🔴 列表、播放全部、点歌播放、多选全选、下载全部一律用这份排序后的数组，
    ///    一处排序处处生效（KugouPlaylistDetail 加载时已把服务端顺序反转成「新歌在前」）。
    private var displaySongs: [Song] {
        PlaylistSortMemo.shared.result(songs: songs, mode: sortMode,
                                       listKey: sortListKey, originalIsNewestFirst: true)
    }

    /// 🔴 2026-11-12：ForEach 直接用缓存的 enumerated 行，不再每帧
    ///    `Array(displaySongs.enumerated())` 重建 576 个元组（滚动掉帧主因）。
    private var displayRows: [(offset: Int, element: Song)] {
        PlaylistSortMemo.shared.rows(songs: songs, mode: sortMode,
                                     listKey: sortListKey, originalIsNewestFirst: true)
    }

    /// 🔴 2026-11-12：A–Z 排序时的右侧字母索引 + 每组第一首歌的滚动锚点（跟着排序结果缓存）。
    private var letterIndexInfo: (letters: [String], anchors: [String: String], rowLetters: [String]) {
        PlaylistSortMemo.shared.index(songs: displaySongs, mode: sortMode, listKey: sortListKey)
    }

    /// 🔴 2026-11-22(五)：封面优先用【列表第一首歌】的专辑图（与发现页榜单同款），
    ///    没有才退回歌单自己的封面。用户反馈「默认收藏」头图一直是书法封面、跟第一首歌对不上。
    ///    ⚠️ 2026-11-22(四) 只看 `first.artworkURL` 没生效：云歌单这首歌的 artworkURL 常为空，
    ///    真实封面是 CoverImage 用 `coverFallbackKeys`（kg:hash / al:专辑id）联网 resolve 出来的，
    ///    根本不写回 song.artworkURL。所以这里改为【同步查 CoverResolver 登记表】拿第一首封面，
    ///    并把第一首的 fallbackKeys 传给头图 CoverImage 兜底（见下方 hero / heroFallbackKeys）。
    private var firstSong: Song? { displaySongs.first }
    /// 歌曲列表是否已就位。头图只在就位后才开始找第一首歌的封面。
    private var heroReady: Bool { firstSong != nil }

    private var heroURL: URL? {
        guard let first = firstSong else {
            // 🔴 2026-11-24(七)：歌曲还没加载出来时绝不先用歌单自带封面顶上。
            //    那个封面是服务端歌单封面（多为正序第一首/书法图），倒序进页面会
            //    「先闪一下旧封面 → 再切成列表第一首封面」，用户连续反馈的中间态。
            //    现在加载中只显示渐变占位，等列表就位后一次性显示正确封面。
            return nil
        }
        if let art = first.artworkURL { return art }
        // 列表行能显示封面 = CoverResolver 里已登记过这张图（key 为 kg:hash / al:id）
        if let resolved = CoverResolver.shared.firstAvailable(first.coverFallbackKeys) { return resolved }
        // ⚠️ 关键：还没登记时返回 nil，让头图 CoverImage 走 fallbackKeys 联网 resolve
        //    第一首封面；如果这里直接返回歌单封面 URL，CoverImage 的「url 优先」
        //    会跳过 resolve，导致头图永远是书法封面（用户实测问题根因）。
        return nil
    }

    /// 头图兜底键：**只**用列表第一首歌的 hash/专辑 id。
    /// 🔴 2026-11-24(七)：去掉末尾的 `kg-list:<listid>`。列表页进详情页时这个
    ///    歌单封面 key 往往已经登记在 CoverResolver，CoverImage 的
    ///    `firstAvailable(fallbackKeys)` / `cachedImageCandidates()` 会先命中它 →
    ///    头图先画歌单封面，等第一首歌封面 resolve 回来再切一次（倒序时两张不同）。
    ///    去掉后未登记期间保持渐变占位，到位即显示列表第一首，全程只有一张图。
    private var heroFallbackKeys: [String] {
        firstSong?.coverFallbackKeys ?? []
    }

    /// 用户给这个歌单设的自定义封面（有就一路优先）。
    private var customCover: UIImage? { playlistCovers.image(for: listid) }

    var body: some View {
        ImmersiveSongListContainer(
            state: headerState,
            // 🔴 加入第一首歌 id：歌曲异步加载完 / 封面登记完成后，第一首会变化 →
            //    浮层 rootView 重建一次，CoverImage 才能用新的 fallbackKeys 去 resolve 真实封面。
            heroKey: "\(heroURL?.absoluteString ?? "-")|\(name)|\(firstSong?.id ?? "-")|\(heroReady ? 1 : 0)|\(songs.count)|\(playlistCovers.token(for: listid))",
            hero: {
                ImmersiveCoverHero(
                    url: heroURL,
                    // 🔴 加载中不传任何 fallbackKey：CoverImage 就不会从登记表里
                    //    提前捞出歌单封面（见 heroFallbackKeys 注释），只画渐变占位。
                    fallbackKeys: heroReady ? heroFallbackKeys : [],
                    seed: name,
                    title: name,
                    subtitle: "酷狗歌单",
                    detail: songs.isEmpty ? nil : "\(songs.count) 首",
                    headerHeight: headerState.headerHeight,
                    onHeroLight: { headerState.setHeroLight($0) },
                    overrideImage: customCover
                )
            },
            sticky: { actionBar },
            content: { content }
        )
        .navigationBarTitleDisplayMode(.inline)
        // 🔴 系统返回按钮的 chevron 取全局 tintColor，逐页改不了色 → 隐藏后自绘。
        .navigationBarBackButtonHidden(true)
        .compatToolbarDynamicScheme(dark: headerState.navUsesDarkChrome)
        .kugouNavigationBarBackground(.clear, transparent: true)
        .task { await load() }
        // 🔴 2026-11-22(三)：在「默认收藏」页取消收藏 → 把这首歌从列表 + 详情缓存移除，
        //    否则云端已移除、本地列表却还显示，用户以为「取消收藏没生效」。
        .onReceive(NotificationCenter.default.publisher(for: .auroraFavoriteDidRemove)) { note in
            // 🔴 2026-11-23(一)：通知现在带整个 Song，按 id / 歌名+歌手双判据移除，
            //    兼容歌单实例 id 与播放页/搜索页实例 id 不一致的变体。
            let removed: Song?
            if let song = note.object as? Song {
                // 🔴 2026-11-25：通知里的 Song 可能只有歌手名（裸解析），
                //    下面的「歌名+歌手」双判据会因此匹配不到对应行。
                removed = LibraryStore.shared.canonicalSong(for: song)
            } else if let rid = note.object as? String {
                removed = songs.first { $0.id == rid }   // 兼容旧调用
            } else {
                removed = nil
            }
            guard name == "默认收藏", let removed else { return }
            let same: (Song) -> Bool = { $0.id == removed.id ||
                (!removed.cleanTitle.isEmpty && $0.cleanTitle == removed.cleanTitle && $0.artist == removed.artist) }
            PlaylistSortMemo.shared.invalidate(sortListKey)
            // 取消收藏：清掉 pinned（若取消的正是 pinned 那首），防止再进页面被顶回来。
            if let pinned = Self.pinnedFavorites[listid], same(pinned) {
                Self.pinnedFavorites[listid] = nil
            }
            withAnimation(.easeOut(duration: 0.2)) {
                songs.removeAll(where: same)
                listVersion += 1
            }
            // 🔴 2026-11-23(三)根因修复：**绝不物理删除 detailCache**。
            //    之前删掉后，如果用户退出详情页、在播放页/搜索页取消再收藏，
            //    本页的 didAdd 接收器根本不在（详情页已 deinit），缓存里那行永久丢失，
            //    重进只能拿到云端裸解析数据（title 空/写成歌手名）→「不显示歌名、重进才有」。
            //    isExcludedFavorite 现已以 favorites 为权威：取消后 withoutExcludedFavorites
            //    会自然过滤掉这一行（页面照样不显示），重新收藏后 favorites 又有了它 →
            //    缓存里保留的完整实例自动重新可见，完全不依赖本页接收器是否活着。
            //    detailCache 是「已知歌曲的完整数据中心」，只增不减才安全。
        }
        // 🔴 2026-11-22(日)二轮修复：取消收藏后再次收藏，默认收藏列表要【即时】显示这首歌。
        //    上一版只把通知里的 Song insert 到 songs[0]，但仍会失败，原因有两个：
        //    ① PlaylistSortMemo 指纹碰撞 → displaySongs 吃旧缓存，插入的行看不见；
        //    ② load() 的后台 enrich 快照晚到，`songs = snapped` 把刚插入的行覆盖掉。
        //    正解：以 detailCache（取消时保留了该行）为权威源重建，强制补进刚收藏的歌，
        //    再按当前 excluded 过滤；同时失效排序缓存、写回 detailCache（挡住晚到的快照）。
        .onReceive(NotificationCenter.default.publisher(for: .auroraFavoriteDidAdd)) { note in
            guard name == "默认收藏", let rawAdded = note.object as? Song else { return }
            // 🔴 2026-11-25 根因：触发收藏的那一行的 Song 可能是云端裸解析数据
            //    （title 为空 / 被写成歌手名）。之前直接把它 insert 到首行并 pin 住，
            //    结果就是「取消再收藏后这一行只显示歌手名，重进歌单才恢复」。
            //    先过权威档案补齐，再插入 / pin / 写缓存。
            let added = LibraryStore.shared.canonicalSong(for: rawAdded)
            // 🔴 2026-11-23(一)：以当前列表为基底插入刚收藏的歌，不再从 detailCache 整体重建
            //    （重建会把后台 enrich 的补齐结果打回、且旧实例 id 与新收藏实例 id 不一致时
            //    容易出错）。isExcludedFavorite 已改为以 favorites 为权威，刚收藏的歌不会被过滤。
            // 同一首歌 id / 「歌名+歌手」双判据去重，避免重复行。
            let same: (Song) -> Bool = { $0.id == added.id ||
                (!added.cleanTitle.isEmpty && $0.cleanTitle == added.cleanTitle && $0.artist == added.artist) }
            // 🔴 2026-11-23(二)：记住这个完整实例，后续所有后台快照 / 缓存回写都要保住它，
            //    否则云端裸解析（title 空/写成歌手名）晚到会把歌名冲掉。
            Self.pinnedFavorites[listid] = added
            var rebuilt = songs.filter { !same($0) }   // 先剔除旧的同名 id（避免重复行）
            rebuilt.insert(added, at: 0)
            Self.detailCache[listid] = rebuilt
            PlaylistSortMemo.shared.invalidate(sortListKey)
            withAnimation(.easeOut(duration: 0.2)) { songs = rebuilt; listVersion += 1 }
        }
        .sheet(isPresented: $showKugouPicker) {
            KugouPlaylistPicker(songs: songs, title: "加入我的酷狗歌单")
        }
        // 🔴 2026-11-11：排序弹窗走自定义 overlay，不用第二个 .sheet
        //    （iOS 15 链式多个 .sheet(isPresented:) 只有最后一个生效，项目既有红线）。
        .overlay(alignment: .bottom) {
            if showSortSheet {
                PlaylistSortSheet(
                    current: sortMode,
                    songs: songs,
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
        // 🔴 2026-11-12：按歌曲名/歌手名 A–Z 排序时，右侧显示 A–Z 快速索引。
        //    弹窗打开 / 多选时不显示，避免挡住面板和勾选框。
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
        .safeAreaInset(edge: .bottom) {
            if isSelecting, !selectedIDs.isEmpty {
                selectedActionBar
            }
        }
        .onChange(of: isSelecting) { newValue in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                store.isAnyMultiSelecting = newValue
            }
        }
        .onDisappear { store.isAnyMultiSelecting = false }
        // 🔴 v2.9.5：歌单详情页开着时又存了歌进来 —— 直接插到列表顶部，
        // 不用退出重进（否则要等缓存过期才能看到刚存的那首）。
        .onReceive(NotificationCenter.default.publisher(for: .auroraKugouSongsAdded)) { note in
            guard let listID = note.userInfo?["listID"] as? String, listID == listid,
                  let added = note.userInfo?["songs"] as? [Song] else { return }
            let existing = Set(songs.map(\.id))
            let fresh = added.filter { !existing.contains($0.id) }
            guard !fresh.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                // 🔴 2026-11-08：后加入的歌排第一（一次加多首时最后加的排最前），
                //    与 KugouRecentAdditions 的记录顺序保持一致。
                songs = Array(fresh.reversed()) + songs
                listVersion += 1
                Self.detailCache[listid] = songs
            }
            Haptics.light()
        }
        .alert("移出歌单失败", isPresented: Binding(get: { removeError != nil }, set: { if !$0 { removeError = nil } })) {
            Button("好", role: .cancel) { removeError = nil }
        } message: {
            Text(removeError ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                if isSelecting {
                    Text("已选 \(selectedIDs.count) 首")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(headerState.navContentColor)
                } else {
                    ImmersiveNavTitle(title: name,
                                      color: headerState.navContentColor,
                                      opacity: headerState.navFrostOpacity)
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
                    Menu {
                        Button { Task { await downloadAll() } } label: {
                            Label("下载全部", systemImage: "arrow.down.circle")
                        }
                        Button { showKugouPicker = true } label: {
                            Label("加入我的酷狗歌单", systemImage: "icloud.and.arrow.up")
                        }
                        Button { isSelecting = true; selectedIDs.removeAll() } label: {
                            Label("多选下载", systemImage: "checkmark.circle")
                        }
                        // 🔴 v3.2.4：自建歌单可换封面（本机生效）。
                        Button { showCoverPicker = true } label: {
                            Label(playlistCovers.hasCover(for: listid) ? "更换歌单封面" : "设置歌单封面",
                                  systemImage: "photo.on.rectangle")
                        }
                        if playlistCovers.hasCover(for: listid) {
                            Button(role: .destructive) {
                                PlaylistCoverStore.shared.remove(for: listid)
                                Haptics.light()
                            } label: {
                                Label("恢复默认封面", systemImage: "arrow.uturn.backward")
                            }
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
        }
    }

    /// 🔴 吸顶行：蓝色圆钮 ▶ + 播放全部 + 数量 + 新建歌单 + 排序 + 多选。
    ///    2026-11-12：新建歌单按钮按用户要求放在排序按钮【前面】，图标为圆角方框加号。
    private var actionBar: some View {
        HStack(spacing: 12) {
            ImmersivePlayAllButton(count: displaySongs.count) {
                guard !displaySongs.isEmpty else { return }
                Haptics.soft()
                store.setQueueOrigin(id: "kugou-list:\(listid)", title: name)
                store.play(displaySongs, startAt: 0)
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
        // 下载结果提示挂在吸顶行（和「移出歌单失败」的 alert 挂在不同节点上）
        .alert("下载全部", isPresented: Binding(get: { downloadResult != nil },
                                               set: { if !$0 { downloadResult = nil } })) {
            Button("好", role: .cancel) { downloadResult = nil }
        } message: {
            Text(downloadResult ?? "")
        }
        // 🔴 v3.2.4：封面选择器挂在吸顶行上，避开「iOS 15 一条链上多个 .sheet 只有最后一个生效」。
        .sheet(isPresented: $showCoverPicker) {
            AuroraImagePicker { image in
                PlaylistCoverStore.shared.set(image, for: listid)
                Haptics.success()
            }
        }
    }

    /// 多选底部条：播放 / 下载 / 加歌单（统一走酷狗账号歌单）。
    private var selectedActionBar: some View {
        let selected = displaySongs.filter { selectedIDs.contains($0.id) }
        return HStack(spacing: 0) {
            Button {
                store.setQueueOrigin(id: "kugou-list:\(listid)", title: name)
                store.play(selected); Haptics.soft()
                isSelecting = false; selectedIDs.removeAll()
            } label: {
                VStack(spacing: 4) { Image(systemName: "play.fill").font(.system(size: 18)); Text("播放").font(.system(size: 11)) }
                    .foregroundStyle(AppStyle.primaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
            }.buttonStyle(.plain)
            Divider().frame(height: 24)
            Button {
                Task { for song in selected { if song.isRemote { _ = try? await DownloadManager.shared.download(song) } } }
                Haptics.soft(); isSelecting = false; selectedIDs.removeAll()
            } label: {
                VStack(spacing: 4) { Image(systemName: "arrow.down.circle").font(.system(size: 18)); Text("下载").font(.system(size: 11)) }
                    .foregroundStyle(AppStyle.primaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
            }.buttonStyle(.plain)
            Divider().frame(height: 24)
            AddSelectedToKugouButton(songs: selected) {
                VStack(spacing: 4) { Image(systemName: "text.badge.plus").font(.system(size: 18)); Text("加歌单").font(.system(size: 11)) }
                    .foregroundStyle(AppStyle.primaryText).frame(maxWidth: .infinity).padding(.vertical, 12)
            }
        }
        .background(AppStyle.surface)
        .overlay(Rectangle().fill(AppStyle.stroke).frame(height: 0.5), alignment: .top)
    }

    /// 🔴 v2.7.6：顺序下载歌单里的全部歌曲（已在本地的跳过）。
    /// 一首一首来，不并发 —— 酷狗的下载接口并发高了会直接拒，
    /// 而且几十首同时下会把播放的带宽抢光。
    private func downloadAll() async {
        guard !isDownloading else { return }
        let snapshot = songs
        guard !snapshot.isEmpty else { return }
        isDownloading = true
        downloadFinished = false
        downloadDone = 0
        downloadTotal = snapshot.count
        defer { isDownloading = false }

        var failures = 0
        for song in snapshot {
            if DownloadManager.shared.isDownloaded(song) {
                downloadDone += 1
                continue
            }
            do {
                _ = try await DownloadManager.shared.download(song)
                downloadDone += 1
            } catch {
                failures += 1
                Log.error("下载", "《\(song.cleanTitle)》下载失败：\(error.localizedDescription)")
            }
        }
        downloadFinished = failures == 0
        Haptics.light()
        downloadResult = failures == 0
            ? "已下载 \(snapshot.count) 首歌，可在「本地音乐 → 下载」里查看。"
            : "下载完成：成功 \(snapshot.count - failures) 首，失败 \(failures) 首（多为无版权或需要会员）。"
    }

    @ViewBuilder
    private var content: some View {
        // 🔴 2026-11-24(七)：排序结果/行数据/列表数组在每次 body 只取一次。
        //    旧代码 `displaySongs` 在 isEmpty、count-1、onPlay 里各算一遍，
        //    `displayRows` 和 `letterIndexInfo` 又各走一次排序缓存 —— 播放器状态
        //    每秒刷新 body 时这些都在主线程反复跑。
        //    变量名不能叫 index —— ForEach(enumerated) 的索引参数会把它遮蔽成 Int。
        let rows = displayRows
        let total = rows.count
        let list = displaySongs
        // 只有 A–Z 排序才需要字母索引；其它排序 anchors 恒为空，不必每次取缓存。
        let letterInfo: (letters: [String], anchors: [String: String], rowLetters: [String]) =
            PlaylistLetterIndex.isActive(sortMode)
                ? letterIndexInfo
                : (letters: [String](), anchors: [String: String](), rowLetters: [String]())
        if isLoading {
            ListRowsSkeleton(rows: 6).padding(.top, 20)
        } else if let err = errorMsg {
            EmptyStateView(icon: "exclamationmark.triangle", title: "加载失败", message: err).padding(.top, 60)
        } else if rows.isEmpty {
            EmptyStateView(icon: "music.note.list", title: "歌单是空的").padding(.top, 60)
        } else {
            // 🔴 2026-11-09：VStack → LazyVStack。576 首的「我喜欢」之前一进页面就把
            //    576 行全部构建出来（还带 SwipeToDeleteRow / contextMenu），主线程直接卡死。
            //    Lazy 后只构建可见的十几行；占位 / 分隔线随行一起懒加载。
            LazyVStack(spacing: 0) {
                ForEach(rows, id: \.element.id) { index, song in
                    let selected = selectedIDs.contains(song.id)
                    // 🔴 2026-11-12：每组首字母第一首歌放一个 0 高度锚点，
                    //    供右侧字母条 scrollTo 定位（不改任何列表布局）。
                    if PlaylistLetterIndex.isActive(sortMode),
                       let letter = letterInfo.anchors[song.id] {
                        Color.clear.frame(height: 0)
                            .id(PlaylistLetterIndex.anchorID(letter))
                    }
                    // 🔴 v2.6.4：左滑删除 = 把这首歌移出酷狗歌单
                    SwipeToDeleteRow(onDelete: {
                        Task { await removeSong(song) }
                    }, title: "移除") {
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
                                    artistFontSize: 11,
                                    trailing: nil,
                                    // 🔴 2026-11-24(七)：显式 rowToken 让 .equatable() 真正生效。
                                    //    token 编码了 onPlay 闭包捕获的全部易变状态：行号、
                                    //    多选开关/选中态、列表版本号、排序方式 —— 任一项变了
                                    //    就重建该行，闭包不会过期（不会点第二首却播第一首）。
                                    rowToken: "\(song.id)|\(index)|\(isSelecting ? 1 : 0)|\(selected ? 1 : 0)|\(listVersion)|\(sortModeRaw)",
                                    onPlay: {
                                        if isSelecting {
                                            if selected { selectedIDs.remove(song.id) } else { selectedIDs.insert(song.id) }
                                        } else {
                                            store.setQueueOrigin(id: "kugou-list:\(listid)", title: name)
                                            store.play(list, startAt: index); Haptics.soft()
                                        }
                                    })
                                .equatable().songMenu(song)
                        }
                        // 不透明底：盖住身后的红色删除按钮（页面背景同色）
                        .background(AppStyle.background)
                    }
                    .padding(.leading, 16)
                    // 🔴 2026-11-12：A–Z 排序时右侧字母条占 24pt，
                    //    行尾「收藏 / 更多」左移，避免贴着字母被挡住。
                    .padding(.trailing, PlaylistLetterIndex.isSlider(sortMode) ? 16 : 32)
                    // 长按也可以移出歌单
                    .contextMenu {
                        Button(role: .destructive) {
                            Task { await removeSong(song) }
                        } label: {
                            Label("移出歌单", systemImage: "trash")
                        }
                    }
                    if index < total - 1 {
                        // 🔴 2026-11-15：用户要求「下划线改短一点，歌曲图片下面不要、
                        //    滑动条那里也不要」。上一轮从 120pt 直接改到 16pt（从封面下穿过、
                        //    一直顶到右侧索引条）过头了；现在起点回到封面右沿
                        //    （16 + 50 封面 + 14 间距 = 80），右侧留 28pt 给灰条/字母条。
                        Divider()
                            .padding(.leading, 80)
                            .padding(.trailing, 28)
                    }
                }
                // 🔴 底部留白：让最后一首歌能滚到迷你播放条上方（与其它沉浸式列表一致）。
                Color.clear.frame(height: ImmersiveStyle.listBottomInset)
            }
        }
    }

    /// 🔴 v2.6.4：把歌曲从酷狗歌单移出（删除歌单内歌曲）。
    private func removeSong(_ song: Song) async {
        do {
            try await KugouClient.shared.removeSongFromPlaylist(listid, song: song)
            // 🔴 2026-11-25(四)：从「默认收藏」移出等同于取消收藏 —— 本地收藏表同步移除，
            //    否则下面的「本地收藏补齐」会把刚移出的歌又塞回列表。
            if name == "默认收藏",
               let favorite = LibraryStore.shared.fullFavoriteMatch(for: song) {
                LibraryStore.shared.toggleFavorite(favorite)
            }
            withAnimation(.easeOut(duration: 0.2)) {
                songs.removeAll { $0.id == song.id }
                listVersion += 1
                // 🔴 v2.8.3：同步进详情缓存，否则重进页面又会看到被删的歌
                Self.detailCache[listid] = songs
            }
            Haptics.light()
        } catch {
            removeError = error.localizedDescription
            Log.error("酷狗", "移出歌单失败：\(error.localizedDescription)")
        }
    }

    // MARK: 🔴 v2.8.3 详情缓存：退出再进不再重新加载

    /// listid → 已解析+补齐的歌曲。详情页退出再进直接秒显，不再转圈重拉。
    /// 🔴 2026-11-22(五)：从 private 提为文件内可见 —— 列表行封面（PlaylistFirstCover）
    ///    需要复用它拿「已排序 + 已 enrich 的列表第一首」，保证列表封面 == 头图 == 列表第一行。
    static var detailCache: [String: [Song]] = [:]
    private static var cacheTime: [String: Date] = [:]
    /// 🔴 2026-11-23(二)根因修复：刚重新收藏的歌（title/歌手完整实例），按 listid 索引。
    ///    后台 enrich 快照用的是云端「裸解析」数据（title 常为空 → 只剩歌手名），
    ///    它晚到时会把 didAdd 插入的完整实例覆盖 → 表现为「取消再收藏后不显示歌名、
    ///    重进列表才有」。用静态表（后台 Task 在收藏前就创建，@State 捕获会是旧值 nil）。
    private static var pinnedFavorites: [String: Song] = [:]
    /// 缓存有效期：超过这个时间，下次进入时旧数据先显示、再在后台静默刷新
    private static let cacheTTL: TimeInterval = 300

    /// 🔴 2026-11-15：酷狗「默认收藏」歌单里的歌本来就是已收藏，本地收藏表却可能没有它们，
    ///    于是每行红心显示灰色空心（用户反馈「红心不同步、不是红色」）。
    ///    按「账号 + 歌单」只并入一次，所有列表的红心状态立刻一致。
    private static func syncDefaultFavorites(_ songs: [Song], name: String) {
        guard name == "默认收藏", !songs.isEmpty else { return }
        LibraryStore.shared.mergeFavorites(songs)
    }

    /// 🔴 2026-11-22(四)：滤掉用户主动取消过收藏的歌。
    ///    云端歌单 / 后台补齐可能把它们带回来，所有写入 songs / detailCache 的入口都要过这一层，
    ///    否则「取消收藏」后下拉刷新或二次进页时又会刷出来（用户实测反馈）。
    private func withoutExcludedFavorites(_ input: [Song]) -> [Song] {
        let excluded = LibraryStore.shared
        return input.filter { !excluded.isExcludedFavorite($0) }
    }

    /// 🔴 2026-11-23(二)：把刚收藏的完整实例合并进任意快照 / 缓存数组。
    ///    云端裸解析（enrich 前）常把 title 写成歌手名或留空 → 列表只显示歌手名。
    ///    只要这首歌仍被收藏，就用 didAdd 带来的完整实例顶掉它（同一个 id）。
    private static func mergingPinnedFavorite(_ input: [Song], listid: String) -> [Song] {
        let lib = LibraryStore.shared
        // 🔴 2026-11-23(三)：以 favorites 权威表校准所有裸数据。
        //    云端歌单裸解析常把 title 写成歌手名或留空；只要这首歌仍在收藏表里，
        //    就用收藏时存入的完整实例顶掉它。这样即使详情页接收器没触发（跨页面取消再收藏），
        //    重进页面 / 后台快照也能显示正确歌名，不依赖 pin 表。
        //    ⚠️ v3.2.2：直接复用 LibraryStore 里维护好的收藏索引（id + 歌名|歌手），
        //       不再每次 onBatch 都重建两份全量字典（几百首 × 每秒一次也是白烧主线程）。
        let favByKey = lib.favoriteIndex.byID
        let favByName = lib.favoriteIndex.byPair
        var out = input
        for idx in out.indices {
            let full = favByKey[out[idx].id] ??
                (out[idx].cleanTitle.isEmpty ? nil : favByName["\(out[idx].cleanTitle)|\(out[idx].artist)"])
            var fixed = out[idx]
            if let full {
                // 🔴 2026-11-25：收藏表里可能残留旧版本写进去的脏实例（title=歌手名），
                //    绝不能拿它反过来覆盖行里的正确歌名。
                let fullTitle = full.cleanTitle.trimmingCharacters(in: .whitespaces)
                let fullArtist = full.artist.trimmingCharacters(in: .whitespaces)
                if !fullTitle.isEmpty && fullTitle != fullArtist {
                    fixed.title = full.title
                    if !fullArtist.isEmpty { fixed.artist = full.artist }
                }
            }
            out[idx] = fixed
        }
        // 再叠加「刚收藏那一首」的 pin（带完整对象 + 保证插到首位），兼容 pin 尚未落入
        // favorites 持久化 / 同名不同 id 变体的极端情况。
        // ⚠️ 这里只依赖本函数已取好的 favorites 快照：后台 onBatch 可能落在协作线程池，
        //    不再额外读 LibraryStore 的 songCache 字典（避免与主线程写档案并发）。
        guard let pinned = pinnedFavorites[listid] else { return out }
        // 若之后又被取消收藏，pinned 失效，清掉并按正常过滤走。
        guard !lib.isExcludedFavorite(pinned) else {
            pinnedFavorites[listid] = nil
            return out
        }
        let same: (Song) -> Bool = { s in
            s.id == pinned.id ||
            (!pinned.cleanTitle.isEmpty && s.cleanTitle == pinned.cleanTitle && s.artist == pinned.artist)
        }
        if let idx = out.firstIndex(where: same) {
            out[idx] = pinned
        } else {
            // 快照把这首弄丢了也要补回来（重收藏后必须即时可见）。
            out.insert(pinned, at: 0)
        }
        return out
    }

    /// 🔴 2026-11-25(四)：收藏的歌「有时不显示在默认收藏」的最后一道保险。
    ///
    /// 云端 `add_song` 是 fire-and-forget，且本页缓存 TTL 5 分钟 —— 用户在播放页
    /// 点红心时本页已销毁，收不到 `auroraFavoriteDidAdd`；再进页面时如果缓存还新鲜，
    /// 直接拿旧列表返回，云端即使已经加进去也看不到。这里以**本地收藏表**（收藏时
    /// 立刻落盘，且必然带完整歌名）为权威，把云端列表里还没有的收藏插到最前面。
    /// 取消过的歌由 `excludedFavoriteIDs` 挡住，不会被"复活"。
    private static func mergingLocalFavorites(_ input: [Song], name: String) -> [Song] {
        guard name == "默认收藏" else { return input }
        let lib = LibraryStore.shared
        var seenIDs: Set<String> = []
        var seenPairs: Set<String> = []
        for song in input {
            seenIDs.insert(song.id)
            if !song.cleanTitle.isEmpty { seenPairs.insert("\(song.cleanTitle)|\(song.artist)") }
        }
        var added: [Song] = []
        // favorites 本身是「最新收藏在最前」，顺序天然就是列表要的倒序。
        for favorite in lib.favorites where !lib.isExcludedFavorite(favorite) {
            let full = lib.canonicalSong(for: favorite)
            let title = full.cleanTitle.trimmingCharacters(in: .whitespaces)
            let pair = "\(title)|\(full.artist)"
            if !title.isEmpty, seenPairs.contains(pair) { continue }
            guard seenIDs.insert(full.id).inserted else { continue }
            if !title.isEmpty { seenPairs.insert(pair) }
            added.append(full)
        }
        guard !added.isEmpty else { return input }
        return added + input
    }

    /// 🔴 v3.1.20：云歌单接口拿不到歌（收藏歌单）时的公开兜底 —— 按歌单名搜索，
    ///    取同名公开歌单的 specialid，再走 special 接口取整张歌单。
    private static func publicFallbackSongs(name: String) async -> [Song] {
        let keyword = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        let result = await KugouClient.shared.searchPlaylists(keyword: keyword, page: 1)
        guard let hit = result.playlists.first(where: { $0.name == keyword }) ?? result.playlists.first,
              hit.id.hasPrefix("kg-special:")
        else {
            Log.warn("歌单", "公开兜底没找到同名歌单：\(keyword)")
            return []
        }
        let sid = String(hit.id.dropFirst("kg-special:".count))
        let songs = (try? await KugouClient.shared.specialSongs(specialID: sid, limit: 500)) ?? []
        Log.info("歌单", "「\(keyword)」走公开兜底 specialid=\(sid) 拿到 \(songs.count) 首")
        return songs
    }

    /// 🔴 2026-11-26(三)：给「自建歌单」列表行封面用的**权威首曲**。
    ///    和详情页 displaySongs 走完全相同的补齐逻辑（本地收藏置顶 + pinned + 排除取消项），
    ///    保证「列表缩略图 == 详情页第一行封面」，且收藏后不进详情页也能立刻拿到新首曲。
    static func firstDisplaySong(listid: String, name: String) -> Song? {
        let base = detailCache[listid] ?? []
        return mergingLocalFavorites(
            mergingPinnedFavorite(base, listid: listid),
            name: name).first
    }

    /// 🔴 2026-11-24(六)闪退根因修复：本函数所有 `songs`/`isLoading`/`errorMsg` 都是 @State，
    ///    旧代码是非隔离 async —— `.task { await load() }` 里 await 续跑落到协作线程池（后台），
    ///    后台写 @State → SwiftUI 后台改 AutoLayout → NSInternalInconsistencyException 崩溃。
    ///    崩溃日志正是「574 首歌单封面补齐后 + 海量封面下载」时崩。标 @MainActor 收敛到主线程；
    ///    网络请求/反查/enrich 仍由 KugouClient 在后台完成，await 期间不阻塞主线程。
    @MainActor private func load() async {
        let cached = Self.mergingLocalFavorites(
            Self.mergingPinnedFavorite(withoutExcludedFavorites(Self.detailCache[listid] ?? []), listid: listid),
            name: name)
        if !cached.isEmpty {
            songs = cached
            // 🔴 2026-11-26：把「本地收藏补齐后」的列表回写缓存，让列表行封面
            //    拿到的 first 与详情页首行一致（新收藏的歌立刻顶到首行）。
            Self.detailCache[listid] = cached
            listVersion += 1
            isLoading = false
            // 🔴 2026-11-25：把已解析好的完整实例沉淀进歌曲档案，供收藏 / 行渲染兜底。
            LibraryStore.shared.learnSongs(cached)
            Self.syncDefaultFavorites(cached, name: name)
            // 缓存还新鲜 → 直接用，完全不重新加载
            if let at = Self.cacheTime[listid], Date().timeIntervalSince(at) < Self.cacheTTL { return }
        } else {
            isLoading = true
        }
        defer { isLoading = false }
        do {
            // 🔴 v2.8.2：网络请求放进**非结构化** Task —— .task 在用户快速退出页面时
            // 会被取消，取消传进 URLSession 会把请求掐断报「已取消」→ 详情页变加载失败。
            let task = Task { try await KugouClient.shared.playlistSongs(listid: listid) }
            let parsed = try await task.value
            // 🔴 2026-11-08：用户要求歌单歌曲改成**倒叙**（后加入的歌排前面），
            //    所以先把服务端返回的整体反转，后面每一步（补齐快照 / 缓存）都必须
            //    沿用同一个倒序基准，不能有一环把顺序打回正序。
            let reversed = withoutExcludedFavorites(Array(parsed.reversed()))
            // 🔴 v2.8.2：二次进入/刷新时保留已补齐的歌手/封面，不把之前的反查成果打回占位
            let merged = mergePreservingEnriched(reversed)
            // 🔴 v2.9.5：刚存进来的歌排到第一位（其余保持上面的倒序）
            let ordered = Self.mergingLocalFavorites(
                Self.mergingPinnedFavorite(KugouRecentAdditions.shared.ordered(merged, forListID: listid), listid: listid),
                name: name)
            // 🔴 v3.1.20：收藏过来的歌单常常在云歌单接口里返回 0 首（listid 是
            //    「收藏记录」的 id，不是可读的公开歌单 id）。这里按歌单名去公开搜索兜底，
            //    找到同名公开歌单后走 special 接口取歌，避免详情页一直「歌单是空的」。
            var finalOrdered = ordered
            if finalOrdered.isEmpty {
                finalOrdered = await Self.publicFallbackSongs(name: name)
            }
            songs = finalOrdered
            listVersion += 1
            Self.detailCache[listid] = finalOrdered
            Self.cacheTime[listid] = Date()
            // 🔴 2026-11-25：云端完整解析结果是权威数据，先沉淀进档案再并入收藏，
            //    这样「取消收藏 → 再收藏」时能从档案拿回正确歌名。
            LibraryStore.shared.learnSongs(finalOrdered)
            // 🔴 2026-11-15：默认收藏是云端收藏歌单，歌曲并入本地收藏，红心才会同步变红。
            await MainActor.run {
                Self.syncDefaultFavorites(finalOrdered, name: name)
            }
            // 🔴 2026-11-23(三)卡顿根因修复：onBatch 每批（6 首）都触发，570 首 ≈ 95 批，
            //    enrichSongArtists + enrichSongCovers 两路叠加 ≈ 190 次。旧代码每批都在主线程
            //    做【全量 ordered 排序 O(n log n) + 全量过滤 + 全量 favorites 校准 + 写缓存】，
            //    滚动时主线程被反复打断 → 卡顿。
            //    正解：把**所有昂贵计算**（排序/过滤/校准/写缓存/上屏）统一放进节流门闩，
            //    1.2s 最多做一次；补齐结束后的 final 再强制写一次全量，结果不丢。
            // ⚠️ 快照必须再过一次 ordered()，否则会把「刚加入的歌置顶」冲掉。
            Task { [finalOrdered] in
                let throttle = BatchThrottle()
                // 🔴 v3.2.2：批次上屏去重 —— 快照没实质变化就整批丢掉，
                //    别让 500 首的歌单每秒都重建一遍列表（这是大歌单卡顿的主因之一）。
                let gate = PlaylistBatchGate()
                let final = await KugouClient.shared.enrichPlaylistSongs(finalOrdered) { snapshot in
                    // 先过门闩：没到时间就整批跳过，不做任何排序/写缓存（这是卡顿的关键）。
                    guard throttle.shouldFlush(interval: 2.0) else { return }
                    let snapped = Self.mergingLocalFavorites(
                        Self.mergingPinnedFavorite(
                            withoutExcludedFavorites(KugouRecentAdditions.shared.ordered(snapshot, forListID: listid)),
                            listid: listid),
                        name: name)
                    guard gate.shouldApply(snapped) else { return }
                    Self.detailCache[listid] = snapped
                    // 🔴 v3.2.2：排序缓存指纹只看「首尾 id + 数量」，补齐只改字段不改顺序 →
                    //    不失效的话 `displayRows` 会一直返回旧数组，补到的歌手/封面根本不上屏。
                    PlaylistSortMemo.shared.invalidate(sortListKey)
                    songs = snapped
                    if gate.orderChanged(snapped) { listVersion += 1 }
                }
                let finalOrdered = Self.mergingLocalFavorites(
                    Self.mergingPinnedFavorite(
                        withoutExcludedFavorites(KugouRecentAdditions.shared.ordered(final, forListID: listid)),
                        listid: listid),
                    name: name)
                Self.detailCache[listid] = finalOrdered
                Self.cacheTime[listid] = Date()
                // 补齐后的实例（歌手/封面/歌名最全）再沉淀一次，主线程写档案避免并发。
                await MainActor.run { LibraryStore.shared.learnSongs(finalOrdered) }
                // 强制补最后一次（节流可能吞掉末尾批次）；保留补齐期间用户刚存进来的歌。
                let finalIDs = Set(finalOrdered.map(\.id))
                let fresh = songs.filter { !finalIDs.contains($0.id) }
                songs = fresh + finalOrdered
                listVersion += 1
            }
        } catch {
            // 🔴 v2.8.2：取消类错误不显示成「加载失败：已取消」
            let cancelled = (error as? URLError)?.code == .cancelled || error is CancellationError
            if !cancelled {
                errorMsg = error.localizedDescription
            }
        }
    }

    /// 🔴 v2.8.2：拿「裸解析」覆盖列表时，保留旧条目里已反查到的字段。
    private func mergePreservingEnriched(_ parsed: [Song]) -> [Song] {
        guard !songs.isEmpty, songs.count == parsed.count else { return parsed }
        let oldByID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return parsed.map { p in
            guard let old = oldByID[p.id] else { return p }
            var m = p
            if m.artist.trimmingCharacters(in: .whitespaces).isEmpty { m.artist = old.artist }
            if m.title.isEmpty { m.title = old.title }
            if m.album.isEmpty { m.album = old.album }
            if m.artworkURL == nil { m.artworkURL = old.artworkURL }
            if m.kugouAlbumID.isEmpty { m.kugouAlbumID = old.kugouAlbumID }
            return m
        }
    }
}

// MARK: - 酷狗账号中心

struct KugouAccountCenter: View {
    @ObservedObject private var kugouAuth = KugouAuth.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ZStack {
                        // 🔴 v2.8.4：头像改方形（圆角矩形底），之前是圆形
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AppStyle.accent.opacity(0.12)).frame(width: 80, height: 80)
                        CoverImage(url: kugouAuth.avatarURL,
                                   fallbackKeys: ["kg-user:\(kugouAuth.userId)"],
                                   seed: kugouAuth.nickname, size: 64, corner: 14)
                    }
                    Text(kugouAuth.nickname.isEmpty ? "酷狗用户 \(kugouAuth.userId)" : kugouAuth.nickname)
                        .font(.system(size: 18, weight: .bold)).foregroundStyle(AppStyle.primaryText)
                    if kugouAuth.isVip {
                        Text("酷狗 VIP").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(Color(red: 1.0, green: 0.85, blue: 0.2), in: Capsule())
                    }
                }
                .padding(.top, 30).padding(.bottom, 16)

                VStack(spacing: 0) {
                    HStack {
                        Text("用户 ID").foregroundStyle(AppStyle.secondaryText)
                        Spacer()
                        Text(kugouAuth.userId).foregroundStyle(AppStyle.primaryText)
                            .font(.system(size: 13, design: .monospaced))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Divider().padding(.leading, 16)
                    HStack {
                        Text("登录状态").foregroundStyle(AppStyle.secondaryText)
                        Spacer()
                        Text("已连接酷狗").foregroundStyle(.green).font(.system(size: 13))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)

                Button(role: .destructive) {
                    kugouAuth.logout()
                    dismiss()
                } label: {
                    Text("退出酷狗登录").frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)

                Text("退出后不会删除本地歌曲和下载记录")
                    .font(.system(size: 11)).foregroundStyle(AppStyle.tertiaryText)
            }
        }
        .navigationTitle("酷狗账号")
        .navigationBarTitleDisplayMode(.inline)
        // 🔴 v2.9.6(修正)：二级页/弹窗的导航栏统一改成白色（主页那四个保持淡蓝渐变）
        .kugouNavigationBarBackground()
    }
}

// MARK: - 首次登录免责声明
// 🔴 v2.6.3：KugouDisclaimerView 已整体移除（用户要求点「扫码登录」不再弹声明页），
// 扫码入口直接 post .auroraShowKugouLogin 拉起 KugouLoginSheet。

// MARK: - 左滑删除行（ScrollView + LazyVStack 里用；List 的 onDelete 只适用 List）

/// 左滑露出红色删除按钮的行容器。
/// 拖动超过阈值吸附显示按钮，点按钮执行 onDelete；再点行内容或往右滑回收。
/// 不用 List/onDelete：本地音乐页是 ScrollView + LazyVStack 自绘列表。
/// 🔴 2026-11-09：去掉 private —— 歌单 / 专辑详情页也要用同一套左滑删除。
struct SwipeToDeleteRow<Content: View>: View {
    let onDelete: () -> Void
    /// 按钮文案：曲库页用「删除」，歌单页用「移除」。
    var title: String = "删除"
    let content: Content

    /// 显式 init：保留 `SwipeToDeleteRow { ... } content: { ... }` 这种既有调用写法
    /// （加了带默认值的 title 之后，memberwise init 的参数顺序会变）。
    init(onDelete: @escaping () -> Void,
         title: String = "删除",
         @ViewBuilder content: () -> Content) {
        self.onDelete = onDelete
        self.title = title
        self.content = content()
    }

    /// 按钮宽度 + 余量 = 最大左滑距离
    private let revealWidth: CGFloat = 76
    @State private var offsetX: CGFloat = 0

    var body: some View {
        ZStack(alignment: .trailing) {
            Button {
                withAnimation(.easeOut(duration: 0.22)) { offsetX = 0 }
                onDelete()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 16, weight: .semibold))
                    Text(title).font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(width: 60, height: 56)
                .background(Color.red, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            // 未滑动时完全不出现（也不占命中区）
            .opacity(offsetX < -6 ? 1 : 0)
            .allowsHitTesting(offsetX < -6)

            content
                .offset(x: offsetX)
                // 🔴 横向优先：|dx| > |dy| 才跟手，避免和页面纵向滚动打架
                .gesture(
                    DragGesture(minimumDistance: 18)
                        .onChanged { v in
                            guard abs(v.translation.width) > abs(v.translation.height) else { return }
                            offsetX = min(0, max(-revealWidth, v.translation.width))
                        }
                        .onEnded { v in
                            withAnimation(.easeOut(duration: 0.22)) {
                                offsetX = (v.translation.width < -40 || v.predictedEndTranslation.width < -60)
                                    ? -revealWidth : 0
                            }
                        }
                )
        }
    }
}

// MARK: - 通知名扩展

extension Notification.Name {
    /// 全局请求弹酷狗登录 Sheet（LibraryView 顶栏按钮 / TabBar 按钮）
    static let auroraShowKugouLogin = Notification.Name("aurora.showKugouLogin")
    /// 酷狗登录成功，各页面刷新歌单
    static let auroraKugouLoginSuccess = Notification.Name("aurora.kugouLoginSuccess")
    /// 服务端拒绝 token（20017/20006）—— 需要重新扫码登录
    static let auroraKugouTokenRejected = Notification.Name("aurora.kugouTokenRejected")
    /// 🔴 v2.9.5：有歌曲被存进某个酷狗歌单，userInfo = ["listID": String, "songs": [Song]]
    static let auroraKugouSongsAdded = Notification.Name("aurora.kugouSongsAdded")
    /// 🔴 2026-11-12：在歌单详情页用吸顶行的「新建歌单」按钮创建了云歌单，
    ///    曲库页收到后强制重拉，回到列表就能立刻看到新歌单。
    static let auroraKugouPlaylistChanged = Notification.Name("aurora.kugouPlaylistChanged")
    /// 🔴 2026-11-22(三)：用户取消收藏了一首歌，object = song.id。
    ///    「默认收藏」歌单页收到后把该行从列表 + 详情缓存里移除（取消收藏 = 从默认收藏移除）。
    static let auroraFavoriteDidRemove = Notification.Name("aurora.favoriteDidRemove")
    /// 🔴 2026-11-22(六)：用户（重新）收藏了一首歌，object = Song。
    ///    「默认收藏」页收到后把这首歌插回列表 + 详情缓存，修复「取消后再收藏不显示」。
    static let auroraFavoriteDidAdd = Notification.Name("aurora.favoriteDidAdd")
    /// 🔴 2026-11-22(五)：任意页面收藏状态变化（增/删），object = song.id。
    ///    PlayerStore 收到后刷新当前歌的 isLiked，解决「收藏列表取消了、播放页/迷你条红心还亮」。
    static let auroraFavoriteDidChange = Notification.Name("aurora.favoriteDidChange")
    /// 🔴 2026-12-06：下载功能已关闭，任意入口点下载后全局弹「本应用不提供下载」。
    static let auroraDownloadDisabled = Notification.Name("aurora.downloadDisabled")
    /// 🔴 2026-12-06：没有可用音源，播放解析失败后全局弹窗提示，不再一首接一首跳。
    static let auroraNoUsableSource = Notification.Name("aurora.noUsableSource")
}

// MARK: - 大歌单后台补齐的上屏门闩

/// 🔴 v3.2.2：酷狗大歌单（几百首）后台补齐时，`onBatch` 每 6 首回调一次。
/// 旧代码每批都把整份数组写回 `songs` + `listVersion += 1`：
/// 500 首 ≈ 80 批，等于每秒把整张列表连同可见行重建一遍 → 滑动明显卡顿。
/// 这里记录上一次真正上屏的快照，内容没变就跳过；顺序变了才让行 token 失效。
final class PlaylistBatchGate: @unchecked Sendable {
    private var last: [Song] = []
    private var lastOrderKey = ""

    /// 与上次上屏内容完全一致 → 不必再刷 UI。
    func shouldApply(_ songs: [Song]) -> Bool {
        guard songs != last else { return false }
        last = songs
        return true
    }

    /// 行顺序（首尾 / 数量）变了才需要重建行的闭包。
    func orderChanged(_ songs: [Song]) -> Bool {
        let key = "\(songs.count)|\(songs.first?.id ?? "-")|\(songs.last?.id ?? "-")"
        guard key != lastOrderKey else { return false }
        lastOrderKey = key
        return true
    }
}

/// 🔴 2026-11-25：歌单列表行封面 —— 显示「**倒序列表第一首**」的专辑图。
///
/// 详情页把服务端歌曲整体 `reversed()`，所以「列表第一首」其实是服务端**最后一首**。
/// 旧版拉 `firstPageOnly` 的第一首 → 列表显示正序第一张，只有进过详情拿到缓存才变对。
/// 现在无缓存时直接走 `playlistSongs(lastOnly: true)` 翻到末页取最后一首，进列表即正确。
///
/// 设计要点：
///  · 静态缓存 `infoCache`：一个歌单只请求一次，滚动来回不重复发请求；
///  · 拿到歌曲后取它的 `coverFallbackKeys`（kg:hash / al:专辑id），交给 CoverImage
///    联网 resolve 真实专辑图 —— ⚠️ 云歌单歌曲的 artworkURL 常为空，只看它不生效；
///  · 失败 / 空歌单回退歌单自带封面 + seed 占位。
private struct PlaylistFirstCover: View {
    let playlist: KugouClient.KugouPlaylist

    /// 倒序第一首歌的封面信息。`keys` 交给 CoverImage resolve，`art` 是同步已登记的直连地址，
    /// `songID` 记录是哪首歌（用于判断第一首是否变化，避免误判 art 而反复重解析）。
    private struct CoverInfo {
        var songID: String = ""
        var keys: [String] = []
        var art: URL?
    }
    private static var infoCache: [String: CoverInfo] = [:]
    private static var checked: Set<String> = []
    private static let lock = NSLock()
    /// 🔴 v3.2.1：首曲封面信息落盘。之前只有内存缓存，每次冷启动列表行都要
    ///    先过一遍蓝色兜底图、再联网解析出首曲 → 用户说的「每次都过一遍这张图」。
    ///    现在把 songID / 兜底键 / 直连地址持久化，启动时直接拿上次的结果出图。
    private static let persistKey = "aurora.playlistFirstCoverCache"
    private static var persisted: [String: CoverInfo] = loadPersisted()
    private static let persistQueue = DispatchQueue(label: "aurora.playlist.cover.cache", qos: .utility)

    @State private var info = CoverInfo()
    @State private var loaded = false
    /// 🔴 v3.2.4：歌单自定义封面（用户在详情页换过就优先显示它）。
    @ObservedObject private var playlistCovers = PlaylistCoverStore.shared
    /// 🔴 2026-11-26：收藏增删时自增，强制 .task 重跑（同一个歌单 id 不会自己重跑）。
    @State private var refreshToken: UInt64 = 0

    private var taskID: String { "\(playlist.id)|\(refreshToken)" }

    private var resolvedURL: URL? {
        // 🔴 2026-11-29：缩略图直接取「最后加入歌单」那首歌的封面。
        //    解析完成前不要先顶歌单通用封面（服务端 pic 往往是旧选曲封面，
        //    用户先看到一张别的图、再换成最新一首，正是反馈的闪一下问题）。
        //    只有最新一首封面确实取不到时，才在 resolveCover 兜底链里回退通用封面。
        if loaded { return info.art ?? fallbackURL }
        if let cached = Self.cached(playlist.id), let art = cached.art { return art }
        return nil
    }
    private var fallbackURL: URL? { playlist.coverURL.flatMap { URL(string: $0) } }

    private var effectiveFallbackKeys: [String] {
        var keys = loaded ? info.keys : (Self.cached(playlist.id)?.keys ?? [])
        // 🔴 2026-11-29：解析完成前不要把歌单通用封面（kg-list:）塞进兜底链。
        //    否则上一次进详情页时登记过的通用封面会被 CoverImage 同步缓存顶上，
        //    先闪一张旧选曲/其它歌的图，再换成最新一首 —— 正是反馈的「先显示别的图」。
        //    只有最新一首封面确实取不到（loaded 后仍无 art），才把通用封面作为最后兜底。
        if loaded, info.art == nil {
            keys.append("kg-list:\(playlist.id)")
        }
        return keys
    }

    var body: some View {
        CoverImage(url: resolvedURL,
                   fallbackKeys: effectiveFallbackKeys,
                   seed: playlist.name, size: 54, corner: 5,
                   // 🔴 v3.2.1：首曲信息还没解析出来时不要先上蓝色兜底图（那就是用户
                   //    说的「每次启动都过一遍这张图」）。有落盘缓存时 resolvedURL 已就位，
                   //    图会直接从磁盘缓存出，占位只会是一瞬。
                   suppressOfflineFallback: !loaded && Self.cached(playlist.id) == nil,
                   overrideImage: playlistCovers.image(for: playlist.id))
            .task(id: taskID) {
                // 🔴 2026-11-26(三)：「默认收藏」以本地收藏表为权威首曲 —— 和详情页
                //    displaySongs 同一套补齐逻辑（新收藏置顶 + 排除取消项），所以用户在
                //    播放页点红心后，列表页还开着也能第一时间换成新首曲的封面，不必先进详情页。
                //    其它歌单仍用详情页缓存（已按倒序排好），没有缓存才翻到服务端末页。
                let cachedFirst: Song?
                if playlist.name == "默认收藏" {
                    cachedFirst = KugouPlaylistDetail.firstDisplaySong(
                        listid: playlist.id, name: playlist.name)
                } else {
                    cachedFirst = KugouPlaylistDetail.detailCache[playlist.id]?.first
                }
                let existing = Self.cached(playlist.id)
                let firstID = cachedFirst?.id ?? ""

                // 已有信息且第一首没变（或来的还是同一首）→ 直接用缓存，不重复解析。
                if let existing, Self.isChecked(playlist.id),
                   (firstID.isEmpty || firstID == existing.songID) {
                    await MainActor.run { info = existing; loaded = true }
                    return
                }

                // 确定倒序第一首：详情缓存优先（它已是 reversed 后的列表首行），
                // 否则翻到服务端末页取最后一首 —— 这样不用先进详情，列表就直接显示正确封面。
                // ⚠️ try? await 不能放在 ?? 的 autoclosure 里，改显式分支。
                let first: Song?
                if let cachedFirst {
                    first = cachedFirst
                } else {
                    // 🔴 最后一首可能没有 artworkURL，仍要靠 coverFallbackKeys resolve。
                    first = try? await KugouClient.shared
                        .playlistSongs(listid: playlist.id, lastOnly: true).last
                }
                Self.markChecked(playlist.id)

                var newInfo = CoverInfo()
                newInfo.songID = first?.id ?? ""
                if let first {
                    let keys = first.coverFallbackKeys
                    newInfo.keys = keys
                    // ⚠️ 必须主动 resolve 出直连 URL 当首选：CoverImage 的 url 非 nil 时
                    //    不会走 fallbackKeys 联网解析，传歌单封面 URL 会一直显示书法封面。
                    //    注意 await 不能放在 ?? 的 autoclosure 里，改成显式分支。
                    if let direct = first.artworkURL {
                        newInfo.art = direct
                    } else if let registered = CoverResolver.shared.firstAvailable(keys) {
                        newInfo.art = registered
                    } else {
                        newInfo.art = await CoverResolver.shared.resolveCover(for: keys)
                    }
                }
                // 最新一首封面实在取不到时，才把歌单通用封面挂到 list 兜底键上，
                // 供 CoverImage 兜底链命中；正常路径仍优先显示最新一首的专辑图，
                // 也不要把通用封面提前登记到该键上污染首帧。
                if newInfo.art == nil, let fb = fallbackURL {
                    CoverResolver.shared.register(fb, for: "kg-list:\(playlist.id)")
                }
                // 🔴 2026-11-26：notify 触发 refreshToken 变化时旧 task 会被取消，
                //    这里挡住它晚到的结果，避免把「新首曲」的封面又覆盖回旧封面。
                guard !Task.isCancelled else { return }
                Self.store(playlist.id, info: newInfo)
                await MainActor.run { info = newInfo; loaded = true }
            }
            // 🔴 2026-11-26：收藏 / 取消收藏（可能发生在播放页，列表页还开着）→
            //    失效本行缓存并重跑 task，首曲变了缩略图立刻跟着换。
            .onReceive(NotificationCenter.default.publisher(for: .auroraFavoriteDidAdd)) { _ in
                guard playlist.name == "默认收藏" else { return }
                Self.invalidate(playlist.id)
                refreshToken &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .auroraFavoriteDidRemove)) { _ in
                guard playlist.name == "默认收藏" else { return }
                Self.invalidate(playlist.id)
                refreshToken &+= 1
            }
    }

    private static func loadPersisted() -> [String: CoverInfo] {
        guard let raw = UserDefaults.standard.dictionary(forKey: persistKey) else { return [:] }
        var out: [String: CoverInfo] = [:]
        for (id, value) in raw {
            guard let dict = value as? [String: Any] else { continue }
            var info = CoverInfo()
            info.songID = dict["songID"] as? String ?? ""
            info.keys = dict["keys"] as? [String] ?? []
            if let s = dict["art"] as? String, !s.isEmpty { info.art = URL(string: s) }
            guard !info.keys.isEmpty || info.art != nil else { continue }
            out[id] = info
        }
        return out
    }

    private static func persist(_ id: String, info: CoverInfo?) {
        persistQueue.async {
            lock.lock()
            if let info { persisted[id] = info } else { persisted[id] = nil }
            let snapshot: [String: Any] = persisted.mapValues { item in
                ["songID": item.songID,
                 "keys": item.keys,
                 "art": item.art?.absoluteString ?? ""] as [String: Any]
            }
            lock.unlock()
            UserDefaults.standard.set(snapshot, forKey: persistKey)
        }
    }

    private static func cached(_ id: String) -> CoverInfo? {
        lock.lock(); defer { lock.unlock() }
        if let hit = infoCache[id] { return hit }
        // 冷启动：内存空，直接拿上次落盘的结果 —— 首帧就能出真封面。
        if let saved = persisted[id] {
            infoCache[id] = saved
            checked.insert(id)
            return saved
        }
        return nil
    }
    private static func isChecked(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return checked.contains(id)
    }
    private static func markChecked(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        checked.insert(id)
    }
    private static func store(_ id: String, info: CoverInfo) {
        lock.lock()
        infoCache[id] = info
        checked.insert(id)
        lock.unlock()
        persist(id, info: info)
    }
    /// 🔴 2026-11-26：首曲变了要删掉旧解析结果，下次 task 会重新 resolve 新封面。
    private static func invalidate(_ id: String) {
        lock.lock()
        infoCache[id] = nil
        checked.remove(id)
        lock.unlock()
        persist(id, info: nil)
    }
}
