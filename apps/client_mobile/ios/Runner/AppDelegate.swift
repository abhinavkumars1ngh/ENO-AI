import Flutter
import UIKit
import Vision

@MainActor enum EnoCameraBridge {
  private static var pending: String?
  private static var channel: FlutterMethodChannel?

  static func offer(_ question: String) {
    pending = String(question.prefix(2000))
    channel?.invokeMethod("available", arguments: nil)
  }

  nonisolated private static func recognizeTextInImage(_ data: Data) -> [String: Any] {
    let t0 = CFAbsoluteTimeGetCurrent()
    guard !data.isEmpty, data.count <= 20 << 20,
          let uiImage = UIImage(data: data),
          let cgImage = uiImage.cgImage else {
      return ["text": "", "lineCount": 0, "elapsedMs": 0]
    }
    var lines: [String] = []
    let request = VNRecognizeTextRequest { req, _ in
      guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
      lines = observations.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    }
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try? handler.perform([request])
    let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000.0).rounded()))
    return [
      "text": lines.joined(separator: "\n"),
      "lineCount": lines.count,
      "elapsedMs": elapsedMs,
    ]
  }

  nonisolated static func readText(_ data: Data) async -> String {
    await Task.detached(priority: .userInitiated) {
      let text = recognizeTextInImage(data)["text"] as? String ?? ""
      return text.isEmpty ? "No readable text found. Try a closer photo." : String(text.prefix(16000))
    }.value
  }

  static func attach(_ messenger: FlutterBinaryMessenger) {
    let bridge = FlutterMethodChannel(name: "local.eno/siri_camera", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler { call, result in
      if call.method == "exportAskShortcut" {
        let name = "Ask ENO AI"
        let directory: String?
        if #available(iOS 26, *) { directory = nil } else { directory = "ClassicShortcut" }
        guard let shortcut = Bundle.main.url(forResource: name, withExtension: "shortcut", subdirectory: directory),
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              var presenter = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
          result(FlutterError(code: "unavailable", message: "Could not open the shortcut installer.", details: nil))
          return
        }
        while let next = presenter.presentedViewController { presenter = next }
        presenter.present(UIDocumentPickerViewController(forExporting: [shortcut], asCopy: true), animated: true)
        result(nil)
        return
      }
      if call.method == "compressPhoto" {
        guard let typed = call.arguments as? FlutterStandardTypedData,
              let jpeg = PhotoJpeg.encode(typed.data, maxDimension: 768, quality: 0.72) else {
          result(FlutterError(code: "photo", message: "Photo unavailable", details: nil))
          return
        }
        result(FlutterStandardTypedData(bytes: jpeg))
        return
      }
      if call.method == "recognizeText" {
        guard let typed = call.arguments as? FlutterStandardTypedData else {
          result(["text": "", "lineCount": 0, "elapsedMs": 0])
          return
        }
        let payload = typed.data
        DispatchQueue.global(qos: .userInitiated).async {
          let ocr = recognizeTextInImage(payload)
          DispatchQueue.main.async { result(ocr) }
        }
        return
      }
      guard call.method == "take" else { result(FlutterMethodNotImplemented); return }
      let question = pending
      pending = nil
      result(question)
    }
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    if #available(iOS 18, *) { EnoShortcuts.updateAppShortcutParameters() }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    PlannerBridge.attach(engineBridge.applicationRegistrar.messenger())
    FitnessBridge.attach(engineBridge.applicationRegistrar.messenger())
    EnoCameraBridge.attach(engineBridge.applicationRegistrar.messenger())
    EnoMascotBridge.attach(engineBridge.applicationRegistrar.messenger())
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
