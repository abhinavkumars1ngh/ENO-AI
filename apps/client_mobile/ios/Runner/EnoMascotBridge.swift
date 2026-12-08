import CoreMotion
import Flutter
import UIKit

/// Native iOS Core Motion bridge and shared mascot snapshot synchronizer.
///
/// Normalizes iOS Core Motion (g, +Y-up) into the same m/s^2 screen-aligned
/// coordinate system used by the shared Flutter Living Mascot Engine, applies
/// thermal-aware sampling intervals, respects Reduce Motion, and persists
/// non-sensitive mascot snapshots for WidgetKit / App Intents.
@MainActor
final class EnoMascotBridge: NSObject, FlutterStreamHandler {
  private static let shared = EnoMascotBridge()
  private let motionManager = CMMotionManager()
  private let queue: OperationQueue = {
    let q = OperationQueue()
    q.name = "local.eno.mascot.motion"
    q.qualityOfService = .userInteractive
    return q
  }()

  private var eventSink: FlutterEventSink?
  private var requestedIntervalSec: Double = 0.04

  static func attach(_ messenger: FlutterBinaryMessenger) {
    let eventChannel = FlutterEventChannel(
      name: "local.eno/mascot_sensors",
      binaryMessenger: messenger
    )
    eventChannel.setStreamHandler(shared)

    let methodChannel = FlutterMethodChannel(
      name: "local.eno/mascot_bridge",
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "isReduceMotionEnabled":
        result(UIAccessibility.isReduceMotionEnabled)
      case "hasOverlayPermission":
        // iOS does not support unrestricted third-party overlays above other apps.
        result(false)
      case "syncMascotState":
        if let args = call.arguments as? [String: Any] {
          let snapshot: [String: Any] = [
            "state": args["state"] as? String ?? "idle",
            "pose": args["pose"] as? String ?? "neutral",
            "bubble": args["bubble"] as? String ?? "",
            "updatedAtMs": args["updatedAtMs"] as? Int ?? 0,
            "enabled": args["enabled"] as? Bool ?? true,
          ]
          UserDefaults.standard.set(snapshot, forKey: "eno.mascot.snapshot.v1")
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  nonisolated func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    Task { @MainActor in
      self.eventSink = events
      if let dict = arguments as? [String: Any],
         let ms = dict["intervalMs"] as? NSNumber {
        self.requestedIntervalSec = max(0.02, min(0.25, ms.doubleValue / 1000.0))
      } else {
        self.requestedIntervalSec = 0.04
      }
      self.startMotionUpdates()
    }
    return nil
  }

  nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? {
    Task { @MainActor in
      self.stopMotionUpdates()
      self.eventSink = nil
    }
    return nil
  }

  private func effectiveInterval() -> Double {
    switch ProcessInfo.processInfo.thermalState {
    case .serious, .critical:
      return max(requestedIntervalSec, 0.10)
    case .fair:
      return max(requestedIntervalSec, 0.05)
    default:
      return requestedIntervalSec
    }
  }

  private func currentOrientationDegrees() -> Int {
    guard let scene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .first else {
      return 0
    }
    switch scene.interfaceOrientation {
    case .landscapeLeft: return 90
    case .portraitUpsideDown: return 180
    case .landscapeRight: return 270
    default: return 0
    }
  }

  private func startMotionUpdates() {
    stopMotionUpdates()
    let interval = effectiveInterval()

    if motionManager.isDeviceMotionAvailable {
      motionManager.deviceMotionUpdateInterval = interval
      motionManager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
        guard let self, let motion else { return }
        let g = 9.81
        let gravX = -motion.gravity.x * g
        let gravY = -motion.gravity.y * g
        let gravZ = -motion.gravity.z * g
        let ax = -(motion.gravity.x + motion.userAcceleration.x) * g
        let ay = -(motion.gravity.y + motion.userAcceleration.y) * g
        let az = -(motion.gravity.z + motion.userAcceleration.z) * g
        let tsMs = Int((ProcessInfo.processInfo.systemUptime * 1000.0).rounded())

        Task { @MainActor in
          guard let sink = self.eventSink else { return }
          sink([
            "timestampMs": tsMs,
            "ax": ax,
            "ay": ay,
            "az": az,
            "gx": motion.rotationRate.x,
            "gy": motion.rotationRate.y,
            "gz": motion.rotationRate.z,
            "gravX": gravX,
            "gravY": gravY,
            "gravZ": gravZ,
            "orientationDegrees": self.currentOrientationDegrees(),
            "hasAccelerometer": true,
            "hasGyroscope": self.motionManager.isGyroAvailable,
          ])
        }
      }
      return
    }

    // Fallback to raw accelerometer if fused deviceMotion is unavailable.
    if motionManager.isAccelerometerAvailable {
      motionManager.accelerometerUpdateInterval = interval
      motionManager.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
        guard let self, let data else { return }
        let g = 9.81
        let tsMs = Int((ProcessInfo.processInfo.systemUptime * 1000.0).rounded())
        Task { @MainActor in
          guard let sink = self.eventSink else { return }
          sink([
            "timestampMs": tsMs,
            "ax": -data.acceleration.x * g,
            "ay": -data.acceleration.y * g,
            "az": -data.acceleration.z * g,
            "gx": 0.0,
            "gy": 0.0,
            "gz": 0.0,
            "orientationDegrees": self.currentOrientationDegrees(),
            "hasAccelerometer": true,
            "hasGyroscope": false,
          ])
        }
      }
    }
  }

  private func stopMotionUpdates() {
    if motionManager.isDeviceMotionActive {
      motionManager.stopDeviceMotionUpdates()
    }
    if motionManager.isAccelerometerActive {
      motionManager.stopAccelerometerUpdates()
    }
  }
}
