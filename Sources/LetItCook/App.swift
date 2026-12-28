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

enum MenuBarIcon: Equatable {
    case system(String)
    case flame(filled: Bool)

    // Only reserve room for the symbol. AppKit supplies both outer margins.
    static let size = NSSize(width: 16, height: 18)

    @MainActor static func configure(_ button: NSStatusBarButton) {
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.toolTip = nil
    }

    @MainActor var image: NSImage? {
        switch self {
        case .flame(let filled): filled ? MenuFlame.filled : MenuFlame.outline
        case .system(let name): Self.systemImage(named: name)
        }
    }

    @MainActor private static func systemImage(named symbol: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }

        // Keep the menu anchor stable across symbols with different alignment rects.
        let image = NSImage(size: size, flipped: false) { bounds in
            let size = glyph.size
            let scale = min(1, bounds.width / size.width, bounds.height / size.height)
            let w = size.width * scale, h = size.height * scale
            glyph.draw(in: CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h))
            return true
        }
        image.isTemplate = true
        return image
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let controller = Controller()
    private let item = NSStatusBar.system.statusItem(withLength: MenuBarIcon.size.width)
    private var popover: MenuPopover?
    private var settingsWindow: SettingsWindow?
    private var signalSources: [DispatchSourceSignal] = []
    private var terminating = false
    private var readyToQuit = false
    private var lastStatus: Status?
    private var displayedSymbol: MenuBarIcon?
    private var pendingIcon: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenuCommands()
        let host = NSHostingController(rootView: MenuView(controller: controller) { [weak self] in self?.openSettings() })
        host.sizingOptions = []
        host.preferredContentSize = MenuView.size
        if let button = item.button { MenuBarIcon.configure(button) }
        popover = MenuPopover(item: item, content: host) { [weak self] in self?.controller.requestTick() }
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
                item.button?.setAccessibilityLabel(title)
                item.button?.setAccessibilityHelp(status.detail)
                lastStatus = status
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateStatus() }
        }
    }

    private func setSymbol(_ symbol: MenuBarIcon) {
        guard displayedSymbol != symbol, let image = symbol.image else { return }
        item.button?.image = image
        displayedSymbol = symbol
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Make Settings reachable from Finder even when the menu bar is crowded.
        openSettings()
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        popover?.close()
    }

    @objc private func openSettings() {
        popover?.close()
        // A Finder reopen can show a background window without making it key.
        controller.refreshSettings()
        if settingsWindow == nil {
            let window = SettingsWindow(controller: controller)
            window.delegate = self
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.present()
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
        popover?.close(animated: false)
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
