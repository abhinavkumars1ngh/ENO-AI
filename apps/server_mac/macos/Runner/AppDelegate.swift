import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  var allowTerminate = false
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if allowTerminate { return .terminateNow }
    MainFlutterWindow.bridge?.invokeMethod("requestQuit", arguments: nil)
    return .terminateCancel
  }
  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
