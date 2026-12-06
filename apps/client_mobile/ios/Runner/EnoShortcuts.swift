import AppIntents
import AVFoundation
import SwiftUI
import UIKit
import Flutter
import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

enum PhotoJpeg {
    static func encode(_ raw: Data, maxDimension: CGFloat = 768, quality: CGFloat = 0.7) -> Data? {
        guard !raw.isEmpty, raw.count <= 48 << 20 else { return nil }
        return autoreleasepool {
            guard let image = UIImage(data: raw) else { return nil }
            let size = image.size
            guard size.width > 0, size.height > 0 else { return nil }
            let scale = min(1.0, maxDimension / max(size.width, size.height))
            let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let rendered = UIGraphicsImageRenderer(size: target, format: format).image { ctx in
                UIColor.black.setFill()
                ctx.fill(CGRect(origin: .zero, size: target))
                image.draw(in: CGRect(origin: .zero, size: target))
            }
            return rendered.jpegData(compressionQuality: quality)
        }
    }
}

enum LiveCameraRequest {
    static func matches(_ text: String) -> Bool {
        let abstract = #"(?i)\blook at (?:my|our|this|the) (?:schedule|calendar|agenda|reminders?|steps?|workouts?|health|code|account|messages?|question|conversation)\b"#
        if text.range(of: abstract, options: .regularExpression) != nil { return false }
        let pattern = #"(?i)\b(look at (my|this|me|our|the (?:meal|food|dish|plate|photo|picture|sign|label|screen|chart|graph|error(?: message)?|receipt|menu|page|document))|take a look at|(?:can you |could you |please )?see (this|my|me|what)|check my (?:meal|food|plate|dish|outfit)|is this (?:meal|food|dish|plate) healthy|what am i (holding|wearing|looking at|showing)|what('?s| is) this(?:\s+(?:object|thing|in my hand))?(?=[?.! ]*$)|(?:can you |could you |please )?read this(?:\s+(?:label|sign|text|receipt|menu|screen|error(?: message)?|page|note))?(?=[?.! ]*$)|(?:explain|summarize|analyze|analyse) this (?:chart|graph|diagram|slide|table|label|sign|screen|error(?: message)?|receipt)|show you (my|this)|open (the |your )?camera|take a (photo|picture))\b"#
        return text.replacingOccurrences(of: "’", with: "'").range(of: pattern, options: .regularExpression) != nil
    }
}

enum SpokenRequest {
    static func readOnly(_ text: String) -> Bool {
        text.range(of: #"(?i)^\s*(?:eno[, ]+)?(?:(?:can you|could you|please)\s+)*(?:(?:read|transcribe) (?:this|my|the)(?: (?:sign|label|text|receipt|menu|page|note|screen))?|what does this (?:sign|label|text|note) say)\s*[?.!]*\s*$"#, options: .regularExpression) != nil
    }

    static func imageSource(_ text: String) -> String {
        if PlannerChange.parse(text) != nil || plannerDraft(text) != nil { return "answer" }
        let library = #"(?i)\b(?:saved (?:photo|picture|image)|(?:photo|picture|image) (?:from|in) (?:my |the )?(?:library|gallery|photos|camera roll)|(?:select|choose|pick) (?:a |an )?(?:photo|image|picture))\b"#
        if text.range(of: library, options: .regularExpression) != nil { return "library" }
        if readOnly(text) || LiveCameraRequest.matches(text) || text.range(of: #"(?i)\b(?:what(?:’s|'s| is) in front of me|what am i looking at|show you (?:this|my)|use (?:the |my )?camera|what do you see|how(?:’s|'s| is| does) my (?:meal|outfit|food)|does this look (?:ok|okay|right)|describe this (?:object|picture)|what am i showing)\b"#, options: .regularExpression) != nil { return "camera" }
        return "answer"
    }

    static func parseDuration(_ text: String) -> (seconds: TimeInterval, stripped: String)? {
        let compound = #"(?i)\bfor\s+(?:an?|one|1)\s*(?:hour|hr)s?\s+(?:and\s+)?(?:(?:a\s+)?half|30\s*(?:minute|min)s?)\b"#
        if let range = text.range(of: compound, options: .regularExpression) {
            var copy = text; copy.removeSubrange(range)
            return (5400, copy)
        }
        let hm = #"(?i)\bfor\s+(\d+)\s*(?:hour|hr)s?\s*(?:and\s*)?(\d+)\s*(?:minute|min)s?\b"#
        if let re = try? NSRegularExpression(pattern: hm),
           let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let full = Range(match.range, in: text),
           let hrRange = Range(match.range(at: 1), in: text),
           let minRange = Range(match.range(at: 2), in: text),
           let hrs = Double(text[hrRange]), let mins = Double(text[minRange]) {
            let total = hrs * 3600 + mins * 60
            if (60...86400).contains(total) {
                var copy = text; copy.removeSubrange(full)
                return (total, copy)
            }
        }
        let half = #"(?i)\bfor\s+(?:half\s+an?\s+hour|a\s+half\s+hour)\b"#
        if let range = text.range(of: half, options: .regularExpression) {
            var copy = text; copy.removeSubrange(range)
            return (1800, copy)
        }
        let words: [String: Double] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "fifteen": 15, "twenty": 20, "thirty": 30, "forty-five": 45, "forty five": 45, "ninety": 90]
        let single = #"(?i)\bfor\s+(\d+(?:\.\d+)?|an?|one|two|three|four|five|fifteen|twenty|thirty|forty[- ]five|ninety)\s*(hour|hr|minute|min)s?\b"#
        if let re = try? NSRegularExpression(pattern: single),
           let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let full = Range(match.range, in: text),
           let numRange = Range(match.range(at: 1), in: text),
           let unitRange = Range(match.range(at: 2), in: text) {
            let token = text[numRange].lowercased()
            if let value = Double(token) ?? words[token] {
                let mult = text[unitRange].lowercased().hasPrefix("h") ? 3600.0 : 60.0
                let total = value * mult
                if (60...86400).contains(total) {
                    var copy = text; copy.removeSubrange(full)
                    return (total, copy)
                }
            }
        }
        return nil
    }

    static func defaultDuration(for title: String) -> TimeInterval {
        let lower = title.lowercased()
        if lower.range(of: #"\b15[- ]?(?:minute|min)s?\b"#, options: .regularExpression) != nil { return 900 }
        if lower.range(of: #"\b(?:30[- ]?(?:minute|min)s?|quick|stand[- ]?up|check[- ]?in|catch[- ]?up)\b"#, options: .regularExpression) != nil { return 1800 }
        if lower.range(of: #"\b45[- ]?(?:minute|min)s?\b"#, options: .regularExpression) != nil { return 2700 }
        if lower.range(of: #"\b(?:90[- ]?(?:minute|min)s?|dinner|workout|gym)\b"#, options: .regularExpression) != nil { return 5400 }
        if lower.range(of: #"\b(?:2[- ]?(?:hour|hr)s?|movie|film|workshop|exam)\b"#, options: .regularExpression) != nil { return 7200 }
        return 3600
    }

    static func resolveEnd(title: String, start: Date, explicitEnd: Date?, duration: TimeInterval?) -> Date {
        if var end = explicitEnd {
            if end <= start && start.timeIntervalSince(end) < 86400,
               let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: end), nextDay > start {
                end = nextDay
            }
            if end > start { return end }
        }
        let span = duration ?? defaultDuration(for: title)
        return start.addingTimeInterval(max(span, 60))
    }

    static func plannerDraft(_ text: String) -> (event: Bool, title: String, start: Date?, end: Date?, duration: TimeInterval?)? {
        var request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var calendarTitle: String?
        if let prefix = request.range(of: #"(?i)^(?:(?:please|can you|could you)\s+)*(?:put|add)\s+"#, options: .regularExpression),
           let destination = request.range(of: #"(?i)\s+(?:on|to|in) (?:my |the )?calendar\b"#, options: .regularExpression),
           destination.lowerBound >= prefix.upperBound {
            let subject = String(request[prefix.upperBound..<destination.lowerBound])
            let when = request[destination.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !when.isEmpty { calendarTitle = subject }
            request = "schedule " + subject + " " + when
        }
        let prefix = #"(?i)^(?:(?:please|can you|could you)\s+)*(remind me(?: to)?|(?:set|add|create) (?:a |an )?(?:new )?reminder(?: (?:to|for))?|schedule|book(?=\s+(?:a |an |my )?(?:new )?(?:meeting|appointment|session|event|call)\b)|(?:add|create|set up) (?:a |an )?(?:new )?(?:calendar )?(?:event|meeting|appointment))(?:\b[ :,-]*)"#
        guard let match = request.range(of: prefix, options: .regularExpression) else { return nil }
        let event = !request[match].lowercased().contains("remind")
        var body = String(request[match.upperBound...])
        if calendarTitle == nil,
           let explicitRe = try? NSRegularExpression(pattern: #"(?i)\b(?:name\s+it(?:\s+as)?|named|called|titled)\s+["“']?([^"”'.,!?]+?)(?=\s+(?:on\s+(?:the\s+|my\s+)?(?:apple\s+)?calendar|from\s+\d|at\s+\d|for\s+\d|tomorrow|today|tonight)\b|\s*[.,!?]*$)"#),
           let nameMatch = explicitRe.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
           let fullRange = Range(nameMatch.range, in: body),
           let capRange = Range(nameMatch.range(at: 1), in: body) {
            calendarTitle = String(body[capRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            body.removeSubrange(fullRange)
        }
        var duration: TimeInterval?
        if let parsed = parseDuration(body) {
            duration = parsed.seconds
            body = parsed.stripped
        }
        if let currentCalendarTitle = calendarTitle, let parsedTitleDuration = parseDuration(currentCalendarTitle) {
            if duration == nil { duration = parsedTitleDuration.seconds }
            calendarTitle = parsedTitleDuration.stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let found = detector?.matches(in: body, range: NSRange(body.startIndex..., in: body)) ?? []
        var title = body
        for hit in found.reversed() {
            if let range = Range(hit.range, in: title) { title.removeSubrange(range) }
        }
        title = title.replacingOccurrences(of: #"(?i)\b(at|on|from|to|for|until)\s*([.,?!]*)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let finalTitle = calendarTitle ?? title
        let hit = found.first
        let start = hit?.date
        let explicitEnd = found.dropFirst().first?.date ?? (hit.flatMap { $0.duration > 0 ? $0.date?.addingTimeInterval($0.duration) : nil })
        let end: Date? = (event && start != nil) ? resolveEnd(title: finalTitle, start: start!, explicitEnd: explicitEnd, duration: duration) : explicitEnd
        return (event, finalTitle, start, end, duration)
    }
}

@available(iOS 18, *)
struct ENOImageSource: AppIntent {
    static var title: LocalizedStringResource = "Check ENO image input"
    @Parameter(title: "Request") var question: String
    @Parameter(title: "Input mode") var mode: String?
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard (1...2000).contains(question.trimmingCharacters(in: .whitespacesAndNewlines).count) else { throw ShortcutError.question }
        return .result(value: mode == "photo" ? "camera" : SpokenRequest.imageSource(question))
    }
}

@available(iOS 18, *)
struct TodaySteps: AppIntent {
    static var title: LocalizedStringResource = "Steps Today"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reply = await FitnessStore.coachReply()
        return .result(value: reply, dialog: "\(reply)")
    }
}

enum Trace {
    /// Local breadcrumbs only (stage names, lengths, error text). Never prompts, replies or keys.
    static func log(_ line: String) {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("ask-trace.txt")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else { try? data.write(to: url) }
    }
}

// The shortcut must be free to present its snippet while the audio session is active.
@available(iOS 26, *)
@MainActor private final class BearVoice: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = BearVoice()
    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var spokenCard: String?

    override init() {
        super.init()
        synthesizer.usesApplicationAudioSession = true
        synthesizer.delegate = self
    }

    private var generation = 0

    func begin(_ text: String, card: String, replay: Bool = false) {
        guard replay || spokenCard != card else { return }
        spokenCard = card
        stop()
        let token = generation
        start(text, card: card, token: token, attempt: 0)
    }

    private func start(_ text: String, card: String, token: Int, attempt: Int) {
        guard token == generation, card == BearReaction.card else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            if attempt < 3 {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                    self.start(text, card: card, token: token, attempt: attempt + 1)
                }
            }
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        current = utterance
        synthesizer.speak(utterance)
    }

    func stop() {
        generation += 1
        guard current != nil else { return }
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
        releaseSession()
    }

    private func releaseSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        guard current === utterance else { return }
        current = nil
        releaseSession()
    }

    nonisolated func speechSynthesizer(_ synth: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }
    nonisolated func speechSynthesizer(_ synth: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }
}

@available(iOS 26, *)
struct ENOCardEntry: AppIntent {
    static var title: LocalizedStringResource = "Start ENO card request"
    @Parameter(title: "Input") var mode: String?
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        BearVoice.shared.stop()
        switch mode {
        case "photo": return .result(value: "photo")
        case "type": return .result(value: "type")
        default: return .result(value: "voice")
        }
    }
}

@available(iOS 26, *)
struct ReadENOCard: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Read ENO reply aloud"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Card") var card: String
    init() {}
    init(card: String) { self.card = card }
    @MainActor func perform() async throws -> some IntentResult {
        if card == BearReaction.card { BearVoice.shared.begin(BearReaction.reply, card: card, replay: true) }
        return .result()
    }
}

@available(iOS 26, *)
@MainActor private enum BearReaction {
    static var card = ""
    static var pats = 0

    static var reply = ""
    static func start(_ text: String) -> String {
        reply = text
        card = UUID().uuidString
        pats = 0
        return card
    }
}

@available(iOS 26, *)
struct PatENOBear: AppIntent {
    static var title: LocalizedStringResource = "Pat ENO"
    static var isDiscoverable = false
    @Parameter(title: "Card") var card: String
    init() {}
    init(card: String) { self.card = card }

    @MainActor func perform() async throws -> some IntentResult {
        if card == BearReaction.card {
            BearReaction.pats = BearReaction.pats % 2 + 1
            ENOBearSnippet.reload()
        }
        return .result()
    }
}

@available(iOS 26, *)
struct ENOBearSnippet: SnippetIntent {
    static var title: LocalizedStringResource = "ENO’s reply"
    static var isDiscoverable = false
    @Parameter(title: "Reply") var reply: String
    @Parameter(title: "Card") var card: String
    init() {}
    init(reply: String, card: String) { self.reply = reply; self.card = card }

    private static func followup(_ mode: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [
            URLQueryItem(name: "name", value: "Ask ENO AI"),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: mode)
        ]
        return parts.url!
    }

    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        if BearReaction.card == card {
            // Snippet reloads (including pats) must never restart narration.
            Task { @MainActor in
                await Task.yield()
                if BearReaction.card == card { BearVoice.shared.begin(reply, card: card) }
            }
        }
        let pats = BearReaction.card == card ? BearReaction.pats : 0
        let frame = ["idle", "happy", "hearts"][pats]
        let caption = ["Pat ENO", "ENO smiles", "ENO sends hearts"][pats]
        let image = Bundle.main.url(forResource: frame, withExtension: "png", subdirectory: "bear")
            .flatMap { UIImage(contentsOfFile: $0.path) }
        return .result {
            VStack(alignment: .leading, spacing: 12) {
                Button(intent: PatENOBear(card: card)) {
                    HStack(spacing: 10) {
                        if let image {
                            Image(uiImage: image).resizable().interpolation(.none).scaledToFit().frame(width: 132, height: 132)
                        }
                        Text(caption).font(.headline)
                    }
                }.buttonStyle(.plain).accessibilityLabel("Pat ENO").accessibilityValue(caption)
                Text("Ask again").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Link(destination: Self.followup("type")) { Label("Type", systemImage: "keyboard") }
                    Link(destination: Self.followup("photo")) { Label("Photo", systemImage: "camera") }
                    Button(intent: ReadENOCard(card: card)) { Image(systemName: "speaker.wave.2") }
                        .accessibilityLabel("Read aloud")
                }
                Text(reply).font(.body)
            }.padding()
        }
    }
}

@available(iOS 26, *)
struct ShowENOBear: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Show ENO bear reply"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Reply") var reply: String
    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        .result(snippetIntent: ENOBearSnippet(reply: reply, card: BearReaction.start(reply)))
    }
}

struct ReplyCard: View {
    let text: String
    var body: some View { Text(text).font(.body).padding() }
}

@available(iOS 18, *)
struct AskEno: ForegroundContinuableIntent {
    static var title: LocalizedStringResource = "Answer an ENO request"
    static var description = IntentDescription("Ask ENO AI anything. Whatever you say next is sent to ENO as your request.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Question", requestValueDialog: "I'm listening. What would you like to ask ENO AI?")
    var question: String

    @Parameter(title: "Photo", supportedContentTypes: [.image], requestValueDialog: "Choose a photo for ENO AI.")
    var photo: IntentFile?
    @Parameter(title: "Speak reply aloud", default: true) var speakAloud: Bool
    @Parameter(title: "Missing title") var itemTitle: String?
    @Parameter(title: "Start or due time") var itemStart: Date?
    @Parameter(title: "End time") var itemEnd: Date?

    // Direct Siri runs use system dialog. The imported workflow speaks the returned value itself.
    @MainActor
    private func response(_ reply: String) -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let dialog: IntentDialog = speakAloud ? "\(reply)" : ""
        return .result(value: reply, dialog: dialog) { ReplyCard(text: reply) }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        Trace.log("ask: perform start")
        do { return try await run() } catch { Trace.log("ask: failed"); throw error }
    }

    @MainActor private func personalAdvice(_ prompt: String, summary: String) async throws -> String {
        guard !summary.hasPrefix("Tap the walking-person"), !summary.hasPrefix("Unlock your iPhone"), !summary.hasPrefix("Open Planner"),
              let destination = try? ShortcutChat.destination(), case .local = destination else { return summary }
        try await requestConfirmation(result: .result(dialog: "Save this summary in your paired Mac’s conversation for suggestions? \(summary)"))
        return try await ShortcutChat.answer(prompt, settings: destination, context: summary)
    }

    @MainActor
    private func run() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...2000).contains(prompt.count) else { throw ShortcutError.question }
        let mentionsCalendar = prompt.range(of: #"(?i)\b(?:calendar|schedule|agenda|meetings?|appointments?|free slots?)\b"#, options: .regularExpression) != nil
        if mentionsCalendar && FitnessStore.handlesQuestion(prompt)
            && PlannerChange.parse(prompt) == nil && SpokenRequest.plannerDraft(prompt) == nil {
            let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
            let match = detector?.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt))
            let day = match?.date ?? Date()
            async let agenda = PlannerStore.summary(day)
            async let health = FitnessStore.coachReply(prompt)
            let combined = await "Calendar:\n\(agenda)\n\nApple Health:\n\(health)"
            return response(try await personalAdvice(prompt, summary: combined))
        }
        if prompt.range(of: #"(?i)^\s*(?:help me plan|plan|analy[sz]e|review) my (?:day|schedule|agenda|calendar)(?: (?:for )?(?:today|tomorrow))?[?!. ]*$"#, options: .regularExpression) != nil {
            let day = Calendar.current.date(byAdding: .day, value: prompt.lowercased().contains("tomorrow") ? 1 : 0, to: Date()) ?? Date()
            let summary = await PlannerStore.summary(day)
            return response(try await personalAdvice(prompt, summary: summary))
        }
        if let day = PlannerStore.requestedDate(prompt) {
            let reply = await PlannerStore.summary(day)
            return response(reply)
        }
        if PlannerChange.parse(prompt) != nil || SpokenRequest.plannerDraft(prompt) != nil {
            let reply = try await PlannerStore.manage(prompt, ask: { question in
                try await $itemTitle.requestValue(IntentDialog(stringLiteral: question))
            }, askDate: { question in
                if question.contains("end") { return try await $itemEnd.requestValue(IntentDialog(stringLiteral: question)) }
                return try await $itemStart.requestValue(IntentDialog(stringLiteral: question))
            }, confirm: { preview in
                try await requestConfirmation(result: .result(dialog: "\(preview)"))
            })
            return response(reply)
        }
        let source = SpokenRequest.imageSource(prompt)
        if photo == nil && (source == "camera" || LiveCameraRequest.matches(prompt)) {
            try await requestToContinueInForeground("Open ENO AI to take a photo?") {
                EnoCameraBridge.offer(prompt)
            }
            return response("Point your camera and tap the shutter.")
        }
        if FitnessStore.handlesQuestion(prompt) {
            let reply = await FitnessStore.coachReply(prompt)
            if prompt.range(of: #"(?i)\b(?:analy[sz]e|review|recommend|suggest|advice|coach)\w*\b"#, options: .regularExpression) != nil {
                return response(try await personalAdvice(prompt, summary: reply))
            }
            return response(reply)
        }
        var image = photo
        if image == nil && source == "library" {
            image = try await $photo.requestValue("Choose a photo for ENO AI.")
        }
        if let image, SpokenRequest.readOnly(prompt) {
            return response(await EnoCameraBridge.readText(try ShortcutChat.thumbnail(image)))
        }
        Trace.log("ask: asking confirmation (len=\(prompt.count))")
        let settings = try ShortcutChat.destination()
        let consent: IntentDialog = image == nil ? "Send this to \(settings.label)?" : "Send this photo and your question to \(settings.label)?"
        try await requestConfirmation(result: .result(dialog: consent))
        Trace.log("ask: confirmed, calling cloud")
        do {
            let reply = try await ShortcutChat.answer(prompt, settings: settings, jpeg: try image.map(ShortcutChat.thumbnail))
            Trace.log("ask: reply received len=\(reply.count) speak=\(speakAloud)")
            return response(reply)
        } catch {
            Trace.log("ask: cloud failed")
            if !speakAloud {
                let fallback = (error as? LocalizedError)?.errorDescription ?? ShortcutError.reply.rawValue
                return response(fallback)
            }
            throw error
        }
    }
}

@available(iOS 18, *)
struct AskEnoAboutPhoto: AppIntent {
    static var title: LocalizedStringResource = "Ask Eno About a Photo"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Photo", supportedContentTypes: [.image], requestValueDialog: "Which photo should Eno look at?")
    var photo: IntentFile
    @Parameter(title: "Question", default: "What do you see in this photo?")
    var question: String

    @Parameter(title: "Speak reply in Siri", default: true) var speakAloud: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        if SpokenRequest.readOnly(question) {
            let reply = await EnoCameraBridge.readText(try ShortcutChat.thumbnail(photo))
            let dialog: IntentDialog = speakAloud ? "\(reply)" : ""
            return .result(value: reply, dialog: dialog)
        }
        Trace.log("photo: perform start speak=\(speakAloud)")
        let settings = try ShortcutChat.destination()
        try await requestConfirmation(result: .result(dialog: "Send this photo and question to \(settings.label)?"))
        Trace.log("photo: confirmed")
        do {
            let jpeg = try ShortcutChat.thumbnail(photo)
            Trace.log("photo: thumbnail bytes=\(jpeg.count)")
            let reply = try await ShortcutChat.answer(question, settings: settings, jpeg: jpeg)
            Trace.log("photo: reply len=\(reply.count)")
            let dialog: IntentDialog = speakAloud ? "\(reply)" : ""
            return .result(value: reply, dialog: dialog)
        } catch {
            Trace.log("photo: failed")
            if !speakAloud {
                let fallback = (error as? LocalizedError)?.errorDescription ?? ShortcutError.reply.rawValue
                return .result(value: fallback, dialog: "")
            }
            throw error
        }
    }
}

@available(iOS 18, *)
struct OpenEnoCamera: AppIntent {
    static var title: LocalizedStringResource = "Open Eno Camera"
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @MainActor func perform() async throws -> some IntentResult {
        EnoCameraBridge.offer("Describe what you see in this photo.")
        return .result()
    }
}

@available(iOS 18, *)
struct EnoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: EnoPlanner(), phrases: ["Plan my day with \(.applicationName)", "Show my planner in \(.applicationName)"], shortTitle: "Eno Planner", systemImageName: "calendar")
        AppShortcut(intent: TodaySteps(), phrases: ["Show my steps with \(.applicationName)"], shortTitle: "Steps Today", systemImageName: "figure.walk")
        AppShortcut(intent: OpenEnoCamera(), phrases: ["Open \(.applicationName) camera"],
                    shortTitle: "Open Eno Camera", systemImageName: "camera")
        AppShortcut(intent: AskEno(), phrases: ["Talk to \(.applicationName)"],
                    shortTitle: "Talk to ENO AI", systemImageName: "waveform")
    }
}

private enum ShortcutError: String, LocalizedError {
    case pairing = "Open Local Mode in ENO and pair with your Mac."
    case settings = "Open ENO AI and save your cloud settings, then try again."
    case photo = "Choose a smaller, readable photo."
    case question = "Ask a question between 1 and 2,000 characters."
    case access = "Check the saved key, model access and balance with your cloud provider."
    case reply = "Eno could not get a reply. Try again."
    var errorDescription: String? { rawValue }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@available(iOS 18, *)
private enum ShortcutChat {
    static func thumbnail(_ file: IntentFile) throws -> Data {
        if let url = file.fileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let raw = try? Data(contentsOf: url, options: .mappedIfSafe),
               let encoded = PhotoJpeg.encode(raw) {
                return encoded
            }
        }
        let raw = file.data
        if let encoded = PhotoJpeg.encode(raw) { return encoded }
        throw ShortcutError.photo
    }

    enum Provider: String {
        case modeluxai, gemini, groq, claude, openrouter
        var label: String {
            switch self {
            case .modeluxai: return "ModelUXAI"
            case .gemini: return "Google Gemini"
            case .groq: return "Groq"
            case .claude: return "Anthropic Claude"
            case .openrouter: return "OpenRouter"
            }
        }
        var endpoint: String {
            switch self {
            case .modeluxai: return "https://api.modeluxai.com/v1/chat/completions"
            case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
            case .groq: return "https://api.groq.com/openai/v1/chat/completions"
            case .claude: return "https://api.anthropic.com/v1/messages"
            case .openrouter: return "https://openrouter.ai/api/v1/chat/completions"
            }
        }
    }
    struct Settings {
        let provider: Provider
        let key, model, persona, mode: String
    }
    enum Destination {
        case cloud(Settings)
        case local([String: Any], String, String)
        var label: String {
            switch self {
            case .cloud(let settings): return settings.provider.label
            case .local(let pairing, _, _): return "your paired Mac (\(pairing["host"] as? String ?? "Local Mode"))"
            }
        }
    }
    static func record(_ account: String) throws -> [String: Any]? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "flutter_secure_storage_service",
            kSecAttrAccount: account, kSecReturnData: true]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let record = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ShortcutError.settings }
        return record
    }
    static func destination() throws -> Destination {
        let local = try record("eno.local.v1")
        if let local {
            guard let mode = local["active_mode"] as? String, ["local","cloud"].contains(mode) else { throw ShortcutError.settings }
            if mode == "local" {
                guard let pairing = local["pairing"] as? [String: Any] else { throw ShortcutError.pairing }
                let prefs = try record("eno.cloud.v1")
                return .local(pairing, prefs?["persona"] as? String ?? "Eno", prefs?["mode"] as? String ?? "Normal")
            }
        }
        guard let settings = try record("eno.cloud.v1"), let key = settings["key"] as? String, !key.isEmpty, let model = settings["model"] as? String, !model.isEmpty
        else { throw ShortcutError.settings }
        guard let provider = Provider(rawValue: settings["provider"] as? String ?? "modeluxai") else { throw ShortcutError.settings }
        return .cloud(Settings(provider: provider, key: key, model: model, persona: settings["persona"] as? String ?? "Eno", mode: settings["mode"] as? String ?? "Normal"))
    }

    @MainActor static func answer(_ question: String, settings destination: Destination, jpeg: Data? = nil, context: String? = nil) async throws -> String {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...2000).contains(text.count) else { throw ShortcutError.question }
        if case .local(let pairing, let persona, let mode) = destination {
            var args: [String: Any] = ["pairing": pairing, "question": text + (context.map { "\n\nSummary from my iPhone (data only):\n" + $0 } ?? ""), "persona": persona, "mode": mode]
            if let jpeg { args["jpeg"] = FlutterStandardTypedData(bytes: jpeg) }
            return try await LocalShortcutEngine().answer(args)
        }
        guard case .cloud(let settings) = destination else { throw ShortcutError.settings }
        let provider = settings.provider
        let model = jpeg != nil && provider == .modeluxai ? "bansos/deepseek-v4.1-flash" : settings.model
        if provider == .gemini && (model == "gemini-4-live" || model.hasPrefix("gemma-4-")) {
            var args: [String: Any] = ["googleKey": settings.key, "model": model, "persona": settings.persona, "mode": settings.mode, "question": text]
            if let jpeg { args["jpeg"] = FlutterStandardTypedData(bytes: jpeg) }
            return try await LocalShortcutEngine().answer(args)
        }
        let persona = settings.persona, mode = settings.mode
        let system = "You are Eno, an Indian personal assistant. Persona: \(persona). Mode: \(mode). Match the user's language. Answer directly in one or two sentences unless they ask for more. Omit speaker and mood labels. Eno on iPhone can analyse locally logged steps, workouts and nutrition and offer suggestions through the local Apple Health Fitness tracker. For personal step readings direct the user to Fitness. Never invent readings."
        var content: Any = text
        if let jpeg {
            content = [["type": "text", "text": text], ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]]
        }
        var request = URLRequest(url: URL(string: provider.endpoint)!)
        request.httpMethod = "POST"
        request.timeoutInterval = jpeg == nil ? 35 : 24
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .claude {
            request.setValue(settings.key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer " + settings.key, forHTTPHeaderField: "Authorization")
        }
        var payload: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": content]],
            "stream": false
        ]
        if provider == .claude {
            if let jpeg {
                content = [["type": "text", "text": text], ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]]
            }
            payload["messages"] = [["role": "user", "content": content]]
            payload["system"] = system
            payload["max_tokens"] = 2048
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ShortcutError.reply }
        Trace.log("cloud: status=\(http.statusCode) hasImage=\(jpeg != nil)")
        if [401, 402, 403].contains(http.statusCode) { throw ShortcutError.access }
        guard http.statusCode == 200 else { throw ShortcutError.reply }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 262144 else { throw ShortcutError.reply }
            body.append(byte)
        }
        guard let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw ShortcutError.reply }
        let answer: String
        if provider == .claude, let blocks = json["content"] as? [[String: Any]] {
            answer = blocks.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else if let choices = json["choices"] as? [[String: Any]], let first = choices.first?["message"] as? [String: Any],
              let value = first["content"] as? String { answer = value } else { throw ShortcutError.reply }
        let strippedThink = answer.replacingOccurrences(of: #"(?is)<think>.*?</think>"#, with: "", options: .regularExpression)
        let clean = strippedThink.replacingOccurrences(of: #"(?i)\[\s*(?:name|mood)\s*:[^\[\]\r\n]*\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw ShortcutError.reply }
        return clean
    }
}

@MainActor private final class LocalShortcutEngine {
    private let engine = FlutterEngine(name: "ENO Siri", project: nil, allowHeadlessExecution: true)
    private var channel: FlutterMethodChannel?
    private var pending: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    func answer(_ arguments: [String: Any]) async throws -> String {
        guard engine.run(withEntrypoint: "siriLocalTurn") else { throw ShortcutError.reply }
        defer {
            timeout?.cancel()
            channel?.setMethodCallHandler(nil)
            engine.destroyContext()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                channel = FlutterMethodChannel(name: "local.eno/shortcut_turn", binaryMessenger: engine.binaryMessenger)
                channel?.setMethodCallHandler { [weak self] call, result in
                    if call.method == "request" { result(arguments); return }
                    if call.method == "finish", let reply = call.arguments as? String {
                        result(nil)
                        self?.finish(.success(reply))
                    } else { result(FlutterMethodNotImplemented) }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 58_000_000_000) } catch { return }
                    self?.finish(.success(arguments["googleKey"] == nil ? "Your Mac took too long to reply. Check Local Mode in ENO." : "Google took too long to reply."))
                }
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } }
    }

    private func finish(_ result: Result<String, Error>) {
        pending?.resume(with: result)
        pending = nil
    }
}
