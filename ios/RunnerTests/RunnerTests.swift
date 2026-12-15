import AVFoundation
import Flutter
import UIKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  /// The recorder accepts the voice message format (nothing is recorded).
  func testVoiceMessageFormatIsAccepted() throws {
    // As the app does before it records; without it no format is accepted.
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("format-\(UUID().uuidString).m4a")
    let recorder = try AVAudioRecorder(url: url, settings: NightOwlVoice.settings)
    defer { recorder.deleteRecording() }
    XCTAssertTrue(recorder.prepareToRecord())
    XCTAssertFalse(recorder.isRecording)
  }

  /// Stopping or cancelling without a recording is harmless.
  func testVoiceStopsAndCancelsWithoutARecording() {
    let voice = NightOwlVoice()
    for method in ["stop", "cancel", "level"] {
      let answered = expectation(description: method)
      voice.handle(FlutterMethodCall(methodName: method, arguments: nil)) { _ in
        answered.fulfill()
      }
      wait(for: [answered], timeout: 2)
    }
  }

  /// A colour matrix of the wrong size is refused, never half applied.
  func testVideoFilterNeedsAWholeMatrix() {
    let answered = expectation(description: "refused")
    NightOwlVideo().handle(
      FlutterMethodCall(
        methodName: "compress", arguments: ["path": "/nowhere.mov", "matrix": [1.0, 0.0]])
    ) { answer in
      XCTAssertEqual((answer as? FlutterError)?.code, "matrix")
      answered.fulfill()
    }
    wait(for: [answered], timeout: 2)
  }
}
