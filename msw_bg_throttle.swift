import AppKit
import CoreGraphics
import Foundation

final class MSWThrottleController {
    enum Mode: String {
        case foreground
        case background
    }

    private let taskPolicyURL = URL(fileURLWithPath: "/usr/sbin/taskpolicy")
    private let targetBundleID = "com.nexon.mod.inhouse"
    private let targetExeSuffix = "/MapleStory Worlds.app/Contents/MacOS/MapleStory Worlds"
    private let backgroundDebounceSeconds: TimeInterval = 1.0
    private let minimizePollSeconds: TimeInterval = 3.0

    private let logPath = NSHomeDirectory() + "/Library/Logs/msw-bg-throttle.log"
    private let logLimit = 1_048_576

    private var apps: [pid_t: NSRunningApplication] = [:]
    private var appliedMode: [pid_t: Mode] = [:]
    private var pendingBackgroundWork: [pid_t: DispatchWorkItem] = [:]
    private var activeMinimizeTimer: DispatchSourceTimer?
    private var signalSources: [DispatchSourceSignal] = []
    private var observers: [NSObjectProtocol] = []

    private lazy var dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func start() {
        setupSignalHandlers()
        setupWorkspaceObservers()
        reconcileRunningApps(reason: "startup")
        log("msw-bg-throttle ready (pid=\(ProcessInfo.processInfo.processIdentifier))")
    }

    private func log(_ message: String) {
        let ts = dateFormatter.string(from: Date())
        let line = "[\(ts)] \(message)\n"
        let data = Data(line.utf8)
        guard data.count <= logLimit else { return }

        do {
            var file = try openLog()
            if try file.seekToEnd() + UInt64(data.count) > UInt64(logLimit) {
                try file.close()
                guard rename(logPath, logPath + ".1") == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                file = try openLog()
            }
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            NSLog("msw-bg-throttle log write failed: %@", error.localizedDescription)
        }
    }

    private func openLog() throws -> FileHandle {
        let fd = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func isMapleStoryWorlds(_ app: NSRunningApplication) -> Bool {
        if app.bundleIdentifier == targetBundleID {
            return true
        }
        guard let url = app.executableURL, url.lastPathComponent == "MapleStory Worlds" else {
            return false
        }
        return url.path.hasSuffix(targetExeSuffix)
    }

    private func isActive(_ app: NSRunningApplication) -> Bool {
        app.isActive && !app.isHidden && !app.isTerminated
    }

    private func hasVisibleMainWindow(pid: pid_t) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) else {
            // Keep normal priority if WindowServer is unavailable.
            return true
        }
        for case let window as NSDictionary in windows as NSArray {
            guard window[kCGWindowOwnerPID] as? pid_t == pid,
                  window[kCGWindowLayer] as? Int == 0,
                  let bounds = window[kCGWindowBounds] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else {
                continue
            }
            if rect.width >= 100, rect.height >= 100 {
                return true
            }
        }
        return false
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let appEvents: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]

        for name in appEvents {
            let observer = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    return
                }
                self?.handleAppEvent(name, app: app)
            }
            observers.append(observer)
        }

        observers.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            self?.checkActiveWindow(reason: "space-changed")
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            self?.reconcileRunningApps(reason: "wake", force: true)
        })
    }

    private func handleAppEvent(_ name: NSNotification.Name, app: NSRunningApplication) {
        let pid = app.processIdentifier
        if name == NSWorkspace.didLaunchApplicationNotification {
            guard !app.isTerminated, isMapleStoryWorlds(app) else { return }
            apps[pid] = app
        }
        guard apps[pid] != nil else { return }

        switch name {
        case NSWorkspace.didTerminateApplicationNotification:
            forgetApp(pid: pid)
            refreshMinimizeTimer()
        case NSWorkspace.didHideApplicationNotification, NSWorkspace.didDeactivateApplicationNotification:
            let reason = name == NSWorkspace.didHideApplicationNotification ? "hidden" : "deactivated"
            scheduleBackground(pid: pid, reason: reason)
            refreshMinimizeTimer(excluding: pid)
        case NSWorkspace.didActivateApplicationNotification:
            // The activation notification can arrive before WindowServer updates its list.
            restoreForeground(pid: pid, reason: "activated")
            startMinimizeTimer()
        default:
            let reason = name == NSWorkspace.didLaunchApplicationNotification ? "launched" : "unhidden"
            evaluate(app, reason: reason)
            refreshMinimizeTimer()
        }
    }

    private func reconcileRunningApps(reason: String, force: Bool = false) {
        // Only startup and wake need a full workspace snapshot.
        let oldPIDs = Array(apps.keys)
        apps = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && isMapleStoryWorlds(app) {
            apps[app.processIdentifier] = app
        }
        for pid in oldPIDs where apps[pid] == nil {
            forgetApp(pid: pid)
        }
        for app in apps.values {
            evaluate(app, reason: reason, immediate: true, force: force)
        }
        refreshMinimizeTimer()
    }

    private func forgetApp(pid: pid_t) {
        apps.removeValue(forKey: pid)
        appliedMode.removeValue(forKey: pid)
        cancelPendingBackground(pid: pid)
    }

    private func evaluate(_ app: NSRunningApplication, reason: String, immediate: Bool = false, force: Bool = false) {
        let pid = app.processIdentifier
        if isActive(app), hasVisibleMainWindow(pid: pid) {
            restoreForeground(pid: pid, reason: reason, force: force)
        } else if immediate {
            cancelPendingBackground(pid: pid)
            applyPolicy(pid: pid, mode: .background, reason: reason, force: force)
        } else {
            scheduleBackground(pid: pid, reason: reason)
        }
    }

    private func restoreForeground(pid: pid_t, reason: String, force: Bool = false) {
        cancelPendingBackground(pid: pid)
        applyPolicy(pid: pid, mode: .foreground, reason: reason, force: force)
    }

    private func checkActiveWindow(reason: String) {
        // macOS has at most one active target app. Skip Quartz when the game is in the background.
        guard let app = apps.values.first(where: isActive) else {
            if activeMinimizeTimer != nil {
                for app in apps.values where !app.isTerminated {
                    scheduleBackground(pid: app.processIdentifier, reason: reason)
                }
            }
            stopMinimizeTimer()
            return
        }
        evaluate(app, reason: reason)
        startMinimizeTimer()
    }

    private func refreshMinimizeTimer(excluding pid: pid_t? = nil) {
        if apps.values.contains(where: { $0.processIdentifier != pid && isActive($0) }) {
            startMinimizeTimer()
        } else {
            stopMinimizeTimer()
        }
    }

    private func startMinimizeTimer() {
        guard activeMinimizeTimer == nil else { return }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + minimizePollSeconds, repeating: minimizePollSeconds, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.checkActiveWindow(reason: "minimize-check")
        }
        activeMinimizeTimer = timer
        timer.resume()
    }

    private func stopMinimizeTimer() {
        activeMinimizeTimer?.cancel()
        activeMinimizeTimer = nil
    }

    private func cancelPendingBackground(pid: pid_t) {
        if let work = pendingBackgroundWork.removeValue(forKey: pid) {
            work.cancel()
        }
    }

    private func scheduleBackground(pid: pid_t, reason: String) {
        if appliedMode[pid] == .background {
            cancelPendingBackground(pid: pid)
            return
        }
        if pendingBackgroundWork[pid] != nil {
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingBackgroundWork.removeValue(forKey: pid)
            guard let app = self.apps[pid], !app.isTerminated else {
                return
            }
            let stillForeground = self.isActive(app) && self.hasVisibleMainWindow(pid: pid)
            if !stillForeground {
                self.applyPolicy(pid: pid, mode: .background, reason: reason)
            }
        }
        pendingBackgroundWork[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + backgroundDebounceSeconds, execute: work)
    }

    @discardableResult
    private func applyPolicy(pid: pid_t, mode: Mode, reason: String, force: Bool = false) -> Bool {
        if !force && appliedMode[pid] == mode {
            return true
        }

        let flag = (mode == .background) ? "-b" : "-B"
        let process = Process()
        process.executableURL = taskPolicyURL
        process.arguments = [flag, "-p", "\(pid)"]

        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            log("ERROR running taskpolicy \(flag) -p \(pid) (\(reason)): \(error.localizedDescription)")
            return false
        }

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            appliedMode[pid] = mode
            log("PID \(pid) -> \(mode.rawValue) (\(flag)) [\(reason)]")
            return true
        } else {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            log("ERROR taskpolicy \(flag) -p \(pid) exited \(process.terminationStatus) [\(reason)]: \(errText)")
            return false
        }
    }

    private func setupSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.shutdownGracefully(signalNumber: sig)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func shutdownGracefully(signalNumber: Int32) {
        stopMinimizeTimer()
        for (_, work) in pendingBackgroundWork {
            work.cancel()
        }
        pendingBackgroundWork.removeAll()

        var restored = true
        for (pid, app) in apps where !app.isTerminated && appliedMode[pid] == .background {
            if !applyPolicy(pid: pid, mode: .foreground, reason: "shutdown-sig\(signalNumber)") {
                restored = false
            }
        }

        log("Exiting (signal=\(signalNumber), background policy restored=\(restored))")
        exit(restored ? 0 : 1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let controller = MSWThrottleController()
controller.start()
app.run()
