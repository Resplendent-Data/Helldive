import AppKit
import Foundation

public enum AppCategory: String, Codable, Sendable, CaseIterable {
    case browser
    case codeIDE = "code_ide"
    case terminal
    case chat
    case productivity
    case media
    case system
    case other
}

public struct AppUsageRecord: Codable, Sendable {
    public let bundleID: String
    public var name: String
    public var category: AppCategory
    public var appPath: String?
    public var activationCount: Int
    public var totalDwellSeconds: Double
    public var lastActivatedAt: Date
    public var frecencyScore: Double
}

/// Spotlight / Supreme Commander-style semantic App Frecency Registry.
/// Tracks app activation frequency + recency decay + foreground dwell time,
/// automatically classifies installed & running macOS apps by semantic role (browser, IDE, terminal, chat, etc.),
/// and gives Qwen4 instant context to infer which app the user means for vague requests like "open Stripe".
@MainActor
public final class AppFrecencyRegistry {
    private var records: [String: AppUsageRecord] = [:] // keyed by bundleID
    private var activeBundleID: String?
    private var activeSince: Date = Date()
    private var saveWorkItem: DispatchWorkItem?

    private let halfLifeHours: Double = 72.0
    private let storageURL: URL

    public init() {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Helldive", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.storageURL = appSupport.appendingPathComponent("app_frecency.json")

        loadFromDisk()
        bootstrapInstalledAndRunningApps()
    }

    // MARK: - Live Tracking

    public func recordActivation(_ app: NSRunningApplication?) {
        guard let app,
              app.activationPolicy == .regular,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bid = app.bundleIdentifier, !bid.isEmpty else {
            return
        }

        let now = Date()

        // Credit foreground dwell time to previous app
        if let prevID = activeBundleID, prevID != bid, var prev = records[prevID] {
            let dwell = min(max(now.timeIntervalSince(activeSince), 0), 1800)
            prev.totalDwellSeconds += dwell
            prev.frecencyScore = decayedScore(prev, now: now) + 0.12 * log2(1.0 + dwell / 20.0)
            records[prevID] = prev
        }

        activeBundleID = bid
        activeSince = now

        let name = app.localizedName ?? bid
        let appURL = app.bundleURL
        let cat = classify(bundleID: bid, name: name, appURL: appURL)

        if var existing = records[bid] {
            existing.name = name
            existing.category = cat
            if let path = appURL?.path { existing.appPath = path }
            existing.activationCount += 1
            existing.frecencyScore = decayedScore(existing, now: now) + 1.5
            existing.lastActivatedAt = now
            records[bid] = existing
        } else {
            records[bid] = AppUsageRecord(
                bundleID: bid,
                name: name,
                category: cat,
                appPath: appURL?.path,
                activationCount: 1,
                totalDwellSeconds: 0,
                lastActivatedAt: now,
                frecencyScore: 2.0
            )
        }

        scheduleSave()
    }

    // MARK: - Queries for Decision / Goal Engine

    public func topApp(in category: AppCategory, preferRunning: Bool = true) -> AppUsageRecord? {
        let now = Date()
        let runningIDs = currentRunningBundleIDs()
        let candidates = records.values.filter { $0.category == category }
        return candidates.max { a, b in
            let scoreA = effectiveRank(a, isRunning: runningIDs.contains(a.bundleID), preferRunning: preferRunning, now: now)
            let scoreB = effectiveRank(b, isRunning: runningIDs.contains(b.bundleID), preferRunning: preferRunning, now: now)
            return scoreA < scoreB
        }
    }

    public func preferredBrowserName() -> String {
        topApp(in: .browser, preferRunning: true)?.name ?? "Google Chrome"
    }

    public func resolveApp(matching query: String) -> AppUsageRecord? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let now = Date()
        let runningIDs = currentRunningBundleIDs()

        // 1. Exact name match
        if let exact = records.values.first(where: { $0.name.lowercased() == q }) {
            return exact
        }
        // 2. Category alias match ("browser", "terminal", "editor", "ide", "chat")
        let catAlias: AppCategory? = {
            switch q {
            case "browser", "web browser", "internet": return .browser
            case "terminal", "shell", "console": return .terminal
            case "ide", "editor", "code editor": return .codeIDE
            case "chat", "messenger": return .chat
            default: return nil
            }
        }()
        if let cat = catAlias, let best = topApp(in: cat, preferRunning: true) {
            return best
        }
        // 3. Fuzzy name substring match first (avoids Chrome PWAs like com.google.Chrome.app.* beating "Google Chrome"),
        //    falling back to bundleID substring only if no app name matches.
        let nameMatches = records.values.filter { $0.name.lowercased().contains(q) }
        let matches = nameMatches.isEmpty
            ? records.values.filter { $0.bundleID.lowercased().contains(q) }
            : nameMatches
        return matches.max { a, b in
            effectiveRank(a, isRunning: runningIDs.contains(a.bundleID), preferRunning: true, now: now)
                < effectiveRank(b, isRunning: runningIDs.contains(b.bundleID), preferRunning: true, now: now)
        }
    }

    /// Reliably launches or activates an app by name across macOS Spaces (works even from an LSUIElement agent!).
    @MainActor
    @discardableResult
    public func launchOrActivate(appName query: String) async -> (name: String, app: NSRunningApplication?)? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let lower = q.lowercased()
        let myPID = ProcessInfo.processInfo.processIdentifier

        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != myPID }
        let resolvedRec = resolveApp(matching: q)

        // Exact running name match first; next exact bundleID from resolved registry entry
        // (prevents "YouTube" from hijacking running "YouTube Music" via substring!);
        // only fall back to fuzzy substring if registry has no entry.
        let matchedRunning: NSRunningApplication? = {
            if let exactRun = running.first(where: { ($0.localizedName ?? "").lowercased() == lower }) {
                return exactRun
            }
            if let rec = resolvedRec {
                return running.first(where: { $0.bundleIdentifier == rec.bundleID })
            }
            return running.first(where: { ($0.localizedName ?? "").lowercased().contains(lower) })
                ?? running.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains(lower) })
        }()

        let targetName = matchedRunning?.localizedName ?? resolvedRec?.name ?? q
        let targetBid = matchedRunning?.bundleIdentifier ?? resolvedRec?.bundleID

        // Resolve the .app bundle URL so we can use LaunchServices `openApplication`, which
        // reliably switches Spaces, unminimizes windows, and bypasses macOS 14+/27 cooperative activation!
        let appURL: URL? = {
            if let u = matchedRunning?.bundleURL { return u }
            if let path = resolvedRec?.appPath { return URL(fileURLWithPath: path) }
            if let bid = targetBid { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) }
            return nil
        }()

        let t0 = CFAbsoluteTimeGetCurrent()
        if let r = matchedRunning {
            r.unhide()
        }

        var launchedApp: NSRunningApplication? = matchedRunning
        if let url = appURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.hidesOthers = false
            do {
                launchedApp = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            } catch {
                DiagnosticsLog.log("FOCUS_APP openApplication(\(url.lastPathComponent)) failed: \(error.localizedDescription)")
            }
        }

        // Also call activate as belt-and-suspenders and raise its first AX window if present
        if let app = launchedApp {
            app.unhide()
            app.activate(options: .activateAllWindows)
            recordActivation(app)
        }

        // Wait up to 450ms for WindowServer / Space switch to actually make target app frontmost
        let expectedBid = launchedApp?.bundleIdentifier ?? targetBid
        if let expectedBid {
            for _ in 0..<15 {
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == expectedBid {
                    break
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontOK = (expectedBid != nil && frontApp?.bundleIdentifier == expectedBid)
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        DiagnosticsLog.log("FOCUS_APP query=\"\(q)\" -> target=\"\(targetName)\" frontmost=\"\(frontApp?.localizedName ?? "nil")\" ok=\(frontOK) in \(ms)ms")

        guard launchedApp != nil || appURL != nil else { return nil }
        return (targetName, launchedApp ?? frontApp)
    }

    /// Gracefully terminates one or more running regular macOS applications by name (`NSRunningApplication.terminate()`).
    /// Never terminates Helldive itself or core macOS shell processes (Finder / Dock / WindowServer / loginwindow).
    @MainActor
    public func quitApplications(named queries: [String]) async -> (quit: [String], notRunning: [String]) {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let protectedBundleIDs: Set<String> = [
            "com.apple.finder",
            "com.apple.dock",
            "com.apple.loginwindow",
            "com.apple.systemuiserver",
            Bundle.main.bundleIdentifier ?? "com.helldive.app",
        ]
        let t0 = CFAbsoluteTimeGetCurrent()
        let running = NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy == .regular
                && app.processIdentifier != myPID
                && !app.isTerminated
                && !protectedBundleIDs.contains((app.bundleIdentifier ?? "").lowercased())
        }

        var matchedApps: [(name: String, app: NSRunningApplication)] = []
        var seenPIDs: Set<pid_t> = []
        var notRunning: [String] = []

        for rawQuery in queries {
            let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { continue }
            let lower = q.lowercased()
            let resolvedRec = resolveApp(matching: q)

            // Exact running localized name first -> exact resolved registry bundleID -> substring fallback
            let match: NSRunningApplication? = {
                if let exactRun = running.first(where: { ($0.localizedName ?? "").lowercased() == lower }) {
                    return exactRun
                }
                if let rec = resolvedRec {
                    return running.first(where: { $0.bundleIdentifier == rec.bundleID })
                }
                return running.first(where: { ($0.localizedName ?? "").lowercased().contains(lower) })
                    ?? running.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains(lower) })
            }()

            if let app = match {
                if seenPIDs.insert(app.processIdentifier).inserted {
                    let displayName = app.localizedName ?? resolvedRec?.name ?? q
                    _ = app.terminate()
                    matchedApps.append((displayName, app))
                }
            } else {
                notRunning.append(q)
            }
        }

        // Wait briefly (up to 450ms) for graceful termination so subsequent observations reflect closed apps
        if !matchedApps.isEmpty {
            for _ in 0..<15 {
                if matchedApps.allSatisfy({ $0.app.isTerminated }) {
                    break
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }

        let quitNames = matchedApps.map(\.name)
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        DiagnosticsLog.log("QUIT_APP requested=[\(queries.joined(separator: ", "))] quit=[\(quitNames.joined(separator: ", "))] notRunning=[\(notRunning.joined(separator: ", "))] in \(ms)ms")
        return (quitNames, notRunning)
    }

    /// Zero-LLM (<1 ms) detector for commands that explicitly target another installed/running app
    /// (e.g. "open YouTube Music and press play", "in Blender add a cube", "switch to Chrome").
    /// Returns `(appName, isPureSwitch)` only when the matched app is NOT already frontmost.
    public func detectExplicitAppSwitch(command: String, activeAppName: String) -> (appName: String, isPureSwitch: Bool)? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let activeLower = activeAppName.lowercased()

        let prefixes = [
            "open ", "switch to ", "go to ", "focus ", "launch ", "start ", "in ",
        ]
        guard let matchedPrefix = prefixes.first(where: { lower.hasPrefix($0) }) else {
            return nil
        }

        let afterPrefix = String(lower.dropFirst(matchedPrefix.count)).trimmingCharacters(in: .whitespaces)
        guard !afterPrefix.isEmpty else { return nil }

        // Build candidate names (longest first so "YouTube Music" beats "YouTube", "Google Chrome" beats "Chrome")
        var candidates: [(alias: String, appName: String)] = []
        for rec in records.values {
            let n = rec.name.lowercased()
            if n.count >= 3 {
                candidates.append((n, rec.name))
            }
            // Also allow well-known short suffix like "chrome" for "Google Chrome"
            if n.hasPrefix("google "), n.count > 9 {
                let short = String(n.dropFirst(7))
                if short != "chat" { // avoid false-positive on generic "chat"
                    candidates.append((short, rec.name))
                }
            }
        }
        candidates.sort { $0.alias.count > $1.alias.count }

        for cand in candidates {
            guard afterPrefix.hasPrefix(cand.alias) else { continue }
            let rest = String(afterPrefix.dropFirst(cand.alias.count))
            // Must end at a word boundary (end of string, space, punctuation)
            if let first = rest.first, first.isLetter || first.isNumber {
                continue
            }
            // Don't switch if we're already inside that exact app!
            // (Never use `activeLower.contains(cand.alias)` — "youtube music" contains "youtube"!)
            if activeLower == cand.appName.lowercased() {
                return nil
            }
            let cleanedRest = rest.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            let isPureSwitch = cleanedRest.isEmpty && matchedPrefix != "in "
            return (cand.appName, isPureSwitch)
        }
        return nil
    }

    /// Full running-app + role summary (~95 tokens) so Helldive sees EVERY open GUI app & Chrome PWA (never truncated at 8!).
    public func compactPromptSummary() -> String {
        let now = Date()
        let myPID = ProcessInfo.processInfo.processIdentifier
        let liveRunning = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != myPID }
        let runningIDs = Set(liveRunning.compactMap(\.bundleIdentifier))

        // Ensure any newly opened GUI apps are registered immediately
        for app in liveRunning {
            guard let bid = app.bundleIdentifier, records[bid] == nil else { continue }
            let name = app.localizedName ?? bid
            let url = app.bundleURL
            records[bid] = AppUsageRecord(
                bundleID: bid,
                name: name,
                category: classify(bundleID: bid, name: name, appURL: url),
                appPath: url?.path,
                activationCount: 1,
                totalDwellSeconds: 0,
                lastActivatedAt: now,
                frecencyScore: 1.5
            )
        }

        var roleHighlights: [String] = []
        for cat in [AppCategory.browser, .codeIDE, .terminal, .chat, .media, .productivity] {
            if let top = topApp(in: cat, preferRunning: true) {
                roleHighlights.append("\(cat.rawValue):\"\(top.name)\"")
            }
        }

        let rankedRunning = records.values
            .filter { runningIDs.contains($0.bundleID) }
            .sorted { decayedScore($0, now: now) > decayedScore($1, now: now) }
            .prefix(35)
            .map(\.name)

        return "ROLES:{\(roleHighlights.joined(separator: ","))} RUNNING:[\(rankedRunning.joined(separator: ","))]"
    }

    // MARK: - Bootstrap & Classification

    private func bootstrapInstalledAndRunningApps() {
        let now = Date()
        let myPID = ProcessInfo.processInfo.processIdentifier

        // 1. Detect macOS default HTTPS browser for strong initial browser prior
        let defaultBrowserURL = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
        let defaultBrowserBundleID = defaultBrowserURL.flatMap { Bundle(url: $0)?.bundleIdentifier }

        // 2. Scan /Applications, /System/Applications (+ Utilities!), ~/Applications, and Chrome PWAs (shallow, fast ~10ms)
        let searchDirs = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Chrome Apps.localized"),
        ]
        for dir in searchDirs {
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for url in items where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url),
                      let bid = bundle.bundleIdentifier,
                      bid != Bundle.main.bundleIdentifier else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let cat = classify(bundleID: bid, name: name, appURL: url)
                if records[bid] == nil {
                    let initialScore: Double = (bid == defaultBrowserBundleID) ? 5.0 : 0.4
                    records[bid] = AppUsageRecord(
                        bundleID: bid,
                        name: name,
                        category: cat,
                        appPath: url.path,
                        activationCount: 0,
                        totalDwellSeconds: 0,
                        lastActivatedAt: now,
                        frecencyScore: initialScore
                    )
                } else {
                    records[bid]?.appPath = url.path
                    records[bid]?.category = cat
                }
            }
        }

        // 3. Seed currently running GUI apps with a warm frecency baseline
        for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && app.processIdentifier != myPID {
            guard let bid = app.bundleIdentifier, !bid.isEmpty else { continue }
            let name = app.localizedName ?? bid
            let cat = classify(bundleID: bid, name: name, appURL: app.bundleURL)
            if var existing = records[bid] {
                existing.name = name
                existing.category = cat
                if let p = app.bundleURL?.path { existing.appPath = p }
                if existing.frecencyScore < 1.5 {
                    existing.frecencyScore = (bid == defaultBrowserBundleID) ? 6.0 : 2.0
                }
                records[bid] = existing
            } else {
                records[bid] = AppUsageRecord(
                    bundleID: bid,
                    name: name,
                    category: cat,
                    appPath: app.bundleURL?.path,
                    activationCount: 1,
                    totalDwellSeconds: 0,
                    lastActivatedAt: now,
                    frecencyScore: (bid == defaultBrowserBundleID) ? 6.0 : 2.0
                )
            }
        }

        DiagnosticsLog.log("AppFrecencyRegistry initialized with \(records.count) apps; preferredBrowser=\(preferredBrowserName())")
    }

    private func classify(bundleID: String, name: String, appURL: URL?) -> AppCategory {
        let bid = bundleID.lowercased()
        let lower = name.lowercased()
        let isChromePWA = bid.contains(".chrome.app.") || (appURL?.path.contains("Chrome Apps") == true)

        // Browsers (skip Chrome PWAs so YouTube / Meet / Chat classify by their true role!)
        let browserHints = ["chrome", "safari", "firefox", "arc", "brave", "edge", "vivaldi", "orion", "zen", "comet", "dia", "opera", "chromium"]
        if !isChromePWA && browserHints.contains(where: { lower.contains($0) || bid.contains($0) }) {
            return .browser
        }
        if !isChromePWA, let appURL, let bundle = Bundle(url: appURL),
           let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] {
            for t in urlTypes {
                if let schemes = t["CFBundleURLSchemes"] as? [String],
                   schemes.contains(where: { $0.lowercased() == "https" }) {
                    return .browser
                }
            }
        }

        // Terminals
        let terminalHints = ["ghostty", "iterm", "terminal", "warp", "kitty", "alacritty", "wezterm", "hyper"]
        if terminalHints.contains(where: { lower.contains($0) || bid.contains($0) }) {
            return .terminal
        }

        // Code / IDEs / Agents
        let ideHints = ["xcode", "cursor", "visual studio", "vscode", "antigravity", "windsurf", "zed", "intellij", "pycharm", "webstorm", "codex", "sublime"]
        if ideHints.contains(where: { lower.contains($0) || bid.contains($0) }) {
            return .codeIDE
        }

        // Chat / Comms
        let chatHints = ["slack", "discord", "messages", "mail", "zoom", "teams", "whatsapp", "telegram", "signal", "facetime", "claude", "chatgpt", "google chat", "google meet"]
        if chatHints.contains(where: { lower.contains($0) || bid.contains($0) }) {
            return .chat
        }

        // Productivity / Docs / Design
        let prodHints = ["notion", "obsidian", "notes", "linear", "clickup", "figma", "granola", "calendar", "reminders", "craft", "bear", "miro", "pages", "numbers", "keynote"]
        if prodHints.contains(where: { lower.contains($0) || bid.contains($0) }) {
            return .productivity
        }

        // Media / Creative
        let mediaHints = ["youtube", "spotify", "music", "final cut", "davinci", "premiere", "photoshop", "gimp", "loom", "quicktime", "photos", "preview", "vlc", "blender"]
        if mediaHints.contains(where: { lower.contains($0) || bid.contains($0) }) {
            return .media
        }

        // System utilities
        let sysHints = ["activity monitor", "system settings", "system preferences", "finder", "console", "disk utility", "keychain", "com.apple."]
        if sysHints.contains(where: { lower.contains($0) || bid.hasPrefix($0) }) {
            return .system
        }

        return .other
    }

    private func decayedScore(_ rec: AppUsageRecord, now: Date) -> Double {
        let hours = max(0, now.timeIntervalSince(rec.lastActivatedAt) / 3600.0)
        return rec.frecencyScore * pow(0.5, hours / halfLifeHours)
    }

    private func effectiveRank(_ rec: AppUsageRecord, isRunning: Bool, preferRunning: Bool, now: Date) -> Double {
        var s = decayedScore(rec, now: now)
        if preferRunning && isRunning {
            s += 2.5
        }
        return s
    }

    private func currentRunningBundleIDs() -> Set<String> {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return Set(
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != myPID }
                .compactMap(\.bundleIdentifier)
        )
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([AppUsageRecord].self, from: data) else {
            return
        }
        for rec in decoded {
            records[rec.bundleID] = rec
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let list = Array(self.records.values)
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: self.storageURL, options: .atomic)
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}
