import Foundation

public enum EndpointValidator {
    /// Parses a trimmed endpoint string, requiring `https://` and a non-empty host.
    public static func validatedHTTPSURL(
        from baseURL: String,
        appendingSuffixIfNeeded suffix: String? = nil,
        stripSuffixesBeforeAppend: [String] = []
    ) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        for stripSuffix in stripSuffixesBeforeAppend {
            if trimmed.hasSuffix(stripSuffix) {
                trimmed = String(trimmed.dropLast(stripSuffix.count))
                break
            }
        }
        guard !trimmed.isEmpty else { return nil }

        let candidateString: String
        if let suffix = suffix, !trimmed.hasSuffix(suffix) {
            candidateString = trimmed + suffix
        } else {
            candidateString = trimmed
        }

        guard let url = URL(string: candidateString), isSecureHTTPURL(url) else {
            return nil
        }
        return url
    }

    /// Parses a trimmed WebSocket endpoint string, requiring `wss://` and a non-empty host.
    public static func validatedWSSURL(from endpoint: String) -> URL? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "wss",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func isSecureHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }
}

/// Blocks insecure protocol downgrades and cross-origin HTTP redirects so API credentials
/// (`Authorization`, `x-api-key`, `X-Api-*`) are never forwarded to another host.
public final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate {
    public static func shouldAllowRedirect(from originalURL: URL?, to redirectURL: URL?) -> Bool {
        guard let orig = originalURL,
              let next = redirectURL,
              let origScheme = orig.scheme?.lowercased(),
              let nextScheme = next.scheme?.lowercased(),
              let origHost = orig.host?.lowercased(),
              let nextHost = next.host?.lowercased(),
              !origHost.isEmpty,
              !nextHost.isEmpty else {
            return false
        }

        let allowedSchemes: Set<String> = ["https", "wss"]
        guard allowedSchemes.contains(nextScheme), origScheme == nextScheme else {
            return false
        }

        return origHost == nextHost && effectivePort(for: orig, scheme: origScheme) == effectivePort(for: next, scheme: nextScheme)
    }

    private static func effectivePort(for url: URL, scheme: String) -> Int {
        if let port = url.port {
            return port
        }
        switch scheme {
        case "https", "wss": return 443
        case "http", "ws": return 80
        default: return -1
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if Self.shouldAllowRedirect(from: task.originalRequest?.url, to: request.url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

public enum LogSanitizer {
    private static let patterns: [(regex: NSRegularExpression, template: String)] = {
        let specs: [(String, String)] = [
            (#"(?i)(bearer\s+)[A-Za-z0-9._\-~+/=]{8,}"#, "$1***"),
            (#"(?i)((?:api[_-]?key|access[_-]?token|token|secret|authorization|x-api-key|x-api-access-key)\s*[:=]\s*["']?)[A-Za-z0-9._\-~+/=]{8,}"#, "$1***"),
            (#"\b(?:sk|pk|rk|ak|gsk|xai|AIza)[A-Za-z0-9_\-]{12,}\b"#, "***")
        ]
        return specs.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, template)
        }
    }()

    public static func redactSecrets(in text: String) -> String {
        var result = text
        for entry in patterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = entry.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: entry.template)
        }
        return result
    }

    /// Produces a safe, non-sensitive summary of an error for `NSLog` without raw HTTP/WS response bodies.
    public static func safeErrorSummary(_ error: Error) -> String {
        switch error {
        case let llmError as LLMError:
            switch llmError {
            case .missingCredentials:
                return "LLMError.missingCredentials"
            case .invalidBaseURL:
                return "LLMError.invalidBaseURL"
            case .httpError(let statusCode, _):
                return "LLMError.httpError(status=\(statusCode))"
            case .emptyResponse:
                return "LLMError.emptyResponse"
            case .networkError(let msg):
                return "LLMError.networkError(\(redactSecrets(in: msg)))"
            case .timeout:
                return "LLMError.timeout"
            }
        case let asrError as ASRError:
            switch asrError {
            case .missingCredentials:
                return "ASRError.missingCredentials"
            case .localModelNotInstalled:
                return "ASRError.localModelNotInstalled"
            case .localInferenceFailed(let msg):
                return "ASRError.localInferenceFailed(\(redactSecrets(in: msg)))"
            case .invalidEndpoint:
                return "ASRError.invalidEndpoint"
            case .serverError(let code, _):
                return "ASRError.serverError(code=\(code))"
            case .connectionFailed(let msg):
                return "ASRError.connectionFailed(\(redactSecrets(in: msg)))"
            case .timeout:
                return "ASRError.timeout"
            case .cancelled:
                return "ASRError.cancelled"
            }
        default:
            let nsErr = error as NSError
            return "\(type(of: error)) (\(nsErr.domain):\(nsErr.code))"
        }
    }
}
