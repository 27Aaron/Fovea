import AppKit
import CoreGraphics
import QuartzCore
import FoveaCore

@MainActor
final class ScreenAlignmentController {
    static let shared = ScreenAlignmentController()

    private struct EdgeKey: Hashable {
        let displayID: CGDirectDisplayID
        let edge: AlignmentEdge
    }

    private struct ActiveDragSession {
        let draggingDisplayID: CGDirectDisplayID
        let seam: DisplaySeam
        let originSnapshot: [AlignedDisplaySnapshot]
        let startMouseCG: CGPoint
        let partnerDisplayID: CGDirectDisplayID
        let anchorPartnerLocalCoord: Double
    }

    private struct CursorCompensationAnchor {
        let displayID: CGDirectDisplayID
        let oldOriginX: Int32
        let oldOriginY: Int32
        let cursorCG: CGPoint
    }

    private static let seamProximityThresholdPt: Double = 140.0
    private static let inactivityTimeout: TimeInterval = 600.0
    private static let maxUndoDepth = 40

    private(set) var isActive = false
    private var lastActivityUptime: TimeInterval = 0

    private var initialSnapshot: [AlignedDisplaySnapshot] = []
    private var committedSnapshot: [AlignedDisplaySnapshot] = []
    private var workingSnapshot: [AlignedDisplaySnapshot] = []
    private var undoStack: [[AlignedDisplaySnapshot]] = []
    private var redoStack: [[AlignedDisplaySnapshot]] = []
    private var isOverlaysTemporarilyHidden = false
    private var seams: [DisplaySeam] = []
    private var activeSeamID: String?
    private var focusedDisplayID: CGDirectDisplayID?
    private var lastLaserGlobalAxis: Double?
    private var lastPolledMouseAppKit: NSPoint?
    private var crossingTrailSeamID: String?
    private var crossingTrailGlobalAxis: Double?
    private var crossingTrailTimestamp: TimeInterval = 0
    private var crossingTrailTimer: Timer?

    private var stateOverlays: [CGDirectDisplayID: (panel: AlignmentOverlayPanel, view: AlignmentDisplayStateView)] = [:]
    private var edgeOverlays: [EdgeKey: (panel: AlignmentOverlayPanel, view: AlignmentEdgeOverlayView)] = [:]
    private var laserOverlays: [CGDirectDisplayID: (panel: AlignmentOverlayPanel, view: AlignmentLaserGuideView)] = [:]
    private var controlPill: AlignmentControlPillPanel?

    private var dragSession: ActiveDragSession?
    private var localKeyMonitor: Any?
    private var focusPollTimer: Timer?
    private var readoutClearTimer: Timer?
    private var nudgeDebounceTimer: Timer?
    private var nudgeOriginSnapshot: [AlignedDisplaySnapshot]?
    private var pendingNudgeReadout: String?
    private var pendingNudgeTargetDisplayID: CGDirectDisplayID?
    private var sessionToken = UUID()
    private var reconcileTask: Task<Void, Never>?
    private var topologyObserverTokens: [NSObjectProtocol] = []
    private var workspaceSleepToken: NSObjectProtocol?
    private var isApplyingOwnCommit = false

    private init() {}

    func start() {
        if isActive {
            NSApp.activate(ignoringOtherApps: true)
            controlPill?.makeKeyAndOrderFront(nil)
            return
        }

        let displays = DisplayAlignmentEngine.captureActiveDisplays()
        guard displays.count >= 2 else {
            let targetID = displays.first?.displayID ?? CGMainDisplayID()
            DisplayNotifications.postOSD(
                OSDEvent(
                    kind: .brightness,
                    displayID: targetID,
                    displayName: FoveaL10n.tr("align.need_two_displays", default: "至少需要 2 台显示器"),
                    value: 0,
                    subtitle: ""
                )
            )
            return
        }

        isActive = true
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        sessionToken = UUID()
        initialSnapshot = displays
        committedSnapshot = displays
        workingSnapshot = displays
        undoStack = []
        redoStack = []
        isOverlaysTemporarilyHidden = false
        seams = DisplayAlignmentMath.detectSeams(in: displays)
        activeSeamID = seams.first?.id
        lastLaserGlobalAxis = seams.first.map { ($0.passableRange.lowerBound + $0.passableRange.upperBound) * 0.5 }
        focusedDisplayID = displayContaining(appKitPoint: NSEvent.mouseLocation, in: displays)?.displayID
            ?? displays.first(where: \.isMain)?.displayID
            ?? displays.first?.displayID

        rebuildAllOverlays()
        syncDisplayFocusStates(animated: false)
        showLaserForActiveSeam(preferredAxis: lastLaserGlobalAxis, readoutText: nil, snapBadge: nil)
        lastPolledMouseAppKit = NSEvent.mouseLocation
        installKeyboardMonitor()
        installTopologyObservers()
        startFocusPollTimer()

        NSApp.activate(ignoringOtherApps: true)
        controlPill?.makeKeyAndOrderFront(nil)
    }

    func finish() {
        guard isActive else { return }
        if nudgeDebounceTimer != nil {
            cancelPendingNudgeDebounce()
        }
        let finalSnapshot = workingSnapshot
        let shouldPersist = hasModifications
        _ = DisplayAlignmentEngine.saveProfile(for: finalSnapshot)
        tearDownOverlaysAndState()

        if shouldPersist {
            Task { @MainActor in
                _ = await DisplayAlignmentEngine.applyArrangement(finalSnapshot, persistence: .permanently)
                DisplayManager.shared.refreshDisplays()
            }
        } else {
            DisplayManager.shared.refreshDisplays()
        }
    }

    func cancelAndRestore() {
        guard isActive else { return }
        let shouldRestore = needsOSRestore
        let snapshotToRestore = initialSnapshot
        tearDownOverlaysAndState()

        if shouldRestore {
            Task { @MainActor in
                _ = await DisplayAlignmentEngine.applyArrangement(snapshotToRestore, persistence: .permanently)
                DisplayManager.shared.refreshDisplays()
            }
        }
    }

    func cancelIfActive() {
        guard isActive else { return }
        let shouldRestore = needsOSRestore
        let snapshotToRestore = initialSnapshot
        tearDownOverlaysAndState()

        if shouldRestore {
            _ = DisplayAlignmentEngine.applyArrangementSync(snapshotToRestore, persistence: .permanently)
        }
    }

    private var hasModifications: Bool {
        originsDiffer(initialSnapshot, workingSnapshot) || originsDiffer(initialSnapshot, committedSnapshot)
    }

    private var needsOSRestore: Bool {
        originsDiffer(initialSnapshot, committedSnapshot)
    }

    private func originsDiffer(_ lhs: [AlignedDisplaySnapshot], _ rhs: [AlignedDisplaySnapshot]) -> Bool {
        guard lhs.count == rhs.count else { return true }
        let lhsByID = Dictionary(uniqueKeysWithValues: lhs.map { ($0.displayID, $0.frame) })
        for item in rhs {
            guard let orig = lhsByID[item.displayID],
                  orig.originX == item.frame.originX,
                  orig.originY == item.frame.originY else {
                return true
            }
        }
        return false
    }

    private var activeSeam: DisplaySeam? {
        if let activeSeamID, let found = seams.first(where: { $0.id == activeSeamID }) {
            return found
        }
        return seams.first
    }

    private func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        if let mainFrame = committedSnapshot.first(where: \.isMain)?.frame {
            return CGFloat(mainFrame.height)
        }
        return NSScreen.screens.first?.frame.height ?? 1080
    }

    private func appKitRect(fromCG frame: DisplayFrame) -> NSRect {
        let pH = primaryScreenHeight()
        return NSRect(
            x: CGFloat(frame.originX),
            y: pH - CGFloat(frame.originY + frame.height),
            width: CGFloat(frame.width),
            height: CGFloat(frame.height)
        )
    }

    private func cgPoint(fromAppKit point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight() - point.y)
    }

    private func displayContaining(
        appKitPoint: NSPoint,
        in displays: [AlignedDisplaySnapshot]
    ) -> AlignedDisplaySnapshot? {
        let cg = cgPoint(fromAppKit: appKitPoint)
        return displays.first { snapshot in
            cg.x >= CGFloat(snapshot.frame.minX) && cg.x < CGFloat(snapshot.frame.maxX) &&
            cg.y >= CGFloat(snapshot.frame.minY) && cg.y < CGFloat(snapshot.frame.maxY)
        }
    }

    private func clearCrossingTrail() {
        crossingTrailTimer?.invalidate()
        crossingTrailTimer = nil
        crossingTrailSeamID = nil
        crossingTrailGlobalAxis = nil
        crossingTrailTimestamp = 0
    }

    private func installTopologyObservers() {
        removeTopologyObservers()

        let displaysToken = NotificationCenter.default.addObserver(
            forName: .foveaDisplaysDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleExternalTopologyChange()
            }
        }

        let screenParamsToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleExternalTopologyChange()
            }
        }
        topologyObserverTokens = [displaysToken, screenParamsToken]

        workspaceSleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.tearDownOverlaysAndState()
            }
        }
    }

    private func removeTopologyObservers() {
        for token in topologyObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        topologyObserverTokens.removeAll()
        if let token = workspaceSleepToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            workspaceSleepToken = nil
        }
    }

    private func handleExternalTopologyChange() {
        guard isActive, !isApplyingOwnCommit else { return }
        let live = DisplayAlignmentEngine.captureActiveDisplays()
        let currentIDs = Set(committedSnapshot.map(\.displayID))
        let liveIDs = Set(live.map(\.displayID))
        if live.count < 2 || liveIDs != currentIDs {
            tearDownOverlaysAndState()
        }
    }

    private func cancelPendingNudgeDebounce() {
        nudgeDebounceTimer?.invalidate()
        nudgeDebounceTimer = nil
        nudgeOriginSnapshot = nil
        pendingNudgeReadout = nil
        pendingNudgeTargetDisplayID = nil
    }

    private func commitPendingNudgeOriginToUndo() {
        let origin = nudgeOriginSnapshot
        cancelPendingNudgeDebounce()
        if let origin {
            recordUndoSnapshotIfChanged(from: origin, to: workingSnapshot)
        }
    }

    private func tearDownOverlaysAndState() {
        isActive = false
        sessionToken = UUID()
        removeTopologyObservers()
        reconcileTask?.cancel()
        reconcileTask = nil
        dragSession = nil
        cancelPendingNudgeDebounce()
        readoutClearTimer?.invalidate()
        readoutClearTimer = nil
        clearCrossingTrail()
        focusPollTimer?.invalidate()
        focusPollTimer = nil

        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }

        for entry in stateOverlays.values {
            entry.view.stopAnimations()
            entry.panel.orderOut(nil)
        }
        stateOverlays.removeAll()

        for entry in edgeOverlays.values {
            entry.panel.orderOut(nil)
        }
        edgeOverlays.removeAll()

        for entry in laserOverlays.values {
            entry.panel.orderOut(nil)
        }
        laserOverlays.removeAll()

        controlPill?.tearDown()
        controlPill = nil

        initialSnapshot = []
        committedSnapshot = []
        workingSnapshot = []
        undoStack = []
        redoStack = []
        isOverlaysTemporarilyHidden = false
        seams = []
        activeSeamID = nil
        focusedDisplayID = nil
        lastLaserGlobalAxis = nil
        lastPolledMouseAppKit = nil
    }

    private func canUpdateOverlaysInPlace(
        for newCommitted: [AlignedDisplaySnapshot],
        newSeams: [DisplaySeam]
    ) -> Bool {
        let existingIDs = Set(laserOverlays.keys)
        let incomingIDs = Set(newCommitted.map(\.displayID))
        guard existingIDs == incomingIDs,
              Set(stateOverlays.keys) == incomingIDs,
              !existingIDs.isEmpty else {
            return false
        }

        for display in newCommitted {
            for edge in AlignmentEdge.allCases {
                let key = EdgeKey(displayID: display.displayID, edge: edge)
                guard let entry = edgeOverlays[key] else { return false }
                let wasInteractive = !entry.panel.ignoresMouseEvents
                let willBeInteractive = newSeams.contains { $0.edge(for: display.displayID) == edge }
                if wasInteractive != willBeInteractive {
                    return false
                }
            }
        }
        return true
    }

    private func updateOverlaysInPlace() {
        let workingByID = Dictionary(uniqueKeysWithValues: workingSnapshot.map { ($0.displayID, $0) })

        for committed in committedSnapshot {
            let screenRect = appKitRect(fromCG: committed.frame)
            let displayState = workingByID[committed.displayID] ?? committed
            let isFocused = (committed.displayID == focusedDisplayID)

            if let stateEntry = stateOverlays[committed.displayID] {
                stateEntry.panel.setFrame(screenRect, display: true)
                stateEntry.view.frame = NSRect(origin: .zero, size: screenRect.size)
                stateEntry.view.updateDisplayName(displayState.displayTitleWithTag)
            }

            if let laserEntry = laserOverlays[committed.displayID] {
                laserEntry.panel.setFrame(screenRect, display: true)
                laserEntry.view.frame = NSRect(origin: .zero, size: screenRect.size)
                laserEntry.view.needsDisplay = true
            }

            for edge in AlignmentEdge.allCases {
                let key = EdgeKey(displayID: committed.displayID, edge: edge)
                guard let edgeEntry = edgeOverlays[key] else { continue }
                let segments = passableSegments(for: displayState, edge: edge)
                let stripRect = edgeStripRect(in: screenRect, edge: edge, interactive: !segments.isEmpty)
                edgeEntry.panel.setFrame(stripRect, display: true)
                edgeEntry.view.frame = NSRect(origin: .zero, size: stripRect.size)
                edgeEntry.view.update(
                    display: displayState,
                    passableSegments: segments,
                    isFocusedDisplay: isFocused,
                    isOnActiveSeam: activeSeam?.contains(committed.displayID) ?? false
                )
            }
        }

        updateControlPillAndPosition()
        controlPill?.orderFrontRegardless()
    }

    private func rebuildAllOverlays() {
        for entry in stateOverlays.values {
            entry.view.stopAnimations()
            entry.panel.orderOut(nil)
        }
        stateOverlays.removeAll()

        for entry in edgeOverlays.values {
            entry.panel.orderOut(nil)
        }
        edgeOverlays.removeAll()

        for entry in laserOverlays.values {
            entry.panel.orderOut(nil)
        }
        laserOverlays.removeAll()

        let workingByID = Dictionary(uniqueKeysWithValues: workingSnapshot.map { ($0.displayID, $0) })

        for committed in committedSnapshot {
            let screenRect = appKitRect(fromCG: committed.frame)
            let displayState = workingByID[committed.displayID] ?? committed
            let isFocused = (committed.displayID == focusedDisplayID)

            let statePanel = AlignmentOverlayPanel(contentRect: screenRect, interactive: false, levelOffset: 0)
            let stateView = AlignmentDisplayStateView(
                frame: NSRect(origin: .zero, size: screenRect.size),
                displayName: displayState.displayTitleWithTag
            )
            stateView.setDisplayState(
                role: focusRole(for: committed.displayID),
                isDragging: dragSession?.draggingDisplayID == committed.displayID,
                animated: false
            )
            statePanel.contentView = stateView
            statePanel.orderFrontRegardless()
            stateOverlays[committed.displayID] = (statePanel, stateView)

            let laserPanel = AlignmentOverlayPanel(contentRect: screenRect, interactive: false, levelOffset: 2)
            let laserView = AlignmentLaserGuideView(frame: NSRect(origin: .zero, size: screenRect.size))
            laserPanel.contentView = laserView
            laserPanel.orderFrontRegardless()
            laserOverlays[committed.displayID] = (laserPanel, laserView)

            for edge in AlignmentEdge.allCases {
                let segments = passableSegments(for: displayState, edge: edge)
                let isInteractive = !segments.isEmpty
                let stripRect = edgeStripRect(in: screenRect, edge: edge, interactive: isInteractive)
                let edgePanel = AlignmentOverlayPanel(contentRect: stripRect, interactive: isInteractive, levelOffset: 1)
                let edgeView = AlignmentEdgeOverlayView(
                    frame: NSRect(origin: .zero, size: stripRect.size),
                    display: displayState,
                    edge: edge
                )
                edgeView.onSeamHoverMoved = { [weak self] dispID, seamID, mouseLoc in
                    self?.handleSeamHoverMoved(displayID: dispID, seamID: seamID, mouseAppKit: mouseLoc)
                }
                edgeView.onSeamDragBegan = { [weak self] dispID, seamID, mouseLoc in
                    self?.handleDragBegan(displayID: dispID, seamID: seamID, startMouseAppKit: mouseLoc)
                }
                edgeView.onSeamDragChanged = { [weak self] dispID, seamID, mouseLoc, optionHeld in
                    self?.handleDragChanged(displayID: dispID, seamID: seamID, currentMouseAppKit: mouseLoc, optionHeld: optionHeld)
                }
                edgeView.onSeamDragEnded = { [weak self] dispID, _ in
                    self?.handleDragEnded(draggedDisplayID: dispID)
                }
                edgeView.onSeamDragCancelled = { [weak self] dispID, seamID in
                    self?.handleDragCancelled(displayID: dispID, seamID: seamID)
                }
                edgeView.update(
                    display: displayState,
                    passableSegments: segments,
                    isFocusedDisplay: isFocused,
                    isOnActiveSeam: activeSeam?.contains(committed.displayID) ?? false
                )
                edgePanel.contentView = edgeView
                edgePanel.orderFrontRegardless()
                edgeOverlays[EdgeKey(displayID: committed.displayID, edge: edge)] = (edgePanel, edgeView)
            }
        }

        if controlPill == nil {
            let pillActions = AlignmentControlPillActions(
                onSelectSeam: { [weak self] seamID in
                    self?.selectSeam(id: seamID)
                },
                onQuickAlign: { [weak self] mode in
                    self?.performQuickAlign(mode)
                },
                onSwapSides: { [weak self] in
                    self?.performSwapSides()
                },
                onUndo: { [weak self] in
                    self?.performUndo()
                },
                onRedo: { [weak self] in
                    self?.performRedo()
                },
                onCalibrateSizes: { [weak self] in
                    self?.promptInlinePhysicalSizeCalibration()
                },
                onRestoreSaved: { [weak self] in
                    self?.performRestoreSavedProfile()
                },
                onReset: { [weak self] in
                    self?.performResetToInitial()
                },
                onFinish: { [weak self] in
                    self?.finish()
                }
            )
            controlPill = AlignmentControlPillPanel(actions: pillActions)
        }

        if isOverlaysTemporarilyHidden {
            applyTemporaryOverlayVisibility()
        }
        updateControlPillAndPosition()
        controlPill?.orderFrontRegardless()
    }

    private var canRestoreSavedProfile: Bool {
        guard let profile = DisplayAlignmentEngine.savedProfile(for: workingSnapshot) else {
            return false
        }
        return DisplayAlignmentMath.applySavedProfile(profile, to: workingSnapshot) != nil
    }

    private func recordUndoSnapshotIfChanged(from previous: [AlignedDisplaySnapshot], to next: [AlignedDisplaySnapshot]) {
        guard originsDiffer(previous, next) else { return }
        undoStack.append(previous)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
        redoStack.removeAll()
    }

    private func refreshEdgeVisualsInPlace() {
        let workingByID = Dictionary(uniqueKeysWithValues: workingSnapshot.map { ($0.displayID, $0) })
        for (key, entry) in edgeOverlays {
            guard let displayState = workingByID[key.displayID] else { continue }
            let segments = passableSegments(for: displayState, edge: key.edge)
            entry.view.update(
                display: displayState,
                passableSegments: segments,
                isFocusedDisplay: key.displayID == focusedDisplayID,
                isOnActiveSeam: activeSeam?.contains(key.displayID) ?? false
            )
        }
        controlPill?.update(
            seams: seams,
            activeSeam: activeSeam,
            displays: workingSnapshot,
            canUndo: !undoStack.isEmpty,
            canRedo: !redoStack.isEmpty,
            canRestoreSaved: canRestoreSavedProfile,
            canReset: hasModifications,
            overlaysHidden: isOverlaysTemporarilyHidden
        )
    }

    private func focusRole(for displayID: CGDirectDisplayID) -> AlignmentDisplayFocusRole {
        if displayID == focusedDisplayID {
            return .focused
        }
        if let seam = activeSeam, seam.contains(displayID) {
            return .seamPartner
        }
        return .inactive
    }

    private func syncDisplayFocusStates(animated: Bool) {
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let draggingID = dragSession?.draggingDisplayID
        for (displayID, entry) in stateOverlays {
            entry.view.setDisplayState(
                role: focusRole(for: displayID),
                isDragging: displayID == draggingID,
                animated: shouldAnimate
            )
        }
    }

    private func startFocusPollTimer() {
        focusPollTimer?.invalidate()
        focusPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollCursorFocusAndProximity()
            }
        }
    }

    private func markUserActivity() {
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
    }

    private func pollCursorFocusAndProximity() {
        guard isActive else { return }

        if dragSession == nil,
           (ProcessInfo.processInfo.systemUptime - lastActivityUptime) >= Self.inactivityTimeout {
            FoveaFileLogger.shared.info("Screen alignment timed out after 10 minutes of inactivity", category: .ui)
            cancelAndRestore()
            return
        }

        let mouseAppKit = NSEvent.mouseLocation
        let targetFocusedID: CGDirectDisplayID?
        if let session = dragSession {
            targetFocusedID = session.draggingDisplayID
        } else {
            targetFocusedID = displayContaining(appKitPoint: mouseAppKit, in: committedSnapshot)?.displayID
                ?? focusedDisplayID
        }

        if targetFocusedID != focusedDisplayID {
            let previousID = focusedDisplayID
            focusedDisplayID = targetFocusedID
            if dragSession == nil,
               let previousID,
               let newID = targetFocusedID,
               let crossedSeam = seams.first(where: { $0.contains(previousID) && $0.contains(newID) }) {
                let mouseCG = cgPoint(fromAppKit: mouseAppKit)
                let axis = clampAxis(
                    crossedSeam.isVerticalSeam ? Double(mouseCG.y) : Double(mouseCG.x),
                    into: crossedSeam.passableRange
                )
                activeSeamID = crossedSeam.id
                lastLaserGlobalAxis = axis
                triggerCrossingTrail(for: crossedSeam, globalAxis: axis)
            }
            syncDisplayFocusStates(animated: true)
            refreshEdgeVisualsInPlace()
            if dragSession == nil {
                updateControlPillAndPosition(animatedScreenMove: true)
            }
        }

        guard dragSession == nil, nudgeDebounceTimer == nil, let focusedID = focusedDisplayID else {
            return
        }
        if let pill = controlPill, pill.frame.contains(mouseAppKit) {
            return
        }
        if let prev = lastPolledMouseAppKit,
           abs(prev.x - mouseAppKit.x) < 0.5 && abs(prev.y - mouseAppKit.y) < 0.5 {
            return
        }
        lastPolledMouseAppKit = mouseAppKit
        markUserActivity()

        let mouseCG = cgPoint(fromAppKit: mouseAppKit)
        var nearestSeam: (seam: DisplaySeam, distance: Double)?
        for seam in seams where seam.contains(focusedID) {
            let dist = seam.isVerticalSeam
                ? abs(Double(mouseCG.x) - seam.seamCoordinate)
                : abs(Double(mouseCG.y) - seam.seamCoordinate)
            guard dist <= Self.seamProximityThresholdPt else { continue }
            if nearestSeam == nil || dist < nearestSeam!.distance {
                nearestSeam = (seam, dist)
            }
        }

        guard let match = nearestSeam else { return }
        if activeSeamID != match.seam.id {
            activeSeamID = match.seam.id
            syncDisplayFocusStates(animated: true)
            refreshEdgeVisualsInPlace()
            updateControlPillAndPosition()
        }

        let axis = clampAxis(
            match.seam.isVerticalSeam ? Double(mouseCG.y) : Double(mouseCG.x),
            into: match.seam.passableRange
        )
        if let prevAxis = lastLaserGlobalAxis, abs(prevAxis - axis) < 0.5 {
            return
        }
        lastLaserGlobalAxis = axis
        updateLasers(
            for: match.seam,
            globalAxisCoord: axis,
            emphasized: false,
            readoutDisplayID: focusedID,
            readoutText: nil,
            snapBadge: nil,
            pointerCG: nil
        )
    }

    private func updateControlPillAndPosition(animatedScreenMove: Bool = false) {
        guard let pill = controlPill else { return }
        pill.update(
            seams: seams,
            activeSeam: activeSeam,
            displays: workingSnapshot,
            canUndo: !undoStack.isEmpty,
            canRedo: !redoStack.isEmpty,
            canRestoreSaved: canRestoreSavedProfile,
            canReset: hasModifications,
            overlaysHidden: isOverlaysTemporarilyHidden
        )

        let targetDisplay = anchorDisplayForControlPill()
        guard let targetDisplay else { return }
        let screenRect = appKitRect(fromCG: targetDisplay.frame)
        let bottomHasSeam = seams.contains { $0.edge(for: targetDisplay.displayID) == .bottom }
        pill.positionAtBottomCenter(
            of: screenRect,
            displayID: targetDisplay.displayID,
            bottomEdgeHasSeam: bottomHasSeam,
            animated: animatedScreenMove
        )
    }

    private func anchorDisplayForControlPill() -> AlignedDisplaySnapshot? {
        if let focusedDisplayID,
           let focused = committedSnapshot.first(where: { $0.displayID == focusedDisplayID }) {
            return focused
        }
        if let activeSeam {
            if let mainPartner = committedSnapshot.first(where: { $0.isMain && activeSeam.contains($0.displayID) }) {
                return mainPartner
            }
            if let firstPartner = committedSnapshot.first(where: { $0.displayID == activeSeam.displayA }) {
                return firstPartner
            }
        }
        return committedSnapshot.first(where: \.isMain) ?? committedSnapshot.first
    }

    private func edgeStripRect(in screenRect: NSRect, edge: AlignmentEdge, interactive: Bool) -> NSRect {
        let thickness = interactive
            ? AlignmentEdgeOverlayView.interactiveStripThickness
            : AlignmentEdgeOverlayView.wallStripThickness
        switch edge {
        case .left:
            return NSRect(x: screenRect.minX, y: screenRect.minY, width: thickness, height: screenRect.height)
        case .right:
            return NSRect(x: screenRect.maxX - thickness, y: screenRect.minY, width: thickness, height: screenRect.height)
        case .top:
            return NSRect(x: screenRect.minX, y: screenRect.maxY - thickness, width: screenRect.width, height: thickness)
        case .bottom:
            return NSRect(x: screenRect.minX, y: screenRect.minY, width: screenRect.width, height: thickness)
        }
    }

    private func passableSegments(for display: AlignedDisplaySnapshot, edge: AlignmentEdge) -> [AlignmentEdgeSegment] {
        let originAxis = Double(edge.isVertical ? display.frame.minY : display.frame.minX)
        let maxLen = CGFloat(edge.isVertical ? display.frame.height : display.frame.width)
        var result: [AlignmentEdgeSegment] = []

        for seam in seams where seam.edge(for: display.displayID) == edge {
            let lo = CGFloat(seam.passableRange.lowerBound - originAxis)
            let hi = CGFloat(seam.passableRange.upperBound - originAxis)
            let clampedLo = max(0, min(maxLen, lo))
            let clampedHi = max(0, min(maxLen, hi))
            if clampedHi - clampedLo > 1 {
                result.append(
                    AlignmentEdgeSegment(
                        seamID: seam.id,
                        localRange: clampedLo...clampedHi,
                        isActive: seam.id == activeSeam?.id,
                        anchorWorldPt: (seam.passableRange.lowerBound + seam.passableRange.upperBound) * 0.5
                    )
                )
            }
        }
        return result
    }

    private func handleSeamHoverMoved(displayID: CGDirectDisplayID, seamID: String, mouseAppKit: NSPoint) {
        guard dragSession == nil, nudgeDebounceTimer == nil,
              let seam = seams.first(where: { $0.id == seamID }) else {
            return
        }

        if focusedDisplayID != displayID {
            focusedDisplayID = displayID
            syncDisplayFocusStates(animated: true)
            refreshEdgeVisualsInPlace()
            updateControlPillAndPosition(animatedScreenMove: true)
        }
        if activeSeamID != seam.id {
            activeSeamID = seam.id
            syncDisplayFocusStates(animated: true)
            refreshEdgeVisualsInPlace()
            updateControlPillAndPosition()
        }

        let mouseCG = cgPoint(fromAppKit: mouseAppKit)
        let axis = clampAxis(seam.isVerticalSeam ? Double(mouseCG.y) : Double(mouseCG.x), into: seam.passableRange)
        lastLaserGlobalAxis = axis
        updateLasers(
            for: seam,
            globalAxisCoord: axis,
            emphasized: false,
            readoutDisplayID: displayID,
            readoutText: nil,
            snapBadge: nil,
            pointerCG: nil
        )
    }

    private func handleDragBegan(displayID: CGDirectDisplayID, seamID: String, startMouseAppKit: NSPoint) {
        markUserActivity()
        NSApp.activate(ignoringOtherApps: true)
        controlPill?.makeKeyAndOrderFront(nil)
        guard let seam = seams.first(where: { $0.id == seamID }),
              let partnerID = seam.partner(of: displayID),
              let partnerSnapshot = workingSnapshot.first(where: { $0.displayID == partnerID }) else {
            return
        }

        commitPendingNudgeOriginToUndo()
        clearCrossingTrail()
        reconcileTask?.cancel()
        reconcileTask = nil
        readoutClearTimer?.invalidate()

        activeSeamID = seam.id
        focusedDisplayID = displayID
        let startCG = cgPoint(fromAppKit: startMouseAppKit)
        let pointerAxis = clampAxis(seam.isVerticalSeam ? Double(startCG.y) : Double(startCG.x), into: seam.passableRange)
        let partnerMin = Double(seam.isVerticalSeam ? partnerSnapshot.frame.minY : partnerSnapshot.frame.minX)
        lastLaserGlobalAxis = pointerAxis

        dragSession = ActiveDragSession(
            draggingDisplayID: displayID,
            seam: seam,
            originSnapshot: workingSnapshot,
            startMouseCG: startCG,
            partnerDisplayID: partnerID,
            anchorPartnerLocalCoord: pointerAxis - partnerMin
        )

        syncDisplayFocusStates(animated: true)
        refreshEdgeVisualsInPlace()
        updateLasers(
            for: seam,
            globalAxisCoord: pointerAxis,
            emphasized: true,
            readoutDisplayID: displayID,
            readoutText: formatDelta(points: 0, mm: 0),
            snapBadge: nil,
            pointerCG: startCG
        )
    }

    private func handleDragChanged(
        displayID: CGDirectDisplayID,
        seamID: String,
        currentMouseAppKit: NSPoint,
        optionHeld: Bool
    ) {
        markUserActivity()
        guard let session = dragSession, session.seam.id == seamID else { return }

        let currentCG = cgPoint(fromAppKit: currentMouseAppKit)
        let rawAxisDelta = session.seam.isVerticalSeam
            ? Double(currentCG.y - session.startMouseCG.y)
            : Double(currentCG.x - session.startMouseCG.x)

        // Negate delta so optical ticks track pointer movement 1:1.
        let preview = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: session.draggingDisplayID,
            along: session.seam,
            deltaPoints: -rawAxisDelta,
            snapEnabled: !optionHeld,
            in: session.originSnapshot
        )

        workingSnapshot = preview.displays
        seams = DisplayAlignmentMath.detectSeams(in: workingSnapshot)
        refreshEdgeVisualsInPlace()

        let currentSeam = seams.first(where: { $0.id == session.seam.id }) ?? session.seam
        let partnerFrame = workingSnapshot.first(where: { $0.displayID == session.partnerDisplayID })?.frame
        let partnerOrigin = Double(currentSeam.isVerticalSeam ? (partnerFrame?.minY ?? 0) : (partnerFrame?.minX ?? 0))
        let laserGlobal = partnerOrigin + session.anchorPartnerLocalCoord
        lastLaserGlobalAxis = laserGlobal

        updateLasers(
            for: currentSeam,
            globalAxisCoord: laserGlobal,
            emphasized: true,
            readoutDisplayID: displayID,
            readoutText: formatDelta(points: preview.appliedDeltaPoints, mm: preview.appliedDeltaMM),
            snapBadge: preview.snapLabel,
            pointerCG: currentCG
        )
    }

    private func handleDragEnded(draggedDisplayID: CGDirectDisplayID) {
        guard let session = dragSession else { return }
        dragSession = nil
        syncDisplayFocusStates(animated: true)
        let target = workingSnapshot
        recordUndoSnapshotIfChanged(from: session.originSnapshot, to: target)
        commitSessionInFrame(
            target,
            preferredLaserAxis: lastLaserGlobalAxis,
            readoutText: nil,
            snapBadge: nil,
            preferredAnchorDisplayID: draggedDisplayID
        )
    }

    private func handleDragCancelled(displayID: CGDirectDisplayID, seamID: String) {
        markUserActivity()
        guard let session = dragSession, session.seam.id == seamID else { return }
        dragSession = nil
        workingSnapshot = session.originSnapshot
        seams = DisplayAlignmentMath.detectSeams(in: workingSnapshot)
        refreshEdgeVisualsInPlace()
        showLaserForActiveSeam(preferredAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.drag_cancelled", default: "已取消"), snapBadge: nil)
        scheduleReadoutClear()
    }

    private func installKeyboardMonitor() {
        if let existing = localKeyMonitor {
            NSEvent.removeMonitor(existing)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isActive else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        markUserActivity()
        if NSApp.modalWindow != nil {
            return false
        }
        if let keyWindow = NSApp.keyWindow, keyWindow !== controlPill {
            return false
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

        switch event.keyCode {
        case 53: // Escape
            cancelAndRestore()
            return true
        case 36, 76: // Return / Enter
            finish()
            return true
        case 48: // Tab / Shift+Tab
            cycleActiveSeam(backward: mods.contains(.shift))
            return true
        case 49: // Space
            toggleTemporaryOverlayVisibility()
            return true
        case 6 where mods.contains(.command): // Cmd+Z / Shift+Cmd+Z
            if mods.contains(.shift) {
                performRedo()
            } else {
                performUndo()
            }
            return true
        case 18 where !mods.contains(.command) && !mods.contains(.control): // 1
            performQuickAlign(.leading)
            return true
        case 19 where !mods.contains(.command) && !mods.contains(.control): // 2
            performQuickAlign(.center)
            return true
        case 20 where !mods.contains(.command) && !mods.contains(.control): // 3
            performQuickAlign(.trailing)
            return true
        case 126, 125, 123, 124: // Up, Down, Left, Right
            if isOverlaysTemporarilyHidden {
                toggleTemporaryOverlayVisibility()
            }
            handleArrowNudge(keyCode: event.keyCode, modifiers: event.modifierFlags)
            return true
        default:
            return false
        }
    }

    private func cycleActiveSeam(backward: Bool) {
        guard seams.count > 1 else { return }
        let currentIndex = activeSeamID.flatMap { id in seams.firstIndex(where: { $0.id == id }) } ?? 0
        let step = backward ? -1 : 1
        let nextIndex = (currentIndex + step + seams.count) % seams.count
        selectSeam(id: seams[nextIndex].id)
    }

    private func toggleTemporaryOverlayVisibility() {
        isOverlaysTemporarilyHidden.toggle()
        applyTemporaryOverlayVisibility()
        updateControlPillAndPosition()
    }

    private func applyTemporaryOverlayVisibility() {
        let alpha: CGFloat = isOverlaysTemporarilyHidden ? 0.0 : 1.0
        for entry in stateOverlays.values {
            entry.panel.alphaValue = alpha
        }
        for entry in edgeOverlays.values {
            entry.panel.alphaValue = alpha
        }
        for entry in laserOverlays.values {
            entry.panel.alphaValue = alpha
        }
    }

    private func handleArrowNudge(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard dragSession == nil, let seam = activeSeam else { return }

        let step: Double
        if modifiers.contains(.option) {
            step = 1.0
        } else if modifiers.contains(.shift) {
            step = 16.0
        } else {
            step = 2.0
        }

        let signedDelta: Double
        if seam.isVerticalSeam {
            if keyCode == 126 {
                signedDelta = step
            } else if keyCode == 125 {
                signedDelta = -step
            } else {
                return
            }
        } else {
            if keyCode == 123 {
                signedDelta = step
            } else if keyCode == 124 {
                signedDelta = -step
            } else {
                return
            }
        }

        let targetDisplayID: CGDirectDisplayID
        if let dispA = workingSnapshot.first(where: { $0.displayID == seam.displayA }), !dispA.isMain {
            targetDisplayID = seam.displayA
        } else {
            targetDisplayID = seam.displayB
        }

        if nudgeOriginSnapshot == nil {
            nudgeOriginSnapshot = workingSnapshot
        }
        clearCrossingTrail()

        let preview = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: targetDisplayID,
            along: seam,
            deltaPoints: signedDelta,
            snapEnabled: false,
            in: workingSnapshot
        )

        workingSnapshot = preview.displays
        seams = DisplayAlignmentMath.detectSeams(in: workingSnapshot)
        refreshEdgeVisualsInPlace()

        let currentSeam = seams.first(where: { $0.id == seam.id }) ?? seam
        let readout = cumulativeNudgeReadout(for: targetDisplayID, along: currentSeam)
            ?? formatDelta(points: preview.appliedDeltaPoints, mm: preview.appliedDeltaMM)

        let laserAxis = clampedLaserAxis(preferred: lastLaserGlobalAxis, for: currentSeam)
        lastLaserGlobalAxis = laserAxis
        readoutClearTimer?.invalidate()
        updateLasers(
            for: currentSeam,
            globalAxisCoord: laserAxis,
            emphasized: true,
            readoutDisplayID: targetDisplayID,
            readoutText: readout,
            snapBadge: nil,
            pointerCG: nil,
            isPendingCommit: true
        )

        pendingNudgeReadout = readout
        pendingNudgeTargetDisplayID = targetDisplayID
        nudgeDebounceTimer?.invalidate()
        nudgeDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.40, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushPendingNudgeCommit()
            }
        }
    }

    private func cumulativeNudgeReadout(for displayID: CGDirectDisplayID, along seam: DisplaySeam) -> String? {
        guard let originList = nudgeOriginSnapshot,
              let orig = originList.first(where: { $0.displayID == displayID }),
              let curr = workingSnapshot.first(where: { $0.displayID == displayID }),
              let edge = seam.edge(for: displayID) else {
            return nil
        }
        let deltaPts = Double(seam.isVerticalSeam ? (curr.frame.originY - orig.frame.originY) : (curr.frame.originX - orig.frame.originX))
        let ppm = curr.pointsPerMM(along: edge)
        let deltaMM = ppm > 0 ? deltaPts / ppm : 0
        return formatDelta(points: deltaPts, mm: deltaMM)
    }

    private func flushPendingNudgeCommit() {
        guard isActive, nudgeDebounceTimer != nil else { return }
        let readout = pendingNudgeReadout
        let anchorID = pendingNudgeTargetDisplayID
        let originBeforeNudge = nudgeOriginSnapshot
        let target = workingSnapshot
        cancelPendingNudgeDebounce()
        if let originBeforeNudge {
            recordUndoSnapshotIfChanged(from: originBeforeNudge, to: target)
        }
        commitSessionInFrame(
            target,
            preferredLaserAxis: lastLaserGlobalAxis,
            readoutText: readout,
            snapBadge: nil,
            preferredAnchorDisplayID: anchorID
        )
    }

    private func selectSeam(id: String) {
        guard seams.contains(where: { $0.id == id }) else { return }
        if nudgeDebounceTimer != nil {
            flushPendingNudgeCommit()
        }
        guard seams.contains(where: { $0.id == id }) else { return }
        activeSeamID = id
        if let seam = activeSeam {
            lastLaserGlobalAxis = (seam.passableRange.lowerBound + seam.passableRange.upperBound) * 0.5
        }
        syncDisplayFocusStates(animated: true)
        refreshEdgeVisualsInPlace()
        updateControlPillAndPosition()
        showLaserForActiveSeam(preferredAxis: lastLaserGlobalAxis, readoutText: nil, snapBadge: nil)
    }

    private func performQuickAlign(_ mode: QuickAlignMode) {
        guard let seam = activeSeam else { return }
        commitPendingNudgeOriginToUndo()
        let previous = workingSnapshot
        let updated = DisplayAlignmentMath.quickAlign(seam: seam, mode: mode, in: previous)
        recordUndoSnapshotIfChanged(from: previous, to: updated)
        let label: String
        switch mode {
        case .leading: label = seam.isVerticalSeam ? FoveaL10n.tr("align.top", default: "顶对齐") : FoveaL10n.tr("align.left", default: "左对齐")
        case .center: label = FoveaL10n.tr("align.center", default: "居中")
        case .trailing: label = seam.isVerticalSeam ? FoveaL10n.tr("align.bottom", default: "底对齐") : FoveaL10n.tr("align.right", default: "右对齐")
        }
        commitSessionInFrame(updated, preferredLaserAxis: lastLaserGlobalAxis, readoutText: label, snapBadge: nil, preferredAnchorDisplayID: nil)
    }

    private func performSwapSides() {
        guard let seam = activeSeam else { return }
        commitPendingNudgeOriginToUndo()
        let previous = workingSnapshot
        let updated = DisplayAlignmentMath.swapSides(seam: seam, in: previous)
        recordUndoSnapshotIfChanged(from: previous, to: updated)
        commitSessionInFrame(updated, preferredLaserAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.swapped", default: "已互换"), snapBadge: nil, preferredAnchorDisplayID: nil)
    }

    private func performUndo() {
        if let pendingOrigin = nudgeOriginSnapshot {
            let pendingWorking = workingSnapshot
            cancelPendingNudgeDebounce()
            if originsDiffer(pendingOrigin, pendingWorking) {
                redoStack.append(pendingWorking)
            }
            commitSessionInFrame(pendingOrigin, preferredLaserAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.undone", default: "已撤销"), snapBadge: nil, preferredAnchorDisplayID: nil)
            return
        }
        cancelPendingNudgeDebounce()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(workingSnapshot)
        commitSessionInFrame(previous, preferredLaserAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.undone", default: "已撤销"), snapBadge: nil, preferredAnchorDisplayID: nil)
    }

    private func performRedo() {
        commitPendingNudgeOriginToUndo()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(workingSnapshot)
        commitSessionInFrame(next, preferredLaserAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.redone", default: "已重做"), snapBadge: nil, preferredAnchorDisplayID: nil)
    }

    private func performRestoreSavedProfile() {
        commitPendingNudgeOriginToUndo()
        guard let profile = DisplayAlignmentEngine.savedProfile(for: workingSnapshot),
              let restored = DisplayAlignmentMath.applySavedProfile(profile, to: workingSnapshot) else {
            return
        }
        recordUndoSnapshotIfChanged(from: workingSnapshot, to: restored)
        commitSessionInFrame(restored, preferredLaserAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.restored_saved", default: "已恢复已存排列"), snapBadge: nil, preferredAnchorDisplayID: nil)
    }

    private func performResetToInitial() {
        guard hasModifications else { return }
        commitPendingNudgeOriginToUndo()
        recordUndoSnapshotIfChanged(from: workingSnapshot, to: initialSnapshot)
        commitSessionInFrame(initialSnapshot, preferredLaserAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.reset_done", default: "已还原"), snapBadge: nil, preferredAnchorDisplayID: nil)
    }

    private func promptInlinePhysicalSizeCalibration() {
        guard let seam = activeSeam,
              let dispA = workingSnapshot.first(where: { $0.displayID == seam.displayA }),
              let dispB = workingSnapshot.first(where: { $0.displayID == seam.displayB }) else {
            return
        }
        markUserActivity()

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = FoveaL10n.tr("align.size_alert_title", default: "校准物理尺寸")
        alert.informativeText = FoveaL10n.tr("align.size_alert_body", default: "输入对角线英寸（5–120），留空恢复自动")
        alert.addButton(withTitle: FoveaL10n.tr("common.apply", default: "应用"))
        alert.addButton(withTitle: FoveaL10n.tr("common.cancel", default: "取消"))

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = FoveaSpace.x2
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 64)

        func makeRow(for disp: AlignedDisplaySnapshot) -> (NSStackView, NSTextField) {
            let label = NSTextField(labelWithString: disp.displayTitleWithTag)
            label.font = FoveaTypography.settingTitle
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let saved = AppSettings.shared.manualDiagonalInches(for: disp.uuid)
            let field = NSTextField(string: saved.map { String(format: "%.1f", $0) } ?? "")
            field.placeholderString = FoveaL10n.trFormat("align.size_auto_placeholder", default: "自动 %.1f\"", disp.diagonalInches)
            field.font = FoveaTypography.inlineControlMono
            field.alignment = .right
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 86).isActive = true

            let unit = NSTextField(labelWithString: FoveaL10n.tr("align.size_unit_in", default: "英寸"))
            unit.font = FoveaTypography.caption
            unit.textColor = .secondaryLabelColor

            let row = NSStackView(views: [label, NSView(), field, unit])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = FoveaSpace.x2
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: 320).isActive = true
            return (row, field)
        }

        let (rowA, fieldA) = makeRow(for: dispA)
        let (rowB, fieldB) = makeRow(for: dispB)
        stack.addArrangedSubview(rowA)
        stack.addArrangedSubview(rowB)
        alert.accessoryView = stack
        alert.window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 5)
        alert.window.initialFirstResponder = fieldA

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            if isActive {
                controlPill?.makeKeyAndOrderFront(nil)
            }
            return
        }
        guard isActive else { return }

        func applyField(_ field: NSTextField, for disp: AlignedDisplaySnapshot) {
            let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                AppSettings.shared.setManualDiagonalInches(nil, for: disp.uuid)
            } else if let inches = Double(raw), inches >= 5.0, inches <= 120.0 {
                AppSettings.shared.setManualDiagonalInches(inches, for: disp.uuid)
            }
        }

        applyField(fieldA, for: dispA)
        applyField(fieldB, for: dispB)

        let refreshed = DisplayAlignmentEngine.captureActiveDisplays()
        let sizeByID = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.displayID, $0.physicalSizeMM) })
        func refreshSizes(_ list: inout [AlignedDisplaySnapshot]) {
            list = list.map { snap in
                guard let newSize = sizeByID[snap.displayID] else { return snap }
                return AlignedDisplaySnapshot(
                    displayID: snap.displayID,
                    uuid: snap.uuid,
                    name: snap.name,
                    spatialTag: snap.spatialTag,
                    frame: snap.frame,
                    physicalSizeMM: newSize
                )
            }
        }
        refreshSizes(&initialSnapshot)
        refreshSizes(&committedSnapshot)
        refreshSizes(&workingSnapshot)
        for idx in undoStack.indices {
            refreshSizes(&undoStack[idx])
        }
        for idx in redoStack.indices {
            refreshSizes(&redoStack[idx])
        }

        refreshEdgeVisualsInPlace()
        updateControlPillAndPosition()
        showLaserForActiveSeam(preferredAxis: lastLaserGlobalAxis, readoutText: FoveaL10n.tr("align.size_updated", default: "尺寸已更新"), snapBadge: nil)
        scheduleReadoutClear()
        controlPill?.makeKeyAndOrderFront(nil)
    }

    private func captureCursorCompensationAnchor(preferredDisplayID: CGDirectDisplayID?) -> CursorCompensationAnchor? {
        let cursorCG = cgPoint(fromAppKit: NSEvent.mouseLocation)
        let match = committedSnapshot.first { snapshot in
            cursorCG.x >= CGFloat(snapshot.frame.minX) && cursorCG.x < CGFloat(snapshot.frame.maxX) &&
            cursorCG.y >= CGFloat(snapshot.frame.minY) && cursorCG.y < CGFloat(snapshot.frame.maxY)
        } ?? preferredDisplayID.flatMap { id in committedSnapshot.first(where: { $0.displayID == id }) }

        guard let match else { return nil }
        return CursorCompensationAnchor(
            displayID: match.displayID,
            oldOriginX: match.frame.originX,
            oldOriginY: match.frame.originY,
            cursorCG: cursorCG
        )
    }

    private func compensateCursorPosition(using anchor: CursorCompensationAnchor) {
        let newBounds = CGDisplayBounds(anchor.displayID)
        guard newBounds.width > 4, newBounds.height > 4 else { return }
        let dx = newBounds.origin.x - CGFloat(anchor.oldOriginX)
        let dy = newBounds.origin.y - CGFloat(anchor.oldOriginY)
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }
        let targetX = max(newBounds.minX + 2, min(newBounds.maxX - 2, anchor.cursorCG.x + dx))
        let targetY = max(newBounds.minY + 2, min(newBounds.maxY - 2, anchor.cursorCG.y + dy))
        CGWarpMouseCursorPosition(CGPoint(x: targetX, y: targetY))
        // Avoids macOS's 250ms post-warp pointer freeze.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func commitSessionInFrame(
        _ targetDisplays: [AlignedDisplaySnapshot],
        preferredLaserAxis: Double?,
        readoutText: String?,
        snapBadge: String?,
        preferredAnchorDisplayID: CGDirectDisplayID?
    ) {
        reconcileTask?.cancel()
        reconcileTask = nil

        if !originsDiffer(committedSnapshot, targetDisplays) {
            workingSnapshot = committedSnapshot
            seams = DisplayAlignmentMath.detectSeams(in: committedSnapshot)
            refreshEdgeVisualsInPlace()
            showLaserForActiveSeam(
                preferredAxis: preferredLaserAxis ?? lastLaserGlobalAxis,
                readoutText: readoutText,
                snapBadge: snapBadge
            )
            lastPolledMouseAppKit = NSEvent.mouseLocation
            if readoutText != nil {
                scheduleReadoutClear()
            }
            return
        }

        let cursorAnchor = captureCursorCompensationAnchor(preferredDisplayID: preferredAnchorDisplayID)

        // Single synchronous transaction prevents release jitter.
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if readoutText != nil {
            clearCrossingTrail()
        }
        isApplyingOwnCommit = true
        _ = DisplayAlignmentEngine.applyArrangementSync(targetDisplays, persistence: .forSession)
        isApplyingOwnCommit = false
        if let cursorAnchor {
            compensateCursorPosition(using: cursorAnchor)
        }
        lastPolledMouseAppKit = NSEvent.mouseLocation

        let live = DisplayAlignmentEngine.captureActiveDisplays()
        guard live.count >= 2 else {
            CATransaction.commit()
            tearDownOverlaysAndState()
            return
        }
        let newSeams = DisplayAlignmentMath.detectSeams(in: live)
        let reuseInPlace = canUpdateOverlaysInPlace(for: live, newSeams: newSeams)

        committedSnapshot = live
        workingSnapshot = live
        seams = newSeams
        if activeSeamID == nil || !seams.contains(where: { $0.id == activeSeamID }) {
            activeSeamID = seams.first?.id
        }

        if reuseInPlace {
            updateOverlaysInPlace()
        } else {
            rebuildAllOverlays()
        }

        showLaserForActiveSeam(
            preferredAxis: preferredLaserAxis ?? lastLaserGlobalAxis,
            readoutText: readoutText,
            snapBadge: snapBadge
        )

        CATransaction.commit()

        if readoutText != nil {
            scheduleReadoutClear()
        }
        scheduleSafetyReconcile()
    }

    private func scheduleSafetyReconcile() {
        let token = sessionToken
        reconcileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self,
                  !Task.isCancelled,
                  self.isActive,
                  self.sessionToken == token,
                  self.dragSession == nil,
                  self.nudgeDebounceTimer == nil else {
                return
            }
            let settled = DisplayAlignmentEngine.captureActiveDisplays()
            guard settled.count >= 2 else {
                self.tearDownOverlaysAndState()
                return
            }
            guard self.originsDiffer(self.committedSnapshot, settled) else { return }

            let newSeams = DisplayAlignmentMath.detectSeams(in: settled)
            let reuseInPlace = self.canUpdateOverlaysInPlace(for: settled, newSeams: newSeams)
            self.committedSnapshot = settled
            self.workingSnapshot = settled
            self.seams = newSeams
            if self.activeSeamID == nil || !self.seams.contains(where: { $0.id == self.activeSeamID }) {
                self.activeSeamID = self.seams.first?.id
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if reuseInPlace {
                self.updateOverlaysInPlace()
            } else {
                self.rebuildAllOverlays()
            }
            self.showLaserForActiveSeam(preferredAxis: self.lastLaserGlobalAxis, readoutText: nil, snapBadge: nil)
            CATransaction.commit()
        }
    }

    private func clampAxis(_ axis: Double, into range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        let inset = span > 20 ? 4.0 : 0.0
        return max(range.lowerBound + inset, min(range.upperBound - inset, axis))
    }

    private func clampedLaserAxis(preferred: Double?, for seam: DisplaySeam) -> Double {
        if let preferred {
            return clampAxis(preferred, into: seam.passableRange)
        }
        return (seam.passableRange.lowerBound + seam.passableRange.upperBound) * 0.5
    }

    private func showLaserForActiveSeam(preferredAxis: Double?, readoutText: String?, snapBadge: String?) {
        guard let seam = activeSeam else {
            clearAllLasers()
            return
        }
        let axis = clampedLaserAxis(preferred: preferredAxis, for: seam)
        lastLaserGlobalAxis = axis
        let readoutOwner = workingSnapshot.first(where: { $0.displayID == seam.displayB && !$0.isMain })?.displayID
            ?? seam.displayA
        updateLasers(
            for: seam,
            globalAxisCoord: axis,
            emphasized: readoutText != nil,
            readoutDisplayID: readoutOwner,
            readoutText: readoutText,
            snapBadge: snapBadge,
            pointerCG: nil
        )
    }

    private func triggerCrossingTrail(for seam: DisplaySeam, globalAxis: Double) {
        crossingTrailSeamID = seam.id
        crossingTrailGlobalAxis = globalAxis
        crossingTrailTimestamp = ProcessInfo.processInfo.systemUptime
        renderCurrentCrossingTrail()

        crossingTrailTimer?.invalidate()
        crossingTrailTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickCrossingTrailFade()
            }
        }
    }

    private func tickCrossingTrailFade() {
        guard isActive else {
            crossingTrailTimer?.invalidate()
            crossingTrailTimer = nil
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - crossingTrailTimestamp
        if elapsed >= 0.85 {
            crossingTrailTimer?.invalidate()
            crossingTrailTimer = nil
            crossingTrailSeamID = nil
            crossingTrailGlobalAxis = nil
            if let seam = activeSeam {
                updateLasers(
                    for: seam,
                    globalAxisCoord: lastLaserGlobalAxis ?? ((seam.passableRange.lowerBound + seam.passableRange.upperBound) * 0.5),
                    emphasized: false,
                    readoutDisplayID: focusedDisplayID ?? seam.displayA,
                    readoutText: nil,
                    snapBadge: nil,
                    pointerCG: nil
                )
            }
            return
        }
        renderCurrentCrossingTrail()
    }

    private func renderCurrentCrossingTrail() {
        guard dragSession == nil, nudgeDebounceTimer == nil, readoutClearTimer == nil else { return }
        guard let seam = activeSeam else { return }
        let axis = lastLaserGlobalAxis ?? ((seam.passableRange.lowerBound + seam.passableRange.upperBound) * 0.5)
        updateLasers(
            for: seam,
            globalAxisCoord: axis,
            emphasized: false,
            readoutDisplayID: focusedDisplayID ?? seam.displayA,
            readoutText: nil,
            snapBadge: nil,
            pointerCG: nil
        )
    }

    private func currentCrossingTrailAlpha(for seam: DisplaySeam) -> CGFloat {
        guard crossingTrailSeamID == seam.id, crossingTrailGlobalAxis != nil else { return 0 }
        let elapsed = ProcessInfo.processInfo.systemUptime - crossingTrailTimestamp
        if elapsed >= 0.85 { return 0 }
        let progress = max(0, (elapsed - 0.18) / 0.67)
        return CGFloat(max(0, 1.0 - progress))
    }

    private func updateLasers(
        for seam: DisplaySeam,
        globalAxisCoord: Double,
        emphasized: Bool,
        readoutDisplayID: CGDirectDisplayID,
        readoutText: String?,
        snapBadge: String?,
        pointerCG: CGPoint?,
        isPendingCommit: Bool = false
    ) {
        let workingByID = Dictionary(uniqueKeysWithValues: workingSnapshot.map { ($0.displayID, $0) })
        let committedByID = Dictionary(uniqueKeysWithValues: committedSnapshot.map { ($0.displayID, $0) })
        let trailAlpha = currentCrossingTrailAlpha(for: seam)

        for (displayID, entry) in laserOverlays {
            guard seam.contains(displayID),
                  let edge = seam.edge(for: displayID),
                  let disp = workingByID[displayID] else {
                entry.view.update(state: nil)
                continue
            }

            let dispOriginAxis = Double(seam.isVerticalSeam ? disp.frame.minY : disp.frame.minX)
            let localCoord = CGFloat(globalAxisCoord - dispOriginAxis)
            let trailCoord: CGFloat? = (trailAlpha > 0.01 && crossingTrailGlobalAxis != nil)
                ? CGFloat(crossingTrailGlobalAxis! - dispOriginAxis)
                : nil

            let showReadout = (displayID == readoutDisplayID) ? readoutText : nil
            let showSnap = (displayID == readoutDisplayID) ? snapBadge : nil
            var anchor: CGPoint?
            if let pointerCG, displayID == readoutDisplayID, let committed = committedByID[displayID] {
                let localX = pointerCG.x - CGFloat(committed.frame.minX)
                let localY = pointerCG.y - CGFloat(committed.frame.minY)
                if seam.isVerticalSeam {
                    let xOffset: CGFloat = (edge == .left) ? 104 : -104
                    anchor = CGPoint(x: localX + xOffset, y: localY - 26)
                } else {
                    let yOffset: CGFloat = (edge == .top) ? 48 : -48
                    anchor = CGPoint(x: localX, y: localY + yOffset)
                }
            }

            entry.view.update(
                state: AlignmentLaserState(
                    isHorizontalLine: seam.isVerticalSeam,
                    localCoordinate: localCoord,
                    seamEdge: edge,
                    emphasized: emphasized,
                    readoutText: showReadout,
                    snapBadge: showSnap,
                    readoutAnchor: anchor,
                    isPendingCommit: isPendingCommit,
                    crossingTrailCoord: trailCoord,
                    crossingTrailAlpha: trailAlpha
                )
            )
        }
    }

    private func clearAllLasers() {
        for entry in laserOverlays.values {
            entry.view.update(state: nil)
        }
    }

    private func scheduleReadoutClear() {
        readoutClearTimer?.invalidate()
        readoutClearTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive, self.dragSession == nil, self.nudgeDebounceTimer == nil else { return }
                self.showLaserForActiveSeam(preferredAxis: self.lastLaserGlobalAxis, readoutText: nil, snapBadge: nil)
            }
        }
    }

    private func formatDelta(points: Double, mm: Double) -> String {
        let ptInt = Int(points.rounded())
        let ptSign = ptInt > 0 ? "+" : ""
        let safeMM = abs(mm) < 0.05 ? 0.0 : mm
        let mmSign = safeMM > 0 ? "+" : ""
        return String(format: "%@%d pt · %@%.1f mm", ptSign, ptInt, mmSign, safeMM)
    }
}
