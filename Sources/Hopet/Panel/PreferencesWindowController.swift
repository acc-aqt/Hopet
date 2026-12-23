import AppKit
import SwiftUI

@MainActor
public final class PreferencesWindowController {
    private var window: NSWindow?
    private let registry: SessionRegistry
    private let themes: ThemeStore
    private let hookSetup: HookSetup
    private let configStore: ConfigStore
    private let petWindowController: PetWindowController

    public init(
        registry: SessionRegistry,
        themes: ThemeStore,
        hookSetup: HookSetup,
        configStore: ConfigStore,
        petWindowController: PetWindowController
    ) {
        self.registry = registry
        self.themes = themes
        self.hookSetup = hookSetup
        self.configStore = configStore
        self.petWindowController = petWindowController
    }

    public func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = PreferencesView(
            registry: registry,
            themes: themes,
            hookSetup: hookSetup,
            configStore: configStore,
            petWindowController: petWindowController
        )
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Hopet"
        // Full-size content + transparent titlebar: the pixel background spans top to bottom, and the traffic-light buttons float on it
        // with their system look preserved (preferences.md §11.5 / §11.2.3).
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.setContentSize(NSSize(width: 820, height: 560))
        win.minSize = NSSize(width: 760, height: 520)
        win.center()
        window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
