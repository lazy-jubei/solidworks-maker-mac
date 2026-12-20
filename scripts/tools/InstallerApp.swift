// The guided installer's window. installer-ui.zsh compiles this locally with the Command
// Line Tools' swiftc, so nothing is downloaded or needs signing, and Gatekeeper does not
// quarantine it. The window runs scripts/install-guided.sh with SW_INSTALLER_UI=app:
// lines starting with "@@sw<TAB>" are prompts and progress, every other line goes to the
// built-in terminal pane, and answers are written back on the script's standard input.
// Quitting stops the script's whole process group, including the dashboard browser.
import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

enum Step: Int, CaseIterable, Identifiable {
    case launcher, wine, components, start, solidworks, finish
    var id: Int { rawValue }

    init?(key: String) {
        switch key {
        case "wine": self = .wine
        case "launcher": self = .launcher
        case "components": self = .components
        case "start": self = .start
        case "solidworks": self = .solidworks
        case "finish": self = .finish
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .wine: return "Prepare Wine"
        case .launcher: return "Download the Launcher"
        case .components: return "Install components"
        case .start: return "Start from Chrome"
        case .solidworks: return "Install SolidWorks"
        case .finish: return "Finish"
        }
    }

    // Shown under the step in the sidebar.
    var subtitle: String {
        switch self {
        case .wine: return "Automatic · 20–40 min first time"
        case .launcher: return "Sign in · a few minutes"
        case .components: return "Automatic · a few minutes"
        case .start: return "Click Install"
        case .solidworks: return "In the SolidWorks installer"
        case .finish: return "Add to Applications, sign in"
        }
    }

    // Shown while the step runs.
    var explanation: String {
        switch self {
        case .wine:
            return "Setting up Wine, which runs SolidWorks on your Mac. The first time takes 20–40 minutes. After that, about 10 minutes. You can leave this running."
        case .launcher:
            return "Get the 3DEXPERIENCE Launcher from your SolidWorks Maker account. SolidWorks installs through it. If it is needed, Chrome opens so you can sign in and download it."
        case .components:
            return "Installing the Launcher and the parts SolidWorks needs to sign in. This takes a few minutes."
        case .start:
            return "In the Chrome window, click Install next to SOLIDWORKS Design."
        case .solidworks:
            return "In the SolidWorks installer window, click Next on each page, then Install."
        case .finish:
            return "Adding SolidWorks to Applications, then opening SolidWorks so you can sign in."
        }
    }
}

enum Page: Equatable {
    case working
    case existing
    case missingInstallation(image: String)
    // uninstall: nil for no Uninstall button; "" to ask for the folder; else the folder found.
    case message(title: String, text: String, button: String, waitFor: String, uninstall: String?)
    // The script is watching for something to happen; no answer is needed.
    case waiting(title: String, text: String)
    case url(text: String)
    case msi(text: String, browser: Bool)
    case failed(stage: String)
    case finished(text: String)
}

struct LogLine: Identifiable {
    let id: Int
    let text: String
}

final class Installer: ObservableObject {
    @Published var page: Page = .working
    @Published var step: Step = .launcher
    @Published var stage = "Starting"
    @Published var status = ""
    @Published var log: [LogLine] = []
    @Published var showTerminal = false
    @Published var field = ""
    // Computed from the field, not stored: a stored flag updated only on submit or by the
    // poll could stay stale after the field changed, leaving Continue disabled on a
    // valid downloaded .msi. A download appearing while the field is unchanged is
    // still picked up, because the view re-renders on the poll.
    var msiFound: Bool {
        let path = (field as NSString).expandingTildeInPath
        var directory: ObjCBool = false
        return path.lowercased().hasSuffix(".msi")
            && FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
    }
    // Bumped by the poll on the MSI page so the view re-evaluates the computed
    // msiFound when a download lands at the already-shown default path.
    @Published var msiTick = 0
    @Published var waitFound = false
    @Published var chromeRunning = false
    @Published var updating = false
    // Set by the scripts while uninstalling: the pages say so instead of "update" or "setup".
    @Published var uninstalling = false

    let root: URL?
    let updateSource: URL?
    private(set) var group: pid_t = 0
    private var running = false
    private var input: Int32 = -1
    private var output: FileHandle?
    private var partial = Data()
    private var nextLine = 0
    private var failedStage: String?
    private var finishedText: String?

    init(root: URL?, updateSource: URL? = nil) {
        self.root = root
        self.updateSource = updateSource
        // Opened to update an existing install: show the update, not the install steps, even
        // when it skips the Update/Reinstall question (no complete installation).
        updating = updateSource != nil
    }

    var finished: Bool { if case .finished = page { return true } else { return false } }
    var failed: Bool { if case .failed = page { return true } else { return false } }
    var busy: Bool {
        guard running else { return false }
        if case .message = page { return false }
        if case .existing = page { return false }
        if case .missingInstallation = page { return false }
        if case .url = page { return false }
        if case .msi = page { return false }
        return true
    }

    func start() {
        guard let root, FileManager.default.fileExists(atPath: root.appendingPathComponent("scripts/install-guided.sh").path) else {
            append("Couldn't find the SolidWorks Maker folder. Run scripts/install-guided.sh from Terminal.")
            page = .failed(stage: "finding the installation folder")
            showTerminal = true
            return
        }
        page = .working
        stage = "Starting"
        status = ""
        failedStage = nil
        finishedText = nil
        var inFDs: [Int32] = [0, 0]
        var outFDs: [Int32] = [0, 0]
        guard pipe(&inFDs) == 0, pipe(&outFDs) == 0 else { return }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, inFDs[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outFDs[1], 1)
        posix_spawn_file_actions_adddup2(&actions, outFDs[1], 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        // Its own process group, so quitting can stop the script and everything it started.
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF
                                                     | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var environment = ProcessInfo.processInfo.environment
        environment["SW_INSTALLER_UI"] = "app"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        let script = (updateSource ?? root).appendingPathComponent(updateSource == nil ? "scripts/install-guided.sh" : "scripts/manage-existing.sh").path
        var arguments = ["/bin/zsh", script]
        if let updateSource { arguments += [updateSource.path, root.path] }
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        var child: pid_t = 0
        let result = posix_spawn(&child, "/bin/zsh", &actions, &attributes, argv, envp)
        argv.forEach { free($0) }
        envp.forEach { free($0) }
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attributes)
        close(inFDs[0])
        close(outFDs[1])
        guard result == 0 else {
            close(inFDs[1])
            close(outFDs[0])
            append("Couldn't start setup: \(String(cString: strerror(result)))")
            page = .failed(stage: "starting the installer")
            return
        }
        group = child
        running = true
        input = inFDs[1]
        let handle = FileHandle(fileDescriptor: outFDs[0], closeOnDealloc: true)
        handle.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async { self?.receive(data) }
        }
        output = handle
        DispatchQueue.global().async { [weak self] in
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0 && errno == EINTR {}
            let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            // Let the last output arrive before showing the result.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.exited(code) }
        }
    }

    private func receive(_ data: Data) {
        if data.isEmpty {
            if !partial.isEmpty { handle(String(decoding: partial, as: UTF8.self)) }
            partial.removeAll()
            return
        }
        partial.append(data)
        while let newline = partial.firstIndex(of: 0x0A) {
            let line = partial[partial.startIndex..<newline]
            partial.removeSubrange(partial.startIndex...newline)
            handle(String(decoding: line, as: UTF8.self))
        }
    }

    private func handle(_ raw: String) {
        // Progress meters redraw with carriage returns; keep what was drawn last.
        let line = raw.split(separator: "\r", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        guard line.hasPrefix("@@sw\t") else {
            append(line)
            return
        }
        let fields = line.dropFirst(5).split(separator: "\t", omittingEmptySubsequences: false).map { unescape(String($0)) }
        func at(_ index: Int) -> String { index < fields.count ? fields[index] : "" }
        switch at(0) {
        case "existing":
            updating = true
            page = .existing
        case "mode":
            uninstalling = at(1) == "uninstall"
        case "missing-installation":
            page = .missingInstallation(image: at(1))
        case "stage":
            if let next = Step(key: at(1)) { step = next }
            stage = at(2)
            status = ""
            // A waiting page ends when the script moves on (it sends a new page if it waits again).
            if case .waiting = page { page = .working }
        case "notify":
            status = at(1)
        case "wait":
            page = .waiting(title: at(1), text: at(2))
            status = at(3)
            if at(4) == "browser" { showBrowser() }
        case "message":
            let target = at(5)
            page = .message(title: at(2), text: at(3), button: at(1), waitFor: at(4),
                            uninstall: target.isEmpty ? nil : target == "@@ask" ? "" : target)
            checkWait()
        case "url":
            field = at(1)
            page = .url(text: at(2))
        case "msi":
            field = at(1)
            page = .msi(text: at(2), browser: at(3) == "browser")
        case "failed":
            failedStage = at(1)
        case "finished":
            finishedText = at(1)
        default:
            append(line)
        }
    }

    private func unescape(_ text: String) -> String {
        var result = ""
        var escaped = false
        for character in text {
            if escaped {
                switch character {
                case "n": result.append("\n")
                case "t": result.append("\t")
                default: result.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        return result
    }

    private func append(_ text: String) {
        log.append(LogLine(id: nextLine, text: text))
        nextLine += 1
        if log.count > 4000 { log.removeFirst(log.count - 3000) }
    }

    private func exited(_ code: Int32) {
        running = false
        if input >= 0 { close(input); input = -1 }
        if code == 0 {
            step = .finish
            page = .finished(text: finishedText ?? "Setup is done.")
        } else if code != 130 && code != 143 {
            page = .failed(stage: failedStage ?? stage)
            showTerminal = true
        }
    }

    func reply(_ answer: String) {
        // Reinstall from the update screen or from "installation not found" is a full install.
        if answer == "reinstall" || answer == "@@reinstall" {
            updating = false
            // The update's own stages don't count toward the install steps.
            step = .launcher
        }
        page = .working
        guard input >= 0 else { return }
        let bytes = Array((answer + "\n").utf8)
        _ = bytes.withUnsafeBufferPointer { write(input, $0.baseAddress, $0.count) }
    }

    // A message can name a file (the SOLIDWORKS shortcut) that must exist before continuing.
    func checkWait() {
        guard case let .message(_, _, _, waitFor, _) = page else { return }
        waitFound = waitFor.isEmpty || FileManager.default.fileExists(atPath: waitFor)
    }

    // The dashboard browser is a separate app (Chrome for Testing); bring it to the front.
    var browser: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.chrome.for.testing").first
    }

    func showBrowser() {
        browser?.activate()
    }

    func checkBrowser() {
        let running = browser != nil
        if running != chromeRunning { chromeRunning = running }
    }

    // Steps that need Chrome offer Relaunch Chrome when it has been closed.
    var needsChrome: Bool {
        switch page {
        case let .msi(_, browser): return browser
        case .waiting: return step == .start
        default: return false
        }
    }

    // Answers that don't move to another page (the script keeps waiting).
    func send(_ answer: String) {
        guard input >= 0 else { return }
        let bytes = Array((answer + "\n").utf8)
        _ = bytes.withUnsafeBufferPointer { write(input, $0.baseAddress, $0.count) }
    }

    func browseMSI() {
        let panel = NSOpenPanel()
        panel.message = "Choose the 3DEXPERIENCE Launcher file (.msi)"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let msi = UTType(filenameExtension: "msi") { panel.allowedContentTypes = [msi] }
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            field = url.path
        }
    }

    func chooseWineImage() {
        let panel = NSOpenPanel()
        panel.message = "Choose the disk image that contains your SOLIDWORKS installation."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "sparsebundle") {
            panel.allowedContentTypes = [type]
        }
        if panel.runModal() == .OK, let url = panel.url {
            reply(url.path)
        }
    }

    // Uninstall an installation found elsewhere; with no folder known, ask for it.
    func uninstall(_ folder: String) {
        var target = folder
        if target.isEmpty {
            let panel = NSOpenPanel()
            panel.message = "Choose the SolidWorks Maker folder to uninstall (the one with install.sh and a scripts folder)."
            panel.prompt = "Choose"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            guard panel.runModal() == .OK, let url = panel.url else { return }
            target = url.path
        }
        reply("@@uninstall " + target)
    }

    func retry() {
        log.removeAll()
        start()
    }

    // Stops the script and everything it started (the dashboard browser too). After a
    // successful setup nothing is stopped, so SOLIDWORKS keeps running.
    func stop(then done: @escaping () -> Void) {
        let target = group
        guard target != 0, !finished else { done(); return }
        if input >= 0 { close(input); input = -1 }
        kill(-target, SIGTERM)
        DispatchQueue.global().async {
            for _ in 0..<40 where kill(-target, 0) == 0 { usleep(100_000) }
            kill(-target, SIGKILL)
            DispatchQueue.main.async(execute: done)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let installer: Installer
    private var closingWindow = false

    override init() {
        let arguments = CommandLine.arguments
        var root: URL?
        var updateSource: URL?
        if let index = arguments.firstIndex(of: "--update-source"), index + 1 < arguments.count {
            updateSource = URL(fileURLWithPath: arguments[index + 1])
        }
        if let index = arguments.firstIndex(of: "--root"), index + 1 < arguments.count {
            root = URL(fileURLWithPath: arguments[index + 1])
        } else {
            // Built into <project>/tools/, so the project is two levels up.
            root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        }
        installer = Installer(root: root, updateSource: updateSource)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            self?.closingWindow = true
        }
        NSApp.activate(ignoringOtherApps: true)
        installer.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if installer.busy && !closingWindow {
            let alert = NSAlert()
            alert.messageText = "Stop setup?"
            alert.informativeText = "Setup stops now. You can run it again later."
            alert.addButton(withTitle: "Stop Setup")
            alert.addButton(withTitle: "Keep Running")
            if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        installer.stop { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main
struct InstallerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("SolidWorks Maker Installer", id: "installer") {
            ContentView(installer: delegate.installer)
                .frame(minWidth: 780, idealWidth: 820, minHeight: 500, idealHeight: 560)
        }
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

struct ContentView: View {
    @ObservedObject var installer: Installer

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(installer: installer)
                .frame(width: 230)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            VStack(spacing: 0) {
                PageView(installer: installer)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                TerminalPane(installer: installer)
                Divider()
                BottomBar(installer: installer)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
        }
    }
}

struct Sidebar: View {
    @ObservedObject var installer: Installer

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SolidWorks Maker")
                .font(.headline)
                .padding(.bottom, 10)
            if installer.uninstalling {
                Label("Uninstall SolidWorks Maker", systemImage: "trash")
                    .fontWeight(.semibold)
                Text("Everything removed goes to the Trash.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if installer.updating {
                Label("Update SolidWorks Maker", systemImage: "arrow.triangle.2.circlepath")
                    .fontWeight(.semibold)
                Text("Keep your installation, settings and CAD files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else { ForEach(Step.allCases) { step in
                HStack(alignment: .top, spacing: 10) {
                    icon(for: step).frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .fontWeight(step == installer.step && !installer.finished ? .semibold : .regular)
                            .foregroundStyle(step.rawValue > installer.step.rawValue ? .secondary : .primary)
                        Text(step.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } }
        }
        .padding(22)
    }

    @ViewBuilder private func icon(for step: Step) -> some View {
        if installer.finished || step.rawValue < installer.step.rawValue {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if step.rawValue > installer.step.rawValue {
            Image(systemName: "circle").foregroundStyle(.tertiary)
        } else if installer.failed {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        } else if installer.busy && step != .start {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: "arrow.right.circle.fill").foregroundStyle(Color.accentColor)
        }
    }
}

struct PageView: View {
    @ObservedObject var installer: Installer
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch installer.page {
            case .existing:
                heading("SolidWorks setup files found")
                paragraph("Update the installer, Wine and the SolidWorks app in Applications. Your SolidWorks installation, settings and CAD files stay in place.")
                paragraph("Quit SolidWorks before continuing. This can take several minutes.")
                    .foregroundStyle(.secondary)
            case let .missingInstallation(image):
                heading("SolidWorks installation not found")
                paragraph("The configured disk image was missing or did not contain a complete SOLIDWORKS installation.")
                paragraph(image).foregroundStyle(.secondary)
                paragraph("Choose your existing Wine disk image, or reinstall SolidWorks.")
            case .working:
                if installer.uninstalling {
                    heading("Uninstall SolidWorks Maker")
                    paragraph("Moving SolidWorks Maker to the Trash. You can restore it from there until you empty the Trash.")
                        .foregroundStyle(.secondary)
                } else {
                    heading(installer.updating ? "Update SolidWorks Maker" : installer.step.title)
                    paragraph(installer.updating ? "Updating SolidWorks Maker. Your SOLIDWORKS installation and CAD files are kept." : installer.step.explanation)
                        .foregroundStyle(.secondary)
                }
                Text(sentence(installer.stage) + "…")
                    .font(.headline)
                    .padding(.top, 6)
                ProgressView().progressViewStyle(.linear)
                if !installer.status.isEmpty {
                    Text(installer.status).foregroundStyle(.secondary)
                }
                if !installer.showTerminal, let last = installer.log.last(where: { !$0.text.isEmpty }) {
                    Text(last.text)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            case let .message(title, text, _, waitFor, _):
                heading(title.isEmpty ? installer.step.title : title)
                paragraph(text)
                if !waitFor.isEmpty {
                    if installer.waitFound {
                        Label("SolidWorks is installed.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for SolidWorks to install…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            case let .waiting(title, text):
                heading(title.isEmpty ? installer.step.title : title)
                paragraph(text)
                HStack(alignment: .top, spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(chromeClosed ? "Chrome is closed. Click Relaunch Chrome." : installer.status.isEmpty ? "Waiting…" : installer.status)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            case let .url(text):
                heading("Open Chrome")
                paragraph(text)
                paragraph("This is a separate Chrome window set up to show the Windows downloads. It doesn't change your usual browser.")
                    .foregroundStyle(.secondary)
                DisclosureGroup("Advanced") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SolidWorks Maker dashboard address")
                            .foregroundStyle(.secondary)
                        TextField("https://", text: $installer.field)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.top, 6)
                }
                .padding(.top, 4)
            case let .msi(text, _):
                if installer.msiTick >= 0 { EmptyView() }
                heading("Download the Launcher")
                paragraph(text)
                HStack {
                    TextField("Launcher file (.msi)", text: $installer.field)
                        .textFieldStyle(.roundedBorder)
                    Button("Browse…") { installer.browseMSI() }
                }
                if installer.msiFound {
                    Label("Found \((installer.field as NSString).lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(chromeClosed ? "Chrome is closed. Click Relaunch Chrome." : "Waiting for the download…")
                            .foregroundStyle(.secondary)
                    }
                }
            case let .failed(stage):
                Label(installer.uninstalling ? "Uninstall stopped" : "Setup stopped", systemImage: "exclamationmark.triangle.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.red)
                paragraph("\(installer.uninstalling ? "Uninstall" : "Setup") stopped while \(stage). Details are in the terminal below.\n\nFix the problem, then click Try Again.")
            case let .finished(text):
                Label(installer.uninstalling ? "Uninstalled" : installer.updating ? "Update complete" : "Setup is done", systemImage: "checkmark.seal.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.green)
                paragraph(text)
            }
        }
        .onReceive(poll) { _ in
            installer.checkBrowser()
            if case .msi = installer.page { installer.msiTick += 1 }
            if case .message = installer.page { installer.checkWait() }
        }
    }

    private var chromeClosed: Bool { installer.needsChrome && !installer.chromeRunning }

    private func heading(_ text: String) -> some View {
        Text(text).font(.title2.bold())
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private func sentence(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}

struct TerminalPane: View {
    @ObservedObject var installer: Installer

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { installer.showTerminal.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(installer.showTerminal ? 90 : 0))
                        .font(.caption.weight(.semibold))
                    Image(systemName: "terminal")
                    Text("Terminal")
                    Spacer()
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 20)
                .padding(.vertical, 7)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            if installer.showTerminal {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(installer.log) { line in
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color(white: 0.88))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                        .padding(10)
                        .textSelection(.enabled)
                    }
                    .background(Color(white: 0.11))
                    .onAppear { if let last = installer.log.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                    .onReceive(installer.$log) { log in
                        if let last = log.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .frame(height: 200)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

struct BottomBar: View {
    @ObservedObject var installer: Installer

    var body: some View {
        HStack {
            Button(installer.finished ? "Close" : "Quit") { NSApp.terminate(nil) }
            Spacer()
            switch installer.page {
            case .existing:
                Button("Uninstall…") { installer.reply("uninstall") }
                Button("Reinstall…") { installer.reply("reinstall") }
                primary("Update") { installer.reply("update-wine") }
            case .missingInstallation:
                Button("Reinstall…") { installer.reply("@@reinstall") }
                primary("Choose Existing Image…") { installer.chooseWineImage() }
            case .working:
                EmptyView()
            case .waiting:
                chromeButton
            case let .message(_, _, button, waitFor, uninstall):
                if !waitFor.isEmpty && installer.chromeRunning {
                    Button("Show Chrome") { installer.showBrowser() }
                }
                if let uninstall {
                    Button("Uninstall…") { installer.uninstall(uninstall) }
                }
                primary(button) { installer.reply("ok") }
                    .disabled(!installer.waitFound)
            case .url:
                primary("Open Chrome") { installer.reply(installer.field.trimmingCharacters(in: .whitespaces)) }
                    .disabled(!installer.field.trimmingCharacters(in: .whitespaces).hasPrefix("https://"))
            case .msi:
                chromeButton
                primary("Continue") { installer.reply((installer.field as NSString).expandingTildeInPath) }
                    .disabled(!installer.msiFound)
            case .failed:
                primary("Try Again") { installer.retry() }
            case .finished:
                EmptyView()
            }
        }
        .controlSize(.large)
    }

    // Show Chrome while it runs; Relaunch Chrome if it was closed at a step that needs it.
    @ViewBuilder private var chromeButton: some View {
        if installer.chromeRunning {
            Button("Show Chrome") { installer.showBrowser() }
        } else if installer.needsChrome {
            Button("Relaunch Chrome") {
                installer.send("@@relaunch")
                // Bring it forward once it has started.
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { installer.showBrowser() }
            }
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
    }
}
