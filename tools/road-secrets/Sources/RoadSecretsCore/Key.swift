import Foundation

public enum Kind: String, CaseIterable, Sendable {
    case db
    /// A road-kit principal: a login user in an app's `ROAD_PRINCIPALS`. Called `principal` in version 1.
    case app
    /// An API key for an outside service: stored, never generated or applied (spec v1.7).
    case apikey
}

/// A key (spec Section 5.1): `db/<database>/<USER>`, `app/<database>/<app>/<USER>` or
/// `apikey/<owner>/<NAME>`. `scope` holds the segments between the kind and the last one.
public struct Key: Equatable, Hashable, CustomStringConvertible, Sendable {
    public let kind: Kind
    public let scope: [String]
    public let name: String

    public static let servicePrefix = "road-secrets/"
    public static let previousPrefix = "road-secrets-previous/"

    public static func db(_ database: String, _ name: String) -> Key { Key(kind: .db, scope: [database], name: name) }
    public static func app(_ database: String, _ app: String, _ name: String) -> Key {
        Key(kind: .app, scope: [database, app], name: name)
    }
    public static func apikey(_ owner: String, _ name: String) -> Key { Key(kind: .apikey, scope: [owner], name: name) }

    /// The database, for db and app keys.
    public var database: String { scope[0] }
    /// The app's repository name, for app keys.
    public var app: String { kind == .app ? scope[1] : "" }
    /// The owner, for API keys.
    public var owner: String { scope[0] }

    var path: String { ([kind.rawValue] + scope).joined(separator: "/") }
    public var description: String { "\(path)/\(name)" }
    /// Keychain service of the current entry (Section 5.2).
    public var service: String { Key.servicePrefix + path }
    /// Keychain service of the previous value, kept while a change is in progress (Section 5.4).
    public var previousService: String { Key.previousPrefix + path }
    public var account: String { name }
    public var label: String {
        switch kind {
        case .db: return "\(name) on \(database)"
        case .app: return "\(name) for \(app) on \(database)"
        case .apikey: return "\(name) API key for \(owner)"
        }
    }
    public var isAdmin: Bool { kind == .db && name == "ADMIN" }

    /// The `add` command that creates this key, for messages.
    public var addCommand: String {
        switch kind {
        case .db:
            return "road-secrets add --kind db --db \(database) --name \(name) --connection <name> --wallet <zip|dir> --tns <name>"
        case .app:
            return "road-secrets add --kind app --db \(database) --app \(app) --name \(name) --env <env>"
        case .apikey:
            return "road-secrets add --kind apikey --owner \(owner) --name \(name)"
        }
    }

    /// Parses and validates a version 2 key. Any broken rule is exit 2, and so is a version 1 key,
    /// which only list, get, copy and rename accept (Section 5.8).
    public static func parse(_ text: String) throws -> Key {
        if LegacyKey.parse(text) != nil {
            throw RoadError(.usage,
                "\(text) is a version 1 key. Give it a version 2 name first: road-secrets rename \(text) <new-key>")
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let form = "db/<database>/<USER>, app/<database>/<app>/<USER> or apikey/<owner>/<NAME>"
        guard let kindText = parts.first, let kind = Kind(rawValue: kindText),
              parts.count == (kind == .app ? 4 : 3) else {
            throw RoadError(.usage, "invalid key '\(text)': expected \(form)")
        }
        let scope = Array(parts[1..<(parts.count - 1)])
        guard scope.allSatisfy(isSegment) else {
            throw RoadError(.usage,
                "invalid key '\(text)': database, app and owner must be lowercase letters, digits and hyphens")
        }
        let name = parts[parts.count - 1]
        guard isName(name) else {
            throw RoadError(.usage,
                "invalid key '\(text)': USER or NAME must be uppercase letters, digits and _ . @ $ # - (lowercase is rejected, not converted)")
        }
        return Key(kind: kind, scope: scope, name: name)
    }

    /// Rebuilds a version 2 key from a Keychain service and account, as `list` finds them.
    /// Returns nil for items that are not version 2 entries.
    public static func from(service: String, account: String) -> (key: Key, previous: Bool)? {
        guard let (rest, previous) = strip(service, current: servicePrefix, previous: previousPrefix),
              let key = try? parse("\(rest)/\(account)") else { return nil }
        return (key, previous)
    }

    static func strip(_ service: String, current: String, previous: String) -> (String, Bool)? {
        if service.hasPrefix(previous) { return (String(service.dropFirst(previous.count)), true) }
        if service.hasPrefix(current) { return (String(service.dropFirst(current.count)), false) }
        return nil
    }

    static func isSegment(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { c in
            ("a"..."z").contains(c) || ("0"..."9").contains(c) || c == "-"
        }
    }

    static func isName(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { c in
            ("A"..."Z").contains(c) || ("0"..."9").contains(c) || "_.@$#-".unicodeScalars.contains(c)
        }
    }
}

/// A key under version 1 names, `road/<app>/<env>/<db|principal|apikey>/<NAME>` (Section 5.8).
/// Only list, get, copy and rename accept one.
public struct LegacyKey: Equatable, CustomStringConvertible, Sendable {
    public let app: String
    public let env: String
    public let kind: String
    public let name: String

    public static let servicePrefix = "road/"
    public static let previousPrefix = "road-previous/"

    public var description: String { "road/\(app)/\(env)/\(kind)/\(name)" }
    public var service: String { "road/\(app)/\(env)/\(kind)" }
    public var previousService: String { "road-previous/\(app)/\(env)/\(kind)" }
    public var account: String { name }
    public var label: String { "\(app) \(env) \(kind) \(name) (old name: rename it)" }
    /// The version 2 kind: `principal` becomes `app`.
    public var newKind: Kind { kind == "principal" ? .app : Kind(rawValue: kind)! }

    public static func parse(_ text: String) -> LegacyKey? {
        let p = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 5, p[0] == "road", Key.isSegment(p[1]), Key.isSegment(p[2]),
              ["db", "principal", "apikey"].contains(p[3]), Key.isName(p[4]) else { return nil }
        return LegacyKey(app: p[1], env: p[2], kind: p[3], name: p[4])
    }

    public static func from(service: String, account: String) -> (key: LegacyKey, previous: Bool)? {
        guard let (rest, previous) = Key.strip(service, current: servicePrefix, previous: previousPrefix),
              let key = parse("road/\(rest)/\(account)") else { return nil }
        return (key, previous)
    }
}
