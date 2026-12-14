import XCTest
@testable import AIQuota_iOS

final class AccountCardOrderTests: XCTestCase {
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    func testVersionOneStateMigratesFromServiceGroupedOrderWithoutLosingProfiles() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let versionOneState: [String: Any] = [
            "version": 1,
            "profiles": [
                ["id": "live", "service": "codex", "label": "Codex Personal", "isLegacy": true],
                ["id": "codex-work", "service": "codex", "label": "Codex Work", "isLegacy": false],
                ["id": "live", "service": "claude", "label": "Claude Personal", "isLegacy": true],
                ["id": "claude-work", "service": "claude", "label": "Claude Work", "isLegacy": false]
            ],
            "defaults": ["codex": "live", "claude": "live"],
            "serviceOrder": ["claude", "codex"]
        ]
        let data = try JSONSerialization.data(withJSONObject: versionOneState)
        try data.write(to: root.appendingPathComponent("account-registry-v1.json"))

        let registry = AccountRegistry.Store(root: root, legacyServices: [])

        XCTAssertEqual(registry.accountOrder(), [
            "claude\u{0}live",
            "claude\u{0}claude-work",
            "codex\u{0}live",
            "codex\u{0}codex-work"
        ])
        XCTAssertEqual(Set(registry.all().map(\.orderKey)), Set(registry.accountOrder()))
        XCTAssertEqual(registry.all().count, 4)
    }

    func testInterleavedAccountOrderDistinguishesBothLegacyLiveProfilesAndPersists() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = AccountRegistry.Store(root: root, legacyServices: [.codex, .claude])
        let codexWork = registry.add(service: .codex)
        let claudeWork = registry.add(service: .claude)
        let order = [
            AccountProfile(id: "live", service: .claude, label: "", isLegacy: true).orderKey,
            codexWork.orderKey,
            AccountProfile(id: "live", service: .codex, label: "", isLegacy: true).orderKey,
            claudeWork.orderKey
        ]

        registry.setAccountOrder(order)

        let reopened = AccountRegistry.Store(root: root, legacyServices: [])
        XCTAssertEqual(reopened.accountOrder(), order)
        XCTAssertEqual(Set(reopened.all().map(\.orderKey)), Set(order))
    }

    func testAddAndRemoveKeepOrderCompleteAndDurable() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = AccountRegistry.Store(root: root, legacyServices: [])
        let codex = registry.add(service: .codex)
        let claude = registry.add(service: .claude)
        let work = registry.add(service: .codex)
        registry.setAccountOrder([claude.orderKey, codex.orderKey, work.orderKey])

        registry.remove(service: .codex, id: codex.id)
        let replacement = registry.add(service: .claude)

        let expected = [claude.orderKey, work.orderKey, replacement.orderKey]
        XCTAssertEqual(registry.accountOrder(), expected)

        let reopened = AccountRegistry.Store(root: root, legacyServices: [])
        XCTAssertEqual(reopened.accountOrder(), expected)
        XCTAssertEqual(Set(reopened.all().map(\.orderKey)), Set(expected))
    }

    /// iOS kills an app suspended while holding a lock in the App Group container
    /// (0xdead10cc). Views read the registry constantly, so reads must not lock.
    func testReadsNeitherTakeTheLockNorRewriteTheFile() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = AccountRegistry.Store(root: root, legacyServices: [])
        let codex = registry.add(service: .codex)
        let claude = registry.add(service: .claude)
        let dataURL = root.appendingPathComponent("account-registry-v1.json")
        let saved = try Data(contentsOf: dataURL)
        let modified = try FileManager.default.attributesOfItem(atPath: dataURL.path)[.modificationDate] as? Date

        // Another holder keeps the lock; a read that waited for it would never finish.
        let fd = open(root.appendingPathComponent("account-registry-v1.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX), 0)
        defer { flock(fd, LOCK_UN); close(fd) }

        let finished = expectation(description: "reads finish while the lock is held")
        DispatchQueue.global().async {
            XCTAssertEqual(Set(registry.all().map(\.orderKey)), [codex.orderKey, claude.orderKey])
            XCTAssertEqual(registry.accountOrder(), [codex.orderKey, claude.orderKey])
            XCTAssertEqual(registry.defaultProfile(for: .claude)?.id, claude.id)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: dataURL), saved)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: dataURL.path)[.modificationDate] as? Date, modified)
    }

    func testInvalidOrderIsRepairedWithoutDroppingAccounts() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = AccountRegistry.Store(root: root, legacyServices: [.codex, .claude])
        let profiles = registry.all()
        let claude = try XCTUnwrap(profiles.first { $0.service == .claude })
        let codex = try XCTUnwrap(profiles.first { $0.service == .codex })

        registry.setAccountOrder([claude.orderKey, "missing\u{0}account", claude.orderKey])

        XCTAssertEqual(registry.accountOrder(), [claude.orderKey, codex.orderKey])
        XCTAssertEqual(registry.all().count, 2)
    }

    func testSuggestedPlanNameIsAppliedOnceWithoutReplacingCustomNames() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = AccountRegistry.Store(root: root, legacyServices: [])
        let first = registry.add(service: .claude)
        XCTAssertEqual(first.label, "Claude")
        registry.applySuggestedPlan(service: .claude, id: first.id, plan: "Enterprise")
        XCTAssertEqual(registry.all().first?.label, "Claude Enterprise")

        let second = registry.add(service: .claude)
        registry.applySuggestedPlan(service: .claude, id: second.id, plan: "Enterprise")
        XCTAssertEqual(registry.all().last?.label, "Claude Enterprise")
        XCTAssertEqual(registry.all().last?.labelExplicitlyNamed, false)

        registry.rename(service: .claude, id: second.id, label: "Work")
        registry.applySuggestedPlan(service: .claude, id: second.id, plan: "Pro")
        XCTAssertEqual(registry.all().last?.label, "Work")
        XCTAssertEqual(registry.all().last?.labelExplicitlyNamed, true)

        let reopened = AccountRegistry.Store(root: root, legacyServices: [])
        XCTAssertEqual(reopened.all().map(\.label), ["Claude Enterprise", "Work"])
    }
}


extension AccountCardOrderTests {
    func testRepeatedMovesPersistAndOrderedReadsAppendNewAccounts() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = AccountRegistry.Store(root: root, legacyServices: [])
        let codex = registry.add(service: .codex, label: "Work")
        let claude = registry.add(service: .claude, label: "Work")
        let other = registry.add(service: .codex, label: "Work")
        var order = [other.orderKey, claude.orderKey, codex.orderKey]
        for _ in 0..<6 {
            XCTAssertTrue(registry.setAccountOrder(order))
            XCTAssertFalse(registry.setAccountOrder(order), "Repeated no-op moves must not trigger refresh work")
            let reopened = AccountRegistry.Store(root: root, legacyServices: [])
            XCTAssertEqual(reopened.orderedProfiles().map(\.orderKey), order)
            order = Array(order.reversed())
        }
        let added = registry.add(service: .claude, label: "Work")
        XCTAssertEqual(registry.orderedProfiles().last?.id, added.id)
        let before = registry.accountOrder()
        registry.rename(service: .codex, id: codex.id, label: "Renamed")
        registry.setProviderIdentity(service: .codex, id: codex.id, identity: "new@example.com")
        XCTAssertEqual(registry.accountOrder(), before)
        registry.remove(service: .codex, id: other.id)
        XCTAssertEqual(registry.orderedProfiles().map(\.orderKey), before.filter { $0 != other.orderKey })
        XCTAssertEqual(registry.defaultProfile(for: .codex)?.id, codex.id)
    }
}


extension AccountCardOrderTests {
    func testOldGenericLabelsUpgradeWithoutChangingCustomNamesDefaultsOrOrder() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old: [String: Any] = [
            "version": 2,
            "profiles": [
                ["id": "live", "service": "codex", "label": "Account 1", "isLegacy": true],
                ["id": "work", "service": "codex", "label": "Codex Pro", "isLegacy": false],
                ["id": "live", "service": "claude", "label": "Account 1", "isLegacy": true, "suggestedNamePending": false],
                ["id": "custom", "service": "claude", "label": "Family", "isLegacy": true]
            ],
            "defaults": ["codex": "work", "claude": "live"],
            "serviceOrder": ["claude", "codex"],
            "accountOrder": ["claude\u{0}custom", "codex\u{0}work", "claude\u{0}live", "codex\u{0}live"]
        ]
        try JSONSerialization.data(withJSONObject: old).write(to: root.appendingPathComponent("account-registry-v1.json"))
        let registry = AccountRegistry.Store(root: root, legacyServices: [])
        let initial = registry.all()
        XCTAssertEqual(initial.map(\.label), ["Codex", "Codex Pro", "Account 1", "Family"])
        XCTAssertEqual(initial.first?.suggestedNamePending, true)
        registry.applySuggestedPlan(service: .codex, id: "live", plan: "Unknown")
        XCTAssertEqual(registry.all().first?.label, "Codex")
        registry.applySuggestedPlan(service: .codex, id: "live", plan: "Pro")
        registry.applySuggestedPlan(service: .claude, id: "live", plan: "Max")
        registry.applySuggestedPlan(service: .claude, id: "custom", plan: "Max")
        let reopened = AccountRegistry.Store(root: root, legacyServices: [])
        XCTAssertEqual(reopened.all().map(\.label), ["Codex Pro", "Codex Pro", "Account 1", "Family"])
        XCTAssertEqual(reopened.defaultProfile(for: .codex)?.id, "work")
        XCTAssertEqual(reopened.defaultProfile(for: .claude)?.id, "live")
        XCTAssertEqual(reopened.accountOrder(), old["accountOrder"] as? [String])
    }
}

@MainActor
final class MobileAccountNamingTests: XCTestCase {
    func testNewAccountDoesNotBorrowExistingPlanAndNamesAfterConnection() throws {
        let accounts = MobileAccountCollection(fixtureProfiles: [
            AccountProfile(id: "existing", service: .codex, label: "Work", isLegacy: false)
        ])
        // The existing model has a known Demo plan; it must not name the new connection.
        XCTAssertEqual(accounts.suggestedName(for: .codex), "Codex")
        let added = accounts.add(.codex)
        XCTAssertEqual(added.label, "Codex")
        let connected = try XCTUnwrap(accounts.finishAdding(added))
        XCTAssertEqual(connected.label, "Codex Demo")
        accounts.rename(connected, to: "Personal")
        accounts.updateSuggestedNameIfReady(connected)
        XCTAssertEqual(accounts.all(.codex).last?.label, "Personal")
        XCTAssertEqual(accounts.all(.codex).first?.label, "Work")
    }

    func testExplicitNameMatchingPlaceholderIsPreserved() throws {
        let accounts = MobileAccountCollection(fixtureProfiles: [])
        let added = accounts.add(.claude, named: "Claude")
        XCTAssertEqual(added.suggestedNamePending, false)
        XCTAssertEqual(accounts.finishAdding(added)?.label, "Claude")
    }

    func testHiddenCardsNeverAskAVisibleCardForADistinctName() {
        // A signed-out card carried over from another phone keeps its old name.
        let ghost = AccountProfile(id: "old", service: .codex, label: "Codex Business", isLegacy: false, labelExplicitlyNamed: false)
        let card = AccountProfile(id: "new", service: .codex, label: "Codex Business", isLegacy: false, labelExplicitlyNamed: true)
        XCTAssertTrue(card.presentation(among: [ghost, card]).requiresName)
        XCTAssertFalse(card.presentation(among: [ghost, card], isShown: { $0.id != "old" }).requiresName)
        // Two cards the person can see still count as look-alikes.
        XCTAssertTrue(card.presentation(among: [ghost, card], isShown: { _ in true }).requiresName)
    }

    func testMissingConnectionDoesNotProceedToNaming() {
        let accounts = MobileAccountCollection(fixtureProfiles: [])
        let missing = AccountProfile(id: "cancelled", service: .codex, label: "Codex", isLegacy: false)
        XCTAssertNil(accounts.finishAdding(missing))
        XCTAssertTrue(accounts.profiles.isEmpty)
    }
}

final class AccountIdentityConflictTests: XCTestCase {
    private func profile(_ id: String, _ identity: String?, service: QuotaService = .codex) -> AccountProfile {
        AccountProfile(id: id, service: service, label: id, providerIdentity: identity, isLegacy: false)
    }
    private func conflict(_ card: AccountProfile, _ identity: String, _ profiles: [AccountProfile],
                          signedIn: Set<String>? = nil) -> AccountRegistry.IdentityConflict? {
        AccountRegistry.identityConflict(for: card, signingInAs: identity, among: profiles,
                                         isSignedIn: { signedIn?.contains($0.id) ?? true },
                                         title: { $0.label })
    }

    func testSigningBackInAsTheSameAccountIsAllowed() {
        let business = profile("business", "acct-business")
        XCTAssertNil(conflict(business, "acct-business", [profile("pro", "acct-pro"), business]))
    }

    func testReconnectingWithAnotherCardsAccountIsRefused() {
        let pro = profile("pro", "acct-pro")
        let business = profile("business", "acct-business")
        XCTAssertEqual(conflict(business, "acct-pro", [pro, business]), .alreadyConnected("pro"))
    }

    func testReconnectingWithAnUnknownDifferentAccountIsRefused() {
        let business = profile("business", "acct-business")
        XCTAssertEqual(conflict(business, "acct-other", [profile("pro", "acct-pro"), business]), .differentAccount)
    }

    func testANewCardAcceptsAnyAccountNotAlreadyConnected() {
        let fresh = profile("fresh", nil)
        XCTAssertNil(conflict(fresh, "acct-new", [profile("pro", "acct-pro"), fresh]))
        XCTAssertEqual(conflict(fresh, "acct-pro", [profile("pro", "acct-pro"), fresh]), .alreadyConnected("pro"))
    }

    func testACardMixedUpWithAnotherCanBeRepairedWithTheRightAccount() {
        // An earlier reconnect saved the Pro account onto the Business card.
        let pro = profile("pro", "acct-pro")
        let business = profile("business", "acct-pro")
        XCTAssertNil(conflict(business, "acct-business", [pro, business]))
        XCTAssertNil(conflict(pro, "acct-pro", [pro, business]))
    }

    func testCardsWithoutASavedSignInDoNotBlockANewCard() {
        // A new phone set up from the old one: the registry came across with every
        // card's account ID, but none of the this-device-only sign-ins did.
        let personal = profile("live", nil)
        let business = profile("business", "acct-enterprise")
        let enterprise = profile("enterprise", "acct-enterprise")
        let added = profile("added", nil)
        let cards = [personal, business, enterprise, added]
        XCTAssertNil(conflict(added, "acct-enterprise", cards, signedIn: ["live", "added"]))
        // Once one of them is signed in again, it counts.
        XCTAssertEqual(conflict(added, "acct-enterprise", cards, signedIn: ["live", "business", "added"]),
                       .alreadyConnected("business"))
    }

    func testASignedOutCardCanSwitchAccounts() {
        let business = profile("business", "acct-business")
        let pro = profile("pro", "acct-pro")
        XCTAssertNil(conflict(business, "acct-other", [pro, business], signedIn: ["pro"]))
        // It still can't take an account another signed-in card holds.
        XCTAssertEqual(conflict(business, "acct-pro", [pro, business], signedIn: ["pro"]), .alreadyConnected("pro"))
    }

    func testOtherServicesAreIgnored() {
        let codex = profile("work", "shared-id")
        let claude = profile("work", "shared-id", service: .claude)
        XCTAssertNil(conflict(codex, "shared-id", [codex, claude]))
        XCTAssertEqual(conflict(profile("new", nil), "shared-id", [claude, profile("new", nil)]), nil)
    }
}
