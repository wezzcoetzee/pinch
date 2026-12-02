extension Config {
    /// What "Edit Shortcuts…" writes the first time, so there is something to edit.
    public static var template: String {
        var out = """
            # Pinch global shortcuts. After saving, choose "Reload Shortcuts" from the
            # menu bar icon.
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
