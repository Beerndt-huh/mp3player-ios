// Home-screen quick actions (long-press the app icon): Shuffle all, Favourites, Continue, Search. They are listed
// in Info.plist (project.yml, UIApplicationShortcutItems); the page acts on them as on Android: it asks
// takeShortcut() once its library is loaded, or when __checkShortcut is called.
import UIKit
import MP3Core

@MainActor
enum QuickActions {
    static let kinds: Set<String> = ["shuffle", "favourites", "continue", "search"]
    private static var pending: String?

    /// A quick action was chosen. At launch the page asks by itself once it is ready; while running it is told.
    static func arrived(_ type: String, atLaunch: Bool) {
        guard kinds.contains(type) else { Logs.w("unknown quick action \(type)"); return }
        pending = type
        if !atLaunch { AppModel.shared.bridge.call("__checkShortcut") }
    }

    /// The quick action, once ("" if none): the page's takeShortcut.
    static func take() -> String {
        defer { pending = nil }
        return pending ?? ""
    }
}

/// UIKit's app delegate inside the SwiftUI app: only to give the window scene our scene delegate.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // launched (not just brought back) by a quick action
        if let item = options.shortcutItem {
            MainActor.assumeIsolated { QuickActions.arrived(item.type, atLaunch: true) }
        }
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    /// A quick action while the app was already running (in the background).
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { QuickActions.arrived(shortcutItem.type, atLaunch: false) }
        completionHandler(true)
    }
}
