import AppKit
import Combine
import ConverterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let queue = JobQueue()
    /// ConverterCore's converters plus the app's own, which need AppKit.
    private(set) lazy var registry = ConverterRegistry(ConverterRegistry.standard.everything + [
        RichTextPDFConverter(),
        CustomCropTool { [weak self] inputs in self?.cropEditor.open(inputs) },
        TrimTool { [weak self] inputs in self?.trimEditor.open(inputs) },
    ])
    private(set) lazy var cropEditor = CropEditorController(queue: queue)
    private(set) lazy var trimEditor = TrimEditorController(queue: queue)
    let history = UndoHistory()
    private(set) lazy var renameWindow = RenameWindowController(history: history)
    private(set) lazy var metadataWindow = MetadataWindowController { [weak self] converter, input in
        self?.queue.enqueue(converter, on: [input])
    }
    let settings = AppSettings()
    /// The "Float" shelf, shared by the wheel and the menus.
    let shelf = ShelfController()
    private(set) var statusItem: StatusItemController?
    private(set) var shiftDrag: ShiftDragController?
    private(set) var edges: EdgeController?
    private(set) var corner: CornerWheelController?
    private let messages = MessagePanel()
    private var settingsWindow: SettingsWindowController?
    private var welcomeWindow: WelcomeWindowController?
    private var servicesProvider: ServicesProvider?
    private var optionsSubscription: AnyCancellable?

    // Set up before launch finishes: files opened with the app ("Open With",
    // dropped on its icon) arrive between willFinish and didFinish.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Copies Shortcuts handed over without a file of their own, and
        // their results, from the last time the app ran.
        IntentConversion.removeTemporaryFiles()
        ImageRasterizers.register(SVGRasterizer())
        // New jobs always use the current settings.
        optionsSubscription = settings.$options.sink { [weak self] options in self?.queue.options = options }

        let settings = settings
        let actions = FileActionPerformer(shelf: shelf, settings: settings, history: history)
        actions.showRename = { [weak self] urls in self?.renameWindow.open(urls) }
        queue.onBatchFinished = { [history] results in history.recordResults(results) }
        history.onTrashed = { [queue] results in queue.forget(results) }
        actions.showMetadata = { [weak self] urls in self?.metadataWindow.show(urls) }
        let shiftDrag = ShiftDragController(queue: queue, registry: registry, preferred: { settings.preferredFormatIDs },
                                            ringKeys: { settings.ringKeys }, actions: actions)
        shiftDrag.onUse = { settings.lastUsed = $0 }
        shiftDrag.panel.model.favorites = { settings.favorites }
        shiftDrag.panel.model.lastUsed = { settings.lastUsed }
        self.shiftDrag = shiftDrag
        // Dragging along an edge must not change the volume, and neither
        // should moving around the open wheel.
        let edgeSettings = EdgeSettings()
        let touches = TouchController(settings: edgeSettings, isBlocked: { [panel = shiftDrag.panel] in
            NSEvent.pressedMouseButtons != 0 || panel.isVisible
        })
        let edges = EdgeController(settings: edgeSettings, cornerSettings: CornerWheelSettings(), input: touches,
                                   permission: SystemAccessibilityPermission())
        self.edges = edges
        shiftDrag.panel.onShow = { [weak edges] in edges?.interrupt() }
        let corner = CornerWheelController(edges: edges, panel: shiftDrag.panel, finder: FinderSelection(),
                                           showMessage: { [messages] in messages.show($0) })
        self.corner = corner
        let settingsWindow = SettingsWindowController(settings: settings, shiftDrag: shiftDrag, edges: edges,
                                                      corner: corner, registry: registry)
        self.settingsWindow = settingsWindow
        let welcomeWindow = WelcomeWindowController(settings: settings, registry: registry,
                                                    showSettings: { settingsWindow.show() })
        self.welcomeWindow = welcomeWindow
        let statusItem = StatusItemController(queue: queue, registry: registry, shiftDrag: shiftDrag, edges: edges,
                                              corner: corner, settings: settings, actions: actions, history: history,
                                              showSettings: { settingsWindow.show() },
                                              showWelcome: { welcomeWindow.show() })
        self.statusItem = statusItem

        // "Convert with EdgeWheel…" in Finder's right-click > Services.
        let services = ServicesProvider { [weak statusItem] urls in statusItem?.offerConversions(for: urls, at: .cursor) }
        servicesProvider = services
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Not when the app is only hosting the tests.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        edges?.activate()
        welcomeWindow?.showIfFirstLaunch()
    }

    func applicationWillTerminate(_ notification: Notification) {
        edges?.shutDown()
    }

    /// Opening the app while it runs (Finder, Spotlight, Launchpad) shows
    /// Settings, so it's reachable even with the menu bar icon hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        settingsWindow?.show()
        return false
    }

    /// Files sent by Finder: Open With, a drop on the app's icon, or the
    /// Quick Action extension (which hands its files to the app this way).
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in self.statusItem?.offerConversions(for: urls, at: .cursor) }
    }

    /// Cancels running conversions and waits briefly for them to clean up
    /// their temporary files before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard queue.hasActiveJobs else { return .terminateNow }
        queue.cancelAll()
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(3)
            while queue.hasActiveJobs && Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
