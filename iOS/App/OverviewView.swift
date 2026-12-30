import SwiftUI
import MobileAccessCore

struct OverviewView: View {
    @AppStorage("refreshIntervalMinutes") private var refreshMinutes = 0
    @State private var onboarding = OnboardingProgress()
    @State private var showOnboarding = false
    @State private var needsInitialSetup: Bool
    @State private var codex: ProbeModel
    @State private var resetNotice = CodexResetNotice()
    @State private var showResetDetails = false
    @State private var demoResetDismissed = false
    @AppStorage(CodexResetNotice.dismissalKey) private var dismissedResetID = ""
    @State private var navigationID = UUID()
    @State private var selectedService: OverviewService?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var claude: ClaudeProbeModel
    private let isDemo: Bool

    init(isDemo: Bool = false) {
        self.isDemo = isDemo
        let codex = ProbeModel(isDemo: isDemo)
        let claude = ClaudeProbeModel(isDemo: isDemo)
        _codex = State(initialValue: codex)
        _claude = State(initialValue: claude)
        _needsInitialSetup = State(initialValue: !codex.connected && !claude.connected)
    }
    @State private var existingInstallation = UserDefaults.standard.data(forKey: "mobileProbe.codexReading") != nil
        || UserDefaults.standard.data(forKey: "mobileProbe.claudeReading") != nil

    private var resetAnnouncement: CodexResetAnnouncement? {
        if isDemo { return demoResetDismissed ? nil : CodexResetNotice.demoAnnouncement }
        return resetNotice.announcement(dismissedID: dismissedResetID)
    }

    private var hasConnectedService: Bool { codex.connected || claude.connected }

    var body: some View {
        Group {
            if needsInitialSetup {
                OnboardingView(codex: codex, claude: claude, progress: onboarding,
                               allowsDeferral: false, onFinish: { needsInitialSetup = false })
                    .onAppear { onboarding.resumeRequiredSetup(hasConnectedService: hasConnectedService) }
            } else {
                dashboard
            }
        }
        .onAppear {
            MobileAnalytics.shared.observeServices(codex: codex.connected, claude: claude.connected, isDemo: isDemo)
            MobileAnalytics.shared.recordLaunchIfNeeded()
            if scenePhase == .active { MobileAnalytics.shared.recordDailyActiveIfNeeded() }
        }
        .onChange(of: codex.connected) { _, _ in updateAnalyticsServices() }
        .onChange(of: claude.connected) { _, _ in updateAnalyticsServices() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { MobileBackgroundRefresh.shared.scheduleNext() }
            if phase == .active { MobileAnalytics.shared.recordDailyActiveIfNeeded() }
        }
        .onChange(of: hasConnectedService) { _, connected in
            if !connected {
                selectedService = nil
                showOnboarding = false
                onboarding.replay()
                needsInitialSetup = true
            }
        }
    }

    private func updateAnalyticsServices() {
        MobileAnalytics.shared.observeServices(codex: codex.connected, claude: claude.connected, isDemo: isDemo)
    }

    private func refreshUsage() {
        MobileAnalytics.shared.manualRefresh()
        codex.refresh()
        claude.refresh()
    }

    private var dashboard: some View {
        NavigationStack {
            GeometryReader { geometry in
                let wide = min(geometry.size.width, 720) - 32 >= 600 && !typeSize.isAccessibilitySize
                let sideRail = OverviewLayout.hasSideRail(geometry.safeAreaInsets)
                let wideHeader = wide && !sideRail
                OverviewScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if isDemo { DemoBanner() }
                        if codex.connected, let announcement = resetAnnouncement {
                            CodexResetNoticeBanner(announcement: announcement, openDetails: { showResetDetails = true }, dismiss: {
                                if isDemo { demoResetDismissed = true }
                                else { dismissedResetID = announcement.id }
                            }, loading: codex.loading || claude.loading || resetNotice.fetching, wide: wide)
                        }
                        if codex.connected {
                            ProviderDialCard(name: "Codex", icon: ServiceMark.codex, availableWidth: min(geometry.size.width, 720) - 32, reading: codex.reading,
                                             connected: codex.connected, busy: codex.loading, error: codex.error, failure: codex.connectionFailure,
                                             history: codex.history, historyUnavailable: codex.historyUnavailable,
                                             tokenHistory: codex.tokenHistory, tokenHistoryUnavailable: codex.tokenHistoryUnavailable, tokenHistoryLoading: codex.tokenHistoryLoading || (codex.busy && codex.tokenHistory == nil),
                                             onReconnect: { selectedService = .codexAccount }) {
                                selectedService = .codex
                            }
                        }
                        if claude.connected {
                            ProviderDialCard(name: "Claude", icon: ServiceMark.claude, availableWidth: min(geometry.size.width, 720) - 32, reading: claude.reading,
                                             connected: claude.connected, busy: claude.loading, error: claude.error, failure: claude.connectionFailure,
                                             onReconnect: { selectedService = .claudeAccount }) {
                                selectedService = .claude
                            }
                        }
                        overviewFreshness.frame(maxWidth: .infinity).padding(.top, 8)

                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .refreshable {
                    MobileAnalytics.shared.manualRefresh()
                    async let first: Void = codex.refreshAndWait()
                    async let second: Void = claude.refreshAndWait()
                    _ = await (first, second)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if wideHeader {
                        OverviewWideHeader(refreshing: codex.loading || claude.loading,
                                           refreshDisabled: codex.busy || claude.busy,
                                           refresh: refreshUsage,
                                           settings: { selectedService = .settings })
                    } else if sideRail {
                        OverviewWideHeader(showsActions: false)
                    }
                }
                .background { OverviewBackground().ignoresSafeArea() }
                .persistentSystemOverlays(.visible)
                // With a side rail the card column draws the title, so the
                // system title is left empty and inline to take no space.
                .navigationTitle(sideRail ? "" : "AIQuota")
                .toolbarTitleDisplayMode(sideRail ? .inline : .inlineLarge)
                .toolbar(wideHeader ? .hidden : .visible, for: .navigationBar)
                .toolbar {
                    if !wideHeader {
                        OverviewActionsToolbar(refreshing: codex.loading || claude.loading,
                                               refreshDisabled: codex.busy || claude.busy,
                                               sideRail: sideRail,
                                               refresh: refreshUsage,
                                               settings: { selectedService = .settings })
                    }
                }
            }
            .onOpenURL { url in
                guard url.scheme == "aiquota-probe" else { return }
                if url.host == "overview" {
                    showResetDetails = false
                    selectedService = nil
                    navigationID = UUID()
                    codex.refreshOnOpen()
                    claude.refreshOnOpen()
                }
                if url.host == "codex" { selectedService = .codex; codex.refreshOnOpen() }
                if url.host == "claude" { selectedService = .claude; claude.refreshOnOpen() }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                codex.refreshOnOpen()
                claude.refreshOnOpen()
                if !isDemo { await MobileResetNotifications.reconcile() }
            }
            .task(id: "\(scenePhase)-\(refreshMinutes)") {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    let percentages = (codex.reading?.statusPercentages ?? []) + (claude.reading?.statusPercentages ?? [])
                    let nearLimit = percentages.contains { $0 >= 85 }
                    let minutes = refreshMinutes == 0 ? (nearLimit ? 1 : 5) : max(1, refreshMinutes)
                    do { try await Task.sleep(for: .seconds(minutes * 60)) }
                    catch { return }
                    async let first: Void = codex.refreshAndWait()
                    async let second: Void = claude.refreshAndWait()
                    _ = await (first, second)
                }
            }
            .task(id: "\(scenePhase)-\(codex.connected)") {
                guard !isDemo, scenePhase == .active, codex.connected else { return }
                while !Task.isCancelled {
                    await resetNotice.refresh()
                    do { try await Task.sleep(for: .seconds(60)) }
                    catch { return }
                }
            }
        }.id(navigationID).tint(OverviewStyle.accent)
        .task {
            guard !isDemo else { return }
            showOnboarding = onboarding.shouldPresent(
                hasExistingAccount: codex.connected || claude.connected
                    || codex.reading != nil || claude.reading != nil,
                hasExistingInstallation: existingInstallation)
        }
        .sheet(item: $selectedService) { service in
            ServiceAccountSheet(showsClose: service == .settings || service == .codexAccount || service == .claudeAccount || (service == .codex ? !codex.connected : !claude.connected)) {
                switch service {
                case .codexAccount: ProbeView(model: codex, startsSignIn: true)
                case .claudeAccount: ClaudeProbeView(model: claude, startsSignIn: true)
                case .settings:
                    MobileSettingsView(codex: codex, claude: claude, onboarding: onboarding)
                case .codex:
                    if !codex.connected { ProbeView(model: codex) } else {
                    ServiceDetailContent(name: "Codex", icon: ServiceMark.codex, reading: codex.reading,
                        connected: codex.connected, busy: codex.busy, error: codex.error,
                        failure: codex.connectionFailure, history: codex.history, historyUnavailable: codex.historyUnavailable, refresh: { codex.refresh() }) { ProbeView(model: codex, startsSignIn: true) }
                    }
                case .claude:
                    if !claude.connected { ClaudeProbeView(model: claude) } else {
                    ServiceDetailContent(name: "Claude", icon: ServiceMark.claude, reading: claude.reading,
                        connected: claude.connected, busy: claude.busy, error: claude.error,
                        failure: claude.connectionFailure, claudeAccount: claude,
                        refresh: { claude.refresh() }) { ClaudeProbeView(model: claude, startsSignIn: true) }
                    }
                }
            }
        }
        .sheet(isPresented: $showOnboarding, onDismiss: { onboarding.dismiss() }) {
            OnboardingView(codex: codex, claude: claude, progress: onboarding)
        }
        .sheet(isPresented: $showResetDetails) {
            ProbeBrowser(url: CodexResetNotice.website)
        }
    }
    private var overviewFreshness: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let failed = codex.error != nil || codex.connectionFailure != nil
                || claude.error != nil || claude.connectionFailure != nil
            VStack(spacing: 4) {
                if isDemo {
                    Text("Sample usage · No live account data").font(.footnote).foregroundStyle(OverviewStyle.secondary)
                } else if failed {
                    freshness("Codex", reading: codex.reading, connected: codex.connected, busy: codex.loading,
                              failed: codex.error != nil || codex.connectionFailure != nil, at: context.date)
                    freshness("Claude", reading: claude.reading, connected: claude.connected, busy: claude.loading,
                              failed: claude.error != nil || claude.connectionFailure != nil, at: context.date)
                } else if codex.loading || claude.loading {
                    Text("Refreshing…")
                } else if let oldest = [codex.reading, claude.reading].compactMap({ $0?.fetchedAt }).min() {
                    Text(overviewFreshnessLabel(oldest, at: context.date, saved: false, wording: .refreshedEvenWhenOld))
                } else {
                    Text("Connect a service to see your usage.")
                }
            }
            .font(.footnote).foregroundStyle(OverviewStyle.secondary)
            .multilineTextAlignment(.center)
        }
    }
    @ViewBuilder private func freshness(_ name: String, reading: QuotaReading?, connected: Bool,
                                        busy: Bool, failed: Bool, at now: Date) -> some View {
        if connected || reading != nil {
            if busy {
                Text("\(name) refreshing…")
            } else if let reading {
                if failed {
                    Text("\(name) couldn’t update · \(overviewFreshnessLabel(reading.fetchedAt, at: now, saved: true))")
                } else {
                    Text(overviewServiceFreshnessLabel(name, fetchedAt: reading.fetchedAt, at: now))
                }
            } else {
                Text("\(name) · No usage received yet")
            }
        }
    }



}

private enum OverviewService: String, Identifiable {
    case codex, claude, settings, codexAccount, claudeAccount
    var id: String { rawValue }
}

struct AccountConnectionForm: View {
    let plan: String?
    let updated: Date?
    let busy: Bool
    let needsReconnect: Bool
    let error: String?
    var updatesPaused = false
    let retry: () -> Void
    let reconnect: () -> Void
    let disconnect: () -> Void

    var body: some View {
        Form {
            Section {
                LabeledContent(String(localized: "Status"), value: needsReconnect ? String(localized: "Sign-in required") : String(localized: "Connected"))
                if let plan { LabeledContent("Plan", value: plan).fixedSize(horizontal: false, vertical: true) }
                if !needsReconnect, error != nil, !updatesPaused {
                    Button("Retry update", action: retry)
                }
            } footer: {
                if !needsReconnect, let error {
                    Text(updatesPaused ? "Updates temporarily paused. Your account is still connected."
                         : "\(error) Your account is still connected.")
                }
            }.listRowBackground(OverviewStyle.track)
            if needsReconnect {
                Section {
                    Button("Reconnect", action: reconnect)
                } footer: {
                    if let error { Text(error) }
                }.listRowBackground(OverviewStyle.track)
            }
            Section {
                Button("Disconnect", role: .destructive, action: disconnect)
                    .foregroundStyle(OverviewStyle.critical)
            }.listRowBackground(OverviewStyle.track)
        }
        .disabled(busy)
        .scrollContentBackground(.hidden)
        .background { BrandSurfaceBackground().ignoresSafeArea() }
        .toolbarBackground(.hidden, for: .navigationBar)
        .tint(OverviewStyle.accent)
    }
}

/// Close only after this presentation observes a new, confirmed sign-in.
/// Existing accounts and unsuccessful attempts remain available for inspection or retry.
struct DismissAfterAccountConnection: ViewModifier {
    let completionID: UUID?
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onChange(of: completionID) { _, completed in
            if completed != nil { dismiss() }
        }
    }
}

struct ServiceAccountSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var showsClose = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .toolbar {
                    if showsClose {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .tint(OverviewStyle.primary)
                            .accessibilityLabel("Close")
                    }
                    }
                }
        }
        .tint(OverviewStyle.accent)
        .presentationBackground(OverviewStyle.base)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

struct ServiceDetailContent<Account: View>: View {
    let name: String
    let icon: String
    let reading: QuotaReading?
    let connected: Bool
    let busy: Bool
    let error: String?
    let failure: SharedQuotaStore.Failure?
    var identity: AccountPresentation? = nil
    var accountLabel: String? = nil
    var history: CodexUsageHistory? = nil
    var historyUnavailable = false
    var claudeAccount: ClaudeProbeModel? = nil
    let refresh: () -> Void
    @ViewBuilder var account: () -> Account
    @State private var showAccount = false
    @State private var showResetWebsite = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    planLabel
                    if let reading {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text("Allowance · " + overviewFreshnessLabel(reading.fetchedAt, at: context.date,
                                 saved: failure != nil || error != nil))
                                .font(.footnote).foregroundStyle(OverviewStyle.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if needsReconnect {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Reconnect to update details. Your last reading is retained.",
                              systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.callout).foregroundStyle(OverviewStyle.warning)
                        OverviewReconnectButton(accountName: identity?.title ?? name, disabled: busy) {
                            showAccount = true
                        }
                        .accessibilityIdentifier("detailReconnectButton")
                    }
                } else if failure != nil, error == nil {
                    Label("Couldn’t update details. Your last reading is retained.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(OverviewStyle.warning)
                }
                if name == "Codex", history == nil || history?.days.contains(where: { $0.credits != nil }) == true {
                    CodexAnalyticsView(reading: reading, history: history,
                                       historyUnavailable: historyUnavailable, busy: busy, refresh: refresh)
                } else if name == "Claude",
                          reading?.claudeBreakdown != nil || (busy && reading?.monthlyBudget == nil) {
                    ClaudeAnalyticsView(reading: reading, busy: busy,
                                        failed: failure != nil || error != nil, refresh: refresh)
                }
                if name == "Claude", reading?.monthlyBudget != nil, let claudeAccount, !claudeAccount.isDemo {
                    ClaudeEnterpriseDetailView(account: claudeAccount)
                }
                if error != nil || name == "Codex" {
                    Divider()
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(OverviewStyle.warning)
                }
                if name == "Codex" {
                    Button { showResetWebsite = true } label: {
                        Label("Check Codex resets", systemImage: "arrow.up.right")
                    }
                    .accessibilityHint("Opens Codex Resets in the in-app browser")
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background { BrandSurfaceBackground().ignoresSafeArea() }
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle(identity?.title ?? name)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                    .disabled(busy || !connected)
                    .tint(OverviewStyle.primary)
            }
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .tint(OverviewStyle.primary)
                    .accessibilityLabel("Close")
            }
        }
        .sheet(isPresented: $showAccount) {
            ServiceAccountSheet { account() }
        }
        .sheet(isPresented: $showResetWebsite) {
            ProbeBrowser(url: CodexResetNotice.website)
        }
    }
    private var needsReconnect: Bool { failure == .reconnect || failure == .renewal }
    private var planText: String? {
        if let identity { return identity.subtitle(for: .fullIdentity) }
        let plan = reading?.metadata?.displayPlan.map { String(localized: "\($0) plan") } ?? String(localized: "Plan not reported")
        return accountLabel.map { "\($0) · \(plan)" } ?? plan
    }
    @ViewBuilder private var planLabel: some View {
        if let planText {
            Text(planText)
                .font(.subheadline).foregroundStyle(OverviewStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

}

struct UsageLoadingState: ViewModifier {
    let loading: Bool
    var label = String(localized: "Updating usage")
    func body(content: Content) -> some View {
        if loading {
            content.redacted(reason: .placeholder)
                .disabled(true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        } else {
            content
        }
    }
}

/// Preserve the symbol's native size and baseline while keeping its placeholder round.
struct OverviewCircularSymbol: View {
    let systemName: String
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        Image(systemName: systemName)
            .font(.title3)
            .opacity(redactionReasons.contains(.placeholder) ? 0 : 1)
            .overlay {
                if redactionReasons.contains(.placeholder) {
                    Circle().fill(OverviewStyle.track)
                }
            }
            .unredacted()
    }
}

private struct ChartLoadingState: ViewModifier {
    let loading: Bool
    var history = false
    func body(content: Content) -> some View {
        content.opacity(loading ? 0 : 1)
            .overlay {
                if loading {
                    if history {
                        VStack(spacing: 8) {
                            HStack(alignment: .bottom, spacing: 4) {
                                ForEach(0..<30, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 2).fill(OverviewStyle.track)
                                        .frame(height: 20)
                                }
                            }.frame(maxHeight: .infinity, alignment: .bottom)
                            HStack {
                                RoundedRectangle(cornerRadius: 3).fill(OverviewStyle.track).frame(width: 38, height: 10)
                                Spacer()
                                RoundedRectangle(cornerRadius: 3).fill(OverviewStyle.track).frame(width: 30, height: 10)
                            }
                        }.accessibilityHidden(true)
                    } else {
                        RoundedRectangle(cornerRadius: 4).fill(OverviewStyle.track)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityHidden(loading)
    }
}

struct BrandSurfaceBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack(alignment: .top) {
            OverviewStyle.base
            if !reduceTransparency {
                RadialGradient(
                    colors: [OverviewStyle.accent.opacity(scheme == .dark ? 0.14 : 0.08), .clear],
                    center: UnitPoint(x: 0.5, y: 0.38), startRadius: 0, endRadius: 210
                )
                .frame(height: 320)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ProviderDialCard: View {
    let name: String
    let icon: String
    let availableWidth: CGFloat
    let reading: QuotaReading?
    let connected: Bool
    let busy: Bool
    let error: String?
    var failure: SharedQuotaStore.Failure? = nil
    var identity: AccountPresentation? = nil
    var accountLabel: String? = nil
    var history: CodexUsageHistory? = nil
    var historyUnavailable = false
    var tokenHistory: CodexTokenHistory? = nil
    var tokenHistoryUnavailable = false
    var tokenHistoryLoading: Bool? = nil
    var onReconnect: (() -> Void)? = nil
    let onOpen: () -> Void
    var body: some View {
        ProviderDialCardContent(name: name, icon: icon, availableWidth: availableWidth,
            reading: reading, connected: connected, busy: busy, error: error, failure: failure,
            onOpen: onOpen, onReconnect: onReconnect, identity: identity, accountLabel: accountLabel,
            history: history, historyUnavailable: historyUnavailable,
            tokenHistory: tokenHistory, tokenHistoryUnavailable: tokenHistoryUnavailable, tokenHistoryLoading: tokenHistoryLoading)
    }
}

private struct ReconnectButtonAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// The Reconnect action shown on account cards and in the detail sheet,
/// matching the Mac card button. On light glass a tinted bordered fill reads
/// pale, so light mode uses a solid deep-purple fill (white label, ~7:1).
/// Dark mode keeps the tinted fill but with a near-white label: the purple
/// label was 3.5:1 on the pill and read as disabled; #EAD2FF is ~9:1.
struct OverviewReconnectButton: View {
    let accountName: String
    var disabled = false
    /// Cards use a small button with 13 pt text to match their detail lines.
    var compact = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if colorScheme == .light {
                Button("Reconnect", action: action)
                    .buttonStyle(.borderedProminent).tint(OverviewStyle.reconnectFill)
            } else {
                Button(action: action) {
                    Text("Reconnect").foregroundStyle(OverviewStyle.reconnectInk)
                }
                .buttonStyle(.bordered).tint(OverviewStyle.accent)
            }
        }
        .font(compact ? Font.footnote.weight(.semibold) : nil)
        .controlSize(compact ? .small : .regular)
        .disabled(disabled)
        .accessibilityLabel("Reconnect \(accountName)")
    }
}

/// Shared semantic colors for the iOS overview.
enum OverviewStyle {
    static let accent = Color("OverviewAccent")
    static let resetAccent = Color("OverviewResetAccent")
    static let warning = Color("OverviewWarning")
    static let critical = Color("OverviewCritical")
    static let primary = Color("OverviewPrimary")
    static let secondary = Color("OverviewSecondary")
    static let tertiary = Color("OverviewTertiary")
    static let track = Color(uiColor: .quaternarySystemFill)
    static let base = Color("OverviewBase")
    static let radius: CGFloat = 28
    static let accountRadius: CGFloat = 24
    static let glass = accent.opacity(0.06)
    static let controlLavender = Color(red: 0.74, green: 0.61, blue: 0.84)
    /// Light-mode Reconnect fill; the Mac gauge accent (#8530BD).
    static let reconnectFill = Color(red: 0x85 / 255, green: 0x30 / 255, blue: 0xBD / 255)
    /// Dark-mode Reconnect label; the Mac's near-white caption ink (#EAD2FF).
    static let reconnectInk = Color(red: 0xEA / 255, green: 0xD2 / 255, blue: 0xFF / 255)
    static let overviewTrack = Color(uiColor: UIColor { traits in
        (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black).withAlphaComponent(0.10)
    })
    /// Unused capacity: the empty dial track and token-grid days without usage.
    /// The dial colour at low opacity keeps it purple instead of gray.
    static let overviewEmpty = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xC8 / 255, green: 0x6C / 255, blue: 0xF5 / 255, alpha: 0.16)
            : UIColor(red: 0x85 / 255, green: 0x30 / 255, blue: 0xBD / 255, alpha: 0.12)
    })
}

/// Align wide-window navigation with the same centered column as the account cards.
struct OverviewWideHeader: View {
    var refreshing = false
    var refreshDisabled = false
    /// Off when the buttons live in the iPhone Duo's side rail instead.
    var showsActions = true
    var refresh: () -> Void = {}
    var settings: () -> Void = {}

    var body: some View {
        HStack {
            Text("AIQuota")
                .font(.largeTitle.bold())
                .foregroundStyle(OverviewStyle.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 24)
            if showsActions {
                OverviewActions(refreshing: refreshing, refreshDisabled: refreshDisabled,
                                refresh: refresh, settings: settings)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("wideOverviewHeader")
    }
}

/// A slightly lifted version of the card surface, legible over the bright header.
struct OverviewActions: View {
    /// The glyphs take the accent. Dark mode lifts it to the light reset purple
    /// (#D77EF7) so the glyphs stay crisp over the purple header.
    static var glyphStyle: Color { glassGlyph }
    static let glassGlyph = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xD7 / 255, green: 0x7E / 255, blue: 0xF7 / 255, alpha: 1)
            : (UIColor(named: "OverviewAccent") ?? .systemPurple)
    })

    var refreshing = false
    var refreshDisabled = false
    let refresh: () -> Void
    let settings: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: refresh) {
                ZStack {
                    Image(systemName: "arrow.clockwise").opacity(refreshing ? 0 : 1)
                    ProgressView().opacity(refreshing ? 1 : 0)
                }
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(refreshDisabled)
            .accessibilityLabel(refreshing ? "Refreshing usage" : "Refresh usage")
            Button(action: settings) {
                Image(systemName: "gearshape")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Settings")
        }
        .font(.system(size: 20))
        .buttonStyle(.plain)
        .foregroundStyle(OverviewActions.glyphStyle)
        .background { OverviewActionSurface() }
    }
}

/// The refresh/settings capsule sits on the same surface as the account cards.
struct OverviewActionSurface: View {
    var body: some View { OverviewAccountSurface() }
}

/// Quiet navigation/dismissal chrome shared by account and alert cards.
/// The glyph stays readable while only its surrounding circle is translucent.
struct OverviewControlGlyph: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(contrast == .increased
                ? (scheme == .dark ? Color(red: 0.91, green: 0.84, blue: 0.98)
                                   : Color(red: 0.28, green: 0.16, blue: 0.38))
                : (scheme == .dark ? OverviewStyle.controlLavender : Color(red: 0.43, green: 0.28, blue: 0.54)))
            .frame(width: 20, height: 20)
            .background {
                Circle().fill(reduceTransparency
                    ? (scheme == .dark ? Color(red: 0.23, green: 0.16, blue: 0.30)
                                       : Color(red: 0.87, green: 0.81, blue: 0.92))
                    : OverviewStyle.controlLavender.opacity(contrast == .increased ? 0.24 : 0.14))
            }
            .accessibilityHidden(true)
    }
}

/// iPhone Duo's open display puts the status bar in a strip down one side in
/// landscape, and the system stacks standard toolbar buttons under it. The
/// strip shows up as unequal leading and trailing safe-area insets.
enum OverviewLayout {
    static func hasSideRail(_ insets: EdgeInsets) -> Bool {
        abs(insets.trailing - insets.leading) > 24
    }
}

struct OverviewActionsToolbar: ToolbarContent {
    var refreshing = false
    var refreshDisabled = false
    /// Separate symbol buttons, so the system can stack them in the side rail.
    var sideRail = false
    let refresh: () -> Void
    let settings: () -> Void

    private var actions: some View {
        OverviewActions(refreshing: refreshing, refreshDisabled: refreshDisabled,
                        refresh: refresh, settings: settings)
    }

    var body: some ToolbarContent {
        if sideRail {
            // The rail is system chrome: plain bar buttons, which iOS places under
            // the clock and status on its own glass pill. Only the glyphs are ours.
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: refresh) {
                    if refreshing { ProgressView() }
                    else { Label("Refresh usage", systemImage: "arrow.clockwise") }
                }
                .disabled(refreshDisabled)
                .accessibilityLabel(refreshing ? "Refreshing usage" : "Refresh usage")
                .tint(OverviewActions.glyphStyle)
                Button(action: settings) { Label("Settings", systemImage: "gearshape") }
                    .tint(OverviewActions.glyphStyle)
            }
        } else {
            capsule
        }
    }

    @ToolbarContentBuilder private var capsule: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) { actions }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) { actions }
        }
    }
}

struct OverviewBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                OverviewStyle.base
                if !reduceTransparency && scheme == .light {
                    // Two soft accent glows along the top, as on the 2.0 site's light theme.
                    // The see-through cards' white edges need this little colour to read.
                    glow(OverviewStyle.accent.opacity(0.10), x: 0.92, width: 420, height: 300, in: geometry.size)
                    glow(OverviewStyle.accent.opacity(0.06), x: 0.20, width: 360, height: 210, in: geometry.size)
                } else if !reduceTransparency {
                    // Dark: plum wash from the top, accent glow top trailing.
                    LinearGradient(stops: [
                        .init(color: Color(red: 102/255, green: 31/255, blue: 143/255).opacity(0.72), location: 0),
                        .init(color: OverviewStyle.accent.opacity(0.12), location: 0.4),
                        .init(color: .clear, location: 0.7)
                    ], startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [OverviewStyle.accent.opacity(0.35), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: geometry.size.width * 0.85)
                }
            }
        }.accessibilityHidden(true)
    }

    /// An elliptical glow hanging from the top edge, sized in points like the site's CSS.
    private func glow(_ color: Color, x: CGFloat, width: CGFloat, height: CGFloat, in size: CGSize) -> some View {
        RadialGradient(colors: [color, .clear], center: .center, startRadius: 0, endRadius: width)
            .frame(width: width * 2, height: width * 2)
            .scaleEffect(x: 1, y: height / width)
            .position(x: size.width * x, y: 0)
            .allowsHitTesting(false)
    }
}

struct OverviewCardMaterial: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // Regular glass lets the OS apply the user's Liquid Glass appearance and accessibility settings.
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: OverviewStyle.radius))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: OverviewStyle.radius))
        }
    }
}

/// Account cards, the alerts list, the demo banner and the refresh/settings capsule
/// share one surface: a translucent fill with a glassy edge.
/// Dark: accent 6% with a white 14% line on top and a white 8% hairline.
/// Light: white 35% with a white hairline, a brighter top line and a soft plum shadow.
/// Reduce Transparency makes the fill opaque; Increase Contrast strengthens the edge.
struct OverviewAccountSurface: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var pressed = false

    private static let plum = Color(red: 46 / 255, green: 16 / 255, blue: 74 / 255)
    private static let opaqueDark = Color(red: 0.11, green: 0.07, blue: 0.14)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OverviewStyle.accountRadius)
        let increased = contrast == .increased
        Group {
            if scheme == .dark {
                shape.fill(reduceTransparency ? Self.opaqueDark : OverviewStyle.glass)
                    .overlay(alignment: .top) { Color.white.opacity(0.14).frame(height: 1) }
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(Color.white.opacity(increased ? 0.30 : 0.08), lineWidth: increased ? 1 : 0.5) }
            } else {
                shape.fill(Color.white.opacity(reduceTransparency ? 1 : 0.35))
                    .overlay(alignment: .top) { Color.white.opacity(0.90).frame(height: 1) }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(increased ? Self.plum.opacity(0.22) : Color.white.opacity(0.85),
                                           lineWidth: increased ? 1 : 0.5)
                    }
                    .shadow(color: Self.plum.opacity(0.05), radius: 7, y: 4)
            }
        }
        .overlay { shape.fill(OverviewStyle.accent.opacity(pressed ? 0.05 : 0)) }
        .allowsHitTesting(false)
    }
}

struct OverviewAccountButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background { OverviewAccountSurface(pressed: configuration.isPressed) }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct OverviewScrollEdges: Equatable {
    var top = false
    var bottom = false

    init(contentFrame: CGRect = .zero, viewportHeight: CGFloat = 0) {
        let overflow = viewportHeight > 0 && contentFrame.height > viewportHeight + 1
        top = overflow && contentFrame.minY < -1
        bottom = overflow && contentFrame.maxY > viewportHeight + 1
    }
}

/// MacAccountGridView's 24pt mask, with geometry observation that also works on iOS 17.
struct OverviewScrollView<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Namespace private var coordinateSpace
    @State private var scrollEdges = OverviewScrollEdges()
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        let space = coordinateSpace
        let height = viewportHeight
        ScrollView {
            content()
                .onGeometryChange(for: OverviewScrollEdges.self) { geometry in
                    OverviewScrollEdges(contentFrame: geometry.frame(in: .named(space)), viewportHeight: height)
                } action: { scrollEdges = $0 }
        }
        .coordinateSpace(name: space)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        .mask {
            GeometryReader { geometry in
                let fade = min(0.5, 24 / max(1, geometry.size.height))
                LinearGradient(stops: [
                    .init(color: scrollEdges.top ? .clear : .black, location: 0),
                    .init(color: .black, location: scrollEdges.top ? fade : 0),
                    .init(color: .black, location: scrollEdges.bottom ? 1 - fade : 1),
                    .init(color: scrollEdges.bottom ? .clear : .black, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

/// Mac row line boxes, scaled with Dynamic Type and native accessibility leading.
private struct OverviewDetailType: ViewModifier {
    var title = false
    var weight: Font.Weight = .semibold
    var wide = false
    @ScaledMetric(relativeTo: .title3) private var titleSize = 20.0
    @ScaledMetric(relativeTo: .footnote) private var bodySize = 13.0
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        let scale = title ? titleSize / 20 : bodySize / 13
        let size = (title ? (wide ? 22.0 : 20.0) : (wide ? 15.0 : 13.0)) * scale
        let lineHeight = (title ? (wide ? 26.0 : 24.0) : (wide ? 20.0 : 16.0)) * scale
        let nativeHeight = UIFont.systemFont(ofSize: size, weight: weight == .regular ? .regular : .semibold).lineHeight
        content
            .font(.system(size: size, weight: weight))
            .tracking((title ? -0.25 : 0) * scale)
            .padding(.vertical, typeSize.isAccessibilitySize ? 0 : (lineHeight - nativeHeight) / 2)
    }
}

struct ProviderDialCardContent: View {
    let name: String
    let icon: String
    let availableWidth: CGFloat
    let reading: QuotaReading?
    let connected: Bool
    let busy: Bool
    let error: String?
    var failure: SharedQuotaStore.Failure? = nil
    var onOpen: (() -> Void)? = nil
    var onReconnect: (() -> Void)? = nil
    var identity: AccountPresentation? = nil
    var accountLabel: String? = nil
    var history: CodexUsageHistory? = nil
    var historyUnavailable = false
    var tokenHistory: CodexTokenHistory? = nil
    var tokenHistoryUnavailable = false
    var tokenHistoryLoading: Bool? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var dialSize = 108.0
    private var needsReconnect: Bool { !connected || failure == .reconnect || failure == .renewal }
    private var worst: Double {
        reading?.statusPercentages.max() ?? 0
    }
    /// The model-only weekly limit ("Fable"), shown only beside a 7d ring.
    private var modelLimit: ClaudeModelLimit? { connected ? reading?.displayedModelLimit : nil }
    private var modelSegment: ClaudeModelLimit.RingSegment? { connected ? reading?.modelRingSegment : nil }
    /// Set once the model-only limit is the closest one: it takes the dial's second line.
    private var closestModelLimit: ClaudeModelLimit? { connected ? reading?.closestModelLimit : nil }
    private var budgetOnly: MonthlyBudget? {
        reading?.windows.isEmpty == true ? reading?.monthlyBudget : nil
    }
    private var tint: Color {
        if !connected { return OverviewStyle.tertiary }
        if worst >= 95 { return OverviewStyle.critical }
        if worst >= 85 { return OverviewStyle.warning }
        return OverviewStyle.accent
    }
    private let secondaryOpacity = 0.7
    private var usesColumns: Bool { !typeSize.isAccessibilitySize && availableWidth - 32 >= min(dialSize, 200) + 180 }
    private var usesWideLayout: Bool { availableWidth >= 600 && !typeSize.isAccessibilitySize }
    private var displayedDialSize: CGFloat { min(dialSize * (usesWideLayout ? 160.0 / 108.0 : 1), 200) }
    private var supportingTextColor: Color {
        usesWideLayout ? OverviewStyle.primary.opacity(0.8) : OverviewStyle.secondary
    }
    private var resetTextColor: Color {
        usesWideLayout && colorScheme == .dark
            ? Color(red: 0.90, green: 0.69, blue: 1.0) : OverviewStyle.resetAccent
    }
    private var historyWidth: CGFloat {
        usesWideLayout ? availableWidth - 40 - displayedDialSize - 40
            : availableWidth - 32 + 2 * Self.strokeOutset
    }

    var body: some View {
        if let open = onOpen ?? onReconnect {
            Button(action: open) { cardContent }
                .buttonStyle(OverviewAccountButtonStyle())
                .accessibilityIdentifier(name == "Codex" ? "codexServiceCard" : "claudeServiceCard")
                .accessibilityHint("Opens \(name) service sheet")
                .accessibilityActions {
                    if needsReconnect, let onReconnect {
                        Button("Reconnect", action: onReconnect)
                    }
                }
                // Overlay the Reconnect control as a sibling of the card button,
                // not inside its label, so its tap never also opens the details.
                .overlayPreferenceValue(ReconnectButtonAnchor.self) { anchor in
                    if let anchor, let onReconnect {
                        GeometryReader { geometry in
                            let bounds = geometry[anchor]
                            reconnectButton(onReconnect)
                                .frame(width: bounds.width, height: bounds.height)
                                .position(x: bounds.midX, y: bounds.midY)
                        }
                    }
                }
        } else {
            cardContent.background { OverviewAccountSurface() }
        }
    }
    private var showsTokenHistory: Bool {
        name == "Codex" && connected && MobileTokenHistoryView.presentation(
            history: tokenHistory, unavailable: tokenHistoryUnavailable,
            loading: tokenHistoryLoading ?? busy, weeks: MobileTokenHistoryView.weekCount(for: historyWidth)) == .populated
    }
    private var cardContent: some View {
        Group {
            if usesWideLayout {
                HStack(alignment: showsTokenHistory ? .top : .center, spacing: 40) {
                    dial.modifier(UsageLoadingState(loading: busy && reading == nil))
                    VStack(alignment: .leading, spacing: 0) {
                        details.modifier(UsageLoadingState(loading: busy && reading == nil))
                        tokenActivity
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    summary.modifier(UsageLoadingState(loading: busy && reading == nil))
                    tokenActivity
                }
            }
        }
        .padding(.horizontal, usesWideLayout ? 20 : 16)
        .padding(.top, usesWideLayout ? 20 : 21)
        .padding(.bottom, usesWideLayout ? 20 : (showsTokenHistory ? 16 : 21))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: OverviewStyle.accountRadius))
    }

    @ViewBuilder private var tokenActivity: some View {
        if showsTokenHistory {
            MobileTokenHistoryView(history: tokenHistory,
                unavailable: tokenHistoryUnavailable, loading: tokenHistoryLoading ?? busy,
                availableWidth: historyWidth)
                .padding(.horizontal, usesWideLayout ? 0 : -Self.strokeOutset)
                .padding(.top, 8)
        }
    }

    private var summary: some View {
        Group {
            if usesColumns {
                HStack(alignment: .top, spacing: 20) { dial; details }
            } else {
                VStack(alignment: .leading, spacing: 12) { dial; details }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            accountSummary
        }.padding(.top, usesWideLayout && !showsTokenHistory ? 0 : 8).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var accountSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 4) {
                    Text(identity?.service ?? name).unredacted().modifier(OverviewDetailType(title: true, wide: usesWideLayout)).foregroundStyle(OverviewStyle.primary)
                    if hasIssue {
                        // Matches the Mac card: amber says what's wrong, the
                        // purple Reconnect button below is how to fix it.
                        Image(systemName: "exclamationmark.triangle.fill")
                            .modifier(OverviewDetailType(wide: usesWideLayout))
                            .foregroundStyle(OverviewStyle.warning)
                            .padding(.leading, 4)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    if onOpen != nil {
                        OverviewControlGlyph(symbol: "chevron.right")
                    }
                }
                Text(connected ? (identity?.subtitle ?? ((reading?.metadata?.displayPlan.map { String(localized: "\($0) plan") } ?? String(localized: "Plan not reported"))
                    + (accountLabel.map { " · \($0)" } ?? ""))) : String(localized: "Not connected"))
                    .modifier(OverviewDetailType(weight: .semibold, wide: usesWideLayout)).foregroundStyle(OverviewStyle.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if connected {
                VStack(alignment: .leading, spacing: 0) {
                    if let windows = reading?.windows, QuotaWindow.allAwaitConfirmation(windows) {
                        // Every window passed at once (a full reset): one line, not one per window.
                        Text(QuotaWindow.combinedAwaitingConfirmation)
                            .modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout))
                            .foregroundStyle(resetTextColor)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(reading?.windows ?? []) { window in
                            resetCaption(window, label: window.resetLabel)
                        }
                        if let modelLimit {
                            // The reading that is not in the dial: the model-only limit
                            // normally, or the week once its name took the second line.
                            Text(modelLimit.caption(weekly: reading?.weekly))
                                .modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout)).monospacedDigit()
                                .foregroundStyle(resetTextColor)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let budget = reading?.monthlyBudget {
                        // Same purple and regular weight as the reset captions,
                        // matching the Mac card's budget line (13pt regular, tabular digits).
                        // One line: the reset caption below already names the period.
                        Text(budget.usageText)
                            .modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout)).monospacedDigit()
                            .foregroundStyle(resetTextColor)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        if let reading, let reset = budget.confirmedResetDescription(readingAt: reading.fetchedAt) {
                            Text(reset).modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout)).monospacedDigit()
                                .foregroundStyle(resetTextColor)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if showsReconnectButton, let onReconnect {
                    // Placeholder that reserves the layout slot; the live button
                    // is overlaid outside the card's own Button in `body`.
                    reconnectButton(onReconnect)
                        .hidden()
                        .accessibilityHidden(true)
                        .anchorPreference(key: ReconnectButtonAnchor.self, value: .bounds) { $0 }
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                    if let creditsSpent { spending(creditsSpent) }
                } else if showsStatusText || creditsSpent != nil {
                    // Status and credits read as one block: no gap between the lines.
                    VStack(alignment: .leading, spacing: 0) {
                        if showsStatusText {
                            Text(statusText).modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout))
                                .foregroundStyle(failure != nil || error != nil ? OverviewStyle.warning : OverviewStyle.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let creditsSpent { spending(creditsSpent) }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var hasIssue: Bool { connected && (failure != nil || error != nil) }
    // The model-only limit has its own caption line, so it does not add "Limit reached".
    private var showsStatusText: Bool {
        failure != nil || error != nil || reading == nil
            || ((reading?.windows.map(\.usedPercent) ?? []) + (reading?.monthlyBudget.map { [$0.usedPercent] } ?? [])).contains { $0 >= 100 }
    }
    private var creditsSpent: Double? {
        guard reading?.monthlyBudget == nil, let spent = reading?.metadata?.usageSpent, spent > 0 else { return nil }
        return spent
    }
    private var showsReconnectButton: Bool {
        (failure == .reconnect || failure == .renewal) && onReconnect != nil
    }
    private func reconnectButton(_ action: @escaping () -> Void) -> some View {
        OverviewReconnectButton(accountName: identity?.title ?? name, disabled: busy, compact: true, action: action)
            .accessibilityIdentifier(name == "Codex" ? "codexReconnectButton" : "claudeReconnectButton")
    }
    private var statusText: String {
        if failure == .reconnect || failure == .renewal { return String(localized: "Reconnect to update") }
        if failure != nil || error != nil { return String(localized: "Couldn’t update · Saved reading") }
        if reading == nil { return busy ? String(localized: "Loading allowance…") : String(localized: "No reading yet") }
        return String(localized: "Limit reached")
    }
    private func spending(_ amount: Double) -> some View {
        let value = reading?.metadata?.usageCurrency.map { amount.formatted(.currency(code: $0)) }
            ?? String(localized: "\(amount.formatted(.number.precision(.fractionLength(0...2)))) credits")
        return Text("Credits used  \(value)")
            .modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout)).monospacedDigit()
            .foregroundStyle(supportingTextColor)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Credits used: \(value)")
    }

    // Mirror MacAccountDial; iOS scales all geometry together, capped at 200pt.
    static let strokeOutset: CGFloat = 5
    private var dialScale: CGFloat { displayedDialSize / 108 }
    private var showsSecondary: Bool { reading?.secondaryWindow != nil || reading == nil }
    var dial: some View {
        let primary = reading?.primaryWindow ?? budgetOnly.map {
            QuotaWindow(usedPercent: $0.usedPercent, durationSeconds: 30 * 86400, resetsAt: $0.resetsAt)
        }
        let scale = dialScale
        return ZStack {
            arc(primary, lineWidth: (showsSecondary ? 7 : 10) * scale, opacity: 1)
            if showsSecondary {
                arc(reading?.secondaryWindow, lineWidth: 7 * scale, opacity: secondaryOpacity)
                    .padding(9 * scale)
                modelArc(scale: scale).padding(Self.modelTrackInset * scale)
            }
            // Two readouts (Figma "Gauge / iPhone / Claude Personal"): logo 3pt
            // above a tight pair of 19pt lines on a 17pt pitch, the block sitting
            // lower in the ring. A single readout keeps the looser Codex stack.
            VStack(spacing: (showsSecondary ? Self.dualLogoGap : 5) * scale) {
                Image(icon).resizable().scaledToFit().frame(width: 18 * scale, height: 18 * scale)
                VStack(spacing: (showsSecondary ? Self.dualLinePitch - Self.dualLineHeight : 2) * scale) {
                    if let budget = budgetOnly {
                        // One line, "44% 30d", like the Mac dial: the key is the
                        // calendar month's length and takes the ring's tint.
                        Text("\(budget.displayPercent)% \(MonthlyBudget.periodLabel(containing: reading?.fetchedAt ?? .now))")
                            .font(.system(size: 16 * scale, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    } else {
                        dialValue(primary, label: primary?.compactLabel ?? WindowKeyText.hours(5))
                    }
                    if showsSecondary {
                        Group {
                            if let closestModelLimit {
                                // The swap: the closest limit's name replaces the 7d key.
                                dialText(closestModelLimit.readout)
                            } else {
                                dialValue(reading?.secondaryWindow, label: WindowKeyText.days(7))
                            }
                        }.opacity(secondaryOpacity)
                    }
                }
            }
            .frame(width: (modelSegment != nil ? Self.modelReadoutWidth : 80) * scale)
            .offset(y: (showsSecondary ? Self.dualReadoutOffset : 0) * scale)
            .foregroundStyle(tint)
        }
        .frame(width: 108 * scale, height: 108 * scale)
        .padding(.top, Self.strokeOutset * scale)
        .frame(height: 103 * scale, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) allowance used")
        .accessibilityValue(reading?.accessibilitySummary ?? String(localized: "Allowance unavailable"))
    }
    // Dual-ring readout geometry, shared with MacAccountDial.
    static let dualLogoGap: CGFloat = 3
    static let dualLineHeight: CGFloat = 19
    static let dualLinePitch: CGFloat = 17
    /// Centres the 57pt block (18 + 3 + 17 + 19) 1.5pt above the ring centre,
    /// putting the logo top 29pt below the top of the 103pt dial.
    static let dualReadoutOffset: CGFloat = -1.5
    /// The model track rides just inside the second ring: that ring's inner edge
    /// (9 + 3.5) plus a 1.5pt gap and half the track's own 2pt width.
    static let modelTrackInset: CGFloat = 15
    /// Half the cap tick's width as a fraction of the model track (about 1.25pt).
    private static let capTickHalfWidth = 0.005
    /// The second line sits low, where the track starts, so with a track the
    /// readouts keep to the chord between its ends and step down in size.
    static let modelReadoutWidth: CGFloat = 58
    /// Both lines share one size, as on the Mac: 14.4pt beside the track, 11.2pt
    /// once a model name ("92% Fable") takes the second line.
    private var modelReadoutScale: CGFloat {
        modelSegment == nil ? 1 : closestModelLimit == nil ? 0.9 : 0.7
    }
    private func dialValue(_ window: QuotaWindow?, label: String) -> some View {
        dialText(window.map { "\($0.displayPercent)% \(label)" } ?? "— \(label)")
    }
    private func dialText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 16 * dialScale * modelReadoutScale, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(height: showsSecondary ? Self.dualLineHeight * dialScale : nil)
    }
    /// A model-only limit: a thin track inside the 7d ring in that ring's tone,
    /// never the 5h tone, with a tick where the model's cap sits.
    @ViewBuilder private func modelArc(scale: CGFloat) -> some View {
        if let segment = modelSegment {
            let cap = 0.75 * segment.cap
            ZStack {
                Circle().trim(from: 0, to: 0.75 * segment.share)
                    .stroke(tint.opacity(secondaryOpacity), style: StrokeStyle(lineWidth: 2 * scale, lineCap: .butt))
                Circle().trim(from: max(0, cap - Self.capTickHalfWidth), to: min(0.75, cap + Self.capTickHalfWidth))
                    .stroke(tint.opacity(secondaryOpacity), style: StrokeStyle(lineWidth: 4 * scale, lineCap: .butt))
                    // Grow inward from the track's outer edge, clear of the 7d ring.
                    .padding(1 * scale)
            }
            .rotationEffect(.degrees(135))
        }
    }

    private func resetCaption(_ window: QuotaWindow?, label: String) -> some View {
        let text: String = {
            guard let window else { return String(localized: "\(label) not reported") }
            return "\(label) \(window.resetDescription())"
        }()
        return Text(text).modifier(OverviewDetailType(weight: .regular, wide: usesWideLayout)).monospacedDigit()
            .foregroundStyle(window == nil ? supportingTextColor : resetTextColor)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func arc(_ window: QuotaWindow?, lineWidth: CGFloat, opacity: Double) -> some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(OverviewStyle.overviewEmpty, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            if connected, let window {
                Circle().trim(from: 0, to: 0.75 * min(100, max(0, window.usedPercent)) / 100)
                    .stroke(tint.opacity(opacity), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            }
        }.rotationEffect(.degrees(135))
    }

}



enum OverviewFreshnessWording { case updated, refreshed, refreshedEvenWhenOld }

/// "just now", "5 minutes ago", "2 hours ago" (plural forms live in the String Catalog).
func overviewRelativeAge(_ elapsed: Int) -> String {
    if elapsed < 60 { return String(localized: "just now", comment: "Age of a usage reading, as in “Updated just now”.") }
    if elapsed < 3600 { return String(localized: "\(elapsed / 60) minutes ago", comment: "Age of a usage reading, as in “Updated 5 minutes ago”. Needs plural forms.") }
    return String(localized: "\(elapsed / 3600) hours ago", comment: "Age of a usage reading, as in “Updated 2 hours ago”. Needs plural forms.")
}

func overviewFreshnessLabel(_ fetchedAt: Date, at now: Date, saved: Bool, wording: OverviewFreshnessWording = .updated) -> String {
    let elapsed = max(0, Int(now.timeIntervalSince(fetchedAt)))
    let relative = overviewRelativeAge(elapsed)
    if saved { return String(localized: "Last updated \(relative)") }
    if elapsed >= 1800, wording != .refreshedEvenWhenOld { return String(localized: "Older reading · \(relative)") }
    return wording == .updated ? String(localized: "Updated \(relative)") : String(localized: "Refreshed \(relative)")
}

/// One service's freshness line, such as "Codex updated 5 minutes ago".
func overviewServiceFreshnessLabel(_ name: String, fetchedAt: Date, at now: Date) -> String {
    let elapsed = max(0, Int(now.timeIntervalSince(fetchedAt)))
    let relative = overviewRelativeAge(elapsed)
    if elapsed >= 1800 { return String(localized: "\(name) older reading · \(relative)", comment: "First value is Codex or Claude.") }
    return String(localized: "\(name) updated \(relative)", comment: "First value is Codex or Claude.")
}
