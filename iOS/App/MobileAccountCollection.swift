import Foundation
import Observation
import WidgetKit
import MobileAccessCore

/// Keeps one model per local connection. The registry is shared with widgets, while
/// models and in-flight requests stay private to the app process.
@MainActor @Observable
final class MobileAccountCollection {
    private(set) var profiles: [AccountProfile] = []
    private var codexModels: [String: ProbeModel] = [:]
    private var claudeModels: [String: ClaudeProbeModel] = [:]
    let setupCodex: ProbeModel
    let setupClaude: ClaudeProbeModel
    private let fixtureMode: Bool

    init(fixtureProfiles: [AccountProfile]? = nil) {
        fixtureMode = fixtureProfiles != nil
        setupCodex = ProbeModel(isDemo: fixtureMode)
        setupClaude = ClaudeProbeModel(isDemo: fixtureMode)
        if let fixtureProfiles {
            profiles = fixtureProfiles
            for profile in fixtureProfiles {
                switch profile.service {
                case .codex:
                    codexModels[profile.id] = ProbeModel(isDemo: true, profile: profile)
                case .claude:
                    claudeModels[profile.id] = ClaudeProbeModel(isDemo: true, profile: profile)
                }
            }
        } else { reload() }
    }

    func reload() {
        guard !fixtureMode else { return }
        let current = AccountRegistry.all()
        for profile in current {
            switch profile.service {
            case .codex:
                if codexModels[profile.id] == nil {
                    codexModels[profile.id] = profile.isLegacy ? setupCodex : ProbeModel(profile: profile)
                }
            case .claude:
                if claudeModels[profile.id] == nil {
                    claudeModels[profile.id] = profile.isLegacy ? setupClaude : ClaudeProbeModel(profile: profile)
                }
            }
        }
        let codexIDs = Set(current.filter { $0.service == .codex }.map(\.id))
        let claudeIDs = Set(current.filter { $0.service == .claude }.map(\.id))
        codexModels = codexModels.filter { codexIDs.contains($0.key) }
        claudeModels = claudeModels.filter { claudeIDs.contains($0.key) }
        profiles = current
        // Upgrade untouched legacy names immediately when saved plan metadata is available.
        var renamed = false
        for profile in current where profile.suggestedNamePending == true {
            guard let plan = connectedPlan(for: profile) else { continue }
            AccountRegistry.applySuggestedPlan(service: profile.service, id: profile.id, plan: plan)
            renamed = true
        }
        if renamed {
            profiles = AccountRegistry.all()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func all(_ service: QuotaService) -> [AccountProfile] {
        profiles.filter { $0.service == service }
    }

    func connected(_ service: QuotaService) -> [AccountProfile] {
        all(service).filter { profile in
            switch service {
            case .codex: codex(profile)?.connected == true
            case .claude: claude(profile)?.connected == true
            }
        }
    }

    var hasConnection: Bool {
        !connected(.codex).isEmpty || !connected(.claude).isEmpty
    }

    func codex(_ profile: AccountProfile) -> ProbeModel? { codexModels[profile.id] }
    func claude(_ profile: AccountProfile) -> ClaudeProbeModel? { claudeModels[profile.id] }

    func suggestedName(for service: QuotaService) -> String {
        // This is only a placeholder until this connection supplies its own plan.
        AccountNameSuggestion.make(service: service.name, plan: nil,
            existingLabels: all(service).map(\.label))
    }

    private func connectedPlan(for profile: AccountProfile) -> String? {
        guard connected(profile.service).contains(where: { $0.id == profile.id }) else { return nil }
        let plan = (profile.service == .codex
            ? codex(profile)?.reading?.metadata?.displayPlan
            : claude(profile)?.reading?.metadata?.displayPlan)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let plan, !plan.isEmpty, plan.caseInsensitiveCompare("Unknown") != .orderedSame else { return nil }
        return plan
    }

    /// Called after the connection sheet closes, in Settings and guided setup.
    /// Only successful connections proceed to naming.
    func finishAdding(_ profile: AccountProfile) -> AccountProfile? {
        guard connected(profile.service).contains(where: { $0.id == profile.id }) else {
            discardIfUnconnected(profile)
            return nil
        }
        updateSuggestedNameIfReady(profile)
        return profiles.first { $0.orderKey == profile.orderKey }
    }

    @discardableResult func add(_ service: QuotaService, named requestedName: String? = nil) -> AccountProfile {
        let suggested = suggestedName(for: service)
        let trimmed = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? suggested
        let pending = trimmed == nil || trimmed?.isEmpty == true
        if fixtureMode {
            let profile = AccountProfile(id: UUID().uuidString, service: service,
                                         label: name, isLegacy: false, suggestedNamePending: pending, labelExplicitlyNamed: !pending)
            profiles.append(profile)
            if service == .codex { codexModels[profile.id] = ProbeModel(isDemo: true, profile: profile) }
            else { claudeModels[profile.id] = ClaudeProbeModel(isDemo: true, profile: profile) }
            return profile
        }
        let profile = AccountRegistry.add(service: service, label: name, suggestedNamePending: pending)
        reload()
        return profile
    }

    func presentation(for profile: AccountProfile) -> AccountPresentation {
        let readings = Dictionary(uniqueKeysWithValues: profiles.compactMap { p in
            (p.service == .codex ? codex(p)?.reading : claude(p)?.reading).map { (p.orderKey, $0) }
        })
        // Only cards on the overview count as look-alikes; a hidden signed-out
        // card must not ask a visible one for a distinct name.
        let shown = Set((connected(.codex) + connected(.claude)).map(\.orderKey))
        return profile.presentation(among: profiles, readings: readings, isShown: { shown.contains($0.orderKey) })
    }
    func canName(_ profile: AccountProfile?, label: String) -> Bool {
        guard var profile, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        profile.label = label
        profile.labelExplicitlyNamed = true
        return !presentation(for: profile).requiresName
    }
    func updateSuggestedNameIfReady(_ profile: AccountProfile) {
        guard let current = profiles.first(where: { $0.service == profile.service && $0.id == profile.id }),
              current.suggestedNamePending == true else { return }
        guard let plan = connectedPlan(for: current) else { return }
        if fixtureMode {
            guard let index = profiles.firstIndex(where: { $0.orderKey == current.orderKey }) else { return }
            profiles[index].label = AccountNameSuggestion.make(service: current.service.name, plan: plan,
                existingLabels: profiles.filter { $0.service == current.service && $0.id != current.id }.map(\.label))
            profiles[index].suggestedNamePending = false
            profiles[index].labelExplicitlyNamed = false
        } else {
            AccountRegistry.applySuggestedPlan(service: current.service, id: current.id, plan: plan)
            reload()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func rename(_ profile: AccountProfile, to label: String) {
        if fixtureMode {
            if let index = profiles.firstIndex(where: { $0.service == profile.service && $0.id == profile.id }) {
                profiles[index].label = label
                profiles[index].suggestedNamePending = false
                profiles[index].labelExplicitlyNamed = true
            }
            return
        }
        AccountRegistry.rename(service: profile.service, id: profile.id, label: label)
        reload()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func setDefault(_ profile: AccountProfile) {
        guard !fixtureMode else { return }
        AccountRegistry.setDefault(service: profile.service, id: profile.id)
        reload()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func remove(_ profile: AccountProfile) async throws {
        if fixtureMode {
            profiles.removeAll { $0.service == profile.service && $0.id == profile.id }
            return
        }
        switch profile.service {
        case .codex: try await codex(profile)?.resetForNewUser()
        case .claude: try await claude(profile)?.resetForNewUser()
        }
        AccountRegistry.remove(service: profile.service, id: profile.id)
        reload()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func discardIfUnconnected(_ profile: AccountProfile) {
        guard !fixtureMode else { return }
        guard profile.id != "live" else { return }
        let connected = profile.service == .codex ? codex(profile)?.connected == true : claude(profile)?.connected == true
        guard !connected else { return }
        AccountRegistry.remove(service: profile.service, id: profile.id)
        reload()
    }

    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for profile in connected(.codex) {
                if let model = codex(profile) { group.addTask { await model.refreshAndWait() } }
            }
            for profile in connected(.claude) {
                if let model = claude(profile) { group.addTask { await model.refreshAndWait() } }
            }
        }
        for profile in profiles where profile.suggestedNamePending == true {
            updateSuggestedNameIfReady(profile)
        }
    }

    func refreshOnOpen() {
        for profile in connected(.codex) { codex(profile)?.refreshOnOpen() }
        for profile in connected(.claude) { claude(profile)?.refreshOnOpen() }
    }
}
