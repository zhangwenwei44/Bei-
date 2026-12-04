import SwiftUI
import UniformTypeIdentifiers

/// 我的：音源、播放偏好、版本与授权。
struct ProfileView: View {
    @EnvironmentObject private var store: PlayerStore
    @EnvironmentObject private var auth: AuthService
    @ObservedObject private var sourceStore = SourceStore.shared
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var kugouAuth = KugouAuth.shared
    // 🔴 v2.9.8：Aurora 云账号（Supabase 邮件注册/登录 + 收藏歌单同步）
    @ObservedObject private var cloud = CloudAccount.shared
    // 🔴 v2.9.0：一机一码授权状态
    @ObservedObject private var license = SessionVault.shared
    /// 订阅迷你播放条可见性，只为在播放时给设置列表底部留出安全间距（见下方 List 的 bottom padding）。
    @ObservedObject private var mini = PlayerStore.shared.mini
    @StateObject private var updater = AppUpdater.shared
    /// 🔴 v3.0.15：设置页「缓存管理」行要显示占用摘要，订阅缓存统计变化。
    @ObservedObject private var cacheManager = CacheManager.shared
    /// 自动预缓存下一首 —— 用户手动开关，优先级高于网络判断（默认开启）。
    @AppStorage("aurora.autoPrecache") private var autoPrecacheEnabled: Bool = true
    /// 🔴 v3.1.20：与其他 App 音频同时播放（默认关闭）+ 本 App 单独音量。
    @AppStorage("aurora.mixWithOthers") private var mixWithOthers: Bool = false
    @AppStorage("aurora.playerVolume") private var playerVolume: Double = 1.0
    /// 🔴 v3.1.20：断开酷狗账号要二次确认 —— 之前「断开」是个裸文字按钮，
    ///    手指扫过卡片右侧就掉登录态，用户体感「点一下就退出了」。
    @State private var showKugouLogoutConfirm = false
    /// 🔴 v2.6.2：歌词页歌手写真背景开关（歌词页背景默认用当前歌手的写真）
    @AppStorage("aurora.lyricsArtistPhoto") private var lyricsArtistPhoto: Bool = true
    /// 🔴 2026-11-20：下载歌曲（我的音乐）是否按字母（拼音首字母）排序；
    /// 默认关闭=按下载顺序平铺，用户手动切换后才记住自己的选择。
    @AppStorage("aurora.downloadAlphabeticalSort") private var downloadAlphabeticalSort: Bool = false
    // 🔴 v2.5.39：播放器主题精简为唯一的「经典封面」，主题选择器已移除（保留旧键不影响）。
    private var autoPrecacheBinding: Binding<Bool> {
        Binding(get: { autoPrecacheEnabled },
                set: { autoPrecacheEnabled = $0 })
    }
    /// 「检查更新」和「关于」点了完全没反应，只有排在最后的更新日志能弹出来。
    private enum Sheet: String, Identifiable {
        case about, update, changelog, kugouLogin, licenseMaker, banner
        var id: String { rawValue }
    }

    @State private var sheet: Sheet?
    /// 🔴 2026-11-08：运行日志改成隐藏入口（长按「版本」标题 1.5 秒进入），
    /// 列表里不再显示这一行；用隐藏 NavigationLink 保持原来的 push 行为。
    @State private var diagnosticsActive = false
    // MARK: 🔴 2026-11-10 本地歌曲导入（入口从「我的音乐 → 下载歌曲」搬到设置页）
    @State private var importNotice: String?

    /// `.audio` 覆盖系统已注册的格式，再按扩展名补上 flac / ape 等系统不一定认的类型。
    private static let importContentTypes: [UTType] = {
        var types: [UTType] = [.audio]
        for ext in ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "caf", "ogg", "opus", "ape", "wma"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }()
    // 🔴 v2.9.8：云账号输入框
    @State private var cloudEmail = ""
    @State private var cloudPassword = ""
    @State private var cloudError: String? = nil
    // 🔴 v2.9.8：未登录时云账号默认折叠（只留一行入口，点开才显示登录框）
    @State private var cloudExpanded = false
    @State private var cloudSignedInExpanded = false  // 🔴 登录后云账号区默认折叠，点开才展开

    var body: some View {
        List {
            // MARK: 酷狗音乐（扫码登录）—— 顶部大卡片
            Section {
                if kugouAuth.isLoggedIn {
                    HStack(spacing: 12) {
                        CoverImage(url: kugouAuth.avatarURL,
                                   fallbackKeys: ["kg-user:\(kugouAuth.userId)"],
                                   seed: kugouAuth.nickname,
                                   size: 48, corner: 10)  // 🔴 v2.8.4 头像改方形
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kugouAuth.nickname.isEmpty ? "酷狗用户 \(kugouAuth.userId)" : kugouAuth.nickname)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(AppStyle.primaryText)
                            HStack(spacing: 6) {
                                Text("已连接酷狗")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppStyle.tertiaryText)
                                if kugouAuth.isVip {
                                    Text("VIP")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(.yellow, in: Capsule())
                                }
                            }
                        }
                        Spacer()
                        // 🔴 v3.1.20：断开入口改成浅底胶囊按钮 + 二次确认；
                        //    卡片本身不再承担任何点击（不会扫一下就退账号）。
                        Button {
                            showKugouLogoutConfirm = true
                        } label: {
                            Text("断开")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(AppStyle.tertiaryText)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(AppStyle.surface, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("断开酷狗账号")
                    }
                } else {
                    Button {
                        NotificationCenter.default.post(name: .auroraShowKugouLogin, object: nil)
                    } label: {
                        HStack {
                            // 酷狗品牌登录图标（绿实心圆 + 白色斜话筒）
                            KugouLogoIcon(size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("酷狗音乐")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(AppStyle.primaryText)
                                Text("扫码登录，同步云端歌单")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppStyle.tertiaryText)
                            }
                            Spacer()
                            LucideIcon(icon: .qrCode, size: 20, color: AppStyle.tertiaryText)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                headerText("酷狗音乐")
            } footer: {
                Text("登录后可同步酷狗云端歌单，把 Aurora 里的歌曲保存到酷狗账号。")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }

            // MARK: Aurora 云账号（Supabase）—— 邮箱登录 + 收藏歌单同步
            Section {
                if cloud.isSignedIn {
                    // 🔴 用户要求：登录后云账号区改为可折叠（DisclosureGroup）。
                    DisclosureGroup(isExpanded: $cloudSignedInExpanded) {
                        VStack(alignment: .leading, spacing: 10) {
                            if let email = cloud.userEmail {
                                Text(email)
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppStyle.secondaryText)
                            }
                            // 🔴 2026-11-13：解锁码生成器的可见入口全部移除，
                            //    只保留「版本」连点 7 次的隐藏入口（实验室里也不再放）。
                            Button {
                                sheet = .banner
                            } label: {
                                Text("实验室")
                                    .font(.system(size: 14, weight: .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(AppStyle.primaryText)
                            }
                            .buttonStyle(.plain)
                            Button {
                                Task {
                                    do { try await cloud.signOut() }
                                    catch { cloudError = CloudAccount.localizedCloudError(error) }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "rectangle.portrait.and.arrow.right")
                                        .font(.system(size: 14, weight: .medium))
                                    Text("退出登录")
                                        .font(.system(size: 14, weight: .medium))
                                }
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            LucideIcon(icon: .cloud, size: 18, color: AppStyle.primaryText)
                            Text("Aurora 云账号")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(AppStyle.primaryText)
                            Spacer()
                            if cloud.isBusy {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        // 🔴 v2.9.8：未登录时默认折叠 —— 只留一行入口，
                        // 点一下才展开邮箱/密码输入框，设置页不再被登录框占满。
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                cloudExpanded.toggle()
                            }
                            cloudError = nil
                        } label: {
                            HStack(spacing: 10) {
                                LucideIcon(icon: .cloud, size: 18, color: AppStyle.accent)
                                Text("登录云账号")
                                    .font(.system(size: 15))
                                    .foregroundStyle(AppStyle.primaryText)
                                Spacer()
                                if cloud.isBusy {
                                    ProgressView().controlSize(.small)
                                }
                                Text("未登录")
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppStyle.tertiaryText)
                                LucideIcon(icon: .chevronRight, size: 12, color: AppStyle.tertiaryText)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(AppStyle.tertiaryText)
                                    .rotationEffect(.degrees(cloudExpanded ? 90 : 0))
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if cloudExpanded {
                            TextField("邮箱", text: $cloudEmail)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.emailAddress)
                                .textContentType(.emailAddress)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                            SecureField("密码", text: $cloudPassword)
                                .textContentType(.password)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(AppStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                            if let err = cloudError {
                                Text(err)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.red)
                            }
                            HStack(spacing: 12) {
                                Button {
                                    cloudError = nil
                                    Task {
                                        do {
                                            try await cloud.signIn(email: cloudEmail, password: cloudPassword)
                                        } catch { cloudError = CloudAccount.localizedCloudError(error) }
                                    }
                                } label: {
                                    Text("登录")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(AppStyle.accent, in: RoundedRectangle(cornerRadius: 8))
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } header: {
                headerText("Aurora 云账号")
            }             footer: {
                Text("登录 Aurora 云账号后，收藏和自建歌单会保存到云端、跨设备恢复。与酷狗账号相互独立。")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }

            Section {
                NavigationLink {
                    SourceSettingsView()
                } label: {
                    HStack {
                        Label {
                            Text("第三方音源")
                        } icon: {
                            LucideIcon(icon: .radioTower, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        Text(sourceSummary)
                            .font(.system(size: 13))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                }
            } header: {
                headerText("音源")
            } footer: {
                Text("官方接口优先；解析不到时按顺序逐个尝试已启用的音源，第一个返回可用地址的胜出。音源只保存在本机。")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }

            Section {
                Picker(selection: Binding(
                    get: { ThemeSettings.mode },
                    set: { ThemeSettings.mode = $0 }
                )) {
                    ForEach(ThemeMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    Label {
                        Text("外观")
                    } icon: {
                        LucideIcon(icon: .sunMoon, size: 18, color: AppStyle.secondaryText)
                    }
                }
            } header: {
                headerText("外观")
            } footer: {
                Text("浅色为蓝白配色，深色适合夜间使用。")
                    .font(.system(size: 11))
                    .foregroundStyle(AppStyle.tertiaryText)
            }

            // MARK: 🔴 2026-11-10 本地歌曲导入（原「我的音乐 → 下载歌曲」页的入口搬到这里）
            Section {
                Button {
                    // 🔴 2026-11-17：SwiftUI .fileImporter 在这台真机上「选中文件 → 打开」
                    //    不回调（和之前音源导入踩过的坑完全一样）。统一走 FilePicker.pick，
                    //    UIKit 文档选择器直接 present 在窗口根控制器上。
                    FilePicker.pick(types: Self.importContentTypes, multiple: true) { urls in
                        let songs = urls.compactMap { DownloadManager.shared.importFile($0) }
                        importNotice = songs.isEmpty
                            ? "没有导入可播放的音频文件"
                            : "已导入 \(songs.count) 首歌曲，可在「我的音乐 → 下载歌曲」查看"
                    }
                } label: {
                    HStack {
                        Label {
                            Text("导入本地歌曲")
                        } icon: {
                            LucideIcon(icon: .filePlus, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        LucideIcon(icon: .chevronRight, size: 12, color: AppStyle.tertiaryText)
                    }
                    .foregroundStyle(AppStyle.primaryText)
                }
            } header: {
                headerText("本地歌曲")
            }

            Section {
                // 🔴 v2.7.4：改成一整页（酷狗风格的音质页），
                // 原来的系统 Picker 只有一行、看不到各档位差别。
                NavigationLink {
                    QualitySettingsView()
                } label: {
                    HStack {
                        Label {
                            Text("播放音质")
                        } icon: {
                            LucideIcon(icon: .audioWaveform, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        Text(sourceStore.quality.title)
                            .foregroundStyle(AppStyle.tertiaryText)
                        // 🔴 v3.0.15：去掉手动画的 chevron —— List 里的 NavigationLink 自带系统箭头，
                        //    两个叠在一起就是截图里的「> >」双箭头。
                    }
                }

                // 🔴 v3.0.17：蜂窝省流直接做成开关 —— 开启后 4G/5G 自动降为高品音质，
                //    不再跳二级页。绑定 sourceStore.cellularFallback。
                Toggle(isOn: $sourceStore.cellularFallback) {
                    Label {
                        Text("蜂窝省流")
                    } icon: {
                        Image(systemName: "wifi")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AppStyle.secondaryText)
                    }
                }
                .tint(AppStyle.accent)

                HStack {
                    Label {
                        Text("睡眠定时")
                    } icon: {
                        LucideIcon(icon: .alarmClock, size: 18, color: AppStyle.secondaryText)
                    }
                    Spacer()
                    Menu {
                        Button("关闭") { store.setSleepTimer(minutes: 0) }
                        ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                            Button("\(minutes) 分钟") { store.setSleepTimer(minutes: minutes) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(sleepText)
                                .foregroundStyle(AppStyle.tertiaryText)
                            LucideIcon(icon: .chevronsUpDown, size: 10, color: AppStyle.tertiaryText)
                                .font(.system(size: 10))
                                .foregroundStyle(AppStyle.tertiaryText)
                        }
                    }
                }

                HStack {
                    Label {
                        Text("高刷新率")
                    } icon: {
                        LucideIcon(icon: .gauge, size: 18, color: AppStyle.secondaryText)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { HighRefreshController.shared.isEnabled },
                        set: { HighRefreshController.shared.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .tint(AppStyle.accent)
                }

                // 自动预缓存开关（优先级高于 WiFi/蜂窝网络判断）
                Toggle(isOn: autoPrecacheBinding) {
                    Label {
                        Text("自动预缓存下一首")
                    } icon: {
                        LucideIcon(icon: .refreshCw, size: 18, color: AppStyle.secondaryText)
                    }
                    .tint(AppStyle.accent)
                }
                // 🔴 v2.6.2：歌词页歌手写真背景
                Toggle(isOn: $lyricsArtistPhoto) {
                    Label {
                        Text("歌词页歌手写真背景")
                    } icon: {
                        LucideIcon(icon: .squareUser, size: 18, color: AppStyle.secondaryText)
                    }
                    .tint(AppStyle.accent)
                }
                // 🔴 2026-11-08：图标换成用户给的「↑ A/Z」；同一个开关在
                //    「我的音乐 → 下载歌曲」板块顶部也能直接设置。
                Toggle(isOn: $downloadAlphabeticalSort) {
                    Label {
                        Text("下载歌曲按字母排序")
                    } icon: {
                        LucideIcon(icon: .arrowUpAZ, size: 18, color: AppStyle.secondaryText)
                    }
                    .tint(AppStyle.accent)
                }

                // 🔴 v3.1.20：与其他 App 音频同时播放（默认关闭），开启后可单独调本 App 音量。
                Toggle(isOn: Binding(
                    get: { mixWithOthers },
                    set: { on in
                        mixWithOthers = on
                        store.applyAudioOutputSettings()
                    }
                )) {
                    Label {
                        Text("与其他音频同时播放")
                    } icon: {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(AppStyle.secondaryText)
                    }
                }
                .tint(AppStyle.accent)

                if mixWithOthers {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label {
                                Text("本 App 音量")
                            } icon: {
                                Image(systemName: "speaker.wave.1")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(AppStyle.secondaryText)
                            }
                            Spacer()
                            Text("\(Int(playerVolume * 100))%")
                                .font(.system(size: 13))
                                .foregroundStyle(AppStyle.tertiaryText)
                        }
                        Slider(value: Binding(
                            get: { playerVolume },
                            set: { v in
                                playerVolume = v
                                store.setOutputVolume(v)
                            }
                        ), in: 0...1)
                        .tint(AppStyle.accent)
                    }
                }

                // 🔴 v3.0.14：缓存管理 —— 分类查看下载/图片/播放/其他缓存大小并逐项清理。
                NavigationLink {
                    CacheSettingsView()
                } label: {
                    HStack {
                        Label {
                            Text("缓存管理")
                        } icon: {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(AppStyle.secondaryText)
                        }
                        Spacer()
                        Text(cacheSummaryText)
                            .font(.system(size: 13))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                }
            } header: {
                headerText("播放")
            }

            // 🔴 v3.0.35：主页小入口卡片移除后，「下载 / 实验室」入口收进设置页。
            Section {
                NavigationLink {
                    DownloadCenterView()
                } label: {
                    Label {
                        Text("下载中心")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AppStyle.secondaryText)
                    }
                }
                NavigationLink {
                    LabView()
                } label: {
                    Label {
                        Text("实验室")
                    } icon: {
                        // 🔴 v3.0.58：位图 LabIcon 换成仓库内 Lucide 矢量「锥形烧瓶」。
                        LucideIcon(icon: .flaskConical, size: 18, color: AppStyle.secondaryText)
                    }
                }
            } header: {
                headerText("工具")
            }

            Section {
                Button {
                    sheet = .update
                } label: {
                    HStack {
                        Label {
                            Text("检查更新")
                        } icon: {
                            LucideIcon(icon: .download, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        if updater.phase.isBusy {
                            ProgressView()
                        } else {
                            Text(updateBadge)
                                .font(.system(size: 13))
                                .foregroundStyle(AppStyle.tertiaryText)
                        }
                    }
                }
                .disabled(updater.phase.isBusy)
                Button {
                    sheet = .changelog
                } label: {
                    HStack {
                        Label {
                            Text("更新日志")
                        } icon: {
                            LucideIcon(icon: .fileClock, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        LucideIcon(icon: .chevronRight, size: 12, color: AppStyle.tertiaryText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                }
            } header: {
                // 🔴 2026-11-08：隐藏入口全部收在「版本」标题上 ——
                //    连点 7 次 → 授权码生成器；长按 1.5 秒 → 运行日志（列表里已不再显示）。
                headerText("版本")
                    .onTapGesture(count: 7) { sheet = .licenseMaker }
                    .onLongPressGesture(minimumDuration: 1.5) { diagnosticsActive = true }
            }

            Section {
                // 🔴 v2.9.0：授权状态 —— 点一下复制设备码（换授权码时要用）
                Button {
                    UIPasteboard.general.string = license.machineID
                    Haptics.light()
                } label: {
                    HStack {
                        Label {
                            Text("授权状态")
                        } icon: {
                            LucideIcon(icon: .shield, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        Text(license.unsealed ? "已激活" : "未激活")
                            .font(.system(size: 12))
                            .foregroundStyle(license.unsealed ? AppStyle.accent : Color.red)
                        LucideIcon(icon: .copy, size: 12, color: AppStyle.tertiaryText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                    .foregroundStyle(AppStyle.primaryText)
                }

                Button {
                    sheet = .about
                } label: {
                    HStack {
                        Label {
                            Text("关于 Aurora Music")
                        } icon: {
                            LucideIcon(icon: .info, size: 18, color: AppStyle.secondaryText)
                        }
                        Spacer()
                        LucideIcon(icon: .chevronRight, size: 12, color: AppStyle.tertiaryText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppStyle.tertiaryText)
                    }
                    .foregroundStyle(AppStyle.primaryText)
                }

                // 🔴 2026-11-22：设置页 QQ 交流群入口按用户要求移除（仅锁屏页保留获取授权码入口）

            }
        }
        .listStyle(.insetGrouped)
        // 🔴 2026-11-20：用户手动改过排序开关后，后续启动不再帮他回落到默认关闭。
        .onChange(of: downloadAlphabeticalSort) { _ in
            UserDefaults.standard.set(true, forKey: "aurora.downloadSortUserSet")
        }
        .compatScrollContentBackground(.hidden)
        // 🔴 v2.9.6(修正)：顶部淡蓝渐变钉在列表顶部，上滑不消失（与主页一致）。
        .kugouPinnedTopFade(height: 280)
        // 🔴 播放时迷你播放条占据底部安全区，给列表末尾（"关于 Aurora Music" 等）留出安全间距，
        // 避免被播放条挡住。未播放时 mini 不显示，padding 为 0，不留多余空白。
        .padding(.bottom, mini.isVisible ? 60 : 0)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        // 🔴 v2.9.6：大标题导航栏刷成淡蓝，和列表顶部的渐变带连成一片
        // （不刷的话大标题区是白的，下面列表顶部却是淡蓝，中间会有一条硬边）。
        .kugouNavigationBarTint()
        // 🔴 底部留白已由 RootView 的 .safeAreaInset(edge:.bottom) 统一处理
        // （播放条现在是 TabView 的 inset 内容，不是浮层盖在列表上）。
        // 这里再手动 inset 会造成双重留白。
        .sheet(item: $sheet) { item in
            switch item {
            case .about: AboutView()
            case .update: UpdateView()
            case .changelog: ChangelogView()
            case .kugouLogin: KugouLoginSheet()
            case .licenseMaker: LicenseGeneratorView(requireCloudLogin: false)  // 仅「版本」连点 7 次隐藏入口
            case .banner: LabView()                // 🔴 实验室：横幅 + 我的音乐卡片背景（已开放）
            }
        }
        // 🔴 2026-11-08：运行日志的隐藏 NavigationLink（列表里不显示任何一行），
        //    由「版本」标题长按触发；沿用 DiscoverView 已验证的
        //    .background(NavigationLink(isActive:)) 模式，保持 push 进二级页的行为。
        .background(
            NavigationLink(isActive: $diagnosticsActive) {
                DiagnosticsView()
            } label: { EmptyView() }
        )
        // 导入结果用 alert 反馈（与页面里其它 sheet 不同通道，不会互相吞掉）
        .alert("导入本地歌曲", isPresented: Binding(
            get: { importNotice != nil },
            set: { presented in if !presented { importNotice = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importNotice ?? "")
        }
        // 🔴 v3.1.20：断开酷狗账号二次确认。
        .alert("断开酷狗账号？", isPresented: $showKugouLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("断开", role: .destructive) { kugouAuth.logout() }
        } message: {
            Text("断开后需要重新扫码登录才能同步云端歌单，本地已下载和收藏的歌曲不受影响。")
        }
        .task {
            cacheManager.refresh()
            if case .idle = updater.phase {
                await updater.check()
            }
        }
    }

    private var updateBadge: String {
        switch updater.phase {
        case .upToDate:
            return "已是最新 \(AppUpdater.shared.versionText)"
        case .available(let release):
            return release.tag_name
        case .failed:
            return "检查失败"
        default:
            return AppUpdater.shared.versionText
        }
    }

    private var sourceSummary: String {
        let total = sourceStore.sources.count
        let enabled = sourceStore.enabledSources.count
        if total == 0 { return "未配置" }
        return "\(enabled)/\(total) 启用"
    }

    private var sleepText: String {
        guard let remaining = store.sleepTimerRemaining, remaining > 0 else { return "关闭" }
        return "\(Int(ceil(remaining / 60))) 分钟后"
    }

    /// 🔴 v3.0.15：缓存管理行右侧的占用摘要（不含已下载歌曲，只算可清理的三类）。
    private var cacheSummaryText: String {
        let m = CacheManager.shared
        let clearable = m.size(of: .images) + m.size(of: .playback) + m.size(of: .other)
        return CacheManager.formattedByteCount(clearable)
    }

    private func headerText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AppStyle.tertiaryText)
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Aurora Music")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(AppStyle.primaryText)
                    Text("一个用于学习的第三方音乐播放器。界面与播放交互参考酷狗音乐，仅供个人学习与技术研究使用。")
                        .font(.system(size: 14))
                        .foregroundStyle(AppStyle.secondaryText)

                    // 🔴 v2.9.4：原「第三方音源怎么用」「第三方音源署名」整块移除，
                    // 换成免责声明 —— 关于页只交代产品定位与使用责任，不再涉及音源来源细节。
                    VStack(alignment: .leading, spacing: 10) {
                        Text("免责声明")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(AppStyle.primaryText)
                        ForEach(disclaimerItems.indices, id: \.self) { index in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(AppStyle.tertiaryText.opacity(0.5))
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 6)
                                Text(disclaimerItems[index])
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppStyle.secondaryText)
                            }
                        }
                    }

                    Text("继续使用即表示你已阅读并同意上述条款。本项目仅供个人学习与研究使用，请遵守各平台服务条款，不要用于商业分发。")
                        .font(.system(size: 12))
                        .foregroundStyle(AppStyle.tertiaryText)
                }
                .padding(20)
            }
            .background(AppStyle.background)
            .navigationTitle("关于")
            .navigationBarTitleDisplayMode(.inline)
            // 🔴 v2.9.6(修正)：二级页/弹窗的导航栏统一改成白色（主页那四个保持淡蓝渐变）
            .kugouNavigationBarBackground()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private let disclaimerItems = [
        "本应用仅用于个人学习与技术交流，不提供任何音乐资源的存储、上传或分发服务。",
        "歌曲播放地址由用户自行配置，本应用不保证其可用性、合法性与稳定性。",
        "所有音乐内容的版权归各自权利人所有，如有侵权请联系相关权利人，本应用不承担责任。",
        "本应用与酷狗音乐官方无关，界面与交互仅为学习参考，不用于任何商业用途。",
        "用户应对自己的使用行为承担全部责任，请在遵守当地法律法规的前提下使用。",
    ]
}
