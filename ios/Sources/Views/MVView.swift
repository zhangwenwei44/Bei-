import SwiftUI
import AVFoundation

// MARK: - MV 板块

/// 发现页「MV」板块：热门 MV 列表 + 关键词搜索 + 内置播放器。
/// 数据源为酷狗官方接口；播放地址走 trackermv，key = md5(hash + "kugoumvcloud")，
/// 不需要设备签名或账号。
struct MVView: View {
    @State private var query = ""
    @State private var items: [MVItem] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var presentPlayer: MVDestination?

    private struct MVDestination: Identifiable {
        let item: MVItem
        var id: String { item.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar

            ScrollView {
                LazyVStack(spacing: 14) {
                    if isLoading && items.isEmpty {
                        ProgressView()
                            .padding(.top, 60)
                    } else if items.isEmpty {
                        emptyState
                    } else {
                        ForEach(items) { item in
                            MVRow(item: item) {
                                open(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .onAppear {
            if items.isEmpty { Task { await loadTrending() } }
        }
        // 🔴 用 fullScreenCover：嵌在发现页 ScrollView 里的 .sheet 在部分机型上不弹出。
        .fullScreenCover(item: $presentPlayer) { dest in
            MVPlayerView(item: dest.item)
        }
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
            if q.isEmpty {
                await loadTrending()
                return
            }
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
            Text(errorText ?? "没有找到相关 MV")
                .font(.system(size: 15))
                .foregroundStyle(AppStyle.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: 数据加载

    private func loadTrending() async {
        isLoading = true
        errorText = nil
        let list = await KugouClient.shared.trendingMVs()
        items = list
        if list.isEmpty {
            // 热门接口兜底：退化为通用关键词搜索。
            items = await KugouClient.shared.searchMV(keyword: "热门")
        }
        isLoading = false
    }

    private func search(_ keyword: String) async {
        isLoading = true
        errorText = nil
        items = await KugouClient.shared.searchMV(keyword: keyword)
        isLoading = false
    }

    private func open(_ item: MVItem) {
        // 先把播放器页面弹出来，地址在播放器内部异步解析，避免解析期间点击毫无反应。
        presentPlayer = MVDestination(item: item)
    }
}

// MARK: - MV 列表行

private struct MVRow: View {
    let item: MVItem
    let onTap: () -> Void

    var body: some View {
        Button {
            onTap()
        } label: {
            HStack(spacing: 12) {
                ZStack(alignment: .center) {
                    CoverImage(url: item.coverURL, seed: item.title, size: 120, corner: 10,
                               displayWidth: 168, displayHeight: 96)
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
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
                .clipped()

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppStyle.primaryText)
                        .lineLimit(2)
                    Text(item.artist)
                        .font(.system(size: 13))
                        .foregroundStyle(AppStyle.secondaryText)
                        .lineLimit(1)
                    if item.playCount > 0 {
                        Text("\(item.playCount) 次播放")
                            .font(.system(size: 12))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - MV 播放器

private struct MVPlayerView: View {
    let item: MVItem

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: MVPlayerModel
    @State private var controlsVisible = true

    init(item: MVItem) {
        self.item = item
        _model = StateObject(wrappedValue: MVPlayerModel(item: item))
    }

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
                        Task { await model.load() }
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

            // 顶部关闭按钮：加载 / 失败 / 播放任何状态下都常驻，避免失败后页面卡死退不出。
            VStack {
                HStack {
                    Button {
                        dismiss()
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
                VStack {
                    Spacer()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white)
                            Text(item.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Spacer()
                        Button {
                            model.toggle()
                        } label: {
                            Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 44))
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(16)
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            Task { await model.load() }
        }
    }
}

/// MV 播放器模型：持有 AVPlayer，退出时暂停释放。
@MainActor
private final class MVPlayerModel: ObservableObject {
    let player: AVPlayer
    @Published var isPlaying = false
    @Published var loading = true
    @Published var error: String?

    private let item: MVItem

    init(item: MVItem) {
        self.item = item
        player = AVPlayer()
    }

    deinit {
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func load() async {
        loading = true
        error = nil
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

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {}
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
