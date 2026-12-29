import XCTest
import SwiftUI
import WidgetKit
import MobileAccessCore

final class WidgetAccountConfigurationTests: XCTestCase {
    private let codexPersonal = AccountProfile(
        id: "codex-personal",
        service: .codex,
        label: "Personal",
        providerIdentity: "personal@example.com",
        isLegacy: false
    )
    private let codexWork = AccountProfile(
        id: "codex-work",
        service: .codex,
        label: "Work",
        providerIdentity: "member@example.com",
        isLegacy: false
    )
    private let claudeWork = AccountProfile(
        id: "claude-work",
        service: .claude,
        label: "Work",
        providerIdentity: "member@example.com",
        isLegacy: false
    )

    func testFourConnectionPickerUsesPlansAndOpensOverview() throws {
        let profiles = [
            AccountProfile(id: "opaque-codex-pro", service: .codex, label: "Account 2", isLegacy: false),
            AccountProfile(id: "opaque-codex-business", service: .codex, label: "Codex Business", isLegacy: false),
            AccountProfile(id: "opaque-claude-max", service: .claude, label: "Account 1", isLegacy: false),
            AccountProfile(id: "opaque-claude-enterprise", service: .claude, label: "Claude Enterprise", isLegacy: false)
        ]
        let plans = ["Pro", "Business", "Max", "Enterprise"]
        let readings = Dictionary(uniqueKeysWithValues: zip(profiles, plans).map { p, plan in
            (p.orderKey, QuotaReading(fetchedAt: .now, shortTerm: nil, weekly: .init(usedPercent: 30, durationSeconds: 604800, resetsAt: nil),
                metadata: .init(plan: plan, balanceUSD: nil, usageSpent: nil, usageCurrency: nil)))
        })
        let options = WidgetAccount.make(profiles, readings: readings)
        XCTAssertEqual(options.map(\.pickerTitle), ["Codex Pro", "Codex Business", "Claude Max", "Claude Enterprise"])
        XCTAssertTrue(options.allSatisfy { $0.identityHint == nil && !$0.needsFriendlyName })
        for p in profiles {
            let name = p.presentation(among: profiles, readings: readings)
            let content = WidgetAccountContent(id: "\(p.service.rawValue):\(p.id)",
                value: .init(service: p.service, reading: readings[p.orderKey], needsApp: false), label: name.title)
            XCTAssertEqual(content.name, name.title)
            let link = try XCTUnwrap(URLComponents(url: content.url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(link.scheme, "aiquota-probe")
            XCTAssertEqual(link.host, "overview")
            XCTAssertNil(link.queryItems)
            XCTAssertFalse(content.name.contains("opaque"))
        }
        XCTAssertEqual(WidgetAccount.make(Array(profiles.reversed()), readings: readings).map(\.id), options.reversed().map(\.id))
    }

    func testOptionsAreStrictlyFilteredToSelectedService() {
        let profiles = [codexPersonal, claudeWork, codexWork]

        let codex = WidgetAccount.options(for: .codex, profiles: profiles)
        let claude = WidgetAccount.options(for: .claude, profiles: profiles)

        XCTAssertEqual(codex.map(\.id), ["codex:codex-personal", "codex:codex-work"])
        XCTAssertTrue(codex.allSatisfy { $0.service == .codex })
        XCTAssertEqual(claude.map(\.id), ["claude:claude-work"])
        XCTAssertTrue(claude.allSatisfy { $0.service == .claude })
    }

    func testDuplicateNicknamesRequireExplicitNamesWithoutUsingProviderIDsAsEmails() {
        let uniqueIdentities = WidgetAccount.make([
            codexWork,
            AccountProfile(id: "codex-other", service: .codex, label: "Work", providerIdentity: "other@example.com", isLegacy: false)
        ])
        XCTAssertEqual(uniqueIdentities.map(\.label), ["Codex · Work", "Codex · Work"])
        XCTAssertTrue(uniqueIdentities.allSatisfy { $0.identityHint == nil && $0.needsFriendlyName })

        let sameIdentity = WidgetAccount.make([
            codexWork,
            AccountProfile(id: "codex-other", service: .codex, label: "Work", providerIdentity: "member@example.com", isLegacy: false)
        ])
        XCTAssertEqual(Set(sameIdentity.map(\.id)).count, 2)
        XCTAssertEqual(Set(sameIdentity.map(\.pickerDetail)), Set(["Name in AIQuota"]))
        XCTAssertTrue(sameIdentity.allSatisfy(\.needsFriendlyName))
    }

    func testHiddenSignedOutCardDoesNotPushAVisibleCardOutOfThePicker() {
        let ghost = AccountProfile(id: "old", service: .codex, label: "Codex Business", isLegacy: false)
        let card = AccountProfile(id: "new", service: .codex, label: "Codex Business", isLegacy: false, labelExplicitlyNamed: true)
        let all = WidgetAccount.make([ghost, card])
        XCTAssertTrue(all.allSatisfy(\.needsFriendlyName))
        let shown = widgetVisibleAccounts(all, profiles: [ghost, card], isSignedIn: { $0.id == "new" })
        XCTAssertEqual(shown.map(\.profileID), ["new"])
        XCTAssertFalse(shown[0].needsFriendlyName)
        // Two signed-in look-alikes still need distinct names.
        XCTAssertTrue(widgetVisibleAccounts(all, profiles: [ghost, card], isSignedIn: { _ in true }).allSatisfy(\.needsFriendlyName))
    }

    func testStableIdentitySurvivesRenameAndReorder() throws {
        let selectedID = try XCTUnwrap(WidgetAccount.make([codexPersonal, codexWork]).last).id
        var renamed = codexWork
        renamed.label = "Hearst"

        let refreshed = WidgetAccount.make([renamed, codexPersonal])

        XCTAssertEqual(selectedID, "codex:codex-work")
        XCTAssertEqual(refreshed.first?.id, selectedID)
        XCTAssertEqual(refreshed.first?.label, "Codex · Hearst")
    }

    func testOnlySoleAccountIsAutoSelected() {
        let one = WidgetAccount.make([codexPersonal])
        let multiple = WidgetAccount.make([codexPersonal, codexWork])

        XCTAssertEqual(WidgetAccount.soleDefault(in: one)?.id, "codex:codex-personal")
        XCTAssertNil(WidgetAccount.soleDefault(in: multiple))
    }

    func testAccountlessMigrationUsesPriorDefaultButInvalidExplicitSelectionDoesNotFallback() throws {
        let profiles = [codexPersonal, codexWork]
        let selected = try XCTUnwrap(WidgetAccount.make(profiles).last)

        let migrated = resolveWidgetProfile(nil, for: .codex, profiles: profiles, defaultProfile: codexPersonal)
        guard case let .selected(profile, _) = migrated else { return XCTFail("Expected migrated default") }
        XCTAssertEqual(profile.id, codexPersonal.id)

        let crossService = resolveWidgetProfile(selected, for: .claude, profiles: [claudeWork], defaultProfile: claudeWork)
        XCTAssertEqual(crossService, .unavailable)

        let removed = resolveWidgetProfile(selected, for: .codex, profiles: [codexPersonal], defaultProfile: codexPersonal)
        XCTAssertEqual(removed, .unavailable)
    }

    func testExplicitDisconnectedAccountWithoutCredentialsRequiresReconnectEvenWithCache() {
        XCTAssertTrue(widgetNeedsReconnect(
            explicitlyConfigured: true,
            reconnectFailure: false,
            hasCredentials: false,
            hasReading: false
        ))
        XCTAssertTrue(widgetNeedsReconnect(
            explicitlyConfigured: true,
            reconnectFailure: false,
            hasCredentials: false,
            hasReading: true
        ))
        XCTAssertFalse(widgetNeedsReconnect(
            explicitlyConfigured: false,
            reconnectFailure: true,
            hasCredentials: false,
            hasReading: false
        ))
        XCTAssertTrue(widgetNeedsReconnect(
            explicitlyConfigured: false,
            reconnectFailure: true,
            hasCredentials: true,
            hasReading: false
        ))
    }

    @MainActor
    func testMediumWidgetRendersDistinctAccountHeaders() throws {
        let entry = QuotaEntry(
            date: .now,
            values: [
                ProviderReading(service: .codex, reading: nil, needsApp: false),
                ProviderReading(service: .claude, reading: nil, needsApp: true)
            ],
            accountLabels: [.codex: "Personal", .claude: "Choose or reconnect"]
        )
        let content = HomeEntryView(entry: entry, both: true, previewFamily: .systemMedium)
            .frame(width: 329, height: 155)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size, CGSize(width: 329, height: 155))
        let screenshot = XCTAttachment(image: image)
        screenshot.name = "Medium widget with distinct account headers"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

extension WidgetAccountConfigurationTests {
    func testMixedAccountsKeepIdentityAndRankByWorstWindowWithStableTies() {
        let now = Date.now
        func account(_ id: String, short: Double, week: Double) -> WidgetAccountContent {
            .init(id: id, value: .init(service: .codex, reading: .init(fetchedAt: now,
                shortTerm: .init(usedPercent: short, durationSeconds: 18000, resetsAt: nil),
                weekly: .init(usedPercent: week, durationSeconds: 604800, resetsAt: nil)), needsApp: false), label: id)
        }
        let values = [account("personal", short: 62, week: 41), account("work", short: 10, week: 98), account("other", short: 98, week: 11),
                      WidgetAccountContent(id: "missing", value: .init(service: .claude, reading: nil, needsApp: true))]
        XCTAssertEqual(WidgetAccountOrdering.closestFirst(values).map(\.id), ["work", "other", "personal", "missing"])
        let entry = QuotaEntry(date: now, values: values.map(\.value), accountLabels: [:], accountContents: values)
        XCTAssertEqual(Set(entry.accounts.map(\.id)).count, 4)
        XCTAssertEqual(entry.accounts.map(\.name).prefix(2), ["Codex personal", "Codex work"])
        XCTAssertEqual(WidgetAccountContent(id: "named", value: values[0].value, label: "Codex Pro").name, "Codex Pro")
    }

    func testMonthlyBudgetParticipatesInClosestLimitAndReconnectHidesReset() throws {
        let now = Date.now
        let reading = try QuotaReading.decode(Data("""
        {"spend_control":{"individual_limit":{"used":660,"limit":1000,"unit":"USD"}}}
        """.utf8), now: now)
        let budget = WidgetAccountContent(id: "budget", value: .init(service: .codex, reading: reading, needsApp: false))
        XCTAssertEqual(budget.worstPercent, 66)
        XCTAssertEqual(WidgetCopy.key(reading.primaryDisplayWindow), MonthlyBudget.periodLabel(containing: now))
        let reconnect = WidgetAccountContent(id: "reconnect", value: .init(service: .codex, reading: reading, needsApp: true))
        XCTAssertEqual(reconnect.status(at: now), "Reconnect to update")
        XCTAssertFalse(reconnect.accessibility(at: now).contains(" resets "))
    }

    func testResetCopyUsesLocalCalendarAndNeverInfersPastResets() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(WidgetCopy.reset(now.addingTimeInterval(3600), at: now, calendar: calendar), "1:00 PM")
        XCTAssertEqual(WidgetCopy.reset(now.addingTimeInterval(3600), at: now, compact: true, calendar: calendar), "1P")
        XCTAssertEqual(WidgetCopy.reset(now.addingTimeInterval(86400), at: now, calendar: calendar), "Thu 12:00 PM")
        XCTAssertEqual(WidgetCopy.reset(now.addingTimeInterval(7 * 86400), at: now, calendar: calendar), "Nov 4")
        XCTAssertEqual(WidgetCopy.reset(now, at: now), "Awaiting confirmation")
        XCTAssertEqual(WidgetCopy.reset(nil, at: now), "Reset unavailable")
    }

    @MainActor
    func testRedesignedFamiliesAndStatesRenderForVisualReview() throws {
        let now = Date.now
        let rows: [[String: Any]] = (0..<7).map { offset in
            ["date": CodexUsageHistory.dateString(now.addingTimeInterval(-Double(offset) * 86400)),
             "product_surface_usage_values": ["CLI": 58.0, "IDE": 30.0, "Cloud": 12.0],
             "models": [["model": "Model A", "credits": 71.0], ["model": "Model B", "credits": 22.0], ["model": "Other", "credits": 7.0]]]
        }
        let usage = try CodexUsageHistory.decode(JSONSerialization.data(withJSONObject: ["data": rows]), now: now)
        let samples = (0..<4).map { index in
            WidgetAccountContent(id: "account-\(index)", value: .init(service: index == 1 ? .claude : .codex,
                reading: .init(fetchedAt: now,
                    shortTerm: .init(usedPercent: [62, 88, 98, 18][index], durationSeconds: 18000, resetsAt: now.addingTimeInterval(3600)),
                    weekly: .init(usedPercent: [41, 42, 56, 62][index], durationSeconds: 604800, resetsAt: now.addingTimeInterval(86400)),
                    metadata: .init(plan: "Pro", balanceUSD: nil, usageSpent: nil, usageCurrency: nil)), needsApp: false),
                label: ["Personal", "Work", "Enterprise", "Personal Workspace"][index],
                tokenHistory: DemoQuotaData.tokenHistory(now: now), usageHistory: usage)
        }
        func capture<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat) throws {
            let renderer = ImageRenderer(content: view.frame(width: width, height: height).environment(\.colorScheme, .dark))
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size, CGSize(width: width, height: height))
            let attachment = XCTAttachment(image: image); attachment.name = "redesign-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("redesign-\(name).png")
            try XCTUnwrap(image.pngData()).write(to: path)
            print("REDESIGN_REVIEW " + path.path)
        }
        for (name, layout, count, width, height) in [
            ("account-small", HomeQuotaView.Layout.small, 1, 158.0, 158.0),
            ("account-medium", .singleMedium, 1, 338.0, 158.0),
            ("account-large", .accountLarge, 1, 338.0, 354.0),
            ("accounts-small", .accountsSmall, 2, 158.0, 158.0),
            ("accounts-medium", .dualMedium, 4, 338.0, 158.0),
            ("accounts-large", .large, 4, 338.0, 354.0)] {
            let accounts = Array(samples.prefix(count))
            try capture(HomeQuotaView(values: accounts.map(\.value), date: now, layout: layout, accounts: accounts).background(HomeWidgetBackground()).clipShape(RoundedRectangle(cornerRadius: 24)), name: name, width: width, height: height)
        }
        try capture(AccountLockView(account: samples[0], date: now, circular: true).background(.black), name: "lock-circular", width: 72, height: 72)
        try capture(AccountLockView(account: samples[0], date: now).background(.black), name: "lock-account", width: 160, height: 72)
        try capture(AccountsLockView(accounts: Array(samples.prefix(2)), date: now).background(.black), name: "lock-accounts", width: 160, height: 72)
        let budgetReading = QuotaReading(fetchedAt: now, shortTerm: nil, weekly: nil,
            monthlyBudget: MonthlyBudget(used: 660, limit: 1000, unit: "USD", resetsAt: now.addingTimeInterval(9 * 86400)))
        let budgetAccount = WidgetAccountContent(id: "claude:enterprise", value: .init(service: .claude, reading: budgetReading, needsApp: false), label: "Enterprise")
        try capture(HomeQuotaView(values: [budgetAccount.value], date: now, layout: .small, accounts: [budgetAccount]).background(HomeWidgetBackground()).clipShape(RoundedRectangle(cornerRadius: 24)), name: "budget", width: 158, height: 158)
        try capture(AccountLockView(account: budgetAccount, date: now, circular: true).background(.black), name: "lock-budget", width: 72, height: 72)
        let missing = WidgetAccountContent(id: "codex:missing", value: .init(service: .codex, reading: .init(fetchedAt: now, shortTerm: samples[0].value.reading?.shortTerm, weekly: nil), needsApp: false), label: "Personal")
        try capture(HomeQuotaView(values: [missing.value], date: now, layout: .small, accounts: [missing]).background(HomeWidgetBackground()), name: "missing-window", width: 158, height: 158)
        try capture(HomeQuotaView(values: samples.map(\.value), date: now, layout: .dualMedium, accounts: samples).background(HomeWidgetBackground()).environment(\.dynamicTypeSize, .accessibility3), name: "accounts-accessibility", width: 338, height: 158)
        let stale = now.addingTimeInterval(7200)
        try capture(HomeQuotaView(values: [samples[0].value], date: stale, layout: .small, accounts: [samples[0]]).background(HomeWidgetBackground()), name: "stale", width: 158, height: 158)
        let reconnect = WidgetAccountContent(id: "reconnect", value: .init(service: .codex, reading: samples[0].value.reading, needsApp: true), label: "Personal")
        try capture(HomeQuotaView(values: [reconnect.value], date: now, layout: .small, accounts: [reconnect]).background(HomeWidgetBackground()), name: "reconnect", width: 158, height: 158)
    }
}

extension WidgetAccountConfigurationTests {
    func testWeeklySplitsRetainUnattributedCreditsAndMissingDayCoverage() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
        let history = try CodexUsageHistory.decode(Data(#"{"data":[{"date":"2026-10-28","product_surface_usage_values":{"CLI":80,"IDE":20},"models":[{"model":"Model A","credits":60}]}]}"#.utf8), now: now)
        let account = WidgetAccountContent(id: "codex:work", value: .init(service: .codex, reading: nil, needsApp: false), usageHistory: history)
        let splits = WidgetWeeklySplit.make(account, at: now)
        let models = try XCTUnwrap(splits.first { $0.title == "This week by model" })
        XCTAssertEqual(models.denominator, 100)
        XCTAssertEqual(models.parts.first { $0.label == "Unattributed" }?.value, 40)
        XCTAssertEqual(models.coverage, "1/4 days")
        XCTAssertEqual(account.url.absoluteString, "aiquota-probe://overview")
    }
}

extension WidgetAccountConfigurationTests {
    @MainActor func testDesignProportionsSurviveLargerWidgetFrames() throws {
        let now = Date.now
        let reading = QuotaReading(fetchedAt: now,
            shortTerm: .init(usedPercent: 26, durationSeconds: 18000, resetsAt: now.addingTimeInterval(3600)),
            weekly: .init(usedPercent: 42, durationSeconds: 604800, resetsAt: now.addingTimeInterval(86400)))
        let samples = (0..<4).map { index in
            WidgetAccountContent(id: "proportions-\(index)", value: .init(
                service: index % 2 == 0 ? .codex : .claude, reading: reading, needsApp: false), label: "Personal")
        }
        func render(_ layout: HomeQuotaView.Layout, count: Int, size: CGSize, name: String) throws -> CGRect {
            let shown = Array(samples.prefix(count))
            let view = HomeQuotaView(values: shown.map(\.value), date: now, layout: layout, accounts: shown)
                .frame(width: size.width, height: size.height).background(HomeWidgetBackground())
                .environment(\.colorScheme, .dark).environment(\.widgetRenderingMode, .fullColor)
            let renderer = ImageRenderer(content: view); renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            let cg = try XCTUnwrap(image.cgImage)
            var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: cg.width, height: cg.height, bitsPerComponent: 8,
                bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            var minX = cg.width, minY = cg.height, maxX = 0, maxY = 0
            for y in 0..<cg.height { for x in 0..<cg.width {
                let i = (y * cg.width + x) * 4
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                if r - g > 35 && b - g > 35 && max(r, b) > 100 && pixels[i + 3] > 240 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            } }
            XCTAssertLessThan(minX, maxX)
            return CGRect(x: Double(minX) / 2, y: Double(minY) / 2,
                          width: Double(maxX - minX + 1) / 2, height: Double(maxY - minY + 1) / 2)
        }
        let cases: [(String, HomeQuotaView.Layout, Int, CGSize, CGSize)] = [
            ("accounts-rows", .accountsRows, 2, .init(width: 338, height: 354), .init(width: 364, height: 382)),
            ("account-small", .small, 1, .init(width: 158, height: 158), .init(width: 170, height: 170)),
            ("accounts-small", .accountsSmall, 2, .init(width: 158, height: 158), .init(width: 170, height: 170)),
            ("account-medium", .singleMedium, 1, .init(width: 338, height: 158), .init(width: 364, height: 170)),
            ("accounts-medium", .dualMedium, 4, .init(width: 338, height: 158), .init(width: 364, height: 170)),
            ("account-large", .accountLarge, 1, .init(width: 338, height: 354), .init(width: 364, height: 382)),
            ("accounts-large", .large, 4, .init(width: 338, height: 354), .init(width: 364, height: 382))]
        for (name, layout, count, reference, actual) in cases {
            let a = try render(layout, count: count, size: reference, name: "\(name)-reference")
            let b = try render(layout, count: count, size: actual, name: "\(name)-larger-host")
            let scale = min(actual.width / reference.width, actual.height / reference.height)
            let dx = (actual.width - reference.width * scale) / 2
            let dy = (actual.height - reference.height * scale) / 2
            XCTAssertEqual(b.minX, a.minX * scale + dx, accuracy: 2, name)
            XCTAssertEqual(b.minY, a.minY * scale + dy, accuracy: 2, name)
            XCTAssertEqual(b.width, a.width * scale, accuracy: 2, name)
            XCTAssertEqual(b.height, a.height * scale, accuracy: 2, name)
        }
    }
}

extension WidgetAccountConfigurationTests {
    func testFullIdentitySubtitleKeepsOnlyMissingPlanInformation() {
        for service in QuotaService.allCases {
            for plan in ["Pro", "Business", "Max", "Enterprise"] {
                let content = WidgetAccountContent(id: "fixture", value: .init(service: service,
                    reading: .init(fetchedAt: .now, shortTerm: nil, weekly: nil,
                        metadata: .init(plan: plan, balanceUSD: nil, usageSpent: nil, usageCurrency: nil)),
                    needsApp: false), label: "Research")
                XCTAssertTrue(content.name.contains(plan))
                XCTAssertTrue(content.name.contains("Research"))
                XCTAssertNil(content.identitySubtitle)
                XCTAssertTrue(content.compactName(showAccountNames: false).contains(plan))
            }
        }
        let missing = WidgetAccountContent(id: "fixture", value: .init(service: .codex,
            reading: .init(fetchedAt: .now, shortTerm: nil, weekly: nil), needsApp: false), label: "Research")
        XCTAssertEqual(missing.identitySubtitle, "Plan unavailable")
        let unconnected = WidgetAccountContent(id: "fixture", value: .init(service: .codex, reading: nil, needsApp: false))
        XCTAssertNil(unconnected.identitySubtitle)
    }

    @MainActor func testTwoRowWidgetRendersReferenceAndAccountStates() throws {
        let now = Date(timeIntervalSince1970: 1793606400)
        func account(_ service: QuotaService, id: String, label: String, short: Double?, week: Double,
                     plan: String, fetchedAt: Date? = nil, reconnect: Bool = false) -> WidgetAccountContent {
            WidgetAccountContent(id: "\(service.rawValue):\(id)", value: .init(service: service,
                reading: .init(fetchedAt: fetchedAt ?? now,
                    shortTerm: short.map { .init(usedPercent: $0, durationSeconds: 18000, resetsAt: now.addingTimeInterval(3600)) },
                    weekly: .init(usedPercent: week, durationSeconds: 604800, resetsAt: now.addingTimeInterval(4 * 86400)),
                    metadata: .init(plan: plan, balanceUSD: nil, usageSpent: nil, usageCurrency: nil)), needsApp: reconnect),
                label: label, tokenHistory: service == .codex ? DemoQuotaData.tokenHistory(now: now) : nil)
        }
        let codex = account(.codex, id: "personal", label: "Codex Pro", short: nil, week: 71, plan: "pro")
        let claude = account(.claude, id: "work", label: "Claude Max", short: 2, week: 21, plan: "max")
        let saved = account(.codex, id: "saved", label: "Personal", short: 44, week: 61, plan: "pro", fetchedAt: now.addingTimeInterval(-86400))
        let reconnect = account(.claude, id: "removed", label: "Work", short: 12, week: 21, plan: "max", reconnect: true)
        let limit = account(.claude, id: "limit", label: "Work", short: 100, week: 40, plan: "max")
        let warning = account(.codex, id: "warning", label: "Personal", short: 88, week: 41, plan: "pro")
        let long = account(.codex, id: "other", label: "Research and development workspace", short: 15, week: 36, plan: "pro")
        let missing = WidgetAccountContent(id: "claude:empty", value: .init(service: .claude, reading: nil, needsApp: false))
        let cases: [(String, [WidgetAccountContent])] = [
            ("reference", [codex, claude]), ("reversed", [claude, codex]),
            ("saved-reconnect", [saved, reconnect]), ("warning-limit", [warning, limit]),
            ("same-service-long-name", [codex, long]), ("single", [codex]),
            ("missing", [missing, codex]), ("empty", [])]
        for (name, accounts) in cases {
            let entry = QuotaEntry(date: now, values: accounts.map(\.value), accountLabels: [:], accountContents: accounts,
                                   showAccountNames: name == "same-service-long-name")
            for dark in name == "reference" ? [false, true] : [true] {
                let view = HomeEntryView(entry: entry, both: true, previewFamily: .systemLarge, twoRows: true)
                    .frame(width: 338, height: 354)
                    // WidgetKit supplies the outer shape in the actual host.
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.widgetRenderingMode, .fullColor)
                let renderer = ImageRenderer(content: view); renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, CGSize(width: 338, height: 354))
                let title = "two-rows-\(name)-\(dark ? "dark" : "light")"
                let attachment = XCTAttachment(image: image); attachment.name = title; attachment.lifetime = .keepAlways; add(attachment)
                let path = FileManager.default.temporaryDirectory.appendingPathComponent(title + ".png")
                try XCTUnwrap(image.pngData()).write(to: path)
                print("TWO_ROWS_REVIEW " + path.path)
            }
        }
    }
}


extension WidgetAccountConfigurationTests {
    @MainActor func testCompactNamesKeepSelectionAndIdentity() throws {
        var account = WidgetAccountContent(id: "codex:work-account", value: .init(service: .codex, reading: nil, needsApp: false), label: "Account With A Long Name")
        let destination = account.url
        XCTAssertEqual(account.compactName(showAccountNames: false), "Codex")
        XCTAssertEqual(account.compactName(showAccountNames: true), "Codex · Account With A Long Name")
        XCTAssertTrue(account.accessibility(at: .now).contains("Account With A Long Name"))
        XCTAssertEqual(account.url, destination)
        XCTAssertEqual(account.id, "codex:work-account")
        account.label = ""
        XCTAssertEqual(account.compactName(showAccountNames: true), "Codex")
        let claude = WidgetAccountContent(id: "claude:work", value: .init(service: .claude, reading: nil, needsApp: false), label: "Claude Enterprise")
        XCTAssertEqual(claude.compactName(showAccountNames: false), "Claude")
        XCTAssertEqual(claude.compactName(showAccountNames: true), "Claude Enterprise")
        XCTAssertFalse(QuotaConfiguration().showAccountNames)
        XCTAssertFalse(BothConfiguration().showAccountNames)
        XCTAssertFalse(CompactConfiguration().showAccountNames)
    }

    func testLockScreenNamesLeaveServiceToTheLogo() {
        func account(_ service: QuotaService, label: String) -> WidgetAccountContent {
            WidgetAccountContent(id: "\(service.rawValue):work", value: .init(service: service, reading: nil, needsApp: false), label: label)
        }
        XCTAssertEqual(account(.codex, label: "Personal").lockScreenName(showAccountNames: true, besideLogo: true), "Personal")
        XCTAssertEqual(account(.codex, label: "Codex · Work").lockScreenName(showAccountNames: true, besideLogo: true), "Work")
        XCTAssertEqual(account(.claude, label: "Claude Work").lockScreenName(showAccountNames: true, besideLogo: true), "Work")
        // Hidden or missing names fall back to the plan, then the service.
        XCTAssertEqual(account(.codex, label: "Personal").lockScreenName(showAccountNames: false, besideLogo: true), "Codex")
        XCTAssertEqual(account(.claude, label: "").lockScreenName(showAccountNames: true, besideLogo: true), "Claude")
        let pro = WidgetAccountContent(id: "claude:pro", value: .init(service: .claude,
            reading: QuotaReading(fetchedAt: .now, shortTerm: nil, weekly: nil, metadata: AccountMetadata(plan: "pro", balanceUSD: nil, usageSpent: nil, usageCurrency: nil)), needsApp: false))
        XCTAssertEqual(pro.lockScreenName(showAccountNames: false, besideLogo: true), "Pro")
        // The names stay short even where the service would fit in front.
        XCTAssertEqual(AccountsLockView.labels(for: [account(.codex, label: "Work"), account(.claude, label: "Work")],
                                               showAccountNames: true, width: 320, besideLogos: true), ["Work", "Work"])
    }

    func testLockScreenNamesAlwaysSayWhichService() {
        func account(_ service: QuotaService, label: String) -> WidgetAccountContent {
            WidgetAccountContent(id: "\(service.rawValue):\(label)", value: .init(service: service, reading: nil, needsApp: false), label: label)
        }
        // A name is shown as the person wrote it.
        XCTAssertEqual(account(.codex, label: "Personal").lockScreenName(showAccountNames: true), "Personal")
        XCTAssertEqual(account(.codex, label: "Codex · Work").lockScreenName(showAccountNames: true), "Codex · Work")
        XCTAssertEqual(account(.claude, label: "Claude Work").lockScreenName(showAccountNames: true), "Claude Work")
        // Hidden or missing names are the service, never the plan.
        XCTAssertEqual(account(.codex, label: "Personal").lockScreenName(showAccountNames: false), "Codex")
        XCTAssertEqual(account(.claude, label: "").lockScreenName(showAccountNames: true), "Claude")
        let pro = WidgetAccountContent(id: "claude:pro", value: .init(service: .claude,
            reading: QuotaReading(fetchedAt: .now, shortTerm: nil, weekly: nil, metadata: AccountMetadata(plan: "pro", balanceUSD: nil, usageSpent: nil, usageCurrency: nil)), needsApp: false))
        XCTAssertEqual(pro.lockScreenName(showAccountNames: true), "Claude")
        XCTAssertEqual(pro.lockScreenName(showAccountNames: false), "Claude")
        // The service goes in front only of a name that doesn't mention it.
        XCTAssertEqual(account(.codex, label: "Work").lockScreenName(showAccountNames: true, withService: true), "Codex Work")
        XCTAssertEqual(account(.claude, label: "Claude Work").lockScreenName(showAccountNames: true, withService: true), "Claude Work")
        XCTAssertEqual(account(.claude, label: "").lockScreenName(showAccountNames: true, withService: true), "Claude")
    }

    func testLockScreenLabelsAddServiceOnlyWhenEveryLabelFits() {
        func account(_ service: QuotaService, label: String) -> WidgetAccountContent {
            WidgetAccountContent(id: "\(service.rawValue):\(label)", value: .init(service: service, reading: nil, needsApp: false), label: label)
        }
        let short = [account(.codex, label: "Work"), account(.claude, label: "Home")]
        XCTAssertEqual(AccountsLockView.labels(for: short, showAccountNames: true, width: 160), ["Codex Work", "Claude Home"])
        XCTAssertEqual(AccountsLockView.labels(for: short, showAccountNames: false, width: 160), ["Codex", "Claude"])
        // One label too long for its half keeps both as written, so the pair stays consistent.
        let long = [account(.codex, label: "Work"), account(.claude, label: "Consulting Team")]
        XCTAssertEqual(AccountsLockView.labels(for: long, showAccountNames: true, width: 160), ["Work", "Consulting Team"])
        // A single dial has the whole width.
        XCTAssertEqual(AccountsLockView.labels(for: [long[1]], showAccountNames: true, width: 160), ["Claude Consulting Team"])
        XCTAssertEqual(AccountsLockView.labels(for: [], showAccountNames: true, width: 160), [])
    }

    func testLockScreenLabelsFallBackToServicesWhenBothWouldMatch() {
        func account(_ service: QuotaService, label: String, id: String = "a") -> WidgetAccountContent {
            WidgetAccountContent(id: "\(service.rawValue):\(id)", value: .init(service: service, reading: nil, needsApp: false), label: label)
        }
        // "Codex Personal" and "Claude Personal" don't fit, and "Personal" twice says nothing.
        let same = [account(.codex, label: "Personal"), account(.claude, label: "Personal")]
        XCTAssertEqual(AccountsLockView.labels(for: same, showAccountNames: true, width: 160), ["Codex", "Claude"])
        // Case and accents don't make two names different.
        let nearly = [account(.codex, label: "Personal"), account(.claude, label: "personal")]
        XCTAssertEqual(AccountsLockView.labels(for: nearly, showAccountNames: true, width: 160), ["Codex", "Claude"])
        // With room for the service in front, the labels already differ.
        XCTAssertEqual(AccountsLockView.labels(for: same, showAccountNames: true, width: 320), ["Codex Personal", "Claude Personal"])
        let short = [account(.codex, label: "Work"), account(.claude, label: "Work")]
        XCTAssertEqual(AccountsLockView.labels(for: short, showAccountNames: true, width: 160), ["Codex Work", "Claude Work"])
        // Different names stay as written.
        let different = [account(.codex, label: "Personal"), account(.claude, label: "Consulting")]
        XCTAssertEqual(AccountsLockView.labels(for: different, showAccountNames: true, width: 160), ["Personal", "Consulting"])
        // Two accounts of one service with one name keep it: the service wouldn't tell them apart either.
        let twins = [account(.claude, label: "Personal", id: "a"), account(.claude, label: "Personal", id: "b")]
        XCTAssertEqual(AccountsLockView.labels(for: twins, showAccountNames: true, width: 160), ["Personal", "Personal"])
        XCTAssertEqual(AccountsLockView.labels(for: twins, showAccountNames: false, width: 160), ["Claude", "Claude"])
    }

    @MainActor func testNamePreferenceRendersAcrossCompactFamilies() throws {
        let now = Date.now
        let reading = QuotaReading(fetchedAt: now,
            shortTerm: .init(usedPercent: 12, durationSeconds: 18000, resetsAt: now.addingTimeInterval(3600)),
            weekly: .init(usedPercent: 31, durationSeconds: 604800, resetsAt: now.addingTimeInterval(86400)))
        let accounts = QuotaService.allCases.map { service in
            WidgetAccountContent(id: "\(service.rawValue):work", value: .init(service: service, reading: reading, needsApp: false), label: "Account With A Long Name")
        }
        for show in [false, true] {
            let entry = QuotaEntry(date: now, values: accounts.map(\.value), accountLabels: [:], accountContents: accounts, showAccountNames: show)
            for both in [false, true] {
                for (family, size) in [(WidgetFamily.systemSmall, CGSize(width: 164, height: 164)), (.systemMedium, CGSize(width: 350, height: 164)), (.systemLarge, CGSize(width: 350, height: 366)), (.accessoryRectangular, CGSize(width: 160, height: 72))] {
                    let view = HomeEntryView(entry: entry, both: both, previewFamily: family)
                        .frame(width: size.width, height: size.height)
                        .background(Color(red: 0.25, green: 0.19, blue: 0.30)).foregroundStyle(.white)
                        .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: view); renderer.scale = 3
                    let image = try XCTUnwrap(renderer.uiImage)
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "names-\(show)-both-\(both)-\(family)"; attachment.lifetime = .keepAlways; add(attachment)
                }
            }
        }
    }
}


extension WidgetAccountConfigurationTests {
    func testPickerUsesServiceFirstNamesWithoutBackendIdentifiers() throws {
        let profiles = [
            AccountProfile(id: "live", service: .codex, label: "Account 1", providerIdentity: "145b2756-fb5a-4da7-96bc-fe86a4b82cd5", isLegacy: true),
            AccountProfile(id: "live", service: .claude, label: "Account 1", providerIdentity: "org_03D337", isLegacy: true),
            AccountProfile(id: "codex-second", service: .codex, label: "Account 2", providerIdentity: "acct_opaque", isLegacy: false),
            AccountProfile(id: "claude-second", service: .claude, label: "Account 2", providerIdentity: "org_opaque", isLegacy: false)]
        let values = WidgetAccount.make(profiles)
        XCTAssertEqual(values.map(\.pickerTitle), ["Codex", "Claude", "Codex", "Claude"])
        XCTAssertTrue(values.allSatisfy { $0.pickerDetail == "Name in AIQuota" })
        XCTAssertEqual(values.map(\.id), ["codex:live", "claude:live", "codex:codex-second", "claude:claude-second"])
        let selected = try XCTUnwrap(values.first)
        guard case let .selected(profile, _) = resolveWidgetProfile(selected, for: .codex, profiles: profiles.filter { $0.service == .codex }, defaultProfile: nil) else { return XCTFail("Selection must survive presentation cleanup") }
        XCTAssertEqual(profile.id, "live")
        let duplicates = [
            AccountProfile(id: "b", service: .codex, label: "Work", providerIdentity: "opaque-b", isLegacy: false),
            AccountProfile(id: "a", service: .codex, label: "Work", providerIdentity: "opaque-a", isLegacy: false)]
        let before = Dictionary(uniqueKeysWithValues: WidgetAccount.make(duplicates).map { ($0.id, $0.pickerDetail) })
        let after = Dictionary(uniqueKeysWithValues: WidgetAccount.make(Array(duplicates.reversed())).map { ($0.id, $0.pickerDetail) })
        XCTAssertEqual(before, after)
        XCTAssertEqual(Set(before.values), Set(["Name in AIQuota"]))
        let missing = WidgetAccount.make([AccountProfile(id: "live", service: .claude, label: "", isLegacy: true)])
        XCTAssertEqual(missing.first?.pickerTitle, "Claude")
        XCTAssertTrue(missing.first?.pickerDetail.isEmpty == true)
        let unnamed = WidgetAccount.make([
            AccountProfile(id: "b", service: .codex, label: "", providerIdentity: "opaque", isLegacy: false),
            AccountProfile(id: "a", service: .codex, label: "live", providerIdentity: "opaque", isLegacy: true)])
        XCTAssertEqual(unnamed.map(\.pickerTitle), ["Codex", "Codex"])
        XCTAssertTrue(unnamed.allSatisfy { $0.pickerDetail == "Name in AIQuota" })
        let generic = WidgetAccount.make([
            AccountProfile(id: "a", service: .codex, label: "Account1", isLegacy: false),
            AccountProfile(id: "b", service: .codex, label: "Codex Account 2", isLegacy: false)])
        XCTAssertEqual(generic.map(\.pickerTitle), ["Codex", "Codex"])
        XCTAssertTrue(generic.allSatisfy(\.needsFriendlyName))
    }

    @MainActor func testReadablePickerPreview() throws {
        let profiles = [
            AccountProfile(id: "live", service: .codex, label: "Account 1", providerIdentity: "opaque", isLegacy: true),
            AccountProfile(id: "live", service: .claude, label: "Account 1", providerIdentity: "opaque", isLegacy: true),
            AccountProfile(id: "second", service: .codex, label: "Account 2", providerIdentity: "opaque", isLegacy: false),
            AccountProfile(id: "second", service: .claude, label: "Account 2", providerIdentity: "opaque", isLegacy: false)]
        let view = VStack(alignment: .leading, spacing: 16) {
            Text("Account").font(.headline)
            ForEach(WidgetAccount.make(profiles), id: \.id) { account in
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.pickerTitle).font(.body)
                    if !account.pickerDetail.isEmpty { Text(account.pickerDetail).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Divider()
            HStack { Text("Use account names"); Spacer(); Image(systemName: "switch.2") }
                .font(.body)
        }.padding(20).frame(width: 300).foregroundStyle(.white).background(Color(white: 0.16))
        let renderer = ImageRenderer(content: view); renderer.scale = 3
        let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage)); attachment.name = "Readable account picker proposal"; attachment.lifetime = .keepAlways; add(attachment)
    }
}


extension WidgetAccountConfigurationTests {
    func testMissingSavedSelectionPreservesStableIdentifier() async throws {
        let identifier = "codex:removed-widget-account"
        let result = try await WidgetAccountQuery().entities(for: [identifier])
        XCTAssertEqual(result.first?.id, identifier)
        XCTAssertEqual(result.first?.profileID, "removed-widget-account")
        XCTAssertEqual(result.first?.pickerTitle, "Codex · Choose or reconnect")
        XCTAssertEqual(result.first?.pickerDetail, "Reconnect in AIQuota")
    }
}


extension WidgetAccountConfigurationTests {
    func testAppOrderDefaultAndSavedSortValuesRemainCompatible() {
        XCTAssertEqual(BothConfiguration().order, .appOrder)
        XCTAssertEqual(AccountsWidgetOrder(rawValue: "asListed"), .asListed)
        XCTAssertEqual(AccountsWidgetOrder(rawValue: "closestToLimit"), .closestToLimit)
        let profiles = [claudeWork, codexWork, codexPersonal]
        let selected = WidgetAccount.make([codexPersonal, claudeWork, codexWork])
        var configuration = BothConfiguration()
        configuration.accounts = selected
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [:]).map(\.id),
            ["claude:claude-work", "codex:codex-work", "codex:codex-personal"])
        configuration.order = .asListed
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [:]).map(\.id), selected.map(\.id))
        configuration.order = .closestToLimit
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [:]).map(\.id),
            ["claude:claude-work", "codex:codex-work", "codex:codex-personal"], "Tied usage resolves in app order")
    }

    func testAppReorderingRespectsSubsetAndRetainsMissingSelectionIdentity() {
        var configuration = BothConfiguration()
        let removed = AccountProfile(id: "removed", service: .codex, label: "Work", isLegacy: false)
        let selected = WidgetAccount.make([codexPersonal, removed, claudeWork, codexPersonal])
        configuration.accounts = selected
        let order = [claudeWork, codexWork, codexPersonal]
        let result = multipleWidgetSelections(configuration, profiles: order, defaults: [:])
        XCTAssertEqual(result.map(\.id), ["claude:claude-work", "codex:codex-personal", "codex:removed"])
        XCTAssertFalse(result.contains { $0.id == "codex:codex-work" }, "A newly added account must not enter an explicit subset")
        XCTAssertEqual(resolveWidgetProfile(result[2], for: .codex, profiles: [codexPersonal, codexWork], defaultProfile: codexWork), .unavailable)
        let reconnected = multipleWidgetSelections(configuration, profiles: [removed] + order, defaults: [:])
        XCTAssertEqual(reconnected.first?.id, "codex:removed")
        guard case let .selected(profile, _) = resolveWidgetProfile(reconnected.first, for: .codex,
            profiles: [removed, codexPersonal, codexWork], defaultProfile: codexWork) else { return XCTFail("Reconnection must keep selected identity") }
        XCTAssertEqual(profile.id, removed.id)
    }

    func testAutomaticAccountsAndLegacyExplicitChoices() {
        let profiles = [claudeWork, codexWork, codexPersonal]
        var configuration = BothConfiguration()
        for cleared: [WidgetAccount]? in [nil, []] {
            configuration.accounts = cleared
            XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [:]).map(\.id), WidgetAccount.make(profiles).map(\.id))
        }
        configuration.accounts = nil
        configuration.codexAccount = WidgetAccount(codexWork, identityHint: nil)
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [.claude: claudeWork, .codex: codexPersonal]).map(\.id),
            ["claude:claude-work", "codex:codex-work"])
        configuration.order = .asListed
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [.claude: claudeWork]).map(\.id),
            ["codex:codex-work", "claude:claude-work"])
    }

    func testDuplicateLabelsAndSharedLegacyIDsNeverChangeOrderIdentity() {
        let profiles = [AccountProfile(id: "live", service: .claude, label: "Work", isLegacy: true),
                        AccountProfile(id: "live", service: .codex, label: "Work", isLegacy: true),
                        AccountProfile(id: "other", service: .codex, label: "Work", isLegacy: false)]
        var configuration = BothConfiguration()
        configuration.accounts = WidgetAccount.make(profiles.reversed())
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [:]).map(\.id),
            ["claude:live", "codex:live", "codex:other"])
    }

    @MainActor func testOrderedFamiliesAndCompactBudgetCaptionsRender() throws {
        let now = Date(timeIntervalSince1970: 1793275200)
        let profiles = [claudeWork, codexPersonal, codexWork,
                        AccountProfile(id: "other", service: .claude, label: "Another Workspace", isLegacy: false)]
        var configuration = BothConfiguration()
        configuration.accounts = WidgetAccount.make(profiles.reversed())
        let selections = multipleWidgetSelections(configuration, profiles: profiles, defaults: [:])
        let accounts = selections.enumerated().map { index, selection in
            let reading: QuotaReading = index < 2
                ? .init(fetchedAt: now, shortTerm: nil, weekly: nil,
                    monthlyBudget: MonthlyBudget(used: index == 0 ? 120.68 : 26.96, limit: index == 0 ? 200 : 7000, unit: index == 0 ? "USD" : nil, resetsAt: now.addingTimeInterval(86400)))
                : .init(fetchedAt: now, shortTerm: .init(usedPercent: 36, durationSeconds: 18000, resetsAt: now.addingTimeInterval(3600)),
                    weekly: .init(usedPercent: 12, durationSeconds: 604800, resetsAt: now.addingTimeInterval(86400)))
            return WidgetAccountContent(id: selection.id, value: .init(service: selection.service, reading: reading, needsApp: false), label: profiles[index].label)
        }
        for account in accounts.prefix(2) {
            let lines = account.status(at: now, compact: true).split(separator: "\n")
            XCTAssertEqual(lines.count, 2)
            XCTAssertTrue(lines[1].hasPrefix("of "))
            for line in lines {
                XCTAssertLessThanOrEqual((String(line) as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 11)]).width, 66)
            }
            XCTAssertTrue(account.accessibility(at: now).contains("Spent"), "Accessible copy keeps the complete budget description")
        }
        let tied = WidgetAccountOrdering.closestFirst(Array(accounts.reversed()))
        XCTAssertEqual(tied.filter { $0.worstPercent == 36 }.map(\.id), accounts.reversed().filter { $0.worstPercent == 36 }.map(\.id))
        for (label, layout, width, height) in [("small", HomeQuotaView.Layout.accountsSmall, 158.0, 158.0),
            ("medium", .dualMedium, 338.0, 158.0), ("large", .large, 338.0, 354.0)] {
            for names in [false, true] { for accented in [false, true] {
                let view = HomeQuotaView(values: accounts.map(\.value), date: now, layout: layout, accounts: accounts, showAccountNames: names)
                    .frame(width: width, height: height).background(HomeWidgetBackground())
                    .environment(\.widgetRenderingMode, accented ? .accented : .fullColor)
                let renderer = ImageRenderer(content: view); renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, CGSize(width: width, height: height))
                let attachment = XCTAttachment(image: image)
                attachment.name = "app-order-\(label)-names-\(names)-accented-\(accented)"
                attachment.lifetime = .keepAlways; add(attachment)
            } }
        }
        let renderer = ImageRenderer(content: AccountsLockView(accounts: accounts, date: now).frame(width: 160, height: 72).background(.black))
        renderer.scale = 3
        let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage)); attachment.name = "app-order-multi-accessory"
        attachment.lifetime = .keepAlways; add(attachment)
    }
}

// A phone set up from another one restores the account list but not the
// this-device-only sign-ins. The app hides those signed-out cards, so widgets
// that pick accounts for the user must not show them as "Reconnect" either.
extension WidgetAccountConfigurationTests {
    private var restoredClaude: AccountProfile {
        AccountProfile(id: "live", service: .claude, label: "Claude", providerIdentity: "org-max", isLegacy: true)
    }
    private var reconnectedClaude: AccountProfile {
        AccountProfile(id: "claude-max-new", service: .claude, label: "Claude Max", providerIdentity: "org-max", isLegacy: false)
    }

    func testAllAccountsSkipsCardsSignedOutOnThisDevice() {
        let profiles = [codexPersonal, restoredClaude, reconnectedClaude, claudeWork]
        let signedIn: Set<String> = [codexPersonal.id, reconnectedClaude.id, claudeWork.id]
        let configuration = BothConfiguration()
        XCTAssertEqual(multipleWidgetSelections(configuration, profiles: profiles, defaults: [:],
                                                isSignedIn: { signedIn.contains($0.id) }).map(\.id),
                       ["codex:codex-personal", "claude:claude-max-new", "claude:claude-work"])
        XCTAssertEqual(widgetVisibleProfiles(profiles, isSignedIn: { _ in false }).map(\.id), profiles.map(\.id),
                       "With nothing signed in, keep the cards so the widget can ask for a reconnect")
    }

    func testDefaultAndExplicitChoicesFollowTheSignedInCard() throws {
        let profiles = [restoredClaude, reconnectedClaude, claudeWork]
        let signedIn: Set<String> = [reconnectedClaude.id, claudeWork.id]
        let isSignedIn: (AccountProfile) -> Bool = { signedIn.contains($0.id) }

        guard case let .selected(migrated, _) = resolveWidgetProfile(nil, for: .claude, profiles: profiles,
                defaultProfile: restoredClaude, isSignedIn: isSignedIn) else { return XCTFail("Expected a default") }
        XCTAssertEqual(migrated.id, reconnectedClaude.id)

        let restoredChoice = try XCTUnwrap(WidgetAccount.make(profiles).first { $0.profileID == "live" })
        guard case let .selected(followed, _) = resolveWidgetProfile(restoredChoice, for: .claude, profiles: profiles,
                defaultProfile: nil, isSignedIn: isSignedIn) else { return XCTFail("Expected a selection") }
        XCTAssertEqual(followed.id, reconnectedClaude.id, "Same Claude organization, connected again as a new card")

        let unmatched = AccountProfile(id: "old-team", service: .claude, label: "Team", providerIdentity: "org-team", isLegacy: false)
        let unmatchedChoice = try XCTUnwrap(WidgetAccount.make(profiles + [unmatched]).first { $0.profileID == "old-team" })
        guard case let .selected(kept, _) = resolveWidgetProfile(unmatchedChoice, for: .claude, profiles: profiles + [unmatched],
                defaultProfile: nil, isSignedIn: isSignedIn) else { return XCTFail("Expected a selection") }
        XCTAssertEqual(kept.id, unmatched.id, "A signed-out card with no reconnected twin still asks for a reconnect")
    }
}
