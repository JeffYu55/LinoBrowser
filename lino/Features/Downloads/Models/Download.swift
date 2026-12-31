import Foundation
import Observation
import SwiftData

enum DownloadStatus: String, Codable {
    case pending
    case downloading
    case completed
    case failed
    case cancelled
}

final class Download: ObservableObject, Identifiable, PersistentModel, Observable {
    private var _$backingData: any SwiftData.BackingData<Download> = Download.createBackingData()
    public var persistentBackingData: any SwiftData.BackingData<Download> {
        get { _$backingData }
        set { _$backingData = newValue }
    }

    private let _$observationRegistrar = Observation.ObservationRegistrar()

    static var schemaMetadata: [SwiftData.Schema.PropertyMetadata] {
        [
            SwiftData.Schema.PropertyMetadata(name: "id", keypath: \Download.id, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "originalURL", keypath: \Download.originalURL, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "originalURLString", keypath: \Download.originalURLString, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "fileName", keypath: \Download.fileName, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "fileSize", keypath: \Download.fileSize, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "downloadedBytes", keypath: \Download.downloadedBytes, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "status", keypath: \Download.status, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "progress", keypath: \Download.progress, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "destinationURL", keypath: \Download.destinationURL, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "createdAt", keypath: \Download.createdAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "completedAt", keypath: \Download.completedAt, defaultValue: nil, metadata: nil),
            SwiftData.Schema.PropertyMetadata(name: "error", keypath: \Download.error, defaultValue: nil, metadata: nil)
        ]
    }

    required init(backingData: any SwiftData.BackingData<Download>) {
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

    var originalURL: URL {
        get {
            _$observationRegistrar.access(self, keyPath: \.originalURL)
            return getValue(forKey: \.originalURL)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.originalURL) {
                setValue(forKey: \.originalURL, to: newValue)
            }
        }
    }

    var originalURLString: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.originalURLString)
            return getValue(forKey: \.originalURLString)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.originalURLString) {
                setValue(forKey: \.originalURLString, to: newValue)
            }
        }
    }

    var fileName: String {
        get {
            _$observationRegistrar.access(self, keyPath: \.fileName)
            return getValue(forKey: \.fileName)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.fileName) {
                setValue(forKey: \.fileName, to: newValue)
            }
        }
    }

    var fileSize: Int64 {
        get {
            _$observationRegistrar.access(self, keyPath: \.fileSize)
            return getValue(forKey: \.fileSize)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.fileSize) {
                setValue(forKey: \.fileSize, to: newValue)
            }
        }
    }

    var downloadedBytes: Int64 {
        get {
            _$observationRegistrar.access(self, keyPath: \.downloadedBytes)
            return getValue(forKey: \.downloadedBytes)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.downloadedBytes) {
                setValue(forKey: \.downloadedBytes, to: newValue)
            }
        }
    }

    var status: DownloadStatus {
        get {
            _$observationRegistrar.access(self, keyPath: \.status)
            return getValue(forKey: \.status)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.status) {
                setValue(forKey: \.status, to: newValue)
            }
        }
    }

    var progress: Double {
        get {
            _$observationRegistrar.access(self, keyPath: \.progress)
            return getValue(forKey: \.progress)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.progress) {
                setValue(forKey: \.progress, to: newValue)
            }
        }
    }

    var destinationURL: URL? {
        get {
            _$observationRegistrar.access(self, keyPath: \.destinationURL)
            return getValue(forKey: \.destinationURL)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.destinationURL) {
                setValue(forKey: \.destinationURL, to: newValue)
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

    var completedAt: Date? {
        get {
            _$observationRegistrar.access(self, keyPath: \.completedAt)
            return getValue(forKey: \.completedAt)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.completedAt) {
                setValue(forKey: \.completedAt, to: newValue)
            }
        }
    }

    var error: String? {
        get {
            _$observationRegistrar.access(self, keyPath: \.error)
            return getValue(forKey: \.error)
        }
        set {
            _$observationRegistrar.withMutation(of: self, keyPath: \.error) {
                setValue(forKey: \.error, to: newValue)
            }
        }
    }

    @Published var isActive: Bool = false
    @Published var displayProgress: Double = 0.0
    @Published var displayDownloadedBytes: Int64 = 0
    @Published var displayFileSize: Int64 = 0

    init(
        id: UUID = UUID(),
        originalURL: URL,
        fileName: String,
        fileSize: Int64 = 0
    ) {
        _$backingData.setValue(forKey: \.id, to: id)
        _$backingData.setValue(forKey: \.originalURL, to: originalURL)
        _$backingData.setValue(forKey: \.originalURLString, to: originalURL.absoluteString)
        _$backingData.setValue(forKey: \.fileName, to: fileName)
        _$backingData.setValue(forKey: \.fileSize, to: fileSize)
        _$backingData.setValue(forKey: \.downloadedBytes, to: Int64(0))
        _$backingData.setValue(forKey: \.status, to: DownloadStatus.pending)
        _$backingData.setValue(forKey: \.progress, to: 0.0)
        _$backingData.setValue(forKey: \.destinationURL, to: nil as URL?)
        _$backingData.setValue(forKey: \.createdAt, to: Date())
        _$backingData.setValue(forKey: \.completedAt, to: nil as Date?)
        _$backingData.setValue(forKey: \.error, to: nil as String?)

        // Initialize published properties
        self.displayFileSize = fileSize
        self.displayDownloadedBytes = 0
        self.displayProgress = 0.0
    }

    func updateProgress(downloadedBytes: Int64, totalBytes: Int64) {
        self.downloadedBytes = downloadedBytes
        if totalBytes > 0 {
            self.fileSize = totalBytes
        }
        let resolvedTotal = totalBytes > 0 ? totalBytes : self.fileSize
        let nextProgress = resolvedTotal > 0 ? Double(downloadedBytes) / Double(resolvedTotal) : 0.0
        self.progress = nextProgress

        let applyDisplay = {
            if self.displayDownloadedBytes != downloadedBytes {
                self.displayDownloadedBytes = downloadedBytes
            }
            if self.displayFileSize != resolvedTotal {
                self.displayFileSize = resolvedTotal
            }
            if abs(self.displayProgress - nextProgress) > 0.002 {
                self.displayProgress = nextProgress
            }
        }
        if Thread.isMainThread {
            applyDisplay()
        } else {
            DispatchQueue.main.async(execute: applyDisplay)
        }
    }

    func markCompleted(destinationURL: URL) {
        self.status = .completed
        self.progress = 1.0
        self.destinationURL = destinationURL
        self.completedAt = Date()
        self.isActive = false
    }

    func markFailed(error: String) {
        self.status = .failed
        self.error = error
        self.isActive = false
    }

    func markCancelled() {
        self.status = .cancelled
        self.isActive = false
    }

    var formattedFileSize: String {
        return ByteCountFormatter.string(
            fromByteCount: displayFileSize > 0 ? displayFileSize : fileSize,
            countStyle: .file
        )
    }

    var formattedDownloadedSize: String {
        return ByteCountFormatter.string(fromByteCount: displayDownloadedBytes, countStyle: .file)
    }
}
