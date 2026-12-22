import AppKit
import NovrinKit
import NovrinUI
import RemoteCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let around: Surroundings
    let navigation: Navigation
    private(set) lazy var window: NSWindow = {
        let w = AppWindow.make(title: "Novrin Remote", content: RootView(navigation: navigation, around: around))
        w.delegate = self
        return w
    }()
    private var menuBar: MenuBar?
    private var mayQuit = false

    override init() {
        let e = ProcessInfo.processInfo.environment
        var folder = AppFolder(app: "Novrin Remote"), demo = false, isTest = false
        #if DEBUG
        // An example never touches the real lists
        if let own = SelfTest.folder { (folder, isTest) = (own, true) } else if e["NOVRIN_DEMO"] != nil { demo = true; folder = Demo.folder; Demo.prepare() }
        #endif
        let isPretend = demo || isTest || e["NOVRIN_DATA"]?.isEmpty == false || Bundle.main.bundleURL.pathExtension != "app"
        // Without a bundle there is no real run, so it keeps its things apart too
        if isPretend, !demo, !isTest, e["NOVRIN_DATA"]?.isEmpty != false { folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("novrin-remote-unpackaged")) }
        let name = Host.current().localizedName ?? "Mac"
        let memory = MemoryTokens(), computers = Computers(folder: folder, tokens: isPretend ? memory : KeychainTokens(), name: name)
        if demo { computers.list.forEach { memory.save("example", for: $0.id) } }
        navigation = Navigation(computers, HostModel(folder: folder, name: name, computers: computers, isPretend: isPretend), isPretend: isPretend)
        #if DEBUG
        around = Surroundings(isPretend: isPretend, given: e["NOVRIN_DEMO_STATE"] == "permissions" ? [] : Set(MacPermission.allCases))
        if demo { Demo.fill(navigation) }
        #else
        around = Surroundings(isPretend: isPretend)
        #endif
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(app: "Novrin Remote")
        (NSApp as? RemoteApp)?.hands = navigation.host.hands
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if SelfTest.runIfAsked(self) { return }
        switch ProcessInfo.processInfo.environment["NOVRIN_PANEL"] {
        case nil: if Snapshot.runIfAsked(window) { return }
        case "sign": if Snapshot.runIfAsked(Snapshot.window(SignView(viewer: Demo.viewer) {})) { return }
        default: if Snapshot.runIfAsked(Snapshot.window(panel)) { return }
        }
        #endif
        if !navigation.isExample { navigation.host.start() }
        menuBar = MenuBar(navigation.host) { [unowned self] in panel }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin || navigation.computers.trouble != nil || navigation.host.problem != nil || navigation.host.damage != nil { showWindow() }
    }
    /// Quitting waits until every key and button is let go of and the other side knows.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if mayQuit { return .terminateNow }
        func quit() { if !mayQuit { mayQuit = true; sender.reply(toApplicationShouldTerminate: true) } }
        Task { await navigation.closeSession(); await navigation.host.stop(); quit() }
        // A line that hangs must not keep the Mac from shutting down
        Task { try? await Task.sleep(for: .seconds(5)); quit() }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return false }
    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Task { await navigation.closeSession() }
    }
    func windowDidBecomeKey(_ notification: Notification) { navigation.windowIsKey = true }
    func windowDidResignKey(_ notification: Notification) { navigation.windowIsKey = false }
    /// Also when it is minimised, hidden or covered by others.
    func windowDidChangeOcclusionState(_ notification: Notification) { if !navigation.isExample { navigation.windowIsSeen = window.occlusionState.contains(.visible) } }

    var panel: PanelView { PanelView(host: navigation.host) { [unowned self] in menuBar?.close(); showWindow() } }

    /// The Dock icon is there while the window is.
    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    /// `novrinremote:` links only open a question.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        navigation.open(url)
        showWindow()
    }
}

// The first call decides which class the app has
_ = RemoteApp.shared
IconExport.runIfAsked(emblem: .remote, palette: .pink)
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.accessory)
NSApp.run()
