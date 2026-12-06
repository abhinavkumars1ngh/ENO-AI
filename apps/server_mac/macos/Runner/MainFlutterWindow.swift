import Cocoa
import FlutterMacOS
import CoreImage

class MainFlutterWindow: NSWindow {
  static var bridge: FlutterMethodChannel?
  var tray: NSStatusItem?
  var statusItem: NSMenuItem?

  override func awakeFromNib() {
    let controller = FlutterViewController()
    let frame = self.frame
    self.contentViewController = controller
    self.setFrame(frame, display: true)
    self.minSize = NSSize(width: 520, height: 480)
    self.setContentSize(NSSize(width: 820, height: 860))
    RegisterGeneratedPlugins(registry: controller)
    let channel = FlutterMethodChannel(name: "local.eno/server", binaryMessenger: controller.engine.binaryMessenger)
    MainFlutterWindow.bridge = channel
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "status":
        self?.statusItem?.title = "Backend: \(call.arguments as? String ?? "unknown")"
        result(nil)
      case "qr":
        guard let text = call.arguments as? String,
              let png = EnoQRCode.png(for: text) else {
          result(FlutterError(code: "qr", message: "QR unavailable", details: nil)); return
        }
        result(FlutterStandardTypedData(bytes: png))
      case "terminate":
        (NSApp.delegate as? AppDelegate)?.allowTerminate = true
        result(nil)
        NSApp.terminate(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    tray?.button?.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "Eno Server")
    let menu = NSMenu()
    statusItem = NSMenuItem(title: "Backend: stopped", action: nil, keyEquivalent: "")
    menu.addItem(statusItem!)
    let open = NSMenuItem(title: "Open Eno Server", action: #selector(showServer), keyEquivalent: "")
    open.target = self; menu.addItem(open)
    let toggle = NSMenuItem(title: "Start / Stop backend", action: #selector(toggleBackend), keyEquivalent: "")
    toggle.target = self; menu.addItem(toggle)
    menu.addItem(NSMenuItem.separator())
    let quit = NSMenuItem(title: "Quit Eno Server", action: #selector(quitServer), keyEquivalent: "q")
    quit.target = self; menu.addItem(quit)
    tray?.menu = menu
    super.awakeFromNib()
  }

  @objc func showServer() {
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func toggleBackend() { MainFlutterWindow.bridge?.invokeMethod("toggleBackend", arguments: nil) }
  @objc func quitServer() { MainFlutterWindow.bridge?.invokeMethod("requestQuit", arguments: nil) }
  override func close() { orderOut(nil) }
}
