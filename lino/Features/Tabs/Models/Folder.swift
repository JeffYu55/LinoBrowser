import Foundation
import Observation
import SwiftData

// MARK: - Folder

final class Folder: ObservableObject, Identifiable, PersistentModel, Observable {
    private var _$backingData: any SwiftData.BackingData<Folder> = Folder.createBackingData()
    public var persistentBackingData: any SwiftData.BackingData<Folder> {
        get { _$backingData }
        set { _$backingData = newValue }
    }

    private let _$observationRegistrar = Observation.ObservationRegistrar()

    static var schemaMetadata: [SwiftData.Schema.PropertyMetadata] {
        [
            SwiftData.Schema.PropertyMetadata(name: "id", keypath: \Folder.id, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "name", keypath: \Folder.name, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "isOpened", keypath: \Folder.isOpened, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(
                name: "container",
                keypath: \Folder.container,
                defaultValue: nil,
                metadata: SwiftData.Schema.Relationship(inverse: \TabContainer.folders)
            )
        ]
    }

    required init(backingData: any SwiftData.BackingData<Folder>) {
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

    var isOpened: Bool {
        get {
            _$observationRegistrar.access(self, keyPath: \.isOpened)
            return getValue(forKey: \.isOpened)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.isOpened) {
                setValue(forKey: \.isOpened, to: newValue)
            }
        }
    }

    var container: TabContainer {
        get {
            _$observationRegistrar.access(self, keyPath: \.container)
            return getValue(forKey: \.container)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.container) {
                setValue(forKey: \.container, to: newValue)
            }
        }
    }

    init(
        id: UUID = UUID(),
        name: String,
        isOpened: Bool = false,
        container: TabContainer
    ) {
        _$backingData.setValue(forKey: \.id, to: UUID())
        _$backingData.setValue(forKey: \.name, to: name)
        _$backingData.setValue(forKey: \.isOpened, to: isOpened)
        _$backingData.setValue(forKey: \.container, to: container)
    }
}
