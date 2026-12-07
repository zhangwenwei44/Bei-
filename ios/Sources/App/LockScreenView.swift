import SwiftUI

/// 项目已下架：锁屏不再提供设备码 / 授权码 / 激活入口，只展示停用提示与退出按钮。
/// 隐藏入口：长按「退出」按钮 10 秒弹出密码验证，密码正确即解锁并记忆，后续启动免输。
struct LockScreenView: View {
    @ObservedObject private var license = SessionVault.shared

    @State private var showPasswordSheet = false
    @State private var pwd = ""
    @State private var pwdError: String?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.16, green: 0.34, blue: 0.78),
                         Color(red: 0.07, green: 0.13, blue: 0.33),
                         Color(red: 0.04, green: 0.07, blue: 0.18)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 32)

                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.white.opacity(0.92))

                    VStack(spacing: 6) {
                        Text("AuroraMusic")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                        Text("本项目已下架，不再更新")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.7))
                    }

                    // 停用 / 免责提示卡片
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.85))
                        Text("请勿继续使用")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("如继续使用，一切后果由你自行承担！")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 24)
            }

            // 退出按钮放在滚动区之外，避免 ScrollView / Button 内部手势打断 10 秒长按。
            VStack {
                Spacer()
                Text("退出")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [Color(red: 0.29, green: 0.55, blue: 0.98),
                                                Color(red: 0.20, green: 0.42, blue: 0.92)],
                                       startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .gesture(
                        TapGesture()
                            .onEnded { exit(0) }
                            .simultaneously(with: LongPressGesture(minimumDuration: 10)
                                .onEnded { _ in showPasswordSheet = true })
                    )
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
        }
        .sheet(isPresented: $showPasswordSheet) {
            VStack(spacing: 16) {
                HStack {
                    Text("验证")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("取消") {
                        pwd = ""
                        pwdError = nil
                        showPasswordSheet = false
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }

                SecureField("请输入进入密码", text: $pwd)
                    .font(.system(size: 16, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .padding(14)
                    .background(.white.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if let err = pwdError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(red: 1.0, green: 0.55, blue: 0.5))
                }

                Button {
                    confirmAdmin()
                } label: {
                    Text("确认进入")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            LinearGradient(colors: [Color(red: 0.29, green: 0.55, blue: 0.98),
                                                    Color(red: 0.20, green: 0.42, blue: 0.92)],
                                           startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .background(Color(red: 0.07, green: 0.13, blue: 0.33).ignoresSafeArea())
        }
    }

    private func confirmAdmin() {
        guard license.unlockWithAdminPassword(pwd) else {
            pwdError = "密码不正确"
            Haptics.light()
            return
        }
        pwdError = nil
        pwd = ""
        showPasswordSheet = false
    }
}
