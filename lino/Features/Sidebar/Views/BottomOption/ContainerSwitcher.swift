import AppKit
import SwiftData
import SwiftUI

private final class ContainerSwitcherController: ObservableObject {
    weak var targetWindow: NSWindow?
    weak var switcherView: NSView?
    var onScroll: ((NSEvent) -> NSEvent?)?
    private var monitor: Any?
    private var edgeScrollTimer: Timer?
    private var edgeScrollDirection: CGFloat = 0
    private var onEdgeScrollTick: ((CGFloat) -> Void)?
    private var hoverExitWorkItem: DispatchWorkItem?

    func startScrollMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let onScroll = self.onScroll else { return event }
            return onScroll(event)
        }
    }

    func stopScrollMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    func updateEdgeScroll(direction: CGFloat, onTick: @escaping (CGFloat) -> Void) {
        onEdgeScrollTick = onTick
        guard direction != 0 else {
            stopEdgeScroll()
            return
        }
        edgeScrollDirection = direction
        guard edgeScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self, self.edgeScrollDirection != 0 else { return }
            self.onEdgeScrollTick?(self.edgeScrollDirection)
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeScrollTimer = timer
    }

    func stopEdgeScroll() {
        edgeScrollTimer?.invalidate()
        edgeScrollTimer = nil
        edgeScrollDirection = 0
        onEdgeScrollTick = nil
    }

    func scheduleHoverExit(delay: TimeInterval = 0.055, action: @escaping () -> Void) {
        hoverExitWorkItem?.cancel()
        let item = DispatchWorkItem(block: action)
        hoverExitWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancelHoverExit() {
        hoverExitWorkItem?.cancel()
        hoverExitWorkItem = nil
    }

    func stopAll() {
        cancelHoverExit()
        stopScrollMonitor()
        stopEdgeScroll()
        onScroll = nil
    }

    deinit {
        stopAll()
    }
}

struct ContainerSwitcher: View {
    var allowsReordering: Bool = true
    let onContainerSelected: (TabContainer) -> Void

    @Environment(\.windowServices) private var windowServices

    static func openTabCount(in container: TabContainer) -> Int {
        ContainerSwitcherBody.openTabCount(in: container)
    }

    static func analyticalContentWidth(count: Int) -> CGFloat {
        ContainerSwitcherBody.analyticalContentWidth(count: count)
    }

    static func analyticalSlotFrame(at index: Int) -> CGRect {
        ContainerSwitcherBody.analyticalSlotFrame(at: index)
    }

    static func visibleSlotIndices(
        totalCount: Int,
        viewportWidth: CGFloat,
        scrollOffset: CGFloat,
        overscan: Int = 6
    ) -> Range<Int> {
        ContainerSwitcherBody.visibleSlotIndices(
            totalCount: totalCount,
            viewportWidth: viewportWidth,
            scrollOffset: scrollOffset,
            overscan: overscan
        )
    }

    static func targetReorderDestination(
        draggedID: UUID,
        orderedIDs: [UUID],
        slotFrames: [UUID: CGRect],
        desiredCenterX: CGFloat
    ) -> UUID? {
        ContainerSwitcherBody.targetReorderDestination(
            draggedID: draggedID,
            orderedIDs: orderedIDs,
            slotFrames: slotFrames,
            desiredCenterX: desiredCenterX
        )
    }

    static func shouldConsumeScrollEvent(
        eventWindow: NSWindow?,
        ownerWindow: NSWindow?,
        hasWindowServices: Bool
    ) -> Bool {
        ContainerSwitcherBody.shouldConsumeScrollEvent(
            eventWindow: eventWindow,
            ownerWindow: ownerWindow,
            hasWindowServices: hasWindowServices
        )
    }

    var body: some View {
        if let services = windowServices {
            IsolatedContainerSwitcherWrapper(
                allowsReordering: allowsReordering,
                services: services,
                onContainerSelected: onContainerSelected
            )
        } else {
            StandaloneContainerSwitcherWrapper(
                allowsReordering: allowsReordering,
                onContainerSelected: onContainerSelected
            )
        }
    }
}

/// Production Space switcher: subscribes ONLY to `activeContainer?.id` (never `activeTab`) so
/// tab switches never re-evaluate the Space switcher's nested `GeometryReader`s or `PreferenceKey`s.
private struct IsolatedContainerSwitcherWrapper: View {
    let allowsReordering: Bool
    let services: WindowServicesHost
    let onContainerSelected: (TabContainer) -> Void

    @State private var activeContainerID: UUID?
    @State private var rawContainers: [TabContainer]

    init(
        allowsReordering: Bool,
        services: WindowServicesHost,
        onContainerSelected: @escaping (TabContainer) -> Void
    ) {
        self.allowsReordering = allowsReordering
        self.services = services
        self.onContainerSelected = onContainerSelected
        _activeContainerID = State(initialValue: services.tabManager.activeContainer?.id)
        _rawContainers = State(initialValue: services.tabManager.orderedContainers)
    }

    var body: some View {
        ContainerSwitcherBody(
            allowsReordering: allowsReordering,
            tabManager: services.tabManager,
            resolveDialogManager: { services.dialogManager },
            activeContainerID: activeContainerID,
            rawContainers: rawContainers,
            onContainerSelected: onContainerSelected
        )
        .onReceive(services.tabManager.$activeContainer.map(\.?.id).removeDuplicates()) { nextID in
            if activeContainerID != nextID {
                activeContainerID = nextID
            }
        }
        .onReceive(services.tabManager.$orderedContainers) { nextContainers in
            rawContainers = nextContainers
        }
    }
}

private struct StandaloneContainerSwitcherWrapper: View {
    let allowsReordering: Bool
    let onContainerSelected: (TabContainer) -> Void

    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var dialogManager: DialogManager

    var body: some View {
        ContainerSwitcherBody(
            allowsReordering: allowsReordering,
            tabManager: tabManager,
            resolveDialogManager: { self.dialogManager },
            activeContainerID: tabManager.activeContainer?.id,
            rawContainers: tabManager.orderedContainers,
            onContainerSelected: onContainerSelected
        )
    }
}

private struct ContainerSwitcherBody: View {
    private enum DragMode: Equatable {
        case none
        case scrolling
        case reordering(UUID)
        case ignored
    }

    private static let coordinateSpaceName = "ContainerSwitcherViewport"
    private static let tooltipFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let dragActivationThreshold: CGFloat = 4
    private static let itemSpacing: CGFloat = 2
    private static let virtualizationThreshold = 24
    private static let virtualizationOverscan = 6
    private static let edgeAutoScrollInset: CGFloat = 20
    private static let edgeAutoScrollStep: CGFloat = 4

    private static var slotSize: CGFloat {
        ContainerConstants.UI.normalButtonWidth
    }

    private static var slotStride: CGFloat {
        slotSize + itemSpacing
    }

    static func analyticalContentWidth(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * slotSize + CGFloat(count - 1) * itemSpacing
    }

    static func analyticalSlotFrame(at index: Int) -> CGRect {
        CGRect(x: CGFloat(index) * slotStride, y: 0, width: slotSize, height: slotSize)
    }

    static func visibleSlotIndices(
        totalCount: Int,
        viewportWidth: CGFloat,
        scrollOffset: CGFloat,
        overscan: Int = virtualizationOverscan
    ) -> Range<Int> {
        guard totalCount > 0 else { return 0..<0 }
        if totalCount <= virtualizationThreshold || viewportWidth <= 0 {
            return 0..<totalCount
        }
        let stride = max(1, slotStride)
        let clampedOffset = max(0, scrollOffset)
        let first = max(0, min(totalCount - 1, Int(floor(clampedOffset / stride)) - overscan))
        let last = max(first, min(totalCount - 1, Int(ceil((clampedOffset + viewportWidth) / stride)) + overscan))
        return first..<(last + 1)
    }

    var allowsReordering: Bool = true
    let tabManager: TabManager
    let resolveDialogManager: () -> DialogManager
    let activeContainerID: UUID?
    let rawContainers: [TabContainer]
    let onContainerSelected: (TabContainer) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.window) private var window: NSWindow?
    @Environment(\.windowServices) private var windowServices
    @EnvironmentObject var privacyMode: PrivacyMode

    @State private var spaceOrder: [UUID] = SettingsStore.shared.spaceOrder
    @State private var draftSpaceOrder: [UUID]?
    @State private var hoveredContainer: UUID?
    @State private var isSwitcherHovered = false
    @State private var viewportWidth: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0
    @State private var pendingRevealContainerID: UUID?
    @State private var userScrolledAwayFromActive = false

    @State private var dragMode: DragMode = .none
    @State private var scrollDragStartOffset: CGFloat = 0
    @State private var dragPointerX: CGFloat?
    @State private var dragPointerOffsetFromCenter: CGFloat = 0
    @GestureState private var isGestureActive = false
    @StateObject private var controller = ContainerSwitcherController()

    private var effectiveSpaceOrder: [UUID] {
        draftSpaceOrder ?? spaceOrder
    }

    private var contentWidth: CGFloat {
        Self.analyticalContentWidth(count: rawContainers.count)
    }

    private var maxScrollOffset: CGFloat {
        max(0, contentWidth - viewportWidth)
    }

    private var canScroll: Bool {
        maxScrollOffset > 0.5
    }

    private var contentOriginX: CGFloat {
        contentOriginX(for: viewportWidth)
    }

    private func contentOriginX(for width: CGFloat) -> CGFloat {
        canScroll ? -scrollOffset : max(0, (width - contentWidth) / 2)
    }

    private func viewportFrame(for containerID: UUID, in orderedContainers: [TabContainer]) -> CGRect? {
        guard let idx = orderedContainers.firstIndex(where: { $0.id == containerID }) else { return nil }
        return Self.analyticalSlotFrame(at: idx).offsetBy(dx: contentOriginX, dy: 0)
    }

    private func renderedIndices(for orderedContainers: [TabContainer], viewportWidth: CGFloat) -> [Int] {
        let range = Self.visibleSlotIndices(
            totalCount: orderedContainers.count,
            viewportWidth: viewportWidth,
            scrollOffset: scrollOffset
        )
        var indices = Array(range)
        if case .reordering(let draggedID) = dragMode,
           let draggedIdx = orderedContainers.firstIndex(where: { $0.id == draggedID }),
           !range.contains(draggedIdx)
        {
            indices.append(draggedIdx)
        }
        return indices
    }

    var body: some View {
        let orderedContainers = SettingsStore.sortedContainers(rawContainers, order: effectiveSpaceOrder)
        let totalContentWidth = Self.analyticalContentWidth(count: orderedContainers.count)

        GeometryReader { geometry in
            let currentViewportWidth = geometry.size.width
            let activeIndices = renderedIndices(for: orderedContainers, viewportWidth: currentViewportWidth)

            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    ForEach(activeIndices, id: \.self) { idx in
                        let container = orderedContainers[idx]
                        containerButton(for: container, index: idx, orderedContainers: orderedContainers)
                            .offset(x: CGFloat(idx) * Self.slotStride)
                    }
                }
                .frame(width: totalContentWidth, height: Self.slotSize, alignment: .leading)
                .offset(x: contentOriginX(for: currentViewportWidth))
            }
            .frame(width: currentViewportWidth, height: Self.slotSize, alignment: .leading)
            .clipped()
            .mask(scrollEdgeMask)
            .contentShape(Rectangle())
            .gesture(backgroundScrollGesture)
            .coordinateSpace(name: Self.coordinateSpaceName)
            .onAppear {
                viewportWidth = currentViewportWidth
                controller.targetWindow = windowServices?.window ?? window
                userScrolledAwayFromActive = false
                pendingRevealContainerID = activeContainerID
                flushPendingReveal(in: orderedContainers, animated: false)
            }
            .onChange(of: currentViewportWidth) { _, newWidth in
                viewportWidth = newWidth
                clampScrollOffset()
                requestRevealActiveIfTracking(in: orderedContainers, animated: false)
            }
            .onChange(of: orderedContainers.count) { _, _ in
                clampScrollOffset()
                requestRevealActiveIfTracking(in: orderedContainers, animated: false)
            }
            .onChange(of: window) { _, newWindow in
                controller.targetWindow = windowServices?.window ?? newWindow
            }
            .onDisappear {
                controller.stopAll()
            }
        }
        .frame(height: Self.slotSize)
        .background(
            ContainerSwitcherAnchorView { view in
                controller.switcherView = view
            }
        )
        .onHover { hovering in
            isSwitcherHovered = hovering
            if hovering {
                // Attach the scroll-wheel monitor only while hovering the Space bar so webpage
                // scrolling never routes 60-120 Hz wheel events through a Swift local monitor.
                installScrollWheelMonitor()
            } else {
                controller.stopScrollMonitor()
                controller.cancelHoverExit()
                withAnimation(.easeOut(duration: 0.12)) {
                    hoveredContainer = nil
                }
            }
        }
        .onChange(of: activeContainerID) { _, activeID in
            userScrolledAwayFromActive = false
            pendingRevealContainerID = activeID
            flushPendingReveal(in: orderedContainers, animated: true)
        }
        .onChange(of: isGestureActive) { wasActive, isActive in
            if wasActive, !isActive, dragMode != .none {
                cancelActiveDrag()
            }
        }
        .onReceive(SettingsStore.shared.$spaceOrder.removeDuplicates()) { nextOrder in
            if spaceOrder != nextOrder {
                spaceOrder = nextOrder
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            controller.stopScrollMonitor()
            controller.cancelHoverExit()
            isSwitcherHovered = false
            hoveredContainer = nil
            if dragMode != .none {
                cancelActiveDrag()
            }
        }
        .overlay(alignment: .topLeading) {
            hoverTooltipOverlay(orderedContainers: orderedContainers)
        }
    }

    // MARK: - Container Button

    @ViewBuilder
    private func containerButton(
        for container: TabContainer,
        index: Int,
        orderedContainers: [TabContainer]
    ) -> some View {
        let isActive = activeContainerID == container.id
        let isHovered = hoveredContainer == container.id && dragMode == .none
        let isDraggingThis = dragMode == .reordering(container.id)
        let fontSize: CGFloat = container.emoji == ContainerConstants.defaultEmoji ? 24 : 12
        let dragOffsetX = visualDragOffsetX(for: container.id, index: index)

        ZStack {
            Text(container.emoji)
                .font(.system(size: fontSize))
                .foregroundColor(container.emoji == ContainerConstants.defaultEmoji ? .primary : .secondary)
                .frame(
                    width: Self.slotSize,
                    height: Self.slotSize
                )
                .grayscale(!isActive && !isHovered && !isDraggingThis ? 0.5 : 0)
                .opacity(isDraggingThis ? 0.95 : (!isActive ? 0.55 : 1))
                .background(
                    isDraggingThis
                        ? theme.invertedSolidWindowBackgroundColor.opacity(0.22)
                        : isActive
                        ? theme.invertedSolidWindowBackgroundColor.opacity(0.15)
                        : isHovered
                        ? theme.invertedSolidWindowBackgroundColor.opacity(0.1)
                        : .clear
                )
                .cornerRadius(8)
                .shadow(
                    color: isDraggingThis ? Color.black.opacity(0.16) : .clear,
                    radius: isDraggingThis ? 4 : 0,
                    y: isDraggingThis ? 2 : 0
                )
                .scaleEffect(isDraggingThis ? 1.05 : 1.0)
                .offset(x: dragOffsetX)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .zIndex(isDraggingThis ? 10 : 0)
        .animation(.easeOut(duration: 0.15), value: isActive || isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(container.name)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            onContainerSelected(container)
        }
        .onHover { isHovering in
            guard dragMode == .none else { return }
            if isHovering {
                controller.cancelHoverExit()
                let isSwitchingBetweenItems = hoveredContainer != nil && hoveredContainer != container.id
                withAnimation(
                    isSwitchingBetweenItems
                        ? .spring(response: 0.20, dampingFraction: 0.88)
                        : .easeOut(duration: 0.14)
                ) {
                    hoveredContainer = container.id
                }
            } else if hoveredContainer == container.id {
                // Brief grace period bridges the 2pt gap between icons so the tooltip glides smoothly instead of flickering.
                controller.scheduleHoverExit {
                    guard hoveredContainer == container.id else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        hoveredContainer = nil
                    }
                }
            }
        }
        .highPriorityGesture(itemInteractionGesture(for: container, orderedContainers: orderedContainers))
        .contextMenu {
            if !privacyMode.isPrivate {
                Button("Edit Container") {
                    let dialogManager = resolveDialogManager()
                    dialogManager.show { id in
                        EditContainerModal(
                            container: container,
                            dismiss: { dialogManager.dismiss(id: id) }
                        )
                        .environmentObject(tabManager)
                    }
                }
                Button("Duplicate Space") {
                    _ = tabManager.duplicateContainer(container)
                }
                Button("New Ephemeral Space") {
                    _ = tabManager.createContainer(name: L10n.string("Ephemeral"), emoji: "🕶️", isEphemeral: true)
                }
                Divider()
                Button("Delete Container") {
                    resolveDialogManager().confirm(
                        title: L10n.format("Delete \"%@\"?", container.name),
                        message: L10n.string("All tabs and history in this space will be permanently removed."),
                        icon: .spaceCards,
                        confirmLabel: L10n.string("Delete"),
                        variant: .destructive
                    ) {
                        tabManager.deleteContainer(container)
                    }
                }
                .disabled(orderedContainers.count == 1) // disabled to avoid crashes
            }
        }
    }

    // MARK: - Hover Tooltip

    @ViewBuilder
    private func hoverTooltipOverlay(orderedContainers: [TabContainer]) -> some View {
        if dragMode == .none,
           let hoveredID = hoveredContainer,
           let hoveredIdx = orderedContainers.firstIndex(where: { $0.id == hoveredID })
        {
            let container = orderedContainers[hoveredIdx]
            let frame = Self.analyticalSlotFrame(at: hoveredIdx).offsetBy(dx: contentOriginX, dy: 0)
            if !container.name.isEmpty {
            let maxPillWidth = max(64, viewportWidth)
            let textWidth = ceil((container.name as NSString).size(withAttributes: [.font: Self.tooltipFont]).width)
            let pillWidth = min(maxPillWidth, max(32, textWidth + 18))
            let desiredX = frame.midX - pillWidth / 2
            let clampedX = min(max(0, desiredX), max(0, viewportWidth - pillWidth))
            let isDark = theme.colorScheme == .dark

            ZStack {
                Text(container.name)
                    .id(hoveredID)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 9)
                    .transition(.opacity)
            }
            .frame(width: pillWidth, height: 22)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isDark
                            ? Color(white: 0.22, opacity: 0.94)
                            : Color(white: 0.14, opacity: 0.88)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(isDark ? 0.14 : 0.12),
                        lineWidth: 0.5
                    )
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.34 : 0.16),
                radius: 8,
                x: 0,
                y: 3
            )
            .offset(x: clampedX, y: -28)
            .animation(.spring(response: 0.20, dampingFraction: 0.88), value: clampedX)
            .animation(.spring(response: 0.20, dampingFraction: 0.88), value: pillWidth)
            .allowsHitTesting(false)
            .transition(
                .asymmetric(
                    insertion: .opacity
                        .combined(with: .scale(scale: 0.92, anchor: .bottom))
                        .combined(with: .offset(y: 3)),
                    removal: .opacity
                        .combined(with: .offset(y: 2))
                )
            )
            }
        }
    }

    // MARK: - Scroll Edge Mask

    @ViewBuilder
    private var scrollEdgeMask: some View {
        if canScroll {
            let showLeftFade = scrollOffset > 1
            let showRightFade = scrollOffset < maxScrollOffset - 1
            HStack(spacing: 0) {
                if showLeftFade {
                    LinearGradient(
                        colors: [.clear, .black],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 12)
                }
                Color.black
                if showRightFade {
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 12)
                }
            }
        } else {
            Rectangle()
        }
    }

    // MARK: - Gestures

    private func itemInteractionGesture(
        for container: TabContainer,
        orderedContainers: [TabContainer]
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
            .updating($isGestureActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                handleItemDragChanged(value, for: container, orderedContainers: orderedContainers)
            }
            .onEnded { value in
                handleItemDragEnded(value, for: container)
            }
    }

    private var backgroundScrollGesture: some Gesture {
        DragGesture(minimumDistance: Self.dragActivationThreshold, coordinateSpace: .named(Self.coordinateSpaceName))
            .updating($isGestureActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard canScroll else { return }
                if dragMode == .none {
                    dragMode = .scrolling
                    hoveredContainer = nil
                    userScrolledAwayFromActive = true
                    pendingRevealContainerID = nil
                    scrollDragStartOffset = scrollOffset
                }
                if dragMode == .scrolling {
                    scrollOffset = clampedScrollOffset(scrollDragStartOffset - value.translation.width)
                }
            }
            .onEnded { value in
                guard dragMode == .scrolling else { return }
                let target = clampedScrollOffset(scrollDragStartOffset - value.predictedEndTranslation.width)
                withAnimation(.interpolatingSpring(stiffness: 180, damping: 24)) {
                    scrollOffset = target
                }
                dragMode = .none
            }
    }

    private func handleItemDragChanged(
        _ value: DragGesture.Value,
        for container: TabContainer,
        orderedContainers: [TabContainer]
    ) {
        let distance = hypot(value.translation.width, value.translation.height)

        if dragMode == .none {
            guard distance >= Self.dragActivationThreshold else { return }
            hoveredContainer = nil
            pendingRevealContainerID = nil

            let isCommandPressed = NSEvent.modifierFlags.contains(.command)
            if allowsReordering, isCommandPressed, !privacyMode.isPrivate, orderedContainers.count > 1 {
                dragMode = .reordering(container.id)
                draftSpaceOrder = orderedContainers.map(\.id)
                let startCenter = viewportFrame(for: container.id, in: orderedContainers)?.midX ?? value.startLocation.x
                dragPointerOffsetFromCenter = startCenter - value.startLocation.x
                dragPointerX = value.location.x
            } else if canScroll {
                dragMode = .scrolling
                userScrolledAwayFromActive = true
                scrollDragStartOffset = scrollOffset
            } else {
                dragMode = .ignored
            }
        }

        switch dragMode {
        case .reordering(let draggedID):
            dragPointerX = value.location.x
            updateEdgeAutoScroll(draggedID: draggedID, pointerX: value.location.x)
            reorderIfCrossedNeighbor(draggedID: draggedID, pointerX: value.location.x)
        case .scrolling:
            scrollOffset = clampedScrollOffset(scrollDragStartOffset - value.translation.width)
        case .none, .ignored:
            break
        }
    }

    private func handleItemDragEnded(_ value: DragGesture.Value, for container: TabContainer) {
        controller.stopEdgeScroll()
        switch dragMode {
        case .none:
            onContainerSelected(container)
        case .scrolling:
            let target = clampedScrollOffset(scrollDragStartOffset - value.predictedEndTranslation.width)
            withAnimation(.interpolatingSpring(stiffness: 180, damping: 24)) {
                scrollOffset = target
            }
        case .reordering(let draggedID):
            reorderIfCrossedNeighbor(draggedID: draggedID, pointerX: value.location.x)
            let committedOrder = draftSpaceOrder
            draftSpaceOrder = nil
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                dragPointerX = nil
                dragPointerOffsetFromCenter = 0
            }
            if let committedOrder, committedOrder != spaceOrder {
                spaceOrder = committedOrder
                SettingsStore.shared.spaceOrder = committedOrder
            }
        case .ignored:
            break
        }
        dragMode = .none
    }

    private func cancelActiveDrag() {
        controller.stopEdgeScroll()
        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
            draftSpaceOrder = nil
            dragPointerX = nil
            dragPointerOffsetFromCenter = 0
        }
        dragMode = .none
    }

    private func visualDragOffsetX(for containerID: UUID, index: Int) -> CGFloat {
        guard dragMode == .reordering(containerID),
              let pointerX = dragPointerX
        else { return 0 }
        let slotFrame = Self.analyticalSlotFrame(at: index).offsetBy(dx: contentOriginX, dy: 0)
        let desiredCenterX = pointerX + dragPointerOffsetFromCenter
        return desiredCenterX - slotFrame.midX
    }

    static func openTabCount(in container: TabContainer) -> Int {
        container.tabs.reduce(into: 0) { count, tab in
            if tab.type == .normal {
                count += 1
            }
        }
    }

    static func targetReorderDestination(
        draggedID: UUID,
        orderedIDs: [UUID],
        slotFrames: [UUID: CGRect],
        desiredCenterX: CGFloat
    ) -> UUID? {
        guard let currentIndex = orderedIDs.firstIndex(of: draggedID),
              let currentFrame = slotFrames[draggedID]
        else { return nil }

        if desiredCenterX < currentFrame.midX {
            var targetID: UUID?
            for index in stride(from: currentIndex - 1, through: 0, by: -1) {
                let candidateID = orderedIDs[index]
                guard let candidateFrame = slotFrames[candidateID] else { continue }
                if desiredCenterX < candidateFrame.midX {
                    targetID = candidateID
                } else {
                    break
                }
            }
            return targetID
        } else if desiredCenterX > currentFrame.midX {
            var targetID: UUID?
            for index in (currentIndex + 1) ..< orderedIDs.count {
                let candidateID = orderedIDs[index]
                guard let candidateFrame = slotFrames[candidateID] else { continue }
                if desiredCenterX > candidateFrame.midX {
                    targetID = candidateID
                } else {
                    break
                }
            }
            return targetID
        }
        return nil
    }

    private func reorderIfCrossedNeighbor(
        draggedID: UUID,
        pointerX: CGFloat,
        originX: CGFloat? = nil
    ) {
        let currentOrder = effectiveSpaceOrder
        let ordered = SettingsStore.sortedContainers(rawContainers, order: currentOrder)
        let orderedIDs = ordered.map(\.id)
        var analyticalFrames: [UUID: CGRect] = [:]
        analyticalFrames.reserveCapacity(orderedIDs.count)
        for (idx, id) in orderedIDs.enumerated() {
            analyticalFrames[id] = Self.analyticalSlotFrame(at: idx)
        }
        let effectiveOriginX = originX ?? contentOriginX
        let desiredContentCenterX = pointerX + dragPointerOffsetFromCenter - effectiveOriginX
        guard let targetID = Self.targetReorderDestination(
            draggedID: draggedID,
            orderedIDs: orderedIDs,
            slotFrames: analyticalFrames,
            desiredCenterX: desiredContentCenterX
        ) else { return }

        guard let nextOrder = SettingsStore.reorderedIDs(
            for: rawContainers,
            currentOrder: currentOrder,
            moving: draggedID,
            to: targetID
        ) else { return }

        // Keep live swaps in local draft state during drag so NSPageView does not detach this view mid-drag.
        withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
            draftSpaceOrder = nextOrder
        }
        performHapticFeedback(pattern: .generic)
    }

    private func updateEdgeAutoScroll(draggedID: UUID, pointerX: CGFloat) {
        guard canScroll else {
            controller.stopEdgeScroll()
            return
        }

        let direction: CGFloat
        if pointerX < Self.edgeAutoScrollInset, scrollOffset > 0 {
            direction = -1
        } else if pointerX > viewportWidth - Self.edgeAutoScrollInset, scrollOffset < maxScrollOffset {
            direction = 1
        } else {
            direction = 0
        }

        controller.updateEdgeScroll(direction: direction) { dir in
            guard dragMode == .reordering(draggedID), let currentPointerX = dragPointerX else {
                controller.stopEdgeScroll()
                return
            }
            let nextOffset = clampedScrollOffset(scrollOffset + dir * Self.edgeAutoScrollStep)
            if abs(nextOffset - scrollOffset) < 0.01 {
                controller.stopEdgeScroll()
                return
            }
            scrollOffset = nextOffset
            reorderIfCrossedNeighbor(draggedID: draggedID, pointerX: currentPointerX, originX: -nextOffset)
        }
    }

    // MARK: - Scrolling Helpers

    static func shouldConsumeScrollEvent(
        eventWindow: NSWindow?,
        ownerWindow: NSWindow?,
        hasWindowServices: Bool
    ) -> Bool {
        if let ownerWindow {
            return eventWindow === ownerWindow
        }
        return !hasWindowServices
    }

    private func clampedScrollOffset(_ proposed: CGFloat) -> CGFloat {
        min(max(0, proposed), maxScrollOffset)
    }

    private func clampScrollOffset() {
        let clamped = clampedScrollOffset(scrollOffset)
        if clamped != scrollOffset {
            scrollOffset = clamped
        }
    }

    private func requestRevealActiveIfTracking(in orderedContainers: [TabContainer], animated: Bool) {
        guard !userScrolledAwayFromActive, dragMode == .none,
              let activeID = activeContainerID
        else { return }
        pendingRevealContainerID = activeID
        flushPendingReveal(in: orderedContainers, animated: animated, clearPending: false)
    }

    private func flushPendingReveal(
        in orderedContainers: [TabContainer],
        animated: Bool,
        clearPending: Bool = true
    ) {
        guard let targetID = pendingRevealContainerID,
              viewportWidth > 0,
              let targetIdx = orderedContainers.firstIndex(where: { $0.id == targetID })
        else { return }
        let contentFrame = Self.analyticalSlotFrame(at: targetIdx)

        if canScroll {
            let padding: CGFloat = 6
            let frameMinX = contentFrame.minX - scrollOffset
            let frameMaxX = contentFrame.maxX - scrollOffset
            var target = scrollOffset
            if frameMinX < padding {
                target = clampedScrollOffset(contentFrame.minX - padding)
            } else if frameMaxX > viewportWidth - padding {
                target = clampedScrollOffset(contentFrame.maxX - (viewportWidth - padding))
            }
            if abs(target - scrollOffset) > 0.5 {
                if animated {
                    withAnimation(.easeOut(duration: 0.2)) {
                        scrollOffset = target
                    }
                } else {
                    scrollOffset = target
                }
            }
        }
        if clearPending {
            pendingRevealContainerID = nil
        }
    }

    private func installScrollWheelMonitor() {
        let hasWindowServices = windowServices != nil
        controller.onScroll = { [weak windowServices, weak controller] event in
            // Self-heal before checking `canScroll` so a dropped `.onHover(false)` (e.g. after
            // `.contextMenu` or sidebar collapse) uninstalls the local monitor even when all Spaces fit.
            if let switcherView = controller?.switcherView {
                let localPoint = switcherView.convert(event.locationInWindow, from: nil)
                if switcherView.isHiddenOrHasHiddenAncestor
                    || switcherView.window !== event.window
                    || !switcherView.bounds.contains(localPoint)
                {
                    isSwitcherHovered = false
                    hoveredContainer = nil
                    controller?.stopScrollMonitor()
                    return event
                }
            }
            guard isSwitcherHovered, canScroll, dragMode == .none else { return event }
            let ownerWindow = windowServices?.window ?? controller?.targetWindow
            guard Self.shouldConsumeScrollEvent(
                eventWindow: event.window,
                ownerWindow: ownerWindow,
                hasWindowServices: hasWindowServices
            ) else {
                return event
            }
            let delta = abs(event.scrollingDeltaX) > 0.1 ? event.scrollingDeltaX : event.scrollingDeltaY
            guard abs(delta) > 0.1 else { return event }
            userScrolledAwayFromActive = true
            pendingRevealContainerID = nil
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            scrollOffset = clampedScrollOffset(scrollOffset - delta * multiplier)
            return nil
        }
        controller.startScrollMonitor()
    }
}

private struct ContainerSwitcherAnchorView: NSViewRepresentable {
    let onAttach: (NSView) -> Void

    final class PassThroughAnchorNSView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            layerContentsRedrawPolicy = .never
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughAnchorNSView()
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        onAttach(nsView)
    }
}
