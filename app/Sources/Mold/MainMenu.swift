import AppKit

/// Mold has no menu bar of its own, but the Command shortcuts in its windows and file dialogs
/// come from this menu.
@MainActor
enum MainMenu {
  /// `target` answers About, Settings and Choose Files.
  static func make(target: MoldMenu) -> NSMenu {
    let main = NSMenu()

    let app = add("Mold", to: main)
    app.addItem(withTitle: "About Mold", action: #selector(MoldMenu.showAbout), keyEquivalent: "").target = target
    app.addItem(.separator())
    app.addItem(withTitle: "Settings…", action: #selector(MoldMenu.showSettings), keyEquivalent: ",").target = target
    app.addItem(.separator())
    app.addItem(withTitle: "Hide Mold", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    others.keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Quit Mold", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    let file = add("File", to: main)
    file.addItem(withTitle: "Choose Files…", action: #selector(MoldMenu.chooseFiles), keyEquivalent: "o").target = target
    file.addItem(.separator())
    file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

    let edit = add("Edit", to: main)
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

    let window = add("Window", to: main)
    window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    window.addItem(.separator())
    window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
    NSApp.windowsMenu = window
    return main
  }

  private static func add(_ title: String, to main: NSMenu) -> NSMenu {
    let menu = NSMenu(title: title)
    main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
    return menu
  }
}
