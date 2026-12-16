import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // 冷启动时系统用 URL 唤起 App：把 URL 暂存到原生层，Flutter 就绪后（ready）再投递。
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
    if let response = connectionOptions.notificationResponse {
      NotificationTapInbox.shared.receive(response)
    }
    for context in connectionOptions.urlContexts {
      DshGoChannels.shared?.stashLaunchLink(context.url.absoluteString)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  // scene 模式下深链 / file:// 走这里（不是 AppDelegate.application(_:open:)）。
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    for context in URLContexts {
      DshGoChannels.shared?.pushLink(context.url.absoluteString)
    }
    super.scene(scene, openURLContexts: URLContexts)
  }
}
