//
//  SleepResetTests.swift
//  SleepResetTests
//
//  Created by Rork on April 3, 2026.
//

import Foundation
import Testing
@testable import SleepReset

struct SleepResetTests {

    @Test func trialRequiresConfirmedEligibilityAndMatchingOffer() {
        #expect(SubscriptionProduct.hasThreeDayTrial(eligible: true, freeDays: 3))
        #expect(!SubscriptionProduct.hasThreeDayTrial(eligible: false, freeDays: 3))
        #expect(!SubscriptionProduct.hasThreeDayTrial(eligible: true, freeDays: nil))
        #expect(!SubscriptionProduct.hasThreeDayTrial(eligible: true, freeDays: 7))
    }

    @Test func onlyApprovedProductsWithStorePricesAreSelectable() {
        #expect(SubscriptionProduct.weekly.matches(id: "sleepreset_weekly", price: "¥1,300"))
        #expect(!SubscriptionProduct.weekly.matches(id: "sleepreset_yearly", price: "$59.99"))
        #expect(!SubscriptionProduct.yearly.matches(id: "sleepreset_yearly", price: ""))
        #expect(!SubscriptionProduct.yearly.matches(id: "other", price: "$4.99"))
    }

    @Test func planSurvivesRelaunchAndClearsOnStartOver() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ResetPlanStore(directory: directory)
        let plan = SleepResetScoringService().plan(
            bedtime: .now, wakeTime: .now, disruption: .lateNights,
            windDownStyle: .reading, eveningState: .calm
        )
        #expect(store.load() == nil)
        store.save(plan)
        let reopened = ResetPlanStore(directory: directory)
        #expect(reopened.load() == plan)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        reopened.clear()
        #expect(store.load() == nil)
    }

    @Test func missingOrCorruptPlanAllowsRestart() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ResetPlanStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: store.file)
        #expect(store.load() == nil)
        let empty = ResetPlan(bedtimeTarget: "", wakeTarget: "", sections: [])
        try JSONEncoder().encode(empty).write(to: store.file)
        #expect(store.load() == nil)
    }
}
