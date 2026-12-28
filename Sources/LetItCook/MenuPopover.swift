import AppKit

@MainActor
final class MenuPopover: NSObject, NSWindowDelegate {
    private let item: NSStatusItem
    private let panel: MenuPanel
    private let refresh: () -> Void
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    private var presented = false

    init(item: NSStatusItem, content: NSViewController, refresh: @escaping () -> Void) {
        self.item = item
        self.refresh = refresh
        panel = MenuPanel(content: content)
        super.init()
        panel.delegate = self
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            item.expandedInterfaceDelegate = self
            return
        }
        #endif
        item.button?.target = self
        item.button?.action = #selector(toggle)
    }

    @objc private func toggle() {
        if presented { close() } else { show() }
    }

    private func show() {
        guard !presented else { return }
        guard let button = item.button, let window = button.window, let screen = window.screen else {
            cancelSession()
            return
        }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        presented = true
        refresh()
        monitorDismissal(window: panel, button: button)
        panel.present(below: anchor, on: screen)
    }

    func close(animated: Bool = true) {
        guard presented else { return }
        presented = false
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification,
                                                  object: nil)
        panel.dismiss(animated: animated)
        cancelSession()
    }

    func windowWillClose(_ notification: Notification) {
        close(animated: false)
    }

    private func monitorDismissal(window: NSWindow, button: NSStatusBarButton) {
        // A click in the already-frontmost app won't trigger an activation change.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.close()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) {
            [weak self, weak window, weak button] event in
            guard let self, let window else { return event }
            if event.type == .keyDown {
                let commandW = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                    && event.charactersIgnoringModifiers == "w"
                guard event.window === window, event.keyCode == 53 || commandW else { return event }
                self.close()
                return nil
            }
            if event.window !== button?.window && event.window !== window && event.window?.parent !== window {
                self.close()
            }
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(workspaceChanged), name: name, object: nil)
        }
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.didActivateApplicationNotification,
           let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier == getpid() { return }
        close(animated: notification.name == NSWorkspace.didActivateApplicationNotification)
    }

    private func cancelSession() {
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.expandedInterfaceSession?.cancel() }
        #endif
    }
}

#if compiler(>=6.4)
@available(macOS 27, *)
extension MenuPopover: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        guard statusItem.expandedInterfaceSession === session else {
            session.cancel()
            return
        }
        show()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        if statusItem.expandedInterfaceSession == nil { close(animated: animated) }
    }
}
#endif
