#if targetEnvironment(macCatalyst)
import BitChordCore
import Observation
import PlaybackQueue
import SwiftUI
import UIKit

// What the iPhone and iPad app needs on a Mac: the menu bar with its shortcuts, the window, the
// space bar and Esc, the right mouse button, a volume of the app's own.

// MARK: - Menu bar

/// The Settings item, a Playback menu, and the tabs in the View menu.
struct MacCommands: Commands {
    var body: some Commands {
        // One window: every window would show the same page of the same player.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .help) {}
        CommandGroup(replacing: .appSettings) {
            item(L10n.settings + "…", ",") { app in
                app.router.nowPlaying.close()
                app.router.dismissSheet()
                if app.router.path(for: app.router.selectedTab).last != .settings { app.router.open(.settings) }
            }
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(TabLayout.shared.visibleTabs.enumerated()), id: \.element) { index, tab in
                item(tab.title, KeyEquivalent(Character("\(index + 1)"))) { show(tab, $0) }
            }
            Divider()
            item(L10n.search, "f") { show(.search, $0) }
            item(L10n.back, "[") { MacWindowView.goBack($0) }
            item(L10n.nowPlaying, "l") { app in
                if app.router.nowPlaying.isPresented { app.router.nowPlaying.close() } else if app.player.currentSong != nil { app.router.nowPlaying.open() }
            }
            Divider()
        }
        CommandMenu(L10n.playback) {
            // The space bar does the same (MacWindowView), where nothing is being typed.
            item(L10n.play + " / " + L10n.pause, "p") { $0.player.togglePlayPause() }
            item(L10n.widgetNext, .rightArrow) { $0.player.next() }
            item(L10n.widgetPrevious, .leftArrow) { $0.player.previous() }
            Divider()
            item("Volume +", .upArrow) { _ in MacVolume.shared.step(1) }
            item("Volume −", .downArrow) { _ in MacVolume.shared.step(-1) }
            Divider()
            item(L10n.shuffle, "s") { $0.player.toggleShuffle() }
            item(L10n.repeatAll, "r") { $0.player.cycleRepeatMode() }
            item(L10n.like, "k") { app in
                if app.player.currentSong != nil { app.player.toggleLike() }
            }
        }
    }

    /// Takes out the system's menus that have nothing to do here. Find would also answer the
    /// shortcut of the app's own search.
    @MainActor static func trim(_ builder: any UIMenuBuilder) {
        for menu in [UIMenu.Identifier.format, .find, .document, .openRecent, .spelling, .substitutions, .transformations, .speech] {
            builder.remove(menu: menu)
        }
    }

    private func item(_ title: String, _ key: KeyEquivalent, _ action: @escaping @MainActor (AppModel) -> Void) -> some View {
        Button(title) {
            if let app = AppModel.current { action(app) }
        }
        .keyboardShortcut(key, modifiers: .command)
    }

    private func show(_ tab: AppTab, _ app: AppModel) {
        app.router.nowPlaying.close()
        app.router.dismissSheet()
        app.router.select(tab)
    }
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
final class MacWindowView: UIView, UIGestureRecognizerDelegate {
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
        guard let window else { return }
        dress()
        window.windowScene?.titlebar?.titleVisibility = .hidden
        window.windowScene?.sizeRestrictions?.minimumSize = CGSize(width: 480, height: 620)
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification, UIWindow.didBecomeKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.takeKeyboardSoon() }
            })
        }
        // A web page that closes says nothing; the next click anywhere gives the keyboard back.
        window.addGestureRecognizer(click)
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
        Self.goBack(app)
    }

    /// Closes what is on top: a sheet, then the player, then the page.
    static func goBack(_ app: AppModel) {
        let router = app.router
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        if let top, top.presentingViewController != nil, ![.fullScreen, .overFullScreen].contains(top.modalPresentationStyle) {
            guard !top.isModalInPresentation, !(top is UIAlertController), let shown = top.presentationController else { return }
            top.dismiss(animated: true) {
                // What tells SwiftUI that a sheet was closed by hand.
                shown.delegate?.presentationControllerDidDismiss?(shown)
            }
        } else if router.nowPlaying.isPresented {
            router.nowPlaying.close()
        } else {
            let path = router.path(for: router.selectedTab)
            if !path.isEmpty { router.setPath(path.dropLast(), for: router.selectedTab) }
        }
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

/// Takes the right mouse button and lets everything else through.
private struct SecondaryClick: UIViewRepresentable {
    let action: () -> Void

    func makeUIView(context: Context) -> Catcher { Catcher() }
    func updateUIView(_ view: Catcher, context: Context) { view.action = action }

    final class Catcher: UIView {
        var action: () -> Void = {}

        init() {
            super.init(frame: .zero)
            let click = UITapGestureRecognizer(target: self, action: #selector(clicked))
            click.buttonMaskRequired = .secondary
            addGestureRecognizer(click)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            event?.buttonMask.contains(.secondary) == true && super.point(inside: point, with: event)
        }

        @objc private func clicked() { action() }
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

    /// The version in "BitChordPlusMac-1.11.2.dmg" and its address, when it is newer than `own`.
    static func newest(_ files: [(name: String, url: URL)], than own: String) -> (version: String, url: URL)? {
        files.compactMap { file -> (version: String, url: URL)? in
            guard file.name.hasPrefix("BitChordPlusMac-"), file.name.hasSuffix(".dmg") else { return nil }
            return (String(file.name.dropFirst("BitChordPlusMac-".count).dropLast(".dmg".count)), file.url)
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
