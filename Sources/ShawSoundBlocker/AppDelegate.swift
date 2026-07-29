import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var eventMonitor: Any?

    /// Vertical gap between the menu bar and the panel, matching system menus.
    private let panelGap: CGFloat = 6
    private let panelSize = NSSize(width: 230, height: 152)

    private let monitor = AudioMonitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .bold)
            if let icon = NSImage(systemSymbolName: "s.circle.fill",
                                  accessibilityDescription: "Shaw Sound Blocker")?
                .withSymbolConfiguration(config) {
                icon.isTemplate = true
                button.image = icon
            } else {
                button.font = .systemFont(ofSize: 15, weight: .bold)
                button.title = "S"
            }
            button.toolTip = "Shaw Sound Blocker"
            button.target = self
            button.action = #selector(togglePanel)
        }

        buildPanel()
    }

    // MARK: - Panel

    /// A borderless vibrant panel rather than an NSPopover: system menus have no
    /// arrow nook and sit flush under their status item.
    private func buildPanel() {
        let hosting = NSHostingView(rootView: PopoverView(settings: Settings.shared, monitor: monitor))
        hosting.frame = NSRect(origin: .zero, size: panelSize)

        let blur = NSVisualEffectView(frame: hosting.frame)
        blur.material = .menu
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        blur.addSubview(hosting)
        hosting.autoresizingMask = [.width, .height]

        panel = NSPanel(contentRect: NSRect(origin: .zero, size: panelSize),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: false)
        panel.contentView = blur
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
    }

    @objc private func togglePanel() {
        panel.isVisible ? closePanel() : showPanel()
    }

    private func showPanel() {
        guard let button = statusItem.button,
              let buttonWindow = button.window,
              let screen = buttonWindow.screen ?? NSScreen.main else { return }

        // Centre the panel under the status item, clamped to the screen edges.
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var x = buttonRect.midX - panelSize.width / 2
        let margin: CGFloat = 8
        x = min(max(x, screen.visibleFrame.minX + margin),
                screen.visibleFrame.maxX - panelSize.width - margin)
        let y = buttonRect.minY - panelGap - panelSize.height

        panel.setFrameOrigin(NSPoint(x: x, y: y))
        monitor.start()
        panel.orderFrontRegardless()
        panel.makeKey()
        button.isHighlighted = true

        eventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            self?.closePanel()
        }
    }

    private func closePanel() {
        panel.orderOut(nil)
        monitor.stop()
        statusItem.button?.isHighlighted = false
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }
}
