import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Verification codes

/// Finds a one-time sign-in code ("Your verification code is 482913") in a message.
enum VerificationCode {
    private static let keyword = try! NSRegularExpression(
        pattern: #"(?i)\b(verification|verify|one[- ]time|otp|passcode|2fa|two[- ]factor|two[- ]step|security code|login code|sign[- ]in|confirmation code|access code|auth(?:entication)? code|code)\b"#)
    /// Words that make "code" mean something else.
    private static let notACode = try! NSRegularExpression(pattern: #"(?i)\b(zip|postal|area|promo|coupon|discount|source|country|dress|referral|gift|tracking)\s+code"#)
    /// "code: AB12CD" / "code is 482913" — wins outright, letters allowed.
    private static let labeled = try! NSRegularExpression(
        pattern: #"(?i)\b(?:code|passcode|otp|pin)(?:\s+is)?\s*[:：]?\s*(?:G-)?([A-Z0-9]{4,8})\b"#)
    /// Bare numbers: 4–8 digits, or "123 456" / "123-456". Not part of prices, times, phone
    /// numbers, decimals or longer numbers.
    private static let digits = try! NSRegularExpression(
        pattern: #"(?<![\w$€£#/.,:+-])(?:G-)?(\d{3}[ -]\d{3}|\d{4,8})(?![\w%°]|[.,:/-]\d)"#)

    static func find(subject: String, text: String) -> String? {
        let haystack = subject + "\n" + String(text.prefix(8000))
        let ns = haystack as NSString
        let full = NSRange(location: 0, length: ns.length)
        let excluded = notACode.matches(in: haystack, range: full).map(\.range)
        let keywords = keyword.matches(in: haystack, range: full).map(\.range).filter { k in
            !excluded.contains { NSIntersectionRange($0, k).length > 0 }
        }
        guard !keywords.isEmpty else { return nil }

        for match in labeled.matches(in: haystack, range: full) {
            if excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
            let code = ns.substring(with: match.range(at: 1))
            if code.contains(where: \.isNumber), isPlausible(code) { return code.uppercased() }
        }

        var best: (code: String, distance: Int)?
        for match in digits.matches(in: haystack, range: full) {
            let r = match.range(at: 1)
            let code = ns.substring(with: r).filter(\.isNumber)
            guard isPlausible(code) else { continue }
            let distance = keywords.map { k in
                k.location > r.location ? k.location - (r.location + r.length) : r.location - (k.location + k.length)
            }.min() ?? .max
            guard distance <= 120 else { continue }
            if best == nil || distance < best!.distance { best = (code, distance) }
        }
        return best?.code
    }

    private static func isPlausible(_ code: String) -> Bool {
        guard (4...8).contains(code.count) else { return false }
        // A four-digit year is far more likely than a code.
        if code.count == 4, let n = Int(code), (1900...2100).contains(n) { return false }
        return true
    }
}

// MARK: - Events

/// An event found in a message, ready to review and add to a calendar.
struct SuggestedEvent: Identifiable, Hashable {
    let id = UUID()
    var title: String
    var start: Date
    /// For all-day events, the start of the last day (inclusive), as EventDraft expects.
    var end: Date
    var isAllDay: Bool
    var location = ""
    /// The line of the email the event came from, with its heading ("Intermediate Treble Choir: …").
    var context = ""
    var include = true
    var alreadyInCalendar = false
}

enum EventSuggester {
    /// Whether a model is worth running at all: the text mentions at least one date.
    static func mentionsDates(_ text: String) -> Bool {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return false }
        let s = String(text.prefix(8000))
        return detector.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static var appleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// Events in a message, from Apple Intelligence when it's available, otherwise from the
    /// system date detector. `usedModel` says which.
    static func suggest(subject: String, sender: String, sent: Date, text raw: String) async -> (events: [SuggestedEvent], usedModel: Bool) {
        let text = stripURLs(raw)
        guard mentionsDates(subject + "\n" + text) else { return ([], false) }
        #if canImport(FoundationModels)
        if #available(macOS 26, *), appleIntelligenceAvailable {
            // When the model declines (it refuses some news topics) or finds nothing, trust that:
            // falling back to every date in a newsletter only produces noise ("earlier today").
            guard let events = try? await ModelExtractor.extract(subject: subject, sender: sender, sent: sent, text: text),
                  !events.isEmpty else { return ([], true) }
            return (tidy(refine(events.map { inferYear($0, sent: sent) }, subject: subject, text: text, sent: sent)), true)
        }
        #endif
        return (tidy(refine([], subject: subject, text: text, sent: sent)), false)
    }

    /// Links add nothing to an event and use up the model's context ("[ https://… ]" in plain-text parts).
    static func stripURLs(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[?\s*(https?://|mailto:)\S+\s*\]?"#, with: "", options: .regularExpression)
    }

    /// Builds an event from the model's text fields. Dates are YYYY-MM-DD (a range like
    /// "2027-02-14 to 2027-02-16" is accepted too); times are "17:30" or "5:30 PM".
    static func makeEvent(title: String, date: String, startTime: String, endTime: String, endDate: String,
                          location: String, calendar cal: Calendar = .current) -> SuggestedEvent? {
        let days = isoDays(in: date) + isoDays(in: endDate)
        guard let firstDay = days.first, let day = dayDate(firstDay, cal) else { return nil }
        let lastDay = days.count > 1 ? dayDate(days.last!, cal).flatMap { $0 >= day ? $0 : nil } ?? day : day
        let name = cleanTitle(title)
        guard !name.isEmpty else { return nil }
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let (h, m) = clock(startTime) else {
            return SuggestedEvent(title: name, start: day, end: lastDay, isAllDay: true, location: place)
        }
        let start = cal.date(bySettingHour: h, minute: m, second: 0, of: day)!
        var end = start.addingTimeInterval(3600)
        if let (eh, em) = clock(endTime) {
            end = cal.date(bySettingHour: eh, minute: em, second: 0, of: lastDay)!
            if end <= start { end = cal.date(byAdding: .day, value: 1, to: end)! }
        } else if lastDay > day {
            end = cal.date(bySettingHour: h, minute: m, second: 0, of: lastDay)!.addingTimeInterval(3600)
        }
        return SuggestedEvent(title: name, start: start, end: end, isAllDay: false, location: place)
    }

    /// Fallback without Apple Intelligence: every date the system recognizes, titled with the subject.
    static func detectorEvents(subject: String, text: String, sent: Date, calendar cal: Calendar = .current) -> [SuggestedEvent] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return [] }
        let s = String(text.prefix(8000))
        let ns = s as NSString
        let earliest = cal.date(byAdding: .day, value: -1, to: sent)!
        let latest = cal.date(byAdding: .year, value: 2, to: sent)!
        let title = subject.isEmpty ? "Event" : subject
        return detector.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard let date = match.date, date >= earliest, date <= latest else { return nil }
            let phrase = ns.substring(with: match.range).lowercased()
            let timed = phrase.contains(":") || phrase.range(of: #"\d\s*(am|pm|a\.m\.|p\.m\.)|noon"#, options: .regularExpression) != nil
            if timed {
                let end = match.duration > 0 ? date.addingTimeInterval(match.duration) : date.addingTimeInterval(3600)
                return SuggestedEvent(title: title, start: date, end: end, isAllDay: false)
            }
            let day = cal.startOfDay(for: date)
            return SuggestedEvent(title: title, start: day, end: day, isAllDay: true)
        }
    }

    /// Checks the model's events against the text and fills its gaps:
    /// - a time the email never mentions is dropped (the event becomes all-day);
    /// - each event gets the line it came from, with that section's heading, as context;
    /// - a future date the model skipped becomes an all-day event titled from its sentence.
    static func refine(_ events: [SuggestedEvent], subject: String, text: String, sent: Date,
                       calendar cal: Calendar = .current) -> [SuggestedEvent] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return events }
        func dated(_ line: String) -> [NSTextCheckingResult] {
            let ns = line as NSString
            return detector.matches(in: line, range: NSRange(location: 0, length: ns.length)).filter {
                $0.date != nil && isCalendarDate(ns.substring(with: $0.range))
            }
        }
        // One line per item: a line that continues the one before ("clinic … 3:50pm") joins it.
        var lines: [String] = []
        for raw in separateLines(String(text.prefix(8000))).components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let continues = line.first.map { $0.isLowercase || $0.isNumber } ?? false
            if continues, let last = lines.last, !dated(last).isEmpty, dated(line).isEmpty {
                lines[lines.count - 1] = last + " " + line
            } else {
                lines.append(line)
            }
        }
        let matches = lines.map(dated)
        let lowerText = text.lowercased()

        func day(_ m: NSTextCheckingResult, _ line: String) -> Date {
            // The detector reads "due by January 4" as a deadline starting now; the words win.
            let phrase = (line as NSString).substring(with: m.range)
            let d = explicitDay(in: phrase, year: cal.component(.year, from: sent), calendar: cal) ?? cal.startOfDay(for: m.date!)
            return inferYear(SuggestedEvent(title: "", start: d, end: d, isAllDay: true), sent: sent, calendar: cal).start
        }
        func context(_ i: Int, _ m: NSTextCheckingResult) -> String {
            let line = lines[i]
            // A long paragraph: just the sentence with the date.
            let item = line.count > 200 ? sentence(in: line, around: m.range) : line
            let trimmed = String(item.prefix(220))
            // A heading belongs to items that start a line, not to sentences mid-paragraph.
            guard line.hasPrefix(item), let heading = heading(before: i, lines: lines, matches: matches) else { return trimmed }
            return "\(heading): \(trimmed)"
        }

        var out: [SuggestedEvent] = events.map { event in
            var e = event
            if !e.isAllDay, !mentionsTime(of: e.start, in: lowerText, calendar: cal) {
                e.isAllDay = true
                e.start = cal.startOfDay(for: e.start)
                e.end = max(cal.startOfDay(for: e.end), e.start)
            }
            // The line for this event: same day, most words in common with the title, its time.
            let words = Set(e.title.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 })
            var best: (i: Int, m: NSTextCheckingResult, score: Int)?
            for i in lines.indices {
                for m in matches[i] where cal.isDate(day(m, lines[i]), inSameDayAs: e.start) {
                    let sc = score(lines[i], words, e)
                    if best == nil || sc > best!.score { best = (i, m, sc) }
                }
            }
            if let best { e.context = context(best.i, best.m) }
            return e
        }

        let today = cal.startOfDay(for: sent)
        let horizon = cal.date(byAdding: .year, value: 2, to: sent)!
        for (i, line) in lines.enumerated() {
            for (n, m) in matches[i].enumerated() {
                let d = day(m, lines[i])
                guard d >= today, d <= horizon else { continue }
                let from = n > 0 ? NSMaxRange(matches[i][n - 1].range) : 0
                let found = clauseTitle(line, before: m.range, from: from) ?? clauseTitle(line, after: m.range)
                let sameDay = out.filter { cal.startOfDay(for: $0.start) <= d && d <= cal.startOfDay(for: $0.end) }
                // A day the model covered only gets another entry for a clearly different item
                // ("Clinic DURING 8th period" next to the after-school clinic).
                if !sameDay.isEmpty {
                    guard m.range.location <= 2, let found, !sameDay.contains(where: { $0.context.contains(line.prefix(60)) || similar($0.title, found) }) else { continue }
                }
                let title = found ?? (subject.isEmpty ? "Event" : subject)
                let phrase = (line as NSString).substring(with: m.range)
                let last = cal.date(byAdding: .day, value: rangeLength(phrase), to: d)!
                out.append(SuggestedEvent(title: cleanTitle(title), start: d, end: last, isAllDay: true, context: context(i, m)))
            }
        }
        return out
    }

    /// "January 4", "Jan. 4th" or "1/4" in a phrase, in the given year (the caller corrects the year).
    static func explicitDay(in phrase: String, year: Int, calendar cal: Calendar = .current) -> Date? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let p = phrase.lowercased()
        if let re = try? NSRegularExpression(pattern: #"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?!\d)"#),
           let m = re.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)),
           let mr = Range(m.range(at: 1), in: p), let dr = Range(m.range(at: 2), in: p),
           let month = months.firstIndex(of: String(p[mr])), let d = Int(p[dr]) {
            let written = p.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression).flatMap { Int(p[$0]) }
            return cal.date(from: DateComponents(year: written ?? year, month: month + 1, day: d))
        }
        if let re = try? NSRegularExpression(pattern: #"\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b"#),
           let m = re.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)),
           let mr = Range(m.range(at: 1), in: p), let dr = Range(m.range(at: 2), in: p),
           let month = Int(p[mr]), let d = Int(p[dr]), (1...12).contains(month), (1...31).contains(d) {
            var y = year
            if let yr = Range(m.range(at: 3), in: p), let v = Int(p[yr]) { y = v < 100 ? 2000 + v : v }
            return cal.date(from: DateComponents(year: y, month: month, day: d))
        }
        return nil
    }

    /// A detector match that names a day ("February 9th", "Fri", "1/8"), not just a time.
    static func isCalendarDate(_ phrase: String) -> Bool {
        phrase.range(of: #"(?i)\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s*\d|\d{1,2}/\d{1,2}|\b(mon|tue|wed|thu|fri|sat|sun)[a-z]*\b|\btomorrow\b"#,
                     options: .regularExpression) != nil
    }

    /// Extra days in "March 2nd-3rd" or "Feb 12–14" (here 1 and 2); 0 for a single day.
    static func rangeLength(_ phrase: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: #"(\d{1,2})(?:st|nd|rd|th)?\s*[-–]\s*(\d{1,2})(?:st|nd|rd|th)?\b"#),
              let m = re.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)),
              let a = Range(m.range(at: 1), in: phrase).flatMap({ Int(phrase[$0]) }),
              let b = Range(m.range(at: 2), in: phrase).flatMap({ Int(phrase[$0]) }), b > a, b - a <= 14 else { return 0 }
        return b - a
    }

    private static func sentence(in line: String, around range: NSRange) -> String {
        let ns = line as NSString
        let r = sentences(line).first { NSLocationInRange(range.location, $0) } ?? NSRange(location: 0, length: ns.length)
        return ns.substring(with: r).trimmingCharacters(in: .whitespaces)
    }

    private static func score(_ line: String, _ words: Set<String>, _ e: SuggestedEvent) -> Int {
        let l = line.lowercased()
        var s = words.filter { l.contains($0) }.count
        if !e.isAllDay {
            let h = Calendar.current.component(.hour, from: e.start), m = Calendar.current.component(.minute, from: e.start)
            if l.contains(String(format: "%d:%02d", h % 12 == 0 ? 12 : h % 12, m)) { s += 3 }
        }
        return s
    }

    /// Whether the text gives this clock time ("7:30am", "3:50 pm", "17:30", "5 PM").
    static func mentionsTime(of date: Date, in lowerText: String, calendar cal: Calendar = .current) -> Bool {
        let h = cal.component(.hour, from: date), m = cal.component(.minute, from: date)
        let h12 = h % 12 == 0 ? 12 : h % 12
        let suffix = h < 12 ? "a\\.?m" : "p\\.?m"
        let patterns = m == 0
            ? ["\\b\(h12)(:00)?\\s*\(suffix)\\b", "\\b\(String(format: "%02d", h)):00\\b", "\\b\(h):00\\b"]
                + (h == 12 ? ["\\bnoon\\b"] : [])
            : ["\\b\(h12):\(String(format: "%02d", m))", "\\b\(h):\(String(format: "%02d", m))\\b"]
        return patterns.contains { lowerText.range(of: $0, options: .regularExpression) != nil }
    }

    /// The heading above a run of dated lines, e.g. "Required Dates for our Intermediate Treble Choir
    /// (3rd and 4th period)". It may be a line of its own or the tail of the line before.
    private static func heading(before i: Int, lines: [String], matches: [[NSTextCheckingResult]]) -> String? {
        let time = try? NSRegularExpression(pattern: #"(?i)\d{1,2}(:\d{2})?\s*(a\.?m\.?|p\.?m\.?)"#)
        var j = i - 1
        while j >= 0, i - j <= 12 {
            let line = lines[j]
            let ns = line as NSString
            // Whatever follows the line's last date or time ("… 7:30am Required Date for …").
            let ends = matches[j].map { NSMaxRange($0.range) }
                + (time?.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { NSMaxRange($0.range) } ?? [])
            let tail = ns.substring(from: ends.max() ?? 0)
            if let heading = lastSentence(tail), heading.first?.isUppercase == true, heading.count >= 8 {
                return String(heading.prefix(100))
            }
            j -= 1
        }
        return nil
    }

    /// Sentence ranges, including ones glued together without a space ("graders.Required Dates").
    private static func sentences(_ line: String) -> [NSRange] {
        let ns = line as NSString
        guard let re = try? NSRegularExpression(pattern: #"(?<=[.!?])\s*(?=[A-Z])|(?<=[.!?])\s+(?=\d)"#) else { return [NSRange(location: 0, length: ns.length)] }
        var out: [NSRange] = []
        var start = 0
        for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            out.append(NSRange(location: start, length: m.range.location - start))
            start = NSMaxRange(m.range)
        }
        out.append(NSRange(location: start, length: ns.length - start))
        return out
    }

    private static func lastSentence(_ line: String) -> String? {
        let junk = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–|.,:;"))
        let ns = line as NSString
        guard let last = sentences(line).map({ ns.substring(with: $0).trimmingCharacters(in: junk) }).last(where: { !$0.isEmpty }),
              last.count >= 6 else { return nil }
        return last
    }

    /// "February 9th - Clinic with guest conductor DURING 8th period - please …" → "Clinic with guest conductor DURING 8th period".
    static func clauseTitle(_ line: String, after range: NSRange) -> String? {
        let ns = line as NSString
        var rest = ns.substring(from: NSMaxRange(range)).trimmingCharacters(in: CharacterSet(charactersIn: " -–:|,"))
        if let cut = rest.range(of: #"\s[-–|]\s|[.;(]"#, options: .regularExpression) { rest = String(rest[..<cut.lowerBound]) }
        let words = rest.split(whereSeparator: \.isWhitespace).prefix(8)
        let title = words.joined(separator: " ")
        return title.count >= 3 ? title : nil
    }

    /// Titles that share most of their words.
    static func similar(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 }) }
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.75
    }

    /// "… both the Pre UIL concert on February 23rd" → "Pre UIL concert".
    static func clauseTitle(_ line: String, before range: NSRange, from start: Int) -> String? {
        let ns = line as NSString
        guard range.location > start else { return nil }
        var clause = ns.substring(with: NSRange(location: start, length: range.location - start))
        if let cut = clause.range(of: #"[.;:|()\n]|\s-\s|,"#, options: [.regularExpression, .backwards]) {
            clause = String(clause[cut.upperBound...])
        }
        let leading: Set<String> = ["the", "both", "a", "an", "our", "your", "as", "well", "and", "also", "in", "will", "participate",
                                    "attend", "for", "of", "to", "is", "are", "be", "with", "plus", "then", "at", "on"]
        let trailing: Set<String> = ["on", "by", "at", "is", "for", "from", "starting", "until", "of", "the", "will", "be", "are", "in"]
        var words = clause.split(whereSeparator: \.isWhitespace).map(String.init)
        while let w = words.last, trailing.contains(w.lowercased()) { words.removeLast() }
        words = Array(words.suffix(5))
        // "sing at the Winter concert" → "Winter concert"
        let articles: Set<String> = ["the", "a", "an", "our", "your", "their", "this", "my"]
        if let a = words.dropLast().lastIndex(where: { articles.contains($0.lowercased()) }) {
            words = Array(words[(a + 1)...])
        }
        while let w = words.first, leading.contains(w.lowercased()) { words.removeFirst() }
        let title = words.joined(separator: " ")
        return title.count >= 3 ? title : nil
    }

    static func isTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, first.isLetter || first.isNumber else { return false }
        let lower = t.lowercased()
        let placeholders: Set<String> = ["no event", "no events", "none", "n/a", "tbd", "available", "unavailable", "event", "date"]
        if placeholders.contains(lower) { return false }
        // Some word of three or more letters, and brackets that pair up.
        guard t.split(whereSeparator: { !$0.isLetter }).contains(where: { $0.count >= 3 }) else { return false }
        return t.filter { $0 == "(" }.count == t.filter { $0 == ")" }.count
    }

    /// Dates written without a year ("February 9th") can come back in the wrong year. An event
    /// more than two months before the email was sent almost always means next year.
    static func inferYear(_ event: SuggestedEvent, sent: Date, calendar cal: Calendar = .current) -> SuggestedEvent {
        var e = event
        let cutoff = cal.date(byAdding: .month, value: -2, to: sent)!
        while e.start < cutoff {
            e.start = cal.date(byAdding: .year, value: 1, to: e.start)!
            e.end = cal.date(byAdding: .year, value: 1, to: e.end)!
        }
        return e
    }

    /// Plain-text parts often run list items together ("(4th period)February 9th - …"). Starting
    /// each dated item on its own line helps the model see them as separate events.
    static func separateLines(_ text: String) -> String {
        let months = "January|February|March|April|May|June|July|August|September|October|November|December"
        return text.replacingOccurrences(of: "(?<=[a-z0-9).!?:])(?=(\(months))\\s+\\d)", with: "\n",
                                         options: .regularExpression)
    }

    /// Drops duplicates and non-titles ("No events", "& phone # on checks)") and sorts by start.
    static func tidy(_ events: [SuggestedEvent]) -> [SuggestedEvent] {
        var seen = Set<String>()
        return events.sorted { $0.start < $1.start }.filter { e in
            guard isTitle(e.title) else { return false }
            return seen.insert("\(e.title.lowercased())|\(e.start.timeIntervalSince1970)|\(e.isAllDay)").inserted
        }
    }

    // MARK: Parsing helpers

    private static func isoDays(in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}"#) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    private static func dayDate(_ iso: String, _ cal: Calendar) -> Date? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return cal.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// "17:30", "5:30 PM", "5pm", "noon" → (17, 30).
    static func clock(_ s: String) -> (Int, Int)? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if t == "noon" { return (12, 0) }
        if t == "midnight" { return (0, 0) }
        guard let re = try? NSRegularExpression(pattern: #"^(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)?$"#),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let hr = Range(m.range(at: 1), in: t), var hour = Int(t[hr]) else { return nil }
        let minute = Range(m.range(at: 2), in: t).flatMap { Int(t[$0]) } ?? 0
        if let ar = Range(m.range(at: 3), in: t) {
            let pm = t[ar].hasPrefix("p")
            if hour == 12 { hour = pm ? 12 : 0 } else if pm { hour += 12 }
        } else if m.range(at: 2).location == NSNotFound {
            return nil // a bare number isn't a time
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    private static func cleanTitle(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-:•*")))
        guard let first = t.first else { return "" }
        return first.uppercased() + t.dropFirst()
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum ModelExtractor {
    @Generable
    struct FoundEvent {
        @Guide(description: "Short, specific title in title case, e.g. 'First Practice' or 'Registration Fees Due'")
        var title: String
        @Guide(description: "The event's date as YYYY-MM-DD")
        var date: String
        @Guide(description: "Start time as 24-hour HH:mm when the email gives a clock time, otherwise empty")
        var startTime: String
        @Guide(description: "End time as 24-hour HH:mm, or empty when not given")
        var endTime: String
        @Guide(description: "Last day as YYYY-MM-DD when the event spans several days, otherwise empty")
        var endDate: String
        @Guide(description: "Place or address when given, otherwise empty")
        var location: String
    }

    @Generable
    struct FoundEvents {
        @Guide(description: "Each distinct event, appointment, meeting, class, game, trip, reservation or deadline in the email, in order. Empty when there are none.")
        var events: [FoundEvent]
    }

    static func extract(subject: String, sender: String, sent: Date, text: String) async throws -> [SuggestedEvent] {
        let sentText = sent.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        let session = LanguageModelSession(instructions: """
            You find calendar events in emails. List every date in the email on which something happens: \
            events, appointments, meetings, rehearsals, concerts, contests, games, trips, reservations and deadlines, \
            whether they appear in a list or in a sentence. Use only what the email states; never invent anything. \
            Resolve dates without a year, and words like "tomorrow" or "next Friday", from the date the email was sent. \
            A deadline ("due by", "register by") is an event on that date. \
            When the same kind of event happens for different groups or on different dates, give each its own entry \
            and name the group in its title.
            """)
        let prompt = """
            Sent: \(sentText)
            From: \(sender)
            Subject: \(subject)

            \(EventSuggester.separateLines(String(text.prefix(6000))))
            """
        // Greedy sampling gives the same events each time a message is opened.
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy) // Xcode 27 SDK
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        let response = try await session.respond(to: prompt, generating: FoundEvents.self, options: options)
        return response.content.events.compactMap {
            EventSuggester.makeEvent(title: $0.title, date: $0.date, startTime: $0.startTime, endTime: $0.endTime,
                                     endDate: $0.endDate, location: $0.location)
        }
    }
}
#endif

// MARK: - Per-message results

/// What GNative noticed in a message. Kept per message so reopening it doesn't run the model again.
@MainActor
final class MessageInsightsStore {
    static let shared = MessageInsightsStore()

    struct Events {
        var events: [SuggestedEvent]
        var usedModel: Bool
    }

    private var events: [String: Events] = [:]
    private var running: [String: Task<Events, Never>] = [:]

    func events(for key: String, subject: String, sender: String, sent: Date, text: String) async -> Events {
        if let done = events[key] { return done }
        if let task = running[key] { return await task.value }
        let task = Task.detached(priority: .utility) {
            let r = await EventSuggester.suggest(subject: subject, sender: sender, sent: sent, text: text)
            return Events(events: r.events, usedModel: r.usedModel)
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        events[key] = result
        return result
    }
}
