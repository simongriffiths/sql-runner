import AppKit

/// Writes a secret to a pasteboard (spec Section 7.8).
public enum Clipboard {
    /// The nspasteboard.org marker that tells clipboard managers not to record or show an item.
    public static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Puts `value` on `board` as a string, with the concealed marker on the same item.
    public static func write(_ value: String, to board: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(value, forType: .string),
              item.setData(Data(), forType: concealedType) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }
}
