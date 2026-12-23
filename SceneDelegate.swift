import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = ViewController()
        window.tintColor = Theme.accent
        window.makeKeyAndVisible()
        self.window = window

        // 若上次闪退，弹窗展示堆栈供一键复制
        CrashReporter.presentIfNeeded(from: window.rootViewController)

        // 换肤：重建根控制器，让所有页面的语义色按新皮肤重取
        NotificationCenter.default.addObserver(
            self, selector: #selector(skinChanged), name: .skinChanged, object: nil)
    }

    @objc private func skinChanged() {
        guard let window = window else { return }
        window.tintColor = Theme.accent
        let snap = window.snapshotView(afterScreenUpdates: false)
        window.rootViewController = ViewController()
        if let snap = snap {
            window.addSubview(snap)
            UIView.animate(withDuration: 0.25, animations: { snap.alpha = 0 }) { _ in
                snap.removeFromSuperview()
            }
        }
    }
}
