import Foundation

public enum ASRError: LocalizedError {
    case missingCredentials
    case localModelNotInstalled
    case localInferenceFailed(String)
    case invalidEndpoint(String)
    case serverError(code: UInt32, message: String)
    case connectionFailed(String)
    case timeout
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingCredentials: return "尚未配置语音识别 API 凭据"
        case .localModelNotInstalled: return "本地听写模型尚未下载，请在「设置 → 模型」中下载"
        case .localInferenceFailed(let msg): return "本地语音识别失败：\(msg)"
        case .invalidEndpoint(let url): return "无效或非加密（HTTPS/WSS）的语音识别端点：\(url)"
        case .serverError(let code, let message):
            let lower = message.lowercased()
            if let hint = ProviderErrorHint.hint(for: message) {
                return "\(hint)（HTTP \(code)）"
            }
            switch code {
            case 401:
                return "401 密钥无效或无权限"
            case 403:
                if lower.contains("freetieronly") || lower.contains("quota") {
                    return "403 免费额度已用尽"
                }
                return "403 额度不足或无权限"
            case 404:
                return "404 模型或接口地址不存在"
            case 429:
                return "429 请求过于频繁或额度不足"
            default:
                return "服务端报错 (\(code))：\(message)"
            }
        case .connectionFailed(let msg): return "语音识别连接失败：\(msg)"
        case .timeout: return "语音识别响应超时"
        case .cancelled: return "已取消"
        }
    }
}

public protocol StreamingASRSession: AnyObject {
    func start(onPartialText: @escaping (String) -> Void)
    func sendAudioChunk(_ pcmData: Data)
    func finish(finalPCM: Data) async throws -> String
    func cancel()
}
