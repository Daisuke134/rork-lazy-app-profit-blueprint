//
//  SleepResetTests.swift
//  SleepResetTests
//
//  Created by Rork on April 3, 2026.
//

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
}
