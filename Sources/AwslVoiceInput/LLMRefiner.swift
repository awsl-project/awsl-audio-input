import Foundation

struct LLMSettings: Equatable {
    var enabled: Bool
    var baseURL: String
    var apiKey: String
    var model: String

    static let `default` = LLMSettings(
        enabled: false,
        baseURL: "https://api.openai.com/v1",
        apiKey: "",
        model: "gpt-4o-mini"
    )

    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

@MainActor
final class LLMSettingsStore {
    private let defaults = UserDefaults.standard
    private let keyEnabled = "llm.enabled"
    private let keyBaseURL = "llm.baseURL"
    private let keyAPIKey = "llm.apiKey"
    private let keyModel = "llm.model"

    func load() -> LLMSettings {
        let stored = LLMSettings(
            enabled: defaults.bool(forKey: keyEnabled),
            baseURL: defaults.string(forKey: keyBaseURL) ?? LLMSettings.default.baseURL,
            apiKey: defaults.string(forKey: keyAPIKey) ?? "",
            model: defaults.string(forKey: keyModel) ?? LLMSettings.default.model
        )
        return stored
    }

    func save(_ settings: LLMSettings) {
        defaults.set(settings.enabled, forKey: keyEnabled)
        defaults.set(settings.baseURL, forKey: keyBaseURL)
        defaults.set(settings.apiKey, forKey: keyAPIKey)
        defaults.set(settings.model, forKey: keyModel)
    }
}

enum LLMError: LocalizedError {
    case invalidURL
    case missingConfiguration
    case http(Int, String)
    case empty

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "API Base URL 无效"
        case .missingConfiguration: return "LLM 未完成配置"
        case .http(let code, let body): return "HTTP \(code): \(body)"
        case .empty: return "LLM 返回为空"
        }
    }
}

final class LLMRefiner: Sendable {
    private let systemPrompt = """
    你是语音转写后处理助手。仅修复明显的语音识别错误：
    1. 中文同音字错误（例如"在哪→在哪儿"，根据上下文修正）。
    2. 把误识别成中文的英文技术词修回英文（如"配森"→"Python"，"杰森"→"JSON"，"瑞克特"→"React"）。
    3. 修复明显错别字，但不要改变语义、不要润色风格、不要增删内容。

    严格要求：
    - 输入若看起来正确，必须原样返回。
    - 不要解释、不要加引号、不要加任何前后缀。
    - 仅返回最终文本本身。
    """

    func refine(_ text: String, settings: LLMSettings) async throws -> String {
        guard settings.isConfigured else { throw LLMError.missingConfiguration }
        let endpoint = try buildEndpoint(base: settings.baseURL)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 12

        let body: [String: Any] = [
            "model": settings.model,
            "temperature": 0.0,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": text],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LLMError.empty }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.http(http.statusCode, snippet)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.empty
        }

        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? text : trimmed
    }

    private func buildEndpoint(base: String) throws -> URL {
        var trimmed = base.trimmingCharacters(in: .whitespaces)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed + "/chat/completions") else { throw LLMError.invalidURL }
        return url
    }
}
