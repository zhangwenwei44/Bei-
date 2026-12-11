import SwiftUI
import AVFoundation

// MARK: - MV 板块

/// 发现页「MV」板块：多个分区（热门 / 华语 / 经典老歌 / DJ）+ 关键词搜索 + 内置全屏播放器。
/// 数据源为酷狗官方接口；播放地址走 trackermv，key = md5(hash + "kugoumvcloud")，
/// 不需要设备签名或账号。
struct MVView: View {
    @State private var query = ""
    @State private var sections: [MVSection] = []
    @State private var searchResults: [MVItem] = []
    @State private var isLoading = false
    @State private var presentPlayer: MVDestination?

    private struct MVSection: Identifiable {
        let id: String
        let title: String
        let items: [MVItem]
    }

    private struct MVDestination: Identifiable {
        let queue: [MVItem]
        let index: Int
        var id: String { queue[index].id }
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
        // 🔴 用 fullScreenCover：嵌在发现页 ScrollView 里的 .sheet 在部分机型上不弹出。
        .fullScreenCover(item: $presentPlayer) { dest in
            MVPlayerView(queue: dest.queue, index: dest.index)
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
        presentPlayer = MVDestination(queue: queue, index: index)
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

// MARK: - MV 播放器（全屏 + 上一首 / 下一首）

private struct MVPlayerView: View {
    let queue: [MVItem]

    @Environment(\.dismiss) private var dismiss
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
                .frame(maxWidth: .infinity, alignment: .bottom)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
        }
        .onAppear {
            Task { await model.loadCurrent() }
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
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {}
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
