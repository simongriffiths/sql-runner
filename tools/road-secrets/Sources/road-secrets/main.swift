import AppKit
import Foundation
import RoadSecretsCore

// Entry point. All behaviour is in RoadSecretsCore; this file only wires in the real Keychain,
// processes, terminal, network and clipboard.

let runner = SystemProcessRunner()
let dependencies = Dependencies(
    store: LoginKeychain(),
    runner: runner,
    terminal: SystemTerminal(),
    login: URLSessionLogin(),
    generator: PasswordGenerator(),
    environment: ProcessInfo.processInfo.environment,
    home: FileManager.default.homeDirectoryForCurrentUser,
    currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
    now: { Date() },
    out: { print($0) },
    err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
    copyToClipboard: { Clipboard.write($0) },
    isLocalEnvIgnored: Dependencies.gitIgnored(runner: runner)
)

#if ROAD_SECRETS_BUILD_INFO
let buildStamp: BuildStamp? = generatedBuildStamp
#else
let buildStamp: BuildStamp? = nil
#endif

let app = App(dependencies)
app.build = buildStamp
exit(app.main(Array(CommandLine.arguments.dropFirst())))
