import AVFoundation
import CoreImage.CIFilterBuiltins
import Flutter
import Photos
import QuickLook
import UIKit
import UniformTypeIdentifiers

/// Records a voice message (channel "night_owl/voice").
///
/// "start" asks for the microphone the first time and begins a small AAC file
/// (.m4a) in the temporary folder; "level" is how loud it is now, 0 to 1;
/// "stop" ends it and answers {path, ms}, and with {leaveSession: true} does
/// not touch the audio session, which a call uses now; "cancel" throws the
/// recording away. Whatever
/// was playing is paused while it records, and the app's audio session goes
/// back to what it was afterwards, unless a phone call took it over.
final class NightOwlVoice: NSObject, FlutterPlugin {
  /// One channel of AAC: about 0.5 MB a minute, played by every phone.
  static let settings: [String: Any] = [
    AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
    AVSampleRateKey: 44100,
    AVNumberOfChannelsKey: 1,
    AVEncoderBitRateKey: 64000,
  ]

  private var recorder: AVAudioRecorder?
  private var before: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
  private var recordedMs = 0
  private var interruption: NSObjectProtocol?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/voice", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlVoice(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      AVAudioSession.sharedInstance().requestRecordPermission { [weak self] allowed in
        DispatchQueue.main.async {
          guard let self = self else { return result(nil) }
          guard allowed else {
            return result(
              FlutterError(code: "denied", message: "No microphone permission", details: nil))
          }
          do {
            try self.start()
            result(true)
          } catch {
            self.finish(keep: false)
            result(FlutterError(code: "failed", message: "Could not record", details: nil))
          }
        }
      }
    case "level":
      guard let recorder = recorder, recorder.isRecording else { return result(0.0) }
      recorder.updateMeters()
      // -50 dB and quieter is silence, 0 dB as loud as it gets.
      let power = Double(recorder.averagePower(forChannel: 0))
      result(max(0, min(1, (power + 50) / 50)))
    case "stop":
      guard let recorder = recorder else { return result(nil) }
      // A stopped recorder says 0, so an interrupted one keeps its length.
      let ms = recorder.isRecording ? Int(recorder.currentTime * 1000) : recordedMs
      let path = recorder.url.path
      if (call.arguments as? [String: Any])?["leaveSession"] as? Bool == true { before = nil }
      finish(keep: true)
      result(["path": path, "ms": ms])
    case "cancel":
      finish(keep: false)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start() throws {
    finish(keep: false)
    let session = AVAudioSession.sharedInstance()
    before = (session.category, session.mode, session.categoryOptions)
    try session.setCategory(
      .playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
    try session.setActive(true)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("night_owl_voice_\(UUID().uuidString).m4a")
    let recorder = try AVAudioRecorder(url: url, settings: NightOwlVoice.settings)
    recorder.isMeteringEnabled = true
    guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
    self.recorder = recorder
    recordedMs = 0
    interruption = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification, object: session, queue: .main
    ) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      guard let self = self, let recorder = self.recorder,
        raw.flatMap(AVAudioSession.InterruptionType.init) == .began
      else { return }
      // A call rings: end the recording here and leave the session to it.
      self.recordedMs = Int(recorder.currentTime * 1000)
      recorder.stop()
      self.before = nil
    }
  }

  private func finish(keep: Bool) {
    if let recorder = recorder {
      recorder.stop()
      if !keep { recorder.deleteRecording() }
    }
    recorder = nil
    interruption.map(NotificationCenter.default.removeObserver)
    interruption = nil
    guard let (category, mode, options) = before else { return }
    before = nil
    let session = AVAudioSession.sharedInstance()
    try? session.setActive(false, options: .notifyOthersOnDeactivation)
    try? session.setCategory(category, mode: mode, options: options)
  }
}

/// Lets a person choose a document to send (channel "night_owl/files").
/// "pick" opens the Files app's picker and answers {path, name, size} of a
/// copy in the temporary folder, or nil when they back out. "open" shows the
/// file at {path} with Quick Look, which also shares and saves it.
/// "save" adds a photo or video to the phone's library; "qr" draws a code.
final class NightOwlFiles: NSObject, FlutterPlugin, UIDocumentPickerDelegate,
  QLPreviewControllerDataSource
{
  private var pending: FlutterResult?
  private var opened: NSURL?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "night_owl/files", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NightOwlFiles(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "pick": pick(arguments?["extensions"] as? [String] ?? ["pdf"], result)
    case "open": open(arguments?["path"] as? String, result)
    case "save":
      save(arguments?["path"] as? String, video: arguments?["video"] as? Bool == true, result)
    case "qr": result(qr(arguments?["text"] as? String ?? ""))
    default: result(FlutterMethodNotImplemented)
    }
  }

  /// [text] as a black and white PNG, with room for the owl in the middle.
  private func qr(_ text: String) -> FlutterStandardTypedData? {
    let code = CIFilter.qrCodeGenerator()
    code.message = Data(text.utf8)
    code.correctionLevel = "H"
    guard let image = code.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
      let drawn = CIContext().createCGImage(image, from: image.extent),
      let png = UIImage(cgImage: drawn).pngData()
    else { return nil }
    return FlutterStandardTypedData(bytes: png)
  }

  /// Adds a photo or video to the phone's library. Only adding is asked for:
  /// the app sees nothing of what is there.
  private func save(_ path: String?, video: Bool, _ result: @escaping FlutterResult) {
    guard let path, FileManager.default.fileExists(atPath: path) else { return result(false) }
    let file = URL(fileURLWithPath: path)
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(FlutterError(code: "denied", message: nil, details: nil))
        }
        return
      }
      PHPhotoLibrary.shared().performChanges({
        PHAssetCreationRequest.forAsset().addResource(
          with: video ? .video : .photo, fileURL: file, options: nil)
      }) { done, _ in
        try? FileManager.default.removeItem(at: file)
        DispatchQueue.main.async { result(done) }
      }
    }
  }

  private func open(_ path: String?, _ result: @escaping FlutterResult) {
    guard let path = path, FileManager.default.fileExists(atPath: path),
      let top = Self.topController(),
      QLPreviewController.canPreview(NSURL(fileURLWithPath: path))
    else { return result(false) }
    opened = NSURL(fileURLWithPath: path)
    let preview = QLPreviewController()
    preview.dataSource = self
    top.present(preview, animated: true)
    result(true)
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { opened == nil ? 0 : 1 }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
    -> QLPreviewItem
  { opened ?? NSURL(fileURLWithPath: "/") }

  private func pick(_ extensions: [String], _ result: @escaping FlutterResult) {
    let types = extensions.compactMap { UTType(filenameExtension: $0) }
    guard let top = Self.topController(), pending == nil, !types.isEmpty else {
      return result(FlutterError(code: "busy", message: "Cannot open the picker", details: nil))
    }
    pending = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.delegate = self
    top.present(picker, animated: true)
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    guard let url = urls.first else { return answer(nil) }
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)
    answer(["path": url.path, "name": url.lastPathComponent, "size": size?.intValue ?? 0])
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { answer(nil) }

  private func answer(_ value: Any?) {
    pending?(value)
    pending = nil
  }

  private static func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    var top = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }
}
