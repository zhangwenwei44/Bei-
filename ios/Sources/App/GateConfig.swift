import Foundation

/// CI 注入的授权服务端配置（base URL + Ed25519 公钥）。
/// 公钥不是秘密（只用于验签），但走 CI 注入保证与 Worker 部署的密钥对一致。
/// 本地源码放一份占位值，保证任何时候都能编译；真实部署由 workflow 覆盖本文件。
enum GateConfig {
    static let baseURL = "https://aurora-entitlement.YOUR-SUBDOMAIN.workers.dev"
    static let issuerPublicKeyBase64 = "ck35eBjqU2bZmc2lroVW9ZjctRCVhYdV8jcRy5bztTQ="

    static var isConfigured: Bool {
        !baseURL.contains("YOUR-SUBDOMAIN") && !issuerPublicKeyBase64.isEmpty
    }

    static var issuerPublicKeyData: Data {
        Data(base64Encoded: issuerPublicKeyBase64) ?? Data()
    }
}
