"""Exercise the production Foundation parsers without accessing a personal calendar."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1] / "ios/Runner"
planner = (root / "Planner.swift").read_text()
shortcuts = (root / "EnoShortcuts.swift").read_text()
source = (
    "import Foundation\n"
    + planner[planner.index("struct PlannerChange"):planner.index("@MainActor extension PlannerStore")]
    + shortcuts[shortcuts.index("enum LiveCameraRequest"):shortcuts.index("@available(iOS 18")]
)
checks = """
func check(_ prompt: String, _ action: PlannerChange.Action, _ event: Bool, _ title: String, _ replacement: String? = nil) {
    let result = PlannerChange.parse(prompt)
    precondition(result?.action == action && result?.event == event && result?.title == title && result?.replacement == replacement, prompt)
    precondition(SpokenRequest.imageSource(prompt) == "answer")
}
check("Move my meeting Team sync to tomorrow at 4 pm", .move, true, "Team sync", "tomorrow at 4 pm")
check("Reschedule Team sync to Friday at 2 pm", .move, true, "Team sync", "Friday at 2 pm")
check("Rename my reminder Groceries to Fresh fruit", .rename, false, "Groceries", "Fresh fruit")
check("Delete my reminder to take a picture", .remove, false, "take a picture")
check("Mark my Fresh fruit reminder as done", .complete, false, "Fresh fruit")
check("Cancel my flight to Paris event", .remove, true, "flight to Paris")
precondition(PlannerChange.parse("Remove the background from this photo") == nil)
if let lunch = SpokenRequest.plannerDraft("Add lunch to my calendar tomorrow at noon") {
    precondition(lunch.event && lunch.title == "lunch")
    precondition(lunch.start != nil && lunch.end == lunch.start?.addingTimeInterval(3600))
} else { fatalError("missing lunch draft") }
if let sync = SpokenRequest.plannerDraft("Schedule team sync tomorrow at 3 pm") {
    precondition(sync.event && sync.title == "team sync")
    precondition(sync.start != nil && sync.end == sync.start?.addingTimeInterval(3600))
} else { fatalError("missing sync draft") }
if let standup = SpokenRequest.plannerDraft("Schedule quick standup tomorrow at 10 am") {
    precondition(standup.event && standup.title == "quick standup")
    precondition(standup.start != nil && standup.end == standup.start?.addingTimeInterval(1800))
} else { fatalError("missing standup draft") }
if let custom = SpokenRequest.plannerDraft("Schedule design review tomorrow at 2 pm for 45 minutes") {
    precondition(custom.event && custom.title == "design review")
    precondition(custom.start != nil && custom.end == custom.start?.addingTimeInterval(2700))
} else { fatalError("missing custom duration draft") }
if let ranged = SpokenRequest.plannerDraft("Schedule workshop tomorrow from 2 pm to 4:30 pm") {
    precondition(ranged.event && ranged.title == "workshop")
    precondition(ranged.start != nil && ranged.end == ranged.start?.addingTimeInterval(9000))
} else { fatalError("missing explicit range draft") }
if let noDate = SpokenRequest.plannerDraft("Schedule dentist appointment for 30 minutes") {
    precondition(noDate.event && noDate.start == nil && noDate.duration == 1800)
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    precondition(SpokenRequest.resolveEnd(title: noDate.title, start: base, explicitEnd: noDate.end, duration: noDate.duration) == base.addingTimeInterval(1800))
} else { fatalError("missing dateless duration draft") }
precondition(SpokenRequest.plannerDraft("Remind me to water plants tomorrow at noon")?.event == false)
print("Passed native planner routing checks.")
"""
subprocess.run(["swift", "-"], input=source + checks, text=True, check=True)
