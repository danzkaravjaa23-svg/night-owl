import AVFoundation
import AudioToolbox
import CallKit
import Contacts
import Flutter
import PushKit
import UIKit
import UserNotifications
import livekit_client

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Set before launch finishes so a tap that cold-starts the app is delivered.
    UNUserNotificationCenter.current().delegate = self
    NightOwlPushHub.shared.installNotificationSound()
    NightOwlPushHub.shared.offerReplies()
    // PushKit must be ready before launch finishes: a call push may be what
    // launched the app.
    NightOwlCalls.shared.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlSystemSound") {
      NightOwlSystemSound.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlCallSound") {
      NightOwlCallSound.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlScreen") {
      NightOwlScreen.register(with: registrar)
    }
    // Voice messages and files in chats (NightOwlChatMedia.swift).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlVoice") {
      NightOwlVoice.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlFiles") {
      NightOwlFiles.register(with: registrar)
    }
    // Camera filters for video calls (NightOwlVideoFilter.m).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlVideoFilter") {
      NightOwlVideoFilter.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlClipboard") {
      NightOwlClipboard.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlContacts") {
      NightOwlContacts.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlVideo") {
      NightOwlVideo.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlPush") {
      NightOwlPushHub.shared.attach(registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightOwlCalls") {
      NightOwlCalls.shared.attach(registrar)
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
    #if DEBUG
      // Simulator only: PushKit does not run there, so `xcrun simctl push`
      // of an alert carrying "debug_voip_call" stands in for a VoIP push to
      // try the CallKit screens. Not in release builds.
      if let call = notification.request.content.userInfo["debug_voip_call"] as? [String: Any] {
        NightOwlCalls.shared.reportIncoming(call) {}
        completionHandler([])
        return
      }
    #endif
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
    if let typed = response as? UNTextInputNotificationResponse {
      NightOwlPushHub.shared.reply(typed.userText, to: response.notification.request.content) {
        completionHandler()
      }
      return
    }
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
    pattern: "^(/(dm|post|creator|group)/[0-9a-fA-F-]{36}|/notifications)$")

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
    case "badge":
      let count = max(0, call.arguments as? Int ?? 0)
      if #available(iOS 16.0, *) {
        UNUserNotificationCenter.current().setBadgeCount(count)
      } else {
        UIApplication.shared.applicationIconBadgeNumber = count
      }
      result(nil)
    case "replies":
      // Kept for answers on a notice, which come while no Dart is running.
      let args = call.arguments as? [String: String]
      for key in ["url", "key", "language"] {
        UserDefaults.standard.set(args?[key], forKey: "night_owl.reply.\(key)")
      }
      offerReplies()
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

  private static func words(_ mongolian: String, _ english: String) -> String {
    UserDefaults.standard.string(forKey: "night_owl.reply.language") == "en" ? english : mongolian
  }

  /// A notice of a message has a box to answer in. On a locked phone iOS asks
  /// for its owner first.
  func offerReplies() {
    let reply = UNTextInputNotificationAction(
      identifier: "reply", title: Self.words("Хариулах", "Reply"),
      options: [.authenticationRequired],
      textInputButtonTitle: Self.words("Илгээх", "Send"),
      textInputPlaceholder: Self.words("Мессеж бичих…", "Message…"))
    UNUserNotificationCenter.current().setNotificationCategories([
      UNNotificationCategory(
        identifier: "NIGHT_OWL_MESSAGE", actions: [reply], intentIdentifiers: [])
    ])
  }

  /// Sends what was typed on a notice, with the ticket the notice brought
  /// (reply_from_push). The app stays closed. The server takes a ticket once,
  /// so asking again after a lost answer cannot send it twice.
  func reply(
    _ text: String, to notice: UNNotificationContent, done: @escaping () -> Void
  ) {
    let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let kept = UserDefaults.standard
    guard !words.isEmpty else { return done() }
    guard let ticket = notice.userInfo["reply"] as? String,
      let base = kept.string(forKey: "night_owl.reply.url"),
      let key = kept.string(forKey: "night_owl.reply.key"),
      let url = URL(string: "\(base)/rest/v1/rpc/reply_from_push"),
      let body = try? JSONSerialization.data(withJSONObject: [
        "p_ticket": ticket, "p_body": String(words.prefix(4000)),
      ])
    else {
      replyFailed(words, notice: notice)
      return done()
    }
    var request = URLRequest(url: url, timeoutInterval: 10)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(key, forHTTPHeaderField: "apikey")
    let task = UIApplication.shared.beginBackgroundTask(withName: "reply")
    func attempt(_ left: Int) {
      URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // No answer or a busy server: once more. A refusal stays one.
        if (status == 0 || status >= 500) && left > 0 { return attempt(left - 1) }
        DispatchQueue.main.async {
          if !(200..<300).contains(status) { self?.replyFailed(words, notice: notice) }
          done()
          UIApplication.shared.endBackgroundTask(task)
        }
      }.resume()
    }
    attempt(1)
  }

  /// Says so, with the words that would be lost; a tap opens the chat.
  private func replyFailed(_ words: String, notice: UNNotificationContent) {
    let content = UNMutableNotificationContent()
    content.title = Self.words("Хариу илгээгдсэнгүй", "Your reply was not sent")
    content.body = words
    content.threadIdentifier = notice.threadIdentifier
    if let route = notice.userInfo["route"] { content.userInfo = ["route": route] }
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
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

/// Calls that ring like a phone call, also with the app closed or the phone
/// locked: a PushKit VoIP push is shown through CallKit (system call screen,
/// ringtone) and bridged to Dart on "night_owl/calls". iOS requires every
/// VoIP push to be reported to CallKit at once, so that happens here before
/// anything else, even for a push that cannot be read.
final class NightOwlCalls: NSObject, PKPushRegistryDelegate, CXProviderDelegate {
  static let shared = NightOwlCalls()
  /// A call rings at most this long here (the caller gives up at 45 s).
  private static let ringSeconds: TimeInterval = 50

  private let provider: CXProvider
  private var registry: PKPushRegistry?
  private var channel: FlutterMethodChannel?
  private var voipToken: String?
  /// Dart asked for the waiting events; later ones go straight to it.
  private var listening = false
  /// Events from before Dart listened (a cold start from a call).
  private var pending: [[String: Any]] = []
  /// Calls CallKit shows: id -> answered here.
  private var calls: [UUID: Bool] = [:]
  private var ringTimers: [UUID: Timer] = [:]
  /// An answered call waits for CallKit's audio session before Dart joins.
  private var answerWaitingForAudio: UUID?
  /// CallKit has turned its audio session on for the answered call.
  private var audioActive = false
  /// Starting or stopping the call's audio engine takes a moment: off the main
  /// thread, one after the other.
  private let audioQueue = DispatchQueue(label: "night_owl.call_audio")

  private override init() {
    let config = CXProviderConfiguration()
    config.supportsVideo = true
    config.maximumCallGroups = 1
    config.maximumCallsPerCallGroup = 1
    config.supportedHandleTypes = [.generic]
    // Night Owl calls stay out of the Phone app's Recents.
    config.includesCallsInRecents = false
    // Night Owl's own ringtone (in the app bundle); the system one if missing.
    config.ringtoneSound = NightOwlCallSound.ringtone
    provider = CXProvider(configuration: config)
    super.init()
    provider.setDelegate(self, queue: nil)
  }

  private var environment: String {
    #if DEBUG
      return "development"
    #else
      return "production"
    #endif
  }

  func start() {
    guard registry == nil else { return }
    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    self.registry = registry
  }

  func attach(_ registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/calls", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    listening = false  // a new engine asks for the waiting events again
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "voipToken":
      result(voipToken.map { ["token": $0, "environment": environment] })
    case "takeEvents":
      listening = true
      let events = pending
      pending = []
      result(events)
    case "end":
      let args = call.arguments as? [String: Any]
      if let id = args?["id"] as? String, let uuid = UUID(uuidString: id) {
        end(uuid, reason: args?["reason"] as? String ?? "remote")
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func emit(_ event: [String: Any]) {
    if listening, let channel = channel {
      channel.invokeMethod("onEvent", arguments: event)
    } else {
      pending.append(event)
      if pending.count > 20 { pending.removeFirst() }
    }
  }

  private static func key(_ uuid: UUID) -> String { uuid.uuidString.lowercased() }

  // MARK: PushKit

  func pushRegistry(
    _ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType
  ) {
    let hex = credentials.token.map { String(format: "%02x", $0) }.joined()
    voipToken = hex
    if listening {
      channel?.invokeMethod("onVoipToken", arguments: ["token": hex, "environment": environment])
    }
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    voipToken = nil
  }

  func pushRegistry(
    _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType, completion: @escaping () -> Void
  ) {
    reportIncoming(payload.dictionaryPayload["call"] as? [String: Any], completion: completion)
  }

  /// Shows the system incoming-call screen for one call push.
  func reportIncoming(_ call: [String: Any]?, completion: @escaping () -> Void) {
    let id = (call?["id"] as? String).flatMap { UUID(uuidString: $0) }
    let uuid = id ?? UUID()
    let name = String((call?["caller"] as? String ?? "Night Owl").prefix(60))
    let callerId = call?["caller_id"] as? String ?? ""
    let video = call?["video"] as? Bool ?? false
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: callerId.isEmpty ? name : callerId)
    update.localizedCallerName = name
    update.hasVideo = video
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      DispatchQueue.main.async {
        defer { completion() }
        guard let self = self, error == nil else { return }  // e.g. Do Not Disturb
        guard id != nil else {
          // Unreadable push: it had to be reported; end it straight away.
          self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
          return
        }
        self.calls[uuid] = false
        self.ringTimers[uuid]?.invalidate()
        self.ringTimers[uuid] = Timer.scheduledTimer(
          withTimeInterval: Self.ringSeconds, repeats: false
        ) { [weak self] _ in
          if self?.calls[uuid] == false { self?.end(uuid, reason: "unanswered") }
        }
        self.emit([
          "type": "incoming", "id": Self.key(uuid), "caller": name,
          "callerId": callerId, "video": video,
        ])
      }
    }
  }

  /// Dart (or the ring timer) ends a call CallKit is showing.
  func end(_ uuid: UUID, reason: String) {
    guard calls[uuid] != nil else { return }
    let why: CXCallEndedReason
    switch reason {
    case "unanswered": why = .unanswered
    case "answeredElsewhere": why = .answeredElsewhere
    case "declinedElsewhere": why = .declinedElsewhere
    case "failed": why = .failed
    default: why = .remoteEnded
    }
    provider.reportCall(with: uuid, endedAt: Date(), reason: why)
    forget(uuid)
  }

  private func forget(_ uuid: UUID) {
    calls[uuid] = nil
    ringTimers[uuid]?.invalidate()
    ringTimers[uuid] = nil
    if answerWaitingForAudio == uuid { answerWaitingForAudio = nil }
    // No system call is left: calls made in the app start their own audio.
    if calls.isEmpty { openAudio(true) }
  }

  // MARK: Call audio

  /// Lets the call's audio engine run or holds it back. An engine that starts
  /// before CallKit has turned the audio session on stays silent for the whole
  /// call: nobody is heard.
  private func openAudio(_ open: Bool) {
    audioQueue.async {
      LiveKitPlugin.setEngineAvailability(isInputAvailable: open, isOutputAvailable: open)
    }
  }

  /// Before an answer is given to CallKit: the engine waits, and the session
  /// CallKit is about to turn on is one for talking. Never waited for on the
  /// main thread: stopping a running engine (a live being watched) may need it.
  private func holdAudio(then answer: @escaping () -> Void) {
    audioActive = false
    audioQueue.async {
      LiveKitPlugin.setEngineAvailability(isInputAvailable: false, isOutputAvailable: false)
      DispatchQueue.main.async {
        try? AVAudioSession.sharedInstance().setCategory(
          .playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
        answer()
      }
    }
  }

  // MARK: CallKit

  func providerDidReset(_ provider: CXProvider) {
    for uuid in calls.keys { emit(["type": "end", "id": Self.key(uuid), "answered": calls[uuid] ?? false]) }
    for uuid in Array(calls.keys) { forget(uuid) }
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    let uuid = action.callUUID
    guard calls[uuid] != nil else {
      action.fail()
      return
    }
    calls[uuid] = true
    ringTimers[uuid]?.invalidate()
    ringTimers[uuid] = nil
    answerWaitingForAudio = uuid
    holdAudio { action.fulfill() }
    // Join once CallKit's audio session is active, or after 1.5 s anyway.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      self?.releaseAnswer(uuid)
    }
    // CallKit never said so: better to try than a call without any sound.
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self = self, self.calls[uuid] != nil, !self.audioActive else { return }
      self.openAudio(true)
    }
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    audioActive = true
    openAudio(true)
    if let uuid = answerWaitingForAudio { releaseAnswer(uuid) }
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    audioActive = false
    // Comes after the call has ended too: then the app's own calls may run.
    openAudio(calls.isEmpty)
  }

  private func releaseAnswer(_ uuid: UUID) {
    guard answerWaitingForAudio == uuid else { return }
    answerWaitingForAudio = nil
    emit(["type": "answer", "id": Self.key(uuid)])
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    let uuid = action.callUUID
    let answered = calls[uuid] ?? false
    forget(uuid)
    action.fulfill()
    emit(["type": "end", "id": Self.key(uuid), "answered": answered])
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    action.fulfill()
    emit(["type": "mute", "id": Self.key(action.callUUID), "muted": action.isMuted])
  }
}

/// Plays Night Owl's short in-app chime through System Sound Services.
/// System sounds follow the ringer switch and ringer volume, mix with other
/// audio, and never change the app's AVAudioSession, so Reels and video
/// playback are unaffected. Only bundled assets on the allow-list can play.
final class NightOwlSystemSound: NSObject, FlutterPlugin {
  private static let allowedAssets: Set<String> = [
    "assets/sounds/night_owl_chime.wav", "assets/sounds/night_owl_pop.wav",
  ]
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

/// What a call sounds like inside the app (channel "night_owl/call_sound").
///
/// "ringback" is the tone the caller hears while the other phone rings. It
/// loops through the call's own audio (earpiece or speaker), so Dart starts
/// it once the call's audio is set up.
///
/// "ring" is Night Owl's ringtone for the in-app ringing screen (the system
/// call screen plays the same file itself). It is a system sound: the ringer
/// switch and ringer volume decide whether it is heard, the phone vibrates
/// with it, and the app's audio session is left alone.
final class NightOwlCallSound: NSObject, FlutterPlugin {
  /// In the app bundle (ios/Runner): CallKit only looks there.
  static let ringtone = "night_owl_ring.caf"
  private static let ringbackAsset = "assets/sounds/night_owl_ringback.wav"
  private let registrar: FlutterPluginRegistrar
  private var ringback: AVAudioPlayer?
  private var ringId: SystemSoundID = 0
  private var buzz: Timer?

  init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/call_sound", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlCallSound(registrar: registrar), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "ringback":
      stop()
      startRingback()
      result(nil)
    case "ring":
      stop()
      startRing()
      result(nil)
    case "stop":
      stop()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startRingback() {
    let key = registrar.lookupKey(forAsset: Self.ringbackAsset)
    guard let path = Bundle.main.path(forResource: key, ofType: nil),
      let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
    else { return }
    player.numberOfLoops = -1
    player.volume = 0.7
    player.play()
    ringback = player
  }

  private func startRing() {
    guard let url = Bundle.main.url(forResource: Self.ringtone, withExtension: nil) else { return }
    var id: SystemSoundID = 0
    guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else {
      return
    }
    ringId = id
    playRing(id)
    buzz = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { _ in
      AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }
  }

  /// Plays the ringtone again each time it ends, until it is stopped.
  private func playRing(_ id: SystemSoundID) {
    AudioServicesPlayAlertSoundWithCompletion(id) { [weak self] in
      DispatchQueue.main.async {
        guard let self = self, self.ringId == id else { return }
        self.playRing(id)
      }
    }
  }

  private func stop() {
    ringback?.stop()
    ringback = nil
    buzz?.invalidate()
    buzz = nil
    if ringId != 0 {
      // Disposing a system sound also stops it.
      AudioServicesDisposeSystemSoundID(ringId)
      ringId = 0
    }
  }

  deinit {
    stop()
  }
}

/// Keeps the screen on while Dart asks for it (channel "night_owl/screen").
/// A video call or a live stream is watched without touching the phone, and
/// a screen that locks takes the camera and the picture with it.
final class NightOwlScreen: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/screen", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlScreen(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let on = call.arguments as? Bool else {
      result(FlutterMethodNotImplemented)
      return
    }
    switch call.method {
    case "keepAwake":
      UIApplication.shared.isIdleTimerDisabled = on
    case "proximity":
      // The screen goes dark at the ear while a voice call is on the earpiece.
      UIDevice.current.isProximityMonitoringEnabled = on
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    result(nil)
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

/// The names and numbers in the phone's contacts, so that a friend can be
/// invited by message (channel "night_owl/contacts"). They are shown in the app
/// and go nowhere else.
final class NightOwlContacts: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/contacts", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlContacts(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "list" else { return result(FlutterMethodNotImplemented) }
    let store = CNContactStore()
    store.requestAccess(for: .contacts) { allowed, _ in
      guard allowed else {
        DispatchQueue.main.async {
          result(FlutterError(code: "denied", message: nil, details: nil))
        }
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let request = CNContactFetchRequest(keysToFetch: [
          CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
          CNContactPhoneNumbersKey as CNKeyDescriptor,
        ])
        request.sortOrder = .userDefault
        var people: [[String: String]] = []
        do {
          try store.enumerateContacts(with: request) { contact, _ in
            let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
            for number in contact.phoneNumbers {
              people.append(["name": name, "phone": number.value.stringValue])
            }
          }
          DispatchQueue.main.async { result(people) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "failed", message: nil, details: nil))
          }
        }
      }
    }
  }
}

/// Re-encodes a picked video to 720p H.264 MP4 before upload (channel
/// "night_owl/video"). Phone videos are often 30-50 MB; 720p keeps them
/// sharp on a phone screen at a fraction of the size and of the data every
/// viewer downloads. Returns nil when the original should be kept.
///
/// With a "matrix" (a photo filter's 4x5 colour matrix, see
/// lib/core/constants/photo_filters.dart) the colours are changed on the way.
/// The original is then no substitute, so a failure is an error instead.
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

  /// A small JPEG of an early frame, so grids never download the video. [path]
  /// is a file or an https address, of which only the needed part is fetched.
  private static func poster(_ path: String, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let remote = path.hasPrefix("https://") ? URL(string: path) : nil
      let generator = AVAssetImageGenerator(
        asset: AVURLAsset(url: remote ?? URL(fileURLWithPath: path)))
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

  /// Applies [matrix] to every frame, to the same numbers Flutter's
  /// ColorFilter.matrix sees in the preview: encoded RGB, not linear light.
  static func recoloured(_ asset: AVAsset, matrix m: [Double]) -> AVVideoComposition {
    func row(_ i: Int) -> CIVector {
      CIVector(x: m[i * 5], y: m[i * 5 + 1], z: m[i * 5 + 2], w: m[i * 5 + 3])
    }
    let parameters: [String: Any] = [
      "inputRVector": row(0), "inputGVector": row(1),
      "inputBVector": row(2), "inputAVector": row(3),
      // Flutter's last column counts in 0-255.
      "inputBiasVector": CIVector(
        x: m[4] / 255, y: m[9] / 255, z: m[14] / 255, w: m[19] / 255),
    ]
    let context = CIContext(options: [.workingColorSpace: NSNull()])
    let composition = AVMutableVideoComposition(asset: asset) { request in
      let coloured = request.sourceImage
        .applyingFilter("CIColorMatrix", parameters: parameters)
        .applyingFilter("CIColorClamp")
      request.finish(with: coloured.cropped(to: request.sourceImage.extent), context: context)
    }
    // An HDR recording is brought to ordinary colours first.
    composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    return composition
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
    let matrix = arguments["matrix"] as? [Double]
    guard matrix == nil || matrix?.count == 20 else {
      result(FlutterError(code: "matrix", message: "Not a 4x5 colour matrix", details: nil))
      return
    }
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard
      let session = AVAssetExportSession(
        asset: asset, presetName: AVAssetExportPreset1280x720)
    else {
      result(
        matrix == nil
          ? nil : FlutterError(code: "export", message: "Cannot export this video", details: nil))
      return
    }
    if let matrix = matrix {
      session.videoComposition = NightOwlVideo.recoloured(asset, matrix: matrix)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("nightowl-\(UUID().uuidString).mp4")
    session.outputURL = output
    session.outputFileType = .mp4
    session.shouldOptimizeForNetworkUse = true
    // Not the place where it was filmed, nor the phone.
    session.metadataItemFilter = AVMetadataItemFilter.forSharing()
    // The 720p preset alone writes about 7 Mbps. A byte budget of 2.8 Mbps
    // (measured: a 23.7 MB 1080p clip becomes 4.1 MB) is what streaming apps
    // use for phone video and is what every viewer then downloads.
    let seconds = CMTimeGetSeconds(asset.duration)
    if seconds.isFinite, seconds > 0 {
      session.fileLengthLimit = max(Int64(seconds * 2_800_000 / 8), 1_000_000)
    }
    session.exportAsynchronously {
      DispatchQueue.main.async {
        let after = NightOwlVideo.fileSize(output.path)
        if matrix != nil {
          if session.status == .completed, after > 0 { return result(output.path) }
          try? FileManager.default.removeItem(at: output)
          return result(
            FlutterError(
              code: "export", message: session.error?.localizedDescription, details: nil))
        }
        // The original only when the export failed: it still says where it was
        // filmed, so a copy that did not get smaller is the better one.
        guard session.status == .completed, after > 0 else {
          try? FileManager.default.removeItem(at: output)
          result(nil)
          return
        }
        result(output.path)
      }
    }
  }
}
