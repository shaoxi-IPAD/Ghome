import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = MainTabBarController()
        w.makeKeyAndVisible()
        window = w
        // 练琴时孩子可能连续几分钟不碰屏幕，自动锁屏会打断练习（也会让无人值守测试失效）。
        // 只要 App 在前台就不锁屏；退到后台系统照常自动锁屏。
        UIApplication.shared.isIdleTimerDisabled = true

        // 无人值守自动测试：Documents/Diag/autorun.txt 存在则接管，跑完自动停止
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            AutoTest.shared.startIfConfigured()
        }
        return true
    }
}

/// 主 TabBar：首页 / 曲库 / 历史 / 我的
final class MainTabBarController: UITabBarController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let home = UINavigationController(rootViewController: HomeViewController())
        home.tabBarItem = UITabBarItem(title: "练琴", image: nil, tag: 0)
        let lib = UINavigationController(rootViewController: LibraryViewController())
        lib.tabBarItem = UITabBarItem(title: "曲库", image: nil, tag: 1)
        let hist = UINavigationController(rootViewController: HistoryViewController())
        hist.tabBarItem = UITabBarItem(title: "记录", image: nil, tag: 2)
        let mine = UINavigationController(rootViewController: MineViewController())
        mine.tabBarItem = UITabBarItem(title: "我的", image: nil, tag: 3)
        viewControllers = [home, lib, hist, mine]
        tabBar.tintColor = UIColor(red: 0.85, green: 0.45, blue: 0.15, alpha: 1)
    }
}
