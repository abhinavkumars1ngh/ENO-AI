import Foundation

@main
enum StepCoachChecks {
    static func main() {
        let counts: [Int?] = [900, nil, 1200, 1500, nil, nil, 300]
        let advice = StepCoach.reply("Track my footsteps and give me suggestions", counts: counts)
        precondition(advice.contains("300 steps"))
        precondition(advice.contains("3 readable days"))
        precondition(advice.contains(1200.formatted()))
        precondition(StepCoach.reply("Any suggestions?", counts: counts).contains("short walk"))
        precondition(StepCoach.reply("My steps yesterday", counts: counts).contains("no readable"))
        precondition(StepCoach.reply("Weekly steps", counts: counts).contains("4 readable days"))
        precondition(StepCoach.reply("My footsteps", counts: [0]).contains("0 steps"))
        precondition(StepCoach.reply("Walking tips", counts: [nil]).contains("no readable count"))
        precondition(!StepCoach.reply("Track my steps", counts: [nil]).contains("0 steps"))
        precondition(StepCoach.reply("Walking advice", counts: [10, 20, 30, 60]).contains("reached"))
        precondition(FitnessCoach.wantsWorkouts("Analyse my workout"))
        precondition(FitnessCoach.wantsDiet("How is my diet?"))
        precondition(FitnessCoach.workouts([]).contains("no readable workouts"))
        precondition(FitnessCoach.workouts([("Walk", 1200), ("Walk", 600)]).contains("30 min"))
        precondition(FitnessCoach.workouts([("Walk", 1200), ("Walk", 600)]).contains("variety"))
        precondition(FitnessCoach.workouts([("Run", 600), ("Swim", 600)]).contains("this mix"))
        precondition(FitnessCoach.nutrition(protein: nil, fiber: nil).contains("no readable"))
        precondition(FitnessCoach.nutrition(protein: 20, fiber: nil).contains("Fibre is missing"))
        precondition(FitnessCoach.nutrition(protein: nil, fiber: 5).contains("Protein is missing"))
        precondition(FitnessCoach.nutrition(protein: 20, fiber: 0).contains("fibre source"))
        precondition(FitnessCoach.nutrition(protein: 20, fiber: 5).contains("5 g fibre"))
        // Extended HealthKit aggregation & missing-vs-zero checks
        precondition(FitnessCoach.wantsDistance("How far did I walk today?"))
        precondition(FitnessCoach.wantsSleep("Based on my calendar and sleep, when should I study tomorrow?"))
        precondition(FitnessCoach.wantsSleep("How much did I sleep last night?"))
        precondition(FitnessCoach.wantsHeartRate("What is my heart rate right now?"))
        precondition(FitnessCoach.wantsActivity("Show my active energy calories burned"))
        precondition(FitnessCoach.distance(todayKm: nil, weekKm: [nil]).contains("no readable"))
        precondition(FitnessCoach.distance(todayKm: 0, weekKm: [0]).contains("0 km"))
        precondition(FitnessCoach.sleep(lastNightSeconds: nil).contains("no readable sleep"))
        precondition(FitnessCoach.sleep(lastNightSeconds: 7.5 * 3600).contains("7 hr 30 min"))
        precondition(FitnessCoach.heartRate(latestBpm: nil, latestAt: nil, minBpm: nil, maxBpm: nil, avgBpm: nil).contains("no readable heart rate"))
        precondition(FitnessCoach.heartRate(latestBpm: 68, latestAt: nil, minBpm: 56, maxBpm: 112, avgBpm: 71).contains("68 BPM"))
        precondition(FitnessCoach.activeEnergy(todayKcal: nil, weekKcal: [nil]).contains("no readable active energy"))
        precondition(FitnessCoach.activeEnergy(todayKcal: 0, weekKcal: [0]).contains("0 kcal"))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let merged = FitnessCoach.mergeIntervals([
            (t0, t0.addingTimeInterval(3600)),
            (t0.addingTimeInterval(1800), t0.addingTimeInterval(5400)),
            (t0.addingTimeInterval(7200), t0.addingTimeInterval(9000)),
        ])
        precondition(abs(merged - 7200) < 0.01)
        print("Fitness coach fixture checks passed.")
    }
}
