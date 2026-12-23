import AppKit
import CoreGraphics
import TemotoCore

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

    private(set) var isActive = false

    private var initialSnapshot: [AlignedDisplaySnapshot] = []
    private var committedSnapshot: [AlignedDisplaySnapshot] = []
    private var workingSnapshot: [AlignedDisplaySnapshot] = []
    private var seams: [DisplaySeam] = []
    private var activeSeamID: String?

    private var edgeOverlays: [EdgeKey: (panel: AlignmentOverlayPanel, view: AlignmentEdgeOverlayView)] = [:]
    private var laserOverlays: [CGDirectDisplayID: (panel: AlignmentOverlayPanel, view: AlignmentLaserGuideView)] = [:]
    private var controlPill: AlignmentControlPillPanel?

    private var dragSession: ActiveDragSession?
    private var localKeyMonitor: Any?
    private var readoutClearTimer: Timer?
    private var isApplying = false
    private var sessionToken = UUID()
    private var pendingCommitTask: Task<Void, Never>?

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
                    displayName: "需要至少 2 台显示器才能进行屏幕对齐校准",
                    value: 0,
                    subtitle: ""
                )
            )
            return
        }

        isActive = true
        sessionToken = UUID()
        isApplying = false
        initialSnapshot = displays
        committedSnapshot = displays
        workingSnapshot = displays
        seams = DisplayAlignmentMath.detectSeams(in: displays)
        activeSeamID = seams.first?.id

        rebuildAllOverlays()
        showCenteredLaserForActiveSeam(readoutText: nil, snapBadge: nil)
        installKeyboardMonitor()

        NSApp.activate(ignoringOtherApps: true)
        controlPill?.makeKeyAndOrderFront(nil)
    }

    func finish() {
        guard isActive else { return }
        let inFlight = pendingCommitTask
        tearDownOverlaysAndState()
        if let inFlight {
            Task { @MainActor in
                await inFlight.value
                DisplayManager.shared.refreshDisplays()
            }
        } else {
            DisplayManager.shared.refreshDisplays()
        }
    }

    func cancelAndRestore() {
        guard isActive else { return }
        let shouldRestore = hasModifications
        let snapshotToRestore = initialSnapshot
        let inFlight = pendingCommitTask
        tearDownOverlaysAndState()

        if shouldRestore {
            Task { @MainActor in
                await inFlight?.value
                _ = await DisplayAlignmentEngine.applyArrangement(snapshotToRestore, persistence: .permanently)
                DisplayManager.shared.refreshDisplays()
            }
        }
    }

    func cancelIfActive() {
        guard isActive else { return }
        let shouldRestore = hasModifications
        let snapshotToRestore = initialSnapshot
        tearDownOverlaysAndState()

        if shouldRestore {
            applyArrangementSynchronouslyForTermination(snapshotToRestore)
        }
    }

    private var hasModifications: Bool {
        guard initialSnapshot.count == workingSnapshot.count else { return true }
        let initialByID = Dictionary(uniqueKeysWithValues: initialSnapshot.map { ($0.displayID, $0.frame) })
        for item in workingSnapshot {
            guard let orig = initialByID[item.displayID],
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

    private func tearDownOverlaysAndState() {
        isActive = false
        sessionToken = UUID()
        isApplying = false
        pendingCommitTask?.cancel()
        pendingCommitTask = nil
        dragSession = nil
        readoutClearTimer?.invalidate()
        readoutClearTimer = nil

        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }

        for entry in edgeOverlays.values {
            entry.panel.orderOut(nil)
        }
        edgeOverlays.removeAll()

        for entry in laserOverlays.values {
            entry.panel.orderOut(nil)
        }
        laserOverlays.removeAll()

        controlPill?.orderOut(nil)
        controlPill = nil

        initialSnapshot = []
        committedSnapshot = []
        workingSnapshot = []
        seams = []
        activeSeamID = nil
    }

    private func rebuildAllOverlays() {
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

            let laserPanel = AlignmentOverlayPanel(contentRect: screenRect, interactive: false, levelOffset: 1)
            let laserView = AlignmentLaserGuideView(frame: NSRect(origin: .zero, size: screenRect.size))
            laserPanel.contentView = laserView
            laserPanel.orderFrontRegardless()
            laserOverlays[committed.displayID] = (laserPanel, laserView)

            for edge in AlignmentEdge.allCases {
                let segments = passableSegments(for: displayState, edge: edge)
                let isInteractive = !segments.isEmpty
                let stripRect = edgeStripRect(in: screenRect, edge: edge, interactive: isInteractive)
                let edgePanel = AlignmentOverlayPanel(contentRect: stripRect, interactive: isInteractive, levelOffset: 0)
                let edgeView = AlignmentEdgeOverlayView(
                    frame: NSRect(origin: .zero, size: stripRect.size),
                    display: displayState,
                    edge: edge
                )
                edgeView.onSeamDragBegan = { [weak self] dispID, seamID, mouseLoc in
                    self?.handleDragBegan(displayID: dispID, seamID: seamID, startMouseAppKit: mouseLoc)
                }
                edgeView.onSeamDragChanged = { [weak self] dispID, seamID, mouseLoc, optionHeld in
                    self?.handleDragChanged(displayID: dispID, seamID: seamID, currentMouseAppKit: mouseLoc, optionHeld: optionHeld)
                }
                edgeView.onSeamDragEnded = { [weak self] _, _ in
                    self?.handleDragEnded()
                }
                edgeView.update(display: displayState, passableSegments: segments)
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
                onReset: { [weak self] in
                    self?.performResetToInitial()
                },
                onFinish: { [weak self] in
                    self?.finish()
                }
            )
            controlPill = AlignmentControlPillPanel(actions: pillActions)
        }

        updateControlPillAndPosition()
        controlPill?.orderFrontRegardless()
    }

    private func refreshEdgeVisualsInPlace() {
        let workingByID = Dictionary(uniqueKeysWithValues: workingSnapshot.map { ($0.displayID, $0) })
        for (key, entry) in edgeOverlays {
            guard let displayState = workingByID[key.displayID] else { continue }
            let segments = passableSegments(for: displayState, edge: key.edge)
            entry.view.update(display: displayState, passableSegments: segments)
        }
        controlPill?.update(
            seams: seams,
            activeSeam: activeSeam,
            displays: workingSnapshot,
            canReset: hasModifications
        )
    }

    private func updateControlPillAndPosition() {
        guard let pill = controlPill else { return }
        pill.update(
            seams: seams,
            activeSeam: activeSeam,
            displays: workingSnapshot,
            canReset: hasModifications
        )

        let targetDisplay = anchorDisplayForControlPill()
        guard let targetDisplay else { return }
        let screenRect = appKitRect(fromCG: targetDisplay.frame)
        let bottomHasSeam = seams.contains { $0.edge(for: targetDisplay.displayID) == .bottom }
        pill.positionAtBottomCenter(of: screenRect, bottomEdgeHasSeam: bottomHasSeam)
    }

    private func anchorDisplayForControlPill() -> AlignedDisplaySnapshot? {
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
                        isActive: seam.id == activeSeam?.id
                    )
                )
            }
        }
        return result
    }

    private func handleDragBegan(displayID: CGDirectDisplayID, seamID: String, startMouseAppKit: NSPoint) {
        guard !isApplying, let seam = seams.first(where: { $0.id == seamID }),
              let partnerID = seam.partner(of: displayID),
              let partnerSnapshot = workingSnapshot.first(where: { $0.displayID == partnerID }) else {
            return
        }

        readoutClearTimer?.invalidate()
        activeSeamID = seam.id
        let startCG = cgPoint(fromAppKit: startMouseAppKit)
        let pointerAxis = seam.isVerticalSeam ? Double(startCG.y) : Double(startCG.x)
        let partnerMin = Double(seam.isVerticalSeam ? partnerSnapshot.frame.minY : partnerSnapshot.frame.minX)

        dragSession = ActiveDragSession(
            draggingDisplayID: displayID,
            seam: seam,
            originSnapshot: workingSnapshot,
            startMouseCG: startCG,
            partnerDisplayID: partnerID,
            anchorPartnerLocalCoord: pointerAxis - partnerMin
        )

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
        guard let session = dragSession, session.seam.id == seamID else { return }

        let currentCG = cgPoint(fromAppKit: currentMouseAppKit)
        let rawAxisDelta = session.seam.isVerticalSeam
            ? Double(currentCG.y - session.startMouseCG.y)
            : Double(currentCG.x - session.startMouseCG.x)

        // Negate pointer delta so the dragged display's optical ticks and laser move 1:1 with the hand.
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

    private func handleDragEnded() {
        guard dragSession != nil else { return }
        dragSession = nil
        let target = workingSnapshot
        commitAndResnapshot(target, readoutText: nil, snapBadge: nil)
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
        switch event.keyCode {
        case 53: // Escape
            cancelAndRestore()
            return true
        case 36, 76: // Return / Enter
            finish()
            return true
        case 126, 125, 123, 124: // Up, Down, Left, Right
            handleArrowNudge(keyCode: event.keyCode, modifiers: event.modifierFlags)
            return true
        default:
            return false
        }
    }

    private func handleArrowNudge(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard !isApplying, let seam = activeSeam else { return }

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

        let preview = DisplayAlignmentMath.previewDrag(
            draggingDisplayID: targetDisplayID,
            along: seam,
            deltaPoints: signedDelta,
            snapEnabled: false,
            in: workingSnapshot
        )
        let readout = formatDelta(points: preview.appliedDeltaPoints, mm: preview.appliedDeltaMM)
        commitAndResnapshot(preview.displays, readoutText: readout, snapBadge: nil)
    }

    private func selectSeam(id: String) {
        guard seams.contains(where: { $0.id == id }) else { return }
        activeSeamID = id
        refreshEdgeVisualsInPlace()
        updateControlPillAndPosition()
        showCenteredLaserForActiveSeam(readoutText: nil, snapBadge: nil)
    }

    private func performQuickAlign(_ mode: QuickAlignMode) {
        guard !isApplying, let seam = activeSeam else { return }
        let updated = DisplayAlignmentMath.quickAlign(seam: seam, mode: mode, in: workingSnapshot)
        let label: String
        switch mode {
        case .leading: label = seam.isVerticalSeam ? "顶对齐" : "左对齐"
        case .center: label = "居中对齐"
        case .trailing: label = seam.isVerticalSeam ? "底对齐" : "右对齐"
        }
        commitAndResnapshot(updated, readoutText: label, snapBadge: nil)
    }

    private func performSwapSides() {
        guard !isApplying, let seam = activeSeam else { return }
        let updated = DisplayAlignmentMath.swapSides(seam: seam, in: workingSnapshot)
        commitAndResnapshot(updated, readoutText: "已互换位置", snapBadge: nil)
    }

    private func performResetToInitial() {
        guard !isApplying, hasModifications else { return }
        commitAndResnapshot(initialSnapshot, readoutText: "已还原初始排列", snapBadge: nil)
    }

    private func commitAndResnapshot(
        _ targetDisplays: [AlignedDisplaySnapshot],
        readoutText: String?,
        snapBadge: String?
    ) {
        let token = sessionToken
        isApplying = true
        workingSnapshot = targetDisplays
        seams = DisplayAlignmentMath.detectSeams(in: workingSnapshot)

        pendingCommitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await DisplayAlignmentEngine.applyArrangement(targetDisplays, persistence: .permanently)
            guard !Task.isCancelled, self.isActive, self.sessionToken == token else { return }
            // Short settle wait so CoreGraphics and NSScreen frames reflect the committed origins.
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled, self.isActive, self.sessionToken == token else { return }

            let live = DisplayAlignmentEngine.captureActiveDisplays()
            self.committedSnapshot = live
            self.workingSnapshot = live
            self.seams = DisplayAlignmentMath.detectSeams(in: live)
            if self.activeSeamID == nil || !self.seams.contains(where: { $0.id == self.activeSeamID }) {
                self.activeSeamID = self.seams.first?.id
            }
            self.pendingCommitTask = nil
            self.isApplying = false

            self.rebuildAllOverlays()
            self.showCenteredLaserForActiveSeam(readoutText: readoutText, snapBadge: snapBadge)
            self.controlPill?.makeKeyAndOrderFront(nil)

            if readoutText != nil {
                self.scheduleReadoutClear()
            }
        }
    }

    private func showCenteredLaserForActiveSeam(readoutText: String?, snapBadge: String?) {
        guard let seam = activeSeam else {
            clearAllLasers()
            return
        }
        let midAxis = (seam.passableRange.lowerBound + seam.passableRange.upperBound) * 0.5
        let readoutOwner = workingSnapshot.first(where: { $0.displayID == seam.displayB && !$0.isMain })?.displayID
            ?? seam.displayA
        updateLasers(
            for: seam,
            globalAxisCoord: midAxis,
            emphasized: readoutText != nil,
            readoutDisplayID: readoutOwner,
            readoutText: readoutText,
            snapBadge: snapBadge,
            pointerCG: nil
        )
    }

    private func updateLasers(
        for seam: DisplaySeam,
        globalAxisCoord: Double,
        emphasized: Bool,
        readoutDisplayID: CGDirectDisplayID,
        readoutText: String?,
        snapBadge: String?,
        pointerCG: CGPoint?
    ) {
        let workingByID = Dictionary(uniqueKeysWithValues: workingSnapshot.map { ($0.displayID, $0) })
        let committedByID = Dictionary(uniqueKeysWithValues: committedSnapshot.map { ($0.displayID, $0) })

        for (displayID, entry) in laserOverlays {
            guard seam.contains(displayID),
                  let edge = seam.edge(for: displayID),
                  let disp = workingByID[displayID] else {
                entry.view.update(state: nil)
                continue
            }

            let dispOriginAxis = Double(seam.isVerticalSeam ? disp.frame.minY : disp.frame.minX)
            let localCoord = CGFloat(globalAxisCoord - dispOriginAxis)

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
                    readoutAnchor: anchor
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
                guard let self, self.isActive, self.dragSession == nil else { return }
                self.showCenteredLaserForActiveSeam(readoutText: nil, snapBadge: nil)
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

    private func applyArrangementSynchronouslyForTermination(_ displays: [AlignedDisplaySnapshot]) {
        guard !displays.isEmpty else { return }
        let ordered = displays.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.displayID < rhs.displayID
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else { return }
        for item in ordered {
            if CGConfigureDisplayOrigin(cfg, item.displayID, item.frame.originX, item.frame.originY) != .success {
                CGCancelDisplayConfiguration(cfg)
                return
            }
        }
        _ = CGCompleteDisplayConfiguration(cfg, .permanently)
    }
}
