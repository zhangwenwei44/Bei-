import Foundation

/// 🔴 反逆向：授权密钥（一机一码）。名称刻意中性，二进制里不含 license/secret 关键字。
/// 授权码 = SHA256("密钥|设备ID") 的前 16 位十六进制，App 本地重算校验，永久有效。
///
/// 真实密钥只存在于 GitHub Actions Secret `LICENSE_SECRET`，CI 构建时整体覆盖本文件
/// （见 .github/workflows/build-ios.yml 的 Inject license secret 步骤），并切成 ≤8 位
/// 片段存储，避免整串密钥连续出现在二进制 __cstring 里。源码（含 fork / git 历史）
/// 里只有占位值，签不出能激活正式包的码。
enum KeyMaterial {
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
