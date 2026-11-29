import Foundation

// MARK: - Service type

/// Which AI service to display.
public enum ServiceType: String, Codable, CaseIterable, Sendable {
    case codex  = "codex"   // OpenAI Codex via chatgpt.com
    case claude = "claude"  // Claude via claude.ai

    public var displayName: String {
        switch self {
        case .codex:  "Codex"
        case .claude: "Claude Code"
        }
    }

    public var iconName: String {
        switch self {
        case .codex:  "brain.fill"
        case .claude: "sparkles"
        }
    }
}

/// App-wide light/dark choice. Widgets always follow the system.
public enum AppAppearance: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark
}

public enum MenuBarDisplayMode: String, Codable, CaseIterable, Sendable {
    case single
    case both
}

public enum MenuBarDisplayOption: String, CaseIterable, Sendable {
    case codex
    case claude
    case both

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .both: String(localized: "Both", bundle: .module)
        }
    }

    public var service: ServiceType? {
        switch self {
        case .codex: .codex
        case .claude: .claude
        case .both: nil
        }
    }

    public static func current(settings: AppSettings, enrolledServices: Set<ServiceType>) -> MenuBarDisplayOption {
        if settings.menuBarDisplayMode == .both,
           enrolledServices.contains(.codex),
           enrolledServices.contains(.claude) {
            return .both
        }

        return switch settings.menuBarService {
        case .codex: .codex
        case .claude: .claude
        }
    }
}

// MARK: - NotificationPreferences

public struct NotificationPreferences: Codable, Sendable, Equatable {
    // Master switch
    public var enabled: Bool = true

    // Per-service master switches
    public var codexEnabled: Bool = true
    public var claudeEnabled: Bool = true

    /// One editable usage threshold per service, shared by its windows.
    public var codexUsageThreshold: Int = 90
    public var claudeUsageThreshold: Int = 90

    // Codex — 5-hour window
    public var codex5hAt15: Bool = true
    public var codex5hAt5: Bool = true
    public var codex5hLimitReached: Bool = true
    public var codex5hReset: Bool = true

    // Codex — weekly window
    public var codexAt15: Bool = true           // < 15% remaining
    public var codexAt5: Bool = true            // < 5% remaining
    public var codexLimitReached: Bool = true   // 0% (limit reached)
    public var codexReset: Bool = true          // weekly reset

    // Claude — 5-hour window
    public var claude5hAt15: Bool = true
    public var claude5hAt5: Bool = true
    public var claude5hLimitReached: Bool = true
    public var claude5hReset: Bool = true

    // Claude — 7-day window
    public var claude7dAt80: Bool = true        // 80% used
    public var claude7dAt95: Bool = true        // 95% used
    public var claude7dLimitReached: Bool = true
    public var claude7dReset: Bool = true

    // Codex — credit top-up events
    public var codexTopUp: Bool = true          // balance jump > 50 credits

    public var codex5hResetMinimum: Int = 90
    public var codexResetMinimum: Int = 90
    public var claude5hResetMinimum: Int = 90
    public var claude7dResetMinimum: Int = 90

    public init() {}

    /// Migration-safe decoder: missing keys fall back to defaults rather than throwing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled              = try c.decodeIfPresent(Bool.self, forKey: .enabled)              ?? true
        codexEnabled         = try c.decodeIfPresent(Bool.self, forKey: .codexEnabled)         ?? true
        claudeEnabled        = try c.decodeIfPresent(Bool.self, forKey: .claudeEnabled)        ?? true
        codexUsageThreshold = min(100, max(5, try c.decodeIfPresent(Int.self, forKey: .codexUsageThreshold) ?? 90))
        claudeUsageThreshold = min(100, max(5, try c.decodeIfPresent(Int.self, forKey: .claudeUsageThreshold) ?? 90))
        codex5hAt15          = try c.decodeIfPresent(Bool.self, forKey: .codex5hAt15)          ?? true
        codex5hAt5           = try c.decodeIfPresent(Bool.self, forKey: .codex5hAt5)           ?? true
        codex5hLimitReached  = try c.decodeIfPresent(Bool.self, forKey: .codex5hLimitReached)  ?? true
        codex5hReset         = try c.decodeIfPresent(Bool.self, forKey: .codex5hReset)         ?? true
        codexAt15            = try c.decodeIfPresent(Bool.self, forKey: .codexAt15)            ?? true
        codexAt5             = try c.decodeIfPresent(Bool.self, forKey: .codexAt5)             ?? true
        codexLimitReached    = try c.decodeIfPresent(Bool.self, forKey: .codexLimitReached)    ?? true
        codexReset           = try c.decodeIfPresent(Bool.self, forKey: .codexReset)           ?? true
        claude5hAt15         = try c.decodeIfPresent(Bool.self, forKey: .claude5hAt15)         ?? true
        claude5hAt5          = try c.decodeIfPresent(Bool.self, forKey: .claude5hAt5)          ?? true
        claude5hLimitReached = try c.decodeIfPresent(Bool.self, forKey: .claude5hLimitReached) ?? true
        claude5hReset        = try c.decodeIfPresent(Bool.self, forKey: .claude5hReset)        ?? true
        claude7dAt80         = try c.decodeIfPresent(Bool.self, forKey: .claude7dAt80)         ?? true
        claude7dAt95         = try c.decodeIfPresent(Bool.self, forKey: .claude7dAt95)         ?? true
        claude7dLimitReached = try c.decodeIfPresent(Bool.self, forKey: .claude7dLimitReached) ?? true
        claude7dReset        = try c.decodeIfPresent(Bool.self, forKey: .claude7dReset)        ?? true
        codex5hResetMinimum = min(100, max(0, try c.decodeIfPresent(Int.self, forKey: .codex5hResetMinimum) ?? 90))
        codexResetMinimum = min(100, max(0, try c.decodeIfPresent(Int.self, forKey: .codexResetMinimum) ?? 90))
        claude5hResetMinimum = min(100, max(0, try c.decodeIfPresent(Int.self, forKey: .claude5hResetMinimum) ?? 90))
        claude7dResetMinimum = min(100, max(0, try c.decodeIfPresent(Int.self, forKey: .claude7dResetMinimum) ?? 90))
        codexTopUp           = try c.decodeIfPresent(Bool.self, forKey: .codexTopUp)           ?? true
    }

    // MARK: - Aggregate computed properties (UI consolidation)
    // Each property covers one window type's threshold alerts (at-%, limit reached).
    // Reads true if any underlying field is on; writes all three simultaneously.

    public var codex5hThresholdAlerts: Bool {
        get { codex5hAt15 || codex5hAt5 || codex5hLimitReached }
        set { codex5hAt15 = newValue; codex5hAt5 = newValue; codex5hLimitReached = newValue }
    }

    public var codexWeeklyThresholdAlerts: Bool {
        get { codexAt15 || codexAt5 || codexLimitReached }
        set { codexAt15 = newValue; codexAt5 = newValue; codexLimitReached = newValue }
    }

    public var claude5hThresholdAlerts: Bool {
        get { claude5hAt15 || claude5hAt5 || claude5hLimitReached }
        set { claude5hAt15 = newValue; claude5hAt5 = newValue; claude5hLimitReached = newValue }
    }

    public var claude7dThresholdAlerts: Bool {
        get { claude7dAt80 || claude7dAt95 || claude7dLimitReached }
        set { claude7dAt80 = newValue; claude7dAt95 = newValue; claude7dLimitReached = newValue }
    }

    // MARK: - Migration

    /// Normalises any threshold group where the three underlying booleans are not all
    /// the same value. Mixed groups are resolved to their OR result (any=true → all-true).
    /// Call once on app launch before UI renders; subsequent interactions use the
    /// aggregate computed properties above which always write all three uniformly.
    public mutating func normalizeThresholds() {
        func normalize(_ a: inout Bool, _ b: inout Bool, _ c: inout Bool) {
            let resolved = a || b || c
            if a != resolved || b != resolved || c != resolved {
                a = resolved; b = resolved; c = resolved
            }
        }
        normalize(&codex5hAt15,  &codex5hAt5,  &codex5hLimitReached)
        normalize(&codexAt15,    &codexAt5,    &codexLimitReached)
        normalize(&claude5hAt15, &claude5hAt5, &claude5hLimitReached)
        normalize(&claude7dAt80, &claude7dAt95, &claude7dLimitReached)
    }
}

// MARK: - AppSettings

public struct AppSettings: Codable, Sendable, Equatable {
    public static let autoRefreshIntervalMinutes = 0
    public static let supportedRefreshIntervalMinutes = [autoRefreshIntervalMinutes, 1, 5, 10, 30]

    public var refreshIntervalMinutes: Int
    public var notifications: NotificationPreferences
    /// Which service's gauge shows in the menu bar when multiple are signed in.
    public var menuBarService: ServiceType
    /// Whether the menu bar shows one selected service or both services side by side.
    public var menuBarDisplayMode: MenuBarDisplayMode
    /// Nil means an older install has not yet received its initial account choice.
    /// An empty array is an explicit app-icon-only choice.
    /// Membership controls visibility; the account list controls display order.
    public var menuBarAccountIDs: [String]?
    /// Whether the user opted into anonymous usage analytics.
    public var analyticsEnabled: Bool
    /// System follows macOS; Light and Dark force the app's windows and popover.
    public var appearance: AppAppearance

    public static let `default` = AppSettings(
        refreshIntervalMinutes: autoRefreshIntervalMinutes,
        notifications: NotificationPreferences(),
        menuBarService: .codex,
        menuBarDisplayMode: .both,
        menuBarAccountIDs: nil,
        analyticsEnabled: false,
        appearance: .system
    )

    public init(
        refreshIntervalMinutes: Int,
        notifications: NotificationPreferences = NotificationPreferences(),
        menuBarService: ServiceType = .codex,
        menuBarDisplayMode: MenuBarDisplayMode = .both,
        menuBarAccountIDs: [String]? = nil,
        analyticsEnabled: Bool = false,
        appearance: AppAppearance = .system
    ) {
        self.refreshIntervalMinutes = Self.normalizeRefreshIntervalMinutes(refreshIntervalMinutes)
        self.notifications = notifications
        self.menuBarService = menuBarService
        self.menuBarDisplayMode = menuBarDisplayMode
        self.menuBarAccountIDs = menuBarAccountIDs
        self.analyticsEnabled = analyticsEnabled
        self.appearance = appearance
    }

    /// Filters the display-ordered account list without changing its order.
    /// Nil retains the legacy service-based display until account choices are initialized.
    public func menuBarAccounts(in orderedAccounts: [ConnectedAccount]) -> [ConnectedAccount]? {
        guard let menuBarAccountIDs else { return nil }
        let selected = Set(menuBarAccountIDs)
        return orderedAccounts.filter { selected.contains($0.id) }
    }

    /// Defaults only apply when adding a new account; existing visibility choices are preserved.
    public mutating func registerMenuBarAccount(
        id: String, existingAccountIDs: [String], showInMenuBar: Bool? = nil
    ) {
        guard !existingAccountIDs.contains(id) else { return }
        var selected = menuBarAccountIDs ?? []
        if (showInMenuBar ?? (existingAccountIDs.count < 2)) && !selected.contains(id) {
            selected.append(id)
        }
        menuBarAccountIDs = selected
    }

    /// Migration-safe decoder: unknown keys are ignored, missing keys use defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedRefreshInterval = try c.decodeIfPresent(Int.self, forKey: .refreshIntervalMinutes)
            ?? Self.autoRefreshIntervalMinutes
        refreshIntervalMinutes = Self.normalizeRefreshIntervalMinutes(decodedRefreshInterval)
        menuBarService = try c.decodeIfPresent(ServiceType.self, forKey: .menuBarService) ?? .codex
        menuBarDisplayMode = try c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode) ?? .both
        menuBarAccountIDs = try c.decodeIfPresent([String].self, forKey: .menuBarAccountIDs)
        notifications = try c.decodeIfPresent(NotificationPreferences.self, forKey: .notifications)
            ?? NotificationPreferences()
        analyticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .analyticsEnabled) ?? false
        // An unknown future value falls back to System rather than failing the whole decode.
        appearance = (try? c.decodeIfPresent(AppAppearance.self, forKey: .appearance)) ?? .system
        // Legacy key `notificationsEnabled` is intentionally not migrated —
        // the default (all on) is the right starting point for all users.
    }

    public static func normalizeRefreshIntervalMinutes(_ minutes: Int) -> Int {
        supportedRefreshIntervalMinutes.contains(minutes) ? minutes : autoRefreshIntervalMinutes
    }

    public var usesAdaptiveRefresh: Bool {
        refreshIntervalMinutes == Self.autoRefreshIntervalMinutes
    }

    public var fixedRefreshInterval: TimeInterval? {
        usesAdaptiveRefresh ? nil : TimeInterval(refreshIntervalMinutes * 60)
    }
}
