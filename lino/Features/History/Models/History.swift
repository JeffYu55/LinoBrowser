import Foundation
import Observation
import SwiftData

/// SwiftData model for a browsing history entry
final class History: PersistentModel, Observable {
    private var _$backingData: any SwiftData.BackingData<History> = History.createBackingData()
    public var persistentBackingData: any SwiftData.BackingData<History> {
        get { _$backingData }
        set { _$backingData = newValue }
    }

    private let _$observationRegistrar = Observation.ObservationRegistrar()

    static var schemaMetadata: [SwiftData.Schema.PropertyMetadata] {
        [
            SwiftData.Schema.PropertyMetadata(
                name: "id",
                keypath: \History.id,
                defaultValue: nil,
                metadata: SwiftData.Schema.Attribute(.unique)
            ),
            SwiftData.Schema.PropertyMetadata(name: "url", keypath: \History.url, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "urlString", keypath: \History.urlString, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "title", keypath: \History.title, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "faviconURL", keypath: \History.faviconURL, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "faviconLocalFile", keypath: \History.faviconLocalFile, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "createdAt", keypath: \History.createdAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "visitCount", keypath: \History.visitCount, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "lastAccessedAt", keypath: \History.lastAccessedAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "containerID", keypath: \History.containerID, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(
                name: "container",
                keypath: \History.container,
                defaultValue: nil,
                metadata: SwiftData.Schema.Relationship(inverse: \TabContainer.history)
            )
        ]
    }

    required init(backingData: any SwiftData.BackingData<History>) {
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

    var url: URL {
        get {
            _$observationRegistrar.access(self, keyPath: \.url)
            return getValue(forKey: \.url)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.url) {
                setValue(forKey: \.url, to: newValue)
            }
        }
    }

    var urlString: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.urlString)
            return getValue(forKey: \.urlString)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.urlString) {
                setValue(forKey: \.urlString, to: newValue)
            }
        }
    }

    var title: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.title)
            return getValue(forKey: \.title)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.title) {
                setValue(forKey: \.title, to: newValue)
            }
        }
    }

    var faviconURL: URL {
        get {
            _$observationRegistrar.access(self, keyPath: \.faviconURL)
            return getValue(forKey: \.faviconURL)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.faviconURL) {
                setValue(forKey: \.faviconURL, to: newValue)
            }
        }
    }

    var faviconLocalFile: URL? {
        get {
            _$observationRegistrar.access(self, keyPath: \.faviconLocalFile)
            return getValue(forKey: \.faviconLocalFile)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.faviconLocalFile) {
                setValue(forKey: \.faviconLocalFile, to: newValue)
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

    var visitCount: Int {
        get {
            _$observationRegistrar.access(self, keyPath: \.visitCount)
            return getValue(forKey: \.visitCount)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.visitCount) {
                setValue(forKey: \.visitCount, to: newValue)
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

    var containerID: UUID? {
        get {
            _$observationRegistrar.access(self, keyPath: \.containerID)
            return getValue(forKey: \.containerID)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.containerID) {
                setValue(forKey: \.containerID, to: newValue)
            }
        }
    }

    var container: TabContainer? {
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
        url: URL,
        title: String,
        faviconURL: URL,
        faviconLocalFile: URL? = nil,
        createdAt: Date,
        lastAccessedAt: Date,
        visitCount: Int,
        containerID: UUID? = nil,
        container: TabContainer? = nil
    ) {
        _$backingData.setValue(forKey: \.id, to: id)
        _$backingData.setValue(forKey: \.url, to: url)
        _$backingData.setValue(forKey: \.urlString, to: url.absoluteString)
        _$backingData.setValue(forKey: \.title, to: title)
        _$backingData.setValue(forKey: \.faviconURL, to: faviconURL)
        _$backingData.setValue(forKey: \.createdAt, to: createdAt)
        _$backingData.setValue(forKey: \.lastAccessedAt, to: lastAccessedAt)
        _$backingData.setValue(forKey: \.visitCount, to: visitCount)
        _$backingData.setValue(forKey: \.faviconLocalFile, to: faviconLocalFile)
        _$backingData.setValue(forKey: \.containerID, to: containerID ?? container?.id)
        _$backingData.setValue(forKey: \.container, to: container)
    }
}
