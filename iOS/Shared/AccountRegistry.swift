import Foundation
import Darwin
import MobileAccessCore
import Security

struct AccountProfile: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let service: QuotaService
    var label: String
    var providerIdentity: String?
    let isLegacy: Bool
    var suggestedNamePending: Bool?
    var labelExplicitlyNamed: Bool?

    init(id: String, service: QuotaService, label: String, providerIdentity: String? = nil,
         isLegacy: Bool, suggestedNamePending: Bool? = nil, labelExplicitlyNamed: Bool? = nil) {
        self.id = id
        self.service = service
        self.label = label
        self.providerIdentity = providerIdentity
        self.isLegacy = isLegacy
        self.suggestedNamePending = suggestedNamePending
        self.labelExplicitlyNamed = labelExplicitlyNamed
    }

    /// Stable identity used when ordering profiles across services. Profile IDs
    /// are only unique within a service because both legacy profiles can be
    /// named `live`.
    var orderKey: String { "\(service.rawValue)\u{0}\(id)" }

    func identity(plan: String?) -> AccountIdentity {
        .init(key: orderKey, service: service.name, label: label, plan: plan,
              origin: labelExplicitlyNamed == true ? .user : labelExplicitlyNamed == false || suggestedNamePending == true ? .generated : .unknown)
    }
    /// `isShown` says which other cards the person can actually see. A card that
    /// isn't shown (signed out, or carried to a new phone by a device transfer
    /// without its sign-in) must not make a visible card look like a duplicate
    /// that needs a distinct name.
    func presentation(reading: QuotaReading? = nil, among profiles: [AccountProfile], readings: [String: QuotaReading] = [:],
                      isShown: (AccountProfile) -> Bool = { _ in true }) -> AccountPresentation {
        func plan(_ profile: AccountProfile, _ reading: QuotaReading?) -> String? {
            if let expected = profile.providerIdentity, let actual = reading?.providerIdentity, expected != actual { return nil }
            return reading?.metadata?.displayPlan
        }
        let identity = identity(plan: plan(self, reading ?? readings[orderKey]))
        let peers = profiles.filter { $0.orderKey != orderKey && isShown($0) }
        return AccountPresentation.resolve(identity, among: peers.map { $0.identity(plan: plan($0, readings[$0.orderKey])) })
    }
    var alertDisplayName: String { AccountRegistry.presentation(for: self).title }

    static func ordered(_ profiles: [Self], by keys: [String]) -> [Self] {
        let byKey = Dictionary(profiles.map { ($0.orderKey, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return keys.compactMap { key in
            guard seen.insert(key).inserted else { return nil }
            return byKey[key]
        } + profiles.filter { seen.insert($0.orderKey).inserted }
    }
}

/// App-group account metadata shared by the app and widgets.
///
/// Every read and read-modify-write operation holds the same cross-process file
/// lock. The first access also records legacy migration, including the empty
/// result on a genuinely new install, so later reads cannot invent accounts.
enum AccountRegistry {
    private struct State: Codable, Equatable {
        var version = 2
        var profiles: [AccountProfile]
        var defaults: [String: String]
        var serviceOrder: [QuotaService]
        /// Optional so version 1 files decode and can derive the original
        /// service-grouped presentation order during normalization.
        var accountOrder: [String]?

        static func migrated(legacyServices: Set<QuotaService>) -> Self {
            let profiles = QuotaService.allCases.compactMap { service in
                legacyServices.contains(service)
                    ? AccountProfile(id: "live", service: service, label: service.name, isLegacy: true, suggestedNamePending: true)
                    : nil
            }
            return Self(
                profiles: profiles,
                defaults: Dictionary(uniqueKeysWithValues: profiles.map { ($0.service.rawValue, $0.id) }),
                serviceOrder: QuotaService.allCases,
                accountOrder: profiles.map(\.orderKey)
            )
        }

        mutating func normalize() {
            version = 2
            var seen = Set<String>()
            profiles = profiles.filter { seen.insert($0.orderKey).inserted }

            // Old migrations had no naming flag. A deliberate rename writes false,
            // including when the user explicitly chooses the old generic label.
            for index in profiles.indices where profiles[index].isLegacy
                && profiles[index].suggestedNamePending == nil
                && profiles[index].labelExplicitlyNamed != true
                && profiles[index].label == "Account 1" {
                let profile = profiles[index]
                profiles[index].label = AccountNameSuggestion.make(
                    service: profile.service.name, plan: nil,
                    existingLabels: profiles.filter { $0.service == profile.service && $0.id != profile.id }.map(\.label))
                profiles[index].suggestedNamePending = true
            }

            for service in QuotaService.allCases {
                let values = profiles.filter { $0.service == service }
                if let id = defaults[service.rawValue], values.contains(where: { $0.id == id }) { continue }
                if let first = values.first { defaults[service.rawValue] = first.id }
                else { defaults.removeValue(forKey: service.rawValue) }
            }

            var ordered = Set<QuotaService>()
            serviceOrder = serviceOrder.filter { ordered.insert($0).inserted }
            serviceOrder.append(contentsOf: QuotaService.allCases.filter { !ordered.contains($0) })

            let profileKeys = profiles.map(\.orderKey)
            let validKeys = Set(profileKeys)
            let proposedOrder = accountOrder ?? serviceOrder.flatMap { service in
                profiles.lazy.filter { $0.service == service }.map(\.orderKey)
            }
            var seenKeys = Set<String>()
            accountOrder = proposedOrder.filter {
                validKeys.contains($0) && seenKeys.insert($0).inserted
            }
            accountOrder?.append(contentsOf: profileKeys.filter { seenKeys.insert($0).inserted })
        }
    }

    /// Injectable storage used by focused tests. Production callers use the
    /// static facade below, which points at the shared app-group container.
    struct Store: Sendable {
        let root: URL?
        let legacyServices: Set<QuotaService>
        let persistEmptyMigration: Bool

        init(root: URL?, legacyServices: Set<QuotaService>, persistEmptyMigration: Bool = true) {
            self.root = root
            self.legacyServices = legacyServices
            self.persistEmptyMigration = persistEmptyMigration
        }

        func all() -> [AccountProfile] { transaction { state in state.profiles } }
        func orderedProfiles() -> [AccountProfile] {
            transaction { state in AccountProfile.ordered(state.profiles, by: state.accountOrder ?? []) }
        }
        func profiles(for service: QuotaService) -> [AccountProfile] {
            transaction { state in state.profiles.filter { $0.service == service } }
        }
        func defaultProfile(for service: QuotaService) -> AccountProfile? {
            transaction { state in
                let values = state.profiles.filter { $0.service == service }
                guard let id = state.defaults[service.rawValue] else { return values.first }
                return values.first(where: { $0.id == id }) ?? values.first
            }
        }
        func add(service: QuotaService, label requestedLabel: String? = nil, suggestedNamePending: Bool = true) -> AccountProfile {
            transaction { state in
                let count = state.profiles.lazy.filter { $0.service == service }.count
                let suggested = AccountNameSuggestion.make(service: service.name, plan: nil,
                    existingLabels: state.profiles.filter { $0.service == service }.map(\.label))
                let label = requestedLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
                let profile = AccountProfile(
                    id: count == 0 ? "live" : UUID().uuidString,
                    service: service,
                    label: label.flatMap { $0.isEmpty ? nil : $0 } ?? suggested,
                    isLegacy: count == 0,
                    suggestedNamePending: suggestedNamePending,
                    labelExplicitlyNamed: !suggestedNamePending
                )
                state.profiles.append(profile)
                if state.defaults[service.rawValue] == nil { state.defaults[service.rawValue] = profile.id }
                return profile
            }
        }
        func rename(id: String, label: String) {
            transaction { state in
                let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { return }
                for index in state.profiles.indices where state.profiles[index].id == id {
                    state.profiles[index].label = label
                    state.profiles[index].suggestedNamePending = false
                    state.profiles[index].labelExplicitlyNamed = true
                }
            }
        }
        func rename(service: QuotaService, id: String, label: String) {
            transaction { state in
                let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty,
                      let index = state.profiles.firstIndex(where: { $0.service == service && $0.id == id }) else { return }
                state.profiles[index].label = label
                state.profiles[index].suggestedNamePending = false
                state.profiles[index].labelExplicitlyNamed = true
            }
        }
        func applySuggestedPlan(service: QuotaService, id: String, plan: String) {
            transaction { state in
                let plan = plan.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !plan.isEmpty, plan.caseInsensitiveCompare("Unknown") != .orderedSame else { return }
                guard let index = state.profiles.firstIndex(where: { $0.service == service && $0.id == id }),
                      state.profiles[index].suggestedNamePending == true else { return }
                let existing = state.profiles.filter { $0.service == service && $0.id != id }.map(\.label)
                state.profiles[index].labelExplicitlyNamed = false
                state.profiles[index].label = AccountNameSuggestion.make(
                    service: service.name, plan: plan, existingLabels: existing)
                state.profiles[index].suggestedNamePending = false
            }
        }
        func remove(id: String) {
            transaction { state in state.profiles.removeAll { $0.id == id } }
        }
        func remove(service: QuotaService, id: String) {
            transaction { state in state.profiles.removeAll { $0.service == service && $0.id == id } }
        }
        func setDefault(id: String) {
            transaction { state in
                for profile in state.profiles where profile.id == id {
                    state.defaults[profile.service.rawValue] = id
                }
            }
        }
        func setDefault(service: QuotaService, id: String) {
            transaction { state in
                guard state.profiles.contains(where: { $0.service == service && $0.id == id }) else { return }
                state.defaults[service.rawValue] = id
            }
        }
        func setProviderIdentity(service: QuotaService, id: String, identity: String) {
            transaction { state in
                guard let index = state.profiles.firstIndex(where: { $0.service == service && $0.id == id }) else { return }
                let value = identity.trimmingCharacters(in: .whitespacesAndNewlines)
                state.profiles[index].providerIdentity = value.isEmpty ? nil : value
            }
        }
        func serviceOrder() -> [QuotaService] { transaction { state in state.serviceOrder } }
        func setServiceOrder(_ order: [QuotaService]) {
            transaction { state in state.serviceOrder = order }
        }
        func accountOrder() -> [String] { transaction { state in state.accountOrder ?? [] } }
        @discardableResult func setAccountOrder(_ keys: [String]) -> Bool {
            transaction { state in
                let before = state.accountOrder
                state.accountOrder = keys
                state.normalize()
                return before != state.accountOrder
            }
        }

        private var dataURL: URL? { root?.appendingPathComponent("account-registry-v1.json") }
        private var lockURL: URL? { root?.appendingPathComponent("account-registry-v1.lock") }

        private func transaction<T>(_ body: (inout State) -> T) -> T {
            guard let root, let dataURL, let lockURL else {
                return transient(body)
            }
            // Most calls only read, often from the main thread while a view draws.
            // iOS kills an app that it suspends while holding a lock in the App Group
            // container (RunningBoard 0xdead10cc), so reads skip the lock entirely.
            // Writes replace the file atomically, so an unlocked read sees a whole
            // file. Only a call that would change the saved state takes the lock,
            // and then it runs again against the file as read under the lock. That
            // includes a file from an older version that normalizing would upgrade.
            if let data = try? Data(contentsOf: dataURL),
               var state = try? JSONDecoder().decode(State.self, from: data) {
                let stored = state
                state.normalize()
                let result = body(&state)
                state.normalize()
                if state == stored { return result }
            }
            do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
            catch { return transient(body) }
            let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { return transient(body) }
            defer { close(fd) }
            while flock(fd, LOCK_EX) != 0 {
                guard errno == EINTR else { return transient(body) }
            }
            defer { flock(fd, LOCK_UN) }
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: lockURL.path
            )

            let existed = FileManager.default.fileExists(atPath: dataURL.path)
            var state: State
            if existed, let data = try? Data(contentsOf: dataURL), let decoded = try? JSONDecoder().decode(State.self, from: data) {
                state = decoded
            } else {
                if existed {
                    let backup = root.appendingPathComponent("account-registry-v1.corrupt-\(UUID().uuidString).json")
                    try? FileManager.default.copyItem(at: dataURL, to: backup)
                }
                state = .migrated(legacyServices: legacyServices)
            }
            state.normalize()
            // Dictionary encoding order is not a state change. In particular,
            // an empty widget read must leave legacy migration for the app.
            let before = state
            let result = body(&state)
            state.normalize()
            if let after = try? JSONEncoder().encode(state),
               existed || persistEmptyMigration || !state.profiles.isEmpty || before != state {
                try? after.write(to: dataURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            return result
        }

        private func transient<T>(_ body: (inout State) -> T) -> T {
            var state = State.migrated(legacyServices: legacyServices)
            let result = body(&state)
            state.normalize()
            return result
        }
    }

    private static var store: Store {
        Store(
            root: WidgetStore.directory,
            legacyServices: legacyServices(),
            // An extension cannot see the app's old private Keychain. It may
            // read an existing registry, but must not finalize an empty
            // migration before the app has a chance to inspect legacy stores.
            persistEmptyMigration: Bundle.main.bundleURL.pathExtension != "appex"
        )
    }

    static func presentation(for profile: AccountProfile, reading: QuotaReading? = nil) -> AccountPresentation {
        let profiles = all()
        let currentProfile = profiles.first(where: { $0.orderKey == profile.orderKey }) ?? profile
        let readings = Dictionary(uniqueKeysWithValues: profiles.compactMap { p in
            SharedQuotaStore(p).reading().map { (p.orderKey, $0) }
        })
        return currentProfile.presentation(reading: reading, among: profiles, readings: readings)
    }
    static func all() -> [AccountProfile] { store.all() }
    static func orderedProfiles() -> [AccountProfile] { store.orderedProfiles() }
    static func profiles(for service: QuotaService) -> [AccountProfile] { store.profiles(for: service) }
    static func defaultProfile(for service: QuotaService) -> AccountProfile? { store.defaultProfile(for: service) }
    static func add(service: QuotaService, label: String? = nil, suggestedNamePending: Bool = true) -> AccountProfile {
        store.add(service: service, label: label, suggestedNamePending: suggestedNamePending)
    }
    static func applySuggestedPlan(service: QuotaService, id: String, plan: String) {
        store.applySuggestedPlan(service: service, id: id, plan: plan)
    }
    static func rename(id: String, label: String) { store.rename(id: id, label: label) }
    static func rename(service: QuotaService, id: String, label: String) { store.rename(service: service, id: id, label: label) }
    static func remove(id: String) { store.remove(id: id) }
    static func remove(service: QuotaService, id: String) { store.remove(service: service, id: id) }
    static func setDefault(id: String) { store.setDefault(id: id) }
    static func setDefault(service: QuotaService, id: String) { store.setDefault(service: service, id: id) }
    static func setProviderIdentity(service: QuotaService, id: String, identity: String) {
        store.setProviderIdentity(service: service, id: id, identity: identity)
    }
    /// Why a sign-in must not be saved to a card, so reconnecting one card can
    /// never quietly take over another account.
    enum IdentityConflict: Equatable {
        /// The card already belongs to a different provider account.
        case differentAccount
        /// Another card already shows this provider account; carries its title.
        case alreadyConnected(String)
    }

    /// Checks a fresh sign-in against the card it is meant for. Signing back in
    /// as the card's own account is always allowed. Otherwise it is refused if
    /// another signed-in card already holds that account, or if the card is
    /// signed in to a known, different account. A card whose stored account is
    /// shared with another card (an earlier mix-up) accepts any account no other
    /// card holds, so it can be repaired by signing in with the right one.
    ///
    /// Only cards that still hold a saved sign-in count. A card without one
    /// (disconnected, or carried to a new phone by a device transfer or backup,
    /// which moves the app-group registry but never this-device-only Keychain
    /// items) keeps its old account ID, but that account isn't connected
    /// anywhere, so it must not block the sign-in.
    static func identityConflict(for profile: AccountProfile, signingInAs identity: String,
                                 among profiles: [AccountProfile],
                                 isSignedIn: (AccountProfile) -> Bool = { _ in true },
                                 title: (AccountProfile) -> String) -> IdentityConflict? {
        let new = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { return nil }
        let sameService = profiles.filter { $0.service == profile.service }
        let current = sameService.first(where: { $0.orderKey == profile.orderKey }) ?? profile
        let others = sameService.filter { $0.orderKey != profile.orderKey && isSignedIn($0) }
        let stored = current.providerIdentity?.trimmingCharacters(in: .whitespacesAndNewlines)
        if stored == new { return nil }
        if let other = others.first(where: { $0.providerIdentity == new }) {
            return .alreadyConnected(title(other))
        }
        if let stored, !stored.isEmpty, isSignedIn(current),
           !others.contains(where: { $0.providerIdentity == stored }) {
            return .differentAccount
        }
        return nil
    }

    static func identityConflict(for profile: AccountProfile, signingInAs identity: String) -> IdentityConflict? {
        identityConflict(for: profile, signingInAs: identity, among: all(),
                         isSignedIn: hasSavedSignIn,
                         title: { presentation(for: $0).title })
    }

    /// Whether this card still has a sign-in saved on this device. The first
    /// card of each service may also hold one in the pre-registry store.
    static func hasSavedSignIn(_ profile: AccountProfile) -> Bool {
        let shared = SharedQuotaStore(profile)
        switch profile.service {
        case .codex:
            return sharedCredentials(CodexTokens.self, store: shared)
                || (profile.isLegacy && legacyPrivateCredentials(CodexTokens.self, service: .codex))
        case .claude:
            return sharedCredentials(ClaudeTokens.self, store: shared)
                || (profile.isLegacy && legacyPrivateCredentials(ClaudeTokens.self, service: .claude))
        }
    }

    /// User-facing explanation for a refused sign-in. Nothing is saved.
    static func message(for conflict: IdentityConflict, profile: AccountProfile) -> String {
        let provider = profile.service == .codex ? "ChatGPT" : "Claude"
        switch conflict {
        case .differentAccount:
            let card = presentation(for: profile).title
            return String(localized: "That’s a different \(provider) account from the one on \(card), so nothing was changed. Sign in with that card’s account, or disconnect the card to switch accounts.")
        case .alreadyConnected(let other):
            return String(localized: "That \(provider) account is already connected as \(other), so nothing was changed. Sign in with the account for this card.")
        }
    }

    static func serviceOrder() -> [QuotaService] { store.serviceOrder() }
    static func setServiceOrder(_ order: [QuotaService]) { store.setServiceOrder(order) }
    static func accountOrder() -> [String] { store.accountOrder() }
    @discardableResult static func setAccountOrder(_ keys: [String]) -> Bool { store.setAccountOrder(keys) }

    private static func legacyServices() -> Set<QuotaService> {
        Set(QuotaService.allCases.filter { service in
            let shared = SharedQuotaStore(service)
            if shared.reading() != nil { return true }
            switch service {
            case .codex:
                return sharedCredentials(CodexTokens.self, store: shared)
                    || legacyPrivateCredentials(CodexTokens.self, service: service)
            case .claude:
                return sharedCredentials(ClaudeTokens.self, store: shared)
                    || legacyPrivateCredentials(ClaudeTokens.self, service: service)
            }
        })
    }

    private static func sharedCredentials<T: QuotaCredentials>(_ type: T.Type, store: SharedQuotaStore) -> Bool {
        do { return try store.load(type) != nil }
        catch { return false }
    }

    private static func legacyPrivateCredentials<T: Decodable>(_ type: T.Type, service: QuotaService) -> Bool {
        let serviceName = service == .codex
            ? "com.niederme.AIQuota.MobileAccessProbe"
            : "com.niederme.AIQuota.MobileAccessProbe.Claude"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: service.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return false }
        return (try? JSONDecoder().decode(type, from: data)) != nil
    }
}
