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
                            searchResultList(items: searchResults)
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

    // MARK: 搜索结果列表（纵向行式）

    private func searchResultList(items: [MVItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("搜索结果")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
                .padding(.horizontal, 16)

            LazyVStack(spacing: 14) {
                ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                    MVListRow(item: item) {
                        open(queue: items, index: offset)
                    }
                }
            }
            .padding(.horizontal, 16)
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
        // 🔴 v3.4.20：进 MV 前先暂停音频，避免搜索页 / 分区卡片点进来时歌曲与 MV 同时播放重音。
        PlayerStore.shared.pause()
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

// MARK: - 搜索结果列表行（封面缩略 + 歌名 + 歌手 + 时长）

private struct MVListRow: View {
    let item: MVItem
    let onTap: () -> Void

    var body: some View {
        Button {
            onTap()
        } label: {
            HStack(spacing: 12) {
                ZStack(alignment: .center) {
                    CoverImage(url: item.coverURL, seed: item.title, size: 128, corner: 5,
                               displayWidth: 128, displayHeight: 72)
                        .frame(width: 128, height: 72)
                        .clipped()
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 4)
                    Text(Double(item.duration).clockString)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(5)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppStyle.primaryText)
                        .lineLimit(1)
                    Text(item.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(AppStyle.secondaryText)
                        .lineLimit(1)
                    Text(Double(item.duration).clockString)
                        .font(.system(size: 11))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 当前歌曲列表行（从音乐播放页带入，供右侧面板展示）

struct AudioRow: Identifiable {
    let id: String
    let title: String
    let artist: String
    var coverURL: URL?
}

// MARK: - MV 横屏全屏播放器

private struct MVPlayerView: View {
    let queue: [MVItem]
    let audioQueue: [AudioRow]
    let audioIndex: Int

    @StateObject private var model: MVPlayerModel
    @State private var chromeVisible = true
    @State private var showList = false
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hideTask: Task<Void, Never>?

    init(queue: [MVItem], index: Int, audioQueue: [AudioRow] = [], audioIndex: Int = -1) {
        self.queue = queue
        self.audioQueue = audioQueue
        self.audioIndex = audioIndex
        _model = StateObject(wrappedValue: MVPlayerModel(
            mvQueue: queue, mvIndex: index, audioRows: audioQueue, audioIndex: audioIndex))
    }

    /// 闲置 3.5 秒后自动隐藏整套控件；有新操作则重置计时。
    private func scheduleAutoHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { chromeVisible = false }
        }
    }

    /// 有操作时：保持控件可见并重新计时自动隐藏。
    private func poke() {
        chromeVisible = true
        scheduleAutoHide()
    }
    private var displayTime: Double { isScrubbing ? scrubValue : model.currentTime }
    private var progress: Double {
        guard model.duration > 0 else { return 0 }
        return min(1, max(0, displayTime / model.duration))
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

                // 透明触控层：点视频切显隐控件；置于控件下层，避免遮挡按钮命中。
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation { chromeVisible.toggle() }
                        if chromeVisible { scheduleAutoHide() } else { hideTask?.cancel() }
                    }
            }

            if !model.loading, model.error == nil {
                VStack(spacing: 0) {
                    // 顶部栏：返回 + 歌名 - 歌手
                    HStack(spacing: 12) {
                        Button {
                            MVPresenter.shared.dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        Text("\(model.currentTitle) - \(model.currentArtist)")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .opacity(chromeVisible ? 1 : 0)

                    Spacer()

                    // 底部：进度条 + 控制行（三键左下、列表右下）
                    if chromeVisible {
                        VStack(spacing: 12) {
                            HStack(spacing: 12) {
                                Text(displayTime.clockString)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(minWidth: 40, alignment: .leading)

                                GeometryReader { geo in
                                    let w = geo.size.width
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.white.opacity(0.30)).frame(height: 3)
                                        Capsule().fill(.white).frame(width: progress * w, height: 3)
                                        Circle().fill(.white)
                                            .frame(width: 12, height: 12)
                                            .offset(x: progress * w - 6)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                                    .contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 0)
                                        .onChanged { v in
                                            guard model.duration > 0, w > 0 else { return }
                                            if !isScrubbing {
                                                isScrubbing = true
                                                scrubValue = model.currentTime
                                            }
                                            scrubValue = min(1, max(0, v.location.x / w)) * model.duration
                                        }
                                        .onEnded { _ in
                                            model.seek(to: scrubValue)
                                            isScrubbing = false
                                            poke()
                                        })
                                }
                                .frame(height: 24)

                                Text(model.duration.clockString)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(minWidth: 40, alignment: .trailing)
                            }

                            // 控制行：三键左下角，列表按钮右下角
                            HStack(spacing: 26) {
                                HStack(spacing: 30) {
                                    Button {
                                        poke()
                                        model.previous()
                                    } label: {
                                        Image(systemName: "backward.fill")
                                            .font(.system(size: 24))
                                            .foregroundStyle(model.canPrev ? .white.opacity(0.85) : .white.opacity(0.3))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .disabled(!model.canPrev)

                                    Button {
                                        poke()
                                        model.toggle()
                                    } label: {
                                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 30))
                                            .foregroundStyle(.white)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }

                                    Button {
                                        poke()
                                        model.next()
                                    } label: {
                                        Image(systemName: "forward.fill")
                                            .font(.system(size: 24))
                                            .foregroundStyle(model.canNext ? .white.opacity(0.85) : .white.opacity(0.3))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .disabled(!model.canNext)
                                }
                                Spacer()
                                // 画面质量选择：在列表按钮前面，循环切换可用清晰度。
                                Button {
                                    poke()
                                    model.cycleQuality()
                                } label: {
                                    Text(model.currentQuality?.label ?? "高清")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .padding(.horizontal, 10)
                                        .frame(height: 44)
                                        .contentShape(Rectangle())
                                }
                                Button {
                                    hideTask?.cancel()
                                    showList = true
                                } label: {
                                    Image(systemName: "list.bullet")
                                        .font(.system(size: 20))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 8)
                    }
                }
            }

            // 右侧队列面板（覆盖在视频上方）
            if showList {
                HStack(spacing: 0) {
                    Color.black.opacity(0.35)
                        .contentShape(Rectangle())
                        .onTapGesture { showList = false }
                    if audioQueue.isEmpty {
                        MVQueuePanel(queue: model.mvQueue, currentIndex: model.mvIndex) { idx in
                            model.jump(to: idx)
                            showList = false
                        }
                        .frame(width: 300)
                    } else {
                        AudioQueuePanel(rows: audioQueue, currentIndex: model.audioIndex) { row in
                            Task { await model.selectAudio(row) }
                            showList = false
                        }
                        .frame(width: 300)
                    }
                }
                .ignoresSafeArea()
            }
        }
        .onAppear {
            // 屏幕常亮；横屏旋转由 MVPresenter 呈现完成后触发，避免与呈现动画竞争。
            IdleTimerKeeper.shared.set("player-landscape", true)
            scheduleAutoHide()
            Task { await model.loadCurrent() }
            model.prefetchCovers()
        }
        .onDisappear {
            hideTask?.cancel()
            // 退出时恢复竖屏 + 取消常亮 + 重刷迷你条快照。
            OrientationLock.shared.exitLandscape()
            IdleTimerKeeper.shared.set("player-landscape", false)
            PlayerStore.shared.refreshMiniSnapshot()
        }
    }
}

/// 横屏播放器内的队列列表（底部弹出）。
/// 右侧悬浮队列面板：覆盖在视频上方，行内显示封面缩略图 + 歌名 + 歌手。
private struct MVQueuePanel: View {
    let queue: [MVItem]
    let currentIndex: Int
    let onPick: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("MV 列表")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(queue.enumerated()), id: \.element.id) { offset, item in
                        Button {
                            onPick(offset)
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: item.coverURL, seed: item.title, size: 120, corner: 5,
                                           displayWidth: 72, displayHeight: 44,
                                           retainPreviousOnUpdate: true)
                                    .frame(width: 72, height: 44)
                                    .clipped()
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.system(size: 14, weight: offset == currentIndex ? .semibold : .regular))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(item.artist)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.65))
                                        .lineLimit(1)
                                }
                                Spacer()
                                if offset == currentIndex {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(AppStyle.accent)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.92))
    }
}

/// 从音乐播放页带入的当前歌曲列表面板：行内显示封面 + 歌名 + 歌手，点按搜该曲 MV 播放。
private struct AudioQueuePanel: View {
    let rows: [AudioRow]
    let currentIndex: Int
    let onPick: (AudioRow) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("当前播放列表")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { offset, row in
                        Button {
                            onPick(row)
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: row.coverURL, seed: row.title, size: 120, corner: 5,
                                           displayWidth: 72, displayHeight: 44,
                                           retainPreviousOnUpdate: true)
                                    .frame(width: 72, height: 44)
                                    .clipped()
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.title)
                                        .font(.system(size: 14, weight: offset == currentIndex ? .semibold : .regular))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(row.artist)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.65))
                                        .lineLimit(1)
                                }
                                Spacer()
                                if offset == currentIndex {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(AppStyle.accent)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.92))
    }
}

/// MV 播放器模型：有带入歌曲列表时，上下一首按列表切并逐首搜 MV；
/// 否则按 MV 搜索结果队列切歌。退出时暂停释放。
@MainActor
private final class MVPlayerModel: ObservableObject {
    let player: AVPlayer
    var mvQueue: [MVItem]
    @Published var mvIndex: Int
    var audioRows: [AudioRow]
    @Published var audioIndex: Int

    @Published var isPlaying = false
    @Published var loading = true
    @Published var error: String?
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var qualities: [KugouClient.MVQuality] = []
    @Published var qualityIndex: Int = 0

    var currentQuality: KugouClient.MVQuality? {
        qualities.indices.contains(qualityIndex) ? qualities[qualityIndex] : nil
    }

    var usesAudio: Bool { !audioRows.isEmpty }
    var canPrev: Bool { usesAudio ? audioIndex > 0 : mvIndex > 0 }
    var canNext: Bool { usesAudio ? audioIndex < audioRows.count - 1 : mvIndex < mvQueue.count - 1 }

    var currentTitle: String {
        if usesAudio, audioRows.indices.contains(audioIndex) { return audioRows[audioIndex].title }
        if mvQueue.indices.contains(mvIndex) { return mvQueue[mvIndex].title }
        return ""
    }
    var currentArtist: String {
        if usesAudio, audioRows.indices.contains(audioIndex) { return audioRows[audioIndex].artist }
        if mvQueue.indices.contains(mvIndex) { return mvQueue[mvIndex].artist }
        return ""
    }

    private var endObserver: NSObjectProtocol?
    private var timeObserver: Any?

    init(mvQueue: [MVItem], mvIndex: Int, audioRows: [AudioRow], audioIndex: Int) {
        self.mvQueue = mvQueue
        self.mvIndex = mvIndex
        self.audioRows = audioRows
        self.audioIndex = audioIndex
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
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func loadCurrent() async {
        guard mvQueue.indices.contains(mvIndex) else { return }
        loading = true
        error = nil
        currentTime = 0
        duration = 0
        let item = mvQueue[mvIndex]
        let options = await KugouClient.shared.mvQualityOptions(hash: item.hash)
        guard let first = options.first else {
            error = "MV 解析失败，请稍后再试"
            loading = false
            return
        }
        qualities = options
        qualityIndex = 0
        let avItem = AVPlayerItem(url: first.url)
        player.replaceCurrentItem(with: avItem)
        installTimeObserver()
        player.play()
        isPlaying = true
        loading = false
    }

    /// 循环切换可用清晰度（只有一档时不响应）。
    func cycleQuality() {
        guard qualities.count > 1 else { return }
        qualityIndex = (qualityIndex + 1) % qualities.count
        guard let q = currentQuality else { return }
        let avItem = AVPlayerItem(url: q.url)
        player.replaceCurrentItem(with: avItem)
        player.play()
        isPlaying = true
    }

    func previous() {
        guard canPrev else { return }
        if usesAudio {
            audioIndex -= 1
            let row = audioRows[audioIndex]
            Task { await searchAndPlay(row) }
        } else {
            mvIndex -= 1
            Task { await loadCurrent() }
        }
    }

    func next() {
        guard canNext else { return }
        if usesAudio {
            audioIndex += 1
            let row = audioRows[audioIndex]
            Task { await searchAndPlay(row) }
        } else {
            mvIndex += 1
            Task { await loadCurrent() }
        }
    }

    func jump(to target: Int) {
        guard mvQueue.indices.contains(target), target != mvIndex else { return }
        mvIndex = target
        Task { await loadCurrent() }
    }

    /// 点当前歌曲列表里的某一首：定位到该行并按「歌名 + 歌手」搜 MV 播放。
    func selectAudio(_ row: AudioRow) async {
        if let i = audioRows.firstIndex(where: { $0.id == row.id }) { audioIndex = i }
        await searchAndPlay(row)
    }

    /// 按歌曲行搜索对应 MV，替换 MV 队列并播放第一支结果。
    func searchAndPlay(_ row: AudioRow) async {
        let keyword = [row.title, row.artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return }
        let results = await KugouClient.shared.searchMV(keyword: keyword, pageSize: 20)
        guard !results.isEmpty else { return }
        mvQueue = results
        mvIndex = 0
        // 用搜到的 MV 封面替换该行原来的专辑封面，列表缩略图显示 MV 图片。
        if usesAudio, audioRows.indices.contains(audioIndex) {
            audioRows[audioIndex].coverURL = results[0].coverURL
        }
        await loadCurrent()
    }

    /// 后台逐首搜 MV，把列表每一行的专辑封面替换成对应 MV 封面（只取首条结果）。
    func prefetchCovers() {
        guard usesAudio else { return }
        Task {
            for i in audioRows.indices {
                let row = audioRows[i]
                let keyword = [row.title, row.artist]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                guard !keyword.isEmpty else { continue }
                let results = await KugouClient.shared.searchMV(keyword: keyword, pageSize: 1)
                if let cover = results.first?.coverURL {
                    audioRows[i].coverURL = cover
                }
            }
        }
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

    func seek(to seconds: Double) {
        let t = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: t)
        currentTime = seconds
    }

    private func installTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 2),
            queue: .main
        ) { [weak self] t in
            Task { @MainActor in
                guard let self else { return }
                self.currentTime = t.seconds
                if self.duration <= 0,
                   let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                }
            }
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

    /// 走到最顶层已呈现的 VC：MV 可能从主播放页之上再 present，
    /// 根控制器的 presentedViewController 已是播放页，不能再用它做呈现基准。
    private var topmostViewController: UIViewController? {
        guard var vc = rootViewController else { return nil }
        while let p = vc.presentedViewController { vc = p }
        return vc
    }

    func present(queue: [MVItem], index: Int, audioQueue: [AudioRow] = [], audioIndex: Int = -1) {
        // 🔴 兜底：任何入口进横屏 MV 前都先暂停音频，杜绝两边同时出声。
        PlayerStore.shared.pause()
        guard currentVC == nil, let top = topmostViewController else { return }
        let host = MVHostingController(rootView: MVPlayerView(
            queue: queue, index: index, audioQueue: audioQueue, audioIndex: audioIndex))
        host.modalPresentationStyle = .fullScreen
        host.modalTransitionStyle = .crossDissolve
        host.modalPresentationCapturesStatusBarAppearance = true
        currentVC = host
        top.present(host, animated: true) {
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
        // 优先收编强引用的 VC；兜底取最顶层 presented VC，避免弱引用丢失导致返回无反应。
        let target = currentVC ?? topmostViewController
        currentVC = nil
        guard let vc = target else { return }
        // 🔴 先强制转回竖屏再 dismiss，避免退出时先露一段横屏的音乐播放器。
        OrientationLock.shared.exitLandscape()
        vc.dismiss(animated: true)
    }
}

/// 从音乐播放页按「歌名 + 歌手」搜 MV 并进入横屏播放器的公开入口。
@MainActor
final class MVPlayerLauncher {
    static let shared = MVPlayerLauncher()
    private init() {}

    func play(title: String, artist: String) {
        // 🔴 v3.4.15：进入 MV 前先暂停当前音频，避免 MV 与歌曲同时播放出现重音。
        PlayerStore.shared.pause()

        let keyword = [title, artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return }

        // 🔴 把当前歌曲列表一起带入 MV 播放器右侧面板展示。
        let rows: [AudioRow] = PlayerStore.shared.queue.map { song in
            AudioRow(id: song.id, title: song.cleanTitle, artist: song.artist, coverURL: song.artworkURL)
        }
        let currentIdx = PlayerStore.shared.currentIndex

        Task {
            let results = await KugouClient.shared.searchMV(keyword: keyword, pageSize: 20)
            guard !results.isEmpty else { return }
            MVPresenter.shared.present(queue: results, index: 0, audioQueue: rows, audioIndex: currentIdx)
        }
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
