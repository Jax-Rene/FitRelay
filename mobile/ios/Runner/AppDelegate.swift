import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TrainingTimeZone") {
      let channel = FlutterMethodChannel(
        name: "ai.suilian.suilian_ai/time_zone", binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        switch call.method {
        case "identifier":
          result(TimeZone.autoupdatingCurrent.identifier)
        case "cityNames":
          let ids = call.arguments as? [String] ?? []
          DispatchQueue.global(qos: .userInitiated).async {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_Hans_CN")
            formatter.dateFormat = "VVV"
            let now = Date()
            var labels = [String: String]()
            for id in ids {
              guard let zone = TimeZone(identifier: id) else { continue }
              formatter.timeZone = zone
              labels[id] = formatter.string(from: now)
            }
            DispatchQueue.main.async { [labels] in result(labels) }
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "VoiceInputPlugin") {
      VoiceInputPlugin.register(with: registrar)
    }
  }
}
