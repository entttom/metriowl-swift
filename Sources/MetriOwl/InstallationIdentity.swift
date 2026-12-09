import Foundation

/// The random id of this installation.
///
/// MetriOwl counts installations, not people. The id is generated once, stored in a file that is excluded from
/// backups and never derived from device data. The file is the same one the MetriOwl integration guide recommended
/// for the Aptabase SDK wrapper (`Application Support/analytics-installation-id`), so an app that switches from the
/// Aptabase SDK keeps counting the same installation: no gap, no duplicate user.
public enum InstallationIdentity {
    /// Name of the file in the Application Support directory.
    public static let fileName = "analytics-installation-id"

    /// Whether the server accepts the id: 8 to 64 characters of `A-Z a-z 0-9 _ -`.
    public static func isValid(_ id: String) -> Bool {
        guard (8 ... 64).contains(id.utf8.count) else { return false }
        return id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte == 0x2D
        }
    }

    /// The default location of the id file.
    public static func defaultFileURL() -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return directory.appendingPathComponent(fileName)
    }

    /// Reads the stored id (from the Aptabase wrapper or from an earlier MetriOwl run) or creates and stores a new one.
    /// - Parameters:
    ///   - fileURL: The id file. Defaults to ``defaultFileURL()``.
    ///   - override: An id the app passes explicitly; it wins and is stored.
    public static func resolve(fileURL: URL = defaultFileURL(), override: String? = nil) -> String {
        if let override, isValid(override) {
            if stored(at: fileURL) != override { write(override, to: fileURL) }
            return override
        }
        if let existing = stored(at: fileURL) {
            return existing
        }
        let id = UUID().uuidString.lowercased()
        write(id, to: fileURL)
        return id
    }

    /// Forgets the id (analytics switched off, user asks for a reset).
    public static func reset(fileURL: URL = defaultFileURL()) {
        try? FileManager.default.removeItem(at: fileURL)
    }

    static func stored(at fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValid(text) else { return nil }
        return text
    }

    private static func write(_ id: String, to fileURL: URL) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(id.utf8).write(to: fileURL, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = fileURL
        try? file.setResourceValues(values)
    }
}
