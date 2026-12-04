import Foundation

/// Opinionated prioritization and planning logic for reminders.
///
/// These functions are intentionally pure (no EventKit dependency) so the
/// "get-it-done" behavior can be reasoned about and unit-tested in isolation.
/// They encode Agenda's point of view: surface what is overdue or due today,
/// honor explicit next actions, and gently defer `#someday-maybe` / `#waiting-on`.
public enum Planner {

    // MARK: - Next Action Ranking

    /// Ranks incomplete reminders by how good a "next action" each one is.
    ///
    /// Higher-scoring reminders come first. Completed reminders are excluded.
    ///
    /// - Parameters:
    ///   - reminders: The reminders to rank.
    ///   - now: The reference time (injectable for testing).
    /// - Returns: Incomplete reminders ordered best-first.
    public static func rankNextActions(_ reminders: [Reminder], now: Date = Date()) -> [Reminder] {
        reminders
            .filter { !$0.isCompleted }
            .sorted { lhs, rhs in
                let lScore = score(lhs, now: now)
                let rScore = score(rhs, now: now)
                if lScore != rScore {
                    return lScore > rScore
                }
                // Tie-break: soonest due date first, then alphabetically by title.
                switch (effectiveDue(lhs, now: now), effectiveDue(rhs, now: now)) {
                case (let l?, let r?) where l != r:
                    return l < r
                case (nil, _?):
                    return false
                case (_?, nil):
                    return true
                default:
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
            }
    }

    /// Scores a single reminder for next-action ranking.
    ///
    /// Exposed internally so the weighting can be unit-tested directly.
    static func score(_ reminder: Reminder, now: Date) -> Int {
        var score = 0
        let calendar = Calendar.current

        if let due = effectiveDue(reminder, now: now) {
            if due < calendar.startOfDay(for: now) {
                score += 1000          // overdue
            } else if calendar.isDate(due, inSameDayAs: now) {
                score += 500           // due today
            } else {
                score += 100           // scheduled for later
            }
        }

        if reminder.tags.contains(.nextAction) {
            score += 250
        }

        switch reminder.priorityLevel {
        case .high: score += 60
        case .medium: score += 40
        case .low: score += 20
        case .none: score += 0
        }

        // Deliberately push deferred / blocked work down the list.
        if reminder.tags.contains(.somedayMaybe) {
            score -= 500
        }
        if reminder.tags.contains(.waitingOn) {
            score -= 300
        }

        return score
    }

    /// The due date used for ranking. A missed routine is not a debt: it counts
    /// from the next date it comes round, never from the occurrence it missed.
    static func effectiveDue(_ reminder: Reminder, now: Date) -> Date? {
        guard let due = reminder.dueDate, let recurrence = reminder.recurrence else {
            return reminder.dueDate
        }
        return recurrence.nextDate(from: due, onOrAfter: now)
    }

    // MARK: - Daily 3-3-3 Plan

    /// Builds a structured day from incomplete reminders using the 3-3-3 framework.
    ///
    /// - Parameters:
    ///   - reminders: The reminders to plan from.
    ///   - now: The reference time (injectable for testing).
    /// - Returns: A `DayPlan` describing the recommended shape of the day.
    public static func planDay(_ reminders: [Reminder], now: Date = Date()) -> DayPlan {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)

        let ranked = rankNextActions(reminders.filter { !$0.isRoutine }, now: now)
        let routines = splitRoutines(reminders, now: now)

        let overdue = ranked.filter { reminder in
            guard let due = reminder.dueDate else { return false }
            return due < startOfToday
        }

        let dueToday = ranked.filter { reminder in
            guard let due = reminder.dueDate else { return false }
            return calendar.isDate(due, inSameDayAs: now)
        }

        let deepWork = Array(ranked.filter { $0.tags.contains(.deepWork) }.prefix(3))
        let quickTasks = Array(ranked.filter { $0.tags.contains(.quickTask) }.prefix(3))
        let maintenance = Array(ranked.filter { $0.tags.contains(.maintenance) }.prefix(3))

        return DayPlan(
            focus: ranked.first,
            overdue: overdue,
            dueToday: dueToday,
            deepWork: deepWork,
            quickTasks: quickTasks,
            maintenance: maintenance,
            routinesToday: routines.today,
            missedRoutines: routines.missed
        )
    }

    // MARK: - Routines

    /// Splits open routines (repeating reminders) into those to do today and
    /// those that were missed.
    ///
    /// A missed routine is never "overdue": it carries the next date it comes
    /// round again. One whose next date is today is simply due today.
    static func splitRoutines(
        _ reminders: [Reminder],
        now: Date
    ) -> (today: [Reminder], missed: [MissedRoutine]) {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        var today: [Reminder] = []
        var missed: [MissedRoutine] = []

        let routines = reminders
            .filter { !$0.isCompleted && $0.isRoutine && $0.dueDate != nil }
            .sorted { ($0.dueDate ?? now) < ($1.dueDate ?? now) }
        for routine in routines {
            guard let due = routine.dueDate, let recurrence = routine.recurrence else { continue }
            if calendar.isDate(due, inSameDayAs: now) {
                today.append(routine)
            } else if due < startOfToday {
                let next = recurrence.nextDate(from: due, onOrAfter: now, calendar: calendar)
                if calendar.isDate(next, inSameDayAs: now) {
                    today.append(routine)
                } else {
                    missed.append(MissedRoutine(reminder: routine, nextDue: next))
                }
            }
        }
        // Soonest next date first, so a capped list keeps the ones coming round soonest.
        return (today, missed.sorted { $0.nextDue < $1.nextDue })
    }

    // MARK: - Weekly Review

    /// Produces a GTD-style review of the inbox and open loops.
    ///
    /// - Parameters:
    ///   - reminders: The reminders to review.
    ///   - now: The reference time (injectable for testing).
    ///   - staleAfterDays: How old an `#inbox` item must be to count as stale.
    /// - Returns: A `ReviewReport` grouping items that need attention.
    public static func review(
        _ reminders: [Reminder],
        now: Date = Date(),
        staleAfterDays: Int = 7
    ) -> ReviewReport {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let staleCutoff = calendar.date(byAdding: .day, value: -staleAfterDays, to: now) ?? now

        let open = reminders.filter { !$0.isCompleted }
        let routines = open.filter(\.isRoutine)
        let tasks = open.filter { !$0.isRoutine }

        // Items with no GTD context tag at all — they have not been clarified.
        // Items on reference or routine lists (Shopping, Automations, …) are not
        // tasks waiting to be clarified, so they are counted per list instead of
        // listed one by one.
        var unclarified: [Reminder] = []
        var nonTaskLists: [String: Int] = [:]
        for reminder in tasks where reminder.tags.allSatisfy({ !$0.isGTDContext }) {
            if isNonTaskList(reminder.listName) {
                nonTaskLists[reminder.listName, default: 0] += 1
            } else {
                unclarified.append(reminder)
            }
        }

        let staleInbox = open.filter { reminder in
            guard reminder.tags.contains(.inbox), let created = reminder.createdDate else {
                return false
            }
            return created < staleCutoff
        }

        let waitingOn = open.filter { $0.tags.contains(.waitingOn) }

        let overdue = tasks.filter { reminder in
            guard let due = reminder.dueDate else { return false }
            return due < startOfToday
        }

        let somedayMaybe = open.filter { $0.tags.contains(.somedayMaybe) }

        return ReviewReport(
            unclarified: unclarified,
            staleInbox: staleInbox,
            waitingOn: waitingOn,
            overdue: overdue,
            somedayMaybe: somedayMaybe,
            openCount: open.count,
            nonTaskLists: nonTaskLists,
            routineCount: routines.count,
            missedRoutines: splitRoutines(routines, now: now).missed
        )
    }

    // MARK: - List Kinds

    /// Words in a list name that mark it as a reference or routine list rather
    /// than a list of tasks: shopping and wish lists, packing lists, media to
    /// read or watch, ideas, and recurring chores.
    static let nonTaskListKeywords = [
        "shopping", "grocery", "groceries", "wishlist", "wish list", "wants", "gift",
        "packing", "book", "movie", "reading list", "watch list", "watchlist",
        "idea", "someday", "routine", "chore", "recurring", "automation", "habit"
    ]

    /// Whether a list holds reference items or recurring chores rather than
    /// tasks that need clarifying (e.g. "Shopping", "Automations").
    public static func isNonTaskList(_ listName: String) -> Bool {
        TagInference.containsAny(listName, nonTaskListKeywords)
    }

    // MARK: - Output Helpers

    /// Default number of items shown per section in planning results.
    public static let defaultSectionLimit = 5

    /// Encodes the first `limit` reminders as summaries, skipping ids in `exclude`.
    static func section(
        _ reminders: [Reminder],
        limit: Int,
        excluding exclude: Set<String> = []
    ) -> JSONValue {
        .array(
            reminders
                .filter { !exclude.contains($0.id) }
                .prefix(max(0, limit))
                .map { $0.toSummaryJSONValue() }
        )
    }
}

// MARK: - Day Plan

/// A structured plan for the day following the 3-3-3 framework.
public struct DayPlan: Sendable {
    /// The single best next action to start with, if any.
    public let focus: Reminder?
    /// Reminders whose due date is before today.
    public let overdue: [Reminder]
    /// Reminders due today.
    public let dueToday: [Reminder]
    /// Up to three `#deep-work` items.
    public let deepWork: [Reminder]
    /// Up to three `#quick-task` items.
    public let quickTasks: [Reminder]
    /// Up to three `#maintenance` items.
    public let maintenance: [Reminder]
    /// Routines (repeating reminders) to do today. Kept out of every other section.
    public let routinesToday: [Reminder]
    /// Routines that were missed, with the next date each comes round again.
    public let missedRoutines: [MissedRoutine]

    public init(
        focus: Reminder?,
        overdue: [Reminder],
        dueToday: [Reminder],
        deepWork: [Reminder],
        quickTasks: [Reminder],
        maintenance: [Reminder],
        routinesToday: [Reminder] = [],
        missedRoutines: [MissedRoutine] = []
    ) {
        self.focus = focus
        self.overdue = overdue
        self.dueToday = dueToday
        self.deepWork = deepWork
        self.quickTasks = quickTasks
        self.maintenance = maintenance
        self.routinesToday = routinesToday
        self.missedRoutines = missedRoutines
    }

    /// Most routines shown for today.
    public static let routineLimit = 3

    /// Converts the plan to a JSONValue for MCP responses.
    ///
    /// Each item appears once: the focus item is not repeated in the other
    /// sections. Overdue and due-today show up to `limit` items, with their full
    /// counts in `counts`. The 3-3-3 sections are already capped at three.
    public func toJSONValue(limit: Int = Planner.defaultSectionLimit) -> JSONValue {
        let shown: Set<String> = focus.map { Set([$0.id]) } ?? []
        var dict: [String: JSONValue] = [
            "counts": .object([
                "overdue": .int(overdue.count),
                "dueToday": .int(dueToday.count),
                "routinesToday": .int(routinesToday.count)
            ]),
            "overdue": Planner.section(overdue, limit: limit, excluding: shown),
            "dueToday": Planner.section(dueToday, limit: limit, excluding: shown),
            "deepWork": Planner.section(deepWork, limit: 3, excluding: shown),
            "quickTasks": Planner.section(quickTasks, limit: 3, excluding: shown),
            "maintenance": Planner.section(maintenance, limit: 3, excluding: shown),
            "routines": .object([
                "today": Planner.section(routinesToday, limit: Self.routineLimit),
                "missed": .array(missedRoutines.map { $0.toJSONValue() })
            ])
        ]
        if let focus = focus {
            dict["focus"] = focus.toSummaryJSONValue()
        }
        return .object(dict)
    }
}

// MARK: - Review Report

/// A GTD-style review grouping reminders that need attention.
public struct ReviewReport: Sendable {
    /// Open reminders with no GTD context tag (not yet clarified).
    public let unclarified: [Reminder]
    /// `#inbox` items older than the staleness threshold.
    public let staleInbox: [Reminder]
    /// `#waiting-on` items to follow up on.
    public let waitingOn: [Reminder]
    /// Overdue reminders.
    public let overdue: [Reminder]
    /// `#someday-maybe` items to reconsider.
    public let somedayMaybe: [Reminder]
    /// Number of open reminders reviewed.
    public let openCount: Int
    /// Untagged open reminders on reference or routine lists, counted by list.
    public let nonTaskLists: [String: Int]
    /// Open routines (repeating reminders). They are never overdue or unclarified.
    public let routineCount: Int
    /// Routines whose last occurrence was missed.
    public let missedRoutines: [MissedRoutine]

    public init(
        unclarified: [Reminder],
        staleInbox: [Reminder],
        waitingOn: [Reminder],
        overdue: [Reminder],
        somedayMaybe: [Reminder],
        openCount: Int = 0,
        nonTaskLists: [String: Int] = [:],
        routineCount: Int = 0,
        missedRoutines: [MissedRoutine] = []
    ) {
        self.unclarified = unclarified
        self.staleInbox = staleInbox
        self.waitingOn = waitingOn
        self.overdue = overdue
        self.somedayMaybe = somedayMaybe
        self.openCount = openCount
        self.nonTaskLists = nonTaskLists
        self.routineCount = routineCount
        self.missedRoutines = missedRoutines
    }

    /// Converts the report to a JSONValue for MCP responses.
    ///
    /// Each section shows up to `limit` items, most urgent first, and `counts`
    /// carries the totals. An item already listed under `overdue` is not repeated
    /// under `unclarified`. `unclarifiedByList` says where the unclarified items
    /// live, and `notTaskLists` counts items on reference or routine lists that
    /// were left out on purpose.
    public func toJSONValue(limit: Int = Planner.defaultSectionLimit) -> JSONValue {
        let overdueShown = Set(overdue.prefix(max(0, limit)).map(\.id))

        var byList: [String: Int] = [:]
        for reminder in unclarified {
            byList[reminder.listName, default: 0] += 1
        }

        return .object([
            "counts": .object([
                "open": .int(openCount),
                "unclarified": .int(unclarified.count),
                "staleInbox": .int(staleInbox.count),
                "waitingOn": .int(waitingOn.count),
                "overdue": .int(overdue.count),
                "somedayMaybe": .int(somedayMaybe.count),
                "routines": .int(routineCount),
                "missedRoutines": .int(missedRoutines.count)
            ]),
            "overdue": Planner.section(overdue, limit: limit),
            "staleInbox": Planner.section(staleInbox, limit: limit),
            "waitingOn": Planner.section(waitingOn, limit: limit),
            "unclarified": Planner.section(unclarified, limit: limit, excluding: overdueShown),
            "somedayMaybe": Planner.section(somedayMaybe, limit: limit),
            "unclarifiedByList": .object(byList.mapValues { .int($0) }),
            "notTaskLists": .object(nonTaskLists.mapValues { .int($0) }),
            "missedRoutines": .array(missedRoutines.prefix(max(0, limit)).map { $0.toJSONValue() })
        ])
    }
}

// MARK: - Missed Routine

/// A routine whose occurrence passed without being done.
public struct MissedRoutine: Sendable {
    public let reminder: Reminder
    /// The next date the routine comes round again.
    public let nextDue: Date

    public init(reminder: Reminder, nextDue: Date) {
        self.reminder = reminder
        self.nextDue = nextDue
    }

    /// Just enough to mention it: id, title, how it repeats, and when it is next due.
    public func toJSONValue() -> JSONValue {
        var dict: [String: JSONValue] = [
            "id": .string(reminder.id),
            "title": .string(reminder.title),
            "nextDue": .string(DateHelpers.formatISO8601(nextDue))
        ]
        if let recurrence = reminder.recurrence {
            dict["repeats"] = .string(recurrence.description)
        }
        return .object(dict)
    }
}
