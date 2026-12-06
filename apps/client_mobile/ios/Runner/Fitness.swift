import Flutter
import HealthKit
import SwiftUI

struct FitnessDay: Identifiable {
    let date: Date
    let steps: Int?
    var id: Date { date }
}

enum FitnessStore {
    static let store = HKHealthStore()
    static let steps = HKQuantityType.quantityType(forIdentifier: .stepCount)!
    static let distanceType = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)!
    static let activeEnergyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
    static let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
    static let sleepType = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!
    static let enabledKey = "eno.fitness.enabled"

    static func handlesQuestion(_ text: String) -> Bool {
        let pattern = #"(?i)\b(?:footsteps?|step counts?|step track(?:er|ing)|(?:my|our|daily|walking|more|today.s|yesterday.s|weekly|many) steps|steps (?:today|yesterday|this week|so far)|(?:track|count|record|monitor) (?:my )?(?:steps|walking)|walking (?:tips?|suggestions?|advice|goals?)|(?:fitness|activity) suggestions?)\b"#
        let unrelated = #"(?i)\b(?:steps (?:to|for|of|in) (?:fix|install|build|cook|solve|the recipe)|follow in .*footsteps|retrac(?:e|ing) my steps)\b"#
        if FitnessCoach.wantsWorkouts(text) || FitnessCoach.wantsDiet(text) || FitnessCoach.wantsDistance(text) || FitnessCoach.wantsSleep(text) || FitnessCoach.wantsHeartRate(text) || FitnessCoach.wantsActivity(text) {
            return true
        }
        return text.range(of: pattern, options: .regularExpression) != nil && text.range(of: unrelated, options: .regularExpression) == nil
    }

    static func authorize() async throws {
        try await store.requestAuthorization(
            toShare: [],
            read: [steps, distanceType, activeEnergyType, heartRateType, sleepType, HKObjectType.workoutType()]
        )
    }

    static func weekSeries(_ type: HKQuantityType, unit: HKUnit, ending now: Date = Date(), calendar: Calendar = .current) async throws -> [(Date, Double?)] {
        let today = calendar.startOfDay(for: now)
        let dates = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        guard let start = dates.first else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: today,
                intervalComponents: DateComponents(day: 1)
            )
            query.initialResultsHandler = { _, collection, error in
                if let error, (error as NSError).code != HKError.errorNoData.rawValue {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: dates.map { date in
                    (date, collection?.statistics(for: date)?.sumQuantity()?.doubleValue(for: unit))
                })
            }
            store.execute(query)
        }
    }

    static func week(ending now: Date = Date(), calendar: Calendar = .current) async throws -> [FitnessDay] {
        let series = try await weekSeries(steps, unit: .count(), ending: now, calendar: calendar)
        return series.map { FitnessDay(date: $0.0, steps: $0.1.map { Int($0.rounded()) }) }
    }

    static func sleepLast24h(until now: Date = Date()) async throws -> TimeInterval? {
        let start = now.addingTimeInterval(-86400)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: [])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error, (error as NSError).code != HKError.errorNoData.rawValue {
                    continuation.resume(throwing: error)
                    return
                }
                guard let catSamples = samples as? [HKCategorySample], !catSamples.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                let asleepIntervals: [(Date, Date)] = catSamples.compactMap { s in
                    let isAsleep: Bool
                    if #available(iOS 16.0, *) {
                        let asleepValues: Set<Int> = [
                            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
                        ]
                        isAsleep = asleepValues.contains(s.value)
                    } else {
                        isAsleep = s.value == HKCategoryValueSleepAnalysis.asleep.rawValue
                    }
                    guard isAsleep else { return nil }
                    let clippedStart = max(start, s.startDate)
                    let clippedEnd = min(now, s.endDate)
                    return clippedEnd > clippedStart ? (clippedStart, clippedEnd) : nil
                }
                if asleepIntervals.isEmpty {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: FitnessCoach.mergeIntervals(asleepIntervals))
                }
            }
            store.execute(query)
        }
    }

    static func heartRateLast24h(until now: Date = Date()) async throws -> (latest: Int?, at: Date?, min: Int?, max: Int?, avg: Int?) {
        let start = now.addingTimeInterval(-86400)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: .strictStartDate)
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        async let latestSample: (Int?, Date?) = withCheckedThrowingContinuation { continuation in
            let q = HKSampleQuery(
                sampleType: heartRateType,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
            ) { _, samples, _ in
                if let s = (samples as? [HKQuantitySample])?.first {
                    continuation.resume(returning: (Int(s.quantity.doubleValue(for: bpmUnit).rounded()), s.endDate))
                } else {
                    continuation.resume(returning: (nil, nil))
                }
            }
            store.execute(q)
        }
        async let statsSample: (Int?, Int?, Int?) = withCheckedThrowingContinuation { continuation in
            let q = HKStatisticsQuery(
                quantityType: heartRateType,
                quantitySamplePredicate: predicate,
                options: [.discreteAverage, .discreteMin, .discreteMax]
            ) { _, stats, _ in
                let mn = stats?.minimumQuantity()?.doubleValue(for: bpmUnit).rounded()
                let mx = stats?.maximumQuantity()?.doubleValue(for: bpmUnit).rounded()
                let av = stats?.averageQuantity()?.doubleValue(for: bpmUnit).rounded()
                continuation.resume(returning: (mn.map(Int.init), mx.map(Int.init), av.map(Int.init)))
            }
            store.execute(q)
        }
        let (lat, st) = try await (latestSample, statsSample)
        return (lat.0, lat.1, st.0, st.1, st.2)
    }

    static func workouts(since start: Date, until now: Date) async throws -> [HKWorkout] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: .workoutType(),
                predicate: HKQuery.predicateForSamples(withStart: start, end: now, options: .strictStartDate),
                limit: HKObjectQueryNoLimit, sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]) { _, samples, error in
                if let error, (error as NSError).code != HKError.errorNoData.rawValue { continuation.resume(throwing: error) }
                else { continuation.resume(returning: samples as? [HKWorkout] ?? []) }
            }
            store.execute(query)
        }
    }

    static let nutritionKey = "eno.fitness.nutrition.enabled"
    static let protein = HKQuantityType.quantityType(forIdentifier: .dietaryProtein)!
    static let fiber = HKQuantityType.quantityType(forIdentifier: .dietaryFiber)!

    static func nutritionSum(_ type: HKQuantityType, now: Date) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: Calendar.current.startOfDay(for: now), end: now, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: .cumulativeSum) { _, result, error in
                if let error, (error as NSError).code != HKError.errorNoData.rawValue { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result?.sumQuantity()?.doubleValue(for: .gram())) }
            }
            store.execute(query)
        }
    }

    static func nutritionReply() async throws -> String {
        guard UserDefaults.standard.bool(forKey: nutritionKey) else {
            return "Tap Connect nutrition in Fitness to include protein and fibre logged in Apple Health."
        }
        let now = Date()
        async let p = nutritionSum(protein, now: now)
        async let f = nutritionSum(fiber, now: now)
        return try await FitnessCoach.nutrition(protein: p, fiber: f)
    }

    static func coachReply(_ question: String = "") async -> String {
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return "Tap the walking-person icon in Eno and connect Apple Health. Choose Steps or Workouts, and connect nutrition separately for food-log suggestions." }
        do {
            let now = Date()
            let wantsSummary = question.range(of: #"(?i)\b(?:health|fitness|activity) (?:summary|overview|report|status)\b"#, options: .regularExpression) != nil
            var parts: [String] = []
            if FitnessCoach.wantsDistance(question) || wantsSummary {
                let kmSeries = try await weekSeries(distanceType, unit: .meterUnit(with: .kilo), ending: now).map(\.1)
                parts.append(FitnessCoach.distance(todayKm: kmSeries.last ?? nil, weekKm: kmSeries))
            }
            if FitnessCoach.wantsSleep(question) || wantsSummary {
                let sl = try await sleepLast24h(until: now)
                parts.append(FitnessCoach.sleep(lastNightSeconds: sl))
            }
            if FitnessCoach.wantsHeartRate(question) || wantsSummary {
                let hr = try await heartRateLast24h(until: now)
                parts.append(FitnessCoach.heartRate(latestBpm: hr.latest, latestAt: hr.at, minBpm: hr.min, maxBpm: hr.max, avgBpm: hr.avg))
            }
            if (FitnessCoach.wantsActivity(question) && !wantsSummary) || wantsSummary {
                let kcalSeries = try await weekSeries(activeEnergyType, unit: .kilocalorie(), ending: now).map { $0.1.map { Int($0.rounded()) } }
                parts.append(FitnessCoach.activeEnergy(todayKcal: kcalSeries.last ?? nil, weekKcal: kcalSeries))
            }
            if FitnessCoach.wantsWorkouts(question) || wantsSummary {
                let start = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: now))!
                let sessions = try await workouts(since: start, until: now)
                parts.append(FitnessCoach.workouts(sessions.map { ($0.trackerName, $0.duration) }))
            }
            if FitnessCoach.wantsDiet(question) { parts.append(try await nutritionReply()) }
            if parts.isEmpty || wantsSummary || question.range(of: #"(?i)\b(?:footsteps?|steps?|walking)\b"#, options: .regularExpression) != nil {
                if !FitnessCoach.wantsDistance(question) || question.range(of: #"(?i)\b(?:footsteps?|steps?)\b"#, options: .regularExpression) != nil || parts.isEmpty || wantsSummary {
                    parts.insert(StepCoach.reply(question, counts: try await week(ending: now).map(\.steps)), at: 0)
                }
            }
            return parts.joined(separator: " ")
        }
        catch { return "Unlock your iPhone and try again, or check Eno’s read access in Apple Health." }
    }

    static func snapshot(_ question: String = "") async -> [String: Any] {
        guard HKHealthStore.isHealthDataAvailable() else {
            return ["authorized": false, "summary": "Apple Health is unavailable on this device."]
        }
        guard UserDefaults.standard.bool(forKey: enabledKey) else {
            return [
                "authorized": false,
                "summary": "Apple Health is not yet connected in ENO AI. Tell the user to tap the walking-person Fitness icon at the top of ENO AI and tap Connect Apple Health."
            ]
        }
        do {
            let now = Date()
            let cal = Calendar.current
            let start7d = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now))!
            async let stepDaysTask = week(ending: now)
            async let distSeriesTask = weekSeries(distanceType, unit: .meterUnit(with: .kilo), ending: now)
            async let energySeriesTask = weekSeries(activeEnergyType, unit: .kilocalorie(), ending: now)
            async let sleepTask = sleepLast24h(until: now)
            async let hrTask = heartRateLast24h(until: now)
            async let workoutsTask = workouts(since: start7d, until: now)

            let days = try await stepDaysTask
            let distSeries = (try? await distSeriesTask) ?? []
            let energySeries = (try? await energySeriesTask) ?? []
            let sleepSec = try? await sleepTask
            let hr = try? await hrTask
            let sessions = try await workoutsTask

            var lines: [String] = []
            let todaySteps = days.last?.steps
            lines.append("Today (\(now.formatted(date: .abbreviated, time: .omitted))) steps: \(todaySteps.map { "\($0.formatted()) steps" } ?? "no readable step data")")
            let readableDays = days.compactMap(\.steps)
            let stepAvgText = readableDays.isEmpty ? "no readable days" : "average \(Int((Double(readableDays.reduce(0, +)) / Double(readableDays.count)).rounded()).formatted()) steps/day across \(readableDays.count) readable days"
            let dailyText = days.map { d in
                "\(d.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())): \(d.steps.map { "\($0)" } ?? "no data")"
            }.joined(separator: "; ")
            lines.append("7-day steps (\(stepAvgText)): \(dailyText)")

            let todayKm = distSeries.last?.1
            lines.append("Walking + running distance today: \(todayKm.map { "\($0.formatted(.number.precision(.fractionLength(0...2)))) km" } ?? "no readable distance data")")

            let todayKcal = energySeries.last?.1.map { Int($0.rounded()) }
            lines.append("Active energy burned today: \(todayKcal.map { "\($0.formatted()) kcal" } ?? "no readable active energy data")")

            lines.append("Sleep (last 24h): \(FitnessCoach.sleep(lastNightSeconds: sleepSec ?? nil))")
            if let hr {
                lines.append("Heart rate (last 24h): \(FitnessCoach.heartRate(latestBpm: hr.latest, latestAt: hr.at, minBpm: hr.min, maxBpm: hr.max, avgBpm: hr.avg))")
            } else {
                lines.append("Heart rate (last 24h): no readable heart rate samples.")
            }

            if sessions.isEmpty {
                lines.append("Workouts (last 7 days): none logged.")
            } else {
                let wText = sessions.prefix(10).map { w in
                    "\(w.trackerName) on \(w.startDate.formatted(date: .abbreviated, time: .shortened)) for \(Int((w.duration / 60).rounded())) min"
                }.joined(separator: "; ")
                lines.append("Workouts (last 7 days): \(wText)")
            }
            if UserDefaults.standard.bool(forKey: nutritionKey) {
                lines.append("Nutrition today: \((try? await nutritionReply()) ?? "unavailable")")
            } else {
                lines.append("Nutrition logging: not connected (tap Connect nutrition in ENO Fitness to share protein/fibre).")
            }
            return ["authorized": true, "summary": lines.joined(separator: "\n")]
        } catch {
            return [
                "authorized": false,
                "summary": "Could not read Apple Health right now. Unlock your iPhone and check ENO AI read permissions in Settings → Health."
            ]
        }
    }

}

private extension HKWorkout {
    var trackerName: String {
        switch workoutActivityType {
        case .walking: return "Walk"
        case .running: return "Run"
        case .cycling: return "Cycling"
        case .swimming: return "Swim"
        case .yoga: return "Yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength training"
        case .hiking: return "Hike"
        case .dance: return "Dance"
        case .elliptical: return "Elliptical"
        default: return "Workout"
        }
    }
}

private struct FitnessDashboard: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(FitnessStore.enabledKey) private var enabled = false
    @AppStorage(FitnessStore.nutritionKey) private var nutritionEnabled = false
    @State private var nutritionSummary = ""
    @State private var week: [FitnessDay] = []
    @State private var todayDistanceKm: Double?
    @State private var todayActiveKcal: Int?
    @State private var sleepSummary = ""
    @State private var heartRateSummary = ""
    @State private var workouts: [HKWorkout] = []
    @State private var loading = false
    @State private var issue = ""
    @State private var revision = 0

    @MainActor private func refresh(connect: Bool = false) async {
        guard connect || enabled else { return }
        revision += 1
        let request = revision
        loading = true
        issue = ""
        defer { if revision == request { loading = false } }
        do {
            if connect {
                try await FitnessStore.authorize()
                guard request == revision else { return }
                enabled = true
            }
            let now = Date()
            async let daysTask = FitnessStore.week(ending: now)
            async let distTask = FitnessStore.weekSeries(FitnessStore.distanceType, unit: .meterUnit(with: .kilo), ending: now)
            async let energyTask = FitnessStore.weekSeries(FitnessStore.activeEnergyType, unit: .kilocalorie(), ending: now)
            async let sleepTask = FitnessStore.sleepLast24h(until: now)
            async let hrTask = FitnessStore.heartRateLast24h(until: now)

            let days = try await daysTask
            let sessions = try await FitnessStore.workouts(since: days.first?.date ?? now, until: now)
            let dist = (try? await distTask) ?? []
            let energy = (try? await energyTask) ?? []
            let sl = try? await sleepTask
            let hr = try? await hrTask

            guard request == revision, enabled else { return }
            week = days
            workouts = sessions
            todayDistanceKm = dist.last?.1
            todayActiveKcal = energy.last?.1.map { Int($0.rounded()) }
            sleepSummary = FitnessCoach.sleep(lastNightSeconds: sl ?? nil)
            if let hr {
                heartRateSummary = FitnessCoach.heartRate(latestBpm: hr.latest, latestAt: hr.at, minBpm: hr.min, maxBpm: hr.max, avgBpm: hr.avg)
            } else {
                heartRateSummary = "No readable heart rate samples in the last 24 hours."
            }
            if nutritionEnabled {
                let summary = (try? await FitnessStore.nutritionReply()) ?? "Couldn’t read today’s nutrition log."
                if request == revision && nutritionEnabled { nutritionSummary = summary }
            }
        } catch {
            guard request == revision else { return }
            week = []
            workouts = []
            issue = "Couldn’t read Apple Health. Unlock your iPhone and check Eno’s access in Health."
        }
    }

    @MainActor private func connectNutrition() async {
        loading = true
        do {
            try await FitnessStore.store.requestAuthorization(toShare: [], read: [FitnessStore.protein, FitnessStore.fiber])
            guard enabled else { loading = false; return }
            nutritionEnabled = true
            await refresh()
        } catch {
            issue = "Check Eno’s nutrition access in Apple Health."
            loading = false
        }
    }

    var body: some View {
        NavigationView {
            List {
                if !HKHealthStore.isHealthDataAvailable() {
                    Text("Apple Health is unavailable on this device.")
                } else if !enabled {
                    Section {
                        Label("Activity on this iPhone", systemImage: "figure.walk")
                            .font(.title2.bold())
                        Text("See seven days of steps and workouts from Apple Health. You choose what to share. Your activity stays on this iPhone.")
                        Button("Connect Apple Health") { Task { await refresh(connect: true) } }.disabled(loading)
                    }
                } else {
                    Section("Today") {
                        Label("Steps", systemImage: "figure.walk").foregroundColor(.secondary)
                        Text(week.last?.steps?.formatted() ?? "—").font(.system(.largeTitle, design: .rounded).bold())
                        HStack {
                            Label("Distance", systemImage: "map")
                            Spacer()
                            Text(todayDistanceKm.map { "\($0.formatted(.number.precision(.fractionLength(0...2)))) km" } ?? "—").monospacedDigit()
                        }
                        HStack {
                            Label("Active energy", systemImage: "flame")
                            Spacer()
                            Text(todayActiveKcal.map { "\($0.formatted()) kcal" } ?? "—").monospacedDigit()
                        }
                    }
                    Section("Sleep & Heart Rate (24h)") {
                        Label(sleepSummary.isEmpty ? "Reading sleep…" : sleepSummary, systemImage: "bed.double")
                        Label(heartRateSummary.isEmpty ? "Reading heart rate…" : heartRateSummary, systemImage: "heart")
                    }
                    Section("Last 7 days") {
                        let peak = max(1, week.compactMap(\.steps).max() ?? 1)
                        ForEach(week) { day in
                            HStack {
                                Text(day.date, format: .dateTime.weekday(.abbreviated)).frame(minWidth: 46, alignment: .leading)
                                ProgressView(value: Double(day.steps ?? 0), total: Double(peak)).tint(.teal)
                                Text(day.steps?.formatted() ?? "—").monospacedDigit().frame(minWidth: 56, alignment: .trailing)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
                            .accessibilityValue(day.steps.map { "\($0) steps" } ?? "No readable data")
                        }
                    }
                    Section("Fitness coach") {
                        if !week.isEmpty { Text(StepCoach.reply("Walking suggestions", counts: week.map(\.steps))) }
                        if !workouts.isEmpty { Text(FitnessCoach.workouts(workouts.map { ($0.trackerName, $0.duration) })) }
                    }
                    Section("Food logged today") {
                        if nutritionEnabled {
                            Text(nutritionSummary.isEmpty ? "Reading food log…" : nutritionSummary)
                            Button("Disconnect nutrition") {
                                nutritionEnabled = false
                                nutritionSummary = ""
                            }
                        } else {
                            Text("Include protein and fibre from meals logged in Apple Health.")
                            Button("Connect nutrition") { Task { await connectNutrition() } }.disabled(loading)
                        }
                    }
                    Section("Workouts this week") {
                        if workouts.isEmpty && !loading { Text("No readable workouts in the last seven days.").foregroundColor(.secondary) }
                        ForEach(workouts, id: \.uuid) { workout in
                            VStack(alignment: .leading) {
                                Text(workout.trackerName).font(.headline)
                                Text("\(workout.startDate.formatted(date: .abbreviated, time: .shortened)) · \(Int((workout.duration / 60).rounded())) min").foregroundColor(.secondary)
                            }
                        }
                    }
                    Section {
                        Button("Refresh tracker") { Task { await refresh() } }.disabled(loading)
                        Button("Disconnect from tracker", role: .destructive) {
                            revision += 1
                            nutritionEnabled = false
                            nutritionSummary = ""
                            enabled = false
                            loading = false
                            week = []
                            workouts = []
                            issue = ""
                        }
                    } footer: { Text("A dash means no readable samples. Manage Steps and Workouts access for Eno in Apple Health.") }
                }
                if loading { ProgressView("Reading activity") }
                if !issue.isEmpty { Text(issue) }
            }
            .navigationTitle("Fitness")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await refresh() }
            .onChange(of: phase) { value in
                if value == .active && enabled { Task { await refresh() } }
                if value == .background { revision += 1; week = []; workouts = []; nutritionSummary = ""; loading = false }
            }
        }.navigationViewStyle(.stack)
    }
}

@MainActor enum FitnessBridge {
    static func attach(_ messenger: FlutterBinaryMessenger) {
        FlutterMethodChannel(name: "local.eno/fitness", binaryMessenger: messenger).setMethodCallHandler { call, result in
            if call.method == "coachReply" {
                let question = call.arguments as? String ?? ""
                Task { result(await FitnessStore.coachReply(question)) }
                return
            }
            if call.method == "snapshot" {
                let question = call.arguments as? String ?? ""
                Task { result(await FitnessStore.snapshot(question)) }
                return
            }
            guard call.method == "open" else { result(FlutterMethodNotImplemented); return }
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
            guard var controller = scene?.windows.first(where: \.isKeyWindow)?.rootViewController else {
                result(FlutterError(code: "inactive", message: "Open Eno to view Fitness.", details: nil))
                return
            }
            while let next = controller.presentedViewController { controller = next }
            controller.present(UIHostingController(rootView: FitnessDashboard()), animated: true)
            result(nil)
        }
    }
}
