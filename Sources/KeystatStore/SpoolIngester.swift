import Foundation
import KeystatCore

/// Takes in what the editor extension wrote to the spool folder.
///
/// The extension appends one JSON line per language per minute to `<writer>.<n>.jsonl`. This reads
/// each file from where it last stopped, validates every line, and stores the counts. The live
/// files beside them (`<writer>.live`, see `EditorHintReader`) are not records and are skipped. Files are
/// written by another program, so nothing about them is trusted: only regular files owned by this
/// user are read, sizes are capped, and a line that does not parse is skipped.
public struct SpoolIngester {
    /// `KEYSTAT_SPOOL` overrides the location, for tests and simulated data.
    public static var defaultDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["KEYSTAT_SPOOL"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return Store.dataDirectory.appendingPathComponent("spool", isDirectory: true)
    }

    /// A spool file larger than this is not from the extension, which rolls its files well before.
    public static let maximumFileBytes = 4 * 1024 * 1024
    /// A fully read file is removed once it has not been written to for this long.
    public static let keepIdleFilesFor: TimeInterval = 24 * 3600

    public struct Result: Equatable {
        public var records = 0
        /// Lines that were not valid records.
        public var rejected = 0
        /// Files left alone: not a regular file, wrong owner, too large, or misnamed.
        public var skippedFiles = 0
    }

    public let directory: URL
    private let store: Store

    public init(store: Store, directory: URL = SpoolIngester.defaultDirectory) {
        self.store = store
        self.directory = directory
    }

    /// Reads whatever is new. Safe to call often: with nothing new it only lists the folder.
    @discardableResult
    public func ingest(now: Date = Date()) throws -> Result {
        var result = Result()
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return result }

        for name in names.sorted() {
            // Live state is not records. It is read elsewhere; here it is only cleared away once stale.
            if Self.isLiveFile(name) {
                removeIdleLiveFile(name, now: now)
                continue
            }
            guard let (writer, number) = Self.parse(fileName: name) else {
                result.skippedFiles += 1
                continue
            }
            let path = directory.appendingPathComponent(name).path
            // lstat, so a symlink is seen as a symlink and refused.
            guard let attributes = try? manager.attributesOfItem(atPath: path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let size = (attributes[.size] as? NSNumber)?.intValue, size <= Self.maximumFileBytes
            else {
                result.skippedFiles += 1
                continue
            }

            let offset = try store.editorOffset(writer: writer, file: number)
            if size > offset, let handle = FileHandle(forReadingAtPath: path) {
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                let data = handle.readData(ofLength: size - offset)
                // Take whole lines only; a line still being written is left for next time.
                if let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) {
                    let complete = data[data.startIndex...lastNewline]
                    var records: [EditorRecord] = []
                    for line in String(decoding: complete, as: UTF8.self).split(separator: "\n") {
                        // A record must come from the file that carries its writer's name.
                        if let record = EditorRecord.parse(line, now: now), record.writer == writer {
                            records.append(record)
                        } else {
                            result.rejected += 1
                        }
                    }
                    try store.ingest(records, writer: writer, file: number, offset: offset + complete.count)
                    result.records += records.count
                }
            }

            // The extension has moved on from a file once it is idle; everything in it is stored.
            let modified = attributes[.modificationDate] as? Date ?? now
            if try store.editorOffset(writer: writer, file: number) >= size,
               now.timeIntervalSince(modified) > Self.keepIdleFilesFor {
                try? manager.removeItem(atPath: path)
            }
        }
        return result
    }

    /// An editor window's live-state file, or the temporary file it is replaced through.
    static func isLiveFile(_ name: String) -> Bool {
        name.hasSuffix(".live") || name.hasSuffix(".live.tmp")
    }

    /// A window that closed without cleaning up leaves its live file behind.
    private func removeIdleLiveFile(_ name: String, now: Date) {
        let path = directory.appendingPathComponent(name).path
        // lstat: a symlink is judged, and removed, as itself.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attributes[.type] as? FileAttributeType, type == .typeRegular || type == .typeSymbolicLink,
              let modified = attributes[.modificationDate] as? Date,
              now.timeIntervalSince(modified) > Self.keepIdleFilesFor else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// `<lowercase uuid>.<n>.jsonl`
    static func parse(fileName: String) -> (writer: String, number: Int)? {
        let parts = fileName.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "jsonl", EditorRecord.isWriterID(String(parts[0])),
              parts[1].count <= 6, let number = Int(parts[1]), number >= 0 else { return nil }
        return (String(parts[0]), number)
    }
}
