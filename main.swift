import Cocoa

// MARK: - Discovery Source

enum DiscoverySource: String {
    case crontab
    case periodicScripts
    case userLaunchAgent
    case systemLaunchAgent
    case systemLaunchDaemon
    case brewService
    case mcpClaude
    case mcpCursor

    var menuSection: String {
        switch self {
        case .crontab, .periodicScripts: return "CRON JOBS"
        case .userLaunchAgent: return "USER LAUNCH AGENTS"
        case .systemLaunchAgent, .systemLaunchDaemon: return "SYSTEM SERVICES"
        case .brewService: return "BREW SERVICES"
        case .mcpClaude: return "MCP SERVERS — CLAUDE"
        case .mcpCursor: return "MCP SERVERS — CURSOR"
        }
    }

    var isSystem: Bool {
        self == .systemLaunchAgent || self == .systemLaunchDaemon
    }
}

// MARK: - Discovered Item

struct DiscoveredItem {
    let name: String
    let source: DiscoverySource
    let identifier: String
    let detail: String?
    let intervalMinutes: Int
    let staleThresholdMinutes: Int

    func toJobConfig() -> JobConfig {
        let jobType: JobType
        switch source {
        case .crontab, .periodicScripts:
            jobType = .cron
        case .userLaunchAgent, .systemLaunchAgent, .systemLaunchDaemon, .brewService:
            jobType = .launchd
        case .mcpClaude, .mcpCursor:
            jobType = .mcp
        }
        return JobConfig(
            name: name,
            type: jobType,
            identifier: identifier,
            expectedIntervalMinutes: intervalMinutes,
            staleThresholdMinutes: staleThresholdMinutes
        )
    }
}

// MARK: - Job Configuration (kept for status checking)

struct JobConfig {
    let name: String
    let type: JobType
    let identifier: String
    let expectedIntervalMinutes: Int
    let staleThresholdMinutes: Int
}

enum JobType {
    case cron
    case launchd
    case mcp
}

// MARK: - Job Status

enum JobStatus {
    case ok(lastRun: Date?, pid: Int?, detail: String?)
    case stale(lastRun: Date, minutesAgo: Int)
    case failed(exitCode: Int, lastRun: Date?, reason: String?)
    case notRunning
    case unknown(reason: String)
}

extension JobStatus {
    var isHealthy: Bool {
        if case .ok = self { return true }
        return false
    }
    var isFailed: Bool {
        switch self {
        case .failed, .notRunning: return true
        default: return false
        }
    }
    var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
    var reason: String? {
        switch self {
        case .failed(_, _, let r): return r
        case .stale(_, let m): return "Last ran \(m / 60)h \(m % 60)m ago"
        case .notRunning: return "Process not found"
        case .unknown(let r): return r
        default: return nil
        }
    }
}

// MARK: - Cron Schedule Parser

func cronIntervalMinutes(_ fields: [String]) -> Int {
    guard fields.count >= 5 else { return 1440 }
    let (minute, hour, dom, _, dow) = (fields[0], fields[1], fields[2], fields[3], fields[4])

    if minute.hasPrefix("*/"), let n = Int(minute.dropFirst(2)), n > 0 { return n }
    if hour.hasPrefix("*/"), let n = Int(hour.dropFirst(2)), n > 0 { return n * 60 }
    if dom != "*" { return 43200 }
    if dow != "*" { return 10080 }
    if hour != "*" { return 1440 }
    if minute != "*" { return 60 }
    return 1
}

// MARK: - Discovery: crontab -l

func discoverCrontab() -> [DiscoveredItem] {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/crontab")
    process.arguments = ["-l"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return [] }

    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    var items: [DiscoveredItem] = []

    for line in output.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

        let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard parts.count >= 6 else { continue }

        let scheduleFields = Array(parts[0..<5])
        let command = parts[5...].joined(separator: " ")
        let interval = cronIntervalMinutes(scheduleFields)
        let stale = interval > 0 ? Int(Double(interval) * 1.1) : 0

        // Extract stamp-file identifier if present: > .../.cron-stamps/<id>.last_run
        var stampId: String? = nil
        if let range = command.range(of: ".cron-stamps/") {
            let after = command[range.upperBound...]
            if let dotRange = after.range(of: ".last_run") {
                stampId = String(after[after.startIndex..<dotRange.lowerBound])
            }
        }

        // Derive display name from script path
        let displayName: String
        if let scriptPath = command.components(separatedBy: "&&").first?.trimmingCharacters(in: .whitespaces) {
            let pathParts = scriptPath.components(separatedBy: "/")
            displayName = pathParts.last?.components(separatedBy: .whitespaces).first ?? command.prefix(40).description
        } else {
            displayName = String(command.prefix(40))
        }

        let schedule = scheduleFields.joined(separator: " ")
        items.append(DiscoveredItem(
            name: displayName,
            source: .crontab,
            identifier: stampId ?? displayName,
            detail: schedule,
            intervalMinutes: interval,
            staleThresholdMinutes: stale
        ))
    }

    if !items.isEmpty { print("[discovery] crontab: \(items.count) entries") }
    return items
}

// MARK: - Discovery: /etc/periodic

func discoverPeriodicScripts() -> [DiscoveredItem] {
    let fm = FileManager.default
    var items: [DiscoveredItem] = []

    let periods: [(String, Int)] = [("daily", 1440), ("weekly", 10080), ("monthly", 43200)]
    for (period, interval) in periods {
        let dir = "/etc/periodic/\(period)"
        guard let scripts = try? fm.contentsOfDirectory(atPath: dir) else { continue }
        for script in scripts {
            items.append(DiscoveredItem(
                name: "\(period)/\(script)",
                source: .periodicScripts,
                identifier: "\(period)-\(script)",
                detail: period,
                intervalMinutes: interval,
                staleThresholdMinutes: Int(Double(interval) * 1.1)
            ))
        }
    }

    if !items.isEmpty { print("[discovery] periodic: \(items.count) scripts") }
    return items
}

// MARK: - Discovery: LaunchAgents / LaunchDaemons

func discoverLaunchItems(directory: URL, source: DiscoverySource) -> [DiscoveredItem] {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }

    var items: [DiscoveredItem] = []
    for file in files where file.pathExtension == "plist" {
        guard let plist = NSDictionary(contentsOf: file) else { continue }

        let label = plist["Label"] as? String ?? file.deletingPathExtension().lastPathComponent

        // Determine interval
        var interval = 0
        var stale = 0
        if let startInterval = plist["StartInterval"] as? Int {
            interval = startInterval / 60
            stale = Int(Double(interval) * 1.1)
        } else if plist["StartCalendarInterval"] != nil {
            // Calendar-based: approximate as daily
            interval = 1440
            stale = 1500
        }
        // KeepAlive or no interval = daemon (interval stays 0)

        // Display name: strip reverse-DNS prefix (e.g., "com.foo.bar.baz" -> "bar.baz")
        var displayName = label
        let dotParts = label.components(separatedBy: ".")
        if dotParts.count >= 3 {
            displayName = dotParts.dropFirst(2).joined(separator: ".")
        }

        items.append(DiscoveredItem(
            name: displayName,
            source: source,
            identifier: label,
            detail: file.lastPathComponent,
            intervalMinutes: interval,
            staleThresholdMinutes: stale
        ))
    }

    if !items.isEmpty { print("[discovery] \(source.rawValue): \(items.count) plists in \(directory.path)") }
    return items
}

// MARK: - Discovery: brew services

func discoverBrewServices() -> [DiscoveredItem] {
    // Find brew binary (Apple Silicon vs Intel)
    let brewPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    var brewPath: String? = nil
    for path in brewPaths {
        if FileManager.default.fileExists(atPath: path) {
            brewPath = path
            break
        }
    }
    guard let brew = brewPath else { return [] }

    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: brew)
    process.arguments = ["services", "list", "--json"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return [] }

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }

    var items: [DiscoveredItem] = []
    for entry in json {
        guard let name = entry["name"] as? String else { continue }
        let status = entry["status"] as? String ?? "unknown"
        items.append(DiscoveredItem(
            name: name,
            source: .brewService,
            identifier: "homebrew.mxcl.\(name)",
            detail: status,
            intervalMinutes: 0,
            staleThresholdMinutes: 0
        ))
    }

    if !items.isEmpty { print("[discovery] brew services: \(items.count) services") }
    return items
}

// MARK: - Discovery: MCP Servers

func discoverMCPServers() -> [DiscoveredItem] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var items: [DiscoveredItem] = []
    var seenNames: Set<String> = []

    func addServers(from dict: [String: Any], source: DiscoverySource) {
        for (name, value) in dict {
            guard !seenNames.contains(name) else { continue }
            seenNames.insert(name)

            // Extract transport type only — never log env, args, urls, tokens
            var transport = "unknown"
            if let serverDict = value as? [String: Any] {
                if let t = serverDict["type"] as? String {
                    transport = t
                } else if serverDict["command"] != nil {
                    transport = "stdio"
                } else if serverDict["url"] != nil {
                    transport = "http"
                }
            }

            items.append(DiscoveredItem(
                name: name,
                source: source,
                identifier: name,
                detail: transport,
                intervalMinutes: 0,
                staleThresholdMinutes: 0
            ))
        }
    }

    func readJSON(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json
    }

    // 1. Claude Desktop config
    let claudeDesktop = home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    if let json = readJSON(at: claudeDesktop), let servers = json["mcpServers"] as? [String: Any] {
        addServers(from: servers, source: .mcpClaude)
    }

    // 2. Claude Code global: ~/.claude.json root mcpServers
    let claudeJson = home.appendingPathComponent(".claude.json")
    if let json = readJSON(at: claudeJson) {
        if let servers = json["mcpServers"] as? [String: Any] {
            addServers(from: servers, source: .mcpClaude)
        }
        // 3. Claude Code project-level: projects.<path>.mcpServers
        if let projects = json["projects"] as? [String: Any] {
            for (_, projectValue) in projects {
                if let projectDict = projectValue as? [String: Any],
                   let servers = projectDict["mcpServers"] as? [String: Any] {
                    addServers(from: servers, source: .mcpClaude)
                }
            }
        }
    }

    // 4. Claude Code local: ~/.claude/.mcp.json
    let claudeMcp = home.appendingPathComponent(".claude/.mcp.json")
    if let json = readJSON(at: claudeMcp), let servers = json["mcpServers"] as? [String: Any] {
        addServers(from: servers, source: .mcpClaude)
    }

    // 5. Claude Code project settings: ~/.claude/projects/*/settings.json
    let claudeProjectsDir = home.appendingPathComponent(".claude/projects")
    if let projectDirs = try? FileManager.default.contentsOfDirectory(at: claudeProjectsDir, includingPropertiesForKeys: nil) {
        for dir in projectDirs {
            let settingsFile = dir.appendingPathComponent("settings.json")
            if let json = readJSON(at: settingsFile), let servers = json["mcpServers"] as? [String: Any] {
                addServers(from: servers, source: .mcpClaude)
            }
        }
    }

    // 6. Cursor: ~/.cursor/mcp.json
    let cursorMcp = home.appendingPathComponent(".cursor/mcp.json")
    if let json = readJSON(at: cursorMcp), let servers = json["mcpServers"] as? [String: Any] {
        addServers(from: servers, source: .mcpCursor)
    }

    // 7. Cursor: ~/.cursor/config/mcp_servers.json
    let cursorConfig = home.appendingPathComponent(".cursor/config/mcp_servers.json")
    if let json = readJSON(at: cursorConfig), let servers = json["mcpServers"] as? [String: Any] {
        addServers(from: servers, source: .mcpCursor)
    }

    if !items.isEmpty { print("[discovery] MCP servers: \(items.count) servers") }
    return items
}

// MARK: - Discovery Coordinator

func runDiscovery() -> [DiscoveredItem] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var items: [DiscoveredItem] = []

    items += discoverCrontab()
    items += discoverPeriodicScripts()
    items += discoverLaunchItems(
        directory: home.appendingPathComponent("Library/LaunchAgents"),
        source: .userLaunchAgent
    )
    items += discoverLaunchItems(
        directory: URL(fileURLWithPath: "/Library/LaunchAgents"),
        source: .systemLaunchAgent
    )
    items += discoverLaunchItems(
        directory: URL(fileURLWithPath: "/Library/LaunchDaemons"),
        source: .systemLaunchDaemon
    )
    items += discoverBrewServices()
    items += discoverMCPServers()

    return deduplicateItems(items)
}

func deduplicateItems(_ items: [DiscoveredItem]) -> [DiscoveredItem] {
    var seen: Set<String> = []
    var brewLabels: Set<String> = []
    var result: [DiscoveredItem] = []

    // Collect brew service identifiers first (they supersede matching launch agents)
    for item in items where item.source == .brewService {
        brewLabels.insert(item.identifier)
    }

    for item in items {
        // Skip launch agent if brew already covers it
        if item.source == .userLaunchAgent && brewLabels.contains(item.identifier) {
            continue
        }

        let key = "\(item.source.rawValue):\(item.identifier)"
        guard !seen.contains(key) else { continue }
        seen.insert(key)
        result.append(item)
    }

    return result
}

// MARK: - Startup Summary

func printDiscoverySummary(_ items: [DiscoveredItem]) {
    let sections: [(String, [DiscoverySource])] = [
        ("CRON JOBS", [.crontab, .periodicScripts]),
        ("USER LAUNCH AGENTS", [.userLaunchAgent]),
        ("SYSTEM LAUNCH AGENTS", [.systemLaunchAgent]),
        ("SYSTEM LAUNCH DAEMONS", [.systemLaunchDaemon]),
        ("BREW SERVICES", [.brewService]),
        ("MCP SERVERS (CLAUDE)", [.mcpClaude]),
        ("MCP SERVERS (CURSOR)", [.mcpCursor]),
    ]

    print("")
    print("┌─────────────────────────┬───────┬──────────────────────────────────┐")
    print("│       Source            │ Found │ Details                          │")
    print("├─────────────────────────┼───────┼──────────────────────────────────┤")

    for (name, sources) in sections {
        let sectionItems = items.filter { sources.contains($0.source) }
        let count = sectionItems.count
        let details: String
        if count == 0 {
            details = "not found"
        } else if count <= 3 {
            details = sectionItems.map { $0.name }.joined(separator: ", ")
        } else {
            let first3 = sectionItems.prefix(3).map { $0.name }.joined(separator: ", ")
            details = "\(first3) +\(count - 3) more"
        }

        let srcPad = name.padding(toLength: 23, withPad: " ", startingAt: 0)
        let countStr = String(count).padding(toLength: 5, withPad: " ", startingAt: 0)
        let detPad = String(details.prefix(32)).padding(toLength: 32, withPad: " ", startingAt: 0)
        print("│ \(srcPad) │ \(countStr) │ \(detPad) │")
    }

    print("└─────────────────────────┴───────┴──────────────────────────────────┘")
    print("")
}

// MARK: - Status Checkers

func checkCronJob(_ config: JobConfig) -> JobStatus {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let stampFile = home.appendingPathComponent(".cron-stamps/\(config.identifier).last_run")

    guard let data = try? String(contentsOf: stampFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          let timestamp = TimeInterval(data) else {
        return .unknown(reason: "No stamp file")
    }

    let lastRun = Date(timeIntervalSince1970: timestamp)
    let minutesAgo = Int(Date().timeIntervalSince(lastRun) / 60)

    let reason = checkCronLogForErrors(config.identifier)

    if config.staleThresholdMinutes > 0 && minutesAgo > config.staleThresholdMinutes {
        if let r = reason {
            return .failed(exitCode: 1, lastRun: lastRun, reason: r)
        }
        return .stale(lastRun: lastRun, minutesAgo: minutesAgo)
    }

    return .ok(lastRun: lastRun, pid: nil, detail: nil)
}

/// Returns the cron log file path. Checks ~/.cron-monitor/config.json for a custom "cronLogPath",
/// then falls back to common locations, or nil if none exist.
func cronLogPath() -> URL? {
    let home = FileManager.default.homeDirectoryForCurrentUser

    // Check user config for custom path
    let configFile = home.appendingPathComponent(".cron-monitor/config.json")
    if let data = try? Data(contentsOf: configFile),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let custom = json["cronLogPath"] as? String {
        let url: URL
        if custom.hasPrefix("/") {
            url = URL(fileURLWithPath: custom)
        } else {
            url = home.appendingPathComponent(custom)
        }
        if FileManager.default.fileExists(atPath: url.path) { return url }
    }

    // Fall back to common locations
    let candidates = [
        "/var/log/cron.log",
        "/tmp/cron-monitor-cron.log",
    ]
    for path in candidates {
        if FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
    }

    return nil
}

func checkCronLogForErrors(_ identifier: String) -> String? {
    guard let logFile = cronLogPath() else { return nil }
    guard let content = try? String(contentsOf: logFile, encoding: .utf8) else { return nil }

    let searchTerm = identifier.lowercased()
    let lines = content.components(separatedBy: "\n").reversed()
    for line in lines.prefix(50) {
        let lower = line.lowercased()
        guard lower.contains(searchTerm) else { continue }
        if lower.contains("error") || lower.contains("failed") || lower.contains("exit code") {
            return "Error in cron log"
        }
    }
    return nil
}

func checkLaunchdJob(_ config: JobConfig, isSystem: Bool = false) -> JobStatus {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["list", config.identifier]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice

    do {
        try process.run()
        process.waitUntilExit()
    } catch {
        if isSystem { return .unknown(reason: "System service") }
        return .notRunning
    }

    if process.terminationStatus != 0 {
        if isSystem { return .unknown(reason: "System service") }
        return .notRunning
    }

    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

    var pid: Int? = nil
    if let pidLine = output.components(separatedBy: "\n").first(where: { $0.contains("\"PID\"") }) {
        let parts = pidLine.components(separatedBy: "=")
        if parts.count > 1 {
            pid = Int(parts[1].trimmingCharacters(in: CharacterSet.decimalDigits.inverted))
        }
    }

    var exitCode: Int = 0
    if let exitLine = output.components(separatedBy: "\n").first(where: { $0.contains("\"LastExitStatus\"") }) {
        let parts = exitLine.components(separatedBy: "=")
        if parts.count > 1 {
            exitCode = Int(parts[1].trimmingCharacters(in: CharacterSet.decimalDigits.inverted)) ?? 0
        }
    }

    if config.expectedIntervalMinutes == 0 {
        if pid != nil && exitCode == 0 {
            return .ok(lastRun: nil, pid: pid, detail: nil)
        } else if exitCode != 0 {
            let reason = exitCode == 256 ? "Process crashed or was killed" : "Exit code \(exitCode)"
            return .failed(exitCode: exitCode, lastRun: nil, reason: reason)
        } else if pid == nil {
            if isSystem { return .unknown(reason: "System service") }
            return .notRunning
        }
    }

    if exitCode != 0 {
        return .failed(exitCode: exitCode, lastRun: nil, reason: "Last run failed with exit \(exitCode)")
    }

    return .ok(lastRun: nil, pid: pid, detail: nil)
}

func checkMCPHealth(_ config: JobConfig) -> JobStatus {
    guard let logFile = cronLogPath(),
          let content = try? String(contentsOf: logFile, encoding: .utf8) else {
        return .ok(lastRun: nil, pid: nil, detail: "Configured")
    }

    let lines = content.components(separatedBy: "\n").reversed()
    let searchTerm = config.identifier.lowercased()

    for line in lines.prefix(100) {
        let lower = line.lowercased()
        guard lower.contains(searchTerm) else { continue }

        if lower.contains("unauthorized") || lower.contains("token expired") || lower.contains("re-authorization") {
            return .failed(exitCode: 401, lastRun: nil, reason: "Token expired — re-authorize")
        }
        if lower.contains("invalid") && lower.contains("token") {
            return .failed(exitCode: 401, lastRun: nil, reason: "API token invalid — re-authorize")
        }
        if lower.contains("error") || lower.contains("failed") {
            return .failed(exitCode: 1, lastRun: nil, reason: "Error in log")
        }
        if lower.contains("success") || lower.contains("created") || lower.contains("posted") {
            return .ok(lastRun: nil, pid: nil, detail: "Last used successfully")
        }
    }

    return .ok(lastRun: nil, pid: nil, detail: "Configured")
}

func checkJob(_ config: JobConfig, isSystem: Bool = false) -> JobStatus {
    switch config.type {
    case .cron: return checkCronJob(config)
    case .launchd: return checkLaunchdJob(config, isSystem: isSystem)
    case .mcp: return checkMCPHealth(config)
    }
}

// MARK: - Notifications (via osascript — no bundle required)

func sendNotification(title: String, body: String) {
    let escaped = body.replacingOccurrences(of: "\"", with: "\\\"")
    let titleEsc = title.replacingOccurrences(of: "\"", with: "\\\"")
    let script = "display notification \"\(escaped)\" with title \"\(titleEsc)\" sound name \"Blow\""
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", script]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
}

// MARK: - Menu Bar App

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var timer: Timer?
    var discoveryTimer: Timer?
    var previousFailures: Set<String> = []
    var discoveredItems: [DiscoveredItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        // Initial discovery on background queue, then status check on main
        runDiscoveryAsync()

        // Status check every 60s
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        // Re-discover every 5 minutes (background)
        discoveryTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.runDiscoveryAsync()
        }
    }

    func runDiscoveryAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let items = runDiscovery()
            printDiscoverySummary(items)
            DispatchQueue.main.async {
                self?.discoveredItems = items
                self?.refresh()
            }
        }
    }

    func refresh() {
        var results: [(DiscoveredItem, JobStatus)] = []
        for item in discoveredItems {
            let config = item.toJobConfig()
            let status = checkJob(config, isSystem: item.source.isSystem)
            results.append((item, status))
        }

        let hasFailed = results.contains { $0.1.isFailed }
        let hasStale = results.contains { $0.1.isStale }

        // Send notifications for NEW failures only
        var currentFailures: Set<String> = []
        for (item, status) in results {
            if status.isFailed || status.isStale {
                currentFailures.insert(item.name)
                if !previousFailures.contains(item.name) {
                    let reasonText = status.reason ?? "Unknown error"
                    let typeLabel = item.source == .mcpClaude || item.source == .mcpCursor ? "MCP" : "Job"
                    sendNotification(
                        title: "\(typeLabel) Failed: \(item.name)",
                        body: reasonText
                    )
                }
            }
        }
        previousFailures = currentFailures

        // Update icon
        if let button = statusItem.button {
            if hasFailed {
                button.image = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "Failed")
                button.image?.isTemplate = false
                button.contentTintColor = .systemRed
            } else if hasStale {
                button.image = NSImage(systemSymbolName: "clock.badge.exclamationmark", accessibilityDescription: "Stale")
                button.image?.isTemplate = false
                button.contentTintColor = .systemYellow
            } else {
                button.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "All OK")
                button.image?.isTemplate = false
                button.contentTintColor = .systemGreen
            }
        }

        // Build menu with sections
        let menu = NSMenu()
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated

        let sectionDefs: [(title: String, sources: [DiscoverySource], submenu: Bool)] = [
            ("CRON JOBS", [.crontab, .periodicScripts], false),
            ("USER LAUNCH AGENTS", [.userLaunchAgent], false),
            ("SYSTEM SERVICES", [.systemLaunchAgent, .systemLaunchDaemon], true),
            ("BREW SERVICES", [.brewService], false),
            ("MCP SERVERS — CLAUDE", [.mcpClaude], false),
            ("MCP SERVERS — CURSOR", [.mcpCursor], false),
        ]

        for (title, sources, asSubmenu) in sectionDefs {
            let sectionResults = results.filter { sources.contains($0.0.source) }
            guard !sectionResults.isEmpty else { continue }

            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.secondaryLabelColor
            ])

            if asSubmenu {
                let sub = NSMenu()
                for (item, status) in sectionResults {
                    sub.addItem(buildMenuItem(config: item.toJobConfig(), status: status, formatter: formatter))
                }
                header.submenu = sub
                // Show count in header
                let failCount = sectionResults.filter { $0.1.isFailed }.count
                if failCount > 0 {
                    header.attributedTitle = NSAttributedString(string: "\(title) (\(failCount) failed)", attributes: [
                        .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                        .foregroundColor: NSColor.systemRed
                    ])
                } else {
                    header.attributedTitle = NSAttributedString(string: "\(title) (\(sectionResults.count))", attributes: [
                        .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                        .foregroundColor: NSColor.secondaryLabelColor
                    ])
                }
                menu.addItem(header)
            } else {
                menu.addItem(header)
                for (item, status) in sectionResults {
                    menu.addItem(buildMenuItem(config: item.toJobConfig(), status: status, formatter: formatter))
                }
            }

            menu.addItem(NSMenuItem.separator())
        }

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refreshClicked), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitClicked), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func buildMenuItem(config: JobConfig, status: JobStatus, formatter: RelativeDateTimeFormatter) -> NSMenuItem {
        let icon: String
        let title: String
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)

        switch status {
        case .ok(let lastRun, let pid, let detail):
            icon = "\u{2705}"
            if let lr = lastRun {
                title = "\(icon)  \(config.name) — \(formatter.localizedString(for: lr, relativeTo: Date()))"
            } else if let p = pid {
                title = "\(icon)  \(config.name) — PID \(p)"
            } else if let d = detail {
                title = "\(icon)  \(config.name) — \(d)"
            } else {
                title = "\(icon)  \(config.name) — OK"
            }
        case .stale(_, let minutesAgo):
            icon = "\u{26A0}\u{FE0F}"
            let h = minutesAgo / 60
            let d = h / 24
            title = "\(icon)  \(config.name) — \(d > 0 ? "\(d)d" : "\(h)h") overdue"
        case .failed(let exitCode, _, _):
            icon = "\u{274C}"
            title = "\(icon)  \(config.name) — FAILED (exit \(exitCode))"
        case .notRunning:
            icon = "\u{274C}"
            title = "\(icon)  \(config.name) — NOT RUNNING"
        case .unknown(let reason):
            icon = "\u{2753}"
            title = "\(icon)  \(config.name) — \(reason)"
        }

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")

        if status.isFailed {
            let fullStr = NSMutableAttributedString()
            fullStr.append(NSAttributedString(string: "\(icon)  \(config.name)  ", attributes: [.font: font]))
            let badgeText: String
            if case .failed(let code, _, _) = status { badgeText = " FAILED (\(code)) " }
            else { badgeText = " NOT RUNNING " }
            fullStr.append(NSAttributedString(string: badgeText, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.systemRed
            ]))
            if let reason = status.reason {
                fullStr.append(NSAttributedString(string: "\n     \(reason)", attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]))
            }
            item.attributedTitle = fullStr
        } else if status.isStale {
            let fullStr = NSMutableAttributedString()
            fullStr.append(NSAttributedString(string: "\(icon)  \(config.name)  ", attributes: [.font: font]))
            if case .stale(_, let m) = status {
                let h = m / 60; let d = h / 24
                let text = d > 0 ? " \(d)d overdue " : " \(h)h overdue "
                fullStr.append(NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: NSColor.black,
                    .backgroundColor: NSColor.systemYellow
                ]))
            }
            if let reason = status.reason {
                fullStr.append(NSAttributedString(string: "\n     \(reason)", attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]))
            }
            item.attributedTitle = fullStr
        } else {
            item.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
        }

        return item
    }

    @objc func refreshClicked() { refresh() }
    @objc func quitClicked() { NSApplication.shared.terminate(nil) }
}

// MARK: - Main

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
