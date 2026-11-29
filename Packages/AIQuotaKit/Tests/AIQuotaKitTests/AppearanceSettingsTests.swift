import Foundation
import Testing
@testable import AIQuotaKit

@Suite("Appearance settings")
struct AppearanceSettingsTests {
    @Test("appearance defaults to System")
    func defaultsToSystem() {
        #expect(AppSettings.default.appearance == .system)
    }

    @Test("settings saved before the appearance option decode as System")
    func legacySettingsDecodeAsSystem() throws {
        let legacyJSON = #"{"refreshIntervalMinutes": 5, "menuBarService": "codex"}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        #expect(settings.appearance == .system)
        #expect(settings.refreshIntervalMinutes == 5)
    }

    @Test("an unknown appearance value falls back to System without losing other settings")
    func unknownValueFallsBack() throws {
        let json = #"{"refreshIntervalMinutes": 10, "appearance": "sepia", "analyticsEnabled": true}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(AppSettings.self, from: json)
        #expect(settings.appearance == .system)
        #expect(settings.refreshIntervalMinutes == 10)
        #expect(settings.analyticsEnabled)
    }

    @Test("forced appearances round-trip", arguments: [AppAppearance.light, .dark])
    func forcedRoundTrip(_ appearance: AppAppearance) throws {
        var settings = AppSettings.default
        settings.appearance = appearance
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.appearance == appearance)
    }
}
