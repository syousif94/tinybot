import Foundation

@main
struct AIProviderChecks {
    static let tools = [
        AITool(name: "navigateToGridPoint", description: "Go", parameters: [
            .init(name: "x", type: "number", description: "X"),
            .init(name: "y", type: "number", description: "Y"),
            .init(name: "reason", type: "string", description: "Why"),
        ]),
        AITool(name: "declareArrived", description: "Done", parameters: [.init(name: "message", type: "string", description: "What")]),
    ]

    static func body(_ request: URLRequest) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    }

    static func data(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    static func main() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF])

        // Anthropic
        let claude = AIModelAccess(format: .anthropic, baseURL: AIModelAccess.anthropicBaseURL, key: "sk-ant-test",
                                   model: "claude-opus-5-5", label: "Claude")
        var conversation = AINavigationConversation(access: claude, system: "Navigate.", tools: tools)
        conversation.addUser(text: "Step 1", jpeg: jpeg)
        var request = try conversation.request()
        precondition(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        precondition(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        precondition(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        var sent = body(request)
        precondition(sent["system"] as? String == "Navigate." && sent["fallbacks"] as? String == "default")
        precondition((sent["output_config"] as? [String: Any])?["effort"] as? String == "low")
        precondition(sent["thinking"] == nil && sent["tool_choice"] == nil && sent["temperature"] == nil)
        let claudeTools = sent["tools"] as! [[String: Any]]
        precondition(claudeTools.count == 2 && claudeTools[0]["input_schema"] != nil)
        precondition(((claudeTools[0]["input_schema"] as! [String: Any])["required"] as! [String]) == ["x", "y", "reason"])
        let firstContent = (sent["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]]
        precondition(firstContent.count == 2 && firstContent[1]["type"] as? String == "image")
        precondition(((firstContent[1]["source"] as! [String: Any])["data"] as? String) == jpeg.base64EncodedString())

        let thinking: [String: Any] = ["type": "thinking", "thinking": "", "signature": "sig"]
        let toolUse: [String: Any] = ["type": "tool_use", "id": "toolu_1", "name": "navigateToGridPoint",
                                      "input": ["x": 1.5, "y": "2", "reason": "door ahead"]]
        var reply = try conversation.addReply(data(["stop_reason": "tool_use", "content": [thinking, toolUse]]), status: 200)
        precondition(reply.toolCalls.count == 1 && reply.toolCalls[0].number("x") == 1.5 && reply.toolCalls[0].number("y") == 2)
        precondition(reply.toolCalls[0].string("reason") == "door ahead" && reply.toolCalls[0].number("reason") == nil)
        conversation.addToolResults([(reply.toolCalls[0], "Navigating.")])
        conversation.addUser(text: "Step 2", jpeg: nil)
        sent = body(try conversation.request())
        var messages = sent["messages"] as! [[String: Any]]
        precondition(messages.map { $0["role"] as! String } == ["user", "assistant", "user"])
        let echoed = messages[1]["content"] as! [[String: Any]]
        precondition(echoed.count == 2 && echoed[0]["signature"] as? String == "sig")
        let followUp = messages[2]["content"] as! [[String: Any]]
        precondition(followUp.map { $0["type"] as! String } == ["tool_result", "text"])
        precondition(followUp[0]["tool_use_id"] as? String == "toolu_1")
        print("PASS: Claude requests, thinking blocks returned unchanged, tool results first in the next user turn")

        do {
            _ = try conversation.addReply(data(["stop_reason": "refusal", "content": []]), status: 200)
            fatalError("Refusal was not reported")
        } catch AIModelError.refused {}
        do {
            _ = try conversation.addReply(data(["type": "error", "error": ["type": "authentication_error", "message": "invalid x-api-key"]]), status: 401)
            fatalError("401 was not reported")
        } catch let error as AIModelError {
            precondition(error.errorDescription == "Claude rejected the API key. Check it in Chat's AI settings.")
        }
        let untouched = body(try conversation.request())["messages"] as! [[String: Any]]
        precondition(untouched.count == 3)
        let haiku = AIModelAccess(format: .anthropic, baseURL: AIModelAccess.anthropicBaseURL, key: "k", model: "claude-haiku-5-5", label: "Claude")
        let haikuRequest = try AINavigationConversation(access: haiku, system: "", tools: []).request()
        precondition(body(haikuRequest)["fallbacks"] == nil && haikuRequest.value(forHTTPHeaderField: "anthropic-beta") == nil)
        print("PASS: refusals and key errors leave the history untouched; fallbacks only where supported")

        // OpenRouter and Intelligram
        let proxy = AIModelAccess(format: .openAI, baseURL: "https://intelligram.org/api/v1", key: "sk-aip-test",
                                  model: "anthropic/claude-opus-5.5", label: "Intelligram")
        conversation = AINavigationConversation(access: proxy, system: "Navigate.", tools: tools)
        conversation.addUser(text: "Step 1", jpeg: jpeg)
        request = try conversation.request()
        precondition(request.url?.absoluteString == "https://intelligram.org/api/v1/chat/completions")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-aip-test")
        precondition(request.value(forHTTPHeaderField: "x-api-key") == nil)
        sent = body(request)
        messages = sent["messages"] as! [[String: Any]]
        precondition(messages[0]["role"] as? String == "system" && messages[0]["content"] as? String == "Navigate.")
        let userContent = messages[1]["content"] as! [[String: Any]]
        precondition(((userContent[1]["image_url"] as! [String: Any])["url"] as! String).hasPrefix("data:image/jpeg;base64,"))
        precondition(((sent["tools"] as! [[String: Any]])[0]["function"] as! [String: Any])["parameters"] != nil)

        let call: [String: Any] = ["id": "call_1", "type": "function",
                                   "function": ["name": "declareArrived", "arguments": "{\"message\":\"At the fridge\"}"]]
        let assistant: [String: Any] = ["role": "assistant", "content": NSNull(), "tool_calls": [call], "reasoning_details": [["id": "r1"]]]
        reply = try conversation.addReply(data(["choices": [["finish_reason": "tool_calls", "message": assistant]]]), status: 200)
        precondition(reply.text.isEmpty && reply.toolCalls.count == 1 && reply.toolCalls[0].string("message") == "At the fridge")
        conversation.addToolResults([(reply.toolCalls[0], "Arrived.")])
        conversation.addUser(text: "Step 2", jpeg: nil)
        messages = body(try conversation.request())["messages"] as! [[String: Any]]
        precondition(messages.map { $0["role"] as! String } == ["system", "user", "assistant", "tool", "user"])
        precondition(messages[2]["reasoning_details"] != nil && messages[3]["tool_call_id"] as? String == "call_1")
        print("PASS: OpenRouter-format requests, tool calls and results")

        do {
            _ = try conversation.addReply(data(["error": ["message": "Daily limit reached", "code": "daily_limit"]]), status: 429)
            fatalError("429 was not reported")
        } catch let error as AIModelError {
            precondition(error.errorDescription == "Intelligram: Daily limit reached")
        }
        do {
            _ = try conversation.addReply(data(["error": ["message": "revoked"]]), status: 401)
            fatalError("401 was not reported")
        } catch let error as AIModelError {
            precondition(error.errorDescription == "Intelligram signed this device out. Sign in again in Chat's AI settings.")
        }
        do {
            _ = try conversation.addReply(Data("<html>".utf8), status: 200)
            fatalError("Unreadable reply was accepted")
        } catch AIModelError.unreadable {}
        print("PASS: provider errors are worded for Chat")

        // A local server (LM Studio): plain http on the local network, and no key header without a key.
        for address in ["http://192.168.1.20:1234/v1", "http://studio.local:1234/v1", "http://macmini:1234/v1",
                        "http://100.101.102.103:1234/v1", "http://localhost:1234/v1", "https://lm.example.com/v1"] {
            let local = AIModelAccess(format: .openAI, baseURL: address, key: "", model: "qwen", label: "Local Server")
            let localRequest = try AINavigationConversation(access: local, system: "", tools: tools).request()
            precondition(localRequest.url?.absoluteString == address + "/chat/completions")
            precondition(localRequest.value(forHTTPHeaderField: "Authorization") == nil)
        }
        precondition(AIModelAccess.localBaseURL(from: " 192.168.1.20:1234/ ") == "http://192.168.1.20:1234/v1")
        precondition(AIModelAccess.localBaseURL(from: "http://studio.local:1234/api/v0") == "http://studio.local:1234/api/v0")
        precondition(AIModelAccess.localBaseURL(from: "https://lm.example.com") == "https://lm.example.com/v1")
        precondition(AIModelAccess.localBaseURL(from: "  ") == nil)
        print("PASS: local servers are reached over http without a key header")

        // Model lists
        let openRouter = AIModelAccess(format: .openAI, baseURL: AIModelAccess.openRouterBaseURL, key: "", model: "", label: "OpenRouter")
        var listRequest = try openRouter.modelsRequest()
        precondition(listRequest.url?.absoluteString == "https://openrouter.ai/api/v1/models" && listRequest.httpMethod == "GET")
        precondition(listRequest.value(forHTTPHeaderField: "Authorization") == nil)
        let vision: [String: Any] = ["architecture": ["input_modalities": ["text", "image"]], "supported_parameters": ["tools", "max_tokens"]]
        var listed = try openRouter.models(from: data(["data": [
            vision.merging(["id": "anthropic/claude-opus-5.5", "name": "Anthropic: Claude Opus 5.5",
                            "pricing": ["prompt": "0.000004", "completion": "0.00002"]]) { $1 },
            vision.merging(["id": "x/free", "name": "Free One", "pricing": ["prompt": "0", "completion": "0"]]) { $1 },
            ["id": "x/text-only", "name": "Text", "architecture": ["input_modalities": ["text"]], "supported_parameters": ["tools"]],
            ["id": "x/no-tools", "name": "No tools", "architecture": ["input_modalities": ["text", "image"]], "supported_parameters": ["max_tokens"]],
            vision.merging(["id": "x/free", "name": "Duplicate"]) { $1 },
        ]]), status: 200)
        precondition(listed.map(\.id) == ["anthropic/claude-opus-5.5", "x/free"])
        precondition(listed[0].name == "Anthropic: Claude Opus 5.5")
        precondition(listed[0].price == AIModelInfo.Price(input: 4, output: 20))
        precondition(listed[0].price?.inputText == "$4" && listed[0].price?.outputText == "$20")
        precondition(listed[1].price?.isFree == true)
        precondition(AIModelInfo.Price.dollars(0.08) == "$0.08" && AIModelInfo.Price.dollars(2.5) == "$2.50")
        precondition(AIModelInfo.Price.dollars(0.004) == "$0.004" && AIModelInfo.Price.dollars(0) == "$0.00")
        listRequest = try claude.modelsRequest()
        precondition(listRequest.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        precondition(listRequest.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        listed = try claude.models(from: data(["data": [["id": "claude-opus-5-5", "display_name": "Claude Opus 5.5", "type": "model"]], "has_more": false]), status: 200)
        precondition(listed == [AIModelInfo(id: "claude-opus-5-5", name: "Claude Opus 5.5", price: nil)])
        let studio = AIModelAccess(format: .openAI, baseURL: "http://studio.local:1234/v1", key: "", model: "", label: "Local Server")
        listRequest = try studio.modelsRequest()
        precondition(listRequest.url?.absoluteString == "http://studio.local:1234/v1/models")
        listed = try studio.models(from: data(["object": "list", "data": [["id": "qwen/qwen3-vl-8b", "object": "model"],
                                                                         ["id": "text-embedding-nomic-embed-text-v1.5", "object": "model"]]]), status: 200)
        precondition(listed == [AIModelInfo(id: "qwen/qwen3-vl-8b", name: "qwen/qwen3-vl-8b", price: nil)])
        do {
            _ = try claude.models(from: data(["type": "error", "error": ["message": "invalid x-api-key"]]), status: 401)
            fatalError("401 was not reported")
        } catch AIModelError.http {}
        print("PASS: model lists from OpenRouter, Claude and a local server; models without images or tools are left out")

        // Keys never go over plain http to the internet, or to a malformed address.
        for address in ["http://openrouter.ai/api/v1", "http://8.8.8.8/v1", "http://172.32.0.1/v1", "http://100.128.0.1/v1", "ftp://x", "", "https://"] {
            let bad = AIModelAccess(format: .openAI, baseURL: address, key: "k", model: "m", label: "OpenRouter")
            do {
                _ = try AINavigationConversation(access: bad, system: "", tools: []).request()
                fatalError("Accepted \(address)")
            } catch AIModelError.badAddress {}
        }
        let roundTrip = try JSONDecoder().decode(AIModelAccess.self, from: JSONEncoder().encode(claude))
        precondition(roundTrip == claude)
        print("PASS: only https addresses are called; access survives the remote protocol's JSON")

        // Intelligram's recommended models
        let builtIn = AIProviderKind.aiProxy.defaultModel
        let recommended = AIRecommendedModels.navigator(from: data(["data": ["app": "tinybot", "models": [
            "navigator": ["google/gemini-3-pro", " openai/gpt-5.5 ", "google/gemini-3-pro", "", 7]]]]))
        precondition(recommended == ["google/gemini-3-pro", "openai/gpt-5.5"])
        precondition(AIRecommendedModels.navigator(from: data(["data": ["app": "tinybot", "models": ["navigator": [String]()]]])) == [])
        precondition(AIRecommendedModels.navigator(from: data(["data": ["app": "inky", "models": ["image": ["a/b"]]]])) == nil)
        precondition(AIRecommendedModels.navigator(from: data(["error": ["message": "Unknown app"]])) == nil)
        precondition(AIRecommendedModels.navigator(from: Data("<html>".utf8)) == nil)
        precondition(AIRecommendedModels.defaultModel(recommended: [], listed: nil, builtIn: builtIn) == builtIn)
        precondition(AIRecommendedModels.defaultModel(recommended: [], listed: ["a/b"], builtIn: builtIn) == builtIn)
        precondition(AIRecommendedModels.defaultModel(recommended: ["a/b", "c/d"], listed: nil, builtIn: builtIn) == "a/b")
        precondition(AIRecommendedModels.defaultModel(recommended: ["a/b", "c/d"], listed: ["c/d", "e/f"], builtIn: builtIn) == "c/d")
        // The Test server lists nothing navigation can use, so its default stays the built-in one.
        precondition(AIRecommendedModels.defaultModel(recommended: ["a/b"], listed: [], builtIn: builtIn) == builtIn)
        let menu = ["a/b", "c/d", "e/f"].map { AIModelInfo(id: $0, name: $0, price: nil) }
        precondition(AIRecommendedModels.ordered(menu, recommended: ["e/f", "x/y", "a/b", "e/f"]).map(\.id) == ["e/f", "a/b", "c/d"])
        precondition(AIRecommendedModels.ordered(menu, recommended: []) == menu)
        print("PASS: Intelligram's recommended models are read, the first usable one is the default and they lead the list")
    }
}
