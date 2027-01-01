import AppKit
import Foundation

struct SpaceGroup: Codable, Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var isExpanded: Bool
    var order: Int

    init(
        id: UUID = UUID(),
        name: String,
        isExpanded: Bool = true,
        order: Int = 0
    ) {
        self.id = id
        self.name = name
        self.isExpanded = isExpanded
        self.order = order
    }
}

private struct PersistedSpaceGroupsData: Codable, Sendable {
    var groups: [SpaceGroup] = []
    /// Space UUID string -> Group UUID string
    var spaceGroupMap: [String: String] = [:]
}

/// Persists custom Space Groups and Space-to-Group assignments in
/// `Application Support/Lino/SpaceGroups.json` without altering SwiftData schemas.
@MainActor
final class SpaceGroupStore: ObservableObject {
    static let shared = SpaceGroupStore()

    private let fileURL: URL
    private let fileManager = FileManager.default
    private let writesSynchronously: Bool
    private let saveQueue = DispatchQueue(label: "com.linobrowser.spacegroups.save", qos: .utility)
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var lifecycleObservers: [NSObjectProtocol] = []

    @Published private(set) var groups: [SpaceGroup] = []
    /// O(1) lookup from Space ID -> Group ID (always validated against `groups`).
    @Published private(set) var spaceToGroupID: [UUID: UUID] = [:]
    private var groupIndexByID: [UUID: Int] = [:]

    init(fileURL: URL? = nil, writesSynchronously: Bool? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.writesSynchronously = writesSynchronously ?? true
        } else {
            let appSupport = AppSupportMigrator.migrateIfNeeded()
            self.fileURL = appSupport.appendingPathComponent("SpaceGroups.json")
            self.writesSynchronously = writesSynchronously ?? false
        }
        loadFromDisk()
        installLifecycleFlushObservers()
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func installLifecycleFlushObservers() {
        guard !writesSynchronously else { return }
        let names: [Notification.Name] = [
            NSApplication.willTerminateNotification,
            NSApplication.willResignActiveNotification
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.flushToDisk()
                }
            }
            lifecycleObservers.append(token)
        }
    }

    // MARK: - Queries (O(1) per Space)

    func groupID(for spaceID: UUID) -> UUID? {
        guard let gid = spaceToGroupID[spaceID], groupIndexByID[gid] != nil else {
            return nil
        }
        return gid
    }

    func group(for spaceID: UUID) -> SpaceGroup? {
        guard let gid = spaceToGroupID[spaceID],
              let idx = groupIndexByID[gid],
              idx < groups.count
        else {
            return nil
        }
        return groups[idx]
    }

    func group(withID id: UUID) -> SpaceGroup? {
        guard let idx = groupIndexByID[id], idx < groups.count else {
            return nil
        }
        return groups[idx]
    }

    func group(named rawName: String) -> SpaceGroup? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return groups.first { $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    // MARK: - Group Mutations

    @discardableResult
    func createGroup(name: String, isExpanded: Bool = true) -> SpaceGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? L10n.string("New Group") : trimmed
        let nextOrder = (groups.map(\.order).max() ?? -1) + 1
        let created = SpaceGroup(name: finalName, isExpanded: isExpanded, order: nextOrder)
        groups.append(created)
        normalizeAndIndexGroups()
        scheduleSaveToDisk()
        return created
    }

    @discardableResult
    func findOrCreateGroup(name: String, isExpanded: Bool = true) -> SpaceGroup {
        if let existing = group(named: name) {
            return existing
        }
        return createGroup(name: name, isExpanded: isExpanded)
    }

    func renameGroup(_ groupID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = groupIndexByID[groupID],
              groups[idx].name != trimmed
        else { return }
        groups[idx].name = trimmed
        scheduleSaveToDisk()
    }

    func toggleExpanded(_ groupID: UUID) {
        guard let idx = groupIndexByID[groupID] else { return }
        groups[idx].isExpanded.toggle()
        scheduleSaveToDisk()
    }

    func setExpanded(_ expanded: Bool, for groupID: UUID) {
        guard let idx = groupIndexByID[groupID],
              groups[idx].isExpanded != expanded
        else { return }
        groups[idx].isExpanded = expanded
        scheduleSaveToDisk()
    }

    func setAllExpanded(_ expanded: Bool) {
        var changed = false
        for idx in groups.indices where groups[idx].isExpanded != expanded {
            groups[idx].isExpanded = expanded
            changed = true
        }
        if changed {
            scheduleSaveToDisk()
        }
    }

    func moveGroup(_ groupID: UUID, direction: Int) {
        guard direction != 0,
              let idx = groupIndexByID[groupID]
        else { return }
        let targetIdx = idx + (direction < 0 ? -1 : 1)
        guard targetIdx >= 0, targetIdx < groups.count else { return }
        groups.swapAt(idx, targetIdx)
        for i in groups.indices {
            groups[i].order = i
        }
        rebuildGroupIndex()
        scheduleSaveToDisk()
    }

    /// Deletes a group and returns all its member Spaces back to Ungrouped (Spaces are never deleted).
    func deleteGroup(_ groupID: UUID) {
        guard groupIndexByID[groupID] != nil else { return }
        groups.removeAll { $0.id == groupID }
        for i in groups.indices {
            groups[i].order = i
        }
        spaceToGroupID = spaceToGroupID.filter { $0.value != groupID }
        rebuildGroupIndex()
        scheduleSaveToDisk()
    }

    // MARK: - Space Assignment Mutations

    func assignSpace(_ spaceID: UUID, to targetGroupID: UUID?) {
        if let targetGroupID {
            guard groupIndexByID[targetGroupID] != nil else { return }
            guard spaceToGroupID[spaceID] != targetGroupID else { return }
            spaceToGroupID[spaceID] = targetGroupID
        } else {
            guard spaceToGroupID.removeValue(forKey: spaceID) != nil else { return }
        }
        scheduleSaveToDisk()
    }

    func assignSpaces(_ spaceIDs: [UUID], to targetGroupID: UUID?) {
        if let targetGroupID, groupIndexByID[targetGroupID] == nil {
            return
        }
        var changed = false
        for spaceID in spaceIDs {
            if let targetGroupID {
                if spaceToGroupID[spaceID] != targetGroupID {
                    spaceToGroupID[spaceID] = targetGroupID
                    changed = true
                }
            } else if spaceToGroupID.removeValue(forKey: spaceID) != nil {
                changed = true
            }
        }
        if changed {
            scheduleSaveToDisk()
        }
    }

    func removeSpace(_ spaceID: UUID) {
        guard spaceToGroupID.removeValue(forKey: spaceID) != nil else { return }
        scheduleSaveToDisk()
    }

    @discardableResult
    func pruneOrphanedSpaces(keeping validSpaceIDs: Set<UUID>) -> Int {
        guard !validSpaceIDs.isEmpty else { return 0 }
        let before = spaceToGroupID.count
        let filtered = spaceToGroupID.filter { validSpaceIDs.contains($0.key) && groupIndexByID[$0.value] != nil }
        guard filtered.count != before else { return 0 }
        spaceToGroupID = filtered
        scheduleSaveToDisk()
        return before - filtered.count
    }

    // MARK: - Tree Partitioning Helper (O(N + G), zero SwiftData `.tabs` faults)

    struct SpaceSnapshot {
        let id: UUID
        let name: String
        let emoji: String
        let container: TabContainer

        init(container: TabContainer) {
            self.id = container.id
            self.name = container.name
            self.emoji = container.emoji
            self.container = container
        }
    }

    struct PartitionedWorkspaceTree {
        struct GroupBucket: Identifiable {
            let group: SpaceGroup
            let spaces: [SpaceSnapshot]
            let containsActiveSpace: Bool

            var id: UUID { group.id }
        }

        let groupBuckets: [GroupBucket]
        let ungroupedSpaces: [SpaceSnapshot]
        let matchedSpaceCount: Int
    }

    /// Partitions pre-snapshotted Spaces into ordered Group buckets + Ungrouped Spaces in a single O(N + G) pass
    /// with ZERO SwiftData `PersistentModel` property reads or `.tabs` relationship faults.
    func partitionSnapshots(
        _ orderedSnapshots: [SpaceSnapshot],
        activeContainerID: UUID?,
        searchQuery: String = ""
    ) -> PartitionedWorkspaceTree {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFiltering = !trimmedQuery.isEmpty

        var groupNameMatches: Set<UUID> = []
        if isFiltering {
            for group in groups where group.name.localizedCaseInsensitiveContains(trimmedQuery) {
                groupNameMatches.insert(group.id)
            }
        }

        var bucketsByGroupID: [UUID: [SpaceSnapshot]] = [:]
        bucketsByGroupID.reserveCapacity(groups.count)
        var activeGroupID: UUID?
        var ungrouped: [SpaceSnapshot] = []
        ungrouped.reserveCapacity(orderedSnapshots.count)
        var matchedCount = 0

        let mapping = spaceToGroupID
        let validGroups = groupIndexByID

        for (zeroBasedIdx, snapshot) in orderedSnapshots.enumerated() {
            let rawGID = mapping[snapshot.id]
            let assignedGroupID = (rawGID != nil && validGroups[rawGID!] != nil) ? rawGID : nil
            if isFiltering {
                let numberString = String(zeroBasedIdx + 1)
                let matchesSpace = snapshot.name.localizedCaseInsensitiveContains(trimmedQuery)
                    || numberString.contains(trimmedQuery)
                    || (!snapshot.emoji.isEmpty && snapshot.emoji.contains(trimmedQuery))
                let matchesParentGroup = assignedGroupID.map { groupNameMatches.contains($0) } ?? false
                guard matchesSpace || matchesParentGroup else { continue }
            }

            matchedCount += 1
            if let gid = assignedGroupID {
                bucketsByGroupID[gid, default: []].append(snapshot)
                if snapshot.id == activeContainerID {
                    activeGroupID = gid
                }
            } else {
                ungrouped.append(snapshot)
            }
        }

        var resolvedBuckets: [PartitionedWorkspaceTree.GroupBucket] = []
        resolvedBuckets.reserveCapacity(groups.count)
        for group in groups {
            let memberSpaces = bucketsByGroupID[group.id] ?? []
            if isFiltering, memberSpaces.isEmpty, !groupNameMatches.contains(group.id) {
                continue
            }
            resolvedBuckets.append(
                PartitionedWorkspaceTree.GroupBucket(
                    group: group,
                    spaces: memberSpaces,
                    containsActiveSpace: activeGroupID == group.id
                )
            )
        }

        return PartitionedWorkspaceTree(
            groupBuckets: resolvedBuckets,
            ungroupedSpaces: ungrouped,
            matchedSpaceCount: matchedCount
        )
    }

    func partitionContainers(
        _ orderedContainers: [TabContainer],
        activeContainerID: UUID?,
        searchQuery: String = ""
    ) -> PartitionedWorkspaceTree {
        partitionSnapshots(
            orderedContainers.map(SpaceSnapshot.init(container:)),
            activeContainerID: activeContainerID,
            searchQuery: searchQuery
        )
    }

    static func openTabCount(in container: TabContainer) -> Int {
        container.tabs.reduce(into: 0) { count, tab in
            if tab.type == .normal {
                count += 1
            }
        }
    }

    // MARK: - Persistence

    private func normalizeAndIndexGroups() {
        groups.sort {
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        for i in groups.indices {
            groups[i].order = i
        }
        rebuildGroupIndex()
    }

    private func rebuildGroupIndex() {
        var map: [UUID: Int] = [:]
        map.reserveCapacity(groups.count)
        for (idx, g) in groups.enumerated() {
            map[g.id] = idx
        }
        groupIndexByID = map
    }

    private func snapshotPayload() -> PersistedSpaceGroupsData {
        var rawMap: [String: String] = [:]
        rawMap.reserveCapacity(spaceToGroupID.count)
        for (spaceID, groupID) in spaceToGroupID where groupIndexByID[groupID] != nil {
            rawMap[spaceID.uuidString] = groupID.uuidString
        }
        return PersistedSpaceGroupsData(groups: groups, spaceGroupMap: rawMap)
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedSpaceGroupsData.self, from: data)
        else {
            groups = []
            spaceToGroupID = [:]
            groupIndexByID = [:]
            return
        }
        groups = decoded.groups
        normalizeAndIndexGroups()

        var map: [UUID: UUID] = [:]
        map.reserveCapacity(decoded.spaceGroupMap.count)
        for (rawSpaceID, rawGroupID) in decoded.spaceGroupMap {
            if let spaceUUID = UUID(uuidString: rawSpaceID),
               let groupUUID = UUID(uuidString: rawGroupID),
               groupIndexByID[groupUUID] != nil
            {
                map[spaceUUID] = groupUUID
            }
        }
        spaceToGroupID = map
    }

    private func scheduleSaveToDisk() {
        if writesSynchronously {
            writePayloadSync(snapshotPayload())
            return
        }
        pendingSaveWorkItem?.cancel()
        let payload = snapshotPayload()
        let destination = fileURL
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSaveWorkItem = nil
            self?.saveQueue.async {
                Self.writePayload(payload, to: destination)
            }
        }
        pendingSaveWorkItem = work
        // Coalesce rapid fold/assign bursts off @MainActor so clicks never stall on APFS fsync.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func flushToDisk() {
        guard let work = pendingSaveWorkItem else { return }
        work.cancel()
        pendingSaveWorkItem = nil
        writePayloadSync(snapshotPayload())
    }

    private func writePayloadSync(_ payload: PersistedSpaceGroupsData) {
        Self.writePayload(payload, to: fileURL, fileManager: fileManager)
    }

    private nonisolated static func writePayload(
        _ payload: PersistedSpaceGroupsData,
        to fileURL: URL,
        fileManager: FileManager = .default
    ) {
        let dir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
