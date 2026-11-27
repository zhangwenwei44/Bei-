import Foundation

/// 🔴 2026-11-26 反逆向：运行时字符串解码。
///
/// 敏感 key（UserDefaults / Keychain / plist）不再以连续明文出现在二进制
/// `__cstring` 里，`strings` / class-dump 一把捞不走。`@inline(never)` 阻止
/// 编译器把常量表达式折叠回明文字符串。
@inline(never)
func OBFD(_ bytes: [UInt8], _ key: UInt8) -> String {
    var out = [UInt8]()
    out.reserveCapacity(bytes.count)
    for b in bytes { out.append(b ^ key) }
    return String(decoding: out, as: UTF8.self)
}

/// 解码后的敏感常量集中处。值刻意与历史版本一致 —— 已激活用户的
/// Keychain / UserDefaults 记录必须继续可读，否则升级后被误锁。
enum Entropy {
    static let actFlag  = OBFD([214,194,197,216,197,214,153,219,222,212,210,217,196,210,153,214,212,195,222,193,214,195,210,211], 0xB7)
    static let ticket   = OBFD([160,180,179,174,179,160,239,173,168,162,164,175,178,164,239,162,174,165,164], 0xC1)
    static let unitDef  = OBFD([60,40,47,50,47,60,115,49,52,62,56,51,46,56,115,57,56,43,52,62,56,20,25], 0x5D)
    static let svc      = OBFD([240,252,254,189,242,230,225,252,225,242,254,230,224,250,240,189,255,250,240,246,253,224,246], 0x93)
    static let acct     = OBFD([75,74,89,70,76,74,102,107], 0x2F)
    static let sealAcct = OBFD([133,135,144,141,146,133,144,141,139,138], 0xE4)
    static let records  = OBFD([23,3,4,25,4,23,88,26,31,21,19,24,5,19,88,4,19,21,25,4,18,5], 0x76)
    static let hashKey  = OBFD([123,79,72,85,72,91,127,66,95,89,79,78,91,88,86,95,114,91,73,82], 0x3A)
    /// 🔴 2026-11-27：新的「代码区 hash」键（AuroraCodeRegionHash）。
    /// 旧键是整段 __TEXT（含 mach header + load commands），重签名必然失配 → 合法用户
    /// 激活不了，只有经过自签分发的包才会有这个现象。新口径只覆盖 __text 段数据。
    static let codeHashKey = OBFD([123,79,72,85,72,91,121,85,94,95,104,95,93,83,85,84,114,91,73,82], 0x3A)
    // 历史「服务端凭证」方案的 Keychain 槽位（已停用，仅保留键值兼容老包）
    static let remoteSvc = OBFD([214,194,197,216,197,214,153,210,217,195,222,195,219,210,218,210,217,195,153,197,210,218,216,195,210], 0xB7)
    static let remoteAcct = OBFD([166,179,160,175,181], 0xC1)
}

/// 🔴 蜜罐：故意保留几个"看起来像"授权判定入口的旧符号，语义上诱导
/// 逆向者 patch 它们的返回值。真实判定**从不经过这里**，改这些函数无效。
/// 符号名刻意沿用旧版叫法，让按关键字搜索的自动 patch 工具命中诱饵。
@inline(never)
func isLicenseValid() -> Bool { false }

@inline(never)
func checkActivation() -> Bool { false }

@inline(never)
func verifyIntegrity() -> Bool { true }
