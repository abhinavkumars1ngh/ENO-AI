import Flutter
import UIKit
import XCTest

final class RunnerTests: XCTestCase {
  @MainActor
  func testForegroundSceneDisplaysFlutter() async throws {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
        where scene.activationState == .foregroundActive {
        if scene.windows.contains(where: { window in
          window.isKeyWindow &&
            (window.rootViewController as? FlutterViewController)?.isDisplayingFlutterUI == true
        }) {
          return
        }
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    XCTFail("Eno did not render its first Flutter frame in the active iPhone window")
  }
}
