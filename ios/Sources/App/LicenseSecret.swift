import Foundation

/// 🔴 v2.9.0：授权密钥（一机一码）。
///
/// 授权码 = SHA256("密钥|设备ID") 的十六进制前 16 位，App 本地重算校验，
/// 不联网、无服务器、永久有效。
///
/// 🔴 2026-11-26 安全加固：源码里放的是**废弃占位密钥**，真实密钥只存在于
/// GitHub Actions Secret `LICENSE_SECRET`，CI 构建时整体覆盖本文件
/// （见 .github/workflows/build-ios.yml 的 Inject license secret 步骤）。
///
/// 之前仓库是公开的、还有公开 fork，旧密钥早已泄露 —— 任何人拿旧源码 /
/// 旧 IPA 都能照着算法自己签授权码。现在：
///  · 源码（含 fork、git 历史）里再也拿不到可用的真实密钥；
///  · 本地直接 build（无 Secret）用的是占位值，签不出能激活正式包的码；
///  · 只有走 CI、注入了 Secret 的产物才有真密钥。
/// 注意：切换密钥后旧授权码全部失效，需要用新包里的生成器重新发放。
enum LicenseSecret {
    // 占位值：不是真密钥，故意写成全 0，本地裸构建无法签出有效码。
    private static let parts = [
        "00000000",
        "00000000",
        "00000000",
        "00000000",
        "00000000",
        "00000000",
    ]

    static var value: String { parts.joined() }
}
