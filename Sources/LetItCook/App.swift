import AppKit
import LetItCookCore
import SwiftUI

@main
@MainActor
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--scan") {
            AgentMonitor.printScan()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let controller = Controller()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []
    private var terminating = false
    private var readyToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenuCommands()
        let host = NSHostingController(rootView: MenuView(controller: controller) { [weak self] in self?.openSettings() })
        host.sizingOptions = [.preferredContentSize]
        popover.behavior = .transient
        popover.contentViewController = host
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        updateStatus()

        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in self?.requestQuit() }
            source.resume()
            signalSources.append(source)
        }
        controller.start()
    }

    // An accessory app has no visible menu bar, but AppKit still routes editing
    // shortcuts through its main menu when the settings window is key.
    private func installMenuCommands() {
        let menu = NSMenu()
        let appMenu = NSMenu(title: "Let It Cook")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit Let It Cook", action: #selector(requestQuit), keyEquivalent: "q").target = self
        let edit = NSMenu(title: "Edit")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        for (title, command, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
                                       ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(command), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
    }

    private func updateStatus() {
        withObservationTracking {
            let status = controller.status
            item.button?.image = NSImage(systemSymbolName: status.barIcon, accessibilityDescription: "Let It Cook, " + status.title)
            item.button?.toolTip = "Let It Cook · " + status.title + "\n" + status.detail
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateStatus() }
        }
    }

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        controller.requestTick()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func openSettings() {
        popover.performClose(nil)
        controller.refreshSettings()
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(controller: controller)))
            window.title = "Let It Cook Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        controller.commitAgentNames()
    }

    // Finish cleanup before terminate() or AppKit’s nested event loop blocks the
    // main queue when a signal initiates the quit.
    @objc func requestQuit() {
        guard !terminating else { return }
        prepareToTerminate(replyToAppKit: false)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if readyToQuit { return .terminateNow }
        guard !terminating else { return .terminateCancel }
        prepareToTerminate(replyToAppKit: true)
        return .terminateLater
    }

    private func prepareToTerminate(replyToAppKit: Bool) {
        terminating = true
        controller.commitAgentNames()
        Task {
            readyToQuit = await controller.prepareForQuit()
            terminating = false
            if replyToAppKit {
                NSApp.reply(toApplicationShouldTerminate: readyToQuit)
            } else if readyToQuit {
                NSApp.terminate(nil)
            }
        }
    }
}
