import Foundation

/// An answer may only state the times, prices, quantities and dates its turn was given: a small model asked "what
/// time is check-in" with the page in front of it can still answer "08:10". Every text the session gave the model (its
/// prompts, each tool result) is the source; an answer with a fact none of them holds isn't shown.
public enum AskGrounding {
    /// Shown in place of an answer whose facts the sources don't hold, with the best match as a chip to look at.
    public static let notFound = "I couldn't find that in your tabs and pages."

    /// Whether every checkable fact in `answer` is in `sources`. An answer with no such facts passes.
    public static func isGrounded(_ answer: String, in sources: [String]) -> Bool {
        let wanted = facts(in: answer)
        guard !wanted.isEmpty else { return true }
        let source = sources.joined(separator: "\n")
        let known = facts(in: source)
        let numbers = Set(source.matches(of: number).compactMap { value(String($0.output.1)) })
        return wanted.allSatisfy { fact in
            switch fact {
            case .time(let times):
                return known.contains { if case .time(let other) = $0 { !times.isDisjoint(with: other) } else { false } }
            case .money(let amount):
                // A price is found wherever its number is: "$218", "218 USD" and "USD 218" are the same fact.
                return numbers.contains(amount)
            case .quantity(let unit, let amount):
                return known.contains(.quantity(unit: unit, value: amount))
            case .date(let days):
                return known.contains { if case .date(let other) = $0 { !days.isDisjoint(with: other) } else { false } }
            }
        }
    }

    /// A current-page answer needs actual text from that read, never titles, prior turns, or the question.
    /// In addition to the normal fact checks, reject plausible standalone years absent from that page.
    public static func supportsPageAnswer(_ answer: String, evidence: String) -> Bool {
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isGrounded(answer, in: [evidence]) else { return false }
        let years = Set(evidence.matches(of: year).map { String($0.output) })
        return answer.matches(of: year).allSatisfy { years.contains(String($0.output)) }
    }

    nonisolated(unsafe) private static let year = #/\b(?:1[0-9]{3}|20[0-9]{2})\b/#

    /// `sources` without the rows that list a tab or page other than `ids`: the sources of a question about "it".
    /// "How much is a ticket?" about a history article can't borrow the price of a flight listed in the same turn.
    public static func sources(_ sources: [String], about ids: Set<String>) -> [String] {
        sources.map { text in
            text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { line in line.prefixMatch(of: listedID).map { ids.contains(String($0.output.1)) } ?? true }
                .joined(separator: "\n")
        }
    }

    /// The id a listing row starts with (`AskToolOutput`): "T3\t…", "P7\t…".
    nonisolated(unsafe) private static let listedID = #/([TP][0-9]+)\t/#

    enum Fact: Hashable {
        /// Minutes since midnight; both readings of a time without a.m. or p.m. ("3:00" is 3:00 or 15:00).
        case time(Set<Int>)
        case money(Double)
        /// Durations in minutes ("9h 15" is 555), other units as written.
        case quantity(unit: String, value: Double)
        /// Month × 100 + day; both readings of a numeric date ("05/03/2026").
        case date(Set<Int>)
    }

    static func facts(in text: String) -> [Fact] {
        var facts: [Fact] = []
        var taken: [Range<String.Index>] = []
        func add(_ range: Range<String.Index>, _ fact: Fact?) {
            guard let fact, !taken.contains(where: { $0.overlaps(range) }) else { return }
            taken.append(range)
            facts.append(fact)
        }
        for match in text.matches(of: clockTime) {
            add(match.range, time(hour: match.output.1, minute: match.output.2, meridiem: match.output.3))
        }
        for match in text.matches(of: hourTime) {
            add(match.range, time(hour: match.output.1, minute: nil, meridiem: match.output.2))
        }
        for match in text.matches(of: namedTime) {
            add(match.range, .time([match.output.1.lowercased() == "midnight" ? 0 : 720]))
        }
        for match in text.matches(of: isoDate) {
            add(match.range, date(month: Int(match.output.2), day: Int(match.output.3)))
        }
        for match in text.matches(of: numericDate) {
            let a = Int(match.output.1), b = Int(match.output.2)
            let days = [date(month: a, day: b), date(month: b, day: a)].compactMap { fact -> Set<Int>? in
                if case .date(let days) = fact { days } else { nil }
            }
            add(match.range, days.isEmpty ? nil : .date(days.reduce(into: Set()) { $0.formUnion($1) }))
        }
        for match in text.matches(of: monthDay) {
            add(match.range, date(month: month(match.output.1), day: Int(match.output.2)))
        }
        for match in text.matches(of: dayMonth) {
            add(match.range, date(month: month(match.output.2), day: Int(match.output.1)))
        }
        for match in text.matches(of: symbolMoney) {
            add(match.range, value(String(match.output.1)).map(Fact.money))
        }
        for match in text.matches(of: codeMoney) {
            add(match.range, value(String(match.output.1)).map(Fact.money))
        }
        for match in text.matches(of: hoursMinutes) {
            guard let hours = value(String(match.output.1)) else { continue }
            let minutes = match.output.2.flatMap { value(String($0)) } ?? 0
            add(match.range, .quantity(unit: "min", value: hours * 60 + minutes))
        }
        for match in text.matches(of: measure) {
            guard let amount = value(String(match.output.1)) else { continue }
            let unit = match.output.2.lowercased()
            if unit.hasPrefix("min") || unit == "m" {
                add(match.range, .quantity(unit: "min", value: amount))
            } else if let canonical = units.first(where: { $0.value.contains(unit) })?.key {
                add(match.range, .quantity(unit: canonical, value: amount))
            }
        }
        return facts
    }

    private static func time(hour: Substring, minute: Substring?, meridiem: Substring?) -> Fact? {
        guard let hour = Int(hour), let minute = Int(minute ?? "0"), minute < 60 else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            let pm = meridiem.lowercased().hasPrefix("p")
            return .time([(hour % 12 + (pm ? 12 : 0)) * 60 + minute])
        }
        guard hour <= 24 else { return nil }
        if hour == 0 || hour > 12 { return .time([hour % 24 * 60 + minute]) }
        return .time([hour * 60 + minute, (hour % 12 + 12) * 60 + minute])
    }

    private static func date(month: Int?, day: Int?) -> Fact? {
        guard let month, let day, (1...12).contains(month), (1...31).contains(day) else { return nil }
        return .date([month * 100 + day])
    }

    private static func month(_ name: Substring) -> Int? {
        let prefix = name.lowercased().prefix(3)
        return months.firstIndex(of: String(prefix)).map { $0 + 1 }
    }

    /// "1,234.50" → 1234.5.
    static func value(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ""))
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static let units: [String: Set<String>] = [
        "day": ["d", "day", "days"], "night": ["night", "nights"], "week": ["week", "weeks", "wk", "wks"],
        "km": ["km", "kms", "kilometer", "kilometers", "kilometre", "kilometres"], "mi": ["mi", "mile", "miles"],
        "kg": ["kg", "kgs", "kilo", "kilos"], "lb": ["lb", "lbs"], "%": ["%", "percent"],
        "°": ["°", "°c", "°f", "degree", "degrees"],
    ]

    // MARK: Patterns (immutable once built; `Regex` just isn't marked `Sendable`)

    /// A number not glued to a word or to another number: "218" in "$218" and "218 USD", never the "2" of "T2".
    nonisolated(unsafe) private static let number = #/(?:^|[^\p{L}\p{N}.,])(\d[\d,]*(?:\.\d+)?)(?!\p{N})/#

    /// "15:00", "3:00 p.m.", "3.00 pm" (a dot only with a.m./p.m., so "3.50" stays a number).
    nonisolated(unsafe) private static let clockTime = #/(?i)(?:^|[^\p{N}:.])(\d{1,2})(?::|\.(?=\d{2}\s*[ap]\.?\s?m))(\d{2})(?![\p{N}:])(?:\s*([ap])\.?\s?m\b\.?)?/#
    /// "3 pm", "3pm", "3 p.m."
    nonisolated(unsafe) private static let hourTime = #/(?i)(?:^|[^\p{N}:.,])(\d{1,2})\s*([ap])\.?\s?m(?![\p{L}])\.?/#
    nonisolated(unsafe) private static let namedTime = #/(?i)\b(noon|midday|midnight)\b/#

    /// "2026-03-05".
    nonisolated(unsafe) private static let isoDate = #/(?:^|[^\p{N}])(\d{4})-(\d{1,2})-(\d{1,2})(?![\p{N}])/#
    /// "05/03/2026", "5.3.26": with a year, so "1/2" stays a fraction.
    nonisolated(unsafe) private static let numericDate = #/(?:^|[^\p{N}.\/])(\d{1,2})[\/.](\d{1,2})[\/.](?:\d{4}|\d{2})(?![\p{N}])/#
    private static let monthName =
        "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
    /// "November 30", "Nov 30th".
    nonisolated(unsafe) private static let monthDay = try! Regex(
        "(?i)\\b\(monthName)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?![\\p{N}:])", as: (Substring, Substring, Substring).self)
    /// "30 November", "30th of Nov".
    nonisolated(unsafe) private static let dayMonth = try! Regex(
        "(?i)(?:^|[^\\p{N}.,:])(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?\(monthName)\\b", as: (Substring, Substring, Substring).self)

    /// "$218", "€ 1,299.00", "US$218".
    nonisolated(unsafe) private static let symbolMoney = #/[$€£¥₪]\s?(\d[\d,]*(?:\.\d+)?)/#
    /// "218 USD", "218€", "120 euros".
    nonisolated(unsafe) private static let codeMoney =
        #/(?i)(?:^|[^\p{L}\p{N}.,])(\d[\d,]*(?:\.\d+)?)\s?(?:[$€£¥₪]|(?:usd|eur|gbp|ils|nis|chf|dollars?|euros?|shekels?)(?![\p{L}]))/#

    /// "9h 15", "9h15m", "9 hours 15 minutes", "2 hours".
    nonisolated(unsafe) private static let hoursMinutes =
        #/(?i)(?:^|[^\p{L}\p{N}.,:])(\d+(?:\.\d+)?)\s*(?:h|hrs?|hours?)(?![\p{L}])(?:\s*(?:and\s+)?(\d{1,2})(?![\p{N}])\s*(?:m(?:in(?:ute)?s?)?(?![\p{L}]))?)?/#
    /// "45 min", "5m", "3 days", "12 km", "20%".
    nonisolated(unsafe) private static let measure =
        #/(?i)(?:^|[^\p{L}\p{N}.,:])(\d[\d,]*(?:\.\d+)?)\s?(min(?:ute)?s?|m|d|days?|nights?|weeks?|wks?|km|kms|kilomet(?:er|re)s?|mi|miles?|kgs?|kilos?|lbs?|%|percent|°[cf]?|degrees?)(?![\p{L}])/#
}
