import Foundation

/// One row from the current user's Background Task Management store.
/// System Settings → Login Items → Allow in the Background reads this store.
public struct BackgroundRegistration: Sendable, Equatable, Identifiable {
    public var id: String { uuid }
    public var uuid: String
    public var name: String
    public var identifier: String
    public var type: Int
    public var generation: Int
    public var bundleIdentifier: String?
    public var urlPath: String?
    public var executablePath: String?

    public init(
        uuid: String,
        name: String,
        identifier: String,
        type: Int,
        generation: Int,
        bundleIdentifier: String? = nil,
        urlPath: String? = nil,
        executablePath: String? = nil
    ) {
        self.uuid = uuid
        self.name = name
        self.identifier = identifier
        self.type = type
        self.generation = generation
        self.bundleIdentifier = bundleIdentifier
        self.urlPath = urlPath
        self.executablePath = executablePath
    }
}

/// An extra background registration for an app that already has one.
public struct BackgroundLeftover: Sendable, Equatable, Identifiable {
    public var id: String { uuid }
    public var uuid: String
    public var name: String
    public var identifier: String
    public var detail: String
    /// User LaunchAgent to nest under the kept app so launchd does not recreate a second row.
    public var plistPath: String?
    public var keepBundleIdentifier: String?

    public init(
        uuid: String,
        name: String,
        identifier: String,
        detail: String,
        plistPath: String? = nil,
        keepBundleIdentifier: String? = nil
    ) {
        self.uuid = uuid
        self.name = name
        self.identifier = identifier
        self.detail = detail
        self.plistPath = plistPath
        self.keepBundleIdentifier = keepBundleIdentifier
    }
}

/// Decides which same-name background rows are leftovers. Does not touch disk.
public enum BackgroundRegistrationCleaner {
    /// App, login item, agent, legacy agent, legacy daemon. Embedded helpers stay out of this list.
    static let rowTypes: Set<Int> = [2, 4, 8, 65_544, 65_552]

    public static let sameAppDetail = "Extra registration for the same app"
    public static let missingAppDetail = "Background item whose app is gone"

    public static func leftovers(
        in items: [BackgroundRegistration],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [BackgroundLeftover] {
        let rows = items.filter { rowTypes.contains($0.type) && !isApple($0) && !isPlaceholderName($0.name) }
        let groups = Dictionary(grouping: rows) { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var found: [BackgroundLeftover] = []
        for (_, group) in groups where group.count > 1 {
            let apps = group.filter { $0.type == 2 }
            if let keeper = apps.max(by: { rank($0, fileExists: fileExists) < rank($1, fileExists: fileExists) }) {
                let keeperApp = resolvedApp(keeper)
                for other in group where other.uuid != keeper.uuid {
                    let otherApp = resolvedApp(other)
                    let sameApp = keeperApp != nil && otherApp == keeperApp
                    let missing = targetIsMissing(other, fileExists: fileExists)
                    guard sameApp || missing else { continue }
                    found.append(
                        BackgroundLeftover(
                            uuid: other.uuid,
                            name: other.name,
                            identifier: other.identifier,
                            detail: sameApp ? sameAppDetail : missingAppDetail,
                            plistPath: userLaunchAgentPath(other.urlPath),
                            keepBundleIdentifier: keeper.bundleIdentifier
                        )
                    )
                }
            } else if group.allSatisfy({ targetIsMissing($0, fileExists: fileExists) }) {
                for item in group {
                    found.append(
                        BackgroundLeftover(
                            uuid: item.uuid,
                            name: item.name,
                            identifier: item.identifier,
                            detail: missingAppDetail,
                            plistPath: userLaunchAgentPath(item.urlPath),
                            keepBundleIdentifier: nil
                        )
                    )
                }
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func resolvedApp(_ item: BackgroundRegistration) -> String? {
        if let exe = item.executablePath, let app = appBundlePath(exe) { return app }
        if let url = item.urlPath, let app = appBundlePath(url) { return app }
        return nil
    }

    static func appBundlePath(_ path: String) -> String? {
        let standard = URL(fileURLWithPath: path).standardizedFileURL.path
        var built = ""
        for part in standard.split(separator: "/") {
            built += "/" + part
            if part.hasSuffix(".app") { return built }
        }
        return nil
    }

    private static func rank(_ item: BackgroundRegistration, fileExists: (String) -> Bool) -> Int {
        let exists = resolvedApp(item).map(fileExists) ?? false
        return (exists ? 1_000_000 : 0) + item.generation
    }

    private static func targetIsMissing(_ item: BackgroundRegistration, fileExists: (String) -> Bool) -> Bool {
        if let exe = item.executablePath { return !fileExists(exe) }
        if let app = resolvedApp(item) { return !fileExists(app) }
        if let url = item.urlPath, url.hasSuffix(".plist") { return !fileExists(url) }
        return false
    }

    private static func isApple(_ item: BackgroundRegistration) -> Bool {
        if item.bundleIdentifier?.hasPrefix("com.apple.") == true { return true }
        if item.identifier.contains("com.apple.") { return true }
        return false
    }

    private static func isPlaceholderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "$null" || trimmed == "(null)"
    }

    private static func userLaunchAgentPath(_ path: String?) -> String? {
        guard let path, path.contains("/Library/LaunchAgents/"), path.hasSuffix(".plist") else { return nil }
        return path
    }
}

/// Reads the current user's BTM store and removes leftover Launch Agent files.
/// The store file itself is not writable by other apps, even as root.
public enum BackgroundItemStore {
    public static let databaseBlockedMessage = "macOS does not let another app edit the Login Items database. Switch the extra row off in System Settings → General → Login Items & Extensions."

    enum RemovalStep: Equatable {
        case nest(path: String, bundleIdentifier: String)
        case trash(path: String)
        case blocked(name: String)
    }

    public enum StoreError: Error, LocalizedError, Sendable {
        case missingStore
        case unreadable
        case cancelled
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .missingStore: "Background item database was not found."
            case .unreadable: "Background item database could not be read."
            case .cancelled: "Authentication cancelled"
            case .failed(let message): message
            }
        }
    }

    public static func leftovers() -> [BackgroundLeftover] {
        guard let data = try? loadStoreData() else { return [] }
        let items = (try? registrations(from: data)) ?? []
        return BackgroundRegistrationCleaner.leftovers(in: items)
    }

    public static func removeLeftovers() async throws -> MacCareActionReport {
        try await Task.detached(priority: .userInitiated) {
            try removeLeftoversSync()
        }.value
    }

    static func currentUserStoreURL() -> URL? {
        guard let uid = generatedUID()?.uppercased() else { return nil }
        let directory = URL(fileURLWithPath: "/private/var/db/com.apple.backgroundtaskmanagement", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        return files
            .filter { $0.pathExtension == "btm" && $0.lastPathComponent.uppercased().contains(uid) }
            .max { version(of: $0) < version(of: $1) }
    }

    static func registrations(from data: Data) throws -> [BackgroundRegistration] {
        let objects = try archiveObjects(from: data)
        return recordIndexes(in: objects).compactMap { registration(at: $0, objects: objects) }
    }

    static func removing(uuids: Set<String>, from data: Data) throws -> Data {
        let plist = try mutableArchive(from: data)
        guard let objects = plist["$objects"] as? NSMutableArray else { throw StoreError.unreadable }
        let drop = Set(recordIndexes(in: objects).filter { index in
            guard let item = registration(at: index, objects: objects) else { return false }
            return uuids.contains(item.uuid.lowercased())
        })
        guard !drop.isEmpty else {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        }
        for case let dict as NSMutableDictionary in objects {
            guard let list = dict["NS.objects"] as? NSMutableArray else { continue }
            let kept = list.compactMap { $0 as Any }.filter { value in
                guard let index = uidValue(value) else { return true }
                return !drop.contains(index)
            }
            list.removeAllObjects()
            kept.forEach { list.add($0) }
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    // MARK: - Store IO

    static func removalSteps(for items: [BackgroundLeftover]) -> [RemovalStep] {
        items.map { item in
            if let path = item.plistPath, isAgentPlist(path) {
                if let bundle = item.keepBundleIdentifier, !bundle.isEmpty {
                    return .nest(path: path, bundleIdentifier: bundle)
                }
                return .trash(path: path)
            }
            return .blocked(name: item.name)
        }
    }

    /// Launch Agent / Daemon plists only. Never the Background Task Management database.
    static func isAgentPlist(_ path: String) -> Bool {
        let standard = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standard.hasSuffix(".plist") else { return false }
        guard !standard.contains("/com.apple.backgroundtaskmanagement/") else { return false }
        guard !standard.contains(".app/Contents/") else { return false }
        return standard.contains("/Library/LaunchAgents/") || standard.contains("/Library/LaunchDaemons/")
    }

    private static func removeLeftoversSync() throws -> MacCareActionReport {
        let items = leftovers()
        guard !items.isEmpty else {
            return MacCareActionReport(steps: [
                MacCareActionStep(id: "background-none", title: "No duplicate background items", succeeded: true)
            ])
        }
        let planned = removalSteps(for: items)
        var nested: [String] = []
        var trashed: [String] = []
        var blocked: [String] = []
        var systemPlists: [String] = []

        for step in planned {
            switch step {
            case .nest(let path, let bundle):
                associateLaunchAgent(at: path, bundleIdentifier: bundle)
                reloadAgent(at: path)
                nested.append((launchLabel(at: path) ?? URL(fileURLWithPath: path).lastPathComponent))
            case .trash(let path):
                if needsRoot(path) {
                    systemPlists.append(path)
                } else if trashUserAgent(at: path) {
                    trashed.append(URL(fileURLWithPath: path).lastPathComponent)
                } else {
                    blocked.append(URL(fileURLWithPath: path).lastPathComponent)
                }
            case .blocked(let name):
                blocked.append(name)
            }
        }

        if !systemPlists.isEmpty {
            try removeSystemAgents(at: systemPlists)
            trashed.append(contentsOf: systemPlists.map { URL(fileURLWithPath: $0).lastPathComponent })
        }

        var steps: [MacCareActionStep] = []
        if !nested.isEmpty {
            steps.append(MacCareActionStep(
                id: "background-nested",
                title: "Kept the extra agent under its app",
                succeeded: true,
                detail: nested.sorted().joined(separator: ", ")
            ))
        }
        if !trashed.isEmpty {
            steps.append(MacCareActionStep(
                id: "background-trashed",
                title: "Moved leftover agents to Trash",
                succeeded: true,
                detail: trashed.sorted().joined(separator: ", ")
            ))
        }
        if !blocked.isEmpty {
            steps.append(MacCareActionStep(
                id: "background-blocked",
                title: databaseBlockedMessage,
                succeeded: false,
                detail: blocked.sorted().joined(separator: ", ")
            ))
        }
        return MacCareActionReport(steps: steps)
    }

    private static func needsRoot(_ path: String) -> Bool {
        !path.contains("/Users/")
    }

    private static func trashUserAgent(at path: String) -> Bool {
        guard isAgentPlist(path), !needsRoot(path) else { return false }
        if let label = launchLabel(at: path) {
            _ = run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

    private static func reloadAgent(at path: String) {
        guard !needsRoot(path), let label = launchLabel(at: path) else { return }
        let domain = "gui/\(getuid())"
        _ = run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        _ = run("/bin/launchctl", ["bootstrap", domain, path])
    }

    private static func launchLabel(at path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = dict["Label"] as? String,
              !label.isEmpty
        else { return nil }
        return label
    }

    private static func removeSystemAgents(at paths: [String]) throws {
        let lines = paths.filter(isAgentPlist).filter(needsRoot).map { path in
            let quoted = shellQuoted(path)
            let label = launchLabel(at: path).map { "launchctl bootout system/\($0) || true\n" } ?? ""
            return """
            \(label)rm -f \(quoted)
            """
        }
        guard !lines.isEmpty else { return }
        let script = "set -e\n" + lines.joined(separator: "\n")
        let (status, stdout, stderr) = try runPrivileged(script)
        if status != 0 {
            let combined = (stderr + "\n" + stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            if combined.localizedCaseInsensitiveContains("cancel") || combined.contains("(-128)") {
                throw StoreError.cancelled
            }
            throw StoreError.failed(databaseBlockedMessage)
        }
    }

    private static func loadStoreData() throws -> Data {
        guard let url = currentUserStoreURL() else { throw StoreError.missingStore }
        return try Data(contentsOf: url)
    }

    private static func associateLaunchAgent(at path: String, bundleIdentifier: String) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isWritableFile(atPath: path),
              let data = try? Data(contentsOf: url),
              var dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return }
        var ids = dict["AssociatedBundleIdentifiers"] as? [String] ?? []
        guard !ids.contains(bundleIdentifier) else { return }
        ids.append(bundleIdentifier)
        dict["AssociatedBundleIdentifiers"] = ids
        guard let out = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return }
        try? out.write(to: url, options: .atomic)
    }

    private static func generatedUID() -> String? {
        let (status, stdout, _) = run("/usr/bin/dscl", [".", "-read", "/Users/\(NSUserName())", "GeneratedUID"])
        guard status == 0 else { return nil }
        return stdout.split(separator: "\n").first.flatMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : String(value)
        }
    }

    private static func version(of url: URL) -> Int {
        let name = url.deletingPathExtension().lastPathComponent
        guard let marker = name.range(of: "-v") else { return 0 }
        let rest = name[marker.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        return Int(digits) ?? 0
    }

    // MARK: - Archive walking

    private static func mutableArchive(from data: Data) throws -> NSMutableDictionary {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: &format
        ) as? NSMutableDictionary else {
            throw StoreError.unreadable
        }
        return plist
    }

    private static func archiveObjects(from data: Data) throws -> NSArray {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? NSDictionary,
              let objects = plist["$objects"] as? NSArray
        else { throw StoreError.unreadable }
        return objects
    }

    private static func recordIndexes(in objects: NSArray) -> [Int] {
        guard objects.count > 1,
              let store = objects[1] as? NSDictionary,
              let recordsIndex = uidValue(store["records"] as Any),
              recordsIndex < objects.count,
              let records = objects[recordsIndex] as? NSDictionary,
              let list = records["NS.objects"] as? NSArray
        else { return [] }
        return list.compactMap { uidValue($0) }.filter { $0 > 0 && $0 < objects.count }
    }

    private static func registration(at index: Int, objects: NSArray) -> BackgroundRegistration? {
        guard let record = objects[index] as? NSDictionary,
              let uuid = uuidString(record["uuid"], objects: objects)
        else { return nil }
        let name = string(record["name"], objects: objects) ?? ""
        let identifier = string(record["identifier"], objects: objects) ?? ""
        guard !name.isEmpty, !identifier.isEmpty else { return nil }
        return BackgroundRegistration(
            uuid: uuid.lowercased(),
            name: name,
            identifier: identifier,
            type: (record["type"] as? NSNumber)?.intValue ?? 0,
            generation: (record["generation"] as? NSNumber)?.intValue ?? 0,
            bundleIdentifier: string(record["bundleIdentifier"], objects: objects),
            urlPath: filePath(record["url"], objects: objects),
            executablePath: string(record["executablePath"], objects: objects)
        )
    }

    private static func string(_ value: Any?, objects: NSArray) -> String? {
        guard let value, let resolved = resolve(value, objects: objects) as? String else { return nil }
        if resolved.isEmpty || resolved == "$null" || resolved == "(null)" { return nil }
        return resolved
    }

    private static func filePath(_ value: Any?, objects: NSArray) -> String? {
        guard let value, let resolved = resolve(value, objects: objects) else { return nil }
        if let text = resolved as? String { return path(from: text) }
        if let dict = resolved as? NSDictionary {
            if let relative = string(dict["NS.relative"], objects: objects) { return path(from: relative) }
        }
        return nil
    }

    private static func path(from text: String) -> String? {
        if text.hasPrefix("file:") {
            return URL(string: text)?.path
        }
        return text
    }

    private static func uuidString(_ value: Any?, objects: NSArray) -> String? {
        guard let value, let resolved = resolve(value, objects: objects) as? NSDictionary,
              let data = resolved["NS.uuidbytes"] as? Data,
              data.count == 16
        else { return nil }
        return data.withUnsafeBytes { raw -> String? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let bytes = uuid_t(
                base[0], base[1], base[2], base[3],
                base[4], base[5], base[6], base[7],
                base[8], base[9], base[10], base[11],
                base[12], base[13], base[14], base[15]
            )
            return UUID(uuid: bytes).uuidString
        }
    }

    private static func resolve(_ value: Any, objects: NSArray) -> Any? {
        guard let index = uidValue(value), index < objects.count else { return value }
        return objects[index]
    }

    /// `CFKeyedArchiverUID` has no public accessor. Its description is `{value = 3}`.
    static func uidValue(_ value: Any) -> Int? {
        let text = String(describing: value)
        guard text.contains("CFKeyedArchiverUID"),
              let range = text.range(of: "value = ")
        else { return nil }
        let digits = text[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    private static func run(_ executable: String, _ arguments: [String]) -> (Int32, String, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (-1, "", error.localizedDescription)
        }
        return (
            process.terminationStatus,
            String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
            String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        )
    }

    private static func runPrivileged(_ shell: String) throws -> (Int32, String, String) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("luma-btm-\(UUID().uuidString).sh")
        try shell.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let appleScript = "do shell script \"/bin/bash \(shellQuoted(url.path))\" with administrator privileges"
        return run("/usr/bin/osascript", ["-e", appleScript])
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
