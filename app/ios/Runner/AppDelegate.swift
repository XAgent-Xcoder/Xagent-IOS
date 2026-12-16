import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var dshGoChannels: DshGoChannels?
  private var phonePairReceiver: PhonePairReceiver?
  private var phonePairChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let ok = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    // 通知 tap 转发给 Dart（dsh/notify/taps 事件流）。
    UNUserNotificationCenter.current().delegate = self
    return ok
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    dshGoChannels = DshGoChannels(messenger: engineBridge.applicationRegistrar.messenger())
    DshGoChannels.shared = dshGoChannels
    phonePairChannel = FlutterMethodChannel(
      name: "dsh/watch/pair", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    if phonePairReceiver == nil {
      phonePairReceiver = PhonePairReceiver { [weak self] fields, finish in
        guard let channel = self?.phonePairChannel else { finish(false); return }
        channel.invokeMethod("authorize", arguments: fields) { [weak self, weak channel] response in
          let accepted = (response as? String) == "approved"
          Task { @MainActor in
            finish(accepted && channel != nil && self?.phonePairChannel === channel)
          }
        }
      }
    }
    let storefront = FlutterMethodChannel(
      name: "dsh/login/storefront", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    storefront.setMethodCallHandler { call, result in
      guard call.method == "current" else {
        result(FlutterMethodNotImplemented)
        return
      }
      Task { @MainActor in
        let snapshot = await LoginStorefront.current()
        result(snapshot)
      }
    }
  }

  // 通知被点开：载荷从通知的 userInfo 取（冷启动后内存已丢但 UNNotificationRequest 还在），
  // 推回 Dart 的 taps 事件流。深链走 SceneDelegate（scene 模式下 application(_:open:) 不触发）。
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletion completion: @escaping () -> Void
  ) {
    DispatchQueue.main.async {
      NotificationTapInbox.shared.receive(response)
      completion()
    }
  }

  // 系统交付 APNs 推送地址（横幅通知用）；转发给插件后交给桥缓存并推给 Dart 登记。
  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
    dshGoChannels?.setApnsDeviceToken(deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }
}
