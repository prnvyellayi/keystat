import Foundation
import KeystatCore

/// Reads the live files editor extensions keep in the spool folder, one per editor window.
///
/// The files are written by another program, so nothing about them is trusted: only small regular
/// files owned by this user are read, symlinks are refused, and the contents go through
/// `EditorHint.parse`.
public enum EditorHintReader {
    /// The hint written last among all editor windows, or nil if there is none that parses.
    public static func newest(in directory: URL = SpoolIngester.defaultDirectory, now: Date = Date()) -> EditorHint? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        var newest: EditorHint?
        for name in names {
            guard let writer = writer(fileName: name),
                  let data = read(directory.appendingPathComponent(name).path),
                  // A hint must come from the file that carries its writer's name.
                  let hint = EditorHint.parse(data, now: now), hint.writer == writer
            else { continue }
            if newest.map({ hint.time > $0.time }) ?? true { newest = hint }
        }
        return newest
    }

    /// `<lowercase uuid>.live`
    static func writer(fileName: String) -> String? {
        let parts = fileName.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "live", EditorRecord.isWriterID(String(parts[0])) else { return nil }
        return String(parts[0])
    }

    /// The contents of a small regular file owned by this user, or nil.
    private static func read(_ path: String) -> Data? {
        // O_NOFOLLOW refuses a symlink; O_NONBLOCK keeps a pipe planted under this name from hanging the open.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        // Checked on the open file, so it cannot be swapped between the check and the read.
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_size > 0, info.st_size <= off_t(EditorHint.maximumBytes) else { return nil }
        var buffer = [UInt8](repeating: 0, count: EditorHint.maximumBytes)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return nil }
        return Data(buffer[0..<count])
    }
}
