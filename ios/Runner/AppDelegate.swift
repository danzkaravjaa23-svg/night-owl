import AudioToolbox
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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlSystemSound") {
      NightOwlSystemSound.register(with: registrar)
    }
  }
}

/// Plays Night Owl's short in-app chime through System Sound Services.
/// System sounds follow the ringer switch and ringer volume, mix with other
/// audio, and never change the app's AVAudioSession, so Reels and video
/// playback are unaffected. Only bundled assets on the allow-list can play.
final class NightOwlSystemSound: NSObject, FlutterPlugin {
  private static let allowedAssets: Set<String> = ["assets/sounds/night_owl_chime.wav"]
  private let registrar: FlutterPluginRegistrar
  private var soundIds: [String: SystemSoundID] = [:]

  init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/system_sound", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlSystemSound(registrar: registrar), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "play", let asset = call.arguments as? String,
      Self.allowedAssets.contains(asset)
    else {
      result(FlutterMethodNotImplemented)
      return
    }
    if let soundId = soundIds[asset] {
      AudioServicesPlaySystemSound(soundId)
      result(true)
      return
    }
    let key = registrar.lookupKey(forAsset: asset)
    guard let path = Bundle.main.path(forResource: key, ofType: nil) else {
      result(false)
      return
    }
    var soundId: SystemSoundID = 0
    guard
      AudioServicesCreateSystemSoundID(URL(fileURLWithPath: path) as CFURL, &soundId)
        == kAudioServicesNoError
    else {
      result(false)
      return
    }
    soundIds[asset] = soundId
    AudioServicesPlaySystemSound(soundId)
    result(true)
  }

  deinit {
    for soundId in soundIds.values {
      AudioServicesDisposeSystemSoundID(soundId)
    }
  }
}
