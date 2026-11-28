import Foundation
import Darwin

/// Questions asked at the terminal.
public protocol Terminal {
    /// True when standard input is a terminal.
    var isInteractive: Bool { get }
    func confirm(_ question: String) -> Bool
    /// Reads one line from standard input. At a terminal, prints `prompt` to standard error first,
    /// reads with echo off, then prints a newline to standard error. When standard input is not a
    /// terminal, prints nothing, so a password can be piped in. Nil if standard input is empty.
    func readStandardInputSecret(prompt: String) -> String?
    /// Like `readStandardInputSecret`, but when standard input is not a terminal it reads all of
    /// it, exactly as given. Nil if there is nothing at all. Used for API key values.
    func readStandardInputAll(prompt: String) -> String?
}

public struct SystemTerminal: Terminal {
    public init() {}

    public var isInteractive: Bool { isatty(STDIN_FILENO) == 1 }

    public func confirm(_ question: String) -> Bool {
        FileHandle.standardError.write(Data("\(question) [y/N] ".utf8))
        guard let answer = readLine() else { return false }
        return ["y", "yes"].contains(answer.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// One line from the terminal with echo off. The prompt and the closing newline go to
    /// standard error, never standard output.
    func readHiddenLine(prompt: String) -> String? {
        FileHandle.standardError.write(Data(prompt.utf8))
        var saved = termios()
        let haveSettings = tcgetattr(STDIN_FILENO, &saved) == 0
        if haveSettings {
            var hidden = saved
            hidden.c_lflag &= ~tcflag_t(ECHO)
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden)
        }
        let line = readLine(strippingNewline: true)
        if haveSettings { tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved) }
        FileHandle.standardError.write(Data("\n".utf8))
        guard let line, !line.isEmpty else { return nil }
        return line
    }

    public func readStandardInputSecret(prompt: String) -> String? {
        if isInteractive { return readHiddenLine(prompt: prompt) }
        guard let line = readLine(strippingNewline: true), !line.isEmpty else { return nil }
        return line
    }

    public func readStandardInputAll(prompt: String) -> String? {
        if isInteractive { return readHiddenLine(prompt: prompt) }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
    }
}
