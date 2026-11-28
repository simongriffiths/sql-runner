import AppKit
import Foundation
import Testing
@testable import RoadSecretsCore

@Suite struct ApiKeyTests {
    let key = "road/shared/dev/apikey/OPENAI"
    let service = "road/shared/dev/apikey"

    @Test func addImportsFromStandardInputAndPrintsTheKey() throws {
        let h = try Harness()
        h.terminal.stdin = "sk-test-0123456789\n"
        #expect(h.run("add --app shared --env dev --kind apikey --name OPENAI --note OpenAI-road-dev") == 0, "\(h.err)")
        #expect(h.out == [key])
        #expect(try h.store.read(service: service, account: "OPENAI") == "sk-test-0123456789")
        let attrs = try #require(try h.store.attributes(service: service, account: "OPENAI"))
        let meta = try #require(Meta.decode(ApiKeyMeta.self, attrs.generic))
        #expect(meta.note == "OpenAI-road-dev")
        #expect(!String(decoding: attrs.generic ?? Data(), as: UTF8.self).contains("sk-test"))
        #expect(!h.printed.replacingOccurrences(of: key, with: "").contains("sk-test"))
        #expect(h.terminal.prompts == ["Paste value for road/shared/dev/apikey/OPENAI (input hidden): "])
        // Nothing but the store was touched.
        #expect(h.runner.calls.isEmpty)
    }

    @Test(arguments: [
        ("abc\n", "abc"),
        ("abc\r\n", "abc"),
        ("abc\n\n", "abc\n"),      // only one newline is removed
        ("  abc  ", "  abc  "),    // spaces are kept
        ("abc", "abc"),
    ])
    func removesExactlyOneTrailingNewline(_ input: String, _ stored: String) throws {
        let h = try Harness()
        h.terminal.stdin = input
        #expect(h.run("add --app shared --env dev --kind apikey --name K") == 0)
        #expect(try h.store.read(service: "road/shared/dev/apikey", account: "K") == stored)
        #expect(App.trimOneNewline(input) == stored)
    }

    @Test(arguments: [nil, "", "\n", "\r\n"] as [String?])
    func emptyInputExits2AndStoresNothing(_ input: String?) throws {
        let h = try Harness()
        h.terminal.stdin = input
        #expect(h.run("add --app shared --env dev --kind apikey --name K") == 2)
        #expect(h.store.items.isEmpty)
    }

    @Test func prodIsAllowedForApiKeysOnly() throws {
        let h = try Harness()
        h.terminal.stdin = "live-key"
        #expect(h.run("add --app road-blogger --env prod --kind apikey --name AUTH0_MGMT") == 0, "\(h.err)")
        #expect(try Key.parse("road/road-blogger/prod/apikey/AUTH0_MGMT").env == "prod")
        // Still refused for passwords, before anything is read.
        let reads = h.terminal.stdinReads
        #expect(h.run("add --app road-kit --env prod --kind principal --name ADMIN") == 6)
        #expect(h.run("add --app roadkitdb --env prod --kind db --name ADMIN --connection c --wallet /x --tns roadkitdb_high") == 6)
        #expect(h.terminal.stdinReads == reads)
        // The guard ignores apikey keys even when the name matches a prod schema.
        let atlas = Atlas.parse(databases: Harness.databases, environments: Harness.environments)
        try ProdGuard.check(key: try Key.parse("road/road-blogger/prod/apikey/ROAD_BLOGGER_FREE_DEV"),
                            db: nil, connections: [], atlas: atlas)
    }

    @Test func setReplacesTheValueAndKeepsTheNote() throws {
        let h = try Harness()
        h.terminal.stdin = "first"
        #expect(h.run("add --app shared --env dev --kind apikey --name OPENAI --note kept") == 0)
        h.terminal.stdin = "second\n"
        #expect(h.run("set \(key)") == 0, "\(h.err)")
        #expect(try h.store.read(service: service, account: "OPENAI") == "second")
        let meta = Meta.decode(ApiKeyMeta.self, try h.store.attributes(service: service, account: "OPENAI")?.generic)
        #expect(meta?.note == "kept")
        #expect(try h.store.read(service: "road-previous/shared/dev/apikey", account: "OPENAI") == nil)
        // Empty input leaves the old value.
        h.terminal.stdin = nil
        #expect(h.run("set \(key)") == 2)
        #expect(try h.store.read(service: service, account: "OPENAI") == "second")
        // set on a missing API key points to add.
        #expect(h.run("set road/shared/dev/apikey/MISSING") == 3)
        #expect(h.err.last?.contains("--kind apikey") == true)
    }

    @Test func checkAndSyncAreNoOps() throws {
        let h = try Harness()
        h.terminal.stdin = "v"
        #expect(h.run("add --app shared --env dev --kind apikey --name OPENAI") == 0)
        h.out = []
        #expect(h.run("check \(key)") == 0)
        #expect(h.run("sync \(key)") == 0)
        #expect(h.out == ["nothing to check for apikey", "nothing to sync for apikey"])
        #expect(h.runner.calls.isEmpty)
        #expect(h.run("check road/shared/dev/apikey/MISSING") == 3)
    }

    @Test func listGetCopyDeleteWorkAsForOtherKinds() throws {
        let h = try Harness()
        h.terminal.stdin = "value-1"
        #expect(h.run("add --app shared --env prod --kind apikey --name OPENAI") == 0)
        h.out = []
        #expect(h.run("list") == 0)
        let fields = try #require(h.out.first).split(separator: "\t", omittingEmptySubsequences: false)
        #expect(fields == ["road/shared/prod/apikey/OPENAI", "2026-11-18", "shared prod apikey OPENAI"])
        h.out = []
        #expect(h.run("get road/shared/prod/apikey/OPENAI") == 0)
        #expect(h.out == ["value-1"])
        #expect(h.run("copy road/shared/prod/apikey/OPENAI") == 0)
        #expect(h.clipboard == "value-1")
        #expect(h.run("delete road/shared/prod/apikey/OPENAI --yes") == 0)
        #expect(h.store.items.isEmpty)
    }

    @Test func refusesOptionsOfOtherKinds() throws {
        let h = try Harness()
        h.terminal.stdin = "v"
        for extra in ["--connection c", "--wallet /w", "--tns x_high", "--project /p", "--ords-url u", "--via-admin", "--yes"] {
            #expect(h.run("add --app shared --env dev --kind apikey --name K \(extra)") == 2)
        }
        #expect(h.run("add --app road-kit --env dev --kind principal --name ADMIN --note x") == 2)
        #expect(h.store.items.isEmpty)
        #expect(h.terminal.stdinReads == 0)
        h.terminal.stdin = "v"
        #expect(h.run("add --app shared --env dev --kind apikey --name K") == 0)
        #expect(h.run("set road/shared/dev/apikey/K --yes") == 2)
        #expect(h.run("set road/shared/dev/apikey/K --project /p") == 2)
    }

    @Test func errorMessagesNeverShowTheValue() {
        var printed: [String] = []
        let failing = App(Dependencies(
            store: MemoryStore(), runner: FakeRunner(), terminal: FakeTerminal(), login: FakeLogin(),
            generator: PasswordGenerator(), environment: [:], home: URL(fileURLWithPath: "/"),
            currentDirectory: URL(fileURLWithPath: "/"), now: { Date() }, out: { printed.append($0) },
            err: { printed.append($0) }, copyToClipboard: { _ in true }, isLocalEnvIgnored: { _ in true }))
        failing.handledValues = ["sk-secret-value"]
        _ = failing.main(["get", "road/shared/dev/apikey/sk-secret-value"])   // lowercase NAME: message quotes the key
        #expect(!printed.isEmpty)
        #expect(!printed.joined().contains("sk-secret-value"))
    }
}

@Suite struct ClipboardTests {
    @Test func copyMarksTheItemConcealed() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("road-secrets-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        #expect(Clipboard.write("Brave.Otter.042", to: board))
        #expect(board.string(forType: .string) == "Brave.Otter.042")
        #expect(board.types?.contains(Clipboard.concealedType) == true)
        #expect(Clipboard.concealedType.rawValue == "org.nspasteboard.ConcealedType")
        #expect(board.pasteboardItems?.count == 1)
    }
}

@Suite struct ListFormatTests {
    /// ClipGrid parses list: key TAB date TAB label, one line per entry, for every kind.
    @Test func everyKindListsAsThreeTabSeparatedFields() throws {
        let h = try Harness()
        for (service, account) in [("road/road-kit/dev/principal", "ADMIN"), ("road/roadkitdb/dev/db", "ADMIN"),
                                   ("road/shared/prod/apikey", "OPENAI")] {
            try h.store.write(service: service, account: account, password: "x", label: "ignored",
                              comment: "set 2026-11-28", generic: nil)
        }
        #expect(h.run("list") == 0)
        #expect(h.out == [
            "road/road-kit/dev/principal/ADMIN\t2026-11-28\troad-kit dev principal ADMIN",
            "road/roadkitdb/dev/db/ADMIN\t2026-11-28\troadkitdb dev db ADMIN",
            "road/shared/prod/apikey/OPENAI\t2026-11-28\tshared prod apikey OPENAI",
        ])
        for line in h.out {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            #expect(fields.count == 3)
            #expect((try? Key.parse(String(fields[0]))) != nil)
        }
    }
}

@Suite struct VersionTests {
    @Test func formatsWithAndWithoutABuildStamp() throws {
        #expect(Version.line(BuildStamp(commit: "d5cb8ee", date: "2026-11-28T23:20Z"))
                == "road-secrets \(Version.semver) (d5cb8ee, built 2026-11-28T23:20Z)")
        #expect(Version.line(BuildStamp(commit: "d5cb8ee-dirty", date: "2026-11-28T23:20Z"))
                == "road-secrets \(Version.semver) (d5cb8ee-dirty, built 2026-11-28T23:20Z)")
        #expect(Version.line(nil) == "road-secrets \(Version.semver) (unknown commit, dev build)")
        let parts = Version.semver.split(separator: ".")
        #expect(parts.count == 3 && parts.allSatisfy { Int($0) != nil })
    }

    @Test(arguments: ["version", "--version"])
    func printsOneLineToStandardOutput(_ command: String) throws {
        let h = try Harness()
        let app = h.app()
        app.build = BuildStamp(commit: "abc1234", date: "2026-11-28T23:20Z")
        #expect(app.main([command]) == 0)
        #expect(h.out == ["road-secrets \(Version.semver) (abc1234, built 2026-11-28T23:20Z)"])
        #expect(h.err.isEmpty)
        #expect(app.main([command, "extra"]) == 2)
    }
}
