import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 崩溃诊断：必须最早安装，捕获任何启动/切页阶段的异常与致命信号
        CrashReporter.install()
        // 窗口由 SceneDelegate 创建（iOS 13+ 标准生命周期）
        // T3 全局主题：电光紫 tint（曜夜品牌色），尊重系统深浅色不强制 dark
        let tint = UIColor(red: 0.482, green: 0.420, blue: 1.0, alpha: 1)
        // 窗口由 SceneDelegate 创建（UIApplication 无 window 属性，不能写 application.window）
        UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor = tint
        // 导航栏：无分隔线毛玻璃，更接近付费 App 质感
        let nav = UINavigationBarAppearance()
        nav.configureWithDefaultBackground()
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        return true
    }

    // MARK: - UISceneSession Lifecycle
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        didDiscardSceneSessions sceneSessions: Set<UISceneSession>
    ) {
        // 释放资源（如需要）
    }
}
