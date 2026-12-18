import Foundation
import Testing
@testable import RoadSecretsCore

@Suite struct StoreCommandTests {
    @Test func initWritesReadsAndDeletes() throws {
        let h = try Harness()
        #expect(h.run("init") == 0)
        #expect(h.out == ["road-secrets: login keychain OK"])
        #expect(h.store.items.isEmpty)
    }

    @Test func generatePrintsOnePasswordAndTouchesNothing() throws {
        let h = try Harness()
        #expect(h.run("generate") == 0)
        #expect(h.out.count == 1 && h.err.isEmpty)
        #expect(h.out[0].range(of: #"^[A-Z][a-z]{3,7}\.[A-Z][a-z]{3,7}\.[0-9]{3}$"#, options: .regularExpression) != nil)
        #expect(h.store.items.isEmpty && h.runner.calls.isEmpty && h.login.calls.isEmpty)
        #expect(h.run("generate extra") == 2)
        #expect(h.run("generate --all") == 2)
    }

    @Test func listGetCopyDelete() throws {
        let h = try Harness()
        let key = try Key.parse("db/demo/THROWAWAY")
        try h.store.write(service: key.service, account: key.account, password: "Brave.Otter.042",
                          label: key.label, comment: "set 2026-11-24", generic: nil)
        try h.store.write(service: key.previousService, account: key.account, password: "Quiet.Lake.001",
                          label: key.label, comment: "set 2026-11-20", generic: nil)
        try h.store.write(service: "road-secrets-init-check", account: "road", password: "x", label: "", comment: "", generic: nil)

        #expect(h.run("list") == 0)
        #expect(h.out == ["db/demo/THROWAWAY\t2026-11-24\tTHROWAWAY on demo"])
        h.out = []
        #expect(h.run("list db/demo --all") == 0)
        #expect(h.out.count == 2 && h.out[1].hasSuffix("\t(previous)"))
        h.out = []
        #expect(h.run("list db/other") == 0)
        #expect(h.out.isEmpty)

        #expect(h.run("get db/demo/THROWAWAY") == 0)
        #expect(h.out == ["Brave.Otter.042"])
        #expect(h.run("copy db/demo/THROWAWAY") == 0)
        #expect(h.clipboard == "Brave.Otter.042")
        #expect(h.err.last == "copied THROWAWAY on demo")
        #expect(h.run("get db/demo/MISSING") == 3)

        // Not a terminal and no --yes: refused, nothing deleted.
        #expect(h.run("delete db/demo/THROWAWAY") == 2)
        #expect(try h.store.read(service: key.service, account: key.account) != nil)
        #expect(h.run("delete db/demo/THROWAWAY --yes") == 0)
        #expect(try h.store.read(service: key.service, account: key.account) == nil)
        #expect(try h.store.read(service: key.previousService, account: key.account) == nil)
        #expect(h.run("delete db/demo/THROWAWAY --yes") == 3)
    }

    @Test func usageErrors() throws {
        let h = try Harness()
        #expect(h.run("frobnicate") == 2)
        #expect(h.run("get") == 2)
        #expect(h.run("get db/demo/lower") == 2)
        #expect(h.run("set db/demo/X --bogus") == 2)
        #expect(h.run("rename db/demo/X") == 2)
        #expect(h.run("rename db/demo/X db/demo/X db/demo/X") == 2)
    }
}

@Suite struct DbCommandTests {
    /// roadkitdb with LIVEHUB_DEPLOY behind two proxy connections, and an ADMIN connection.
    func harness() throws -> Harness {
        let h = try Harness()
        h.runner.connections = [
            SavedConnection(name: "roadkit_admin", user: "ADMIN", connectString: "roadkitdb_medium"),
            SavedConnection(name: "livehub_a", user: "livehub_deploy[a_hub]", connectString: "roadkitdb_medium"),
            SavedConnection(name: "livehub_b", user: "livehub_deploy[b_hub]", connectString: "roadkitdb_high"),
            SavedConnection(name: "livehub_q", user: "livehub_deploy[q_hub]", connectString: "quoratedb_medium"),
            SavedConnection(name: "road_blogger_free_dev", user: "ROAD_BLOGGER_FREE_DEV", connectString: "quoratedb_high"),
            SavedConnection(name: "quorate_admin", user: "ADMIN", connectString: "quoratedb_high"),
        ]
        h.runner.passwords = ["ADMIN": "Admin.Pass.001", "LIVEHUB_DEPLOY": "Old.Pass.002"]
        return h
    }

    func details(_ h: Harness, _ connection: String, db: String = "roadkitdb", tns: String = "roadkitdb_medium") -> String {
        "--connection \(connection) --wallet \(h.wallet(db)) --tns \(tns)"
    }

    func addAdmin(_ h: Harness) throws {
        h.terminal.stdin = "Admin.Pass.001"
        h.out = []
        let code = h.run("add --kind db --db roadkitdb --name ADMIN \(details(h, "roadkit_admin"))")
        #expect(code == 0, "\(h.err)")
        #expect(h.out == ["db/roadkitdb/ADMIN"])
        h.terminal.stdin = nil
    }

    @Test func addAdoptsAdminFromStandardInputThenSetRotates() throws {
        let h = try harness()
        try addAdmin(h)
        #expect(h.terminal.stdinReads == 1)
        #expect(h.terminal.prompts == ["Current password for ADMIN on roadkitdb (input hidden): "])
        let stored = try #require(try h.store.read(service: "road-secrets/db/roadkitdb", account: "ADMIN"))
        #expect(stored != "Admin.Pass.001")
        #expect(h.runner.passwords["ADMIN"] == stored)
        let script = h.runner.sqlScripts.first { $0.contains("-save roadkit_admin") }
        #expect(script?.contains("-replace ADMIN/\"\(stored)\"@roadkitdb_medium") == true)
        #expect(!h.printed.contains(stored) && !h.printed.contains("Admin.Pass.001"))
        #expect(h.runner.sqlScripts.contains { $0.contains("replace \"Admin.Pass.001\"") })

        // set takes only the key, from any folder, and reads nothing from standard input.
        #expect(h.run("set db/roadkitdb/ADMIN") == 0, "\(h.err)")
        #expect(h.terminal.stdinReads == 1)
        let rotated = try #require(try h.store.read(service: "road-secrets/db/roadkitdb", account: "ADMIN"))
        #expect(rotated != stored && h.runner.passwords["ADMIN"] == rotated)
        #expect(h.run("check db/roadkitdb/ADMIN") == 0)
        #expect(h.run("sync db/roadkitdb/ADMIN") == 0)
    }

    @Test func addViaAdminReSavesEveryProxyConnectionOnTheDatabase() throws {
        let h = try harness()
        try addAdmin(h)
        // Two connections: add never asks, so --yes is required.
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY --via-admin \(details(h, "livehub_a"))") == 2)
        #expect(h.runner.passwords["LIVEHUB_DEPLOY"] == "Old.Pass.002")
        #expect(try h.store.read(service: "road-secrets/db/roadkitdb", account: "LIVEHUB_DEPLOY") == nil)
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY --via-admin --yes \(details(h, "livehub_a"))") == 0)
        #expect(h.terminal.stdinReads == 1)  // --via-admin reads nothing
        let pw = try #require(try h.store.read(service: "road-secrets/db/roadkitdb", account: "LIVEHUB_DEPLOY"))
        #expect(h.runner.passwords["LIVEHUB_DEPLOY"] == pw)
        let all = h.runner.sqlScripts.joined(separator: "\n")
        #expect(all.contains("-save livehub_a -savepwd -replace livehub_deploy[a_hub]/\"\(pw)\"@roadkitdb_medium"))
        #expect(all.contains("-save livehub_b -savepwd -replace livehub_deploy[b_hub]/\"\(pw)\"@roadkitdb_high"))
        #expect(!all.contains("-save livehub_q"))
        #expect(h.err.contains { $0.contains("Re-saved 2 connection(s)") })
        let meta = Meta.decode(DbMeta.self, try h.store.attributes(service: "road-secrets/db/roadkitdb", account: "LIVEHUB_DEPLOY")?.generic)
        #expect(meta?.sqlcl_connections == ["livehub_a", "livehub_b"])
        #expect(meta?.connection == "livehub_a")
        #expect(!h.printed.contains(pw))
        #expect(h.run("check db/roadkitdb/LIVEHUB_DEPLOY") == 0)
        // set on several connections still needs --yes when not at a terminal.
        #expect(h.run("set db/roadkitdb/LIVEHUB_DEPLOY") == 2)
        #expect(h.run("set db/roadkitdb/LIVEHUB_DEPLOY --yes") == 0)
        #expect(h.run("set db/roadkitdb/LIVEHUB_DEPLOY --yes --via-admin") == 0)
    }

    @Test func failedChangeRestoresTheEntry() throws {
        let h = try harness()
        try addAdmin(h)
        let adminPw = try h.store.read(service: "road-secrets/db/roadkitdb", account: "ADMIN")
        h.runner.passwords["ADMIN"] = "Changed.Elsewhere.003"
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY --via-admin --yes \(details(h, "livehub_a"))") == 5)
        #expect(try h.store.read(service: "road-secrets/db/roadkitdb", account: "LIVEHUB_DEPLOY") == nil)
        #expect(try h.store.read(service: "road-secrets-previous/db/roadkitdb", account: "LIVEHUB_DEPLOY") == nil)
        #expect(try h.store.read(service: "road-secrets/db/roadkitdb", account: "ADMIN") == adminPw)
        #expect(h.runner.passwords["LIVEHUB_DEPLOY"] == "Old.Pass.002")
        #expect(!h.printed.contains(adminPw!))
        #expect(h.printed.contains("ORA-01017"))

        // A failed set keeps the old entry.
        h.runner.passwords["ADMIN"] = "Changed.Elsewhere.004"
        #expect(h.run("set db/roadkitdb/ADMIN") == 5)
        #expect(try h.store.read(service: "road-secrets/db/roadkitdb", account: "ADMIN") == adminPw)
        #expect(try h.store.read(service: "road-secrets-previous/db/roadkitdb", account: "ADMIN") == nil)
    }

    @Test func failedReSaveKeepsTheNewPasswordAndAsksForSync() throws {
        let h = try harness()
        try addAdmin(h)
        h.runner.failSaving = ["livehub_b"]
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY --via-admin --yes \(details(h, "livehub_a"))") == 5)
        let pw = try #require(try h.store.read(service: "road-secrets/db/roadkitdb", account: "LIVEHUB_DEPLOY"))
        #expect(h.runner.passwords["LIVEHUB_DEPLOY"] == pw)
        #expect(h.err.contains { $0.contains("livehub_b") && $0.contains("road-secrets sync") })
        h.runner.failSaving = []
        h.out = []
        #expect(h.run("sync db/roadkitdb/LIVEHUB_DEPLOY") == 0)
        #expect(h.out.contains { $0.contains("2 connection(s)") })
    }

    @Test func addWithEmptyStandardInputSuggestsViaAdmin() throws {
        let h = try harness()
        #expect(h.run("add --kind db --db roadkitdb --name ADMIN \(details(h, "roadkit_admin"))") == 2)
        #expect(h.err.last?.contains("--via-admin") == true)
        #expect(h.store.items.isEmpty)
    }

    /// No production guard (Section 5.7): quoratedb serves road-blogger prod, and
    /// ROAD_BLOGGER_FREE_DEV is the schema on its prod env line.
    @Test func noProductionRefusal() throws {
        let h = try harness()
        h.terminal.stdin = "Admin.Pass.001"
        #expect(h.run("add --kind db --db quoratedb --name ADMIN \(details(h, "quorate_admin", db: "quoratedb", tns: "quoratedb_high"))") == 0, "\(h.err)")
        #expect(h.run("set db/quoratedb/ADMIN") == 0, "\(h.err)")
        h.runner.passwords["ROAD_BLOGGER_FREE_DEV"] = "Blog.Pass.005"
        h.terminal.stdin = "Blog.Pass.005"
        #expect(h.run("add --kind db --db quoratedb --name ROAD_BLOGGER_FREE_DEV \(details(h, "road_blogger_free_dev", db: "quoratedb", tns: "quoratedb_high"))") == 0, "\(h.err)")
        #expect(h.run("set db/quoratedb/ROAD_BLOGGER_FREE_DEV") == 0, "\(h.err)")
        #expect(h.runner.passwords["ROAD_BLOGGER_FREE_DEV"] == (try h.store.read(service: "road-secrets/db/quoratedb", account: "ROAD_BLOGGER_FREE_DEV")))
    }

    @Test func namingRefusals() throws {
        let h = try harness()
        h.terminal.stdin = "Admin.Pass.001"
        // --db must be the database derived from --tns.
        #expect(h.run("add --kind db --db quoratedb --name ADMIN \(details(h, "roadkit_admin"))") == 2)
        #expect(h.err.last?.contains("--db must be roadkitdb") == true)
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY \(details(h, "roadkit_admin"))") == 2)
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY") == 2)
        #expect(h.err.last?.contains("--connection, --wallet, --tns") == true)
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY \(details(h, "livehub_a", tns: "roadkitdb_low"))") == 2)
        // No ADMIN entry yet for --via-admin.
        #expect(h.run("add --kind db --db roadkitdb --name LIVEHUB_DEPLOY --via-admin --yes \(details(h, "livehub_a"))") == 2)
        #expect(h.err.last?.contains("db/roadkitdb/ADMIN") == true)
        #expect(h.run("add --kind db --db roadkitdb --name ADMIN --via-admin \(details(h, "roadkit_admin"))") == 2)
        #expect(h.store.items.isEmpty)
        #expect(h.runner.passwords["ADMIN"] == "Admin.Pass.001")
    }

    @Test func adminKeyIsNamedByItsDatabase() throws {
        let h = try harness()
        try addAdmin(h)
        #expect(try h.store.read(service: Key.db("roadkitdb", "ADMIN").service, account: "ADMIN") != nil)
        #expect(h.run("add --kind db --db roadkitdb --name ADMIN \(details(h, "roadkit_admin"))") == 2)
    }

    @Test func refusalsComeBeforeReadingStandardInput() throws {
        let h = try harness()
        #expect(h.run("add --kind db --db quoratedb --name ADMIN \(details(h, "roadkit_admin"))") == 2)
        #expect(h.run("add --kind db --db roadkitdb --name ADMIN --connection c --wallet /none --tns roadkitdb_high") == 2)
        #expect(h.terminal.stdinReads == 0)
    }

    @Test func unreadableAtlasIsExit6() throws {
        let h = try harness()
        h.terminal.stdin = "Admin.Pass.001"
        try FileManager.default.removeItem(at: h.root.appendingPathComponent("atlas/environments.conf"))
        #expect(h.run("add --kind db --db roadkitdb --name ADMIN \(details(h, "roadkit_admin"))") == 6)
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 6)
        #expect(h.store.items.isEmpty)
    }
}

@Suite struct AddCommandTests {
    static let app = "add --kind app --db quoratedb --app road-kit --name ADMIN --env dev"

    @Test(arguments: [
        ("add", 2),                                                                  // nothing given
        ("add --db quoratedb --app road-kit --name ADMIN --env dev", 2),             // --kind is required
        ("add --kind principal --db quoratedb --app road-kit --name ADMIN --env dev", 2),  // version 1 kind
        ("add --kind app --db quoratedb --app road-kit --name admin --env dev", 2),  // lowercase name
        ("add --kind app --db quoratedb --app Road-Kit --name ADMIN --env dev", 2),  // bad app
        ("add --kind app --db QuorateDB --app road-kit --name ADMIN --env dev", 2),  // bad database
        ("add --kind app --db quoratedb --app road-kit --name ADMIN", 2),            // --env is required
        ("add --kind app --db quoratedb --name ADMIN --env dev", 2),                 // --app is required
        ("add --kind app --db nodb --app road-kit --name ADMIN --env dev", 2),       // not in databases.conf
        ("add --kind app --db olddb --app road-kit --name ADMIN --env dev", 2),      // not active
        ("add app/quoratedb/road-kit/ADMIN", 2),                                     // add takes no key
        ("\(app) --tns x_high", 2),
        ("\(app) --owner shared", 2),
        ("\(app) --yes", 2),
        ("\(app) --bogus", 2),
        ("add --kind db --db roadkitdb --name X --project /tmp", 2),
        ("add --kind db --db roadkitdb --name X --app road-kit", 2),
        ("add --kind db --db roadkitdb --name X --env dev", 2),
        ("add --kind db --name X --connection c --wallet /w --tns roadkitdb_high", 2),   // --db is required
        ("add --kind apikey --owner shared --name K --db roadkitdb", 2),
        ("add --kind apikey --name K", 2),                                           // --owner is required
    ] as [(String, Int32)])
    func validation(_ command: String, _ expected: Int32) throws {
        let h = try Harness()
        #expect(h.run(command) == expected, "\(h.err)")
        #expect(h.store.items.isEmpty)
        #expect(h.runner.calls.isEmpty)
        #expect(h.terminal.stdinReads == 0)
    }

    @Test func refusesAnExistingKey() throws {
        let h = try Harness()
        #expect(h.run(Self.app) == 0, "\(h.err)")
        let first = try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN")
        let calls = h.runner.calls.count
        #expect(h.run(Self.app) == 2)
        #expect(h.err.last?.contains("road-secrets set app/quoratedb/road-kit/ADMIN") == true)
        #expect(try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN") == first)
        #expect(h.runner.calls.count == calls)
    }

    @Test(arguments: ["set", "sync", "check"])
    func missingKeysPointToAdd(_ command: String) throws {
        let h = try Harness()
        #expect(h.run("\(command) app/quoratedb/road-kit/ADMIN") == 3)
        #expect(h.err.last?.contains("road-secrets add --kind app --db quoratedb --app road-kit --name ADMIN --env <env>") == true)
        #expect(h.run("\(command) db/roadkitdb/LIVEHUB_DEPLOY") == 3)
        #expect(h.err.last?.contains("road-secrets add --kind db --db roadkitdb --name LIVEHUB_DEPLOY") == true)
        #expect(h.run("\(command) apikey/shared/OPENAI") == 3)
        #expect(h.err.last?.contains("road-secrets add --kind apikey --owner shared --name OPENAI") == true)
    }

    @Test func setTakesNoFirstTimeOptions() throws {
        let h = try Harness()
        for option in ["--connection x", "--wallet /x", "--tns x_high", "--ords-url https://x", "--env dev", "--db x"] {
            #expect(h.run("set db/roadkitdb/LIVEHUB_DEPLOY \(option)") == 2)
        }
        #expect(h.run("set db/roadkitdb/LIVEHUB_DEPLOY --project /x") == 2)
        #expect(h.run("set app/quoratedb/road-kit/ADMIN --via-admin") == 2)
        #expect(h.run("get app/quoratedb/road-kit/ADMIN extra") == 2)
    }
}

@Suite struct ProjectFolderTests {
    func setUpProject(at folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("bin/set-principal-password.sh")
        try "#!/bin/sh\n".write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    func scriptDirectory(_ h: Harness) -> String? {
        h.runner.calls.last { $0.executable.hasSuffix("set-principal-password.sh") }?.executable
    }

    @Test func defaultsToRoadProjects() throws {
        let h = try Harness()
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 0)
        #expect(scriptDirectory(h) == h.project.appendingPathComponent("bin/set-principal-password.sh").path)
    }

    @Test func defaultsToHomeProjectsWithoutRoadProjects() throws {
        let h = try Harness()
        h.environment["ROAD_PROJECTS"] = nil
        let folder = h.root.appendingPathComponent("Projects/road-kit")
        try setUpProject(at: folder)
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 0, "\(h.err)")
        #expect(scriptDirectory(h) == folder.appendingPathComponent("bin/set-principal-password.sh").path)
        let meta = Meta.decode(AppMeta.self, try h.store.attributes(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN")?.generic)
        #expect(meta?.project == folder.path)
    }

    @Test func storedProjectWinsOverTheDefaultAndOverrideWinsOverBoth() throws {
        let h = try Harness()
        let elsewhere = h.root.appendingPathComponent("elsewhere/road-kit")
        try setUpProject(at: elsewhere)
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev --project \(elsewhere.path)") == 0)
        #expect(h.run("set app/quoratedb/road-kit/ADMIN") == 0)
        #expect(scriptDirectory(h) == elsewhere.appendingPathComponent("bin/set-principal-password.sh").path)
        #expect(h.run("set app/quoratedb/road-kit/ADMIN --project \(h.project.path)") == 0)
        #expect(scriptDirectory(h) == h.project.appendingPathComponent("bin/set-principal-password.sh").path)
        // The override is stored for next time.
        let meta = Meta.decode(AppMeta.self, try h.store.attributes(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN")?.generic)
        #expect(meta?.project == h.project.path)
    }

    @Test func aMissingProjectNamesTheFolderAndSuggestsProject() throws {
        let h = try Harness()
        h.environment["ROAD_PROJECTS"] = "/nonexistent"
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 2)
        #expect(h.err.last?.contains("/nonexistent/road-kit") == true && h.err.last?.contains("--project") == true)
        #expect(h.store.items.isEmpty)
    }
}

@Suite struct AppCommandTests {
    @Test func addWritesTwiceOnStdinThenUpdatesLocalEnv() throws {
        let h = try Harness()
        let env = h.project.appendingPathComponent("config/local.env")
        try "export ROAD_ORDS_HOST=https://h\nexport ROAD_TEST_PASSWORD='old'\n".write(to: env, atomically: true, encoding: .utf8)
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 0, "\(h.err)")
        #expect(h.out == ["app/quoratedb/road-kit/ADMIN"])
        #expect(h.err.contains { $0.contains("every live session for ADMIN for road-kit on quoratedb") })
        let pw = try #require(try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN"))
        let call = try #require(h.runner.calls.first { $0.executable.hasSuffix("set-principal-password.sh") })
        #expect(call.arguments == ["--env", "dev", "--subject", "ADMIN"])
        #expect(call.stdin == "\(pw)\n\(pw)\n")
        #expect(try String(contentsOf: env, encoding: .utf8).contains("export ROAD_TEST_PASSWORD='\(pw)'"))
        #expect(h.err.contains { $0.contains("every live session") })
        let meta = Meta.decode(AppMeta.self, try h.store.attributes(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN")?.generic)
        #expect(meta?.ords_url == "https://example-quoratedb.adb.uk-cardiff-1.oraclecloudapps.com/ords")
        #expect(meta?.env == "dev")
        #expect(!h.printed.contains(pw))

        h.login.accept = pw
        h.out = []
        #expect(h.run("check app/quoratedb/road-kit/ADMIN") == 0)
        #expect(h.login.calls.last?.absoluteString == "https://example-quoratedb.adb.uk-cardiff-1.oraclecloudapps.com/ords/hello_api/jwt-auth/login")
        #expect(h.out.contains("ok: config/local.env matches the Keychain"))

        try "export ROAD_TEST_PASSWORD='drift'\n".write(to: env, atomically: true, encoding: .utf8)
        #expect(h.run("check app/quoratedb/road-kit/ADMIN") == 5)
        #expect(h.run("sync app/quoratedb/road-kit/ADMIN") == 0)
        #expect(h.run("check app/quoratedb/road-kit/ADMIN") == 0)

        // set rotates with only the key.
        #expect(h.run("set app/quoratedb/road-kit/ADMIN") == 0)
        let rotated = try #require(try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN"))
        #expect(rotated != pw)
        #expect(try String(contentsOf: env, encoding: .utf8).contains("'\(rotated)'"))

        h.login.status = 404
        #expect(h.run("check app/quoratedb/road-kit/ADMIN") == 5)
    }

    /// `--env` goes into the metadata, and `set` takes it from there. A prod env is not refused.
    @Test func envComesFromMetadata() throws {
        let h = try Harness()
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name SIMON --env prod") == 0, "\(h.err)")
        #expect(h.runner.calls.last?.arguments == ["--env", "prod", "--subject", "SIMON"])
        #expect(h.run("set app/quoratedb/road-kit/SIMON") == 0, "\(h.err)")
        #expect(h.runner.calls.last?.arguments == ["--env", "prod", "--subject", "SIMON"])
        let meta = Meta.decode(AppMeta.self, try h.store.attributes(service: "road-secrets/app/quoratedb/road-kit", account: "SIMON")?.generic)
        #expect(meta?.env == "prod")
    }

    @Test func noHostLeavesTheOrdsUrlUnset() throws {
        let h = try Harness()
        #expect(h.run("add --kind app --db roadkitdb --app road-kit --name ADMIN --env dev") == 0, "\(h.err)")
        let meta = Meta.decode(AppMeta.self, try h.store.attributes(service: "road-secrets/app/roadkitdb/road-kit", account: "ADMIN")?.generic)
        #expect(meta != nil && meta?.ords_url == nil)
        h.out = []
        #expect(h.run("check app/roadkitdb/road-kit/ADMIN") == 0)
        #expect(h.out.contains("skipped: no ORDS URL stored for this key"))
    }

    @Test func ordsUrlCanBeGivenToAdd() throws {
        let h = try Harness()
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ALICE --env dev --ords-url https://given/ords") == 0)
        let meta = Meta.decode(AppMeta.self, try h.store.attributes(service: "road-secrets/app/quoratedb/road-kit", account: "ALICE")?.generic)
        #expect(meta?.ords_url == "https://given/ords")
    }

    @Test func scriptFailureRestores() throws {
        let h = try Harness()
        h.runner.principalScriptStatus = 1
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 5)
        #expect(h.store.items.isEmpty)
    }

    @Test func refusesTheWrongProjectAndUnignoredLocalEnv() throws {
        let h = try Harness()
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev --project \(h.root.path)") == 2)
        try "x=1\n".write(to: h.project.appendingPathComponent("config/local.env"), atomically: true, encoding: .utf8)
        h.ignored = false
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ADMIN --env dev") == 5)
        #expect(try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN") != nil)
    }

    @Test func missingLocalEnvIsNotAFailure() throws {
        let h = try Harness()
        #expect(h.run("add --kind app --db quoratedb --app road-kit --name ALICE --env dev") == 0)
        #expect(h.err.last?.contains("No config/local.env") == true)
        #expect(h.run("check app/quoratedb/road-kit/ALICE") == 5)
    }
}

/// Entries made by version 1.x, written straight into the store (Section 5.8).
enum Version1 {
    static let quorateOrds = "https://example-quoratedb.adb.uk-cardiff-1.oraclecloudapps.com/ords"

    static func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func seed(_ h: Harness) throws {
        try h.store.write(service: "road/roadkitdb/dev/db", account: "ROAD_DEPLOY", password: "Brave.Otter.042",
                          label: "roadkitdb dev db ROAD_DEPLOY", comment: "set 2026-11-24",
                          generic: json(["set_at": "2026-11-24T10:00:00Z", "db": "roadkitdb", "sqlcl_connections": ["road_kit_rk"],
                                         "wallet": "/w.zip", "tns": "roadkitdb_medium", "connection": "road_kit_rk"]))
        try h.store.write(service: "road/road-kit/dev/principal", account: "ADMIN", password: "Quiet.Lake.001",
                          label: "road-kit dev principal ADMIN", comment: "set 2026-11-25",
                          generic: json(["set_at": "2026-11-25T10:00:00Z", "project": "/p/road-kit", "ords_url": "https://old/ords"]))
        try h.store.write(service: "road/shared/prod/apikey", account: "OPENAI", password: "sk-live-1",
                          label: "shared prod apikey OPENAI", comment: "set 2026-11-26",
                          generic: json(["set_at": "2026-11-26T10:00:00Z", "note": "spend cap"]))
    }

    /// Every item in the store, to show that a refusal changed nothing.
    static func snapshot(_ h: Harness) -> [String] {
        h.store.items.map { id, item in
            "\(id) \(item.password) \(item.attributes.label) \(item.attributes.comment) \(String(decoding: item.attributes.generic ?? Data(), as: UTF8.self))"
        }.sorted()
    }

    static func meta(_ h: Harness, _ key: String) throws -> [String: Any] {
        let k = try Key.parse(key)
        let generic = try #require(try h.store.attributes(service: k.service, account: k.account)?.generic)
        return try #require(try JSONSerialization.jsonObject(with: generic) as? [String: Any])
    }
}

@Suite struct RenameTests {
    @Test func movesAVersion1DbEntryAndKeepsItsPassword() throws {
        let h = try Harness()
        try Version1.seed(h)
        #expect(h.run("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/ROAD_DEPLOY") == 0, "\(h.err)")
        #expect(h.out == ["db/roadkitdb/ROAD_DEPLOY"])
        #expect(try h.store.read(service: "road-secrets/db/roadkitdb", account: "ROAD_DEPLOY") == "Brave.Otter.042")
        #expect(try h.store.attributes(service: "road/roadkitdb/dev/db", account: "ROAD_DEPLOY") == nil)
        let attrs = try #require(try h.store.attributes(service: "road-secrets/db/roadkitdb", account: "ROAD_DEPLOY"))
        #expect(attrs.label == "ROAD_DEPLOY on roadkitdb")
        #expect(attrs.comment == "set 2026-11-24")
        let meta = Meta.decode(DbMeta.self, attrs.generic)
        #expect(meta?.db == "roadkitdb" && meta?.set_at == "2026-11-24T10:00:00Z" && meta?.connection == "road_kit_rk")
        #expect(h.runner.calls.isEmpty)   // runs no SQLcl
        #expect(!h.printed.contains("Brave.Otter.042"))
    }

    @Test func movesAVersion1PrincipalToAnAppKeyWithEnvAndANewOrdsUrl() throws {
        let h = try Harness()
        try Version1.seed(h)
        #expect(h.run("rename road/road-kit/dev/principal/ADMIN app/quoratedb/road-kit/ADMIN") == 0, "\(h.err)")
        #expect(h.out == ["app/quoratedb/road-kit/ADMIN"])
        #expect(try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN") == "Quiet.Lake.001")
        #expect(try h.store.attributes(service: "road/road-kit/dev/principal", account: "ADMIN") == nil)
        let meta = try #require(Meta.decode(AppMeta.self, try h.store.attributes(
            service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN")?.generic))
        #expect(meta == AppMeta(set_at: "2026-11-25T10:00:00Z", env: "dev", project: "/p/road-kit",
                                ords_url: Version1.quorateOrds))
        #expect(h.err.contains { $0.contains("https://old/ords") && $0.contains(Version1.quorateOrds) })
        #expect(h.runner.calls.isEmpty && h.login.calls.isEmpty)
    }

    @Test func ordsUrlOverridesTheDerivedOne() throws {
        let h = try Harness()
        try Version1.seed(h)
        #expect(h.run("rename road/road-kit/dev/principal/ADMIN app/quoratedb/road-kit/ADMIN --ords-url https://given/ords") == 0)
        #expect(try Version1.meta(h, "app/quoratedb/road-kit/ADMIN")["ords_url"] as? String == "https://given/ords")
        #expect(h.err.contains { $0.contains("https://given/ords") })
    }

    @Test func noHostKeepsTheStoredUrlWithAWarning() throws {
        let h = try Harness()
        try Version1.seed(h)
        #expect(h.run("rename road/road-kit/dev/principal/ADMIN app/roadkitdb/road-kit/ADMIN") == 0, "\(h.err)")
        #expect(try Version1.meta(h, "app/roadkitdb/road-kit/ADMIN")["ords_url"] as? String == "https://old/ords")
        #expect(h.err.contains { $0.contains("warning") && $0.contains("roadkitdb") })
        // A version 2 key can be renamed too, and keeps its env.
        h.out = []
        #expect(h.run("rename app/roadkitdb/road-kit/ADMIN app/quoratedb/road-kit/ADMIN") == 0, "\(h.err)")
        #expect(try Version1.meta(h, "app/quoratedb/road-kit/ADMIN")["env"] as? String == "dev")
        #expect(try h.store.read(service: "road-secrets/app/quoratedb/road-kit", account: "ADMIN") == "Quiet.Lake.001")
    }

    @Test func movesAVersion1ApiKey() throws {
        let h = try Harness()
        try Version1.seed(h)
        #expect(h.run("rename road/shared/prod/apikey/OPENAI apikey/shared/OPENAI") == 0, "\(h.err)")
        #expect(try h.store.read(service: "road-secrets/apikey/shared", account: "OPENAI") == "sk-live-1")
        #expect(try h.store.attributes(service: "road/shared/prod/apikey", account: "OPENAI") == nil)
        #expect(Meta.decode(ApiKeyMeta.self, try h.store.attributes(service: "road-secrets/apikey/shared", account: "OPENAI")?.generic)?.note == "spend cap")
        #expect(!h.printed.contains("sk-live-1"))
    }

    @Test(arguments: [
        ("rename road/roadkitdb/dev/db/MISSING db/roadkitdb/MISSING", 3),              // old key must exist
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/TAKEN", 2),            // name must stay the same
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY app/roadkitdb/road-kit/ROAD_DEPLOY", 2),  // kind must stay
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/quoratedb/ROAD_DEPLOY", 2),      // database from metadata
        ("rename road/road-kit/dev/principal/ADMIN app/quoratedb/road-cal/ADMIN", 2),  // app must stay
        ("rename road/road-kit/dev/principal/ADMIN db/quoratedb/ADMIN", 2),            // principal becomes app only
        ("rename road/shared/prod/apikey/OPENAI apikey/shared/OPENAI2", 2),
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY road/roadkitdb/dev2/db/ROAD_DEPLOY", 2),  // new key must be version 2
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/road_deploy", 2),      // invalid new key
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/ROAD_DEPLOY --ords-url https://x", 2),
        ("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/ROAD_DEPLOY --yes", 2),
        ("rename road/road-kit/dev/principal/ADMIN app/quoratedb/road-kit/TAKEN", 2),
        ("rename road/road-kit/dev/principal/TAKEN app/quoratedb/road-kit/TAKEN", 2),  // new key exists
    ] as [(String, Int32)])
    func refusalsChangeNothing(_ command: String, _ expected: Int32) throws {
        let h = try Harness()
        try Version1.seed(h)
        try h.store.write(service: "road/road-kit/dev/principal", account: "TAKEN", password: "A.B.001",
                          label: "", comment: "set 2026-11-01", generic: nil)
        try h.store.write(service: "road-secrets/app/quoratedb/road-kit", account: "TAKEN", password: "C.D.002",
                          label: "", comment: "set 2026-11-01", generic: nil)
        let before = Version1.snapshot(h)
        #expect(h.run(command) == expected, "\(h.err)")
        #expect(Version1.snapshot(h) == before)
        #expect(h.out.isEmpty)
    }

    @Test func refusesWhileAPreviousItemExists() throws {
        let h = try Harness()
        try Version1.seed(h)
        try h.store.write(service: "road-previous/roadkitdb/dev/db", account: "ROAD_DEPLOY", password: "Old.Pass.009",
                          label: "", comment: "", generic: nil)
        let before = Version1.snapshot(h)
        #expect(h.run("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/ROAD_DEPLOY") == 2)
        #expect(h.err.last?.contains("previous item") == true)
        #expect(Version1.snapshot(h) == before)
    }

    @Test func unreadableAtlasIsExit6ForAnAppKey() throws {
        let h = try Harness()
        try Version1.seed(h)
        try FileManager.default.removeItem(at: h.root.appendingPathComponent("atlas/databases.conf"))
        let before = Version1.snapshot(h)
        #expect(h.run("rename road/road-kit/dev/principal/ADMIN app/quoratedb/road-kit/ADMIN") == 6)
        #expect(Version1.snapshot(h) == before)
        // A db entry needs no road-atlas.
        #expect(h.run("rename road/roadkitdb/dev/db/ROAD_DEPLOY db/roadkitdb/ROAD_DEPLOY") == 0)
    }
}

@Suite struct Version1EntryTests {
    @Test func listShowsThemWithTheOldNameLabel() throws {
        let h = try Harness()
        try Version1.seed(h)
        try h.store.write(service: "road-secrets/db/roadkitdb", account: "ADMIN", password: "x",
                          label: "ADMIN on roadkitdb", comment: "set 2026-12-18", generic: nil)
        try h.store.write(service: "road-previous/roadkitdb/dev/db", account: "ROAD_DEPLOY", password: "y",
                          label: "", comment: "set 2026-11-20", generic: nil)
        #expect(h.run("list") == 0)
        #expect(h.out == [
            "db/roadkitdb/ADMIN\t2026-12-18\tADMIN on roadkitdb",
            "road/road-kit/dev/principal/ADMIN\t2026-11-25\troad-kit dev principal ADMIN (old name: rename it)",
            "road/roadkitdb/dev/db/ROAD_DEPLOY\t2026-11-24\troadkitdb dev db ROAD_DEPLOY (old name: rename it)",
            "road/shared/prod/apikey/OPENAI\t2026-11-26\tshared prod apikey OPENAI (old name: rename it)",
        ])
        h.out = []
        #expect(h.run("list road/roadkitdb --all") == 0)
        #expect(h.out == [
            "road/roadkitdb/dev/db/ROAD_DEPLOY\t2026-11-24\troadkitdb dev db ROAD_DEPLOY (old name: rename it)",
            "road/roadkitdb/dev/db/ROAD_DEPLOY\t2026-11-20\troadkitdb dev db ROAD_DEPLOY (old name: rename it)\t(previous)",
        ])
    }

    @Test func getAndCopyWork() throws {
        let h = try Harness()
        try Version1.seed(h)
        #expect(h.run("get road/road-kit/dev/principal/ADMIN") == 0)
        #expect(h.out == ["Quiet.Lake.001"])
        #expect(h.run("copy road/shared/prod/apikey/OPENAI") == 0)
        #expect(h.clipboard == "sk-live-1")
        #expect(h.err.last == "copied shared prod apikey OPENAI (old name: rename it)")
        #expect(h.run("get road/road-kit/dev/principal/MISSING") == 3)
    }

    @Test(arguments: ["set", "sync", "check", "delete", "delete --yes"])
    func otherCommandsRefuseThem(_ command: String) throws {
        let h = try Harness()
        try Version1.seed(h)
        let before = Version1.snapshot(h)
        h.terminal.stdin = "v"
        for key in ["road/roadkitdb/dev/db/ROAD_DEPLOY", "road/road-kit/dev/principal/ADMIN", "road/shared/prod/apikey/OPENAI"] {
            let parts = command.split(separator: " ")
            #expect(h.app().main([String(parts[0]), key] + parts.dropFirst().map(String.init)) == 2)
            #expect(h.err.last?.contains("road-secrets rename \(key)") == true)
        }
        #expect(Version1.snapshot(h) == before)
        #expect(h.runner.calls.isEmpty && h.terminal.stdinReads == 0)
    }
}
