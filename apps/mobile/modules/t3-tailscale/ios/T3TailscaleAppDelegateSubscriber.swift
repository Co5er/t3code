import ExpoModulesCore
import UIKit

public final class T3TailscaleAppDelegateSubscriber: ExpoAppDelegateSubscriber {
  public func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    T3TailscaleCoordinator.shared.installOnLaunch()
    return true
  }

  public func applicationDidBecomeActive(_ application: UIApplication) {
    T3TailscaleCoordinator.shared.handleForeground()
  }
}
