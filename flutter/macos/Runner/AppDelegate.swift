import Cocoa
import FlutterMacOS

@objc(RustDeskApplication)
final class RustDeskApplication: NSApplication {
    private(set) var terminatingForService = false

    override func terminate(_ sender: Any?) {
        if Thread.isMainThread {
            super.terminate(sender)
            return
        }
        // During service takeover the IPC worker calls terminate and then
        // process::exit. Keep it out of exit until AppKit finishes teardown.
        DispatchQueue.main.sync {
            self.terminatingForService = true
            self.terminate(nil)
            self.terminatingForService = false
        }
    }
}

@main
class AppDelegate: FlutterAppDelegate {
    var launched = false;

    override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if (sender as? RustDeskApplication)?.terminatingForService == true {
            return .terminateNow
        }
        return super.applicationShouldTerminate(sender)
    }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      dummy_method_to_enforce_bundling()
    // https://github.com/leanflutter/window_manager/issues/214
    return false
  }
    
    override func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if (launched) {
            handle_applicationShouldOpenUntitledFile();
        }
        return true
    }
    
    override func applicationDidFinishLaunching(_ aNotification: Notification) {
        launched = true;
        NSApplication.shared.activate(ignoringOtherApps: true);
    }
}
