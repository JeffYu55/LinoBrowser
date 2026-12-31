import Foundation
import Observation
import SwiftData

// MARK: - TabContainer

final class TabContainer: ObservableObject, Identifiable, PersistentModel, Observable {
    private var _$backingData: any SwiftData.BackingData<TabContainer> = TabContainer.createBackingData()
    public var persistentBackingData: any SwiftData.BackingData<TabContainer> {
        get { _$backingData }
        set { _$backingData = newValue }
    }

    private let _$observationRegistrar = Observation.ObservationRegistrar()

    static var schemaMetadata: [SwiftData.Schema.PropertyMetadata] {
        [
            SwiftData.Schema.PropertyMetadata(name: "id", keypath: \TabContainer.id, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "name", keypath: \TabContainer.name, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "emoji", keypath: \TabContainer.emoji, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "createdAt", keypath: \TabContainer.createdAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "lastAccessedAt", keypath: \TabContainer.lastAccessedAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "isEphemeral", keypath: \TabContainer.isEphemeral, defaultValue: false, metadata: nil),
            SwiftData.Schema.PropertyMetadata(
                name: "tabs",
                keypath: \TabContainer.tabs,
                defaultValue: [Tab](),
                metadata: SwiftData.Schema.Relationship(deleteRule: .cascade)
            ),
            SwiftData.Schema.PropertyMetadata(
                name: "folders",
                keypath: \TabContainer.folders,
                defaultValue: [Folder](),
                metadata: SwiftData.Schema.Relationship(deleteRule: .cascade)
            ),
            SwiftData.Schema.PropertyMetadata(
                name: "history",
                keypath: \TabContainer.history,
                defaultValue: [History](),
                metadata: SwiftData.Schema.Relationship()
            )
        ]
    }

    required init(backingData: any SwiftData.BackingData<TabContainer>) {
        _$backingData = backingData
    }

    var id: UUID {
        get {
            _$observationRegistrar.access(self, keyPath: \.id)
            return getValue(forKey: \.id)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.id) {
                setValue(forKey: \.id, to: newValue)
            }
        }
    }

    var name: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.name)
            return getValue(forKey: \.name)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.name) {
                setValue(forKey: \.name, to: newValue)
            }
        }
    }

    var emoji: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.emoji)
            return getValue(forKey: \.emoji)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.emoji) {
                setValue(forKey: \.emoji, to: newValue)
            }
        }
    }

    var createdAt: Date {
        get {
            _$observationRegistrar.access(self, keyPath: \.createdAt)
            return getValue(forKey: \.createdAt)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.createdAt) {
                setValue(forKey: \.createdAt, to: newValue)
            }
        }
    }

    var lastAccessedAt: Date {
        get {
            _$observationRegistrar.access(self, keyPath: \.lastAccessedAt)
            return getValue(forKey: \.lastAccessedAt)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.lastAccessedAt) {
                setValue(forKey: \.lastAccessedAt, to: newValue)
            }
        }
    }

    var isEphemeral: Bool {
        get {
            _$observationRegistrar.access(self, keyPath: \.isEphemeral)
            return getValue(forKey: \.isEphemeral)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.isEphemeral) {
                setValue(forKey: \.isEphemeral, to: newValue)
            }
        }
    }

    var tabs: [Tab] {
        get {
            _$observationRegistrar.access(self, keyPath: \.tabs)
            return getValue(forKey: \.tabs)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.tabs) {
                setValue(forKey: \.tabs, to: newValue)
            }
        }
    }

    var folders: [Folder] {
        get {
            _$observationRegistrar.access(self, keyPath: \.folders)
            return getValue(forKey: \.folders)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.folders) {
                setValue(forKey: \.folders, to: newValue)
            }
        }
    }

    var history: [History] {
        get {
            _$observationRegistrar.access(self, keyPath: \.history)
            return getValue(forKey: \.history)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.history) {
                setValue(forKey: \.history, to: newValue)
            }
        }
    }

    init(
        id: UUID = UUID(),
        name: String = "Default",
        isActive: Bool = true,
        emoji: String = "💩",
        isEphemeral: Bool = false
    ) {
        let nowDate = Date()
        _$backingData.setValue(forKey: \.id, to: id)
        _$backingData.setValue(forKey: \.name, to: name)
        _$backingData.setValue(forKey: \.emoji, to: emoji)
        _$backingData.setValue(forKey: \.createdAt, to: nowDate)
        _$backingData.setValue(forKey: \.lastAccessedAt, to: nowDate)
        _$backingData.setValue(forKey: \.isEphemeral, to: isEphemeral)
        _$backingData.setValue(forKey: \.tabs, to: [Tab]())
        _$backingData.setValue(forKey: \.folders, to: [Folder]())
        _$backingData.setValue(forKey: \.history, to: [History]())
    }

    func reorderTabs(from: Tab, to: Tab) {
        guard from.id != to.id else { return }

        var sectionTabs = tabs
            .filter { $0.type == to.type }
            .sorted(by: Tab.sidebarSortOrder)

        guard let toIndex = sectionTabs.firstIndex(where: { $0.id == to.id }) else { return }

        if let fromIndex = sectionTabs.firstIndex(where: { $0.id == from.id }) {
            guard fromIndex != toIndex else { return }
            let moved = sectionTabs.remove(at: fromIndex)
            sectionTabs.insert(moved, at: toIndex)
        } else {
            sectionTabs.insert(from, at: toIndex)
        }

        let maxOrder = max(sectionTabs.count, sectionTabs.map(\.order).max() ?? sectionTabs.count)
        for (offset, tab) in sectionTabs.enumerated() {
            let newOrder = maxOrder - offset
            if tab.order != newOrder {
                tab.order = newOrder
            }
        }
    }

    func moveTabToEndOfSection(_ tab: Tab, section: TabSection) {
        moveTabToSection(tab, section: section, atStart: false)
    }

    func moveTabToSection(_ tab: Tab, section: TabSection, atStart: Bool) {
        let newType = tabType(for: section)
        let sectionTabs = tabs
            .filter { $0.type == newType && $0.id != tab.id }
            .sorted(by: Tab.sidebarSortOrder)

        if tab.type != newType {
            tab.type = newType
            switch newType {
            case .pinned, .fav:
                tab.savedURL = tab.url
            case .normal:
                tab.savedURL = nil
            }
        }

        if atStart, let maxOrder = sectionTabs.first?.order {
            if tab.order <= maxOrder {
                tab.order = maxOrder + 1
            }
        } else if !atStart, let minOrder = sectionTabs.last?.order {
            if tab.order >= minOrder {
                tab.order = minOrder - 1
            }
        } else {
            let maxOrder = tabs.map(\.order).max() ?? 0
            tab.order = maxOrder + 1
        }
    }
}
