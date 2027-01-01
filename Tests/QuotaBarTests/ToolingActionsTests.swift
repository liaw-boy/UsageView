import Foundation
import XCTest
@testable import QuotaBarCore

/// Records every command instead of running it, so tests never touch the real CLIs.
final class FakeRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(tool: String, args: [String])] = []
    private(set) var stdin: Data?
    var onRun: (([String]) -> Void)?
    var result = CommandResult(status: 0, output: "ok")

    func run(_ tool: String, _ args: [String], stdin: Data?, timeout: TimeInterval) async -> CommandResult {
        lock.withLock { calls.append((tool, args)); self.stdin = stdin }
        onRun?(args)
        return result
    }
}

final class ToolingActionsTests: XCTestCase {
    override class func setUp() { AppLanguage.isEnglish = false } // the expected texts are the Chinese ones

    private var home: URL!
    private var runner: FakeRunner!
    private var actions: ToolingActions!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("acts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        runner = FakeRunner()
        actions = ToolingActions(home: home, env: [:], runner: runner)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func write(_ relative: String, _ text: String) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func item(_ tool: ToolID, _ kind: ToolingKind, name: String, location: String? = nil,
                      status: ToolingStatus = .enabled, shared: [ToolID] = [], spec: String? = nil) -> ToolingItem {
        ToolingItem(tool: tool, kind: kind, name: name, detail: "", location: location,
                    status: status, sharedWith: shared, spec: spec)
    }

    // MARK: - Validation

    func testNameValidationRejectsInjectionAndPathTricks() {
        for bad in ["", "a b", "../evil", "a;rm -rf /", "-flag", "a$(whoami)", "a/b", String(repeating: "x", count: 65)] {
            XCTAssertThrowsError(try ToolingActions.validateName(bad), bad)
        }
        XCTAssertNoThrow(try ToolingActions.validateName("my-server_1.2@mkt"))
    }

    func testURLValidationRequiresHTTPSExceptLocalhost() {
        XCTAssertThrowsError(try ToolingActions.validateURL("http://evil.com/mcp"))
        XCTAssertThrowsError(try ToolingActions.validateURL("file:///etc/passwd"))
        XCTAssertThrowsError(try ToolingActions.validateURL("notaurl"))
        XCTAssertNoThrow(try ToolingActions.validateURL("https://example.com/mcp"))
        XCTAssertNoThrow(try ToolingActions.validateURL("http://localhost:3000/mcp"))
    }

    func testMalformedHeaderOrEnvLinesAreReportedInsteadOfDropped() throws {
        XCTAssertEqual(try ToolingActions.parsePairs("Authorization: Bearer a:b\n\n X-Team : demo ", separator: ":"),
                       ["Authorization": "Bearer a:b", "X-Team": "demo"])
        XCTAssertEqual(try ToolingActions.parsePairs("API_KEY=abc==", separator: "="), ["API_KEY": "abc=="])
        XCTAssertEqual(try ToolingActions.parsePairs(" \n", separator: "="), [:])
        for bad in ["A=1\nAPI_KEY fake-token", "=fake-token", "API_KEY="] {
            XCTAssertThrowsError(try ToolingActions.parsePairs(bad, separator: "="), bad) {
                XCTAssertFalse($0.localizedDescription.contains("fake-token"))
            }
        }
    }

    func testCommandSplittingRejectsLeadingFlag() {
        XCTAssertThrowsError(try ToolingActions.splitCommand("--help"))
        XCTAssertEqual(try ToolingActions.splitCommand(" npx  -y pkg "), ["npx", "-y", "pkg"])
    }

    func testRemovesOpenCodeMCPWhoseNameContainsADot() async throws {
        let file = try write(".config/opencode/opencode.json", #"{"mcp":{"servers":{"demo.v2":{"type":"local"},"keep":{}}}}"#)
        let found = try XCTUnwrap(ToolingScanner.scan(home: home, env: [:]).items(for: .opencode, kind: .mcp).first { $0.name == "demo.v2" })
        _ = try await actions.remove(found)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"mcp":{"servers":{"keep":{}}}}"#)
    }

    // MARK: - Removal policy

    func testOnlyItemsInsideKnownFoldersCanBeTrashed() {
        let inside = home.appendingPathComponent(".claude/skills/demo").path
        let outside = home.appendingPathComponent("Documents/demo").path
        let nested = home.appendingPathComponent(".claude/skills/a/b").path
        XCTAssertEqual(actions.removalMethod(for: item(.claudeCode, .skill, name: "demo", location: inside)), .trash)
        XCTAssertNil(actions.removalMethod(for: item(.claudeCode, .skill, name: "demo", location: outside)))
        XCTAssertNil(actions.removalMethod(for: item(.claudeCode, .skill, name: "demo", location: nested)))
        XCTAssertNil(actions.removalMethod(for: item(.claudeCode, .skill, name: "demo", location: nil)))
    }

    func testRemovalMethodPerKind() {
        XCTAssertEqual(actions.removalMethod(for: item(.opencode, .plugin, name: "p", spec: "pkg")),
                       .cli("opencode plugin remove pkg"))
        XCTAssertEqual(actions.removalMethod(for: item(.opencode, .plugin, name: "auto.js",
                                                       location: home.appendingPathComponent(".config/opencode/plugins/auto.js").path)),
                       .trash)
        XCTAssertEqual(actions.removalMethod(for: item(.opencode, .mcp, name: "m")), .editOpenCodeConfig)
        XCTAssertEqual(actions.removalMethod(for: item(.claudeCode, .mcp, name: "m")),
                       .cli("claude mcp remove --scope user m"))
        XCTAssertNil(actions.removalMethod(for: item(.codex, .mcp, name: "m")))
        var sourced = item(.claudeCode, .mcp, name: "m")
        sourced.source = "專案 · demo"
        XCTAssertNil(actions.removalMethod(for: sourced), "project MCP must never hit `claude mcp remove --scope user`")
        var bundled = item(.claudeCode, .plugin, name: "p@m")
        bundled.source = "Plugin · p"
        XCTAssertFalse(actions.canToggle(bundled))
    }

    func testRemovingUnsupportedItemThrowsAndRunsNothing() async {
        await XCTAssertThrowsErrorAsync(try await actions.remove(item(.codex, .mcp, name: "m")))
        XCTAssertTrue(runner.calls.isEmpty)
    }

    // MARK: - opencode.json editing

    func testRemovingOpenCodeMCPBacksUpAndKeepsCommentsAndSiblings() throws {
        let file = try write(".config/opencode/opencode.jsonc", """
        {
          // my servers
          "mcp": { "servers": { "keep": { "type": "local" }, "drop": { "type": "remote" } } },
          "model": "anthropic/x"
        }
        """)
        let item = ToolingItem(tool: .opencode, kind: .mcp, name: "drop", detail: "remote · e.com",
                               location: file.path, status: .enabled, sharedWith: [], spec: "mcp.servers.drop")
        let acts = actions!
        let result = try awaitValue { try await acts.remove(item) }
        XCTAssertTrue(result.contains("drop"))

        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("// my servers"))
        XCTAssertFalse(text.contains("\"drop\""))
        let servers = (JSONCText.object(text)?["mcp"] as? [String: Any])?["servers"] as? [String: Any]
        XCTAssertEqual(servers?.keys.sorted(), ["keep"])

        let backups = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            .filter { $0.contains("usageview-bak") }
        XCTAssertEqual(backups.count, 1)
    }

    func testRemovingMissingOpenCodeMCPFailsWithoutWriting() throws {
        let file = try write(".config/opencode/opencode.json", #"{"mcp":{"servers":{"keep":{}}}}"#)
        let before = try Data(contentsOf: file)
        XCTAssertThrowsError(try actions.removeConfigKey(path: ["mcp", "servers", "nope"], in: file))
        XCTAssertEqual(before, try Data(contentsOf: file))
    }

    func testRemovingOpenCodeMCPRefusesFilesThatAreNotOpenCodeConfig() throws {
        let other = try write("notes/settings.json", #"{"mcp":{"servers":{"drop":{}}}}"#)
        let item = ToolingItem(tool: .opencode, kind: .mcp, name: "drop", detail: "remote · e.com",
                               location: other.path, status: .enabled, sharedWith: [], spec: "mcp.servers.drop")
        let acts = actions!
        XCTAssertThrowsError(try awaitValue { try await acts.remove(item) })
        XCTAssertTrue(try String(contentsOf: other, encoding: .utf8).contains("drop"))
    }

    func testConfigEditKeepsRestrictivePermissionsOnFileAndBackup() throws {
        let file = try write(".config/opencode/opencode.json", #"{"mcp":{"servers":{"a":{},"b":{}}}}"#)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try actions.removeConfigKey(path: ["mcp", "servers", "a"], in: file)

        func mode(_ u: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) ?? 0 }
        XCTAssertEqual(try mode(file), 0o600)
        let backup = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            .first { $0.contains("usageview-bak") }
        XCTAssertEqual(try mode(file.deletingLastPathComponent().appendingPathComponent(backup ?? "")), 0o600)
    }

    func testConfigEditFollowsALinkAndKeepsItsTargetPrivate() throws {
        let fm = FileManager.default
        let target = try write("dotfiles/opencode.json", #"{"mcp":{"servers":{"a":{},"b":{}}}}"#)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let folder = home.appendingPathComponent(".config/opencode"), link = folder.appendingPathComponent("opencode.json")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        try actions.removeConfigKey(path: ["mcp", "servers", "a"], in: link)

        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), #"{"mcp":{"servers":{"b":{}}}}"#)
        XCTAssertEqual(try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: folder.path).contains { $0.contains("usageview-bak") })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path), ["opencode.json"], "no backup in the target's folder")
    }

    func testRemovingAnOpenCodePluginWithADashSpecIsRejected() async {
        let bad = item(.opencode, .plugin, name: "p", spec: "--force")
        do {
            _ = try await actions.remove(bad)
            XCTFail("expected a validation error")
        } catch {}
    }

    // MARK: - CLI argument building

    func testOpenCodeSecretsGoToTheConfigFileNotTheArguments() async throws {
        let file = home.appendingPathComponent(".config/opencode/opencode.jsonc")
        try write(".config/opencode/opencode.jsonc", "{}")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        runner.onRun = { args in // what `opencode mcp add` does
            let value = args[args.firstIndex(of: "--header")! + 1].split(separator: "=")[1]
            try? Data("{ // keep\n \"Authorization\": \"\(value)\" }".utf8).write(to: file)
        }
        let secret = #"Bearer "x"\y {file:~/.tok/x}"#
        try await actions.addMCP(name: "srv", spec: .remote(url: "https://e.com/mcp", headers: ["Authorization": secret]), for: .opencode)
        let args = try XCTUnwrap(runner.calls.first).args
        XCTAssertEqual(args.prefix(6), ["mcp", "add", "--global", "--url", "https://e.com/mcp", "--header"])
        XCTAssertEqual(args.last, "srv")
        XCTAssertFalse(args.joined().contains("Bearer"))
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(JSONCText.object(text)?["Authorization"] as? String, secret)
        XCTAssertTrue(text.contains("// keep"))
        XCTAssertTrue(text.contains("{file:~/.tok/x}"), "OpenCode does not resolve escaped slashes")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    func testOpenCodeSecretsAreStoredInACustomFolderEvenWhenTheCommandFails() async throws {
        let file = home.appendingPathComponent("custom/opencode.json")
        try write("custom/opencode.json", "{}")
        runner.onRun = { args in
            let value = args[args.firstIndex(of: "--env")! + 1].split(separator: "=")[1]
            try? Data("{\"K\": \"\(value)\"}".utf8).write(to: file)
        }
        runner.result = CommandResult(status: 15, output: "timeout")
        actions = ToolingActions(home: home, env: ["OPENCODE_CONFIG_DIR": file.deletingLastPathComponent().path], runner: runner)
        await XCTAssertThrowsErrorAsync(try await actions.addMCP(name: "srv", spec: .local(command: "npx", env: ["K": "v"]), for: .opencode)) {
            XCTAssertEqual(($0 as? ToolingActionError)?.errorDescription, "timeout")
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"K": "v"}"#)
    }

    func testOpenCodeReportsSecretsItCouldNotStore() async {
        await XCTAssertThrowsErrorAsync(try await actions.addMCP(name: "srv", spec: .local(command: "npx", env: ["K": "v"]), for: .opencode))
    }

    func testClaudeGetsTheServerOnStdin() async throws {
        try await actions.addMCP(name: "srv", spec: .local(command: "npx -y pkg", env: ["K": "s3cret"]), for: .claudeCode)
        XCTAssertEqual(runner.calls.first?.args, ["mcp", "add-json", "srv", "-", "--scope", "user"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(runner.stdin)) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "stdio")
        XCTAssertEqual(json["command"] as? String, "npx")
        XCTAssertEqual(json["args"] as? [String], ["-y", "pkg"])
        XCTAssertEqual(json["env"] as? [String: String], ["K": "s3cret"])
    }

    func testClaudeGetsRemoteHeadersOnStdin() async throws {
        try await actions.addMCP(name: "srv", spec: .remote(url: "https://e.com/mcp", headers: ["Authorization": "Bearer s3cret"]), for: .claudeCode)
        XCTAssertEqual(runner.calls.first?.args, ["mcp", "add-json", "srv", "-", "--scope", "user"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(runner.stdin)) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "http")
        XCTAssertEqual(json["url"] as? String, "https://e.com/mcp")
        XCTAssertEqual(json["headers"] as? [String: String], ["Authorization": "Bearer s3cret"])
    }

    func testClaudeFailureWithoutOutputShowsTheExitCode() async {
        runner.result = CommandResult(status: 15, output: "")
        await XCTAssertThrowsErrorAsync(try await actions.addMCP(name: "srv", spec: .local(command: "npx", env: [:]), for: .claudeCode)) {
            XCTAssertEqual(($0 as? ToolingActionError)?.errorDescription, "指令失敗（代碼 15）")
        }
    }

    func testRunnerPassesStdinAndSurvivesAChildThatIgnoresIt() async {
        let input = Data(repeating: 97, count: 16 * 1024)
        let echoed = await ShellCommandRunner().run("wc", ["-c"], stdin: input, timeout: 10)
        XCTAssertEqual(echoed.output, "16384")
        let ignored = await ShellCommandRunner().run("uname", [], stdin: input, timeout: 10)
        XCTAssertEqual(ignored.output, "Darwin")
        let tooLong = await ShellCommandRunner().run("wc", ["-c"], stdin: input + input, timeout: 10)
        XCTAssertFalse(tooLong.succeeded)
    }

    func testInvalidInputNeverReachesTheCLI() async {
        await XCTAssertThrowsErrorAsync(try await actions.addMCP(name: "bad name", spec: .remote(url: "https://e.com", headers: [:]), for: .opencode))
        await XCTAssertThrowsErrorAsync(try await actions.addMCP(name: "ok", spec: .remote(url: "http://evil.com", headers: [:]), for: .opencode))
        await XCTAssertThrowsErrorAsync(try await actions.addPlugin("--version", for: .opencode))
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testFailedCommandSurfacesItsOutput() async {
        runner.result = CommandResult(status: 1, output: "boom")
        await XCTAssertThrowsErrorAsync(try await actions.addPlugin("pkg", for: .opencode)) { error in
            XCTAssertEqual((error as? ToolingActionError)?.errorDescription, "boom")
        }
    }

    // MARK: - Skills

    func testInstallSkillRequiresSkillFileAndNeverOverwrites() throws {
        let src = home.appendingPathComponent("src/demo")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        XCTAssertThrowsError(try actions.installSkill(from: src, for: .opencode))

        try "---\nname: demo\n---".write(to: src.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        _ = try actions.installSkill(from: src, for: .opencode)
        let dest = home.appendingPathComponent(".config/opencode/skills/demo/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))

        XCTAssertThrowsError(try actions.installSkill(from: src, for: .opencode)) { error in
            guard case .alreadyExists = error as? ToolingActionError else { return XCTFail("expected alreadyExists") }
        }
    }

    // MARK: - Toggle / authorize gating

    func testToggleAndAuthorizeOnlyWhereSupported() async {
        XCTAssertTrue(actions.canToggle(item(.claudeCode, .plugin, name: "p@m")))
        XCTAssertFalse(actions.canToggle(item(.opencode, .plugin, name: "p")))
        await XCTAssertThrowsErrorAsync(try await actions.setEnabled(item(.opencode, .plugin, name: "p"), enabled: false))

        let remote = ToolingItem(tool: .opencode, kind: .mcp, name: "m", detail: "remote · e.com",
                                 location: nil, status: .enabled, sharedWith: [])
        XCTAssertTrue(actions.canAuthorize(remote))
        XCTAssertThrowsError(try actions.authorize(item(.claudeCode, .mcp, name: "m")) { _ in true })
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testAuthorizeHandsAnInteractiveCommandToTheTerminal() throws {
        let remote = ToolingItem(tool: .opencode, kind: .mcp, name: "sentry", detail: "remote · e.com",
                                 location: nil, status: .enabled, sharedWith: [])
        var received: String?
        _ = try actions.authorize(remote) { received = $0; return true }
        XCTAssertEqual(received, "opencode mcp auth sentry")
        XCTAssertTrue(runner.calls.isEmpty, "OAuth must not be captured in a pipe")

        XCTAssertThrowsError(try actions.authorize(remote) { _ in false })
    }
}

/// Bridges an async call into a synchronous test body.
func awaitValue<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
    let box = UnsafeResultBox<T>()
    let sem = DispatchSemaphore(value: 0)
    // do/catch instead of `Result { try await … }`, which needs a newer compiler than CI's Swift 6.1.
    Task {
        do { box.store(.success(try await work())) } catch { box.store(.failure(error)) }
        sem.signal()
    }
    sem.wait()
    return try box.get()
}

final class UnsafeResultBox<T: Sendable>: @unchecked Sendable {
    private var result: Result<T, Error>?
    func store(_ r: Result<T, Error>) { result = r }
    func get() throws -> T {
        guard let result else { throw ToolingActionError.failed("no result") }
        return try result.get()
    }
}

func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T,
                                  _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
                                  _ handler: (Error) -> Void = { _ in }) async {
    do {
        _ = try await expression()
        XCTFail(message.isEmpty ? "expected an error" : message, file: file, line: line)
    } catch {
        handler(error)
    }
}
