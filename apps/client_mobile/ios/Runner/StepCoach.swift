import Foundation

enum StepCoach {
    // Oldest to newest local days. A missing sample is different from zero steps.
    static func reply(_ question: String, counts: [Int?]) -> String {
        let text = question.lowercased()
        let wantsTip = text.range(of: #"\b(suggest\w*|tips?|advice|recommend\w*|goals?|improve|more|should|next)\b"#, options: .regularExpression) != nil
        let today = counts.last ?? nil
        let previous = counts.dropLast().compactMap { $0 }
        var answer: String
        if text.contains("yesterday") {
            if let value = counts.dropLast().last ?? nil {
                answer = "Apple Health recorded \(value.formatted()) steps yesterday."
            } else { answer = "Apple Health has no readable step count for yesterday." }
        } else if text.contains("week") || text.contains("seven days") {
            let available = counts.compactMap { $0 }
            answer = available.isEmpty ? "There are no readable steps for the last seven days." : "Apple Health recorded \(available.reduce(0, +).formatted()) steps across \(available.count) readable days in the last seven days, including today."
        } else if let today {
            answer = "Apple Health has recorded \(today.formatted()) steps so far today."
        } else {
            answer = "I can read your steps from Apple Health, but there’s no readable count for today. Check Steps access for Eno in Health."
        }
        guard wantsTip else { return answer }
        guard let today else { return answer + " Carry your iPhone on your next walk, then check again." }
        guard previous.count >= 3 else {
            return answer + " Try a short walk when it fits your day, then check how your count changes."
        }
        let average = Int((Double(previous.reduce(0, +)) / Double(previous.count)).rounded())
        let detail = " Your previous \(previous.count) readable days averaged \(average.formatted())."
        return answer + detail + (today < average ? " A short walk later could close some of that gap." : " You’ve reached that average today. A similar walk tomorrow could help keep the habit.")
    }
}

enum FitnessCoach {
    static func wantsWorkouts(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:workouts?|exercise(?:d| sessions?)?|training log|gym sessions?)\b"#, options: .regularExpression) != nil
    }

    static func wantsDiet(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:diet|nutrition|food log|logged meals?|my protein|my fib(?:er|re)|protein intake|fib(?:er|re) intake)\b"#, options: .regularExpression) != nil
    }

    static func wantsDistance(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:walking distance|distance walked|how far (?:did i|have i) (?:walk(?:ed)?|run|go)|kilomet(?:er|re)s? walked|miles? walked)\b"#, options: .regularExpression) != nil
    }

    static func wantsSleep(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:(?:calendar|schedule|agenda) and (?:my )?sleep|sleep and (?:my )?(?:calendar|schedule|agenda)|my sleep|how (?:much|long|well) did i sleep|hours? of sleep|slept last night|sleep (?:last night|data|log|hours?|summary|duration|score))\b"#, options: .regularExpression) != nil
    }

    static func wantsHeartRate(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:heart rate|my pulse|resting heart|bpm\b|heartbeats?)\b"#, options: .regularExpression) != nil
    }

    static func wantsActivity(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:active (?:energy|calories)|calories burned|kcal burned|(?:health|fitness|activity) (?:summary|overview|report|status)|apple health)\b"#, options: .regularExpression) != nil
    }

    /// Merges overlapping or adjacent [start, end] intervals (e.g. Watch + iPhone sleep samples) without double-counting.
    static func mergeIntervals(_ intervals: [(Date, Date)]) -> TimeInterval {
        let valid = intervals.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
        guard var current = valid.first else { return 0 }
        var total: TimeInterval = 0
        for next in valid.dropFirst() {
            if next.0 <= current.1 {
                if next.1 > current.1 { current.1 = next.1 }
            } else {
                total += current.1.timeIntervalSince(current.0)
                current = next
            }
        }
        total += current.1.timeIntervalSince(current.0)
        return total
    }

    static func distance(todayKm: Double?, weekKm: [Double?]) -> String {
        let prev = weekKm.dropLast().compactMap { $0 }
        guard let todayKm else {
            if prev.isEmpty {
                return "Apple Health has no readable walking or running distance for today."
            }
            let avg = prev.reduce(0, +) / Double(prev.count)
            return "Apple Health has no readable walking distance for today (previous \(prev.count) readable days averaged \(avg.formatted(.number.precision(.fractionLength(1...2)))) km)."
        }
        let formattedToday = todayKm.formatted(.number.precision(.fractionLength(0...2)))
        var line = "Apple Health recorded \(formattedToday) km of walking and running distance so far today."
        if prev.count >= 3 {
            let avg = prev.reduce(0, +) / Double(prev.count)
            line += " Your previous \(prev.count) readable days averaged \(avg.formatted(.number.precision(.fractionLength(1...2)))) km."
        }
        return line
    }

    static func sleep(lastNightSeconds: TimeInterval?) -> String {
        guard let seconds = lastNightSeconds else {
            return "Apple Health has no readable sleep analysis samples in the last 24 hours."
        }
        let totalMinutes = Int((seconds / 60.0).rounded())
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours == 0 {
            return "Apple Health recorded \(mins) min asleep in the last 24 hours."
        }
        return mins == 0
            ? "Apple Health recorded \(hours) hr asleep in the last 24 hours."
            : "Apple Health recorded \(hours) hr \(mins) min asleep in the last 24 hours."
    }

    static func heartRate(latestBpm: Int?, latestAt: Date?, minBpm: Int?, maxBpm: Int?, avgBpm: Int?) -> String {
        guard let latestBpm else {
            return "Apple Health has no readable heart rate samples in the last 24 hours."
        }
        let stamp = latestAt.map { " at \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        var line = "Your latest Apple Health heart rate reading is \(latestBpm) BPM\(stamp)."
        if let minBpm, let maxBpm, let avgBpm {
            line += " Over the last 24 hours: \(minBpm)–\(maxBpm) BPM (average \(avgBpm) BPM)."
        }
        return line
    }

    static func activeEnergy(todayKcal: Int?, weekKcal: [Int?]) -> String {
        let prev = weekKcal.dropLast().compactMap { $0 }
        guard let todayKcal else {
            return "Apple Health has no readable active energy burned for today."
        }
        var line = "Apple Health recorded \(todayKcal.formatted()) kcal of active energy burned today."
        if prev.count >= 3 {
            let avg = Int((Double(prev.reduce(0, +)) / Double(prev.count)).rounded())
            line += " Your previous \(prev.count) readable days averaged \(avg.formatted()) kcal."
        }
        return line
    }

    static func workouts(_ sessions: [(String, TimeInterval)]) -> String {
        guard let last = sessions.first else {
            return "There are no readable workouts for the last seven days. Record your next session in a Health-connected app and check Workouts access in Health."
        }
        let minutes = Int((sessions.reduce(0) { $0 + $1.1 } / 60).rounded())
        let lastMinutes = Int((last.1 / 60).rounded())
        let summary = "In the last seven days you logged \(sessions.count) workout\(sessions.count == 1 ? "" : "s") totalling \(minutes) min. Your latest was \(last.0.lowercased()) (\(lastMinutes) min)."
        if sessions.count == 1 { return summary + " If that session felt comfortable, try scheduling a similar one." }
        if Set(sessions.map { $0.0 }).count == 1 { return summary + " If you’d like variety, try a different activity you enjoy next time." }
        return summary + " For your next session, repeat the activity you enjoyed most from this mix."
    }

    static func nutrition(protein: Double?, fiber: Double?) -> String {
        var totals: [String] = []
        if let protein { totals.append("\(protein.formatted(.number.precision(.fractionLength(0...1)))) g protein") }
        if let fiber { totals.append("\(fiber.formatted(.number.precision(.fractionLength(0...1)))) g fibre") }
        guard !totals.isEmpty else { return "There’s no readable protein or fibre logged today. Add a meal in Apple Health or a connected food logger, then refresh." }
        let summary = "Today’s food log shows " + totals.joined(separator: " and ") + "."
        if fiber == nil { return summary + " Fibre is missing from the log. Include it in your next meal entry for a fuller picture." }
        if protein == nil { return summary + " Protein is missing from the log. Include it when you record your next meal." }
        if fiber == 0 { return summary + " If the log reflects your meals so far, consider adding a fibre source you enjoy, such as dal or vegetables." }
        return summary + " For your next meal, dal with vegetables is one option that includes both. These totals cover only the food you logged."
    }
}
