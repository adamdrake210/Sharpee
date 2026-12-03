import Foundation
import EditorCore

/// The agent API (AI-002, AI-007): lets AI agents edit the open project while the app runs
/// (AI-008). One local server offers it two ways:
///
/// - **MCP** at `http://127.0.0.1:<port>/mcp` (the "streamable HTTP" transport: JSON-RPC
///   messages POSTed, answered with JSON). Claude Code connects with
///   `claude mcp add --transport http video-editor <url> --header "Authorization: Bearer <token>"`.
/// - **REST** under `/api`: `GET /api` lists the tools, `GET /api/overview`, `/api/transcript`,
///   `/api/library` read, and `POST /api/tools/<name>` runs any tool with a JSON body.
///
/// Both run the same `AgentTools`, so they can do exactly the same things. Every request
/// needs the token (Settings ▸ Agent API), and only programs on this Mac can connect.
@MainActor
@Observable
final class AgentServer {
    static let shared = AgentServer()

    /// Why it isn't running (nil while it runs or is switched off).
    private(set) var problem: String?
    private(set) var isRunning = false
    @ObservationIgnored private var server: LocalServer?
    /// The app's state, to reach the open project.
    @ObservationIgnored weak var app: AppState?
    /// Names agents gave when connecting over MCP, per session id.
    @ObservationIgnored private var clientNames: [String: String] = [:]

    // MARK: Settings (in the app's preferences; `-AgentPort` / `-AgentToken` override them for tests)

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "AgentAPIEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "AgentAPIEnabled") }
    }
    static var port: UInt16 {
        get { UInt16(UserDefaults.standard.integer(forKey: "AgentPort")).nonZero ?? 47800 }
        set { UserDefaults.standard.set(Int(newValue), forKey: "AgentPort") }
    }
    /// A random secret made on first use. Agents send it as `Authorization: Bearer <token>`.
    static var token: String {
        if let t = UserDefaults.standard.string(forKey: "AgentToken"), !t.isEmpty { return t }
        let t = (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        UserDefaults.standard.set(t, forKey: "AgentToken")
        return t
    }
    static func newToken() { UserDefaults.standard.removeObject(forKey: "AgentToken"); _ = token }

    static var mcpURL: String { "http://127.0.0.1:\(port)/mcp" }
    /// The command that connects Claude Code (shown in Settings to copy).
    static var claudeCommand: String {
        "claude mcp add --transport http video-editor \(mcpURL) --header \"Authorization: Bearer \(token)\""
    }

    // MARK: Starting and stopping

    func start() {
        stop()
        guard Self.enabled else { return }
        let server = LocalServer { request in
            await AgentServer.shared.handle(request)
        }
        do {
            try server.start(port: Self.port) { problem in
                Task { @MainActor in
                    AgentServer.shared.problem = problem
                    AgentServer.shared.isRunning = problem == nil
                }
            }
            self.server = server
        } catch {
            problem = "The agent API couldn't start: \(error.localizedDescription)"
        }
    }

    func stop() {
        server?.stop()
        server = nil
        isRunning = false
    }

    // MARK: Requests

    private func handle(_ request: LocalServer.Request) async -> LocalServer.Response {
        // Web pages can't use it: a browser sends an Origin header, and only local ones pass
        // (protects against DNS-rebinding tricks).
        if let origin = request.headers["origin"], !(origin.hasPrefix("http://127.0.0.1") || origin.hasPrefix("http://localhost")) {
            return .json(403, ["error": "Not allowed from a web page."])
        }
        let auth = request.headers["authorization"] ?? ""
        guard auth == "Bearer \(Self.token)" || request.headers["x-token"] == Self.token else {
            return .json(401, ["error": "Missing or wrong token. See Settings ▸ Agent API in the video editor."])
        }
        guard let session = app?.session else { return .json(500, ["error": "No project is open."]) }

        switch (request.method, request.path) {
        case ("POST", "/mcp"):
            return await mcp(request, session: session)
        case ("GET", "/mcp"), ("DELETE", "/mcp"):
            return LocalServer.Response(status: 405)          // no server-sent event stream
        case ("POST", "/api/shorts"):
            // SHORT-003: another tool asks for a Short from a brief; the app's assistant makes it.
            let body = (try? JSONSerialization.jsonObject(with: request.body.isEmpty ? Data("{}".utf8) : request.body)) as? [String: Any] ?? [:]
            return await makeShort(brief: body["brief"] as? String ?? "", maxSeconds: (body["max_seconds"] as? NSNumber)?.intValue ?? 60,
                                   session: session)
        case ("GET", "/api"):
            return .json(200, ["tools": AgentTools.tools.map { ["name": $0.name, "description": $0.description, "arguments": $0.schema] }])
        case ("GET", let path) where path.hasPrefix("/api/"):
            let name = ["overview": "get_overview", "transcript": "get_transcript", "library": "list_library"][String(path.dropFirst(5))]
            guard let name else { return .json(404, ["error": "Unknown path. GET /api lists what there is."]) }
            var args: [String: Any] = [:]
            for (k, v) in request.query { args[k] = Double(v).map { NSNumber(value: $0) } ?? v }
            return await rest(name, args, session: session, agent: request.headers["x-agent-name"] ?? "Agent")
        case ("POST", let path) where path.hasPrefix("/api/tools/"):
            let name = String(path.dropFirst("/api/tools/".count))
            let args = (try? JSONSerialization.jsonObject(with: request.body.isEmpty ? Data("{}".utf8) : request.body)) as? [String: Any]
            guard let args else { return .json(400, ["error": "The body must be a JSON object."]) }
            return await rest(name, args, session: session, agent: request.headers["x-agent-name"] ?? "Agent")
        default:
            return .json(404, ["error": "Unknown path. GET /api lists what there is; MCP is at /mcp."])
        }
    }

    /// Runs "New Short with AI" and waits for it to finish (up to 5 minutes).
    private func makeShort(brief: String, maxSeconds: Int, session: EditorSession) async -> LocalServer.Response {
        guard AssistantClient.testURL != nil || APIKeyStore.key != nil else {
            return .json(400, ["ok": false, "error": "No Anthropic API key in the video editor's Settings."])
        }
        guard !session.assistant.isRunning else { return .json(409, ["ok": false, "error": "The assistant is busy; try again shortly."]) }
        let before = Set(session.project.videos.map(\.id))
        session.makeShortWithAI(brief: brief, maxSeconds: max(10, min(180, maxSeconds)))
        for _ in 0..<600 where session.assistant.isRunning { try? await Task.sleep(for: .milliseconds(500)) }
        let made = session.project.videos.first { !before.contains($0.id) }
        var result: [String: Any] = ["ok": made != nil, "reply": session.assistant.reply ?? ""]
        if let made {
            result["short"] = made.name
            result["duration"] = NSDecimalNumber(string: String(format: "%.2f", ResolvedVideo(project: session.project, video: made).duration))
        }
        if let error = session.assistant.error { result["error"] = error }
        return .json(made != nil ? 200 : 500, result)
    }

    private func rest(_ name: String, _ args: [String: Any], session: EditorSession, agent: String) async -> LocalServer.Response {
        do {
            let result = try await AgentTools.run(name, args, session: session, agent: agent)
            return .json(200, ["ok": true, "result": result])
        } catch let failure as AgentTools.Failure {
            return .json(400, ["ok": false, "error": failure.message])
        } catch {
            return .json(500, ["ok": false, "error": error.localizedDescription])
        }
    }

    // MARK: MCP (JSON-RPC 2.0)

    private static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private func mcp(_ request: LocalServer.Request, session: EditorSession) async -> LocalServer.Response {
        guard let message = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
              let method = message["method"] as? String else {
            return .json(400, ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Not a JSON-RPC message"]])
        }
        // Notifications (no id) just get "accepted".
        guard let id = message["id"] else { return LocalServer.Response(status: 202) }
        let params = message["params"] as? [String: Any] ?? [:]
        let sessionID = request.headers["mcp-session-id"]

        func reply(_ result: Any, headers: [String: String] = [:]) -> LocalServer.Response {
            var r = LocalServer.Response.json(200, ["jsonrpc": "2.0", "id": id, "result": result])
            r.headers = headers
            return r
        }
        func fail(_ code: Int, _ text: String) -> LocalServer.Response {
            .json(200, ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]])
        }

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let newSession = UUID().uuidString
            let client = (params["clientInfo"] as? [String: Any])?["name"] as? String ?? "Agent"
            clientNames[newSession] = Self.displayName(client)
            return reply([
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "video-editor", "version": "1.0"],
                "instructions": Self.instructions,
            ], headers: ["Mcp-Session-Id": newSession])
        case "ping":
            return reply([String: Any]())
        case "tools/list":
            return reply(["tools": AgentTools.tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.schema] }])
        case "tools/call":
            guard let name = params["name"] as? String else { return fail(-32602, "Missing tool name") }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let agent = sessionID.flatMap { clientNames[$0] } ?? "Agent"
            do {
                let result = try await AgentTools.run(name, args, session: session, agent: agent)
                return reply(["content": [["type": "text", "text": Self.text(result)]], "isError": false])
            } catch let failure as AgentTools.Failure {
                return reply(["content": [["type": "text", "text": failure.message]], "isError": true])
            } catch {
                return reply(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return fail(-32601, "Unknown method \(method)")
        }
    }

    /// "claude-code" → "Claude Code" (shown in History and the toolbar).
    private static func displayName(_ client: String) -> String {
        client.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private static func text(_ result: Any) -> String {
        if let s = result as? String { return s }
        guard JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else { return "\(result)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// What an agent is told when it connects: how the editor works, plus the user's editing
    /// skills (AI-001), to read before the kind of edit each is for.
    static var instructions: String {
        let skills = SkillStore.shared.summary
        return basics + (skills.isEmpty ? "" : """


            The user has written editing skills: how they like particular kinds of edit done. Before \
            an edit a skill is for, call read_skill and follow it (the user's own words win over \
            general advice):
            \(skills)
            """)
    }

    private static let basics = """
        This edits the video project open in the user's video editor (a Descript-style editor for \
        talking-head videos). If the user gives you a project link (videoeditor://open?...) or a \
        project name, open it first with open_project (list_projects lists them all). Start with get_overview (the video, scenes, layers and selection) and, \
        when needed, get_transcript (the spoken words with times) and list_library (reusable media, \
        combos, title styles). Times are seconds on the edited timeline. Edits go straight into the \
        project; the user sees them at once and can undo your whole run with one ⌘Z. When the user \
        says "here" or "this", use the playhead or selection from get_overview.
        """
}

private extension UInt16 {
    var nonZero: UInt16? { self == 0 ? nil : self }
}

import SwiftUI

/// Settings ▸ Agent API: on/off, the port, and how to connect Claude Code (AI-007).
struct AgentAPISettings: View {
    @State private var enabled = AgentServer.enabled
    @State private var port = String(AgentServer.port)
    @State private var command = AgentServer.claudeCommand
    @State private var copied = false
    private let server = AgentServer.shared

    var body: some View {
        Section {
            Toggle("Let AI agents edit the open project", isOn: $enabled)
                .onChange(of: enabled) { AgentServer.enabled = enabled; server.start() }
            HStack {
                Text("Port")
                TextField("", text: $port).frame(width: 70).multilineTextAlignment(.trailing)
                    .onSubmit {
                        if let p = UInt16(port), p > 1023 { AgentServer.port = p; server.start(); command = AgentServer.claudeCommand }
                        port = String(AgentServer.port)
                    }
                Spacer()
                Text(server.problem ?? (server.isRunning ? "Running" : "Off"))
                    .font(.system(size: 11)).foregroundStyle(server.problem == nil ? Color.secondary : Color.red)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Connect Claude Code (run once in Terminal):").font(.system(size: 11))
                Text(command).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(3).foregroundStyle(.secondary)
                HStack {
                    Button(copied ? "Copied" : "Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    }
                    Button("New Token") { AgentServer.newToken(); command = AgentServer.claudeCommand; copied = false }
                        .help("Agents connected with the old token stop working until they're connected again")
                }
            }
        } header: {
            Text("Agent API")
        } footer: {
            Text("While the app is open, agents can read and edit the open project over MCP (\(AgentServer.mcpURL)) or REST (/api). Only programs on this Mac with the token can connect. Each agent run is one undo step, labelled in History.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
