import AppIntents
import EventKit
import EventKitUI
import Flutter
import SwiftUI

enum PlannerError: String, LocalizedError {
    case calendar = "Open Planner in Eno and allow Calendar access."
    case reminders = "Open Planner in Eno and allow Reminders access."
    case destination = "Choose a writable default calendar or reminders list in iPhone Settings."
    case title = "Enter a title between 1 and 250 characters."
    case range = "The end of the event must come after its start."
    var errorDescription: String? { rawValue }
}

@MainActor enum PlannerStore {
    static let store = EKEventStore()

    static func allowed(_ type: EKEntityType) -> Bool {
        let status = EKEventStore.authorizationStatus(for: type)
        if #available(iOS 17, *) { return status == .fullAccess }
        return status == .authorized
    }

    static func connect(_ type: EKEntityType) async throws {
        let granted: Bool
        if #available(iOS 17, *) {
            if type == .event { granted = try await store.requestFullAccessToEvents() }
            else { granted = try await store.requestFullAccessToReminders() }
        } else { granted = try await store.requestAccess(to: type) }
        guard granted else { throw type == .event ? PlannerError.calendar : .reminders }
    }

    static func ensureAccess(_ type: EKEntityType) async throws {
        if allowed(type) { return }
        if EKEventStore.authorizationStatus(for: type) == .notDetermined {
            try await connect(type)
            return
        }
        throw type == .event ? PlannerError.calendar : .reminders
    }

    static func day(_ date: Date) -> DateInterval {
        Calendar.current.dateInterval(of: .day, for: date)!
    }

    static func events(_ date: Date) -> [EKEvent] {
        guard allowed(.event) else { return [] }
        let interval = day(date)
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
        return store.events(matching: predicate).filter { $0.startDate < interval.end && $0.endDate > interval.start }
            .sorted { $0.startDate < $1.startDate }
    }

    static func pending(_ date: Date) async -> [EKReminder] {
        guard allowed(.reminder) else { return [] }
        let interval = day(date)
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: interval.end, calendars: nil)
        let items: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: $0 ?? []) }
        }
        return items.filter {
            guard let due = $0.dueDateComponents?.date ?? $0.dueDateComponents.flatMap(Calendar.current.date(from:)) else { return false }
            return due < interval.end && (due >= interval.start || Calendar.current.isDateInToday(date))
        }.sorted { ($0.dueDateComponents.flatMap(Calendar.current.date(from:)) ?? .distantFuture) < ($1.dueDateComponents.flatMap(Calendar.current.date(from:)) ?? .distantFuture) }
    }

    static func clean(_ title: String) throws -> String {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...250).contains(value.count) else { throw PlannerError.title }
        return value
    }

    static func create(event: Bool, title: String, start: Date, end: Date?) throws {
        let name = try clean(title)
        if event {
            guard allowed(.event) else { throw PlannerError.calendar }
            guard let calendar = store.defaultCalendarForNewEvents, calendar.allowsContentModifications else { throw PlannerError.destination }
            guard let end, end > start else { throw PlannerError.range }
            let item = EKEvent(eventStore: store)
            item.calendar = calendar; item.title = name; item.startDate = start; item.endDate = end
            try store.save(item, span: .thisEvent)
        } else {
            guard allowed(.reminder) else { throw PlannerError.reminders }
            guard let calendar = store.defaultCalendarForNewReminders(), calendar.allowsContentModifications else { throw PlannerError.destination }
            let item = EKReminder(eventStore: store)
            item.calendar = calendar; item.title = name
            item.dueDateComponents = Calendar.current.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: start)
            item.addAlarm(EKAlarm(absoluteDate: start))
            try store.save(item, commit: true)
        }
    }

    nonisolated static func requestedDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let directAgenda = #"(?i)^\s*(?:(?:what(?:'s|’s| is| are) (?:on )?|show (?:me )?|read |list |check )?(?:my |the )?(?:agenda|schedule|calendar|reminders|free (?:time|slots?)|available (?:time|slots?)|conflicts?)(?: (?:for |on )?(?:today|tomorrow))?|what do i have (?:on )?(?:today|tomorrow)|am i free (?:today|tomorrow)|do i have (?:any )?(?:conflicts?|meetings?|events?) (?:today|tomorrow))\s*[?!.]*\s*$"#
        if trimmed.range(of: directAgenda, options: .regularExpression) != nil {
            return Calendar.current.date(byAdding: .day, value: trimmed.lowercased().contains("tomorrow") ? 1 : 0, to: Date())
        }
        // Natural date query for read-only agenda/free-slot/conflict questions (e.g. "What's on my calendar Friday?", "Am I free next Monday?")
        if trimmed.range(of: #"(?i)^\s*(?:what(?:'s|’s| is| are)|am i free|do i have|show|check|any)\b.*\b(?:agenda|schedule|calendar|events?|meetings?|free|available|conflicts?)\b"#, options: .regularExpression) != nil,
           PlannerChange.parse(trimmed) == nil,
           SpokenRequest.plannerDraft(trimmed) == nil,
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let hit = detector.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))?.date {
            return hit
        }
        return nil
    }

    static func summary(_ date: Date) async -> String {
        guard allowed(.event) || allowed(.reminder) else { return "Open Planner in Eno to connect Calendar or Reminders." }
        var lines = [date.formatted(date: .complete, time: .omitted)]
        if allowed(.event) {
            let items = events(date)
            lines.append("\(items.count) events")
            lines += items.prefix(8).map {
                $0.isAllDay
                    ? "All day · \($0.title ?? "Event")"
                    : "\($0.startDate.formatted(date: .omitted, time: .shortened))–\($0.endDate.formatted(date: .omitted, time: .shortened)) · \($0.title ?? "Event")"
            }
            let conflicts = conflictPairs(in: items)
            if !conflicts.isEmpty {
                lines.append("Conflicts: " + conflicts.joined(separator: "; "))
            }
            let openSlots = freeSlotsSummary(on: date, events: items)
            if !openSlots.isEmpty {
                lines.append("Available windows: " + openSlots)
            }
        }
        if allowed(.reminder) {
            let items = await pending(date)
            lines.append("\(items.count) due reminders" + (Calendar.current.isDateInToday(date) ? " (including overdue)" : ""))
            lines += items.prefix(8).map { $0.title ?? "Reminder" }
        }
        return lines.joined(separator: "\n")
    }
}


// The same local conversation is used by Ask ENO and the Flutter chat.
struct PlannerChange {
    enum Action { case remove, rename, move, complete, edit }
    let action: Action
    let event: Bool
    let title: String
    let replacement: String?

    static func parse(_ text: String) -> Self? {
        let pattern = #"(?i)^\s*(?:(?:please|can you|could you)\s+)*(delete|cancel|remove|rename|move|reschedule|postpone|update|edit|change|complete|finish|mark)\s+(.+?)\s*[.!?]*$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let verbRange = Range(match.range(at: 1), in: text),
              let bodyRange = Range(match.range(at: 2), in: text) else { return nil }
        let verb = text[verbRange].lowercased()
        let body = String(text[bodyRange])
        let split = ["delete", "cancel", "remove", "mark", "finish", "complete"].contains(verb) ? nil : body.range(of: #"(?i)\s+to\s+"#, options: [.regularExpression, .backwards])
        let target = split.map { String(body[..<$0.lowerBound]) } ?? body
        let entity = #"(?i)\b(reminder|calendar event|event|meeting|appointment|call)\b"#
        let kind = target.range(of: entity, options: .regularExpression)
        guard kind != nil || verb == "reschedule" else { return nil }
        let event = kind.map { target[$0].lowercased() != "reminder" } ?? true
        var title = kind.map { target.replacingCharacters(in: $0, with: "") } ?? target
        title = title.replacingOccurrences(of: #"(?i)^\s*(?:(?:my|the|a|an|called|named|titled|to|for)\s+)+"#, with: "", options: .regularExpression)
        title = title.replacingOccurrences(of: #"(?i)\s+(?:as )?(?:done|complete|completed)$"#, with: "", options: .regularExpression)
        let replacement = split.map { String(body[$0.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”"))) }
        let action: Action
        switch verb {
        case "delete", "cancel", "remove": action = .remove
        case "rename": action = .rename
        case "move", "reschedule", "postpone": action = .move
        case "complete", "finish", "mark": action = .complete
        default: action = .edit
        }
        return Self(action: action, event: event, title: title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”"))), replacement: replacement)
    }
}

@MainActor extension PlannerStore {
    static func findExactDuplicateEvent(title: String, start: Date, end: Date) -> EKEvent? {
        guard allowed(.event) else { return nil }
        let predicate = store.predicateForEvents(
            withStart: start.addingTimeInterval(-60),
            end: end.addingTimeInterval(60),
            calendars: nil
        )
        let normTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.events(matching: predicate).first { ev in
            guard let evTitle = ev.title?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return evTitle.localizedCaseInsensitiveCompare(normTitle) == .orderedSame &&
                abs(ev.startDate.timeIntervalSince(start)) < 60 &&
                abs(ev.endDate.timeIntervalSince(end)) < 60
        }
    }

    static func overlappingEvents(start: Date, end: Date, excludingIdentifier: String? = nil) -> [EKEvent] {
        guard allowed(.event), end > start else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { ev in
                !ev.isAllDay &&
                ev.startDate < end &&
                ev.endDate > start &&
                ev.calendarItemIdentifier != excludingIdentifier
            }
            .sorted { $0.startDate < $1.startDate }
    }

    static func conflictPairs(in events: [EKEvent]) -> [String] {
        let timed = events.filter { !$0.isAllDay }
        guard timed.count >= 2 else { return [] }
        var pairs: [String] = []
        for i in 0..<timed.count {
            for j in (i + 1)..<timed.count {
                if timed[j].startDate < timed[i].endDate {
                    let a = timed[i].title ?? "Event"
                    let b = timed[j].title ?? "Event"
                    let overlapStart = max(timed[i].startDate, timed[j].startDate).formatted(date: .omitted, time: .shortened)
                    let overlapEnd = min(timed[i].endDate, timed[j].endDate).formatted(date: .omitted, time: .shortened)
                    pairs.append("‘\(a)’ overlaps ‘\(b)’ (\(overlapStart)–\(overlapEnd))")
                }
            }
        }
        return Array(pairs.prefix(4))
    }

    static func freeSlots(on date: Date, events: [EKEvent], startHour: Int = 8, endHour: Int = 22, minMinutes: Int = 30) -> [DateInterval] {
        guard allowed(.event) else { return [] }
        let cal = Calendar.current
        guard var windowStart = cal.date(bySettingHour: startHour, minute: 0, second: 0, of: date),
              let windowEnd = cal.date(bySettingHour: endHour, minute: 0, second: 0, of: date) else { return [] }
        if cal.isDateInToday(date) {
            let now = Date()
            let rounded = Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 900.0) * 900.0)
            if rounded > windowStart { windowStart = rounded }
        }
        guard windowEnd > windowStart else { return [] }
        let busyRaw: [(Date, Date)] = events
            .filter { !$0.isAllDay && $0.endDate > windowStart && $0.startDate < windowEnd }
            .map { (max(windowStart, $0.startDate), min(windowEnd, $0.endDate)) }
            .sorted { $0.0 < $1.0 }
        var merged: [(Date, Date)] = []
        for seg in busyRaw {
            if let last = merged.last, seg.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, seg.1)
            } else {
                merged.append(seg)
            }
        }
        let minSec = TimeInterval(minMinutes * 60)
        var slots: [DateInterval] = []
        var cursor = windowStart
        for seg in merged {
            if seg.0.timeIntervalSince(cursor) >= minSec {
                slots.append(DateInterval(start: cursor, end: seg.0))
            }
            cursor = max(cursor, seg.1)
        }
        if windowEnd.timeIntervalSince(cursor) >= minSec {
            slots.append(DateInterval(start: cursor, end: windowEnd))
        }
        return slots
    }

    static func freeSlotsSummary(on date: Date, events: [EKEvent]) -> String {
        let slots = freeSlots(on: date, events: events)
        guard !slots.isEmpty else { return "no open 30+ min blocks between 8:00 AM and 10:00 PM" }
        return slots.prefix(5).map { s in
            let mins = Int((s.duration / 60.0).rounded())
            return "\(s.start.formatted(date: .omitted, time: .shortened))–\(s.end.formatted(date: .omitted, time: .shortened)) (\(mins) min)"
        }.joined(separator: ", ")
    }

    nonisolated static func parseFlexibleDate(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let isoFull = ISO8601DateFormatter()
        isoFull.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFull.date(from: raw) { return d }
        let isoStd = ISO8601DateFormatter()
        isoStd.formatOptions = [.withInternetDateTime]
        if let d = isoStd.date(from: raw) { return d }
        let fmts = ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        for f in fmts {
            df.dateFormat = f
            if let d = df.date(from: raw) { return d }
        }
        return nil
    }

    static func multiDaySnapshot(_ query: String = "") async -> [String: Any] {
        if !allowed(.event) && EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            try? await connect(.event)
        }
        if !allowed(.reminder) && EKEventStore.authorizationStatus(for: .reminder) == .notDetermined && query.lowercased().contains("remind") {
            try? await connect(.reminder)
        }
        guard allowed(.event) || allowed(.reminder) else {
            return [
                "authorized": false,
                "summary": "Calendar and Reminders access are not enabled in ENO AI. Tap the calendar Planner icon at the top of ENO AI (or open iPhone Settings → Privacy & Security → Calendars → ENO AI) and allow Full Access."
            ]
        }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let startOffset = query.lowercased().contains("yesterday") ? -1 : 0
        var sections: [String] = []
        if allowed(.event) {
            var dayLines: [String] = []
            for offset in startOffset...6 {
                guard let dayDate = cal.date(byAdding: .day, value: offset, to: todayStart) else { continue }
                let items = events(dayDate)
                let header = dayDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
                if items.isEmpty {
                    if offset <= 2 {
                        dayLines.append("\(header): no events (open: \(freeSlotsSummary(on: dayDate, events: items)))")
                    }
                } else {
                    let evText = items.prefix(12).map { ev in
                        let span = ev.isAllDay
                            ? "All day"
                            : "\(ev.startDate.formatted(date: .omitted, time: .shortened))–\(ev.endDate.formatted(date: .omitted, time: .shortened))"
                        return "\(span) ‘\(ev.title ?? "Event")’ (\(ev.calendar.title))"
                    }.joined(separator: "; ")
                    var suffix = ""
                    if offset <= 2 {
                        let conflicts = conflictPairs(in: items)
                        if !conflicts.isEmpty {
                            suffix += " | Conflicts: " + conflicts.joined(separator: ", ")
                        }
                        suffix += " | Free slots: " + freeSlotsSummary(on: dayDate, events: items)
                    }
                    dayLines.append("\(header): \(evText)\(suffix)")
                }
            }
            sections.append("Calendar (7-day window):\n" + (dayLines.isEmpty ? "No upcoming events in the next 7 days." : dayLines.joined(separator: "\n")))
        } else {
            sections.append("Calendar: access not enabled.")
        }
        if allowed(.reminder) {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            let reminders: [EKReminder] = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { continuation.resume(returning: $0 ?? []) }
            }
            if reminders.isEmpty {
                sections.append("Incomplete reminders: none.")
            } else {
                let remText = reminders.prefix(12).map { r in
                    let due = r.dueDateComponents.flatMap(cal.date(from:)).map { " (due \($0.formatted(date: .abbreviated, time: .shortened)))" } ?? ""
                    return "‘\(r.title ?? "Reminder")’\(due)"
                }.joined(separator: "; ")
                sections.append("Incomplete reminders: \(remText)")
            }
        }
        return ["authorized": true, "summary": sections.joined(separator: "\n\n")]
    }

    static func executeStructured(
        _ jsonInput: String,
        ask: (String) async throws -> String,
        askDate: (String) async throws -> Date,
        confirm: (String) async throws -> Void
    ) async throws -> [String: Any] {
        guard let data = jsonInput.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let reply = try await manage(jsonInput, ask: ask, askDate: askDate, confirm: confirm)
            return ["authorized": true, "summary": reply]
        }
        let actionRaw = (obj["action"] as? String ?? "").lowercased()
        let rawQuery = (obj["raw_query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var extractedTitle = (obj["title"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”'‘’")))
        let newTitle = (obj["new_title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”'‘’")))
        let durationMins = (obj["duration_minutes"] as? NSNumber)?.doubleValue

        if actionRaw == "read" {
            if let specific = parseFlexibleDate(obj["date"] as? String) {
                if !allowed(.event) && EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                    try? await connect(.event)
                }
                guard allowed(.event) || allowed(.reminder) else {
                    return await multiDaySnapshot(rawQuery)
                }
                let daySummary = await summary(specific)
                return ["authorized": true, "summary": daySummary]
            }
            return await multiDaySnapshot(rawQuery)
        }

        // Detect natural dates/ranges directly on iPhone from rawQuery first (100% accurate for "10 p.m. to 11 p.m.", "tomorrow at 3:30pm", etc.)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let hits = rawQuery.isEmpty ? [] : (detector?.matches(in: rawQuery, range: NSRange(rawQuery.startIndex..., in: rawQuery)) ?? [])
        let detectedStart = hits.first?.date
        let detectedEnd: Date? = {
            if hits.count >= 2, let second = hits.dropFirst().first?.date { return second }
            if let first = hits.first, first.duration > 0, let d = first.date { return d.addingTimeInterval(first.duration) }
            return nil
        }()
        let spokenDuration = rawQuery.isEmpty ? nil : SpokenRequest.parseDuration(rawQuery)?.seconds

        if actionRaw == "create_event" || actionRaw == "create_reminder" {
            let isEvent = actionRaw == "create_event"
            try await ensureAccess(isEvent ? .event : .reminder)
            if extractedTitle.isEmpty, !rawQuery.isEmpty, let fallbackDraft = SpokenRequest.plannerDraft(rawQuery) {
                extractedTitle = fallbackDraft.title
            }
            if extractedTitle.isEmpty {
                extractedTitle = try await ask("What’s the title?")
            }
            let title = try clean(extractedTitle)
            var start = detectedStart ?? parseFlexibleDate(obj["start"] as? String) ?? parseFlexibleDate(obj["due"] as? String)
            if start == nil {
                start = try await askDate("On what date and at what time?")
            }
            guard let start else { throw PlannerError.range }
            let durationSec = spokenDuration ?? (durationMins != nil && durationMins! > 0 ? durationMins! * 60.0 : nil)
            let explicitEnd = detectedEnd ?? parseFlexibleDate(obj["end"] as? String)
            let end = isEvent ? SpokenRequest.resolveEnd(title: title, start: start, explicitEnd: explicitEnd, duration: durationSec) : nil
            if isEvent, let end, end <= start { throw PlannerError.range }
            let when = start.formatted(date: .abbreviated, time: .shortened) + (isEvent ? (end.map { " – " + $0.formatted(date: .omitted, time: .shortened) } ?? "") : "")
            if isEvent, let end, findExactDuplicateEvent(title: title, start: start, end: end) != nil {
                return ["authorized": true, "summary": "‘\(title)’ is already on your calendar for \(when) (duplicate skipped)."]
            }
            let conflicts = (isEvent && end != nil) ? overlappingEvents(start: start, end: end!) : []
            let conflictSummary = conflicts.isEmpty
                ? ""
                : " Conflicts with: " + conflicts.prefix(3).map { "‘\($0.title ?? "Event")’ (\($0.startDate.formatted(date: .omitted, time: .shortened))–\($0.endDate.formatted(date: .omitted, time: .shortened)))" }.joined(separator: ", ") + "."
            try await confirm("Save \(isEvent ? "event" : "reminder") ‘\(title)’ for \(when)?\(conflictSummary)")
            try create(event: isEvent, title: title, start: start, end: end)
            return ["authorized": true, "summary": "Saved \(isEvent ? "calendar event" : "reminder") ‘\(title)’ for \(when).\(conflictSummary)"]
        }

        let isReminderOp = actionRaw.contains("reminder") || actionRaw == "complete_reminder"
        let isEvent = !isReminderOp
        try await ensureAccess(isEvent ? .event : .reminder)

        let mappedAction: PlannerChange.Action? = {
            switch actionRaw {
            case "delete_event", "delete_reminder", "remove": return .remove
            case "rename_event", "rename_reminder", "rename": return .rename
            case "move_event", "move_reminder", "move", "reschedule": return .move
            case "complete_reminder", "complete": return .complete
            default: return nil
            }
        }()

        if let mappedAction {
            var replacement: String? = nil
            if mappedAction == .rename {
                replacement = newTitle
            } else if mappedAction == .move {
                if let d = detectedStart ?? parseFlexibleDate(obj["new_start"] as? String) ?? parseFlexibleDate(obj["start"] as? String) {
                    replacement = d.formatted(date: .numeric, time: .shortened)
                }
            }
            let change = PlannerChange(action: mappedAction, event: isEvent, title: extractedTitle, replacement: replacement)
            let reply = try await apply(change, ask: ask, askDate: askDate, confirm: confirm)
            return ["authorized": true, "summary": reply]
        }

        if !rawQuery.isEmpty {
            let reply = try await manage(rawQuery, ask: ask, askDate: askDate, confirm: confirm)
            return ["authorized": true, "summary": reply]
        }
        return ["authorized": true, "summary": "Could not determine the requested calendar change. Specify the event title and date/time."]
    }

    static func manage(_ input: String, ask: (String) async throws -> String,
                       askDate: (String) async throws -> Date,
                       confirm: (String) async throws -> Void) async throws -> String {
        if let day = requestedDate(input) { return await summary(day) }
        if let change = PlannerChange.parse(input) {
            return try await apply(change, ask: ask, askDate: askDate, confirm: confirm)
        }
        guard let draft = SpokenRequest.plannerDraft(input) else {
            return "Try ‘Add an event’, ‘Move my reminder’, or ‘Delete my meeting’ with its title."
        }
        try await ensureAccess(draft.event ? .event : .reminder)
        var title = draft.title
        if title.isEmpty { title = try await ask("What’s the title?") }
        title = try clean(title)
        var start = draft.start
        if start == nil { start = try await askDate("On what date and at what time?") }
        guard let start else { throw PlannerError.range }
        let end = draft.event ? SpokenRequest.resolveEnd(title: title, start: start, explicitEnd: draft.end, duration: draft.duration) : nil
        if draft.event, let end, end <= start { throw PlannerError.range }
        let when = start.formatted() + (draft.event ? end.map { " – " + $0.formatted() } ?? "" : "")
        if draft.event, let end, findExactDuplicateEvent(title: title, start: start, end: end) != nil {
            return "‘\(title)’ is already on your calendar for \(when) (duplicate skipped)."
        }
        let conflicts = (draft.event && end != nil) ? overlappingEvents(start: start, end: end!) : []
        let conflictSummary = conflicts.isEmpty
            ? ""
            : " Note: overlaps with " + conflicts.prefix(3).map { "‘\($0.title ?? "Event")’ (\($0.startDate.formatted(date: .omitted, time: .shortened))–\($0.endDate.formatted(date: .omitted, time: .shortened)))" }.joined(separator: ", ") + "."
        try await confirm("Save \(draft.event ? "event" : "reminder") ‘\(title)’ for \(when)?\(conflictSummary)")
        try create(event: draft.event, title: title, start: start, end: end)
        return "Saved ‘\(title)’ for \(when).\(conflictSummary)"
    }

    private static func apply(_ change: PlannerChange, ask: (String) async throws -> String,
                              askDate: (String) async throws -> Date,
                              confirm: (String) async throws -> Void) async throws -> String {
        try await ensureAccess(change.event ? .event : .reminder)
        var title = change.title
        if title.isEmpty { title = try await ask("What’s the current title?") }
        title = try clean(title)
        let items: [EKCalendarItem]
        if change.event {
            let cal = Calendar.current
            let now = Date()
            let predicate = store.predicateForEvents(withStart: cal.date(byAdding: .year, value: -1, to: now)!,
                end: cal.date(byAdding: .year, value: 1, to: now)!, calendars: nil)
            items = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        } else {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            let reminders: [EKReminder] = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { continuation.resume(returning: $0 ?? []) }
            }
            items = reminders
        }
        let exact = items.filter { $0.title?.localizedCaseInsensitiveCompare(title) == .orderedSame }
        let matches = exact.isEmpty ? items.filter { $0.title?.localizedCaseInsensitiveContains(title) == true } : exact
        guard !matches.isEmpty else { return change.event ? "I couldn’t find ‘\(title)’ within a year of today." : "I couldn’t find an incomplete reminder matching ‘\(title)’." }
        func label(_ item: EKCalendarItem) -> String {
            let date = (item as? EKEvent)?.startDate ?? (item as? EKReminder)?.dueDateComponents.flatMap(Calendar.current.date(from:))
            return "‘\(item.title ?? "")’" + (date.map { " on " + $0.formatted() } ?? "") + " in " + item.calendar.title
        }
        var item = matches[0]
        if matches.count > 1 {
            guard matches.count <= 12 else { return "I found \(matches.count) matches. Use Planner to choose the exact entry." }
            let menu = matches.enumerated().map { "\($0.offset + 1). \(label($0.element))" }.joined(separator: "\n")
            let choice = try await ask("Which number?\n\(menu)")
            guard let number = Int(choice.trimmingCharacters(in: .whitespacesAndNewlines)), (1...matches.count).contains(number) else { return "No item selected." }
            item = matches[number - 1]
        }
        guard item.calendar.allowsContentModifications else { return "That calendar or list is read-only." }
        if item is EKReminder && item.hasRecurrenceRules { return "Open Apple Reminders to change this repeating reminder." }
        let itemTitle = item.title ?? title
        let version = item.lastModifiedDate
        let original = label(item)
        let newValue = change.replacement
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let parsed = newValue.flatMap { detector.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0))?.date }
        var action = change.action
        if action == .edit {
            if newValue != nil { action = parsed == nil ? .rename : .move }
            else {
                let answer = try await ask("Change the title or the time?").lowercased()
                if answer.contains("title") || answer.contains("name") { action = .rename }
                else if answer.contains("time") || answer.contains("date") { action = .move }
                else { return "No change made." }
            }
        }
        var name: String?
        var date: Date?
        let operation: String
        switch action {
        case .rename:
            if let newValue { name = try clean(newValue) } else { name = try clean(await ask("What’s the new title?")) }
            operation = "Rename \(original) to ‘\(name!)’"
        case .move:
            if let parsed { date = parsed } else { date = try await askDate("What is the new date and time?") }
            if let event = item as? EKEvent {
                if event.isAllDay { return "Open Planner to move this all-day event." }
                let duration = event.endDate.timeIntervalSince(event.startDate)
                let newEnd = date!.addingTimeInterval(duration)
                let conflicts = overlappingEvents(start: date!, end: newEnd, excludingIdentifier: event.calendarItemIdentifier)
                let conflictNote = conflicts.isEmpty
                    ? ""
                    : " (conflicts with " + conflicts.prefix(2).map { "‘\($0.title ?? "Event")’" }.joined(separator: ", ") + ")"
                operation = "Move \(original) to \(date!.formatted())\(conflictNote)"
            } else {
                operation = "Move \(original) to \(date!.formatted())"
            }
        case .remove: operation = "Delete \(original)"
        case .complete:
            guard item is EKReminder else { return "Only reminders can be marked complete." }
            operation = "Complete \(original)"
        case .edit: return "No change made."
        }
        try await confirm(operation + (item is EKEvent && item.hasRecurrenceRules ? " (this occurrence only)?" : "?"))
        guard item.refresh(), item.lastModifiedDate == version, label(item) == original, item.calendar.allowsContentModifications else { return "This entry changed. Ask again to see the latest version." }
        do {
            if let event = item as? EKEvent {
                if action == .remove { try store.remove(event, span: .thisEvent) }
                else {
                    if let name { event.title = name }
                    if let date {
                        let duration = event.endDate.timeIntervalSince(event.startDate)
                        event.startDate = date; event.endDate = date.addingTimeInterval(duration)
                    }
                    try store.save(event, span: .thisEvent)
                }
            } else if let reminder = item as? EKReminder {
                if action == .remove { try store.remove(reminder, commit: true) }
                else {
                    if let name { reminder.title = name }
                    if let date {
                        let old = reminder.dueDateComponents.flatMap(Calendar.current.date(from:))
                        for alarm in reminder.alarms ?? [] {
                            if let old, let absolute = alarm.absoluteDate {
                                alarm.absoluteDate = date.addingTimeInterval(absolute.timeIntervalSince(old))
                            }
                        }
                        reminder.dueDateComponents = Calendar.current.dateComponents([.calendar,.timeZone,.year,.month,.day,.hour,.minute], from: date)
                    }
                    if action == .complete { reminder.isCompleted = true }
                    try store.save(reminder, commit: true)
                }
            }
        } catch { _ = item.refresh(); throw error }
        switch action {
        case .remove: return "Deleted ‘\(itemTitle)’."
        case .complete: return "Completed ‘\(itemTitle)’."
        case .rename: return "Renamed ‘\(itemTitle)’ to ‘\(name!)’."
        case .move: return "Moved ‘\(itemTitle)’ to \(date!.formatted())."
        case .edit: return "No change made."
        }
    }
}

@available(iOS 18, *)
enum PlannerAction: String, AppEnum {
    case agenda, event, reminder
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Planner action"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.agenda: "Show agenda", .event: "Add calendar event", .reminder: "Set a reminder"]
}

@available(iOS 18, *)
struct EnoPlanner: AppIntent {
    static var title: LocalizedStringResource = "Eno Planner"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Action", requestValueDialog: "Show your agenda, add an event, or set a reminder?")
    var action: PlannerAction
    @Parameter(title: "Title") var name: String?
    @Parameter(title: "Date and time") var start: Date?
    @Parameter(title: "End time") var end: Date?

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        if action == .agenda {
            let summary = await PlannerStore.summary(start ?? Date())
            return .result(value: summary, dialog: "\(summary)")
        }
        let event = action == .event
        guard PlannerStore.allowed(event ? .event : .reminder) else { throw event ? PlannerError.calendar : .reminders }
        let raw: String
        if let name { raw = name } else { raw = try await $name.requestValue("What’s the title?") }
        let title = try PlannerStore.clean(raw)
        let date: Date
        if let start { date = start } else { date = try await $start.requestValue("On what date and at what time?") }
        var finish: Date?
        if event {
            finish = SpokenRequest.resolveEnd(title: title, start: date, explicitEnd: end, duration: nil)
            guard let finish, finish > date else { throw PlannerError.range }
        }
        let detail = date.formatted(date: .abbreviated, time: .shortened) + (finish.map { " – " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
        let prompt = "Save \(event ? "calendar event" : "reminder") ‘\(title)’ for \(detail)?"
        try await requestConfirmation(result: .result(dialog: "\(prompt)"))
        try PlannerStore.create(event: event, title: title, start: date, end: finish)
        let reply = "Saved ‘\(title)’ for \(detail)."
        return .result(value: reply, dialog: "\(reply)")
    }
}

private struct EventEditor: UIViewControllerRepresentable {
    let event: EKEvent?
    let date: Date
    let done: () -> Void
    func makeCoordinator() -> Delegate { Delegate(done) }
    final class Delegate: NSObject, EKEventEditViewDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) { done() }
    }
    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let editor = EKEventEditViewController()
        let store = PlannerStore.store
        editor.eventStore = store
        if let event { editor.event = event }
        else {
            let item = EKEvent(eventStore: store)
            item.calendar = store.defaultCalendarForNewEvents
            item.startDate = date; item.endDate = date.addingTimeInterval(3600)
            editor.event = item
        }
        editor.editViewDelegate = context.coordinator
        return editor
    }
    func updateUIViewController(_ uiViewController: EKEventEditViewController, context: Context) {}
}

private struct PlannerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var date = Date()
    @State private var events: [EKEvent] = []
    @State private var reminders: [EKReminder] = []
    @State private var revision = 0
    @State private var issue = ""
    @State private var editing: EKEvent?
    @State private var eventSheet = false
    @State private var reminderSheet = false
    @State private var name = ""
    @State private var due = Date()

    private func connect(_ type: EKEntityType) {
        Task { do { try await PlannerStore.connect(type); issue = "" }
            catch { issue = "Check Eno’s access in iPhone Settings → Privacy & Security." }
            revision += 1
        }
    }

    var body: some View {
        NavigationView {
            List {
                DatePicker("Agenda", selection: $date, displayedComponents: .date)
                    .onChange(of: date) { _ in revision += 1 }
                Section("Calendar") {
                    if PlannerStore.allowed(.event) {
                        if events.isEmpty { Text("No events for this day.").foregroundColor(.secondary) }
                        ForEach(events, id: \.objectIDForPlanner) { item in
                            Button { editing = item; eventSheet = true } label: {
                                VStack(alignment: .leading) { Text(item.title ?? "Event"); Text(item.isAllDay ? "All day" : item.startDate.formatted(date: .abbreviated, time: .shortened)).font(.caption) }
                            }
                        }
                        Button("Add calendar event") { editing = nil; eventSheet = true }
                    } else { Button("Connect Calendar") { connect(.event) } }
                }
                Section(Calendar.current.isDateInToday(date) ? "Due and overdue reminders" : "Reminders due") {
                    if PlannerStore.allowed(.reminder) {
                        if reminders.isEmpty { Text("No reminders due.").foregroundColor(.secondary) }
                        ForEach(reminders, id: \.calendarItemIdentifier) { item in
                            Button { do { item.isCompleted = true; try PlannerStore.store.save(item, commit: true); revision += 1 }
                                catch { item.isCompleted = false; issue = "Couldn’t complete this reminder." }
                            } label: {
                                HStack { Image(systemName: "circle"); VStack(alignment: .leading) {
                                    Text(item.title ?? "Reminder")
                                    if let due = item.dueDateComponents.flatMap(Calendar.current.date(from:)) {
                                        Text(due.formatted(date: .abbreviated, time: item.dueDateComponents?.hour == nil ? .omitted : .shortened)).font(.caption)
                                    }
                                } }
                            }.accessibilityHint("Mark completed")
                        }
                        Button("Add reminder") { name = ""; due = proposedStart; reminderSheet = true }
                    } else { Button("Connect Reminders") { connect(.reminder) } }
                }
                if !issue.isEmpty { Text(issue) }
            }
            .navigationTitle("Planner")
            .toolbar { Button("Done") { dismiss() } }
            .task(id: revision) {
                let day = date
                events = PlannerStore.events(day)
                reminders = []
                let items = await PlannerStore.pending(day)
                if !Task.isCancelled { reminders = items }
            }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in revision += 1 }
            .onChange(of: phase) { if $0 == .active { revision += 1 } }
            .sheet(isPresented: $eventSheet, onDismiss: { revision += 1 }) {
                EventEditor(event: editing, date: proposedStart) { eventSheet = false }
            }
            .sheet(isPresented: $reminderSheet) {
                NavigationView { Form {
                    TextField("Reminder title", text: $name)
                    DatePicker("Due", selection: $due)
                    Button("Save reminder") {
                        do {
                            try PlannerStore.create(event: false, title: name, start: due, end: nil)
                            reminderSheet = false; revision += 1
                        } catch { issue = error.localizedDescription; reminderSheet = false }
                    }.disabled((try? PlannerStore.clean(name)) == nil)
                }.navigationTitle("New reminder").toolbar { Button("Cancel") { reminderSheet = false } } }
            }
        }.navigationViewStyle(.stack)
    }

    private var proposedStart: Date {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return Date().addingTimeInterval(3600) }
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
    }
}

private extension EKEvent {
    var objectIDForPlanner: ObjectIdentifier { ObjectIdentifier(self) }
}

@MainActor enum PlannerBridge {
    private static func prompt(_ title: String, date: Bool = false, confirmation: Bool = false) async throws -> (String, Date) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        guard var presenter = scene?.windows.first(where: \.isKeyWindow)?.rootViewController else { throw CancellationError() }
        if let previous = presenter.presentedViewController, previous is UIAlertController,
           let transition = previous.transitionCoordinator {
            await withCheckedContinuation { continuation in
                let registered = transition.animate(alongsideTransition: nil) { _ in continuation.resume() }
                if !registered { continuation.resume() }
            }
        }
        while let next = presenter.presentedViewController { presenter = next }
        return try await withCheckedThrowingContinuation { continuation in
            let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
            let picker = UIDatePicker()
            if date {
                picker.preferredDatePickerStyle = .wheels
                // Use the standard text field input view so the picker works in compact layouts.
                alert.addTextField { field in
                    field.placeholder = "Select date and time"
                    field.inputView = picker
                    field.text = picker.date.formatted()
                    picker.addAction(UIAction { [weak field, weak picker] _ in field?.text = picker?.date.formatted() }, for: .valueChanged)
                }
            } else if !confirmation { alert.addTextField() }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(throwing: CancellationError()) })
            alert.addAction(UIAlertAction(title: confirmation ? "Confirm" : "Continue", style: .default) { _ in
                continuation.resume(returning: (alert.textFields?.first?.text ?? "", picker.date))
            })
            presenter.present(alert, animated: true)
        }
    }

    static func attach(_ messenger: FlutterBinaryMessenger) {
        FlutterMethodChannel(name: "local.eno/planner", binaryMessenger: messenger).setMethodCallHandler { call, result in
            if call.method == "summary", let text = call.arguments as? String, let day = PlannerStore.requestedDate(text) {
                Task { result(await PlannerStore.summary(day)) }
                return
            }
            if call.method == "snapshot" {
                let query = call.arguments as? String ?? ""
                Task { @MainActor in result(await PlannerStore.multiDaySnapshot(query)) }
                return
            }
            if call.method == "manageWithStatus", let text = call.arguments as? String {
                Task { @MainActor in
                    do {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("{") {
                            let res = try await PlannerStore.executeStructured(
                                trimmed,
                                ask: { try await prompt($0).0 },
                                askDate: { try await prompt($0, date: true).1 },
                                confirm: { _ = try await prompt($0, confirmation: true) }
                            )
                            result(res)
                        } else {
                            if !PlannerStore.allowed(.event) && EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                                try? await PlannerStore.connect(.event)
                            }
                            let reply = try await PlannerStore.manage(
                                trimmed,
                                ask: { try await prompt($0).0 },
                                askDate: { try await prompt($0, date: true).1 },
                                confirm: { _ = try await prompt($0, confirmation: true) }
                            )
                            let authOk = PlannerStore.allowed(.event) || PlannerStore.allowed(.reminder)
                            result(["authorized": authOk, "summary": reply])
                        }
                    } catch is CancellationError {
                        result(["authorized": true, "summary": "Cancelled on iPhone — the user declined or dismissed the confirmation dialog, so no calendar changes were saved."])
                    } catch let pe as PlannerError {
                        result(["authorized": false, "summary": pe.localizedDescription])
                    } catch {
                        result(["authorized": false, "summary": error.localizedDescription])
                    }
                }
                return
            }
            if call.method == "manage", let text = call.arguments as? String {
                Task { @MainActor in
                    do {
                        let reply = try await PlannerStore.manage(text, ask: { try await prompt($0).0 },
                            askDate: { try await prompt($0, date: true).1 },
                            confirm: { _ = try await prompt($0, confirmation: true) })
                        result(reply)
                    } catch is CancellationError { result("Cancelled.") }
                    catch { result(error.localizedDescription) }
                }
                return
            }
            guard call.method == "open" else { result(FlutterMethodNotImplemented); return }
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            guard var presenter = scene?.windows.first(where: \.isKeyWindow)?.rootViewController else { result(FlutterError(code: "inactive", message: "Open Eno to use Planner.", details: nil)); return }
            while let next = presenter.presentedViewController { presenter = next }
            presenter.present(UIHostingController(rootView: PlannerView()), animated: true)
            result(nil)
        }
    }
}
