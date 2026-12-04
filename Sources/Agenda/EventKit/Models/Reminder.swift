import Foundation
import EventKit

/// Represents a reminder with all relevant properties.
///
/// This is the domain model for reminders, separate from Apple's EKReminder.
/// It provides a clean interface for the MCP tools and handles tag extraction.
public struct Reminder: Codable, Sendable, Identifiable {
    /// The unique identifier for the reminder.
    public let id: String

    /// The title of the reminder.
    public var title: String

    /// Notes/description for the reminder.
    public var notes: String?

    /// The due date for the reminder.
    public var dueDate: Date?

    /// Whether the reminder is completed.
    public var isCompleted: Bool

    /// The completion date if completed.
    public var completionDate: Date?

    /// The priority (0 = none, 1 = high, 5 = medium, 9 = low).
    public var priority: Int

    /// The name of the list this reminder belongs to.
    public var listName: String

    /// The identifier of the list this reminder belongs to.
    public var listId: String

    /// Tags extracted from the notes field.
    public var tags: [Tag]

    /// The creation date of the reminder.
    public let createdDate: Date?

    /// The last modification date.
    public let lastModifiedDate: Date?

    /// How the reminder repeats, if it does. A repeating reminder is a routine.
    public var recurrence: Recurrence?

    public init(
        id: String,
        title: String,
        notes: String? = nil,
        dueDate: Date? = nil,
        isCompleted: Bool = false,
        completionDate: Date? = nil,
        priority: Int = 0,
        listName: String,
        listId: String,
        tags: [Tag] = [],
        createdDate: Date? = nil,
        lastModifiedDate: Date? = nil,
        recurrence: Recurrence? = nil
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.dueDate = dueDate
        self.isCompleted = isCompleted
        self.completionDate = completionDate
        self.priority = priority
        self.listName = listName
        self.listId = listId
        self.tags = tags
        self.createdDate = createdDate
        self.lastModifiedDate = lastModifiedDate
        self.recurrence = recurrence
    }

    /// Whether this reminder repeats (a chore or habit rather than a one-off task).
    public var isRoutine: Bool { recurrence != nil }
}

// MARK: - EKReminder Conversion

extension Reminder {
    /// Creates a Reminder from an EKReminder.
    ///
    /// - Parameter ekReminder: The EventKit reminder.
    /// - Returns: A Reminder instance.
    public static func from(_ ekReminder: EKReminder) -> Reminder {
        let notes = ekReminder.notes
        let tags = notes.map { TagParser.extractTags(from: $0) } ?? []

        // Extract due date from alarm or due date components
        var dueDate: Date?
        if let dueDateComponents = ekReminder.dueDateComponents {
            dueDate = Calendar.current.date(from: dueDateComponents)
        }

        return Reminder(
            id: ekReminder.calendarItemIdentifier,
            title: ekReminder.title ?? "",
            notes: notes,
            dueDate: dueDate,
            isCompleted: ekReminder.isCompleted,
            completionDate: ekReminder.completionDate,
            priority: Int(ekReminder.priority),
            listName: ekReminder.calendar?.title ?? "Unknown",
            listId: ekReminder.calendar?.calendarIdentifier ?? "",
            tags: tags,
            createdDate: ekReminder.creationDate,
            lastModifiedDate: ekReminder.lastModifiedDate,
            recurrence: ekReminder.recurrenceRules?.first.map(Recurrence.from)
        )
    }
}

// MARK: - JSON Encoding for MCP

extension Reminder {
    /// Converts the reminder to a dictionary for JSON response.
    public func toDictionary() -> [String: JSONValue] {
        var dict: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "isCompleted": .bool(isCompleted),
            "priority": .int(priority),
            "listName": .string(listName),
            "listId": .string(listId),
            "tags": .array(tags.map { .string($0.name) })
        ]

        // Present notes without the internal #hashtags — the classification is
        // surfaced via the `tags` array, and the user should never see hashtags.
        if let notes = notes {
            let humanNotes = TagParser.removeTags(from: notes)
            if !humanNotes.isEmpty {
                dict["notes"] = .string(humanNotes)
            }
        }

        if let dueDate = dueDate {
            dict["dueDate"] = .string(DateHelpers.formatISO8601(dueDate))
        }

        if let completionDate = completionDate {
            dict["completionDate"] = .string(DateHelpers.formatISO8601(completionDate))
        }

        if let createdDate = createdDate {
            dict["createdDate"] = .string(DateHelpers.formatISO8601(createdDate))
        }

        if let lastModifiedDate = lastModifiedDate {
            dict["lastModifiedDate"] = .string(DateHelpers.formatISO8601(lastModifiedDate))
        }

        if let recurrence = recurrence {
            dict["repeats"] = .string(recurrence.description)
        }

        return dict
    }

    /// Converts to JSONValue.
    public func toJSONValue() -> JSONValue {
        .object(toDictionary())
    }

    /// Longest notes excerpt included in a summary.
    static let summaryNotesLimit = 140

    /// A compact form for planning results (`whats_next`, `plan_my_day`,
    /// `weekly_review`).
    ///
    /// It keeps what the assistant needs to talk about and act on an item
    /// (id, title, list, due date, priority, classification, a short notes
    /// excerpt) and drops list ids, timestamps, `isCompleted: false` and empty
    /// arrays. Use `get_reminder` for the full record.
    public func toSummaryJSONValue() -> JSONValue {
        var dict: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "listName": .string(listName)
        ]
        if let dueDate = dueDate {
            dict["dueDate"] = .string(DateHelpers.formatISO8601(dueDate))
        }
        if priorityLevel != .none {
            dict["priority"] = .string(priorityLevel.displayName.lowercased())
        }
        if !tags.isEmpty {
            dict["tags"] = .array(tags.map { .string($0.name) })
        }
        if let notes = notes {
            let humanNotes = TagParser.removeTags(from: notes)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !humanNotes.isEmpty {
                dict["notes"] = .string(
                    humanNotes.count > Self.summaryNotesLimit
                        ? String(humanNotes.prefix(Self.summaryNotesLimit)) + "…"
                        : humanNotes
                )
            }
        }
        if let recurrence = recurrence {
            dict["repeats"] = .string(recurrence.description)
        }
        if isCompleted {
            dict["isCompleted"] = .bool(true)
        }
        return .object(dict)
    }
}

// MARK: - Validation

extension Reminder {
    /// Validates the reminder title for actionability.
    ///
    /// Returns warnings if the title appears vague or non-actionable.
    /// This supports the GTD principle of having clear next actions.
    ///
    /// - Returns: An array of warning messages, empty if valid.
    public func validateTitle() -> [String] {
        var warnings: [String] = []

        let lowercased = title.lowercased()

        // Check for vague titles
        let vaguePatterns = [
            "stuff",
            "things",
            "misc",
            "various",
            "etc"
        ]

        for pattern in vaguePatterns {
            if lowercased.contains(pattern) {
                warnings.append("Title contains vague term '\(pattern)'. Consider being more specific.")
            }
        }

        // Check for titles that are too short
        if title.count < 3 {
            warnings.append("Title is very short. Consider adding more context.")
        }

        // Check for missing verb (GTD best practice)
        let startsWithVerb = [
            "call", "email", "send", "write", "create", "make", "buy",
            "schedule", "plan", "review", "update", "fix", "check",
            "research", "find", "get", "pick", "drop", "meet", "attend",
            "complete", "finish", "start", "begin", "draft", "prepare",
            "read", "watch", "listen", "learn", "practice", "organize",
            "clean", "sort", "file", "submit", "apply", "register",
            "book", "reserve", "cancel", "confirm", "follow", "ask"
        ].contains { lowercased.hasPrefix($0) }

        if !startsWithVerb && !lowercased.hasPrefix("@") {
            warnings.append("Consider starting with an action verb (e.g., 'Call', 'Email', 'Review').")
        }

        return warnings
    }
}

// MARK: - Priority Helpers

extension Reminder {
    /// Priority level enumeration.
    public enum PriorityLevel: Int, Sendable {
        case none = 0
        case high = 1
        case medium = 5
        case low = 9

        public var displayName: String {
            switch self {
            case .none: return "None"
            case .high: return "High"
            case .medium: return "Medium"
            case .low: return "Low"
            }
        }
    }

    /// The priority as a PriorityLevel enum.
    public var priorityLevel: PriorityLevel {
        switch priority {
        case 1...4: return .high
        case 5: return .medium
        case 6...9: return .low
        default: return .none
        }
    }
}

// MARK: - Recurrence

/// How a repeating reminder (a routine) recurs.
///
/// A small, EventKit-free mirror of `EKRecurrenceRule` covering what Agenda
/// reads and sets: a frequency, an interval, and optional weekdays.
public struct Recurrence: Codable, Sendable, Equatable {
    public enum Frequency: String, Codable, Sendable {
        case daily, weekly, monthly, yearly
    }

    public var frequency: Frequency
    /// Repeat every `interval` units of `frequency` (1 = every day/week/…).
    public var interval: Int
    /// Calendar weekday numbers (1 = Sunday … 7 = Saturday). Empty means the
    /// reminder repeats on the same day as its due date.
    public var weekdays: [Int]

    public init(frequency: Frequency, interval: Int = 1, weekdays: [Int] = []) {
        self.frequency = frequency
        self.interval = max(1, interval)
        self.weekdays = weekdays.sorted()
    }

    /// Builds a recurrence from the `repeat` tool option.
    ///
    /// - Returns: `nil` for "none"; throws for an unknown value.
    public static func parse(_ value: String, every interval: Int = 1) throws -> Recurrence? {
        switch value.lowercased() {
        case "none": return nil
        case "daily": return Recurrence(frequency: .daily, interval: interval)
        case "weekdays": return Recurrence(frequency: .weekly, interval: interval, weekdays: [2, 3, 4, 5, 6])
        case "weekly": return Recurrence(frequency: .weekly, interval: interval)
        case "monthly": return Recurrence(frequency: .monthly, interval: interval)
        case "yearly": return Recurrence(frequency: .yearly, interval: interval)
        default: throw ReminderError.invalidData("Unknown repeat '\(value)'. Use none, daily, weekdays, weekly, monthly, or yearly.")
        }
    }

    /// A short human-readable form, e.g. "Every week" or "Every 2 weeks on Mon, Thu".
    public var description: String {
        if frequency == .weekly && interval == 1 && weekdays == [2, 3, 4, 5, 6] {
            return "Every weekday"
        }
        let unit: String
        switch frequency {
        case .daily: unit = "day"
        case .weekly: unit = "week"
        case .monthly: unit = "month"
        case .yearly: unit = "year"
        }
        var text = interval == 1 ? "Every \(unit)" : "Every \(interval) \(unit)s"
        if !weekdays.isEmpty {
            let symbols = Calendar.current.shortWeekdaySymbols
            text += " on " + weekdays.compactMap { (1...7).contains($0) ? symbols[$0 - 1] : nil }
                .joined(separator: ", ")
        }
        return text
    }

    /// The first occurrence on or after the start of `day`, for a routine whose
    /// open occurrence was due at `due`. Keeps the time of day of `due`.
    public func nextDate(from due: Date, onOrAfter day: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: day)
        guard due < start else { return due }

        if !weekdays.isEmpty {
            // ponytail: takes the next matching weekday and ignores the week
            // interval (every 2 weeks on Mon behaves like every Mon); align to
            // the due date's week if bi-weekly weekday routines matter.
            let time = calendar.dateComponents([.hour, .minute], from: due)
            for offset in 0..<7 {
                guard let candidate = calendar.date(byAdding: .day, value: offset, to: start),
                      weekdays.contains(calendar.component(.weekday, from: candidate)) else { continue }
                return calendar.date(
                    bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: candidate
                ) ?? candidate
            }
        }

        let component: Calendar.Component
        switch frequency {
        case .daily: component = .day
        case .weekly: component = .weekOfYear
        case .monthly: component = .month
        case .yearly: component = .year
        }
        // Step from the original due date (not the previous step) so monthly
        // routines on the 31st do not drift to the 28th.
        var step = 1
        while step < 100_000 {
            guard let next = calendar.date(byAdding: component, value: step * interval, to: due) else { break }
            if next >= start { return next }
            step += 1
        }
        return due
    }
}

// MARK: - EventKit Recurrence Conversion

extension Recurrence {
    /// Mirrors an `EKRecurrenceRule`. Rules Agenda cannot express (e.g. "the
    /// last Friday of the month") keep their frequency and interval.
    public static func from(_ rule: EKRecurrenceRule) -> Recurrence {
        let frequency: Frequency
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        @unknown default: frequency = .weekly
        }
        let weekdays = rule.daysOfTheWeek?
            .filter { $0.weekNumber == 0 }
            .map { $0.dayOfTheWeek.rawValue } ?? []
        return Recurrence(frequency: frequency, interval: rule.interval, weekdays: weekdays)
    }

    /// The equivalent `EKRecurrenceRule`, with no end.
    public func toEKRecurrenceRule() -> EKRecurrenceRule {
        let ekFrequency: EKRecurrenceFrequency
        switch frequency {
        case .daily: ekFrequency = .daily
        case .weekly: ekFrequency = .weekly
        case .monthly: ekFrequency = .monthly
        case .yearly: ekFrequency = .yearly
        }
        let days = weekdays.compactMap { EKWeekday(rawValue: $0).map { EKRecurrenceDayOfWeek($0) } }
        return EKRecurrenceRule(
            recurrenceWith: ekFrequency,
            interval: interval,
            daysOfTheWeek: days.isEmpty ? nil : days,
            daysOfTheMonth: nil,
            monthsOfTheYear: nil,
            weeksOfTheYear: nil,
            daysOfTheYear: nil,
            setPositions: nil,
            end: nil
        )
    }
}
