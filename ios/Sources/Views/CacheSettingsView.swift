import SwiftUI

/// 🔴 v3.0.14：缓存管理页 —— 分类查看下载歌曲 / 图片缓存 / 播放缓存 / 其他缓存的占用，
/// 每项可单独清理。统计与清理都走 CacheManager，后台 IO，完成后回主线程刷新。
struct CacheSettingsView: View {
    @ObservedObject private var manager = CacheManager.shared
    @State private var confirm: CacheManager.Category?
    @State private var lastCleared: String?

    private let textPrimary = AppStyle.primaryText
    private let textSecondary = AppStyle.secondaryText
    private let textTertiary = AppStyle.tertiaryText
    private let cardBg = AppStyle.surface

    var body: some View {
        List {
            Section {
                ForEach(CacheManager.Category.allCases) { category in
                    row(for: category)
                }
            } footer: {
                Text("「下载歌曲」清理后会移除本机已下载的音频文件；图片、播放与其他缓存清理后不影响已下载歌曲。")
                    .font(.system(size: 11))
                    .foregroundStyle(textTertiary)
            }
        }
        .navigationTitle("缓存管理")
        .onAppear { manager.refresh() }
        .alert(item: $confirm) { category in
            Alert(
                title: Text("清理\(category.title)"),
                message: confirmMessage(for: category),
                primaryButton: .destructive(Text("清理")) {
                    let freed = manager.clear(category)
                    lastCleared = "已清理 \(CacheManager.formattedByteCount(freed))"
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .safeAreaInset(edge: .bottom) {
            if let lastCleared {
                Text(lastCleared)
                    .font(.system(size: 12))
                    .foregroundStyle(textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder
    private func row(for category: CacheManager.Category) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(for: category))
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(textSecondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(textPrimary)
                Text(category.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(textTertiary)
            }

            Spacer()

            Text(CacheManager.formattedByteCount(manager.size(of: category)))
                .font(.system(size: 13))
                .foregroundStyle(textTertiary)

            Button {
                confirm = category
            } label: {
                Text("清理")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    private func iconName(for category: CacheManager.Category) -> String {
        switch category {
        case .downloads: return "arrow.down.circle"
        case .images:    return "photo"
        case .playback:  return "speaker.wave.2"
        case .other:     return "ellipsis.circle"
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
}
