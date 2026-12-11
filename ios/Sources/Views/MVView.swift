import SwiftUI
import AVFoundation
import UIKit

// MARK: - MV 板块

/// 发现页「MV」板块：多个分区（热门 / 华语 / 经典老歌 / DJ）+ 关键词搜索 + 内置横屏全屏播放器。
/// 数据源为酷狗官方接口；播放地址走 trackermv，key = md5(hash + "kugoumvcloud")，
/// 不需要设备签名或账号。
struct MVView: View {
    @State private var query = ""
    @State private var sections: [MVSection] = []
    @State private var searchResults: [MVItem] = []
    @State private var isLoading = false

    private struct MVSection: Identifiable {
        let id: String
        let title: String
        let items: [MVItem]
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar

            ScrollView {
                LazyVStack(spacing: 22) {
                    if isLoading && sections.isEmpty && searchResults.isEmpty {
                        ProgressView()
                            .padding(.top, 60)
                    } else if isSearching {
                        if searchResults.isEmpty {
                            emptyState
                        } else {
                            sectionRow(title: "搜索结果", items: searchResults)
                        }
                    } else if sections.isEmpty {
                        emptyState
                    } else {
                        ForEach(sections) { section in
                            sectionRow(title: section.title, items: section.items)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .onAppear {
            if sections.isEmpty { Task { await loadSections() } }
        }
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: 搜索栏

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AppStyle.secondaryText)
            TextField("搜索 MV", text: $query)
                .font(.system(size: 13))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(AppStyle.secondaryText.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            if q.isEmpty { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, q == query.trimmingCharacters(in: .whitespaces) else { return }
            await search(q)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "tv.music.note")
                .font(.system(size: 44))
                .foregroundStyle(AppStyle.tertiaryText)
            Text("没有找到相关 MV")
                .font(.system(size: 15))
                .foregroundStyle(AppStyle.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: 分区行

    private func sectionRow(title: String, items: [MVItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                        MVSectionCard(item: item) {
                            open(queue: items, index: offset)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: 数据加载

    private func loadSections() async {
        isLoading = true
        async let trending = KugouClient.shared.trendingMVs(pageSize: 12)
        async let huayu = KugouClient.shared.searchMV(keyword: "华语流行", pageSize: 12)
        async let oldies = KugouClient.shared.searchMV(keyword: "经典老歌", pageSize: 12)
        async let dj = KugouClient.shared.searchMV(keyword: "热门DJ", pageSize: 12)

        var built: [MVSection] = []
        let t = await trending
        if !t.isEmpty {
            built.append(MVSection(id: "trending", title: "热门 MV", items: t))
        }
        let grouped: [(String, [MVItem])] = [
            ("华语流行", await huayu),
            ("经典老歌", await oldies),
            ("热门 DJ", await dj),
        ]
        for (title, list) in grouped where !list.isEmpty {
            built.append(MVSection(id: title, title: title, items: list))
        }
        sections = built
        isLoading = false
    }

    private func search(_ keyword: String) async {
        isLoading = true
        searchResults = await KugouClient.shared.searchMV(keyword: keyword, pageSize: 30)
        isLoading = false
    }

    private func open(queue: [MVItem], index: Int) {
        MVPresenter.shared.present(queue: queue, index: index)
    }
}

// MARK: - 分区卡片（横向滚动）

private struct MVSectionCard: View {
    let item: MVItem
    let onTap: () -> Void

    var body: some View {
        Button {
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .center) {
                    CoverImage(url: item.coverURL, seed: item.title, size: 120, corner: 10,
                               displayWidth: 168, displayHeight: 96)
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 4)
                    Text(Double(item.duration).clockString)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(6)
                }
                .frame(width: 168, height: 96)
                .clipped()

                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
                    .lineLimit(2)
                    .frame(width: 168, alignment: .leading)
                Text(item.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.secondaryText)
                    .lineLimit(1)
                    .frame(width: 168, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - MV 横屏全屏播放器

private struct MVPlayerView: View {
    let queue: [MVItem]

    @StateObject private var model: MVPlayerModel
    @State private var controlsVisible = true

    init(queue: [MVItem], index: Int) {
        self.queue = queue
        _model = StateObject(wrappedValue: MVPlayerModel(queue: queue, index: index))
    }

    private var current: MVItem { model.queue[model.index] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if model.loading {
                ProgressView()
                    .tint(.white)
            } else if let error = model.error {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 36))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(error)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button {
                        Task { await model.loadCurrent() }
                    } label: {
                        Text("重试")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            } else {
                MVPlayerLayer(player: model.player)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation { controlsVisible.toggle() }
                    }
            }

            // 顶部关闭按钮：任何状态下都常驻，避免失败后页面卡死退不出。
            VStack {
                HStack {
                    Button {
                        MVPresenter.shared.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    Spacer()
                }
                .padding(16)
                Spacer()
            }

            if controlsVisible, !model.loading, model.error == nil {
                VStack(spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(current.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Text(current.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Spacer()
                    }

                    HStack(spacing: 28) {
                        Button {
                            model.previous()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(model.canPrev ? .white : .white.opacity(0.3))
                        }
                        .disabled(!model.canPrev)

                        Button {
                            model.toggle()
                        } label: {
                            Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 52))
                                .foregroundStyle(.white)
                        }

                        Button {
                            model.next()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(model.canNext ? .white : .white.opacity(0.3))
                        }
                        .disabled(!model.canNext)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
        }
        .onAppear {
            // 屏幕常亮；横屏旋转由 MVPresenter 呈现完成后触发，避免与呈现动画竞争。
            IdleTimerKeeper.shared.set("player-landscape", true)
            Task { await model.loadCurrent() }
        }
        .onDisappear {
            // 退出时恢复竖屏 + 取消常亮。
            OrientationLock.shared.exitLandscape()
            IdleTimerKeeper.shared.set("player-landscape", false)
        }
    }
}

/// MV 播放器模型：持有队列与当前位置，支持上一首 / 下一首；退出时暂停释放。
@MainActor
private final class MVPlayerModel: ObservableObject {
    let player: AVPlayer
    let queue: [MVItem]
    @Published var index: Int
    @Published var isPlaying = false
    @Published var loading = true
    @Published var error: String?

    var canPrev: Bool { index > 0 }
    var canNext: Bool { index < queue.count - 1 }

    private var endObserver: NSObjectProtocol?

    init(queue: [MVItem], index: Int) {
        self.queue = queue
        self.index = index
        player = AVPlayer()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.next() }
        }
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func loadCurrent() async {
        guard queue.indices.contains(index) else { return }
        loading = true
        error = nil
        let item = queue[index]
        let result = await KugouClient.shared.mvVideoURL(hash: item.hash)
        guard let url = result.url else {
            error = result.error ?? "MV 解析失败，请稍后再试"
            loading = false
            return
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
        isPlaying = true
        loading = false
    }

    func previous() {
        guard canPrev else { return }
        index -= 1
        Task { await loadCurrent() }
    }

    func next() {
        guard canNext else { return }
        index += 1
        Task { await loadCurrent() }
    }

    func toggle() {
        if player.rate == 0 {
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
    }
}

/// AVPlayerLayer 的 SwiftUI 包装（iOS 16 无 VideoPlayer）。
private struct MVPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = .resizeAspect
        uiView.setNeedsLayout()
    }
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 🔴 横屏旋转后强制把 AVPlayerLayer 帧对齐到视图 bounds，
        // 否则层会残留呈现前的竖屏几何，出现左右黑边 / 画面拉伸错位。
        playerLayer.frame = bounds
    }
}

// MARK: - MV 播放器 UIKit 呈现器

/// 🔴 横屏播放器必须用 UIKit 级 present() 呈现（UIHostingController + .fullScreen），
/// 不能用 SwiftUI fullScreenCover：强制旋转后 cover 的命中测试区不随旋转更新，
/// 横屏里返回 / 切歌按钮会点不到（与主播放页同一套方案）。
private final class MVPresenter {
    static let shared = MVPresenter()
    private weak var currentVC: UIViewController?
    private init() {}

    private var mainWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { w in
                let s = w.screen.bounds
                return w.bounds.width > 0
                    && abs(w.bounds.width - s.width) < 1
                    && abs(w.bounds.height - s.height) < 1
            }
    }

    private var rootViewController: UIViewController? {
        mainWindow?.rootViewController
    }

    func present(queue: [MVItem], index: Int) {
        guard currentVC == nil, let root = rootViewController,
              root.presentedViewController == nil else { return }
        let host = MVHostingController(rootView: MVPlayerView(queue: queue, index: index))
        host.modalPresentationStyle = .fullScreen
        host.modalTransitionStyle = .crossDissolve
        host.modalPresentationCapturesStatusBarAppearance = true
        currentVC = host
        root.present(host, animated: true) {
            // 🔴 等呈现动画结束、视图完成首帧布局后再转横屏；
            // 提前旋转会让 SwiftUI 视图按竖屏几何锁定，控制条与视频层错位。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                OrientationLock.shared.enterLandscape()
            }
        }
    }

    func dismiss() {
        guard let vc = currentVC else { return }
        currentVC = nil
        vc.dismiss(animated: true, completion: nil)
    }
}

private final class MVHostingController<Content: View>: UIHostingController<Content> {
    override var prefersHomeIndicatorAutoHidden: Bool {
        OrientationLock.shared.isLandscapePlayer
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsStatusBarAppearanceUpdate()
    }
}
