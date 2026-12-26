import Foundation
import CFNetwork

struct AIToolCall: Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
    var command: String {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return obj["command"] as? String ?? ""
    }
}

enum AIStreamEvent {
    case textDelta(String)
    case toolCalls([AIToolCall])
    case usage(TokenUsage)
    case finished
}

struct AIClientError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// OpenAI 兼容协议 + Anthropic Messages 协议的流式客户端。
struct AIClient {
    var provider: AIProviderConfig
    var apiKey: String
    var settings: AIChatSettings
    var socks5Password: String

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        if settings.socks5Enabled, !settings.socks5Host.isEmpty {
            var proxy: [String: Any] = [
                kCFProxyTypeKey as String: kCFProxyTypeSOCKS as String,
                kCFStreamPropertySOCKSProxyHost as String: settings.socks5Host,
                kCFStreamPropertySOCKSProxyPort as String: settings.socks5Port,
                kCFStreamPropertySOCKSVersion as String: kCFStreamSocketSOCKSVersion5 as String,
            ]
            if !settings.socks5Username.isEmpty {
                proxy[kCFStreamPropertySOCKSUser as String] = settings.socks5Username
                proxy[kCFStreamPropertySOCKSPassword as String] = socks5Password
            }
            config.connectionProxyDictionary = proxy
        }
        return URLSession(configuration: config)
    }

    private func makeRequest(url: URL, method: String = "POST") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let ua = settings.customUserAgent.trimmingCharacters(in: .whitespaces)
        req.setValue(ua.isEmpty ? "ArgoSSH/1.1.29 (iOS)" : ua, forHTTPHeaderField: "User-Agent")
        if provider.kind.isAnthropicProtocol {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    // MARK: - 模型列表同步 / 测试连接

    func fetchModels() async throws -> [String] {
        guard let url = provider.endpoint("models") else {
            throw AIClientError(message: "Base URL 不合法：\(provider.baseURL)")
        }
        let (data, response) = try await makeSession().data(for: makeRequest(url: url, method: "GET"))
        try checkHTTP(response, data: data)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else {
            throw AIClientError(message: "模型列表格式不对，确认 Base URL 是 OpenAI 兼容接口。")
        }
        return list.compactMap { $0["id"] as? String }.sorted()
    }

    func testConnection() async throws -> String {
        let models = try await fetchModels()
        return "连接成功，同步到 \(models.count) 个模型。"
    }

    private func checkHTTP(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(decoding: data.prefix(300), as: UTF8.self)
            throw AIClientError(message: "HTTP \(http.statusCode)：\(body)")
        }
    }

    // MARK: - 流式聊天

    /// history 为完整消息（含 tool 结果）；toolsEnabled 时带上服务器工具定义。
    func streamChat(system: String, history: [AIMessage], toolsEnabled: Bool)
        -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if provider.kind.isAnthropicProtocol {
                        try await streamAnthropic(system: system, history: history,
                                                  toolsEnabled: toolsEnabled, into: continuation)
                    } else {
                        try await streamOpenAI(system: system, history: history,
                                               toolsEnabled: toolsEnabled, into: continuation)
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static let toolDefinitionsOpenAI: [[String: Any]] = [
        ["type": "function", "function": [
            "name": "inspect_server",
            "description": "在目标服务器上执行只读巡检命令（df/free/ps/systemctl status/docker ps 等），不改变系统状态。",
            "parameters": ["type": "object",
                           "properties": ["command": ["type": "string", "description": "只读 shell 命令"]],
                           "required": ["command"]],
        ]],
        ["type": "function", "function": [
            "name": "execute_script",
            "description": "在目标服务器上执行 shell 命令。会改变系统状态的操作用这个；执行前可能需要用户确认，危险命令会被拦截。",
            "parameters": ["type": "object",
                           "properties": ["command": ["type": "string", "description": "要执行的 shell 命令"]],
                           "required": ["command"]],
        ]],
    ]

    private static let toolDefinitionsAnthropic: [[String: Any]] = [
        ["name": "inspect_server",
         "description": "在目标服务器上执行只读巡检命令，不改变系统状态。",
         "input_schema": ["type": "object",
                          "properties": ["command": ["type": "string"]],
                          "required": ["command"]]],
        ["name": "execute_script",
         "description": "在目标服务器上执行 shell 命令，执行前可能需要用户确认，危险命令会被拦截。",
         "input_schema": ["type": "object",
                          "properties": ["command": ["type": "string"]],
                          "required": ["command"]]],
    ]

    private func streamOpenAI(system: String, history: [AIMessage], toolsEnabled: Bool,
                              into continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        guard let url = provider.endpoint("chat/completions") else {
            throw AIClientError(message: "Base URL 不合法：\(provider.baseURL)")
        }
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for m in history {
            switch m.role {
            case .user: messages.append(["role": "user", "content": m.content])
            case .assistant: messages.append(["role": "assistant", "content": m.content])
            case .tool: messages.append(["role": "user", "content": "[工具 \(m.toolName ?? "") 结果]\n\(m.content)"])
            case .system: break
            }
        }
        var body: [String: Any] = [
            "model": provider.selectedModel,
            "messages": messages,
            "stream": true,
            "stream_options": ["include_usage": true],
            "temperature": settings.temperature,
            "max_tokens": settings.maxOutputTokens,
        ]
        if settings.reasoningEffort != .off {
            body["reasoning_effort"] = settings.reasoningEffort.rawValue
        }
        if toolsEnabled { body["tools"] = Self.toolDefinitionsOpenAI }

        var req = makeRequest(url: url)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await makeSession().bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 500 { break } }
            throw AIClientError(message: "HTTP \(http.statusCode)：\(String(decoding: data, as: UTF8.self))")
        }

        var toolAccum: [Int: AIToolCall] = [:]
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let usage = obj["usage"] as? [String: Any] {
                continuation.yield(.usage(parseOpenAIUsage(usage)))
            }
            guard let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }
            if let text = delta["content"] as? String, !text.isEmpty {
                continuation.yield(.textDelta(text))
            }
            if let calls = delta["tool_calls"] as? [[String: Any]] {
                for call in calls {
                    let index = call["index"] as? Int ?? 0
                    var acc = toolAccum[index] ?? AIToolCall(id: "", name: "", argumentsJSON: "")
                    if let id = call["id"] as? String, !id.isEmpty { acc.id = id }
                    if let fn = call["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty { acc.name = name }
                        if let args = fn["arguments"] as? String { acc.argumentsJSON += args }
                    }
                    toolAccum[index] = acc
                }
            }
        }
        let calls = toolAccum.sorted { $0.key < $1.key }.map(\.value).filter { !$0.name.isEmpty }
        if !calls.isEmpty { continuation.yield(.toolCalls(calls)) }
    }

    private func parseOpenAIUsage(_ usage: [String: Any]) -> TokenUsage {
        var u = TokenUsage()
        u.inputTokens = usage["prompt_tokens"] as? Int ?? 0
        u.outputTokens = usage["completion_tokens"] as? Int ?? 0
        if let details = usage["prompt_tokens_details"] as? [String: Any] {
            u.cachedInputTokens = details["cached_tokens"] as? Int ?? 0
        }
        if u.cachedInputTokens == 0 {
            u.cachedInputTokens = usage["prompt_cache_hit_tokens"] as? Int ?? 0
        }
        return u
    }

    private func streamAnthropic(system: String, history: [AIMessage], toolsEnabled: Bool,
                                 into continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        guard let url = provider.endpoint("messages") else {
            throw AIClientError(message: "Base URL 不合法：\(provider.baseURL)")
        }
        var messages: [[String: Any]] = []
        for m in history {
            switch m.role {
            case .user: messages.append(["role": "user", "content": m.content])
            case .assistant: messages.append(["role": "assistant", "content": m.content])
            case .tool: messages.append(["role": "user", "content": "[工具 \(m.toolName ?? "") 结果]\n\(m.content)"])
            case .system: break
            }
        }
        var body: [String: Any] = [
            "model": provider.selectedModel,
            "system": system,
            "messages": messages,
            "stream": true,
            "temperature": settings.temperature,
            "max_tokens": settings.maxOutputTokens,
        ]
        if toolsEnabled { body["tools"] = Self.toolDefinitionsAnthropic }

        var req = makeRequest(url: url)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await makeSession().bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 500 { break } }
            throw AIClientError(message: "HTTP \(http.statusCode)：\(String(decoding: data, as: UTF8.self))")
        }

        var usage = TokenUsage()
        var toolAccum: [Int: AIToolCall] = [:]
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            switch type {
            case "message_start":
                if let msg = obj["message"] as? [String: Any],
                   let u = msg["usage"] as? [String: Any] {
                    usage.inputTokens = u["input_tokens"] as? Int ?? 0
                    usage.cachedInputTokens = u["cache_read_input_tokens"] as? Int ?? 0
                }
            case "content_block_start":
                if let block = obj["content_block"] as? [String: Any],
                   block["type"] as? String == "tool_use" {
                    let index = obj["index"] as? Int ?? 0
                    toolAccum[index] = AIToolCall(id: block["id"] as? String ?? "",
                                                  name: block["name"] as? String ?? "",
                                                  argumentsJSON: "")
                }
            case "content_block_delta":
                guard let delta = obj["delta"] as? [String: Any] else { break }
                if delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String, !text.isEmpty {
                    continuation.yield(.textDelta(text))
                }
                if delta["type"] as? String == "input_json_delta",
                   let partial = delta["partial_json"] as? String {
                    let index = obj["index"] as? Int ?? 0
                    toolAccum[index]?.argumentsJSON += partial
                }
            case "message_delta":
                if let u = obj["usage"] as? [String: Any] {
                    usage.outputTokens = u["output_tokens"] as? Int ?? usage.outputTokens
                }
            default:
                break
            }
        }
        if usage.totalTokens > 0 { continuation.yield(.usage(usage)) }
        let calls = toolAccum.sorted { $0.key < $1.key }.map(\.value).filter { !$0.name.isEmpty }
        if !calls.isEmpty { continuation.yield(.toolCalls(calls)) }
    }
}
