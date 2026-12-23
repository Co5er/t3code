import ExpoModulesCore
import Foundation

public final class T3TailscaleModule: Module {
  private var observer: NSObjectProtocol?

  public func definition() -> ModuleDefinition {
    Name("T3Tailscale")
    Events("statusChanged")

    OnStartObserving {
      guard self.observer == nil else { return }
      self.observer = NotificationCenter.default.addObserver(
        forName: T3TailscaleCoordinator.statusDidChangeNotification,
        object: T3TailscaleCoordinator.shared,
        queue: .main
      ) { [weak self] note in
        if let payload = note.userInfo as? [String: Any] {
          self?.sendEvent("statusChanged", payload)
        }
      }
    }

    OnStopObserving {
      self.removeObserver()
    }

    OnDestroy {
      self.removeObserver()
    }

    Function("isAvailable") { () -> Bool in
      true
    }

    Function("getEnabled") { () -> Bool in
      T3TailscaleCoordinator.shared.isEnabled
    }

    Function("getHostname") { () -> String in
      T3TailscaleCoordinator.shared.hostname
    }

    Function("setHostname") { (value: String) in
      T3TailscaleCoordinator.shared.setHostname(value)
    }

    AsyncFunction("setEnabled") { (enabled: Bool, promise: Promise) in
      T3TailscaleCoordinator.shared.setEnabled(enabled) { status in
        promise.resolve(status)
      }
    }

    AsyncFunction("start") { (authKey: String?, promise: Promise) in
      T3TailscaleCoordinator.shared.start(authKey: authKey) { status in
        promise.resolve(status)
      }
    }

    AsyncFunction("stop") { (promise: Promise) in
      T3TailscaleCoordinator.shared.stop { status in
        promise.resolve(status)
      }
    }

    AsyncFunction("logout") { (promise: Promise) in
      T3TailscaleCoordinator.shared.logout { status in
        promise.resolve(status)
      }
    }

    AsyncFunction("getStatus") { (promise: Promise) in
      T3TailscaleCoordinator.shared.getStatus { status in
        promise.resolve(status)
      }
    }

    AsyncFunction("ping") { (hostOrIP: String, promise: Promise) in
      T3TailscaleCoordinator.shared.ping(hostOrIP) { result in
        promise.resolve(result)
      }
    }
  }

  private func removeObserver() {
    if let observer = self.observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
  }
}
