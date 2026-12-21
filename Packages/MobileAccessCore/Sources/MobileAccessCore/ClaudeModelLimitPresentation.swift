import Foundation

public extension ClaudeModelLimit {
    /// The used percentage as shown in labels.
    var displayPercent: Int { usagePercentForDisplay(utilization) }

    /// The dial line that replaces the weekly one once this limit is the closest: "92% Fable".
    var readout: String { "\(displayPercent)% \(modelName)" }

    /// Short status for small widgets: "Fable limit reached".
    var limitReachedText: String {
        String(localized: "model.limit.short.reached", defaultValue: "\(modelName) limit reached", bundle: .module,
               comment: "Widget status. The value is a model name such as “Fable”. That model's own weekly limit is used up.")
    }

    var accessibilitySummary: String {
        String(localized: "model.limit.accessibility", defaultValue: "\(modelName) limit: \(displayPercent) percent used", bundle: .module,
               comment: "VoiceOver. First value is a model name such as “Fable”, second a whole-number percent of that model's weekly limit.")
    }

    /// The caption for the reading that is not in the dial: this limit normally
    /// ("Fable 64% · resets with 7d"), or the week once this limit's name has
    /// taken the dial's second line ("7d 40% used").
    func caption(weekly: QuotaWindow?) -> String {
        let week = weekly?.compactLabel ?? WindowKeyText.days(7)
        if let weekly, isClosestLimit(weeklyUtilization: weekly.usedPercent) {
            return String(localized: "model.limit.week", defaultValue: "\(week) \(weekly.displayPercent)% used", bundle: .module,
                          comment: "Card caption shown when a model-only limit has taken the dial's second line. First value is the window key “7d”, second the percent of the weekly limit used.")
        }
        if displayPercent >= 100 {
            return String(localized: "model.limit.reached", defaultValue: "\(modelName) limit reached · resets with \(week)", bundle: .module,
                          comment: "Card caption. First value is a model name such as “Fable”, second the window key “7d”. The model's own weekly limit is used up and resets when the weekly window does.")
        }
        return String(localized: "model.limit.resets.with", defaultValue: "\(modelName) \(displayPercent)% · resets with \(week)", bundle: .module,
                      comment: "Card caption. First value is a model name such as “Fable”, second the percent of that model's weekly limit used, third the window key “7d”. The model's limit resets when the weekly window does.")
    }
}

public extension QuotaReading {
    /// The model-only limit, shown only beside both the short window and the week.
    var displayedModelLimit: ClaudeModelLimit? {
        shortTerm != nil && weekly != nil ? claudeModelLimit : nil
    }
    /// Where the model-only limit sits on the weekly ring.
    var modelRingSegment: ClaudeModelLimit.RingSegment? {
        displayedModelLimit?.ringSegment(weeklyUtilization: weekly?.usedPercent)
    }
    /// The model-only limit once it, not the week, is the reading to show second.
    var closestModelLimit: ClaudeModelLimit? {
        guard let limit = displayedModelLimit,
              limit.isClosestLimit(weeklyUtilization: weekly?.usedPercent) else { return nil }
        return limit
    }
    /// Every percentage that can raise the status colour: windows, the
    /// model-only limit and the monthly budget.
    var statusPercentages: [Double] {
        windows.map(\.usedPercent)
            + (displayedModelLimit.map { [$0.utilization] } ?? [])
            + (monthlyBudget.map { [$0.usedPercent] } ?? [])
    }
}
