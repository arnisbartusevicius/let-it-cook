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
        // Two copies (for example, Applications and the DMG) must not race over pmset.
        if let id = Bundle.main.bundleIdentifier,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated && $0.isFinishedLaunching }) {
            running.activate()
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
enum MenuBarIcon {
    // Only reserve room for the symbol. AppKit supplies both outer margins.
    static let width: CGFloat = 16

    static func configure(_ button: NSStatusBarButton) {
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
    }

    static func image(named symbol: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let controller = Controller()
    private let item = NSStatusBar.system.statusItem(withLength: MenuBarIcon.width)
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []
    private var terminating = false
    private var readyToQuit = false
    private var lastStatus: Status?
    private var pendingIcon: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenuCommands()
        let host = NSHostingController(rootView: MenuView(controller: controller) { [weak self] in self?.openSettings() })
        host.sizingOptions = []
        host.preferredContentSize = MenuView.size
        popover.behavior = .transient
        popover.contentViewController = host
        popover.contentSize = MenuView.size
        popover.delegate = self
        if let button = item.button { MenuBarIcon.configure(button) }
        configureTracking()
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
            if lastStatus != status {
                let title = "Let It Cook · " + status.title
                pendingIcon?.cancel()
                if status.style == .checking && lastStatus != nil {
                    pendingIcon = Task { [weak self] in
                        try? await Task.sleep(for: Status.checkDelay)
                        guard !Task.isCancelled else { return }
                        self?.setSymbol(status.barIcon)
                    }
                } else {
                    setSymbol(status.barIcon)
                }
                item.button?.toolTip = title + "\n" + status.detail
                item.button?.setAccessibilityLabel(title)
                item.button?.setAccessibilityHelp(status.detail)
                lastStatus = status
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateStatus() }
        }
    }

    private func setSymbol(_ symbol: String) {
        item.button?.image = MenuBarIcon.image(named: symbol)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Make Settings reachable from Finder even when the menu bar is crowded.
        openSettings()
        return false
    }

    private func configureTracking() {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            item.expandedInterfaceDelegate = self
            return
        }
        #endif
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    private func showPopover() {
        guard let button = item.button else { return }
        controller.requestTick()
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            item.expandedInterfaceSession?.cancel()
        }
        #endif
    }

    @objc private func openSettings() {
        popover.performClose(nil)
        // A Finder reopen can show a background window without making it key.
        controller.refreshSettings()
        if settingsWindow == nil {
            let window = SettingsView.makeWindow(controller: controller)
            window.title = "Let It Cook Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if settingsWindow?.isVisible == true { controller.refreshSettings() }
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

#if compiler(>=6.4)
@available(macOS 27, *)
extension AppDelegate: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        showPopover()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        popover.animates = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.performClose(nil)
    }
}
#endif
