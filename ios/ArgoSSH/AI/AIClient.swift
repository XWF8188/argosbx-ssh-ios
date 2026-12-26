import Foundation
import CFNetwork

struct AIToolCall: Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
    var command: String { argument("command") }
    var url: String { argument("url") }
    func argument(_ key: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return obj[key] as? String ?? ""
    }
}

enum AIStreamEvent {
    case textDelta(String)
    /// 模型思考过程增量（reasoning_content / thinking / reasoning summary）
    case reasoningDelta(String)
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
        let ua = settings.userAgentMode == "自定义" ? settings.customUserAgent.trimmingCharacters(in: .whitespaces) : ""
        req.setValue(ua.isEmpty ? "ArgoSSH/1.1.33 (iOS)" : ua, forHTTPHeaderField: "User-Agent")
        if provider.protocolKind == .anthropicMessages {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    // MARK: - 模型列表同步 / 测试连接

    func fetchModels() async throws -> [String] {
        if provider.kind.isOAuth {
            throw AIClientError(message: "OpenAI (OAuth) 暂未接入：需要 ChatGPT 账号 OAuth 授权流程，目前不可用，请改用 API Key 服务商。")
        }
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
    func streamChat(system: String, history: [AIMessage], toolsEnabled: Bool, browserEnabled: Bool = false, memoryEnabled: Bool = false)
        -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch provider.protocolKind {
                    case .anthropicMessages:
                        try await streamAnthropic(system: system, history: history,
                                                  toolsEnabled: toolsEnabled, browserEnabled: browserEnabled, memoryEnabled: memoryEnabled,
                                                  into: continuation)
                    case .openAIResponses:
                        try await streamResponses(system: system, history: history,
                                                  toolsEnabled: toolsEnabled, browserEnabled: browserEnabled, memoryEnabled: memoryEnabled,
                                                  into: continuation)
                    case .openAIChat:
                        try await streamOpenAI(system: system, history: history,
                                               toolsEnabled: toolsEnabled, browserEnabled: browserEnabled, memoryEnabled: memoryEnabled,
                                               into: continuation)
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

    private static let browserToolOpenAI: [String: Any] = ["type": "function", "function": [
        "name": "browser_open",
        "description": "打开一个网页 URL 并返回页面文本摘要（内置浏览器）。",
        "parameters": ["type": "object",
                       "properties": ["url": ["type": "string", "description": "要打开的完整 URL"]],
                       "required": ["url"]],
    ]]
    private static let memoryToolOpenAI: [String: Any] = ["type": "function", "function": [
        "name": "save_memory",
        "description": "把一条值得长期记住的事实写入记忆库（用户偏好、服务器情况、约定等）。不要写入密码/token/UUID 等凭据。",
        "parameters": ["type": "object",
                       "properties": ["content": ["type": "string", "description": "要记住的内容，一句话"]],
                       "required": ["content"]],
    ]]
    private static let memoryToolAnthropic: [String: Any] = [
        "name": "save_memory",
        "description": "把一条值得长期记住的事实写入记忆库。不要写入密码/token/UUID 等凭据。",
        "input_schema": ["type": "object",
                         "properties": ["content": ["type": "string"]],
                         "required": ["content"]]]

    private static let browserToolAnthropic: [String: Any] = [
        "name": "browser_open",
        "description": "打开一个网页 URL 并返回页面文本摘要（内置浏览器）。",
        "input_schema": ["type": "object",
                         "properties": ["url": ["type": "string"]],
                         "required": ["url"]]]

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

    /// 用户消息文本（含文件附件文本注入）。
    private func userText(_ m: AIMessage) -> String {
        var text = m.content
        for att in m.attachments {
            if let fileText = att.textContent {
                text += "\n\n[附件文件 \(att.name)]\n\(fileText)"
            } else if let note = att.note {
                text += "\n\n[附件 \(att.name)：\(note)]"
            }
        }
        return text
    }

    private func openAIContent(_ m: AIMessage) -> Any {
        let images = m.attachments.filter { $0.kind == .image && $0.base64 != nil }
        guard !images.isEmpty else { return userText(m) }
        var parts: [[String: Any]] = [["type": "text", "text": userText(m)]]
        for img in images {
            parts.append(["type": "image_url",
                          "image_url": ["url": "data:\(img.mimeType);base64,\(img.base64 ?? "")"]])
        }
        return parts
    }

    private func streamOpenAI(system: String, history: [AIMessage], toolsEnabled: Bool, browserEnabled: Bool, memoryEnabled: Bool,
                              into continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        guard let url = provider.endpoint("chat/completions") else {
            throw AIClientError(message: "Base URL 不合法：\(provider.baseURL)")
        }
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for m in history {
            switch m.role {
            case .user: messages.append(["role": "user", "content": openAIContent(m)])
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
        ]
        if settings.temperatureEnabled { body["temperature"] = settings.temperature }
        if settings.maxOutputTokens > 0 { body["max_tokens"] = settings.maxOutputTokens }
        if let effort = settings.reasoningEffort.apiValue {
            body["reasoning_effort"] = effort
        }
        var tools: [[String: Any]] = toolsEnabled ? Self.toolDefinitionsOpenAI : []
        if browserEnabled { tools.append(Self.browserToolOpenAI) }
        if memoryEnabled { tools.append(Self.memoryToolOpenAI) }
        if memoryEnabled {
            tools.append(["type": "function", "name": "save_memory",
                          "description": "把一条值得长期记住的事实写入记忆库。不要写入密码/token/UUID 等凭据。",
                          "parameters": ["type": "object",
                                         "properties": ["content": ["type": "string"]],
                                         "required": ["content"]]])
        }
        if !tools.isEmpty { body["tools"] = tools }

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
            // DeepSeek/Qwen 等的思考字段
            for key in ["reasoning_content", "reasoning"] {
                if let thinking = delta[key] as? String, !thinking.isEmpty {
                    continuation.yield(.reasoningDelta(thinking))
                    break
                }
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

    private func streamAnthropic(system: String, history: [AIMessage], toolsEnabled: Bool, browserEnabled: Bool, memoryEnabled: Bool,
                                 into continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        guard let url = provider.endpoint("messages") else {
            throw AIClientError(message: "Base URL 不合法：\(provider.baseURL)")
        }
        var messages: [[String: Any]] = []
        for m in history {
            switch m.role {
            case .user:
                let images = m.attachments.filter { $0.kind == .image && $0.base64 != nil }
                if images.isEmpty {
                    messages.append(["role": "user", "content": userText(m)])
                } else {
                    var parts: [[String: Any]] = images.map { img in
                        ["type": "image",
                         "source": ["type": "base64", "media_type": img.mimeType,
                                    "data": img.base64 ?? ""]]
                    }
                    parts.append(["type": "text", "text": userText(m)])
                    messages.append(["role": "user", "content": parts])
                }
            case .assistant: messages.append(["role": "assistant", "content": m.content])
            case .tool: messages.append(["role": "user", "content": "[工具 \(m.toolName ?? "") 结果]\n\(m.content)"])
            case .system: break
            }
        }
        // Anthropic 接口 max_tokens 必填：「无限制」按 16384 发送；
        // 开 extended thinking 时预算必须小于 max_tokens，且温度只能为 1（不发送）。
        let thinkingBudget = settings.reasoningEffort.anthropicThinkingBudget
        var maxTokens = settings.maxOutputTokens > 0 ? settings.maxOutputTokens : 16384
        if let thinkingBudget { maxTokens = max(maxTokens, thinkingBudget + 4096) }
        var body: [String: Any] = [
            "model": provider.selectedModel,
            "system": system,
            "messages": messages,
            "stream": true,
            "max_tokens": maxTokens,
        ]
        if let thinkingBudget {
            body["thinking"] = ["type": "enabled", "budget_tokens": thinkingBudget]
        } else if settings.temperatureEnabled {
            body["temperature"] = settings.temperature
        }
        var tools: [[String: Any]] = toolsEnabled ? Self.toolDefinitionsAnthropic : []
        if browserEnabled { tools.append(Self.browserToolAnthropic) }
        if memoryEnabled { tools.append(Self.memoryToolAnthropic) }
        if memoryEnabled {
            tools.append(["type": "function", "name": "save_memory",
                          "description": "把一条值得长期记住的事实写入记忆库。不要写入密码/token/UUID 等凭据。",
                          "parameters": ["type": "object",
                                         "properties": ["content": ["type": "string"]],
                                         "required": ["content"]]])
        }
        if !tools.isEmpty { body["tools"] = tools }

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
                if delta["type"] as? String == "thinking_delta",
                   let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                    continuation.yield(.reasoningDelta(thinking))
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

    // MARK: - OpenAI Responses 协议（真流式）

    private func streamResponses(system: String, history: [AIMessage], toolsEnabled: Bool, browserEnabled: Bool, memoryEnabled: Bool,
                                 into continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        guard let url = provider.endpoint("responses") else {
            throw AIClientError(message: "Base URL 不合法：\(provider.baseURL)")
        }
        var input: [[String: Any]] = []
        for m in history {
            switch m.role {
            case .user:
                let images = m.attachments.filter { $0.kind == .image && $0.base64 != nil }
                if images.isEmpty {
                    input.append(["role": "user", "content": userText(m)])
                } else {
                    var parts: [[String: Any]] = [["type": "input_text", "text": userText(m)]]
                    for img in images {
                        parts.append(["type": "input_image",
                                      "image_url": "data:\(img.mimeType);base64,\(img.base64 ?? "")"])
                    }
                    input.append(["role": "user", "content": parts])
                }
            case .assistant:
                input.append(["role": "assistant", "content": m.content])
            case .tool:
                input.append(["role": "user", "content": "[工具 \(m.toolName ?? "") 结果]\n\(m.content)"])
            case .system:
                break
            }
        }
        var body: [String: Any] = [
            "model": provider.selectedModel,
            "instructions": system,
            "input": input,
            "stream": true,
        ]
        if settings.temperatureEnabled { body["temperature"] = settings.temperature }
        if settings.maxOutputTokens > 0 { body["max_output_tokens"] = settings.maxOutputTokens }
        if let effort = settings.reasoningEffort.apiValue {
            body["reasoning"] = ["effort": effort]
        }
        var tools: [[String: Any]] = []
        if toolsEnabled {
            tools += [
                ["type": "function", "name": "inspect_server",
                 "description": "在目标服务器上执行只读巡检命令，不改变系统状态。",
                 "parameters": ["type": "object",
                                "properties": ["command": ["type": "string"]],
                                "required": ["command"]]],
                ["type": "function", "name": "execute_script",
                 "description": "在目标服务器上执行 shell 命令，执行前可能需要用户确认，危险命令会被拦截。",
                 "parameters": ["type": "object",
                                "properties": ["command": ["type": "string"]],
                                "required": ["command"]]],
            ]
        }
        if browserEnabled {
            tools.append(["type": "function", "name": "browser_open",
                          "description": "打开一个网页 URL 并返回页面文本摘要（内置浏览器）。",
                          "parameters": ["type": "object",
                                         "properties": ["url": ["type": "string"]],
                                         "required": ["url"]]])
        }
        if memoryEnabled {
            tools.append(["type": "function", "name": "save_memory",
                          "description": "把一条值得长期记住的事实写入记忆库。不要写入密码/token/UUID 等凭据。",
                          "parameters": ["type": "object",
                                         "properties": ["content": ["type": "string"]],
                                         "required": ["content"]]])
        }
        if !tools.isEmpty { body["tools"] = tools }

        var req = makeRequest(url: url)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await makeSession().bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 500 { break } }
            throw AIClientError(message: "HTTP \(http.statusCode)：\(String(decoding: data, as: UTF8.self))")
        }

        var toolAccum: [String: AIToolCall] = [:]   // item_id -> call
        var toolOrder: [String] = []
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            switch type {
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let delta = obj["delta"] as? String, !delta.isEmpty {
                    continuation.yield(.reasoningDelta(delta))
                }
            case "response.output_text.delta":
                if let delta = obj["delta"] as? String, !delta.isEmpty {
                    continuation.yield(.textDelta(delta))
                }
            case "response.output_item.added":
                if let item = obj["item"] as? [String: Any],
                   item["type"] as? String == "function_call" {
                    let itemID = item["id"] as? String ?? UUID().uuidString
                    toolAccum[itemID] = AIToolCall(id: item["call_id"] as? String ?? itemID,
                                                   name: item["name"] as? String ?? "",
                                                   argumentsJSON: item["arguments"] as? String ?? "")
                    toolOrder.append(itemID)
                }
            case "response.function_call_arguments.delta":
                let itemID = obj["item_id"] as? String ?? ""
                if let delta = obj["delta"] as? String {
                    toolAccum[itemID]?.argumentsJSON += delta
                }
            case "response.function_call_arguments.done":
                let itemID = obj["item_id"] as? String ?? ""
                if let args = obj["arguments"] as? String, !args.isEmpty {
                    toolAccum[itemID]?.argumentsJSON = args
                }
            case "response.completed", "response.incomplete":
                if let resp = obj["response"] as? [String: Any],
                   let usage = resp["usage"] as? [String: Any] {
                    continuation.yield(.usage(parseResponsesUsage(usage)))
                }
            case "error", "response.failed":
                let message = (obj["message"] as? String)
                    ?? ((obj["response"] as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                    ?? "Responses 请求失败"
                throw AIClientError(message: message)
            default:
                break
            }
        }
        let calls = toolOrder.compactMap { toolAccum[$0] }.filter { !$0.name.isEmpty }
        if !calls.isEmpty { continuation.yield(.toolCalls(calls)) }
    }

    private func parseResponsesUsage(_ usage: [String: Any]) -> TokenUsage {
        var u = TokenUsage()
        u.inputTokens = usage["input_tokens"] as? Int ?? 0
        u.outputTokens = usage["output_tokens"] as? Int ?? 0
        if let details = usage["input_tokens_details"] as? [String: Any] {
            u.cachedInputTokens = details["cached_tokens"] as? Int ?? 0
        }
        return u
    }
}
