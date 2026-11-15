import Foundation

/// ディレクトリ形式のプロジェクト（*.lecturecapture）
///
/// ```
/// Name.lecturecapture/
/// ├── source.mov
/// ├── events.json
/// ├── project.json
/// └── exports/
///     ├── tutorial.mp4
///     └── guide/{guide.md, images/step-01.png ...}
/// ```
public struct ProjectBundle: Sendable, Equatable {
    public static let fileExtension = "lecturecapture"

    public let url: URL

    public init(url: URL) { self.url = url }

    public var sourceVideoURL: URL { url.appendingPathComponent("source.mov") }
    public var eventsURL: URL { url.appendingPathComponent("events.json") }
    public var projectURL: URL { url.appendingPathComponent("project.json") }
    public var exportsURL: URL { url.appendingPathComponent("exports", isDirectory: true) }
    public var defaultVideoExportURL: URL { exportsURL.appendingPathComponent("tutorial.mp4") }
    public var defaultGuideURL: URL { exportsURL.appendingPathComponent("guide", isDirectory: true) }

    public var name: String { url.deletingPathExtension().lastPathComponent }

    /// 保存先ディレクトリ内に重複しない名前でプロジェクトフォルダを作る。
    public static func createUnique(in directory: URL, baseName: String) throws -> ProjectBundle {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = sanitizeFileName(baseName)
        var candidate = directory.appendingPathComponent("\(safe).\(fileExtension)", isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(safe)-\(n).\(fileExtension)", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        return ProjectBundle(url: candidate)
    }

    public static func sanitizeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let cleaned = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    public static func timestampName(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Recording-\(f.string(from: date))"
    }

    // MARK: - JSON

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public func saveEvents(_ log: EventLog) throws {
        try Self.encoder().encode(log).write(to: eventsURL, options: .atomic)
    }

    public func loadEvents() throws -> EventLog {
        do {
            return try JSONDecoder().decode(EventLog.self, from: Data(contentsOf: eventsURL))
        } catch {
            throw LectureError.invalidProject("events.json: \(error.localizedDescription)")
        }
    }

    public func saveEdits(_ edits: ProjectEdits) throws {
        try Self.encoder().encode(edits).write(to: projectURL, options: .atomic)
    }

    /// project.json があれば読み、なければイベントから初期値を作る。
    public func loadEdits(events: EventLog) throws -> ProjectEdits {
        if FileManager.default.fileExists(atPath: projectURL.path) {
            do {
                var edits = try JSONDecoder().decode(ProjectEdits.self, from: Data(contentsOf: projectURL))
                edits.reconcile(with: events.events)
                return edits
            } catch {
                throw LectureError.invalidProject("project.json: \(error.localizedDescription)")
            }
        }
        return ProjectEdits.makeDefault(title: name, events: events.events)
    }

    public func validate() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceVideoURL.path) else {
            throw LectureError.invalidProject("source.mov がありません")
        }
        guard fm.fileExists(atPath: eventsURL.path) else {
            throw LectureError.invalidProject("events.json がありません")
        }
    }
}
