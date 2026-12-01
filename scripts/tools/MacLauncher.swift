import AppKit
import Darwin
import Foundation

guard let script = Bundle.main.url(forResource: "launch", withExtension: "sh") else {
    fputs("SolidWorks launcher script is missing.\n", stderr)
    exit(EXIT_FAILURE)
}

// While this file exists, show its notice (first line title, the rest the message). The launch
// scripts write it when Wine's startup stalls, usually on a macOS privacy prompt; an alert from
// the scripts themselves can't come forward, because macOS holds a background process's alert.
let noticeDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("solidworks-launcher-\(getpid())", isDirectory: true)
try? FileManager.default.createDirectory(at: noticeDirectory, withIntermediateDirectories: true)
let noticeFile = noticeDirectory.appendingPathComponent("notice")

// run-solidworks.sh keeps this file while SolidWorks has gone but its services are still closing.
let closingFile = noticeDirectory.appendingPathComponent("closing")

// Keep the native app alive so macOS can attribute the script's file access to it.
func startLauncher() throws {
    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
    launcher.arguments = [script.path] + Array(CommandLine.arguments.dropFirst())
    var environment = ProcessInfo.processInfo.environment
    environment["SW_LAUNCHER_NOTICE"] = noticeFile.path
    environment["SW_LAUNCHER_CLOSING"] = closingFile.path
    launcher.environment = environment
    launcher.terminationHandler = { process in
        DispatchQueue.main.async {
            try? FileManager.default.removeItem(at: closingFile)
            if opener.reopen {
                opener.reopen = false
                do {
                    try startLauncher()
                    return
                } catch {
                    fputs("Could not start SolidWorks again: \(error)\n", stderr)
                }
            }
            try? FileManager.default.removeItem(at: noticeDirectory)
            exit(process.terminationStatus)
        }
    }
    try launcher.run()
}

// This app stays registered until cleanup ends, so opening it again only sends it this request.
// Start SolidWorks once the old session (for example, a force-quit one) has been cleared.
final class Opener: NSObject, NSApplicationDelegate {
    var reopen = false

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if FileManager.default.fileExists(atPath: closingFile.path) { reopen = true }
        return false
    }
}
let opener = Opener()

final class Notice: NSObject {
    private var alert: NSAlert?

    @objc func dismiss(_ sender: Any?) {
        alert?.window.orderOut(nil)
    }

    func update() {
        guard let text = try? String(contentsOf: noticeFile, encoding: .utf8) else {
            alert?.window.orderOut(nil)
            alert = nil
            return
        }
        guard alert == nil else { return }
        let lines = text.split(separator: "\n", maxSplits: 1).map(String.init)
        let shown = NSAlert()
        shown.messageText = lines.first ?? "SolidWorks is still starting"
        shown.informativeText = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let button = shown.addButton(withTitle: "OK")
        button.target = self
        button.action = #selector(dismiss(_:))
        shown.layout()
        shown.window.level = .floating
        shown.window.center()
        NSApp.activate(ignoringOtherApps: true)
        shown.window.makeKeyAndOrderFront(nil)
        alert = shown
    }
}

let app = NSApplication.shared
// No Dock icon of its own: SolidWorks keeps the only one.
app.setActivationPolicy(.accessory)
app.delegate = opener
let notice = Notice()
do {
    try startLauncher()
} catch {
    fputs("Could not start the SolidWorks launcher: \(error)\n", stderr)
    exit(EXIT_FAILURE)
}
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in notice.update() }
app.run()
