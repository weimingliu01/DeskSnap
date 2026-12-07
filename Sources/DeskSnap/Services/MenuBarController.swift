import AppKit
import DeskSnapCore
import SwiftUI

/// Native AppKit menu bar controller (`NSStatusItem` + `NSPopover`).
/// Avoids SwiftUI `MenuBarExtra(isInserted:)` AppGraph crashes on newer macOS versions
/// and releases the SwiftUI hosting view completely whenever the popover closes (keeping idle RAM tiny).
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private weak var appState: AppState?

    func configure(visible: Bool, appState: AppState) {
        self.appState = appState
        if visible {
            installStatusItemIfNeeded()
        } else {
            removeStatusItem()
        }
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "DeskSnap")
            img?.isTemplate = true
            button.image = img
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.toolTip = "DeskSnap — 工作区快照"
        }
        statusItem = item
    }

    private func removeStatusItem() {
        closePopover()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if let popover, popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button, let appState else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let rootView = MenuBarPopoverView(onClosePopover: { [weak self] in
            self?.closePopover()
        })
        .environmentObject(appState)
        .environmentObject(appState.store)

        let hosting = NSHostingController(rootView: rootView)
        pop.contentViewController = hosting
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover = pop
    }

    func closePopover() {
        popover?.performClose(nil)
        popover?.contentViewController = nil
        popover = nil
    }

    func popoverDidClose(_ notification: Notification) {
        // Release the SwiftUI hosting controller & icon cache immediately on close for minimal idle RAM
        popover?.contentViewController = nil
        popover = nil
        if appState?.mainWindow?.isVisible != true {
            AppIconCache.shared.purge()
        }
    }
}
