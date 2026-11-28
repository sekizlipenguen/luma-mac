import AppKit
import Foundation
import LumaCore
import Observation

/// Full Disk Access and related TCC helpers. Never fakes access.
@MainActor
@Observable
public final class PermissionGate {
    public static let shared = PermissionGate()

    public private(set) var lastProbeSucceeded: Bool = false
    public private(set) var lastProbeDetail: String = ""

    private init() {}

    /// Probe a known TCC-protected location. Success does not guarantee all paths are readable.
    public func refreshFullDiskAccessProbe() {
        let probe = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Safari")
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: probe.path)
            lastProbeSucceeded = true
            lastProbeDetail = "Able to list ~/Library/Safari (Full Disk Access likely granted)."
        } catch {
            lastProbeSucceeded = false
            lastProbeDetail = "Cannot list ~/Library/Safari — grant Full Disk Access for complete scans. (\(error.localizedDescription))"
        }
    }

    public func openFullDiskAccessSettings() {
        // System Settings → Privacy & Security → Full Disk Access
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}

/// Whether the embedded Finder Sync extension is enabled for this user.
public enum FinderExtensionGate {
    public static let bundleIdentifier = "dev.luma.app.findersync"

    public static func registerEmbeddedExtension() {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return }
        let appex = plugins.appendingPathComponent("LumaFinderSync.appex")
        guard FileManager.default.fileExists(atPath: appex.path) else { return }
        _ = runPluginkit(["-a", appex.path])
    }

    /// `+` in pluginkit means the user turned the extension on.
    public static func isEnabled() -> Bool {
        let output = runPluginkit(["-m", "-A", "-i", bundleIdentifier])
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains(bundleIdentifier) else { continue }
            return trimmed.hasPrefix("+")
        }
        return false
    }

    private static func runPluginkit(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return ""
        }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
