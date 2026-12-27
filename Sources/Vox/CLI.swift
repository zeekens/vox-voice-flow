import AppKit
import ServiceManagement

struct CLI {
    static let help = """
        Vox for Mac · voice dictation
          vox [open]                       Open the window
          vox start | stop | toggle        Control recording in the menu bar
          vox cancel | status              Cancel or show the current session
          vox test-shortcuts               Test shortcuts for 20 seconds without recording
          vox probe openai|gemini          List catalog candidates without inference
              --verify                     Test candidates using API quota
          vox transcribe <file>            Transcribe audio
          vox process <text|->             Rewrite text or standard input
          vox modes | history [--limit N]  Inspect modes or transcripts
          vox usage [--period all|today|7d|30d]   Inspect usage and estimated API spend
          vox usage --reset                Clear all usage statistics and keep history
          vox set <key> <value>            Change a preference
          vox set <provider>-key -         Read a nonempty API key from standard input
          vox set <provider>-key --remove  Delete a stored API key
          vox worker                       Warm the Antigravity worker
          vox glow [--phase listening|transcribing|done|error|hide] [--preview]
        Options
          --json   --mode ID   --language auto|en|sv   --paste | --no-paste
          --backend apple|gemini|agy|codex|none    Override text processing
        Settings
          stt apple|openai|gemini|agy|superwhisper|custom, post, mode, language,
          openai-key, openai-url, openai-model, gemini-key, gemini-model, agy-model,
          codex-model, custom-stt-command, glow, glow-intensity, glow-inset,
          glow-top-margin, glow-bottom-margin,
          glow-corner, glow-thickness, glow-orbit, glow-fade, auto-paste, notify,
          ptt-key, ptt-key-2, toggle-hotkey, open-hotkey, launch-at-startup, menu-bar-icon
          ptt-key-mode, ptt-key-2-mode, toggle-hotkey-mode (hold or toggle)
        """
    var command: String
    var options = [String: String]()
    var args = [String]()
    var json = false
    init(_ args: [String]) throws {
        command = args.first ?? "open"
        var iterator = args.dropFirst().makeIterator()
        var positional = false
        while let token = iterator.next() {
            if positional {
                self.args.append(token)
                continue
            }
            switch token {
            case "--": positional = true
            case "--json": json = true
            case "--remove" where command == "set" && (self.args == ["openai-key"] || self.args == ["gemini-key"]):
                self.args.append(token)
            case "--paste", "--no-paste": options["paste"] = token == "--paste" ? "yes" : "no"
            case "--preview", "--reset", "--verify": options[String(token.dropFirst(2))] = "yes"
            case "--mode", "--backend", "--language", "--limit", "--phase", "--message", "--intensity", "--inset",
                "--corner", "--border-scale", "--orbit-speed", "--fade-ms", "--timeout", "--idle-timeout", "--period":
                if token == "--period", options["period"] != nil { throw VoxError("Specify --period only once.") }
                guard let value = iterator.next() else { throw VoxError("Missing value for \(token).") }
                options[String(token.dropFirst(2))] = value
            default:
                if token.hasPrefix("--") { throw VoxError("Unknown option \(token).") }
                self.args.append(token)
            }
        }
    }

    static func keyValue(_ argument: String, read: () -> String? = { readLine() }) throws -> String {
        if argument == "--remove" { return "" }
        guard let value = argument == "-" ? read() : argument, !value.trimmed.isEmpty else {
            throw VoxError("No API key supplied. Use --remove to delete a stored key.")
        }
        return value.trimmed
    }

    static func encoded<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
    static func stringify(_ value: Any) throws -> String {
        String(
            decoding: try JSONSerialization.data(
                withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
    func emit(_ value: @autoclosure () throws -> Any, _ display: @autoclosure () -> String) throws {
        print(try json ? Self.stringify(value()) : display())
    }

    static func overrides(_ options: [String: String], config: Config) throws -> Config {
        var c = config
        for key in ["language", "mode", "backend"] {
            if let value = options[key] { try c.set(key == "backend" ? "post" : key, value) }
        }
        return c
    }

    static func login(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled && service.status != .enabled {
            try service.register()
        } else if !enabled && [.enabled, .requiresApproval].contains(service.status) {
            try service.unregister()
        }
    }

    func remote() async throws -> JSON {
        let body: JSON = ["command": command, "options": options]
        let timeout = ["start", "toggle"].contains(command) ? 120 : command == "worker" ? 45 : 8
        if let result = try IPC.request(body, timeout: timeout) { return result }
        if command == "cancel" { return ["ok": true, "cancelled": true] }
        if command == "stop" { throw VoxError("No recording is active.") }
        let app = Process()
        app.executableURL = Bundle.main.executableURL
        app.arguments = ["--background"]
        app.standardInput = FileHandle.nullDevice
        app.standardOutput = FileHandle.nullDevice
        app.standardError = FileHandle.nullDevice
        try app.run()
        for _ in 0..<120 {
            try await Task.sleep(for: .milliseconds(50))
            if let result = try IPC.request(body, timeout: timeout) { return result }
        }
        throw VoxError("Could not start Vox. Launch Vox.app once and try again.")
    }

    @MainActor func run() async throws {
        let store = Store.main
        var c = try store.config()
        switch command {
        case "-h", "--help", "help": print(Self.help)
        case "-v", "--version":
            let invocation = URL(filePath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            let app = invocation.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let versionKey = "CFBundleShortVersionString"
            let version =
                Bundle.main.object(forInfoDictionaryKey: versionKey) as? String
                ?? (app.pathExtension == "app"
                    ? Bundle(url: app)?.object(forInfoDictionaryKey: versionKey) as? String : nil)
            print("Vox for Mac " + (version ?? "development build"))
        case "probe":
            guard args.count == 1, let provider = args.first, ["openai", "gemini"].contains(provider) else {
                throw VoxError("Use vox probe openai|gemini [--verify].")
            }
            let service = WebService(config: c)
            let probe = try await ModelProbe.discover(provider, using: service)
            if options["verify"] == "yes" {
                let result = try await probe.verify(using: service)
                try emit(
                    ["verified": result.models, "tested": result.tested, "unavailable": result.unavailable] as JSON,
                    "Verified \(result.models.count)/\(result.tested) · Unavailable \(result.unavailable)\n"
                        + result.models.joined(separator: "\n"))
            } else {
                try emit(
                    ["candidates": probe.candidates, "requestLimit": probe.requestLimit] as JSON,
                    "Untested candidates · up to \(probe.requestLimit) requests with --verify\n"
                        + probe.candidates.joined(separator: "\n"))
            }
        case "status":
            let live = try IPC.request(["command": "status"])
            var status = try Self.encoded(c) as! JSON
            for key in ["customSttCommand", "modes", "vocabularyTerms", "replacements", "openaiBaseUrl"] {
                status.removeValue(forKey: key)
            }
            status["activeModeName"] = c.mode.name
            status["pttKeyMode"] = (c.pttKeyMode ?? .hold).rawValue
            status["pttKey2Mode"] = (c.pttKey2Mode ?? .hold).rawValue
            status["toggleHotkeyMode"] = (c.toggleHotkeyMode ?? .toggle).rawValue
            status["openaiKeyConfigured"] = Keys.configured("openai")
            status["geminiKeyConfigured"] = Keys.configured("gemini")
            status["guiRunning"] = live != nil
            status["recording"] = false
            status["warmWorkerRunning"] = false
            status["historyCount"] = try store.history(limit: 0).count
            status.merge(live ?? [:]) { $1 }
            try emit(
                status,
                "\(live?.string("phase") ?? "Idle") · \(c.mode.name) · \(c.language) · \(c.transcriptionBackend) → \(c.postProcessBackend)"
            )
        case "set":
            guard args.count >= 2 else { throw VoxError("Use vox set <key> <value>.") }
            let key = args[0]
            let value = args.dropFirst().joined(separator: " ")
            if ["openai-key", "gemini-key"].contains(key) {
                try Keys.save(String(key.dropLast(4)), Self.keyValue(value))
            } else {
                try store.configure {
                    try $0.set(key, value)
                    if ["ptt-key", "ptt-key-2", "toggle-hotkey", "open-hotkey"].contains(key) {
                        try $0.validateShortcuts()
                    }
                    if key == "launch-at-startup" { try Self.login($0.launchAtStartup) }
                }
            }
            _ = try IPC.request(["command": "reload", "setting": key])
            try emit(["ok": true, "key": key], "Updated \(key)")
        case "history":
            guard let limit = Int(options["limit"] ?? "20"), limit >= 0 else {
                throw VoxError("Invalid history limit.")
            }
            let items = try store.history(limit: limit).items
            try emit(
                Self.encoded(items),
                items.map { "\($0.timestamp)  \($0.modeName)  \($0.finalText)" }.joined(separator: "\n"))
        case "modes": try emit(Self.encoded(c.modes), c.modes.map { "\($0.id)\t\($0.name)" }.joined(separator: "\n"))
        case "usage":
            guard args.isEmpty, options.keys.allSatisfy({ $0 == "period" || $0 == "reset" }),
                let period = UsagePeriod(rawValue: options["period"] ?? "all")
            else { throw VoxError("Use vox usage [--period all|today|7d|30d] or vox usage --reset.") }
            if options["reset"] != nil {
                guard period == .all else {
                    throw VoxError("Reset clears all usage. Omit the period filter to reset.")
                }
                try store.record { $0.resetUsage() }
                _ = try IPC.request(["command": "reload"])
                try emit(["ok": true, "reset": true], "Usage reset")
                return
            }
            let report = try store.usageReport(period)
            let total = report.total
            let cost = report.cost
            let models = try report.models.map { row -> JSON in
                var result = try Self.encoded(row.usage) as! JSON
                result["backend"] = row.backendLabel
                result["cachedInputTokens"] = row.usage.cachedInputTokens ?? 0
                result["estimatedApiCostUsd"] = row.cost.usd
                result["costStatus"] = row.cost.status.rawValue
                result["costDisplay"] = row.cost.display
                result["costDetail"] = row.cost.detail
                result["unpricedRequests"] = row.cost.unpriced
                result["unpricedTokens"] = row.cost.unpricedTokens
                result["meteredRequests"] = row.cost.metered
                result["meteredPricedRequests"] = row.cost.priced
                result["nonMeteredRequests"] = row.cost.nonMetered
                return result
            }
            try emit(
                [
                    "models": models, "period": period.rawValue, "totalTokens": total.totalTokens,
                    "totalRequests": total.requests, "periodTruncated": report.periodTruncated,
                    "totalInputTokens": total.inputTokens, "totalOutputTokens": total.outputTokens,
                    "audioSeconds": total.audioSeconds,
                    "totalCachedInputTokens": total.cachedInputTokens ?? 0,
                    "estimatedApiCostUsd": cost.usd, "costStatus": cost.status.rawValue,
                    "costDisplay": cost.display, "costNote": cost.note,
                    "unpricedRequests": cost.unpriced, "unpricedTokens": cost.unpricedTokens,
                    "totalMeteredRequests": cost.metered, "totalMeteredPricedRequests": cost.priced,
                    "totalNonMeteredRequests": cost.nonMetered,
                ],
                ([
                    "\(total.totalTokens) tokens · \(total.requests) requests",
                    "Estimated metered API spend (USD): \(cost.display)", cost.note,
                ]
                    + report.models.map {
                        "\($0.usage.model) [\($0.backendLabel)]  \($0.usage.totalTokens) tokens  \($0.cost.display)"
                    }).filter { !$0.isEmpty }.joined(separator: "\n"))
        case "transcribe", "process":
            guard !args.isEmpty else { throw VoxError("Supply a file or text. See vox help.") }
            c = try Self.overrides(options, config: c)
            let input: Input
            let value = args.joined(separator: " ")
            if command == "process" {
                if c.postProcessBackend == "none", options["backend"] == nil { c.postProcessBackend = "agy" }
                input = .text(
                    value == "-"
                        ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : value)
            } else {
                input = .audio(URL(filePath: value).absoluteURL)
            }
            let target = NSWorkspace.shared.frontmostApplication
            let entry = try await Pipeline(useWorker: true).run(input, config: c)
            _ = try await store.append(entry)
            _ = try? IPC.request(["command": "reload"])
            guard entry.ok else { throw VoxError(entry.error) }
            var result = try Self.encoded(entry) as! JSON
            if options["paste"] == "yes" {
                let outcome = try await Delivery.send(entry.finalText, to: target)
                result["delivery"] = outcome.rawValue
                if !json && outcome != .pasteSent {
                    FileHandle.standardError.write(Data((outcome.message.localized + "\n").utf8))
                }
            }
            result["ok"] = true
            try emit(result, entry.finalText)
        case "toggle", "start", "stop", "cancel", "worker", "glow", "test-shortcuts":
            let result = try await remote()
            guard result["ok"] as? Bool == true else { throw VoxError(result.string("error")) }
            try emit(result, result["phase"] as? String ?? "OK")
        default: throw VoxError("Unknown command \(command). See vox help.")
        }
    }
}

@main
enum VoxMain {
    @MainActor static func main() async {
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        let first = args.first ?? "open"
        if first == "open" || first == "--background" || first.hasPrefix("-psn") || first.hasPrefix("-NS")
            || first == "-AppleLanguages"
        {
            let background =
                first == "--background"
                || NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?
                    .enumCodeValue == keyAELaunchedAsLogInItem
            if (try? IPC.request(["command": background ? "status" : "open"])) != nil { return }
            Desktop.run(background: background)
            return
        }
        do {
            try await CLI(args).run()
            await AgyWorker.shared.close()
        } catch {
            if args.contains("--json") {
                print(
                    (try? CLI.stringify(["ok": false, "error": Diagnostic.redact(error.localizedDescription)])) ?? "{}")
            } else {
                FileHandle.standardError.write(Data((Diagnostic.redact(error.localizedDescription) + "\n").utf8))
            }
            await AgyWorker.shared.close()
            exit(1)
        }
    }
}
