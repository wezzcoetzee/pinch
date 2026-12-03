extension Config {
    /// What Settings writes the first time it changes a shortcut, or opens the file.
    public static var template: String {
        var out = """
            # Pinch global shortcuts. Settings… in the menu bar menu changes them for you.
            # After editing this file by hand, open Settings… again to load it.
            #
            # Modifiers: ctrl, shift, alt (option), cmd. Keys: letters, digits, F1-F12,
            # space, and names like Backquote or Minus. "" turns a shortcut off.
            # Only the [shortcuts] table below is read, not dotted keys or inline tables.

            [shortcuts]

            """
        for action in Action.allCases {
            let value = action.defaultShortcut ?? ""
            let comment = value.isEmpty ? "# " : ""
            out += "\(comment)\(action.rawValue) = \"\(value)\"\n"
        }
        return out
    }
}
