import SwiftUI

// MARK: - 音效面板（🔴 v3.0.18 重做视觉：浅灰背景 + 圆角卡片 + 图标底板 + 柔和投影）

/// 全屏页面：自定义返回栏 + 渐变横幅 + 预设卡片列表（单选，点一下即时生效）
/// + 「自定义音效」均衡器入口 + 底部「当前音效」栏 + 总开关。
/// 预设：关闭 / 超重低音 / 清澈人声 / 环绕立体 / 现场 Live / 自定义音效。
struct SoundEffectPanel: View {
    @ObservedObject private var setting = SoundEffectSetting.shared
    @Environment(\.dismiss) private var dismiss
    /// 记忆上次开启的预设，关闭后再次开启回到这里
    @AppStorage("aurora.soundEffectLastOn") private var lastOnRaw: String = SoundEffectPreset.bass.rawValue
    /// 自定义均衡器弹层（单个 sheet，遵循 iOS 15 链式 sheet 只认最后一个的红线）
    @State private var showEqualizer = false

    private var lastOn: SoundEffectPreset {
        SoundEffectPreset(rawValue: lastOnRaw) ?? .bass
    }
    private var isOn: Bool { setting.current != .off }

    var body: some View {
        ZStack {
            AppStyle.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(spacing: 14) {
                        banner
                        LazyVStack(spacing: 12) {
                            ForEach(SoundEffectPreset.allCases) { preset in
                                row(preset)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                }
                bottomBar
            }
        }
        .preferredColorScheme(.light)
        // 🔴 自定义/预设只要处于开启态，都记为「上次开启」，关掉总开关后可原样恢复。
        .onChange(of: setting.current) { new in
            if new != .off { lastOnRaw = new.rawValue }
        }
        .sheet(isPresented: $showEqualizer) {
            SoundEffectEqualizerView()
        }
    }

    // MARK: - 顶栏（自定义返回 + 居中标题）

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
                    .frame(width: 44, height: 44)
            }
            Spacer(minLength: 0)
            Text("音效")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(AppStyle.primaryText)
            Spacer(minLength: 0)
            // 右侧占位，使标题真正居中
            Color.clear.frame(width: 44, height: 44)
        }
        .frame(height: 52)
        .background(AppStyle.background)
    }

    // MARK: - 渐变横幅卡片

    private var banner: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [AppStyle.accent.opacity(0.22), AppStyle.accent.opacity(0.06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            // 右侧装饰波形（淡色、不抢主内容）
            HStack {
                Spacer()
                SoundEffectWaveIcon()
                    .fill(AppStyle.accent.opacity(0.10))
                    .frame(width: 92, height: 52)
                    .padding(.trailing, 10)
            }

            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(AppStyle.accent.opacity(0.16))
                    SoundEffectWaveIcon()
                        .fill(AppStyle.accent)
                        .padding(11)
                }
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 6) {
                    Text("音效")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(AppStyle.primaryText)
                    Text("实时音频处理，仅对当前播放生效")
                        .font(.system(size: 12))
                        .foregroundStyle(AppStyle.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .padding(.horizontal, 16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    // MARK: - 预设卡片（单选；自定义项打开均衡器）

    private func row(_ preset: SoundEffectPreset) -> some View {
        let selected = setting.current == preset
        return Button {
            if preset == .custom {
                showEqualizer = true
            } else {
                select(preset)
            }
            Haptics.light()
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(selected ? AppStyle.accent.opacity(0.14) : AppStyle.surfaceHigh)
                    LucideIcon(icon: Self.icon(for: preset), size: 20,
                               color: selected ? AppStyle.accent : AppStyle.secondaryText)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(selected ? AppStyle.accent : AppStyle.primaryText)
                    Text(preset.caption)
                        .font(.system(size: 12))
                        .foregroundStyle(AppStyle.secondaryText)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(AppStyle.accent)
                } else if preset == .custom {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? AppStyle.accent.opacity(0.08) : AppStyle.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(selected ? AppStyle.accent.opacity(0.45) : AppStyle.stroke,
                            lineWidth: selected ? 1 : 0.5)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, x: 0, y: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 底部「当前音效」栏 + 总开关

    private var bottomBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("当前音效")
                    .font(.system(size: 12))
                    .foregroundStyle(AppStyle.secondaryText)
                Text(setting.current.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppStyle.primaryText)
            }
            Spacer(minLength: 0)
            Toggle(isOn: Binding(get: { isOn }, set: { on in
                setting.current = on ? lastOn : .off
            })) { }
                .toggleStyle(SwitchToggleStyle(tint: AppStyle.accent))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(AppStyle.surface)
        .overlay(
            Rectangle()
                .fill(AppStyle.stroke)
                .frame(height: 0.5),
            alignment: .top
        )
    }

    private func select(_ preset: SoundEffectPreset) {
        setting.current = preset
        if preset != .off { lastOnRaw = preset.rawValue }
    }

    /// 每个预设对应仓库内已有的 Lucide 矢量图标。
    private static func icon(for preset: SoundEffectPreset) -> Lucide {
        switch preset {
        case .off:      return .audioWaveform
        case .bass:     return .disc3
        case .vocal:    return .squareUser
        case .surround: return .chartPie
        case .live:     return .radioTower
        case .custom:   return .slidersHorizontal
        }
    }
}
