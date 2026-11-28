import SwiftUI

/// 🔴 v3.0.14：缓存管理页 —— 分类查看下载歌曲 / 图片缓存 / 播放缓存 / 其他缓存的占用，
/// 每项可单独清理。统计与清理都走 CacheManager，后台 IO，完成后回主线程刷新。
/// 🔴 v3.0.15：整体重做为卡片式布局 —— 顶部总览卡（可清理缓存总量 + 分段占比条），
///    下面每类一张卡：彩色图标圆底 + 标题/说明 + 大号占用数字 + 胶囊「清理」按钮。
///    圆角与其他页面统一为 5。
struct CacheSettingsView: View {
    @ObservedObject private var manager = CacheManager.shared
    @State private var confirm: CacheManager.Category?
    @State private var confirmClearAll = false
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    private let accent = AppStyle.accent
    private let pageBg = AppStyle.background
    private let cardBg = AppStyle.surface
    private let textPrimary = AppStyle.primaryText
    private let textSecondary = AppStyle.secondaryText
    private let textTertiary = AppStyle.tertiaryText

    /// 可清理缓存（不含已下载歌曲）
    private var clearableTotal: Int64 {
        manager.size(of: .images) + manager.size(of: .playback) + manager.size(of: .other)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summaryCard
                categoryCard(.downloads)
                categoryCard(.images)
                categoryCard(.playback)
                categoryCard(.other)
                Text("「下载歌曲」清理后会移除本机已下载的音频文件；图片、播放与其他缓存清理后不影响已下载歌曲。")
                    .font(.system(size: 11))
                    .foregroundStyle(textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .padding(.bottom, 80)
        }
        .background(pageBg.ignoresSafeArea())
        .navigationTitle("缓存管理")
        .navigationBarTitleDisplayMode(.large)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.bottom, 90)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toast)
        .onAppear { manager.refresh() }
        .alert(item: $confirm) { category in
            Alert(
                title: Text("清理\(category.title)"),
                message: confirmMessage(for: category),
                primaryButton: .destructive(Text("清理")) {
                    let freed = manager.clear(category)
                    showToast("已清理 \(CacheManager.formattedByteCount(freed))")
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .alert("清理全部可清缓存", isPresented: $confirmClearAll) {
            Button("清理", role: .destructive) {
                var freed: Int64 = 0
                for c in [CacheManager.Category.images, .playback, .other] {
                    freed += manager.clear(c)
                }
                showToast("已清理 \(CacheManager.formattedByteCount(freed))")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理图片、播放与其他缓存共 \(CacheManager.formattedByteCount(clearableTotal))，不影响已下载歌曲。")
        }
    }

    // MARK: - 总览卡

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("可清理缓存")
                    .font(.system(size: 13))
                    .foregroundStyle(textSecondary)
                Spacer()
                Button {
                    confirmClearAll = true
                } label: {
                    Text("全部清理")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .disabled(clearableTotal <= 0)
            }

            Text(CacheManager.formattedByteCount(clearableTotal))
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            // 分段占比条：图片 / 播放 / 其他
            GeometryReader { geo in
                let total = max(clearableTotal, 1)
                let w = geo.size.width
                HStack(spacing: 2) {
                    segment(width: w * Double(manager.size(of: .images)) / Double(total), color: color(for: .images))
                    segment(width: w * Double(manager.size(of: .playback)) / Double(total), color: color(for: .playback))
                    segment(width: w * Double(manager.size(of: .other)) / Double(total), color: color(for: .other))
                }
            }
            .frame(height: 8)

            HStack(spacing: 14) {
                legend(color(for: .images), "图片", manager.size(of: .images))
                legend(color(for: .playback), "播放", manager.size(of: .playback))
                legend(color(for: .other), "其他", manager.size(of: .other))
                Spacer()
            }
        }
        .padding(16)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func segment(width: CGFloat, color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: max(width, 2), height: 8)
            .clipShape(Capsule())
    }

    private func legend(_ color: Color, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(title) \(CacheManager.formattedByteCount(bytes))")
                .font(.system(size: 11))
                .foregroundStyle(textTertiary)
                .lineLimit(1)
        }
    }

    // MARK: - 分类卡

    private func categoryCard(_ category: CacheManager.Category) -> some View {
        let bytes = manager.size(of: category)
        return HStack(spacing: 14) {
            // 彩色图标圆底
            ZStack {
                Circle()
                    .fill(color(for: category).opacity(0.14))
                    .frame(width: 42, height: 42)
                Image(systemName: iconName(for: category))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(color(for: category))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(category.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(textPrimary)
                Text(category.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 8) {
                Text(CacheManager.formattedByteCount(bytes))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Button {
                    confirm = category
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.system(size: 10, weight: .semibold))
                        Text("清理")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        bytes > 0 ? color(for: category) : color(for: category).opacity(0.35),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(bytes <= 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    // MARK: - 辅助

    private func color(for category: CacheManager.Category) -> Color {
        switch category {
        case .downloads: return accent
        case .images:    return Color(red: 0.95, green: 0.56, blue: 0.25)
        case .playback:  return Color(red: 0.20, green: 0.70, blue: 0.45)
        case .other:     return Color(red: 0.52, green: 0.48, blue: 0.86)
        }
    }

    private func iconName(for category: CacheManager.Category) -> String {
        switch category {
        case .downloads: return "arrow.down.circle.fill"
        case .images:    return "photo.fill"
        case .playback:  return "waveform"
        case .other:     return "ellipsis.circle.fill"
        }
    }

    private func confirmMessage(for category: CacheManager.Category) -> Text {
        switch category {
        case .downloads:
            return Text("将删除本机已下载的全部 \(CacheManager.formattedByteCount(manager.size(of: category))) 音频文件，此操作不可恢复。")
        default:
            return Text("将清理 \(category.title)（\(CacheManager.formattedByteCount(manager.size(of: category)))），不影响已下载歌曲。")
        }
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
}
