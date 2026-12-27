import Foundation

/// Code compiled into the app, the widget extension and the Share Extension.
enum SharedConstants {
    /// App Group shared by the app and its extensions (the now-playing snapshot, the share inbox):
    /// the declared `group.com.music.bitchord`, or the one a sideload signer put in its place
    /// (``SharedAppGroup``).
    static var appGroup: String { SharedAppGroup.identifier }

    /// The app's own URL scheme (`CFBundleURLSchemes` in BitChord-Info.plist).
    static let urlScheme = "bitchord"

    /// Opens the full player: the widget's tap target (Android's `PlayerDeepLink.EXTRA_OPEN_PLAYER`).
    static let openPlayerURL = URL(string: "bitchord://player")!

    /// The Lock Screen widget's kind: the app reloads it alone when its running progress bar would
    /// be wrong (a seek), without redrawing the Home Screen ones.
    static let lockScreenWidgetKind = "com.music.bitchord.widget.lockscreen"

    /// The class the app registers under this Objective-C name to serve the widget's buttons and
    /// Siri. Looked up at run time because the widget and Share Extension are compiled from the same
    /// Shared sources but don't contain it (see ``SystemIntentBridge``).
    static let intentHandlerClassName = "BitChordSystemIntentHandler"
}
