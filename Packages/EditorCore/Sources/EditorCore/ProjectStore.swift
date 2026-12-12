import Foundation

/// Saving and loading a project package (design doc §3.1):
///
///     My Video.vedproj/
///       project.json          ← the whole editable model
///       log/operations.jsonl  ← audit log, one transaction per line (FLOW-004)
///       cache/, media/, recordings/, exports/   (created later, as needed)
public enum ProjectStore {
    public static let fileExtension = "vedproj"

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]   // readable and diff-friendly
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Writes project.json atomically (to a temp file, then renamed over the old one), so a
    /// crash mid-save never leaves a half-written project.
    public static func save(_ project: Project, to package: URL) throws {
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let data = try encoder().encode(project)
        try data.write(to: package.appending(path: "project.json"), options: .atomic)
    }

    public static func load(from package: URL) throws -> Project {
        let data = try Data(contentsOf: package.appending(path: "project.json"))
        var project = try decoder().decode(Project.self, from: data)
        project.migrate()
        return project
    }

    /// Appends one transaction to the audit log.
    public static func appendToLog(_ tx: Transaction, in package: URL) throws {
        let dir = package.appending(path: "log")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "operations.jsonl")
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]                    // one line per transaction
        var line = try e.encode(tx)
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url)
        }
    }

    /// The audit log, oldest first. Lines that can't be read (e.g. written by an older or newer
    /// version) are skipped. Empty when there's no log yet.
    public static func readLog(in package: URL) -> [Transaction] {
        guard let data = try? Data(contentsOf: package.appending(path: "log/operations.jsonl")) else { return [] }
        return readLog(data)
    }

    public static func readLog(_ data: Data) -> [Transaction] {
        let d = decoder()
        return data.split(separator: 0x0A).compactMap { try? d.decode(Transaction.self, from: Data($0)) }
    }
}
