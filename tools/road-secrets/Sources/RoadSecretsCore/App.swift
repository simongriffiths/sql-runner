import Foundation

/// Everything the commands touch outside themselves, so that tests can replace it.
public struct Dependencies {
    public var store: SecretStore
    public var runner: ProcessRunning
    public var terminal: Terminal
    public var login: LoginChecking
    public var generator: PasswordGenerator
    public var environment: [String: String]
    public var home: URL
    public var currentDirectory: URL
    public var now: () -> Date
    public var out: (String) -> Void
    public var err: (String) -> Void
    public var copyToClipboard: (String) -> Bool
    /// True if git ignores `config/local.env` in this project.
    public var isLocalEnvIgnored: (URL) -> Bool

    public init(store: SecretStore, runner: ProcessRunning, terminal: Terminal, login: LoginChecking,
                generator: PasswordGenerator, environment: [String: String], home: URL, currentDirectory: URL,
                now: @escaping () -> Date, out: @escaping (String) -> Void, err: @escaping (String) -> Void,
                copyToClipboard: @escaping (String) -> Bool, isLocalEnvIgnored: @escaping (URL) -> Bool) {
        self.store = store
        self.runner = runner
        self.terminal = terminal
        self.login = login
        self.generator = generator
        self.environment = environment
        self.home = home
        self.currentDirectory = currentDirectory
        self.now = now
        self.out = out
        self.err = err
        self.copyToClipboard = copyToClipboard
        self.isLocalEnvIgnored = isLocalEnvIgnored
    }

    /// git, run through the given runner. Arguments carry paths only.
    public static func gitIgnored(runner: ProcessRunning) -> (URL) -> Bool {
        { project in
            let r = try? runner.run("/usr/bin/git", ["-C", project.path, "check-ignore", "-q", "config/local.env"],
                                    stdin: "", environment: nil, directory: nil)
            return r?.status == 0
        }
    }
}

/// Parsed command line: positionals, flags and `--name value` options.
struct Arguments {
    var positionals: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]

    init(_ args: [String], flags allowedFlags: Set<String>, values allowedValues: Set<String>) throws {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                let name = String(arg.dropFirst(2))
                if allowedFlags.contains(name) {
                    flags.insert(name)
                } else if allowedValues.contains(name) {
                    guard i + 1 < args.count else { throw RoadError(.usage, "\(arg) needs a value") }
                    values[name] = args[i + 1]
                    i += 1
                } else {
                    throw RoadError(.usage, "unknown option \(arg)")
                }
            } else {
                positionals.append(arg)
            }
            i += 1
        }
    }
}

public final class App {
    let d: Dependencies

    public static let usage = """
        usage: road-secrets <command> [arguments]

          init                    check that the tool can use the login keychain
          list [prefix] [--all]   list keys and labels; never shows passwords
          add --kind db|app|apikey [parts] [details]
                                  create a new entry and set its first password,
                                  or store an API key
          set <key>               generate a new password and apply it everywhere;
                                  for an API key, replace the value from standard input
          sync <key>              push the Keychain password into every copy
          get <key>               print the password or API key
          copy <key>              put it on the clipboard, marked concealed
          generate                print a new password; stores and changes nothing
          check <key>             prove the stored password works
          delete <key> [--yes]    remove the entry
          rename <old-key> <new-key> [--ords-url <url>]
                                  give an entry a new key, keeping its password
          version, --version      print the version, commit and build time

        <key> is written exactly as list prints it:
          db/<database>/<USER>, app/<database>/<app>/<USER> or apikey/<owner>/<NAME>.
        Keys under version 1 names (road/...) work only with list, get, copy and rename.

        add --kind db:      --db <database> --name <USER>
                            --connection <name> --wallet <zip|dir> --tns <name>
                            [--via-admin] [--yes]
                            The database named by --tns must be --db. Without
                            --via-admin, the current password is read from standard
                            input: prompted and hidden at a terminal, silent when piped.
        add --kind app:     --db <database> --app <app> --name <USER> --env <env>
                            [--project <path>] [--ords-url <url>]
                            --env is what the app's set-principal-password.sh takes.
                            The ORDS URL defaults to the database's host in road-atlas.
        add --kind apikey:  --owner <app|shared> --name <NAME> [--note <text>]
                            The value is read from standard input: prompted and hidden
                            at a terminal, silent when piped. One trailing newline is
                            removed. Use least-privilege, spend-capped keys.

        Optional on existing keys:  set --via-admin, set --yes (several connections),
                                    set/sync/check --project <path> (app keys)
        The project folder defaults to the stored one, else $ROAD_PROJECTS/<app>,
        else ~/Projects/<app>.
        """

    /// Commit and build time, when the binary was built by scripts/build-release.sh.
    public var build: BuildStamp?

    /// API key values handled in this run. Masked in every error message (spec Section 8).
    var handledValues: [String] = []

    public init(_ dependencies: Dependencies) {
        d = dependencies
    }

    /// Runs one command and returns the process exit code.
    public func main(_ args: [String]) -> Int32 {
        do {
            try dispatch(args)
            return ExitCode.success.rawValue
        } catch let error as RoadError {
            d.err("road-secrets: \(scrub(error.message, secrets: handledValues))")
            return error.code.rawValue
        } catch {
            d.err("road-secrets: \(error.localizedDescription)")
            return ExitCode.external.rawValue
        }
    }

    func dispatch(_ args: [String]) throws {
        guard let command = args.first else { throw RoadError(.usage, App.usage) }
        let rest = Array(args.dropFirst())
        switch command {
        case "init":
            _ = try Arguments(rest, flags: [], values: [])
            try initCheck()
        case "list":
            let a = try Arguments(rest, flags: ["all"], values: [])
            guard a.positionals.count <= 1 else { throw RoadError(.usage, "list takes at most one prefix") }
            try list(prefix: a.positionals.first, all: a.flags.contains("all"))
        case "add":
            let a = try Arguments(rest, flags: ["via-admin", "yes"],
                                  values: ["kind", "db", "app", "owner", "name", "env", "connection", "wallet", "tns",
                                           "project", "ords-url", "note"])
            try add(a)
        case "rename":
            let a = try Arguments(rest, flags: [], values: ["ords-url"])
            guard a.positionals.count == 2 else { throw RoadError(.usage, "rename takes <old-key> <new-key>") }
            try rename(a.positionals[0], a.positionals[1], ordsUrl: a.values["ords-url"])
        case "set":
            let a = try Arguments(rest, flags: ["via-admin", "yes"], values: ["project"])
            let key = try oneKey(a)
            switch key.kind {
            case .db:
                guard a.values["project"] == nil else { throw RoadError(.usage, "--project is only for app keys") }
                try setDb(key, viaAdmin: a.flags.contains("via-admin"), yes: a.flags.contains("yes"))
            case .app:
                guard a.flags.isEmpty else { throw RoadError(.usage, "--via-admin and --yes are only for db keys") }
                try setApp(key, projectOverride: a.values["project"])
            case .apikey:
                guard a.flags.isEmpty, a.values.isEmpty else {
                    throw RoadError(.usage, "set for an API key takes only the key; the value comes from standard input")
                }
                try setApiKey(key)
            }
        case "sync":
            let a = try Arguments(rest, flags: [], values: ["project"])
            let key = try oneKey(a)
            switch key.kind {
            case .db:
                guard a.values["project"] == nil else { throw RoadError(.usage, "--project is only for app keys") }
                try syncDb(key)
            case .app: try syncApp(key, projectOverride: a.values["project"])
            case .apikey:
                guard a.values.isEmpty else { throw RoadError(.usage, "--project is only for app keys") }
                _ = try existing(key)
                d.out("nothing to sync for apikey")
            }
        case "get":
            d.out(try readable(try Arguments(rest, flags: [], values: [])).value)
        case "copy":
            let entry = try readable(try Arguments(rest, flags: [], values: []))
            guard d.copyToClipboard(entry.value) else { throw RoadError(.external, "could not write to the clipboard") }
            d.err("copied \(entry.label)")
        case "generate":
            guard try Arguments(rest, flags: [], values: []).positionals.isEmpty else {
                throw RoadError(.usage, "generate takes no arguments")
            }
            d.out(d.generator.generate())
        case "check":
            let a = try Arguments(rest, flags: [], values: ["project"])
            let key = try oneKey(a)
            switch key.kind {
            case .db:
                guard a.values["project"] == nil else { throw RoadError(.usage, "--project is only for app keys") }
                try checkDb(key)
            case .app: try checkApp(key, projectOverride: a.values["project"])
            case .apikey:
                guard a.values.isEmpty else { throw RoadError(.usage, "--project is only for app keys") }
                _ = try existing(key)
                d.out("nothing to check for apikey")
            }
        case "delete":
            let a = try Arguments(rest, flags: ["yes"], values: [])
            try delete(try oneKey(a), yes: a.flags.contains("yes"))
        case "version", "--version":
            guard try Arguments(rest, flags: [], values: []).positionals.isEmpty else {
                throw RoadError(.usage, "version takes no arguments")
            }
            d.out(Version.line(build))
        case "help", "-h", "--help":
            d.out(App.usage)
        default:
            throw RoadError(.usage, "unknown command \(command)\n\(App.usage)")
        }
    }

    func oneKey(_ a: Arguments) throws -> Key {
        guard a.positionals.count == 1 else {
            throw RoadError(.usage, "expected exactly one key, written as list prints it")
        }
        return try Key.parse(a.positionals[0])
    }

    /// `get` and `copy`: the value and label of a version 2 or version 1 key (Section 5.8).
    func readable(_ a: Arguments) throws -> (value: String, label: String) {
        guard a.positionals.count == 1 else {
            throw RoadError(.usage, "expected exactly one key, written as list prints it")
        }
        if let old = LegacyKey.parse(a.positionals[0]) {
            return (try password(service: old.service, account: old.account, key: old.description), old.label)
        }
        let key = try Key.parse(a.positionals[0])
        return (try password(key), key.label)
    }

    /// The entry's attributes, or exit 3 pointing to `add`.
    func existing(_ key: Key) throws -> ItemAttributes {
        guard let attributes = try d.store.attributes(service: key.service, account: key.account) else {
            throw RoadError(.notFound, "no entry for \(key). Create it with: \(key.addCommand)")
        }
        return attributes
    }

    // MARK: add

    /// `add`: builds the key from named parts, refuses an existing one, and does the first set.
    /// It never asks a question (Section 7.3).
    func add(_ a: Arguments) throws {
        guard a.positionals.isEmpty else {
            throw RoadError(.usage, "add takes no key: give --kind and the key's parts")
        }
        guard let kindText = a.values["kind"] else { throw RoadError(.usage, "add needs --kind db, app or apikey") }
        guard let kind = Kind(rawValue: kindText) else { throw RoadError(.usage, "--kind must be db, app or apikey") }
        // The parts that make the key, the required details and the optional ones, by kind.
        let (parts, required, optional, flags): ([String], [String], [String], Set<String>) = switch kind {
        case .db: (["db", "name"], ["connection", "wallet", "tns"], [], ["via-admin", "yes"])
        case .app: (["db", "app", "name"], ["env"], ["project", "ords-url"], [])
        case .apikey: (["owner", "name"], [], ["note"], [])
        }
        let wrong = a.values.keys.filter { $0 != "kind" && !(parts + required + optional).contains($0) }.sorted()
            + a.flags.subtracting(flags).sorted()
        guard wrong.isEmpty else {
            throw RoadError(.usage, "\(wrong.map { "--\($0)" }.joined(separator: ", ")) cannot be used with --kind \(kind.rawValue)")
        }
        let missing = (parts + required).filter { a.values[$0] == nil }
        guard missing.isEmpty else {
            throw RoadError(.usage, "add --kind \(kind.rawValue) needs \(missing.map { "--\($0)" }.joined(separator: ", "))")
        }
        let key = try Key.parse(([kind.rawValue] + parts.map { a.values[$0]! }).joined(separator: "/"))
        if try d.store.attributes(service: key.service, account: key.account) != nil {
            throw RoadError(.usage, "\(key) already exists. To change its password, run: road-secrets set \(key)")
        }
        switch kind {
        case .apikey:
            try storeApiKey(key, value: try readApiKey(key), note: a.values["note"], existing: nil)
        case .db:
            let atlas = try loadAtlas()
            // Refuse before reading anything from standard input.
            let target = try resolveDb(key, a.values, atlas: atlas)
            var old: String?
            let viaAdmin = a.flags.contains("via-admin")
            if !viaAdmin {
                guard let typed = d.terminal.readStandardInputSecret(prompt: "Current password for \(key.label) (input hidden): ") else {
                    throw RoadError(.usage,
                        "no current password on standard input for \(key.name). Pipe it in, or use --via-admin.")
                }
                old = typed
            }
            try changeDb(key, target: target, viaAdmin: viaAdmin, yes: a.flags.contains("yes"),
                         interactive: false, old: old, existing: nil)
        case .app:
            let atlas = try loadAtlas()
            guard atlas.isActiveDatabase(key.database) else {
                throw RoadError(.usage, "\(key.database) is not an active db line in road-atlas databases.conf")
            }
            let project = projectFor(key, override: a.values["project"], meta: nil)
            try changeApp(key, env: a.values["env"]!, project: project,
                          ords: a.values["ords-url"] ?? atlas.ordsBase(db: key.database), existing: nil)
        }
        d.out(key.description)
    }

    // MARK: API keys (spec Section 7.5a)

    /// Reads an API key value from standard input and removes one trailing newline only.
    func readApiKey(_ key: Key) throws -> String {
        let value = App.trimOneNewline(d.terminal.readStandardInputAll(prompt: "Paste value for \(key.label) (input hidden): ") ?? "")
        guard !value.isEmpty else {
            throw RoadError(.usage, "no value on standard input for \(key). Pipe the API key in; nothing was changed.")
        }
        handledValues.append(value)
        return value
    }

    /// Removes one trailing "\n" or "\r\n", and nothing else. Works on Unicode scalars, because
    /// Swift counts "\r\n" as a single Character.
    static func trimOneNewline(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        if scalars.last == "\n" {
            scalars.removeLast()
            if scalars.last == "\r" { scalars.removeLast() }
        }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars)
        return String(out)
    }

    func storeApiKey(_ key: Key, value: String, note: String?, existing: ItemAttributes?) throws {
        let meta = ApiKeyMeta(set_at: Clock.iso8601(d.now()), note: note)
        try d.store.write(service: key.service, account: key.account, password: value, label: key.label,
                          comment: comment(), generic: Meta.encode(meta))
        d.err("road-secrets: stored \(key)")
    }

    /// `set` for an API key: replace the value by hand, keeping the note. No previous item.
    func setApiKey(_ key: Key) throws {
        let attributes = try existing(key)
        let note = Meta.decode(ApiKeyMeta.self, attributes.generic)?.note
        try storeApiKey(key, value: try readApiKey(key), note: note, existing: attributes)
    }

    // MARK: Store helpers

    func password(_ key: Key) throws -> String {
        try password(service: key.service, account: key.account, key: key.description)
    }

    func password(service: String, account: String, key: String) throws -> String {
        guard let value = try d.store.read(service: service, account: account) else {
            throw RoadError(.notFound, "no entry for \(key)")
        }
        return value
    }

    func comment() -> String { "set \(Clock.day(d.now()))" }

    /// Copies the current value to the previous item (Section 5.4).
    func keepPrevious(_ key: Key, value: String, attributes: ItemAttributes) throws {
        try d.store.write(service: key.previousService, account: key.account, password: value,
                          label: "\(key.label) (previous)", comment: attributes.comment, generic: attributes.generic)
    }

    /// Puts the entry back as it was before `set` began (Section 7.4, step 8).
    func restore(_ key: Key, value: String?, attributes: ItemAttributes?) {
        if let value, let attributes {
            try? d.store.write(service: key.service, account: key.account, password: value,
                               label: attributes.label, comment: attributes.comment, generic: attributes.generic)
        } else {
            try? d.store.delete(service: key.service, account: key.account)
        }
        try? d.store.delete(service: key.previousService, account: key.account)
    }

    func loadAtlas() throws -> Atlas {
        try Atlas.load(root: Atlas.locate(environment: d.environment, home: d.home))
    }

    func sqlcl() throws -> SQLcl { try SQLcl(runner: d.runner, environment: d.environment) }

    // MARK: init, list, delete

    func initCheck() throws {
        let service = "road-secrets-init-check"
        let probe = d.generator.generate()
        try d.store.write(service: service, account: "road", password: probe, label: "road-secrets init check",
                          comment: "temporary", generic: nil)
        let back = try d.store.read(service: service, account: "road")
        try d.store.delete(service: service, account: "road")
        guard back == probe else { throw RoadError(.keychain, "the login keychain did not return what was written") }
        d.out("road-secrets: login keychain OK")
    }

    /// Version 2 entries, and version 1 entries under their old keys (Sections 7.2 and 5.8).
    func list(prefix: String?, all: Bool) throws {
        var prefixes = [Key.servicePrefix, LegacyKey.servicePrefix]
        if all { prefixes += [Key.previousPrefix, LegacyKey.previousPrefix] }
        let rows = try d.store.list(prefixes: prefixes).compactMap { item -> (key: String, label: String, previous: Bool, item: ItemAttributes)? in
            if let p = Key.from(service: item.service, account: item.account) {
                return (p.key.description, p.key.label, p.previous, item)
            }
            if let p = LegacyKey.from(service: item.service, account: item.account) {
                return (p.key.description, p.key.label, p.previous, item)
            }
            return nil
        }
        .filter { prefix == nil || $0.key.hasPrefix(prefix!) }
        .sorted { ($0.key, $0.previous ? 1 : 0) < ($1.key, $1.previous ? 1 : 0) }
        for row in rows {
            let comment = row.item.comment
            let date = comment.hasPrefix("set ") ? String(comment.dropFirst(4)) : comment
            d.out("\(row.key)\t\(date)\t\(row.label)\(row.previous ? "\t(previous)" : "")")
        }
    }

    func delete(_ key: Key, yes: Bool) throws {
        let current = try d.store.attributes(service: key.service, account: key.account)
        let previous = try d.store.attributes(service: key.previousService, account: key.account)
        guard current != nil || previous != nil else { throw RoadError(.notFound, "no entry for \(key)") }
        if !yes {
            guard d.terminal.isInteractive else {
                throw RoadError(.usage, "standard input is not a terminal: pass --yes to delete \(key)")
            }
            guard d.terminal.confirm("Delete \(key)? This changes nothing in the database, SQLcl or config/local.env.") else {
                throw RoadError(.usage, "not deleted")
            }
        }
        try d.store.delete(service: key.service, account: key.account)
        try d.store.delete(service: key.previousService, account: key.account)
        d.out("deleted \(key)")
    }

    // MARK: rename (spec Section 7.10a)

    /// Gives an entry a new key, keeping its password. Changes nothing outside the Keychain.
    func rename(_ oldText: String, _ newText: String, ordsUrl: String?) throws {
        let old: (kind: Kind, service: String, previous: String, name: String, app: String, env: String?)
        if let l = LegacyKey.parse(oldText) {
            old = (l.newKind, l.service, l.previousService, l.name, l.app, l.env)
        } else {
            let k = try Key.parse(oldText)
            old = (k.kind, k.service, k.previousService, k.name, k.app, nil)
        }
        guard LegacyKey.parse(newText) == nil else { throw RoadError(.usage, "the new key must be a version 2 key") }
        let new = try Key.parse(newText)
        guard let attributes = try d.store.attributes(service: old.service, account: old.name) else {
            throw RoadError(.notFound, "no entry for \(oldText)")
        }
        guard try d.store.attributes(service: new.service, account: new.account) == nil else {
            throw RoadError(.usage, "\(new) already exists")
        }
        guard new.kind == old.kind else {
            throw RoadError(.usage, "\(oldText) is a \(old.kind.rawValue) entry, so the new key must start \(old.kind.rawValue)/")
        }
        guard new.name == old.name else { throw RoadError(.usage, "the new key must keep the name \(old.name)") }
        guard ordsUrl == nil || new.kind == .app else { throw RoadError(.usage, "--ords-url is only for app keys") }
        guard try d.store.attributes(service: old.previous, account: old.name) == nil else {
            throw RoadError(.usage,
                "\(oldText) has a previous item, so a change did not finish. Run sync on it first, or delete the previous item.")
        }

        var meta = (attributes.generic.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        switch new.kind {
        case .db:
            guard let db = meta["db"] as? String, db == new.database else {
                throw RoadError(.usage, "the entry's database is \((meta["db"] as? String) ?? "not stored"), not \(new.database)")
            }
        case .app:
            guard new.app == old.app else { throw RoadError(.usage, "the new key must keep the app \(old.app)") }
            if let env = old.env { meta["env"] = env }
            let oldUrl = meta["ords_url"] as? String
            var url = ordsUrl
            if url == nil {
                url = try loadAtlas().ordsBase(db: new.database)
                if url == nil {
                    d.err("warning: road-atlas has no host for \(new.database), so the stored ORDS URL is kept")
                    url = oldUrl
                }
            }
            if url != oldUrl { d.err("ORDS URL changed from \(oldUrl ?? "(none)") to \(url ?? "(none)")") }
            meta["ords_url"] = url
        case .apikey:
            break
        }
        let value = try password(service: old.service, account: old.name, key: oldText)
        let generic = meta.isEmpty ? attributes.generic
            : try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])

        do {
            try d.store.write(service: new.service, account: new.account, password: value, label: new.label,
                              comment: attributes.comment, generic: generic)
            guard try d.store.read(service: new.service, account: new.account) == value else {
                throw RoadError(.keychain, "the new entry did not read back the same password")
            }
        } catch {
            try? d.store.delete(service: new.service, account: new.account)
            throw (error as? RoadError) ?? RoadError(.keychain, "could not write \(new)")
        }
        try d.store.delete(service: old.service, account: old.name)
        d.out(new.description)
    }

    // MARK: db keys

    struct DbTarget {
        let meta: DbMeta?
        let connection: String
        let wallet: String
        let tns: String
        let db: String
    }

    /// Section 7.4, step 1.
    func resolveDb(_ key: Key, _ values: [String: String]?, atlas: Atlas) throws -> DbTarget {
        let existing = try d.store.attributes(service: key.service, account: key.account)
        let meta = Meta.decode(DbMeta.self, existing?.generic)
        let connection = values?["connection"] ?? meta?.connection ?? meta?.sqlcl_connections.first
        let wallet = values?["wallet"] ?? meta?.wallet
        let tns = values?["tns"] ?? meta?.tns
        let missing = [("--connection", connection), ("--wallet", wallet), ("--tns", tns)]
            .filter { $0.1 == nil }.map(\.0)
        guard missing.isEmpty, let connection, let wallet, let tns else {
            if values == nil {
                throw RoadError(.usage, "\(key) has no stored connection details. Delete it and add it again.")
            }
            throw RoadError(.usage, "add for a db key needs \(missing.joined(separator: ", "))")
        }
        guard WalletZip.exists(wallet) else { throw RoadError(.usage, "wallet not found: \(wallet)") }
        guard WalletZip.defines(try WalletZip.tnsnames(wallet, runner: d.runner), alias: tns) else {
            throw RoadError(.usage, "the wallet's tnsnames.ora does not define \(tns)")
        }
        guard let db = databaseName(fromConnectString: tns) else {
            throw RoadError(.usage, "cannot derive a database name from \(tns): expected a _high, _medium, _low, _tp or _tpurgent suffix")
        }
        guard db == key.database else {
            throw RoadError(.usage, "\(tns) is on database \(db), not \(key.database): --db must be \(db)")
        }
        guard atlas.isActiveDatabase(db) else {
            throw RoadError(.usage, "\(db) is not an active db line in road-atlas databases.conf")
        }
        return DbTarget(meta: meta, connection: connection, wallet: wallet, tns: tns, db: db)
    }

    /// Section 7.4, step 4.
    func discover(_ key: Key, db: String, sql: SQLcl) throws -> [SavedConnection] {
        Connmgr.matching(try sql.discover(), user: key.name, db: db)
    }

    /// `set` for an existing db key: everything comes from the entry.
    func setDb(_ key: Key, viaAdmin: Bool, yes: Bool) throws {
        let attributes = try existing(key)
        let atlas = try loadAtlas()
        let target = try resolveDb(key, nil, atlas: atlas)
        let old = viaAdmin ? nil : try password(key)
        try changeDb(key, target: target, viaAdmin: viaAdmin, yes: yes,
                     interactive: d.terminal.isInteractive, old: old, existing: attributes)
    }

    /// Section 7.4, steps 2 to 10. `old` is the current password, unless `viaAdmin`.
    /// `existing` is the current entry, or nil when `add` creates it.
    func changeDb(_ key: Key, target: DbTarget, viaAdmin: Bool, yes: Bool, interactive: Bool,
                  old: String?, existing: ItemAttributes?) throws {
        let sql = try sqlcl()

        // Step 2.
        let named = try sql.show(target.connection)
        guard named.logsIn(as: key.name) else {
            throw RoadError(.usage, "connection \(target.connection) logs in as \(named.loginUser), not \(key.name)")
        }

        // Step 3: the key form gives each database one ADMIN entry (Section 5.5).
        if key.isAdmin && viaAdmin {
            throw RoadError(.usage, "--via-admin cannot be used on the ADMIN entry itself")
        }

        // Step 4.
        let found = try discover(key, db: target.db, sql: sql)
        d.err("\(found.count) saved connection(s) log in as \(key.name) on \(target.db): \(found.map(\.name).joined(separator: ", "))")
        if found.count > 1 && !yes {
            guard interactive else {
                throw RoadError(.usage, "\(found.count) connections would be re-saved: pass --yes")
            }
            guard d.terminal.confirm("Change the password and re-save all \(found.count)?") else {
                throw RoadError(.usage, "nothing changed")
            }
        }

        // Step 5: ADMIN, when asked for.
        let current = existing == nil ? nil : try d.store.read(service: key.service, account: key.account)
        let admin = viaAdmin ? try adminEntry(db: target.db) : nil
        guard viaAdmin || old != nil else { throw RoadError(.usage, "no current password for \(key.name)") }

        let zip = try WalletZip.prepare(target.wallet, runner: d.runner)
        defer { zip.remove() }
        let adminZip = try admin.map { try WalletZip.prepare($0.meta.wallet, runner: d.runner) }
        defer { adminZip?.remove() }

        // Step 6: store the new value first.
        let new = d.generator.generate(avoiding: [key.name])
        if let current, let existing { try keepPrevious(key, value: current, attributes: existing) }
        let meta = DbMeta(set_at: Clock.iso8601(d.now()), db: target.db, sqlcl_connections: found.map(\.name),
                          wallet: target.wallet, tns: target.tns, connection: target.connection)
        try d.store.write(service: key.service, account: key.account, password: new, label: key.label,
                          comment: comment(), generic: Meta.encode(meta))
        let secrets = [new, old, admin?.password].compactMap { $0 }

        // Step 7. The self-change logs in directly as NAME with the old password, not through the
        // saved connection: a proxy connection would log in as its proxy schema instead.
        let body: String
        let expected: String
        if let admin, let adminZip {
            body = SQLcl.connect(zip: adminZip.path, login: "ADMIN", password: admin.password, tns: admin.meta.tns)
                + "\n" + SQLcl.alterUser(key.name, password: new, replacing: nil)
            expected = "ADMIN"
        } else {
            body = SQLcl.connect(zip: zip.path, login: key.name, password: old!, tns: target.tns)
                + "\n" + SQLcl.alterUser(key.name, password: new, replacing: old)
            expected = key.name
        }
        let result = try sql.run(body, secrets: secrets)
        guard result.ok, result.users.first?.uppercased() == expected else {
            // Step 8.
            restore(key, value: current, attributes: existing)
            throw RoadError(.external, "the password was not changed. SQLcl said:\n\(result.output)")
        }
        try d.store.delete(service: key.previousService, account: key.account)

        // Step 9.
        let failed = try resave(found, password: new, zip: zip.path, sql: sql, secrets: secrets)
        if !failed.isEmpty {
            throw RoadError(.external,
                "the database and the Keychain have the new password, but these connections were not re-saved: \(failed.joined(separator: ", ")). Run: road-secrets sync \(key)")
        }

        // Step 10.
        d.err("road-secrets: set \(key). Re-saved \(found.count) connection(s).")
    }

    /// The ADMIN entry for a database, `db/<database>/ADMIN` (Section 5.5).
    func adminEntry(db: String) throws -> (password: String, meta: DbMeta) {
        let key = Key.db(db, "ADMIN")
        guard let attributes = try d.store.attributes(service: key.service, account: key.account),
              let meta = Meta.decode(DbMeta.self, attributes.generic),
              let value = try d.store.read(service: key.service, account: key.account) else {
            throw RoadError(.usage, "no ADMIN entry for \(db). Add \(key) first.")
        }
        return (value, meta)
    }

    /// Re-saves each connection with `-cloudconfig ... -replace`, then runs `connmgr test` on the
    /// ones that saved (Section 8.1). Returns the names that failed either step.
    func resave(_ connections: [SavedConnection], password: String, zip: String, sql: SQLcl,
                secrets: [String]) throws -> [String] {
        var failed: [String] = []
        var items: [(id: String, body: String)] = []
        for c in connections {
            guard !c.connectString.contains("("), !c.connectString.isEmpty else {
                d.err("cannot re-save \(c.name): its connect string is not a TNS name")
                failed.append(c.name)
                continue
            }
            items.append((c.name, SQLcl.resave(zip: zip, name: c.name, login: c.user, password: password,
                                               tns: c.connectString)))
        }
        let results = try sql.runEach(items, secrets: secrets)
        var saved: [String] = []
        for c in connections where !failed.contains(c.name) {
            guard let r = results[c.name], r.failures.isEmpty,
                  r.users.first?.uppercased() == c.sessionUser else {
                d.err("re-save failed for \(c.name):\n\(results[c.name]?.output ?? "")")
                failed.append(c.name)
                continue
            }
            saved.append(c.name)
        }
        let untested = try sql.test(saved)
        for name in untested { d.err("connmgr test failed for \(name)") }
        return failed + untested
    }

    func syncDb(_ key: Key) throws {
        _ = try existing(key)
        let value = try password(key)
        let atlas = try loadAtlas()
        let target = try resolveDb(key, nil, atlas: atlas)
        let sql = try sqlcl()
        let found = try discover(key, db: target.db, sql: sql)
        let zip = try WalletZip.prepare(target.wallet, runner: d.runner)
        defer { zip.remove() }
        let failed = try resave(found, password: value, zip: zip.path, sql: sql, secrets: [value])
        if var meta = target.meta, let attrs = try d.store.attributes(service: key.service, account: key.account) {
            meta.sqlcl_connections = found.map(\.name)
            try d.store.write(service: key.service, account: key.account, password: value, label: attrs.label,
                              comment: attrs.comment, generic: Meta.encode(meta))
        }
        guard failed.isEmpty else {
            throw RoadError(.external, "\(failed.count) of \(found.count) connection(s) failed: \(failed.joined(separator: ", "))")
        }
        d.out("road-secrets: synced \(key) to \(found.count) connection(s); connmgr test passed for all")
    }

    func checkDb(_ key: Key) throws {
        _ = try existing(key)
        let value = try password(key)
        let atlas = try loadAtlas()
        let target = try resolveDb(key, nil, atlas: atlas)
        let sql = try sqlcl()
        let zip = try WalletZip.prepare(target.wallet, runner: d.runner)
        defer { zip.remove() }
        var problems: [String] = []

        let direct = try sql.run(SQLcl.connect(zip: zip.path, login: key.name, password: value, tns: target.tns)
                                 + "\nselect 1 from dual;", secrets: [value])
        if direct.ok && direct.users.first?.uppercased() == key.name {
            d.out("ok: the Keychain password logs in as \(key.name) on \(target.tns)")
        } else {
            d.out("FAILED: the Keychain password does not log in as \(key.name) on \(target.tns)\n\(direct.output)")
            problems.append("Keychain password")
        }

        let found = try discover(key, db: target.db, sql: sql)
        let failed = try sql.test(found.map(\.name))
        d.out("\(found.count - failed.count) of \(found.count) saved connection(s) pass connmgr test")
        for name in failed { d.out("FAILED: \(name)") }
        if !failed.isEmpty { problems.append("\(failed.count) connection(s)") }
        guard problems.isEmpty else { throw RoadError(.external, "check failed: \(problems.joined(separator: ", "))") }
    }

    // MARK: app keys

    /// The project folder for an app key: `--project`, else the stored one, else
    /// `$ROAD_PROJECTS/<app>`, else `~/Projects/<app>`. Works from any folder.
    func projectFor(_ key: Key, override: String?, meta: AppMeta?) -> URL {
        if let override { return URL(fileURLWithPath: override).standardizedFileURL }
        if let stored = meta?.project { return URL(fileURLWithPath: stored) }
        if let base = d.environment["ROAD_PROJECTS"], !base.isEmpty {
            return URL(fileURLWithPath: base).appendingPathComponent(key.app)
        }
        return d.home.appendingPathComponent("Projects").appendingPathComponent(key.app)
    }

    /// `set` for an existing app key. The environment and ORDS URL come from the metadata.
    func setApp(_ key: Key, projectOverride: String?) throws {
        let attributes = try existing(key)
        guard let meta = Meta.decode(AppMeta.self, attributes.generic) else {
            throw RoadError(.usage, "\(key) has no env stored. Delete it and add it again.")
        }
        try changeApp(key, env: meta.env, project: projectFor(key, override: projectOverride, meta: meta),
                      ords: meta.ords_url, existing: attributes)
    }

    /// Section 7.5. `existing` is the current entry, or nil when `add` creates it.
    func changeApp(_ key: Key, env: String, project: URL, ords: String?, existing: ItemAttributes?) throws {
        // Step 1.
        guard project.lastPathComponent == key.app else {
            throw RoadError(.usage, "the project \(project.path) is not \(key.app)")
        }
        let script = project.appendingPathComponent("bin/set-principal-password.sh")
        guard FileManager.default.isExecutableFile(atPath: script.path) else {
            throw RoadError(.usage, "\(script.path) not found. Give --project if the app is somewhere else.")
        }

        // Step 2.
        d.err("warning: every live session for \(key.label) (\(env)) will end.")

        // Step 3.
        let current = existing == nil ? nil : try d.store.read(service: key.service, account: key.account)
        if let current, let existing { try keepPrevious(key, value: current, attributes: existing) }
        let new = d.generator.generate(avoiding: [key.name])
        let newMeta = AppMeta(set_at: Clock.iso8601(d.now()), env: env, project: project.path, ords_url: ords)
        try d.store.write(service: key.service, account: key.account, password: new, label: key.label,
                          comment: comment(), generic: Meta.encode(newMeta))

        // Step 4: the password goes in twice on standard input, never as an argument.
        let result = try d.runner.run(script.path, ["--env", env, "--subject", key.name],
                                      stdin: "\(new)\n\(new)\n", environment: d.environment, directory: project)
        guard result.status == 0 else {
            // Step 5.
            restore(key, value: current, attributes: existing)
            throw RoadError(.external,
                "set-principal-password.sh failed (exit \(result.status)); nothing changed:\n\(scrub(result.output, secrets: [new]))")
        }
        try d.store.delete(service: key.previousService, account: key.account)

        // Step 6.
        let note = try updateLocalEnv(key, project: project, password: new)

        // Step 7.
        d.err("road-secrets: set \(key). \(note)")
    }

    /// Section 7.12. Returns a one-line description of what happened.
    func updateLocalEnv(_ key: Key, project: URL, password: String) throws -> String {
        let outcome: LocalEnv.Outcome
        do {
            outcome = try LocalEnv.update(project: project, name: key.name, password: password,
                                          isIgnored: d.isLocalEnvIgnored)
        } catch let error as RoadError {
            throw RoadError(.external,
                "the app user and the Keychain have the new password, but config/local.env was not updated: \(error.message) Then run: road-secrets sync \(key)")
        }
        switch outcome {
        case .missing:
            return "No config/local.env: copy config/local.env.example and run road-secrets sync \(key) (road-atlas D-03)."
        case .otherPrincipal(let other):
            return "config/local.env names \(other), so it was not changed."
        case .updated:
            return "config/local.env updated."
        }
    }

    func syncApp(_ key: Key, projectOverride: String?) throws {
        let attributes = try existing(key)
        let value = try password(key)
        let project = projectFor(key, override: projectOverride,
                                 meta: Meta.decode(AppMeta.self, attributes.generic))
        d.out("road-secrets: \(try updateLocalEnv(key, project: project, password: value))")
    }

    func checkApp(_ key: Key, projectOverride: String?) throws {
        let attributes = try existing(key)
        let value = try password(key)
        let meta = Meta.decode(AppMeta.self, attributes.generic)
        let projectPath = projectFor(key, override: projectOverride, meta: meta).path
        var problems: [String] = []

        // 1. The login endpoint.
        if let base = meta?.ords_url {
            let project = projectPath
            let config = (try? String(contentsOfFile: "\(project)/road.config", encoding: .utf8)) ?? ""
            guard let apiBase = LocalEnv.value(of: "API_BASE_PATH", in: config), !apiBase.isEmpty else {
                throw RoadError(.external, "API_BASE_PATH not found in \(project)/road.config")
            }
            var trimmed = base
            while trimmed.hasSuffix("/") { trimmed.removeLast() }
            guard let url = URL(string: "\(trimmed)/\(apiBase)/jwt-auth/login") else {
                throw RoadError(.usage, "invalid ORDS URL \(base)")
            }
            let (status, body) = try d.login.login(url: url, username: key.name, password: value)
            let token = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["access_token"] as? String
            switch status {
            case 200 where !(token ?? "").isEmpty:
                d.out("ok: scaffold login as \(key.name) at \(url.absoluteString)")
            case 404:
                d.out("FAILED: \(url.absoluteString) returned 404: the scaffold login is not deployed (the app may use external OIDC)")
                problems.append("login endpoint")
            default:
                d.out("FAILED: scaffold login returned HTTP \(status)")
                problems.append("login")
            }
        } else {
            d.out("skipped: no ORDS URL stored for this key")
        }

        // 2. config/local.env.
        do {
            let file = "\(projectPath)/config/local.env"
            if let text = try? String(contentsOfFile: file, encoding: .utf8), LocalEnv.testPrincipal(text) == key.name {
                if LocalEnv.value(of: "ROAD_TEST_PASSWORD", in: text) == value {
                    d.out("ok: config/local.env matches the Keychain")
                } else {
                    d.out("FAILED: config/local.env does not match the Keychain. Run: road-secrets sync \(key)")
                    problems.append("config/local.env")
                }
            }
        }
        guard problems.isEmpty else { throw RoadError(.external, "check failed: \(problems.joined(separator: ", "))") }
    }
}
