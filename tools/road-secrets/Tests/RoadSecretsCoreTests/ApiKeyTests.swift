import AppKit
import Foundation
import Testing
@testable import RoadSecretsCore

@Suite struct ApiKeyTests {
    let key = "apikey/shared/OPENAI"
    let service = "road-secrets/apikey/shared"

    @Test func addImportsFromStandardInputAndPrintsTheKey() throws {
        let h = try Harness()
        h.terminal.stdin = "sk-test-0123456789\n"
        #expect(h.run("add --kind apikey --owner shared --name OPENAI --note OpenAI-road-dev") == 0, "\(h.err)")
        #expect(h.out == [key])
        #expect(try h.store.read(service: service, account: "OPENAI") == "sk-test-0123456789")
        let attrs = try #require(try h.store.attributes(service: service, account: "OPENAI"))
        let meta = try #require(Meta.decode(ApiKeyMeta.self, attrs.generic))
        #expect(meta.note == "OpenAI-road-dev")
        #expect(!String(decoding: attrs.generic ?? Data(), as: UTF8.self).contains("sk-test"))
        #expect(!h.printed.replacingOccurrences(of: key, with: "").contains("sk-test"))
        #expect(h.terminal.prompts == ["Paste value for OPENAI API key for shared (input hidden): "])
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
        #expect(h.run("add --kind apikey --owner shared --name K") == 0)
        #expect(try h.store.read(service: "road-secrets/apikey/shared", account: "K") == stored)
        #expect(App.trimOneNewline(input) == stored)
    }

    @Test(arguments: [nil, "", "\n", "\r\n"] as [String?])
    func emptyInputExits2AndStoresNothing(_ input: String?) throws {
        let h = try Harness()
        h.terminal.stdin = input
        #expect(h.run("add --kind apikey --owner shared --name K") == 2)
        #expect(h.store.items.isEmpty)
    }

    @Test func setReplacesTheValueAndKeepsTheNote() throws {
        let h = try Harness()
        h.terminal.stdin = "first"
        #expect(h.run("add --kind apikey --owner shared --name OPENAI --note kept") == 0)
        h.terminal.stdin = "second\n"
        #expect(h.run("set \(key)") == 0, "\(h.err)")
        #expect(try h.store.read(service: service, account: "OPENAI") == "second")
        let meta = Meta.decode(ApiKeyMeta.self, try h.store.attributes(service: service, account: "OPENAI")?.generic)
        #expect(meta?.note == "kept")
        #expect(try h.store.read(service: "road-secrets-previous/apikey/shared", account: "OPENAI") == nil)
        // Empty input leaves the old value.
        h.terminal.stdin = nil
        #expect(h.run("set \(key)") == 2)
        #expect(try h.store.read(service: service, account: "OPENAI") == "second")
        // set on a missing API key points to add.
        #expect(h.run("set apikey/shared/MISSING") == 3)
        #expect(h.err.last?.contains("--kind apikey") == true)
    }

    @Test func checkAndSyncAreNoOps() throws {
        let h = try Harness()
        h.terminal.stdin = "v"
        #expect(h.run("add --kind apikey --owner shared --name OPENAI") == 0)
        h.out = []
        #expect(h.run("check \(key)") == 0)
        #expect(h.run("sync \(key)") == 0)
        #expect(h.out == ["nothing to check for apikey", "nothing to sync for apikey"])
        #expect(h.runner.calls.isEmpty)
        #expect(h.run("check apikey/shared/MISSING") == 3)
    }

    @Test func listGetCopyDeleteWorkAsForOtherKinds() throws {
        let h = try Harness()
        h.terminal.stdin = "value-1"
        #expect(h.run("add --kind apikey --owner shared --name OPENAI") == 0)
        h.out = []
        #expect(h.run("list") == 0)
        let fields = try #require(h.out.first).split(separator: "\t", omittingEmptySubsequences: false)
        #expect(fields == ["apikey/shared/OPENAI", "2026-11-18", "OPENAI API key for shared"])
        h.out = []
        #expect(h.run("get apikey/shared/OPENAI") == 0)
        #expect(h.out == ["value-1"])
        #expect(h.run("copy apikey/shared/OPENAI") == 0)
        #expect(h.clipboard == "value-1")
        #expect(h.run("delete apikey/shared/OPENAI --yes") == 0)
        #expect(h.store.items.isEmpty)
    }

    @Test func refusesOptionsOfOtherKinds() throws {
        let h = try Harness()
        h.terminal.stdin = "v"
        for extra in ["--connection c", "--wallet /w", "--tns x_high", "--project /p", "--ords-url u", "--via-admin", "--yes",
                      "--db roadkitdb", "--app road-kit", "--env dev"] {
            #expect(h.run("add --kind apikey --owner shared --name K \(extra)") == 2)
        }
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev --note x") == 2)
        #expect(h.run("add --kind db --db roadkitdb --name ADMIN --note x") == 2)
        #expect(h.store.items.isEmpty)
        #expect(h.terminal.stdinReads == 0)
        h.terminal.stdin = "v"
        #expect(h.run("add --kind apikey --owner shared --name K") == 0)
        #expect(h.run("set apikey/shared/K --yes") == 2)
        #expect(h.run("set apikey/shared/K --project /p") == 2)
    }

    @Test func errorMessagesNeverShowTheValue() {
        var printed: [String] = []
        let failing = App(Dependencies(
            store: MemoryStore(), runner: FakeRunner(), terminal: FakeTerminal(), login: FakeLogin(),
            generator: PasswordGenerator(), environment: [:], home: URL(fileURLWithPath: "/"),
            currentDirectory: URL(fileURLWithPath: "/"), now: { Date() }, out: { printed.append($0) },
            err: { printed.append($0) }, copyToClipboard: { _ in true }, isLocalEnvIgnored: { _ in true }))
        failing.handledValues = ["sk-secret-value"]
        _ = failing.main(["get", "apikey/shared/sk-secret-value"])   // lowercase NAME: message quotes the key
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
        for (service, account) in [("road-secrets/app/roadkitdb/road-kit", "ADMIN"), ("road-secrets/db/roadkitdb", "ADMIN"),
                                   ("road-secrets/apikey/shared", "OPENAI")] {
            try h.store.write(service: service, account: account, password: "x", label: "ignored",
                              comment: "set 2026-11-28", generic: nil)
        }
        #expect(h.run("list") == 0)
        #expect(h.out == [
            "apikey/shared/OPENAI\t2026-11-28\tOPENAI API key for shared",
            "app/roadkitdb/road-kit/ADMIN\t2026-11-28\tADMIN for road-kit on roadkitdb",
            "db/roadkitdb/ADMIN\t2026-11-28\tADMIN on roadkitdb",
        ])
        for line in h.out {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            #expect(fields.count == 3)
            #expect((try? Key.parse(String(fields[0]))) != nil)
        }
        h.out = []
        #expect(h.run("list app/roadkitdb") == 0)
        #expect(h.out.count == 1)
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
