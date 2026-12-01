import AVFoundation
import UIKit

/// IPTV Player per iPad — creato da Filip Razvan.
/// Guscio WKWebView attorno alla build del fork webos-iptv-player: l'interfaccia arriva da un
/// piccolo server su localhost (LocalServer), che fa anche da proxy verso il provider (CORS, HTTP).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    static let server = LocalServer(root: Bundle.main.resourceURL!.appendingPathComponent("www"))

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Audio del video anche con l'interruttore silenzioso; Picture in Picture.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        AppDelegate.server.start()
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = .black
        window.rootViewController = WebViewController()
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // iOS può chiudere il socket d'ascolto mentre l'app è in background.
        AppDelegate.server.start()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
