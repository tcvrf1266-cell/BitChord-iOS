#if targetEnvironment(macCatalyst)
import BitChordCore
import Observation
import PlaybackQueue
import SwiftUI
import UIKit

// What the iPhone and iPad app needs on a Mac: the menu bar with its shortcuts, the window, the
// space bar and Esc, the right mouse button, a volume of the app's own.

// MARK: - Menu bar

/// The items SwiftUI places well. The others are UIKit's (AppMenu): from a group of several,
/// SwiftUI put only the tabs in the View menu, last one first, and left out what followed them.
struct MacCommands: Commands {
    var body: some Commands {
        // One window: every window would show the same page of the same player.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .help) {}
        CommandGroup(replacing: .appSettings) {
            Button(L10n.settings + "…") {
                guard let app = AppModel.current else { return }
                app.router.nowPlaying.close()
                app.router.dismissSheet()
                if !app.router.path(for: app.router.selectedTab).contains(.settings) { app.router.open(.settings) }
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}

// MARK: - Tabs

/// The tabs, in the title bar, and the page of the chosen one. In place of the system's: there the
/// title bar keeps the old tab marked when the app changes it by itself, and a click on another may
/// not reach the app (known faults of TabView on the Mac, developer.apple.com/forums/thread/765619).
struct MacTabs<Page: View>: UIViewControllerRepresentable {
    let tabs: [AppTab]
    let selected: AppTab
    /// A page doesn't inherit the environment here: `page` gives it.
    let page: (AppTab) -> Page

    func makeUIViewController(context: Context) -> MacTabsController { MacTabsController() }

    func updateUIViewController(_ controller: MacTabsController, context: Context) {
        controller.show(selected, of: tabs) { AnyView(page($0)) }
    }
}

/// Keeps every page opened so far, and only the chosen one on screen, so that pages appear and
/// disappear as they do under the iPhone's tab bar.
final class MacTabsController: UIViewController, NSToolbarDelegate {
    private static let item = NSToolbarItem.Identifier("tabs")

    private var tabs: [AppTab] = []
    private var selected: AppTab?
    private var isReady = false
    private var pages: [AppTab: UIHostingController<AnyView>] = [:]
    private weak var group: NSToolbarItemGroup?

    func show(_ tab: AppTab, of shown: [AppTab], page: (AppTab) -> AnyView) {
        for (tab, controller) in pages { controller.rootView = page(tab) }
        if pages[tab] == nil { pages[tab] = UIHostingController(rootView: page(tab)) }
        selected = tab
        place()
        if shown != tabs {
            tabs = shown
            for tab in pages.keys where tab != selected && !shown.contains(tab) { pages[tab] = nil }
            installToolbar()
        }
        mark()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        installToolbar()
        guard !isReady else { return }
        // A page laid out before the title bar has the tabs' height opens scrolled by the difference.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.isReady = true
            self?.place()
        }
    }

    /// Puts the chosen page on screen in place of the one before.
    private func place() {
        guard isReady, let selected, let new = pages[selected], new.parent == nil else { return }
        for old in children {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        addChild(new)
        new.view.frame = view.bounds
        new.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(new.view)
        new.didMove(toParent: self)
    }

    private func installToolbar() {
        guard let titlebar = viewIfLoaded?.window?.windowScene?.titlebar else { return }
        let toolbar = NSToolbar(identifier: "tabs")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.item]
        titlebar.toolbar = toolbar
        titlebar.toolbarStyle = .unified
        titlebar.titleVisibility = .hidden
        UIMenuSystem.main.setNeedsRebuild()
    }

    private func mark() {
        if let selected, let index = tabs.firstIndex(of: selected), group?.selectedIndex != index { group?.selectedIndex = index }
    }

    @objc private func chosen(_ sender: NSToolbarItemGroup) {
        guard tabs.indices.contains(sender.selectedIndex), let app = AppModel.current else { return }
        AppMenu.show(tabs[sender.selectedIndex], app)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.item else { return nil }
        let titles = tabs.map(\.title)
        let group = NSToolbarItemGroup(itemIdentifier: identifier, titles: titles, selectionMode: .selectOne, labels: titles, target: self, action: #selector(chosen))
        self.group = group
        mark()
        return group
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.item] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.item] }
}

// MARK: - Window

/// Sets up the window it is in and answers its bare keys.
struct MacWindow: UIViewRepresentable {
    let theme: ThemeMode

    func makeUIView(context: Context) -> MacWindowView { MacWindowView() }

    func updateUIView(_ view: MacWindowView, context: Context) {
        view.style = theme == .system ? .unspecified : theme == .light ? .light : .dark
    }
}

/// Holds the keyboard whenever no field or web page has it, so the space bar plays and pauses
/// without ever being taken from what is being typed.
final class MacWindowView: UIView, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    var style: UIUserInterfaceStyle = .unspecified {
        didSet { if style != oldValue { dress() } }
    }

    private var observers: [any NSObjectProtocol] = []
    private lazy var click: UITapGestureRecognizer = {
        let click = UITapGestureRecognizer(target: self, action: #selector(takeKeyboardSoon))
        click.cancelsTouchesInView = false
        click.delegate = self
        return click
    }()

    private lazy var rightClick = UIContextMenuInteraction(delegate: self)

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: " ", modifierFlags: [], action: #selector(playPause)),
         UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))]
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        click.view?.removeGestureRecognizer(click)
        rightClick.view?.removeInteraction(rightClick)
        guard let window else { return }
        dress()
        window.windowScene?.sizeRestrictions?.minimumSize = CGSize(width: 480, height: 620)
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification, UIWindow.didBecomeKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.takeKeyboardSoon() }
            })
        }
        // A web page that closes says nothing; the next click anywhere gives the keyboard back.
        window.addGestureRecognizer(click)
        window.addInteraction(rightClick)
        takeKeyboardSoon()
    }

    /// Gives the title bar, the menus and the system's dialogs the app's own light or dark: they
    /// belong to AppKit, which only knows the Mac's.
    private func dress() {
        window?.overrideUserInterfaceStyle = style
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject else { return }
        let name: String? = switch style {
        case .light: "NSAppearanceNameAqua"
        case .dark: "NSAppearanceNameDarkAqua"
        default: nil
        }
        let appearance = name.flatMap {
            (NSClassFromString("NSAppearance") as? NSObject.Type)?.perform(NSSelectorFromString("appearanceNamed:"), with: $0)?.takeUnretainedValue()
        }
        app.setValue(appearance, forKey: "appearance")
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// The app's own menus open in place of the system's.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        if let window { SecondaryClickArea.click(at: location, in: window) }
        return nil
    }

    @objc private func takeKeyboardSoon() {
        Task { @MainActor [weak self] in
            // Past the click or the closing that led here, which may be giving it to a field.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, let window, !isFirstResponder, !Self.hasFirstResponder(window) else { return }
            becomeFirstResponder()
        }
    }

    private static func hasFirstResponder(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains(where: hasFirstResponder)
    }

    @objc private func playPause() { AppModel.current?.player.togglePlayPause() }

    @objc private func escape() {
        guard let app = AppModel.current else { return }
        AppMenu.goBack(app)
    }
}

// MARK: - Mouse

extension View {
    /// The app's long presses open menus. In this target the call finds this one before SwiftUI's,
    /// so that on a Mac the right mouse button opens every one of them too.
    func onLongPressGesture(minimumDuration: Double, perform action: @escaping () -> Void) -> some View {
        onLongPressGesture(minimumDuration: minimumDuration, maximumDistance: 10, perform: action, onPressingChanged: { _ in })
            .overlay(SecondaryClick(action: action))
    }
}

/// Marks the place of a long press for the window's right button (MacWindowView), without taking
/// any click itself: SwiftUI never handed the right one to a view laid over a row.
private struct SecondaryClick: UIViewRepresentable {
    let action: () -> Void

    func makeUIView(context: Context) -> SecondaryClickArea { SecondaryClickArea() }
    func updateUIView(_ view: SecondaryClickArea, context: Context) { view.action = action }
}

final class SecondaryClickArea: UIView {
    private static let all = NSHashTable<SecondaryClickArea>.weakObjects()
    fileprivate var action: () -> Void = {}

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        Self.all.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Does what holding the smallest thing under `point` does, unless something covers it.
    static func click(at point: CGPoint, in window: UIWindow) {
        var top = window.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let page = top?.view else { return }
        all.allObjects
            .filter { $0.window === window && $0.isDescendant(of: page) && $0.bounds.contains($0.convert(point, from: window)) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }?
            .action()
    }
}

// MARK: - Volume

/// The app's own volume, kept between launches, that the player's bar, the menu and the devices
/// controlling this Mac move.
@MainActor
@Observable
final class MacVolume {
    static let shared = MacVolume()
    private static let key = "mac_volume"

    /// The bar's place, 0 to 1. Loudness is heard by ratios, so the gain is its square; full is the
    /// sound untouched.
    private(set) var level: Double

    private init() { level = UserDefaults.standard.object(forKey: Self.key) as? Double ?? 1 }

    func set(_ value: Double) {
        level = min(max(value, 0), 1)
        UserDefaults.standard.set(level, forKey: Self.key)
        apply()
    }

    func step(_ direction: Double) { set((level * 16 + direction).rounded() / 16) }

    func apply() { AppModel.current?.player.engine.outputGain = Float(level * level) }
}

// MARK: - Updates

/// Looks once a day for a newer version on the `mac` release and offers its download. Installing it
/// is the usual drag into Applications: an app without Apple's paid signature can't replace itself.
enum MacUpdate {
    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let assets: [Asset]
    }

    private static let page = URL(string: "https://api.github.com/repos/tcvrf1266-cell/BitChord-iOS/releases/tags/mac")!
    private static let offeredKey = "mac_update_offered"

    @MainActor static func watch() async {
        // Not in a build that isn't the one published (mac/package.sh).
        guard Bundle.main.bundleIdentifier == "com.music.bitchord.mac.plus" else { return }
        // After what the first page needs.
        try? await Task.sleep(for: .seconds(15))
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(for: .seconds(24 * 3600))
        }
    }

    @MainActor private static func look() async {
        let own = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard let (data, _) = try? await BitChordHTTP.session.data(from: page),
              let release = try? JSONDecoder().decode(Release.self, from: data),
              let (version, address) = newest(release.assets.map { ($0.name, $0.browser_download_url) }, than: own),
              UserDefaults.standard.string(forKey: offeredKey) != version
        else { return }
        let alert = UIAlertController(title: L10n.updateAvailable(version), message: L10n.updateAvailableBody(version), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.later, style: .cancel) { _ in UserDefaults.standard.set(version, forKey: offeredKey) })
        alert.addAction(UIAlertAction(title: L10n.download, style: .default) { _ in UIApplication.shared.open(address) })
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.present(alert, animated: true)
    }

    /// The version in "BitChordMac-2.0.1.dmg" and its address, when it is newer than `own`.
    static func newest(_ files: [(name: String, url: URL)], than own: String) -> (version: String, url: URL)? {
        files.compactMap { file -> (version: String, url: URL)? in
            guard file.name.hasPrefix("BitChordMac-"), file.name.hasSuffix(".dmg") else { return nil }
            return (String(file.name.dropFirst("BitChordMac-".count).dropLast(".dmg".count)), file.url)
        }
        .filter { $0.version.compare(own, options: .numeric) == .orderedDescending }
        .max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
    }
}

// MARK: - The computer

enum MacHardware {
    /// A MacBook. Newer models are all "Mac14,2", so what tells is the battery.
    @MainActor static var isLaptop: Bool {
        UIDevice.current.isBatteryMonitoringEnabled = true
        return UIDevice.current.batteryState != .unknown
    }

    /// The Mac's own name as its owner gave it, "MacBook di Anna.local" without the ending.
    static var name: String {
        // Not ProcessInfo.hostName, which may wait seconds for the network to answer.
        var buffer = [CChar](repeating: 0, count: 256)
        gethostname(&buffer, buffer.count - 1)
        let name = String(cString: buffer).split(separator: ".").first.map(String.init) ?? ""
        return name.isEmpty || name == "localhost" ? "Mac" : name.replacingOccurrences(of: "-", with: " ")
    }
}
#endif
