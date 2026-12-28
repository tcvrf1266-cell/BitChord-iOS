import BitChordCore
import PlaybackQueue
import SwiftUI
import UIKit

/// The tabs and pages in the View menu, and a Playback menu: the Mac's menu bar and, on an iPad
/// with a keyboard, the shortcuts shown while Cmd is held.
@MainActor
enum AppMenu {
    private enum Item: String, CaseIterable {
        case search, back, nowPlaying
        case playPause, next, previous, louder, quieter, shuffle, repeatMode, like

        var title: String {
            switch self {
            case .search: L10n.search
            case .back: L10n.back
            case .nowPlaying: L10n.nowPlaying
            case .playPause: L10n.play + " / " + L10n.pause
            case .next: L10n.widgetNext
            case .previous: L10n.widgetPrevious
            case .louder: "Volume +"
            case .quieter: "Volume −"
            case .shuffle: L10n.shuffle
            case .repeatMode: L10n.repeatAll
            case .like: L10n.like
            }
        }

        var key: String {
            switch self {
            case .search: "f"
            case .back: "["
            case .nowPlaying: "l"
            #if targetEnvironment(macCatalyst)
            // The space bar does the same (MacWindowView), where nothing is being typed.
            case .playPause: "p"
            #else
            case .playPause: " "
            #endif
            case .next: UIKeyCommand.inputRightArrow
            case .previous: UIKeyCommand.inputLeftArrow
            case .louder: UIKeyCommand.inputUpArrow
            case .quieter: UIKeyCommand.inputDownArrow
            case .shuffle: "s"
            case .repeatMode: "r"
            case .like: "k"
            }
        }

        /// On an iPad the space bar and the arrows work by themselves: there, unlike on a Mac,
        /// what is being typed gets them before any menu does.
        var modifiers: UIKeyModifierFlags {
            #if !targetEnvironment(macCatalyst)
            if UserDefaults.standard.string(forKey: "tryMenu") != "nokeys", [.playPause, .next, .previous].contains(self) { return [] }
            #endif
            return .command
        }
    }

    static func build(_ builder: any UIMenuBuilder) {
        let tryMenu = UserDefaults.standard.string(forKey: "tryMenu") // TEMPORARY
        if tryMenu == "none" { return }
        #if targetEnvironment(macCatalyst)
        // The system's menus that have nothing to do here. Find would also answer the shortcut of
        // the app's own search, and hiding the toolbar would hide the tabs.
        let unused: [UIMenu.Identifier] = [.format, .find, .document, .openRecent, .spelling, .substitutions, .transformations, .speech, .toolbar, .sidebar, .newScene]
        // Nor windows gathered in one, which add two items to the View menu.
        _ = (NSClassFromString("NSWindow") as? NSObject.Type)?.perform(NSSelectorFromString("setAllowsAutomaticWindowTabbing:"), with: nil)
        // An iPad has its own volume buttons.
        let sound: [Item] = [.louder, .quieter]
        #else
        let unused: [UIMenu.Identifier] = [.format, .find]
        let sound: [Item] = []
        #endif
        if tryMenu != "keepall" { for menu in unused { builder.remove(menu: menu) } }
        let tabs = TabLayout.shared.visibleTabs.enumerated().map { index, tab in
            command(tab.title, "\(index + 1)", .command, "tab.\(tab.rawValue)")
        }
        builder.insertChild(section([.search, .back, .nowPlaying]), atStartOfMenu: .view)
        builder.insertChild(UIMenu(options: .displayInline, children: tabs), atStartOfMenu: .view)
        builder.insertSibling(
            UIMenu(title: L10n.playback, identifier: UIMenu.Identifier("playback"), children: [
                section([.playPause, .next, .previous]), section(sound), section([.shuffle, .repeatMode, .like]),
            ]),
            afterMenu: .view
        )
    }

    private static func section(_ items: [Item]) -> UIMenu {
        UIMenu(options: .displayInline, children: items.map { command($0.title, $0.key, $0.modifiers, $0.rawValue) })
    }

    private static func command(_ title: String, _ key: String, _ modifiers: UIKeyModifierFlags, _ id: String) -> UIKeyCommand {
        UIKeyCommand(title: title, action: #selector(UIApplication.appMenuItem(_:)), input: key, modifierFlags: modifiers, propertyList: id)
    }

    static func run(_ id: String) {
        guard let app = AppModel.current else { return }
        if let tab = TabLayout.shared.visibleTabs.first(where: { "tab.\($0.rawValue)" == id }) { return show(tab, app) }
        switch Item(rawValue: id) {
        case .search: show(.search, app)
        case .back: goBack(app)
        case .nowPlaying:
            if app.router.nowPlaying.isPresented { app.router.nowPlaying.close() } else if app.player.currentSong != nil { app.router.nowPlaying.open() }
        case .playPause: app.player.togglePlayPause()
        case .next: app.player.next()
        case .previous: app.player.previous()
        #if targetEnvironment(macCatalyst)
        case .louder: MacVolume.shared.step(1)
        case .quieter: MacVolume.shared.step(-1)
        #else
        case .louder, .quieter: break
        #endif
        case .shuffle: app.player.toggleShuffle()
        case .repeatMode: app.player.cycleRepeatMode()
        case .like: if app.player.currentSong != nil { app.player.toggleLike() }
        case nil: break
        }
    }

    /// Shows a tab, with nothing left over it.
    static func show(_ tab: AppTab, _ app: AppModel) {
        let wasCovered = app.router.nowPlaying.isPresented || app.router.sheet != nil
        app.router.nowPlaying.close()
        app.router.dismissSheet()
        // The tab under the player comes back as it was left; chosen again, it returns to its start.
        if wasCovered, tab == app.router.selectedTab, tab != .search { return }
        app.router.select(tab)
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

extension UIApplication {
    /// Every item of AppMenu. The application is the one responder always there, whatever is being
    /// typed in or lies on top.
    @objc func appMenuItem(_ command: UICommand) {
        if let id = command.propertyList as? String { AppMenu.run(id) }
    }
}
