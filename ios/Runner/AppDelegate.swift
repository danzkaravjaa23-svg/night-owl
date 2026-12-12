import AVFoundation
import AudioToolbox
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Set before launch finishes so a tap that cold-starts the app is delivered.
    UNUserNotificationCenter.current().delegate = self
    NightOwlPushHub.shared.installNotificationSound()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlSystemSound") {
      NightOwlSystemSound.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlClipboard") {
      NightOwlClipboard.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlVideo") {
      NightOwlVideo.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlPush") {
      NightOwlPushHub.shared.attach(registrar)
    }
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    NightOwlPushHub.shared.received(deviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NightOwlPushHub.shared.registrationFailed()
  }

  // While the app is open the in-app chime and live lists already show new
  // activity, so no system banner is added on top. A test push from Settings
  // (thread "test") is the exception: the tester is looking at the app.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let thread = notification.request.content.threadIdentifier
    if thread == "test" {
      completionHandler([.banner, .sound, .list])
    } else {
      // A call push: the app shows the ringing call itself, even when its
      // live channel missed the call.
      if thread == "call" { NightOwlPushHub.shared.callPushed() }
      completionHandler([])
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    NightOwlPushHub.shared.opened(userInfo: response.notification.request.content.userInfo)
    completionHandler()
  }
}

/// APNs bridge for Dart (channel "night_owl/push").
/// Dart asks for permission, registers, reads the device token and takes the
/// route of a tapped notification. A tapped route is kept until Dart takes it,
/// so a tap that launches the app is never lost; "onOpen" only signals that
/// one is waiting.
final class NightOwlPushHub: NSObject {
  static let shared = NightOwlPushHub()
  private static let soundAsset = "assets/sounds/night_owl_chime.wav"
  private static let soundName = "night_owl_chime.wav"
  private static let routePattern = try! NSRegularExpression(
    pattern: "^(/(dm|post|creator)/[0-9a-fA-F-]{36}|/notifications)$")

  private var channel: FlutterMethodChannel?
  private var token: String?
  private var pendingRoute: String?

  private var environment: String {
    #if DEBUG
      return "development"
    #else
      return "production"
    #endif
  }

  func attach(_ registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/push", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "status":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        DispatchQueue.main.async { result(Self.describe(settings.authorizationStatus)) }
      }
    case "request":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) {
        granted, _ in
        DispatchQueue.main.async {
          if granted { UIApplication.shared.registerForRemoteNotifications() }
          result(granted)
        }
      }
    case "register":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        DispatchQueue.main.async {
          let allowed: Set<UNAuthorizationStatus> = [.authorized, .provisional, .ephemeral]
          if allowed.contains(settings.authorizationStatus) {
            UIApplication.shared.registerForRemoteNotifications()
          }
          result(nil)
        }
      }
    case "token":
      result(token.map { ["token": $0, "environment": environment] })
    case "unregister":
      // Signed out or push turned off: this install stops accepting pushes
      // even if the server could not be told; registering again restores it.
      UIApplication.shared.unregisterForRemoteNotifications()
      token = nil
      result(nil)
    case "takeRoute":
      let route = pendingRoute
      pendingRoute = nil
      result(route)
    case "openSettings":
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
      result(nil)
    case "build":
      result(Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func describe(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .provisional, .ephemeral: return "authorized"
    case .denied: return "denied"
    case .notDetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }

  func received(deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    token = hex
    channel?.invokeMethod("onToken", arguments: ["token": hex, "environment": environment])
  }

  func registrationFailed() {
    channel?.invokeMethod("onTokenError", arguments: nil)
  }

  func callPushed() {
    channel?.invokeMethod("onCall", arguments: nil)
  }

  func opened(userInfo: [AnyHashable: Any]) {
    guard let route = userInfo["route"] as? String,
      Self.routePattern.firstMatch(
        in: route, range: NSRange(route.startIndex..., in: route)) != nil
    else { return }
    pendingRoute = route
    channel?.invokeMethod("onOpen", arguments: nil)
  }

  /// Push alerts name "night_owl_chime.wav"; iOS looks for it in the main
  /// bundle or Library/Sounds. Flutter bundles it inside App.framework, so
  /// copy it once into Library/Sounds where the notification can play it.
  func installNotificationSound() {
    let key = FlutterDartProject.lookupKey(forAsset: Self.soundAsset)
    guard let source = Bundle.main.path(forResource: key, ofType: nil),
      let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
    else { return }
    let sounds = library.appendingPathComponent("Sounds", isDirectory: true)
    let target = sounds.appendingPathComponent(Self.soundName)
    let fm = FileManager.default
    let sourceSize = (try? fm.attributesOfItem(atPath: source)[.size] as? NSNumber)?.intValue
    let targetSize = (try? fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.intValue
    if sourceSize != nil && sourceSize == targetSize { return }
    try? fm.createDirectory(at: sounds, withIntermediateDirectories: true)
    try? fm.removeItem(at: target)
    try? fm.copyItem(atPath: source, toPath: target.path)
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

/// Lets Dart paste a copied picture into a chat (channel "night_owl/clipboard").
/// Only reads the general pasteboard when Dart asks, after the user chose Paste.
final class NightOwlClipboard: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/clipboard", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlClipboard(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasImage":
      result(UIPasteboard.general.hasImages)
    case "pending":
      // Metadata only: no paste prompt. nil when no picture is copied.
      let board = UIPasteboard.general
      result(board.hasImages ? board.changeCount : nil)
    case "image":
      guard let image = UIPasteboard.general.image else {
        result(nil)
        return
      }
      // Keep chat photos reasonable: longest side 1600 px, JPEG 0.85.
      let maxSide: CGFloat = 1600
      let size = image.size
      let scale = min(1, maxSide / max(size.width, size.height, 1))
      let target = CGSize(width: size.width * scale, height: size.height * scale)
      let renderer = UIGraphicsImageRenderer(size: target)
      let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
      result(resized.jpegData(compressionQuality: 0.85).map { FlutterStandardTypedData(bytes: $0) })
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

/// Re-encodes a picked video to 720p H.264 MP4 before upload (channel
/// "night_owl/video"). Phone videos are often 30-50 MB; 720p keeps them
/// sharp on a phone screen at a fraction of the size and of the data every
/// viewer downloads. Returns nil when the original should be kept.
final class NightOwlVideo: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/video", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlVideo(), channel: channel)
  }

  private static func fileSize(_ path: String) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  /// A small JPEG of an early frame, so grids never download the video.
  private static func poster(_ path: String, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 480, height: 480)
      let time = CMTime(seconds: 0.3, preferredTimescale: 600)
      let jpeg = (try? generator.copyCGImage(at: time, actualTime: nil))
        .flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.72) }
      DispatchQueue.main.async {
        result(jpeg.map { FlutterStandardTypedData(bytes: $0) })
      }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
      let path = arguments["path"] as? String
    else {
      result(FlutterMethodNotImplemented)
      return
    }
    if call.method == "poster" {
      NightOwlVideo.poster(path, result: result)
      return
    }
    guard call.method == "compress" else {
      result(FlutterMethodNotImplemented)
      return
    }
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard
      let session = AVAssetExportSession(
        asset: asset, presetName: AVAssetExportPreset1280x720)
    else {
      result(nil)
      return
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("nightowl-\(UUID().uuidString).mp4")
    session.outputURL = output
    session.outputFileType = .mp4
    session.shouldOptimizeForNetworkUse = true
    // The 720p preset alone writes about 7 Mbps. A byte budget of 2.8 Mbps
    // (measured: a 23.7 MB 1080p clip becomes 4.1 MB) is what streaming apps
    // use for phone video and is what every viewer then downloads.
    let seconds = CMTimeGetSeconds(asset.duration)
    if seconds.isFinite, seconds > 0 {
      session.fileLengthLimit = max(Int64(seconds * 2_800_000 / 8), 1_000_000)
    }
    session.exportAsynchronously {
      DispatchQueue.main.async {
        let before = NightOwlVideo.fileSize(path)
        let after = NightOwlVideo.fileSize(output.path)
        // Keep the original when export failed or did not make it smaller.
        guard session.status == .completed, after > 0, before == 0 || after < before
        else {
          try? FileManager.default.removeItem(at: output)
          result(nil)
          return
        }
        result(output.path)
      }
    }
  }
}
