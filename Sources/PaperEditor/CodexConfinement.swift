import Foundation

/// Launch arguments, MCP and approval confinement, catalog parsing, and payload helpers for `codex app-server`.
enum CodexConfinement {
    /// How long `codex mcp list` has to answer.
    nonisolated static let listTimeout: TimeInterval = 15

    /// Codex's own tools, turned off: features that do not exist in a version are ignored by
    /// it (with a warning), so naming one this version lacks never stops it starting. On
    /// `codex-cli 0.174.0`, `config/read` reads all 28 back `false`; `codex features list` still
    /// reports `unified_exec` and `daemon_updates` on. `code_mode_host` stays enabled because
    /// `codex-cli 0.174.0` dispatches Tango's `dynamicTools` through it; disabling it makes
    /// `get_document` and other dynamic tools fail closed.
    static let featuresOff = [
        "shell_tool", "unified_exec", "unified_exec_tty", "view_image", "image_generation",
        "apps", "plugins", "remote_plugin", "plugin_sharing", "skill_mcp_dependency_install",
        "multi_agent", "multi_agent_v2", "guardian_approval",
        "browser_use", "browser_use_external", "browser_use_full_cdp_access", "browser_annotation_api",
        "computer_use", "in_app_browser", "in_app_local_automation",
        "daemon_auto_start", "daemon_updates",
        "memories", "goals", "sleep_tool", "skill_search", "tool_suggest", "hooks",
    ]

    /// The program's arguments: settings that turn its tools off (`serverSettings` for the
    /// person's MCP servers), then the app server on its pipes.
    static func arguments(turningOff servers: [String] = []) -> [String] {
        let settings = [#"web_search="disabled""#] + featuresOff.map { "features.\($0)=false" } + servers
        return settings.flatMap { ["-c", $0] } + ["app-server", "--listen", "stdio://"]
    }

    /// The setting that turns off every MCP server `codex mcp list --json` names, or none for
    /// a listing that names none. It fails, rather than start Codex with a server on, when
    /// the listing cannot be read.
    ///
    /// It is one inline table, `mcp_servers={"name"={enabled=false,…},…}`: Codex merges it into
    /// the person's servers (it clears none, so `mcp_servers={}` alone does nothing), and a
    /// quoted key spells any name, where a dotted path (`mcp_servers.<name>.enabled`) cannot
    /// spell one with a dot or a quote in it. A server a plugin brings, not the person's
    /// config, is a server of its own there, which Codex refuses to start without a transport:
    /// so each is given a placeholder of its own kind, never run, since the server is off.
    static func serverSettings(inList text: String) throws -> [String] {
        guard let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any] else {
            throw AssistantSetupError(message: serversNotOff("`codex mcp list --json` printed a listing Tango could not read"))
        }
        var seen: Set<String> = [], entries: [String] = []
        for item in list {
            guard let server = item as? [String: Any], let name = server["name"] as? String else {
                throw AssistantSetupError(message: serversNotOff("`codex mcp list --json` listed a server with no name"))
            }
            guard seen.insert(name).inserted else { continue }
            let kind = (server["transport"] as? [String: Any])?["type"] as? String ?? "stdio"
            let placeholder = kind == "stdio" ? #"command="false""# : #"url="http://127.0.0.1:9/""#
            entries.append("\(tomlString(name))={enabled=false,\(placeholder)}")
        }
        return entries.isEmpty ? [] : ["mcp_servers={\(entries.joined(separator: ","))}"]
    }

    /// Why Codex was not started: its MCP servers could not all be turned off.
    nonisolated static func serversNotOff(_ reason: String) -> String {
        "Codex was not started: Tango could not turn off the MCP servers in your Codex settings for this chat (\(reason)). Run `codex mcp list` in Terminal to check them, then try again."
    }

    /// A TOML basic string: quoted, with quotes, backslashes and control characters escaped.
    static func tomlString(_ text: String) -> String {
        var quoted = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": quoted += "\\\""
            case "\\": quoted += "\\\\"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F: quoted += String(format: "\\u%04X", scalar.value)
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "\""
    }

    static func refusal(for method: String) -> [String: Any]? {
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval": return ["decision": "decline"]
        case "execCommandApproval", "applyPatchApproval":
            return ["decision": ["denied": ["rejection": "Tango does not allow this. Use Tango's tools."]]]
        case "item/permissions/requestApproval": return ["permissions": [String: Any](), "scope": "turn"]
        case "mcpServer/elicitation/request": return ["action": "decline"]
        case "item/tool/requestUserInput": return ["answers": [String: Any]()]
        default: return nil
        }
    }

    /// What is wrong with the account `account/read` names, for OpenAI on a ChatGPT account:
    /// nil when it is one. Codex signed in with an API key (`type: apiKey`), or set to answer
    /// through another provider, would answer, but not on the account the person chose: that
    /// is said in words that are not read as signed out (`AssistantSession.isSignInProblem`),
    /// since signing in again does not change it.
    static func accountProblem(_ answer: [String: Any]) -> String? {
        guard let account = answer["account"] as? [String: Any] else {
            return answer["requiresOpenaiAuth"] as? Bool == false ? otherProvider : "Codex is not signed in on this Mac."
        }
        switch account["type"] as? String {
        case "chatgpt": return nil
        case "apiKey":
            return "Codex on this Mac is signed in with an API key, not a ChatGPT account. Run `codex logout` in Terminal, then send your message again to sign in with your ChatGPT account. To answer on a key instead, choose API Key for OpenAI in Settings (Command-comma)."
        default: return otherProvider
        }
    }

    private static let otherProvider = "Codex on this Mac is set to answer through another provider, not a ChatGPT account. Set it back to OpenAI in your Codex settings, or choose API Key for OpenAI in Settings (Command-comma)."

    struct ModelEntry {
        let id: String
        let hidden: Bool
        let efforts: [String]
        let defaultEffort: String?
        let fastTier: String?
        let inputModalities: Set<String>?
        let contextWindow: Int?
    }

    /// Keeps the models the account can use, for the menu, and what each takes.
    static func modelEntry(_ model: [String: Any]) -> ModelEntry? {
        guard let id = model["id"] as? String ?? model["model"] as? String else { return nil }
        let efforts = (model["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
        let cw = AssistantContextWindow.nonNegativeInt(model["contextWindow"])
            ?? AssistantContextWindow.nonNegativeInt(model["maxContextTokens"])
        return ModelEntry(
            id: id,
            hidden: model["hidden"] as? Bool ?? false,
            efforts: efforts,
            defaultEffort: model["defaultReasoningEffort"] as? String,
            fastTier: fastTier(of: model),
            inputModalities: (model["inputModalities"] as? [String]).map(Set.init),
            contextWindow: (cw ?? 0) > 0 ? cw : nil
        )
    }

    /// The service tier a model calls fast, if it has one.
    static func fastTier(of model: [String: Any]) -> String? {
        let tiers = model["serviceTiers"] as? [[String: Any]] ?? []
        if let tier = tiers.first(where: { ($0["name"] as? String)?.lowercased() == "fast" || $0["id"] as? String == "priority" }) {
            return tier["id"] as? String
        }
        return (model["additionalSpeedTiers"] as? [String])?.contains("fast") == true ? "fast" : nil
    }

    private static func imageExtension(for mediaType: String?) -> String {
        let subtype = (mediaType ?? "image/jpeg")
            .split(separator: ";", maxSplits: 1).first
            .map { $0.split(separator: "/").last.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? "" } ?? ""
        switch subtype {
        case "png", "gif", "webp": return subtype
        case "jpeg", "jpg": return "jpg"
        default: return "jpg"
        }
    }

    /// The person's words, then each picture after the line that says what it is. Pictures
    /// go as files in the chat's folder, which Codex reads itself.
    static func userBlocks(for message: [String: Any], takesImages: Bool, folder: URL?, pictureCount: inout Int) -> [[String: Any]] {
        var input: [[String: Any]] = [["type": "text", "text": message["text"] as? String ?? ""]]
        for picture in message["images"] as? [[String: Any]] ?? [] {
            guard let raw = picture["data"] as? String else { continue }
            let label = (picture["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard takesImages else {
                input.append(["type": "text", "text": "(A picture, \(label ?? "attached"), could not be shown to this model.)"])
                continue
            }
            guard let data = Data(base64Encoded: raw), let folder else {
                input.append(["type": "text", "text": "(A picture, \(label ?? "attached"), could not be attached.)"])
                continue
            }
            pictureCount += 1
            let file = folder.appendingPathComponent("picture-\(pictureCount).\(imageExtension(for: picture["mediaType"] as? String))")
            guard (try? data.write(to: file)) != nil else {
                input.append(["type": "text", "text": "(A picture, \(label ?? "attached"), could not be attached.)"])
                continue
            }
            if let label { input.append(["type": "text", "text": label]) }
            input.append(["type": "localImage", "path": file.path])
        }
        return input
    }

    static func toolOutput(for message: [String: Any], takesImages: Bool) -> [String: Any] {
        var items: [[String: Any]] = [["type": "inputText", "text": message["text"] as? String ?? ""]]
        let images = message["images"] as? [String] ?? [], types = message["imageMediaTypes"] as? [String] ?? []
        if takesImages {
            for (i, data) in images.enumerated() {
                items.append(["type": "inputImage", "imageUrl": "data:\(i < types.count ? types[i] : "image/jpeg");base64,\(data)"])
            }
        } else {
            for _ in images { items.append(["type": "inputText", "text": "(A picture, attached, could not be shown to this model.)"]) }
        }
        return ["contentItems": items, "success": !(message["isError"] as? Bool ?? false)]
    }

    /// Merges a sparse `account/rateLimits/updated` snapshot into per-window reset times for
    /// the `"codex"` bucket. Only windows present in `params` are updated or cleared; absent
    /// windows keep their prior state because rolling updates omit unchanged windows.
    static func updateRateLimitResets(_ resets: inout [String: Date], from params: [String: Any]) {
        let snapshot = params["rateLimits"] as? [String: Any] ?? params
        if let limitId = snapshot["limitId"] as? String, limitId != "codex" { return }
        var sawWindow = false
        for key in ["primary", "secondary"] {
            guard let window = snapshot[key] as? [String: Any] else { continue }
            sawWindow = true
            if let used = (window["usedPercent"] as? NSNumber)?.doubleValue {
                if used >= 100, let date = parseResetDate(window["resetsAt"]) {
                    resets[key] = date
                } else {
                    resets.removeValue(forKey: key)
                }
            }
        }
        if let individual = snapshot["individualLimit"] as? [String: Any] {
            sawWindow = true
            if let rem = (individual["remainingPercent"] as? NSNumber)?.doubleValue {
                if rem <= 0, let date = parseResetDate(individual["resetsAt"]) {
                    resets["individualLimit"] = date
                } else {
                    resets.removeValue(forKey: "individualLimit")
                }
            }
        }
        if sawWindow {
            resets.removeValue(forKey: "direct")
            return
        }
        let hasDirectStatus = snapshot["allowed"] is Bool
            || snapshot["usedPercent"] is NSNumber
            || snapshot["remainingPercent"] is NSNumber
        guard hasDirectStatus else { return }
        let directExhausted = snapshot["allowed"] as? Bool == false
            || ((snapshot["usedPercent"] as? NSNumber)?.doubleValue ?? -1) >= 100
            || ((snapshot["remainingPercent"] as? NSNumber)?.doubleValue ?? 1) <= 0
        if directExhausted, let direct = parseResetDate(snapshot["resetsAt"]) {
            resets["direct"] = direct
        } else {
            resets.removeValue(forKey: "direct")
        }
    }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let iso8601Fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func parseResetDate(_ raw: Any?) -> Date? {
        if let number = raw as? NSNumber, number.doubleValue > 0 {
            let v = number.doubleValue
            return Date(timeIntervalSince1970: v > 10_000_000_000 ? v / 1000 : v)
        }
        guard let string = raw as? String else { return nil }
        return iso8601.date(from: string) ?? iso8601Fractional.date(from: string)
    }

    static func formatReset(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "h:mm a" : "MMM d, h:mm a"
        return formatter.string(from: date)
    }

    static func errorMessage(_ error: [String: Any]?, rateLimitReset: Date? = nil, now: Date = Date(), timeZone: TimeZone = .current) -> String? {
        guard let error else { return nil }
        let details = (error["additionalDetails"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMessage = error["message"] as? String
        let trimmedMessage = rawMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = (details?.isEmpty == false ? details : nil) ?? (trimmedMessage?.isEmpty == false ? rawMessage : nil)
        let combined = [error["code"] as? String ?? "", details ?? "", rawMessage ?? ""].joined(separator: " ")
        if combined.contains("invalid_encrypted_content") {
            return "Codex could not verify this session's encrypted conversation history. Start a new chat or send your message again."
        }
        let numericCode = (error["code"] as? NSNumber)?.intValue
        if (numericCode == nil || numericCode == -32600), combined.contains("already has an active writer") {
            return "This conversation is open in another Codex client. Quit that client, then send your message again."
        }
        guard var result = chosen else { return nil }
        if let reset = rateLimitReset, isUsageLimitError(error, text: combined),
           !result.localizedCaseInsensitiveContains("try again at"), !result.localizedCaseInsensitiveContains("resets at") {
            result += "\(result.hasSuffix(".") ? "" : ".") Resets at \(formatReset(reset, now: now, timeZone: timeZone))."
        }
        return result
    }

    static func rpcErrorMessage(_ error: Error, rateLimitReset: Date? = nil) -> String {
        guard let rpc = error as? JSONRPCError else { return error.localizedDescription }
        return errorMessage(["code": rpc.code, "message": rpc.message], rateLimitReset: rateLimitReset) ?? rpc.message
    }

    private static func isUsageLimitError(_ error: [String: Any], text: String) -> Bool {
        let info = error["codexErrorInfo"]
        if info as? String == "usageLimitExceeded" { return true }
        if ((info as? [String: Any])?["httpConnectionFailed"] as? [String: Any])?["httpStatusCode"] as? Int == 429 { return true }
        let lower = text.lowercased()
        return ["usage limit", "rate limit", "too many requests", "quota exceeded"].contains { lower.contains($0) }
    }

    /// Formats a Codex `thread/tokenUsage/updated` or turn `usage` payload for the context ring.
    static func tokenUsagePayload(_ params: [String: Any], fallbackLimit: Int?) -> [String: Any]? {
        let info = params["tokenUsage"] as? [String: Any] ?? params
        let latest: [String: Any]
        if let last = info["last"] as? [String: Any] ?? info["last_token_usage"] as? [String: Any] {
            latest = last
        } else if info["total"] != nil || info["total_token_usage"] != nil {
            // Never fall back to a cumulative thread total; it overstates context occupancy.
            return nil
        } else {
            latest = info
        }
        let input = AssistantContextWindow.nonNegativeInt(latest["inputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["input_tokens"])
        let output = AssistantContextWindow.nonNegativeInt(latest["outputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["output_tokens"])
        let cached = AssistantContextWindow.nonNegativeInt(latest["cachedInputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["cached_input_tokens"])
        let total = AssistantContextWindow.nonNegativeInt(latest["totalTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["total_tokens"])
        let used = total ?? ((input != nil || output != nil) ? (input ?? 0) + (output ?? 0) : nil)
        guard let used, used > 0 else { return nil }
        var payload: [String: Any] = ["type": "usage", "used": used]
        if let input { payload["input"] = input }
        if let output { payload["output"] = output }
        if let cached, cached > 0 { payload["cached"] = cached }
        let limit = AssistantContextWindow.nonNegativeInt(info["modelContextWindow"])
            ?? AssistantContextWindow.nonNegativeInt(info["model_context_window"])
            ?? fallbackLimit
        if let limit, limit > 0 { payload["limit"] = limit }
        return payload
    }

    /// What Codex wrote to standard error, without its colours.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
