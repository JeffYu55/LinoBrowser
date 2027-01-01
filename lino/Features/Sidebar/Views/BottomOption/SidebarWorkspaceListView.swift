import AppKit
import SwiftUI

struct SidebarWorkspaceListView: View {
    let onContainerSelected: (TabContainer) -> Void

    @Environment(\.windowServices) private var windowServices

    /// Flattened row representation fed directly into a fixed-height AppKit `NSTableView`
    /// so expanding/collapsing hundreds of Spaces recycles ~10 cells in O(visible_rows) (< 1 ms)
    /// and never faults SwiftData `container.tabs` for off-screen rows.
    enum TreeRow: Identifiable {
        case groupHeader(
            group: SpaceGroup,
            spaceCount: Int,
            containsActiveSpace: Bool,
            isExpanded: Bool,
            canMoveUp: Bool,
            canMoveDown: Bool
        )
        case emptyGroupHint(groupID: UUID)
        case space(
            snapshot: SpaceGroupStore.SpaceSnapshot,
            isIndented: Bool,
            groupID: UUID?
        )

        var id: String {
            switch self {
            case .groupHeader(let group, _, _, _, _, _):
                return "group-\(group.id.uuidString)"
            case .emptyGroupHint(let groupID):
                return "empty-\(groupID.uuidString)"
            case .space(let snapshot, _, _):
                return "space-\(snapshot.id.uuidString)"
            }
        }
    }

    @MainActor
    static func buildTreeRows(
        orderedSnapshots: [SpaceGroupStore.SpaceSnapshot],
        activeContainerID: UUID?,
        searchQuery: String,
        groupStore: SpaceGroupStore
    ) -> (rows: [TreeRow], matchedSpaceCount: Int) {
        let isFiltering = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let partitioned = groupStore.partitionSnapshots(
            orderedSnapshots,
            activeContainerID: activeContainerID,
            searchQuery: searchQuery
        )

        var rows: [TreeRow] = []
        rows.reserveCapacity(partitioned.groupBuckets.count + partitioned.matchedSpaceCount)

        let totalGroupCount = groupStore.groups.count
        var groupIndexByID: [UUID: Int] = [:]
        groupIndexByID.reserveCapacity(totalGroupCount)
        for (idx, g) in groupStore.groups.enumerated() {
            groupIndexByID[g.id] = idx
        }

        for bucket in partitioned.groupBuckets {
            let groupIdx = groupIndexByID[bucket.group.id] ?? 0
            let isExpanded = isFiltering ? true : bucket.group.isExpanded
            rows.append(
                .groupHeader(
                    group: bucket.group,
                    spaceCount: bucket.spaces.count,
                    containsActiveSpace: bucket.containsActiveSpace,
                    isExpanded: isExpanded,
                    canMoveUp: !isFiltering && groupIdx > 0,
                    canMoveDown: !isFiltering && groupIdx + 1 < totalGroupCount
                )
            )
            if isExpanded {
                if bucket.spaces.isEmpty, !isFiltering {
                    rows.append(.emptyGroupHint(groupID: bucket.group.id))
                } else {
                    for snapshot in bucket.spaces {
                        rows.append(
                            .space(
                                snapshot: snapshot,
                                isIndented: true,
                                groupID: bucket.group.id
                            )
                        )
                    }
                }
            }
        }

        for snapshot in partitioned.ungroupedSpaces {
            rows.append(
                .space(
                    snapshot: snapshot,
                    isIndented: false,
                    groupID: nil
                )
            )
        }

        return (rows, partitioned.matchedSpaceCount)
    }

    @MainActor
    static func buildTreeRows(
        orderedContainers: [TabContainer],
        activeContainerID: UUID?,
        searchQuery: String,
        groupStore: SpaceGroupStore
    ) -> (rows: [TreeRow], matchedSpaceCount: Int) {
        buildTreeRows(
            orderedSnapshots: orderedContainers.map(SpaceGroupStore.SpaceSnapshot.init(container:)),
            activeContainerID: activeContainerID,
            searchQuery: searchQuery,
            groupStore: groupStore
        )
    }

    var body: some View {
        if let services = windowServices {
            IsolatedSidebarWorkspaceListWrapper(
                services: services,
                onContainerSelected: onContainerSelected
            )
        } else {
            StandaloneSidebarWorkspaceListWrapper(
                onContainerSelected: onContainerSelected
            )
        }
    }
}

private struct IsolatedSidebarWorkspaceListWrapper: View {
    let services: WindowServicesHost
    let onContainerSelected: (TabContainer) -> Void

    @State private var activeContainerID: UUID?
    @State private var rawContainers: [TabContainer]

    init(
        services: WindowServicesHost,
        onContainerSelected: @escaping (TabContainer) -> Void
    ) {
        self.services = services
        self.onContainerSelected = onContainerSelected
        _activeContainerID = State(initialValue: services.tabManager.activeContainer?.id)
        _rawContainers = State(initialValue: services.tabManager.orderedContainers)
    }

    var body: some View {
        SidebarWorkspaceListBody(
            tabManager: services.tabManager,
            resolveDialogManager: { services.dialogManager },
            isPrivate: services.privacyMode.isPrivate,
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

private struct StandaloneSidebarWorkspaceListWrapper: View {
    let onContainerSelected: (TabContainer) -> Void

    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var dialogManager: DialogManager
    @EnvironmentObject var privacyMode: PrivacyMode

    var body: some View {
        SidebarWorkspaceListBody(
            tabManager: tabManager,
            resolveDialogManager: { self.dialogManager },
            isPrivate: privacyMode.isPrivate,
            activeContainerID: tabManager.activeContainer?.id,
            rawContainers: tabManager.orderedContainers,
            onContainerSelected: onContainerSelected
        )
    }
}

private struct SidebarWorkspaceListBody: View {
    let tabManager: TabManager
    let resolveDialogManager: () -> DialogManager
    let isPrivate: Bool
    let activeContainerID: UUID?
    let rawContainers: [TabContainer]
    let onContainerSelected: (TabContainer) -> Void

    private static let heightDefaultsKey = "settings.sidebar.workspaceListHeight"
    private static let collapsedDefaultsKey = "settings.sidebar.workspaceListCollapsed"
    private static let minListHeight: CGFloat = 120
    private static let maxListHeight: CGFloat = 440
    private static let defaultListHeight: CGFloat = 216

    @Environment(\.theme) private var theme
    @ObservedObject private var groupStore = SpaceGroupStore.shared

    @State private var listHeight: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: SidebarWorkspaceListBody.heightDefaultsKey)
        if saved > 0 {
            return min(max(CGFloat(saved), SidebarWorkspaceListBody.minListHeight), SidebarWorkspaceListBody.maxListHeight)
        }
        return SidebarWorkspaceListBody.defaultListHeight
    }()
    @State private var isSectionCollapsed: Bool = UserDefaults.standard.bool(
        forKey: SidebarWorkspaceListBody.collapsedDefaultsKey
    )
    @State private var searchText: String = ""
    @State private var spaceOrder: [UUID] = SettingsStore.shared.spaceOrder
    @State private var showSpaceTabCount: Bool = SettingsStore.shared.showSpaceTabCount
    @State private var dragStartHeight: CGFloat?
    @State private var cachedOrderedSnapshots: [SpaceGroupStore.SpaceSnapshot] = []
    @State private var cachedSortSignature: Int = 0
    @State private var lastObservedActiveTabID: UUID?
    @State private var tabCountRefreshVersion: UInt64 = 0

    /// Pointer-identity signature avoids touching SwiftData `getValue(forKey:)` on every SwiftUI body pass.
    private static func sortSignature(for list: [TabContainer], order: [UUID]) -> Int {
        var hasher = Hasher()
        hasher.combine(list.count)
        for item in list {
            hasher.combine(ObjectIdentifier(item))
        }
        hasher.combine(order)
        return hasher.finalize()
    }

    private var orderedSnapshots: [SpaceGroupStore.SpaceSnapshot] {
        let sig = Self.sortSignature(for: rawContainers, order: spaceOrder)
        if sig == cachedSortSignature, cachedOrderedSnapshots.count == rawContainers.count {
            return cachedOrderedSnapshots
        }
        return SettingsStore.sortedContainers(rawContainers, order: spaceOrder)
            .map(SpaceGroupStore.SpaceSnapshot.init(container:))
    }

    private func refreshOrderedCache(force: Bool = false) {
        let sig = Self.sortSignature(for: rawContainers, order: spaceOrder)
        guard force || sig != cachedSortSignature || cachedOrderedSnapshots.count != rawContainers.count else {
            return
        }
        cachedOrderedSnapshots = SettingsStore.sortedContainers(rawContainers, order: spaceOrder)
            .map(SpaceGroupStore.SpaceSnapshot.init(container:))
        cachedSortSignature = sig
    }

    private var allGroupsExpanded: Bool {
        !groupStore.groups.isEmpty && groupStore.groups.allSatisfy(\.isExpanded)
    }

    var body: some View {
        let ordered = orderedSnapshots
        let isFiltering = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // When the section itself is collapsed, skip building the 600-Space tree completely.
        let built: (rows: [SidebarWorkspaceListView.TreeRow], matchedSpaceCount: Int) = isSectionCollapsed
            ? ([], ordered.count)
            : SidebarWorkspaceListView.buildTreeRows(
                orderedSnapshots: ordered,
                activeContainerID: activeContainerID,
                searchQuery: searchText,
                groupStore: groupStore
            )

        VStack(alignment: .leading, spacing: 6) {
            resizeDividerHandle

            WorkspaceHeaderBarView(
                totalCount: ordered.count,
                matchedCount: built.matchedSpaceCount,
                isFiltering: isFiltering,
                isSectionCollapsed: isSectionCollapsed,
                hasGroups: !groupStore.groups.isEmpty,
                allGroupsExpanded: allGroupsExpanded,
                isEditable: !isPrivate,
                onToggleSection: {
                    let nextCollapsed = !isSectionCollapsed
                    isSectionCollapsed = nextCollapsed
                    // Persist off-main-thread so toggling never blocks on 500 KB UserDefaults plist writes.
                    DispatchQueue.global(qos: .utility).async {
                        UserDefaults.standard.set(nextCollapsed, forKey: Self.collapsedDefaultsKey)
                    }
                },
                onToggleAllGroups: {
                    groupStore.setAllExpanded(!allGroupsExpanded)
                },
                onNewGroup: {
                    if isSectionCollapsed {
                        isSectionCollapsed = false
                        DispatchQueue.global(qos: .utility).async {
                            UserDefaults.standard.set(false, forKey: Self.collapsedDefaultsKey)
                        }
                    }
                    presentCreateGroupDialog(assigningSpaceID: nil)
                },
                onNewSpace: {
                    presentCreateSpaceDialog(initialGroupID: nil)
                }
            )

            if !isSectionCollapsed {
                searchField

                if built.rows.isEmpty {
                    Text("No matching workspaces")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                        .frame(maxWidth: .infinity)
                        .frame(height: listHeight, alignment: .center)
                } else {
                    WorkspaceTreeTableView(
                        rows: built.rows,
                        activeContainerID: activeContainerID,
                        totalContainerCount: ordered.count,
                        allGroups: groupStore.groups,
                        showSpaceTabCount: showSpaceTabCount,
                        isEditable: !isPrivate,
                        isFiltering: isFiltering,
                        tabCountRefreshVersion: tabCountRefreshVersion,
                        palette: WorkspaceTablePalette(theme: theme),
                        actions: WorkspaceTableActions(
                            onSelectSpace: { container in
                                onContainerSelected(container)
                            },
                            onToggleGroup: { groupID in
                                guard !isFiltering else { return }
                                groupStore.toggleExpanded(groupID)
                            },
                            onNewSpaceInGroup: { groupID in
                                presentCreateSpaceDialog(initialGroupID: groupID)
                            },
                            onRenameGroup: { group in
                                presentRenameGroupDialog(group)
                            },
                            onMoveGroupUp: { groupID in
                                groupStore.moveGroup(groupID, direction: -1)
                            },
                            onMoveGroupDown: { groupID in
                                groupStore.moveGroup(groupID, direction: 1)
                            },
                            onUngroup: { group in
                                confirmUngroup(group)
                            },
                            onEditSpace: { container in
                                presentEditSpaceDialog(container)
                            },
                            onMoveSpaceToGroup: { container, targetGroupID in
                                groupStore.assignSpace(container.id, to: targetGroupID)
                                if let targetGroupID {
                                    groupStore.setExpanded(true, for: targetGroupID)
                                }
                            },
                            onCreateGroupWithSpace: { container in
                                presentCreateGroupDialog(assigningSpaceID: container.id)
                            },
                            onDuplicateSpace: { container in
                                _ = tabManager.duplicateContainer(container)
                            },
                            onNewEphemeralInGroup: { groupID in
                                let created = tabManager.createContainer(
                                    name: L10n.string("Ephemeral"),
                                    emoji: "🕶️",
                                    isEphemeral: true
                                )
                                if let groupID {
                                    groupStore.assignSpace(created.id, to: groupID)
                                    groupStore.setExpanded(true, for: groupID)
                                }
                            },
                            onDeleteSpace: { container in
                                confirmDeleteSpace(container)
                            }
                        )
                    )
                    .frame(height: listHeight)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .onAppear {
            lastObservedActiveTabID = tabManager.activeTab?.id
            refreshOrderedCache()
        }
        .onChange(of: rawContainers.count) { _, _ in
            refreshOrderedCache()
        }
        .onChange(of: activeContainerID) { _, nextID in
            if let nextID,
               let gid = groupStore.groupID(for: nextID),
               let group = groupStore.group(withID: gid),
               !group.isExpanded
            {
                groupStore.setExpanded(true, for: gid)
            }
        }
        .onReceive(SettingsStore.shared.$spaceOrder.removeDuplicates()) { nextOrder in
            if spaceOrder != nextOrder {
                spaceOrder = nextOrder
                refreshOrderedCache()
            }
        }
        .onReceive(SettingsStore.shared.$showSpaceTabCount.removeDuplicates()) { enabled in
            if showSpaceTabCount != enabled {
                showSpaceTabCount = enabled
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tabContainersDidChange)) { _ in
            refreshOrderedCache(force: true)
            tabCountRefreshVersion &+= 1
        }
        .onReceive(tabManager.$activeTab.map(\.?.id).removeDuplicates()) { nextTabID in
            // Guard against SwiftUI re-subscription emitting the unchanged current value in an infinite loop!
            if lastObservedActiveTabID != nextTabID {
                lastObservedActiveTabID = nextTabID
                tabCountRefreshVersion &+= 1
            }
        }
    }

    // MARK: - Subviews

    private var resizeDividerHandle: some View {
        ZStack {
            Rectangle()
                .fill(theme.foreground.opacity(0.08))
                .frame(height: 1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 7)
        .contentShape(Rectangle())
        .onHover { hovering in
            if !isSectionCollapsed {
                if hovering {
                    NSCursor.resizeUpDown.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    guard !isSectionCollapsed else { return }
                    let base = dragStartHeight ?? listHeight
                    if dragStartHeight == nil {
                        dragStartHeight = base
                    }
                    let proposed = base - value.translation.height
                    listHeight = min(max(proposed, Self.minListHeight), Self.maxListHeight)
                }
                .onEnded { _ in
                    dragStartHeight = nil
                    let finalHeight = Double(listHeight)
                    DispatchQueue.global(qos: .utility).async {
                        UserDefaults.standard.set(finalHeight, forKey: Self.heightDefaultsKey)
                    }
                }
        )
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.mutedForeground)

            TextField(L10n.string("Search name or number"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(theme.foreground)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.invertedSolidWindowBackgroundColor.opacity(0.065))
        )
    }

    // MARK: - Actions & Modals

    private func presentCreateSpaceDialog(initialGroupID: UUID?) {
        let dialogManager = resolveDialogManager()
        let usedEmojis = Set(tabManager.containersForRead.map(\.emoji))
        let initialEmoji = ContainerConstants.randomSpaceEmoji(excluding: usedEmojis)
        dialogManager.show { id in
            NewContainerDialog(
                initialEmoji: initialEmoji,
                initialGroupID: initialGroupID,
                dismiss: { dialogManager.dismiss(id: id) }
            )
            .environmentObject(tabManager)
        }
    }

    private func presentEditSpaceDialog(_ container: TabContainer) {
        let dialogManager = resolveDialogManager()
        dialogManager.show { id in
            EditContainerModal(
                container: container,
                dismiss: { dialogManager.dismiss(id: id) }
            )
            .environmentObject(tabManager)
        }
    }

    private func presentCreateGroupDialog(assigningSpaceID: UUID?) {
        let dialogManager = resolveDialogManager()
        dialogManager.show { id in
            SpaceGroupModal(
                title: "New Space Group",
                fieldLabel: "Choose a group name",
                hint: "Group related workspaces into a collapsible second-level list.",
                initialName: "",
                confirmLabel: "Save",
                onConfirm: { groupName in
                    let created = groupStore.findOrCreateGroup(name: groupName, isExpanded: true)
                    if let assigningSpaceID {
                        groupStore.assignSpace(assigningSpaceID, to: created.id)
                    }
                    dialogManager.dismiss(id: id)
                },
                onDismiss: {
                    dialogManager.dismiss(id: id)
                }
            )
        }
    }

    private func presentRenameGroupDialog(_ group: SpaceGroup) {
        let dialogManager = resolveDialogManager()
        dialogManager.show { id in
            SpaceGroupModal(
                title: "Rename Space Group",
                fieldLabel: "Update group name",
                hint: "Spaces inside this group will stay assigned.",
                initialName: group.name,
                confirmLabel: "Save",
                onConfirm: { updatedName in
                    groupStore.renameGroup(group.id, to: updatedName)
                    dialogManager.dismiss(id: id)
                },
                onDismiss: {
                    dialogManager.dismiss(id: id)
                }
            )
        }
    }

    private func confirmUngroup(_ group: SpaceGroup) {
        resolveDialogManager().confirm(
            title: L10n.format("Ungroup \"%@\"?", group.name),
            message: L10n.string("All spaces in this group will remain and return to Ungrouped."),
            icon: .spaceCards,
            confirmLabel: L10n.string("Ungroup Spaces"),
            variant: .destructive
        ) {
            groupStore.deleteGroup(group.id)
        }
    }

    private func confirmDeleteSpace(_ container: TabContainer) {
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
}

// MARK: - Isolated Header Bar (Hover state never invalidates workspace tree)

private struct WorkspaceHeaderBarView: View {
    let totalCount: Int
    let matchedCount: Int
    let isFiltering: Bool
    let isSectionCollapsed: Bool
    let hasGroups: Bool
    let allGroupsExpanded: Bool
    let isEditable: Bool
    let onToggleSection: () -> Void
    let onToggleAllGroups: () -> Void
    let onNewGroup: () -> Void
    let onNewSpace: () -> Void

    @Environment(\.theme) private var theme
    @State private var isNewGroupHovered = false
    @State private var isToggleAllHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onToggleSection) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground)
                        .rotationEffect(.degrees(isSectionCollapsed ? 0 : 90))
                        .animation(.easeOut(duration: 0.12), value: isSectionCollapsed)

                    Text("Workspaces")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.foreground)

                    Text(verbatim: isFiltering ? "\(matchedCount)/\(totalCount)" : "\(totalCount)")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(theme.mutedForeground)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if hasGroups && !isSectionCollapsed {
                Button(action: onToggleAllGroups) {
                    Image(systemName: allGroupsExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isToggleAllHovered ? theme.foreground : theme.mutedForeground)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isToggleAllHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.09) : .clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { isToggleAllHovered = $0 }
                .help(L10n.string(allGroupsExpanded ? "Collapse All Groups" : "Expand All Groups"))
            }

            if isEditable {
                Button(action: onNewGroup) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isNewGroupHovered ? theme.foreground : theme.mutedForeground)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isNewGroupHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.09) : .clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { isNewGroupHovered = $0 }
                .help(L10n.string("New Space Group"))
            }
        }
        .contextMenu {
            if isEditable {
                Button(action: onNewGroup) {
                    Label("New Space Group", systemImage: "folder.badge.plus")
                }
                Button(action: onNewSpace) {
                    Label("Create a new Space", systemImage: "plus.square.on.square")
                }
            }
        }
    }
}

// MARK: - High-Performance AppKit Recycled Table View (O(visible_rows), O(1) Scroll & Lazy NSMenu)

private struct WorkspaceTablePalette: Equatable {
    let isDark: Bool
    let foreground: NSColor
    let mutedForeground: NSColor
    let accent: NSColor
    let hoverFill: NSColor
    let activeFill: NSColor
    let badgeFill: NSColor
    let activeBadgeFill: NSColor
    let guideLine: NSColor

    init(theme: Theme) {
        self.isDark = theme.colorScheme == .dark
        self.foreground = NSColor(theme.foreground)
        self.mutedForeground = NSColor(theme.mutedForeground)
        self.accent = NSColor(theme.accent)
        let inverted = NSColor(theme.invertedSolidWindowBackgroundColor)
        self.hoverFill = inverted.withAlphaComponent(0.07)
        self.activeFill = NSColor(theme.accent).withAlphaComponent(0.15)
        self.badgeFill = inverted.withAlphaComponent(0.07)
        self.activeBadgeFill = NSColor(theme.accent).withAlphaComponent(0.18)
        self.guideLine = NSColor(theme.foreground).withAlphaComponent(0.09)
    }
}

private struct WorkspaceTableActions {
    let onSelectSpace: (TabContainer) -> Void
    let onToggleGroup: (UUID) -> Void
    let onNewSpaceInGroup: (UUID) -> Void
    let onRenameGroup: (SpaceGroup) -> Void
    let onMoveGroupUp: (UUID) -> Void
    let onMoveGroupDown: (UUID) -> Void
    let onUngroup: (SpaceGroup) -> Void
    let onEditSpace: (TabContainer) -> Void
    let onMoveSpaceToGroup: (TabContainer, UUID?) -> Void
    let onCreateGroupWithSpace: (TabContainer) -> Void
    let onDuplicateSpace: (TabContainer) -> Void
    let onNewEphemeralInGroup: (UUID?) -> Void
    let onDeleteSpace: (TabContainer) -> Void
}

private struct WorkspaceTreeTableView: NSViewRepresentable {
    let rows: [SidebarWorkspaceListView.TreeRow]
    let activeContainerID: UUID?
    let totalContainerCount: Int
    let allGroups: [SpaceGroup]
    let showSpaceTabCount: Bool
    let isEditable: Bool
    let isFiltering: Bool
    let tabCountRefreshVersion: UInt64
    let palette: WorkspaceTablePalette
    let actions: WorkspaceTableActions

    func makeCoordinator() -> Coordinator {
        Coordinator(palette: palette, actions: actions)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay

        let tableView = WorkspaceNSTableView()
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.rowHeight = 29
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.focusRingType = .none
        tableView.style = .plain

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("WorkspaceColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        coordinator.scrollView = scrollView
        tableView.delegate = coordinator
        tableView.dataSource = coordinator
        tableView.coordinator = coordinator

        scrollView.documentView = tableView
        tableView.sizeLastColumnToFit()
        coordinator.update(from: self, isInitial: true)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(from: self, isInitial: false)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let groupCellID = NSUserInterfaceItemIdentifier("WorkspaceGroupCell")
        private static let spaceCellID = NSUserInterfaceItemIdentifier("WorkspaceSpaceCell")
        private static let emptyHintCellID = NSUserInterfaceItemIdentifier("WorkspaceEmptyHintCell")

        weak var tableView: WorkspaceNSTableView?
        weak var scrollView: NSScrollView?

        var rows: [SidebarWorkspaceListView.TreeRow] = []
        var activeContainerID: UUID?
        var totalContainerCount: Int = 0
        var allGroups: [SpaceGroup] = []
        var showSpaceTabCount: Bool = true
        var isEditable: Bool = true
        var isFiltering: Bool = false
        var palette: WorkspaceTablePalette
        var actions: WorkspaceTableActions
        var hoveredRow: Int = -1

        private var lastRowSignature: Int = 0
        private var lastActiveContainerID: UUID?
        private var lastTabCountRefreshVersion: UInt64 = 0
        private var lastShowSpaceTabCount: Bool = true
        private var lastIsDark: Bool = false

        init(palette: WorkspaceTablePalette, actions: WorkspaceTableActions) {
            self.palette = palette
            self.actions = actions
            self.lastIsDark = palette.isDark
            super.init()
        }

        private static func computeRowSignature(_ rows: [SidebarWorkspaceListView.TreeRow]) -> Int {
            var hasher = Hasher()
            hasher.combine(rows.count)
            for row in rows {
                switch row {
                case .groupHeader(let g, let count, let active, let expanded, let up, let down):
                    hasher.combine(0)
                    hasher.combine(g.id)
                    hasher.combine(g.name)
                    hasher.combine(count)
                    hasher.combine(active)
                    hasher.combine(expanded)
                    hasher.combine(up)
                    hasher.combine(down)
                case .emptyGroupHint(let gid):
                    hasher.combine(1)
                    hasher.combine(gid)
                case .space(let snapshot, let indented, let gid):
                    hasher.combine(2)
                    hasher.combine(snapshot.id)
                    hasher.combine(snapshot.name)
                    hasher.combine(snapshot.emoji)
                    hasher.combine(indented)
                    hasher.combine(gid)
                }
            }
            return hasher.finalize()
        }

        func update(from view: WorkspaceTreeTableView, isInitial: Bool) {
            let nextSig = Self.computeRowSignature(view.rows)
            let rowsChanged = isInitial || nextSig != lastRowSignature
            let activeChanged = isInitial || view.activeContainerID != lastActiveContainerID
            let tabBadgeChanged = view.tabCountRefreshVersion != lastTabCountRefreshVersion
                || view.showSpaceTabCount != lastShowSpaceTabCount
            let appearanceChanged = view.palette.isDark != lastIsDark

            self.rows = view.rows
            self.activeContainerID = view.activeContainerID
            self.totalContainerCount = view.totalContainerCount
            self.allGroups = view.allGroups
            self.showSpaceTabCount = view.showSpaceTabCount
            self.isEditable = view.isEditable
            self.isFiltering = view.isFiltering
            self.palette = view.palette
            self.actions = view.actions

            guard let tableView else { return }

            if appearanceChanged || isInitial {
                tableView.appearance = NSAppearance(named: view.palette.isDark ? .darkAqua : .aqua)
            }

            if rowsChanged {
                hoveredRow = -1
                tableView.reloadData()
                lastRowSignature = nextSig
            } else if activeChanged || tabBadgeChanged || appearanceChanged {
                refreshVisibleCells()
            }

            lastTabCountRefreshVersion = view.tabCountRefreshVersion
            lastShowSpaceTabCount = view.showSpaceTabCount
            lastIsDark = view.palette.isDark

            if activeChanged {
                lastActiveContainerID = view.activeContainerID
                if let targetID = view.activeContainerID {
                    scrollToSpace(targetID)
                }
            }
        }

        func refreshVisibleCells() {
            guard let tableView else { return }
            let visibleRange = tableView.rows(in: tableView.visibleRect)
            guard visibleRange.length > 0 else { return }
            let end = min(rows.count, visibleRange.location + visibleRange.length)
            for rowIndex in max(0, visibleRange.location)..<end {
                guard let cell = tableView.view(atColumn: 0, row: rowIndex, makeIfNecessary: false) else {
                    continue
                }
                configure(cell: cell, at: rowIndex)
            }
        }

        func setHoveredRow(_ nextRow: Int) {
            guard nextRow != hoveredRow else { return }
            let previous = hoveredRow
            hoveredRow = nextRow
            guard let tableView else { return }
            for idx in [previous, nextRow] where idx >= 0 && idx < rows.count {
                if let cell = tableView.view(atColumn: 0, row: idx, makeIfNecessary: false) {
                    configure(cell: cell, at: idx)
                }
            }
        }

        /// O(1) math scroll directly to the active Space row without measuring rows 0..<idx.
        private func scrollToSpace(_ spaceID: UUID, retriesRemaining: Int = 2) {
            guard let tableView, let scrollView else { return }
            guard let rowIndex = rows.firstIndex(where: { row in
                if case .space(let snapshot, _, _) = row {
                    return snapshot.id == spaceID
                }
                return false
            }) else { return }

            let rowRect = tableView.rect(ofRow: rowIndex)
            let visibleRect = scrollView.contentView.bounds
            guard visibleRect.height > 0 else {
                guard retriesRemaining > 0 else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.scrollToSpace(spaceID, retriesRemaining: retriesRemaining - 1)
                }
                return
            }
            if rowRect.minY >= visibleRect.minY && rowRect.maxY <= visibleRect.maxY {
                return
            }
            let maxY = max(0, tableView.bounds.height - visibleRect.height)
            let desiredY = min(max(0, rowRect.midY - visibleRect.height * 0.5), maxY)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: desiredY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        // MARK: - NSTableViewDataSource & Delegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < rows.count else { return 29 }
            switch rows[row] {
            case .groupHeader:
                return 28
            case .emptyGroupHint:
                return 24
            case .space:
                return 29
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < rows.count else { return nil }
            let cell: NSView
            switch rows[row] {
            case .groupHeader:
                if let reused = tableView.makeView(withIdentifier: Self.groupCellID, owner: nil) as? WorkspaceGroupCellView {
                    cell = reused
                } else {
                    let created = WorkspaceGroupCellView()
                    created.identifier = Self.groupCellID
                    cell = created
                }
            case .emptyGroupHint:
                if let reused = tableView.makeView(withIdentifier: Self.emptyHintCellID, owner: nil) as? WorkspaceEmptyHintCellView {
                    cell = reused
                } else {
                    let created = WorkspaceEmptyHintCellView()
                    created.identifier = Self.emptyHintCellID
                    cell = created
                }
            case .space:
                if let reused = tableView.makeView(withIdentifier: Self.spaceCellID, owner: nil) as? WorkspaceSpaceCellView {
                    cell = reused
                } else {
                    let created = WorkspaceSpaceCellView()
                    created.identifier = Self.spaceCellID
                    cell = created
                }
            }
            configure(cell: cell, at: row)
            return cell
        }

        private func configure(cell: NSView, at rowIndex: Int) {
            guard rowIndex >= 0, rowIndex < rows.count else { return }
            let isHovered = (rowIndex == hoveredRow)
            switch rows[rowIndex] {
            case .groupHeader(let group, let spaceCount, let containsActive, let isExpanded, _, _):
                guard let groupCell = cell as? WorkspaceGroupCellView else { return }
                groupCell.configure(
                    name: group.name,
                    spaceCount: spaceCount,
                    containsActiveSpace: containsActive,
                    isExpanded: isExpanded,
                    isHovered: isHovered,
                    isEditable: isEditable,
                    palette: palette,
                    onNewSpace: { [weak self] in
                        self?.actions.onNewSpaceInGroup(group.id)
                    }
                )
            case .emptyGroupHint:
                guard let hintCell = cell as? WorkspaceEmptyHintCellView else { return }
                hintCell.configure(palette: palette)
            case .space(let snapshot, let isIndented, _):
                guard let spaceCell = cell as? WorkspaceSpaceCellView else { return }
                let isActive = (snapshot.id == activeContainerID)
                // Compute openTabCount lazily ONLY for visible rows (~8 rows instead of 591!).
                let tabCount: Int? = showSpaceTabCount ? SpaceGroupStore.openTabCount(in: snapshot.container) : nil
                spaceCell.configure(
                    name: snapshot.name,
                    emoji: snapshot.emoji,
                    isActive: isActive,
                    isIndented: isIndented,
                    isHovered: isHovered,
                    openTabCount: tabCount,
                    palette: palette
                )
            }
        }

        func handleLeftClick(at rowIndex: Int) {
            guard rowIndex >= 0, rowIndex < rows.count else { return }
            switch rows[rowIndex] {
            case .groupHeader(let group, _, _, _, _, _):
                actions.onToggleGroup(group.id)
            case .emptyGroupHint:
                break
            case .space(let snapshot, _, _):
                actions.onSelectSpace(snapshot.container)
            }
        }

        // MARK: - Lazy On-Demand Context Menu (Built only on right-click!)

        func contextMenu(for rowIndex: Int) -> NSMenu? {
            guard isEditable, rowIndex >= 0, rowIndex < rows.count else { return nil }
            switch rows[rowIndex] {
            case .groupHeader(let group, _, _, _, let canMoveUp, let canMoveDown):
                return buildGroupContextMenu(group: group, canMoveUp: canMoveUp, canMoveDown: canMoveDown)
            case .emptyGroupHint:
                return nil
            case .space(let snapshot, _, let groupID):
                return buildSpaceContextMenu(container: snapshot.container, currentGroupID: groupID)
            }
        }

        private func buildGroupContextMenu(group: SpaceGroup, canMoveUp: Bool, canMoveDown: Bool) -> NSMenu {
            let menu = NSMenu()
            menu.addItem(makeMenuItem(title: L10n.string("New Space in Group..."), symbol: "plus.square.on.square") { [weak self] in
                self?.actions.onNewSpaceInGroup(group.id)
            })
            menu.addItem(makeMenuItem(title: L10n.string("Rename Group..."), symbol: "pencil") { [weak self] in
                self?.actions.onRenameGroup(group)
            })
            if canMoveUp {
                menu.addItem(makeMenuItem(title: L10n.string("Move Group Up"), symbol: "arrow.up") { [weak self] in
                    self?.actions.onMoveGroupUp(group.id)
                })
            }
            if canMoveDown {
                menu.addItem(makeMenuItem(title: L10n.string("Move Group Down"), symbol: "arrow.down") { [weak self] in
                    self?.actions.onMoveGroupDown(group.id)
                })
            }
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: L10n.string("Ungroup Spaces"), symbol: "folder.badge.minus") { [weak self] in
                self?.actions.onUngroup(group)
            })
            return menu
        }

        private func buildSpaceContextMenu(container: TabContainer, currentGroupID: UUID?) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(makeMenuItem(title: L10n.string("Edit Container")) { [weak self] in
                self?.actions.onEditSpace(container)
            })

            let moveSubmenuItem = NSMenuItem(title: L10n.string("Move to Group"), action: nil, keyEquivalent: "")
            let moveSubmenu = NSMenu()

            let ungroupedItem = makeMenuItem(title: L10n.string("Ungrouped")) { [weak self] in
                self?.actions.onMoveSpaceToGroup(container, nil)
            }
            if currentGroupID == nil {
                ungroupedItem.state = .on
            }
            moveSubmenu.addItem(ungroupedItem)

            if !allGroups.isEmpty {
                moveSubmenu.addItem(.separator())
                for group in allGroups {
                    let groupItem = makeMenuItem(title: group.name) { [weak self] in
                        self?.actions.onMoveSpaceToGroup(container, group.id)
                    }
                    if currentGroupID == group.id {
                        groupItem.state = .on
                    }
                    moveSubmenu.addItem(groupItem)
                }
            }

            moveSubmenu.addItem(.separator())
            moveSubmenu.addItem(makeMenuItem(title: L10n.string("New Group..."), symbol: "folder.badge.plus") { [weak self] in
                self?.actions.onCreateGroupWithSpace(container)
            })

            moveSubmenuItem.submenu = moveSubmenu
            menu.addItem(moveSubmenuItem)

            menu.addItem(makeMenuItem(title: L10n.string("Duplicate Space")) { [weak self] in
                self?.actions.onDuplicateSpace(container)
            })
            menu.addItem(makeMenuItem(title: L10n.string("New Ephemeral Space")) { [weak self] in
                self?.actions.onNewEphemeralInGroup(currentGroupID)
            })

            menu.addItem(.separator())
            let deleteItem = makeMenuItem(title: L10n.string("Delete Container")) { [weak self] in
                self?.actions.onDeleteSpace(container)
            }
            deleteItem.isEnabled = totalContainerCount > 1
            menu.addItem(deleteItem)
            return menu
        }

        private func makeMenuItem(
            title: String,
            symbol: String? = nil,
            handler: @escaping @MainActor () -> Void
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(handleMenuItemAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = WorkspaceMenuClosureBox(handler)
            if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                item.image = img
            }
            return item
        }

        @objc private func handleMenuItemAction(_ sender: NSMenuItem) {
            guard let box = sender.representedObject as? WorkspaceMenuClosureBox else { return }
            box.handler()
        }
    }
}

private final class WorkspaceMenuClosureBox: NSObject {
    let handler: @MainActor () -> Void
    init(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }
}

// MARK: - Custom NSTableView with Zero-Overhead Hover Tracking & Native Context Menus

private final class WorkspaceNSTableView: NSTableView {
    weak var coordinator: WorkspaceTreeTableView.Coordinator?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        coordinator?.setHoveredRow(row(at: pt))
    }

    override func mouseExited(with event: NSEvent) {
        coordinator?.setHoveredRow(-1)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        // Let inline NSButton subviews (e.g. group "+" button) handle their own click directly.
        if let hit = hitTest(pt), hit is NSButton {
            super.mouseDown(with: event)
            return
        }
        let clicked = row(at: pt)
        if clicked >= 0 {
            coordinator?.handleLeftClick(at: clicked)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        let targetRow = row(at: pt)
        guard targetRow >= 0 else { return nil }
        coordinator?.setHoveredRow(targetRow)
        return coordinator?.contextMenu(for: targetRow)
    }
}

// MARK: - Recycled AppKit Cell Views

private final class WorkspaceGroupCellView: NSView {
    private let backgroundPill = NSView()
    private let chevronView = NSImageView()
    private let folderView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let addButton = NSButton()
    private let countPill = NSView()
    private let countLabel = NSTextField(labelWithString: "")

    private var onNewSpace: (() -> Void)?

    private static let chevronRightImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
    private static let chevronDownImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
    private static let folderImage = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
    private static let folderFillImage = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
    private static let plusImage = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        wantsLayer = true

        backgroundPill.wantsLayer = true
        backgroundPill.layer?.cornerRadius = 8
        backgroundPill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundPill)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        folderView.translatesAutoresizingMaskIntoConstraints = false
        folderView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.isBordered = false
        addButton.bezelStyle = .regularSquare
        addButton.image = Self.plusImage
        addButton.imagePosition = .imageOnly
        addButton.toolTip = L10n.string("New Space in Group...")
        addButton.target = self
        addButton.action = #selector(handleAddClicked)
        addButton.isHidden = true

        countPill.wantsLayer = true
        countPill.layer?.cornerRadius = 8.5
        countPill.translatesAutoresizingMaskIntoConstraints = false

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        countLabel.alignment = .center
        countPill.addSubview(countLabel)

        for v in [chevronView, folderView, titleLabel, addButton, countPill] {
            backgroundPill.addSubview(v)
        }

        NSLayoutConstraint.activate([
            backgroundPill.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundPill.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundPill.topAnchor.constraint(equalTo: topAnchor),
            backgroundPill.bottomAnchor.constraint(equalTo: bottomAnchor),

            chevronView.leadingAnchor.constraint(equalTo: backgroundPill.leadingAnchor, constant: 7),
            chevronView.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 11),
            chevronView.heightAnchor.constraint(equalToConstant: 11),

            folderView.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 6),
            folderView.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            folderView.widthAnchor.constraint(equalToConstant: 15),
            folderView.heightAnchor.constraint(equalToConstant: 15),

            titleLabel.leadingAnchor.constraint(equalTo: folderView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -4),

            addButton.trailingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: -4),
            addButton.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 18),
            addButton.heightAnchor.constraint(equalToConstant: 18),

            countPill.trailingAnchor.constraint(equalTo: backgroundPill.trailingAnchor, constant: -7),
            countPill.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            countPill.heightAnchor.constraint(equalToConstant: 17),
            countPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 22),

            countLabel.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: 6),
            countLabel.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -6),
            countLabel.centerYAnchor.constraint(equalTo: countPill.centerYAnchor)
        ])
    }

    @objc private func handleAddClicked() {
        onNewSpace?()
    }

    func configure(
        name: String,
        spaceCount: Int,
        containsActiveSpace: Bool,
        isExpanded: Bool,
        isHovered: Bool,
        isEditable: Bool,
        palette: WorkspaceTablePalette,
        onNewSpace: @escaping () -> Void
    ) {
        self.onNewSpace = onNewSpace
        backgroundPill.layer?.backgroundColor = isHovered ? palette.hoverFill.cgColor : NSColor.clear.cgColor

        chevronView.image = isExpanded ? Self.chevronDownImage : Self.chevronRightImage
        chevronView.contentTintColor = palette.mutedForeground

        folderView.image = containsActiveSpace ? Self.folderFillImage : Self.folderImage
        folderView.contentTintColor = containsActiveSpace ? palette.accent : palette.mutedForeground

        titleLabel.stringValue = name
        titleLabel.font = .systemFont(ofSize: 12.5, weight: containsActiveSpace ? .semibold : .medium)
        titleLabel.textColor = palette.foreground

        addButton.isHidden = !(isEditable && isHovered)
        addButton.contentTintColor = palette.mutedForeground

        let highlightBadge = !isExpanded && containsActiveSpace
        countLabel.stringValue = "\(spaceCount)"
        countLabel.textColor = highlightBadge ? palette.accent : palette.mutedForeground
        countPill.layer?.backgroundColor = (highlightBadge ? palette.activeBadgeFill : palette.badgeFill).cgColor
    }
}

private final class WorkspaceSpaceCellView: NSView {
    private let guideLine = NSView()
    private let backgroundPill = NSView()
    private let iconImageView = NSImageView()
    private let emojiLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let countPill = NSView()
    private let countLabel = NSTextField(labelWithString: "")

    private var pillLeadingConstraint: NSLayoutConstraint!
    private var emojiLeadingToIcon: NSLayoutConstraint!
    private var emojiLeadingToPill: NSLayoutConstraint!
    private var titleLeadingToEmoji: NSLayoutConstraint!
    private var titleLeadingToIcon: NSLayoutConstraint!
    private var titleTrailingToPill: NSLayoutConstraint!
    private var titleTrailingToCount: NSLayoutConstraint!

    private static let checkmarkImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
    private static let stackImage = NSImage(systemSymbolName: "square.stack", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11.5, weight: .regular))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        wantsLayer = true

        guideLine.wantsLayer = true
        guideLine.translatesAutoresizingMaskIntoConstraints = false
        addSubview(guideLine)

        backgroundPill.wantsLayer = true
        backgroundPill.layer?.cornerRadius = 8
        backgroundPill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundPill)

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.imageScaling = .scaleProportionallyDown

        emojiLabel.translatesAutoresizingMaskIntoConstraints = false
        emojiLabel.font = .systemFont(ofSize: 12.5)
        emojiLabel.alignment = .center

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countPill.wantsLayer = true
        countPill.layer?.cornerRadius = 8.5
        countPill.translatesAutoresizingMaskIntoConstraints = false

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.alignment = .center
        countPill.addSubview(countLabel)

        for v in [iconImageView, emojiLabel, titleLabel, countPill] {
            backgroundPill.addSubview(v)
        }

        pillLeadingConstraint = backgroundPill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
        emojiLeadingToIcon = emojiLabel.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 5)
        emojiLeadingToPill = emojiLabel.leadingAnchor.constraint(equalTo: backgroundPill.leadingAnchor, constant: 8)
        titleLeadingToEmoji = titleLabel.leadingAnchor.constraint(equalTo: emojiLabel.trailingAnchor, constant: 6)
        titleLeadingToIcon = titleLabel.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 7)
        titleTrailingToCount = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -6)
        titleTrailingToPill = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: backgroundPill.trailingAnchor, constant: -8)

        NSLayoutConstraint.activate([
            guideLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            guideLine.centerYAnchor.constraint(equalTo: centerYAnchor),
            guideLine.widthAnchor.constraint(equalToConstant: 1),
            guideLine.heightAnchor.constraint(equalToConstant: 22),

            pillLeadingConstraint,
            backgroundPill.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundPill.topAnchor.constraint(equalTo: topAnchor),
            backgroundPill.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconImageView.leadingAnchor.constraint(equalTo: backgroundPill.leadingAnchor, constant: 8),
            iconImageView.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 16),
            iconImageView.heightAnchor.constraint(equalToConstant: 16),

            emojiLabel.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            emojiLabel.widthAnchor.constraint(equalToConstant: 16),

            titleLabel.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),

            countPill.trailingAnchor.constraint(equalTo: backgroundPill.trailingAnchor, constant: -8),
            countPill.centerYAnchor.constraint(equalTo: backgroundPill.centerYAnchor),
            countPill.heightAnchor.constraint(equalToConstant: 17),
            countPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 22),

            countLabel.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: 6),
            countLabel.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -6),
            countLabel.centerYAnchor.constraint(equalTo: countPill.centerYAnchor)
        ])
    }

    func configure(
        name: String,
        emoji: String,
        isActive: Bool,
        isIndented: Bool,
        isHovered: Bool,
        openTabCount: Int?,
        palette: WorkspaceTablePalette
    ) {
        guideLine.isHidden = !isIndented
        guideLine.layer?.backgroundColor = palette.guideLine.cgColor
        pillLeadingConstraint.constant = isIndented ? 20 : 0

        if isActive {
            backgroundPill.layer?.backgroundColor = palette.activeFill.cgColor
        } else if isHovered {
            backgroundPill.layer?.backgroundColor = palette.hoverFill.cgColor
        } else {
            backgroundPill.layer?.backgroundColor = NSColor.clear.cgColor
        }

        let hasCustomEmoji = !emoji.isEmpty && emoji != ContainerConstants.defaultEmoji
        if isActive {
            iconImageView.isHidden = false
            iconImageView.image = Self.checkmarkImage
            iconImageView.contentTintColor = palette.accent

            if hasCustomEmoji {
                emojiLabel.isHidden = false
                emojiLabel.stringValue = emoji
                emojiLeadingToPill.isActive = false
                emojiLeadingToIcon.isActive = true
                titleLeadingToIcon.isActive = false
                titleLeadingToEmoji.isActive = true
            } else {
                emojiLabel.isHidden = true
                emojiLeadingToPill.isActive = false
                emojiLeadingToIcon.isActive = false
                titleLeadingToEmoji.isActive = false
                titleLeadingToIcon.isActive = true
            }
        } else if hasCustomEmoji {
            iconImageView.isHidden = true
            emojiLabel.isHidden = false
            emojiLabel.stringValue = emoji
            emojiLeadingToIcon.isActive = false
            emojiLeadingToPill.isActive = true
            titleLeadingToIcon.isActive = false
            titleLeadingToEmoji.isActive = true
        } else {
            iconImageView.isHidden = false
            iconImageView.image = Self.stackImage
            iconImageView.contentTintColor = palette.mutedForeground
            emojiLabel.isHidden = true
            emojiLeadingToIcon.isActive = false
            emojiLeadingToPill.isActive = false
            titleLeadingToEmoji.isActive = false
            titleLeadingToIcon.isActive = true
        }

        titleLabel.stringValue = name
        titleLabel.font = .systemFont(ofSize: 12.5, weight: isActive ? .semibold : .regular)
        titleLabel.textColor = palette.foreground

        if let openTabCount {
            countPill.isHidden = false
            countLabel.stringValue = "\(openTabCount)"
            countLabel.font = .systemFont(ofSize: 10.5, weight: isActive ? .semibold : .medium)
            countLabel.textColor = isActive ? palette.accent : palette.mutedForeground
            countPill.layer?.backgroundColor = (isActive ? palette.activeBadgeFill : palette.badgeFill).cgColor
            titleTrailingToPill.isActive = false
            titleTrailingToCount.isActive = true
        } else {
            countPill.isHidden = true
            titleTrailingToCount.isActive = false
            titleTrailingToPill.isActive = true
        }
    }
}

private final class WorkspaceEmptyHintCellView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11.5)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(palette: WorkspaceTablePalette) {
        label.stringValue = L10n.string("No spaces in group")
        label.textColor = palette.mutedForeground.withAlphaComponent(0.75)
    }
}
