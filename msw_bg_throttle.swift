import AppKit
import CoreGraphics
import Foundation

final class MSWThrottleController {
    enum Mode: String {
        case foreground
        case background
    }

    private let taskPolicyPath = "/usr/sbin/taskpolicy"
    private let targetBundleID = "com.nexon.mod.inhouse"
    private let targetExeSuffix = "/MapleStory Worlds.app/Contents/MacOS/MapleStory Worlds"
    private let backgroundDebounceSeconds: TimeInterval = 1.0
    private let minimizePollSeconds: TimeInterval = 3.0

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
        log("msw-bg-throttle started (pid=\(ProcessInfo.processInfo.processIdentifier))")
        evaluateAll(reason: "startup", immediateBackground: true, allowWindowCheckWhenActive: true)
    }

    private func log(_ message: String) {
        let ts = dateFormatter.string(from: Date())
        print("[\(ts)] \(message)")
    }

    private func isMapleStoryWorlds(_ app: NSRunningApplication) -> Bool {
        if app.bundleIdentifier == targetBundleID {
            return true
        }
        if let path = app.executableURL?.path, path.hasSuffix(targetExeSuffix) {
            return true
        }
        return false
    }

    private func runningMSWApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && isMapleStoryWorlds($0) }
    }

    private func hasVisibleMainWindow(pid: pid_t) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for win in windows {
            guard let ownerPID = win[kCGWindowOwnerPID as String] as? Int32, ownerPID == pid else {
                continue
            }
            let layer = (win[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else {
                continue
            }
            if let boundsDict = win[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict),
               rect.width >= 100,
               rect.height >= 100 {
                return true
            }
        }
        return false
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let foregroundTriggers: [(NSNotification.Name, String)] = [
            (NSWorkspace.didActivateApplicationNotification, "activated"),
            (NSWorkspace.didUnhideApplicationNotification, "unhidden"),
            (NSWorkspace.activeSpaceDidChangeNotification, "space-changed")
        ]

        for (name, label) in foregroundTriggers {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.evaluateAll(reason: label, immediateBackground: false, allowWindowCheckWhenActive: false)
            }
            observers.append(obs)
        }

        let backgroundTriggers: [(NSNotification.Name, String)] = [
            (NSWorkspace.didDeactivateApplicationNotification, "deactivated"),
            (NSWorkspace.didHideApplicationNotification, "hidden"),
            (NSWorkspace.didLaunchApplicationNotification, "launched"),
            (NSWorkspace.didTerminateApplicationNotification, "terminated")
        ]

        for (name, label) in backgroundTriggers {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self = self else { return }
                if name == NSWorkspace.didLaunchApplicationNotification || name == NSWorkspace.didTerminateApplicationNotification {
                    if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                       !self.isMapleStoryWorlds(app) {
                        return
                    }
                }
                self.evaluateAll(reason: label, immediateBackground: false, allowWindowCheckWhenActive: false)
            }
            observers.append(obs)
        }
    }

    private func evaluateAll(reason: String, immediateBackground: Bool, allowWindowCheckWhenActive: Bool) {
        let apps = runningMSWApps()
        let activePIDs = Set(apps.map { $0.processIdentifier })

        // Prune exited PIDs
        for pid in Array(appliedMode.keys) where !activePIDs.contains(pid) {
            appliedMode.removeValue(forKey: pid)
        }
        for pid in Array(pendingBackgroundWork.keys) where !activePIDs.contains(pid) {
            pendingBackgroundWork[pid]?.cancel()
            pendingBackgroundWork.removeValue(forKey: pid)
        }

        var anyMSWActiveAndVisible = false

        for app in apps {
            let pid = app.processIdentifier
            let isFront = app.isActive && !app.isHidden

            if isFront {
                anyMSWActiveAndVisible = true
                if allowWindowCheckWhenActive && !hasVisibleMainWindow(pid: pid) {
                    if immediateBackground {
                        cancelPendingBackground(pid: pid)
                        applyPolicy(pid: pid, mode: .background, reason: "\(reason)/minimized")
                    } else {
                        scheduleBackground(pid: pid, reason: "\(reason)/minimized")
                    }
                } else {
                    cancelPendingBackground(pid: pid)
                    applyPolicy(pid: pid, mode: .foreground, reason: reason)
                }
            } else {
                if immediateBackground {
                    cancelPendingBackground(pid: pid)
                    applyPolicy(pid: pid, mode: .background, reason: reason)
                } else {
                    scheduleBackground(pid: pid, reason: reason)
                }
            }
        }

        if anyMSWActiveAndVisible {
            startMinimizeTimerIfNeeded(resetIfRunning: !allowWindowCheckWhenActive)
        } else {
            stopMinimizeTimer()
        }
    }

    private func startMinimizeTimerIfNeeded(resetIfRunning: Bool) {
        if activeMinimizeTimer != nil && !resetIfRunning {
            return
        }
        stopMinimizeTimer()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + minimizePollSeconds, repeating: minimizePollSeconds, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.evaluateAll(reason: "minimize-check", immediateBackground: false, allowWindowCheckWhenActive: true)
        }
        timer.resume()
        activeMinimizeTimer = timer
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
            guard let app = self.runningMSWApps().first(where: { $0.processIdentifier == pid }) else {
                return
            }
            let stillForeground = app.isActive && !app.isHidden && self.hasVisibleMainWindow(pid: pid)
            if !stillForeground {
                self.applyPolicy(pid: pid, mode: .background, reason: reason)
            }
        }
        pendingBackgroundWork[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + backgroundDebounceSeconds, execute: work)
    }

    @discardableResult
    private func applyPolicy(pid: pid_t, mode: Mode, reason: String) -> Bool {
        if appliedMode[pid] == mode {
            return true
        }

        let flag = (mode == .background) ? "-b" : "-B"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: taskPolicyPath)
        process.arguments = [flag, "-p", "\(pid)"]

        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            log("ERROR running taskpolicy \(flag) -p \(pid) (\(reason)): \(error.localizedDescription)")
            return false
        }

        if process.terminationStatus == 0 {
            appliedMode[pid] = mode
            log("PID \(pid) -> \(mode.rawValue) (\(flag)) [\(reason)]")
            return true
        } else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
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

        let runningPIDs = Set(runningMSWApps().map { $0.processIdentifier })
        let trackedBGPIDs = appliedMode.compactMap { (pid, mode) -> pid_t? in
            mode == .background ? pid : nil
        }
        let pidsToRestore = Set(trackedBGPIDs).union(runningPIDs)

        for pid in pidsToRestore {
            if runningPIDs.contains(pid) {
                appliedMode[pid] = .background
                _ = applyPolicy(pid: pid, mode: .foreground, reason: "shutdown-sig\(signalNumber)")
            }
        }

        log("Restored normal priority and exiting (signal=\(signalNumber))")
        exit(0)
    }
}

setbuf(stdout, nil)
setbuf(stderr, nil)

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let controller = MSWThrottleController()
controller.start()
app.run()
