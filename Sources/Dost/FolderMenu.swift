import AppKit

/// Menü, das den Inhalt eines Ordners zeigt. Unterordner werden erst beim Aufklappen geladen.
final class FolderMenu: NSMenu {
    var folderURL: URL?
}

@MainActor
final class FolderMenuProvider: NSObject, NSMenuDelegate {
    static let shared = FolderMenuProvider()

    func makeMenu(for url: URL) -> FolderMenu {
        let menu = FolderMenu(title: url.lastPathComponent)
        menu.folderURL = url
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let folderMenu = menu as? FolderMenu, let url = folderMenu.folderURL else { return }
        folderMenu.removeAllItems()

        let open = NSMenuItem(title: "„\(url.lastPathComponent)“ im Finder öffnen",
                              action: #selector(openItem(_:)), keyEquivalent: "")
        open.target = self
        open.representedObject = url
        open.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folderMenu.addItem(open)
        folderMenu.addItem(.separator())

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let sorted = contents.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        if sorted.isEmpty {
            let empty = NSMenuItem(title: "Leer", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            folderMenu.addItem(empty)
            return
        }

        for child in sorted.prefix(400) {
            let item = NSMenuItem(title: child.lastPathComponent, action: #selector(openItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = child
            let icon = NSWorkspace.shared.icon(forFile: child.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            let values = try? child.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true && values?.isPackage != true {
                item.submenu = makeMenu(for: child)
            }
            folderMenu.addItem(item)
        }
        if sorted.count > 400 {
            let more = NSMenuItem(title: "… und \(sorted.count - 400) weitere", action: nil, keyEquivalent: "")
            more.isEnabled = false
            folderMenu.addItem(more)
        }
    }

    @objc func openItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }
}
