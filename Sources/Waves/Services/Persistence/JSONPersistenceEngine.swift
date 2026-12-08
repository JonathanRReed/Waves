import Foundation
import OSLog

enum JSONPersistenceLoadResult<Value> {
  case missing
  case loaded(Value)
  case recoveredFromCorruption
}

/// An unreadable store file that Waves replaced with defaults.
struct CorruptFileRecovery: Equatable, Sendable {
  /// Where the unreadable file was kept; nil when it could not be kept.
  let backupURL: URL?
}

struct JSONPersistenceCodec<Value>: @unchecked Sendable {
  let encode: (Value) throws -> Data
  let decode: (Data) throws -> Value
}

/// Shared bounded JSON persistence mechanics for every Waves state payload.
/// Store wrappers retain their existing public protocols and supply only the
/// payload-specific codec and first-launch default behavior.
final class JSONPersistenceEngine<Value: Sendable>: @unchecked Sendable {
  static var standardMaximumFileSize: Int64 { 10 * 1024 * 1024 }

  let url: URL

  private let fileManager: FileManager
  private let maximumFileSize: Int64
  private let displayName: String
  private let logger = Logger(subsystem: "com.jonathanreed.Waves", category: "Persistence")
  private let queue: DispatchQueue
  private let codec: JSONPersistenceCodec<Value>
  private let writeData: PersistenceDataWrite
  private let writer: CoalescingPersistenceWriter<Value>
  private var corruptFileRecovery: CorruptFileRecovery?

  init(
    url: URL,
    queueLabel: String,
    displayName: String,
    maximumFileSize: Int64 = JSONPersistenceEngine.standardMaximumFileSize,
    fileManager: FileManager = .default,
    writeData: @escaping PersistenceDataWrite = PrivateAtomicPersistenceFile.write,
    codec: JSONPersistenceCodec<Value>
  ) {
    self.url = url
    self.fileManager = fileManager
    self.maximumFileSize = maximumFileSize
    self.displayName = displayName
    self.codec = codec
    self.writeData = writeData
    let queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
    self.queue = queue
    self.writer = CoalescingPersistenceWriter(queue: queue) { value in
      try writeData(codec.encode(value), url)
    }

    do {
      try PersistenceSecurity.preparePrivateDirectory(
        url.deletingLastPathComponent(),
        fileManager: fileManager
      )
    } catch {
      logger.error("Failed to prepare private \(displayName) directory: \(error.localizedDescription)")
    }
  }

  func load() -> JSONPersistenceLoadResult<Value> {
    load(from: url)
  }

  func load(from fileURL: URL) -> JSONPersistenceLoadResult<Value> {
    queue.sync {
      do {
        let data = try BoundedRegularFileReader.read(
          from: fileURL,
          maximumBytes: Int(clamping: maximumFileSize),
          requiredPermissions: 0o600
        )
        return .loaded(try codec.decode(data))
      } catch BoundedRegularFileReaderError.missing {
        return .missing
      } catch {
        logger.warning(
          "Failed to load \(self.displayName): \(error.localizedDescription). Preserving file and using defaults."
        )
        let shouldPreserve =
          (error as? BoundedRegularFileReaderError)?.shouldPreserveAtPath ?? true
        corruptFileRecovery = CorruptFileRecovery(
          backupURL: shouldPreserve ? preserveCorruptFile(at: fileURL) : nil
        )
        return .recoveredFromCorruption
      }
    }
  }

  func save(_ value: Value) async throws {
    do {
      try await writer.save(value)
    } catch {
      logger.error("Failed to save \(self.displayName): \(error.localizedDescription)")
      throw error
    }
  }

  func flush() async throws {
    do {
      try await writer.flush()
    } catch {
      logger.error("Failed to flush \(self.displayName): \(error.localizedDescription)")
      throw error
    }
  }

  func writeSynchronously(_ value: Value) throws {
    try queue.sync {
      try writeData(codec.encode(value), url)
    }
  }

  func consumeCorruptFileRecovery() -> CorruptFileRecovery? {
    queue.sync {
      defer { corruptFileRecovery = nil }
      return corruptFileRecovery
    }
  }

  func clear() {
    queue.sync {
      try? fileManager.removeItem(at: url)
    }
  }

  /// Moves the file to the first free `.corrupt` name, so an earlier backup
  /// is never replaced. Returns nil when the file could not be kept.
  private func preserveCorruptFile(at fileURL: URL) -> URL? {
    for attempt in 1...100 {
      let backupURL =
        attempt == 1
        ? fileURL.appendingPathExtension("corrupt")
        : fileURL.appendingPathExtension("\(attempt).corrupt")
      guard !fileManager.fileExists(atPath: backupURL.path) else { continue }
      do {
        try fileManager.moveItem(at: fileURL, to: backupURL)
      } catch {
        logger.error("Failed to preserve unreadable \(self.displayName) file: \(error.localizedDescription)")
        return nil
      }
      try? PersistenceSecurity.setPrivateFilePermissions(backupURL, fileManager: fileManager)
      logger.warning("Moved unreadable \(self.displayName) file to \(backupURL.lastPathComponent)")
      return backupURL
    }
    logger.error("Failed to preserve unreadable \(self.displayName) file: no free backup name")
    return nil
  }
}

enum PersistenceLocation {
  static func applicationSupportDirectory(fileManager: FileManager) -> URL {
    if let supportDirectory = fileManager.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first {
      return supportDirectory.appendingPathComponent("Waves", isDirectory: true)
    }
    return fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".Waves", isDirectory: true)
  }
}
