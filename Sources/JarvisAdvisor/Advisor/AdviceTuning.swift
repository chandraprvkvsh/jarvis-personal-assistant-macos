import Foundation

enum AdviceTuning {
    // Signals
    static let dayEndHour = 21                     // free minutes are counted up to here
    static let deadlineDays = 3                    // 1, 8
    static let deadlineDaysNoStep = 7              // an idea without a next step
    static let slipping = 3                        // 4, 9
    static let ignored = 3                         // 22
    static let stalledDays = 14                    // 5
    static let stalledDaysProposal = 7             // 17, 24
    static let quietDays = 7                       // no contact with the organisation
    static let clashMinutes = 15.0                 // 16
    static let decisionDays = 30                   // 18
    static let spendFactor = 2.0                   // 15
    static let spendBaselineEntries = 5            // 15
    static let backlogCount = 3
    static let backlogDays = 14
    static let minCapacity = 3                     // 3
    static let overloadFactor = 1.5                // 3, 17
    static let minutesPerItem = 20
    static let overloadMinLoad = 3                 // "two matter most" says nothing about one or two things

    // Scores
    static let maxScore = 100
    static let late = 30, latePerDay = 2, lateCap = 10                              // 1, 17, 20
    static let soonHours = 2.0, soon = 30, today = 20, tomorrow = 12, threeDays = 8, week = 4
    static let priority = [3: 20, 2: 10]                                            // 6, 17
    static let dealStage = ["proposal": 25, "call": 18, "contacted": 10, "lead": 5] // 1, 5
    static let application = ["interview": 25, "preparing": 20, "idea": 10]         // 1, 8
    static let twoComponents = 10, threeComponents = 15                             // 1
    static let perSlip = 3, slipCap = 12, perIgnored = 2, ignoredCap = 6, patternCap = 15 // 4, 9, 22
    static let hardEdge = 10                                                        // 1, 8
    static let clash = 45, stalled = 20, spend = 28, health = 27, decision = 26, slippingUndated = 20, backlog = 15

    // Choosing and saying
    static let speakable = 20
    static let maxItems = 3, maxItemsOverload = 2, maxPerComponent = 2              // 3, 17
    static let maxWords = 90, titleWords = 6, whyWords = 40
    static let sessionSeconds: TimeInterval = 600
    static let morningHour = 9
}
