import CoreGraphics
import Foundation
import Observation
import RevenueCat

@Observable
@MainActor
final class SleepResetViewModel {
    var path: [SleepResetStep] = []
    var selectedGoal: SleepGoal?
    var chronotype: SleepChronotype?
    var sleepLatency: SleepLatency?
    var nightAwakenings: NightAwakenings?
    var consistency: SleepConsistency?
    var weekendDrift: WeekendDrift?
    var eveningState: EveningState?
    var windDownStyle: WindDownStyle?
    var bedtime: Date = SleepResetViewModel.defaultBedtime
    var wakeTime: Date = SleepResetViewModel.defaultWakeTime
    var energyLevel: EnergyLevel?
    var disruption: SleepDisruption?
    var motivation: MotivationLevel?
    var result: SleepResetResult?
    var plan: ResetPlan?
    private var needsPlanSave = false
    var selectedProduct: SubscriptionProduct = .yearly
    private var packages: [SubscriptionProduct: Package] = [:]
    private(set) var trialProducts: Set<SubscriptionProduct> = []
    var needsRetry: Bool { packages.count < SubscriptionProduct.allCases.count }
    var canPurchase: Bool { packages[selectedProduct] != nil && !isLoadingProducts && !isPurchasing }
    var isAnalyzing: Bool = false
    var isLoadingProducts: Bool = false
    var isPurchasing: Bool = false
    var paywallErrorMessage: String?
    var hasUnlockedPlan: Bool = false
    private(set) var isRetaking = false
    private(set) var checkingAccess = false
    private(set) var accessCheckFailed = false
    var showsDashboard: Bool { hasUnlockedPlan && !isRetaking }
    var breathworkSessions: [BreathworkSession] = []

    private let scoringService: SleepResetScoringService = SleepResetScoringService()
    private let analyticsService: AnalyticsService = .shared
    private let defaults: UserDefaults = .standard
    private let planStore = ResetPlanStore(directory: URL.applicationSupportDirectory.appending(path: "SleepResetPlan"))

    init() {
        analyticsService.trackAppOpened()
        loadBreathworkSessions()
        Task {
            await refreshSubscriptionState()
        }
        Task {
            await observeCustomerInfo()
        }
    }

    var onboardingProgress: CGFloat {
        CGFloat(currentQuestionIndex + 1) / CGFloat(questionStepCount + 1)
    }

    var personalizationSummary: String {
        [
            selectedGoal?.rawValue,
            chronotype?.rawValue,
            eveningState?.rawValue,
            disruption?.rawValue
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    var breathworkInsight: BreathworkInsight {
        let calendar: Calendar = .current
        let sortedSessions: [BreathworkSession] = breathworkSessions.sorted { $0.completedAt > $1.completedAt }
        let groupedByDay: [Date: [BreathworkSession]] = Dictionary(grouping: sortedSessions) { session in
            calendar.startOfDay(for: session.completedAt)
        }
        let recentDays: [ProgressDay] = (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: .now) else {
                return nil
            }

            let dayStart: Date = calendar.startOfDay(for: date)
            let sessions: [BreathworkSession] = groupedByDay[dayStart] ?? []
            return ProgressDay(
                id: dayStart,
                date: dayStart,
                label: offset == 0 ? "Today" : dayStart.formatted(.dateTime.weekday(.abbreviated)),
                didComplete: !sessions.isEmpty,
                sessionCount: sessions.count
            )
        }
        let currentStreak: Int = streakCount(from: recentDays)
        let longestStreak: Int = longestStreakCount(for: groupedByDay.keys.sorted())
        let completedDaysThisWeek: Int = recentDays.filter(\.didComplete).count
        let totalSessions: Int = sortedSessions.count
        let totalMinutes: Int = sortedSessions.reduce(0) { partialResult, session in
            partialResult + Int((Double(session.durationSeconds) / 60.0).rounded(.up))
        }

        return BreathworkInsight(
            currentStreak: currentStreak,
            longestStreak: longestStreak,
            completedDaysThisWeek: completedDaysThisWeek,
            totalSessions: totalSessions,
            totalMinutes: totalMinutes,
            completedToday: recentDays.first?.didComplete ?? false,
            recentDays: recentDays
        )
    }

    var progressPoints: [ProgressPoint] {
        breathworkInsight.recentDays.reversed().map { day in
            ProgressPoint(day: day.label, score: day.didComplete ? max(28, day.sessionCount * 32) : 10)
        }
    }

    private var questionStepCount: Int {
        9
    }

    private var currentQuestionIndex: Int {
        switch path.last ?? .welcome {
        case .goals: 0
        case .chronotype: 1
        case .sleepLatency: 2
        case .nightAwakenings: 3
        case .consistency: 4
        case .weekendDrift: 5
        case .eveningState: 6
        case .windDownStyle: 7
        case .bedtime: 8
        case .wakeTime: 9
        default: 0
        }
    }

    func start() {
        analyticsService.trackOnboardingStarted()
        path = [.goals]
    }

    func continueFromGoals() {
        guard selectedGoal != nil else { return }
        path.append(.chronotype)
    }

    func continueFromChronotype() {
        guard chronotype != nil else { return }
        path.append(.sleepLatency)
    }

    func continueFromSleepLatency() {
        guard sleepLatency != nil else { return }
        path.append(.nightAwakenings)
    }

    func continueFromNightAwakenings() {
        guard nightAwakenings != nil else { return }
        path.append(.consistency)
    }

    func continueFromConsistency() {
        guard consistency != nil else { return }
        path.append(.weekendDrift)
    }

    func continueFromWeekendDrift() {
        guard weekendDrift != nil else { return }
        path.append(.eveningState)
    }

    func continueFromEveningState() {
        guard eveningState != nil else { return }
        path.append(.windDownStyle)
    }

    func continueFromWindDownStyle() {
        guard windDownStyle != nil else { return }
        path.append(.bedtime)
    }

    func continueFromBedtime() {
        path.append(.wakeTime)
    }

    func continueFromWakeTime() {
        // Quick path into the flow (skips the question sequence).
        analyticsService.trackOnboardingStarted()
        energyLevel = .okay
        disruption = .lateNights
        motivation = .ready
        analyticsService.trackOnboardingCompleted()
        Task {
            await analyze()
        }
    }

    func continueFromEnergyLevel() {
        guard energyLevel != nil else { return }
        path.append(.disruption)
    }

    func continueFromDisruption() {
        guard disruption != nil else { return }
        path.append(.motivation)
    }

    func continueFromMotivation() {
        guard motivation != nil else { return }
        analyticsService.trackOnboardingCompleted()
        Task {
            await analyze()
        }
    }

    func analyze() async {
        guard
            let chronotype,
            let sleepLatency,
            let nightAwakenings,
            let consistency,
            let weekendDrift,
            let eveningState,
            let disruption,
            let motivation,
            let energyLevel
        else {
            return
        }

        isAnalyzing = true
        path.append(.analyzing)

        do {
            try await Task.sleep(for: .milliseconds(2800))
        } catch {
            isAnalyzing = false
            if path.last == .analyzing {
                _ = path.popLast()
            }
            return
        }

        let result: SleepResetResult = scoringService.score(
            bedtime: bedtime,
            wakeTime: wakeTime,
            energyLevel: energyLevel,
            disruption: disruption,
            chronotype: chronotype,
            sleepLatency: sleepLatency,
            nightAwakenings: nightAwakenings,
            consistency: consistency,
            weekendDrift: weekendDrift,
            eveningState: eveningState,
            motivation: motivation
        )
        let plan: ResetPlan = scoringService.plan(
            bedtime: bedtime,
            wakeTime: wakeTime,
            disruption: disruption,
            windDownStyle: windDownStyle ?? .breathwork,
            eveningState: eveningState
        )

        self.result = result
        self.plan = plan
        needsPlanSave = true
        isAnalyzing = false

        if path.last == .analyzing {
            _ = path.popLast()
        }
        path.append(.result)
        // Spec §3.4 (closest mapping): this app has no audio program playback;
        // its core result is the sleep score reveal.
        analyticsService.trackCoreResultViewed(resultType: "sleep_score")
    }

    func showPaywall() async {
        guard path.last == .result, !checkingAccess else { return }
        if isRetaking {
            checkingAccess = true
            defer { checkingAccess = false }
            accessCheckFailed = false
            do {
                let info = try await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent)
                hasUnlockedPlan = info.entitlements["premium"]?.isActive == true
                isRetaking = false
            } catch {
                accessCheckFailed = true
                return
            }
        }
        if hasUnlockedPlan {
            openDashboard()
            return
        }
        clearOffers()
        path.append(.paywall)
        analyticsService.trackPaywallShown(paywallId: "sleep_reset_paywall_v1", placement: "post_result")
    }

    func purchaseSelectedPlan() async {
        guard canPurchase, let package = packages[selectedProduct] else { return }

        let productId = package.storeProduct.productIdentifier
        analyticsService.trackPurchaseStarted(
            productId: productId,
            price: NSDecimalNumber(decimal: package.storeProduct.price).doubleValue,
            currency: package.storeProduct.currencyCode ?? "unknown",
            period: Self.periodName(for: package),
            trialEligible: trialProducts.contains(selectedProduct)
        )
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            let result = try await Purchases.shared.purchase(package: package)
            guard !result.userCancelled else {
                analyticsService.trackPurchaseCancelled(productId: productId)
                return
            }

            let entitlement = result.customerInfo.entitlements["premium"]
            let isPremium: Bool = entitlement?.isActive == true
            hasUnlockedPlan = isPremium

            if isPremium {
                // Auxiliary client record; ground truth is RC's rc_* events (spec §3.5).
                analyticsService.trackPurchaseCompleted(productId: productId)
                if entitlement?.periodType == .trial {
                    analyticsService.trackTrialStarted(
                        productId: productId,
                        trialDays: Self.trialDays(for: package.storeProduct)
                    )
                }
                openDashboard()
            }
        } catch ErrorCode.purchaseCancelledError {
            analyticsService.trackPurchaseCancelled(productId: productId)
            return
        } catch ErrorCode.paymentPendingError {
            analyticsService.trackPurchaseFailed(productId: productId, errorCode: "payment_pending")
            paywallErrorMessage = "Your purchase is pending approval or additional verification. We'll unlock the plan automatically once Apple completes it."
        } catch {
            analyticsService.trackPurchaseFailed(productId: productId, errorCode: "\((error as NSError).code)")
            paywallErrorMessage = error.localizedDescription
        }
    }

    private static func periodName(for package: Package) -> String {
        switch package.packageType {
        case .weekly: return "week"
        case .monthly: return "month"
        case .annual: return "year"
        case .lifetime: return "lifetime"
        default: return "custom"
        }
    }

    private static func trialDays(for product: StoreProduct) -> Int {
        guard let period = product.introductoryDiscount?.subscriptionPeriod else { return 0 }
        switch period.unit {
        case .day: return period.value
        case .week: return period.value * 7
        case .month: return period.value * 30
        case .year: return period.value * 365
        @unknown default: return period.value
        }
    }

    func restorePurchases() async {
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            let customerInfo = try await Purchases.shared.restorePurchases()
            let isPremium: Bool = customerInfo.entitlements["premium"]?.isActive == true
            hasUnlockedPlan = isPremium

            if isPremium {
                // Restore is not part of the spec §3.3 common event list; no event fired.
                openDashboard()
            } else {
                paywallErrorMessage = "No active subscription was found to restore."
            }
        } catch {
            paywallErrorMessage = error.localizedDescription
        }
    }

    private func clearOffers() {
        trialProducts.removeAll()
        packages.removeAll()
    }

    func loadOffering() async {
        guard !isLoadingProducts, !isPurchasing else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        clearOffers()

        guard let offerings = try? await Purchases.shared.offerings(),
              let offering = offerings.current ?? offerings.all["default"] else { return }

        for plan in SubscriptionProduct.allCases {
            packages[plan] = offering.availablePackages.first {
                plan.matches(id: $0.storeProduct.productIdentifier, price: $0.localizedPriceString)
            }
        }
        guard !packages.isEmpty else { return }

        let eligibility = await Purchases.shared.checkTrialOrIntroDiscountEligibility(
            productIdentifiers: packages.values.map { $0.storeProduct.productIdentifier }
        )
        for (plan, package) in packages {
            guard let intro = package.storeProduct.introductoryDiscount,
                  intro.paymentMode == .freeTrial, intro.subscriptionPeriod.unit == .day else { continue }
            if SubscriptionProduct.hasThreeDayTrial(
                eligible: eligibility[plan.revenueCatProductID]?.status == .eligible,
                freeDays: intro.subscriptionPeriod.value * intro.numberOfPeriods
            ) {
                trialProducts.insert(plan)
            }
        }
    }

    func refreshSubscriptionState() async {
        do {
            let customerInfo = try await Purchases.shared.customerInfo()
            hasUnlockedPlan = customerInfo.entitlements["premium"]?.isActive == true
            if showsDashboard {
                openDashboard()
            }
        } catch {
            paywallErrorMessage = error.localizedDescription
        }
    }

    func clearPaywallError() {
        paywallErrorMessage = nil
    }

    func localizedPrice(for product: SubscriptionProduct) -> String? {
        packages[product]?.localizedPriceString
    }

    func recordBreathworkSession(completedCycles: Int, totalCycles: Int, durationSeconds: Int) {
        let session = BreathworkSession(
            id: UUID(),
            completedAt: .now,
            completedCycles: completedCycles,
            totalCycles: totalCycles,
            durationSeconds: durationSeconds
        )
        breathworkSessions.insert(session, at: 0)
        persistBreathworkSessions()
    }

    private func openDashboard() {
        guard showsDashboard else { return }
        if needsPlanSave, let plan {
            needsPlanSave = !planStore.save(plan)
        } else if plan == nil {
            plan = planStore.load()
        }
        path = []
    }

    func resetFlow() {
        path = []
        isRetaking = true
        accessCheckFailed = false
        clearOffers()
        result = nil
        plan = nil
        needsPlanSave = false
        planStore.clear()
        selectedGoal = nil
        chronotype = nil
        sleepLatency = nil
        nightAwakenings = nil
        consistency = nil
        weekendDrift = nil
        eveningState = nil
        windDownStyle = nil
        bedtime = Self.defaultBedtime
        wakeTime = Self.defaultWakeTime
        energyLevel = nil
        disruption = nil
        motivation = nil
        selectedProduct = .yearly
    }

    private func observeCustomerInfo() async {
        for await customerInfo in Purchases.shared.customerInfoStream {
            let isPremium: Bool = customerInfo.entitlements["premium"]?.isActive == true
            hasUnlockedPlan = isPremium

            if showsDashboard {
                openDashboard()
            }
        }
    }

    private func streakCount(from recentDays: [ProgressDay]) -> Int {
        var streak: Int = 0
        for day in recentDays {
            guard day.didComplete else {
                break
            }
            streak += 1
        }
        return streak
    }

    private func longestStreakCount(for days: [Date]) -> Int {
        let calendar: Calendar = .current
        guard !days.isEmpty else {
            return 0
        }

        var longest: Int = 1
        var current: Int = 1

        for index in 1..<days.count {
            let previousDay: Date = days[index - 1]
            let day: Date = days[index]
            let difference: Int = calendar.dateComponents([.day], from: previousDay, to: day).day ?? 0

            if difference == 1 {
                current += 1
                longest = max(longest, current)
            } else {
                current = 1
            }
        }

        return longest
    }

    private func loadBreathworkSessions() {
        guard let data = defaults.data(forKey: Self.breathworkSessionsKey) else {
            breathworkSessions = []
            return
        }

        do {
            breathworkSessions = try JSONDecoder().decode([BreathworkSession].self, from: data)
        } catch {
            breathworkSessions = []
        }
    }

    private func persistBreathworkSessions() {
        do {
            let data = try JSONEncoder().encode(breathworkSessions)
            defaults.set(data, forKey: Self.breathworkSessionsKey)
        } catch {
            return
        }
    }

    private static let breathworkSessionsKey: String = "sleepResetBreathworkSessions"

    private static var defaultBedtime: Date {
        let calendar: Calendar = Calendar.current
        return calendar.date(bySettingHour: 0, minute: 30, second: 0, of: .now) ?? .now
    }

    private static var defaultWakeTime: Date {
        let calendar: Calendar = Calendar.current
        return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: .now) ?? .now
    }
}
