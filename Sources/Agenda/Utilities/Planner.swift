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
                switch (lhs.dueDate, rhs.dueDate) {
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

        if let due = reminder.dueDate {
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

        let ranked = rankNextActions(reminders, now: now)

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
            maintenance: maintenance
        )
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

        // Items with no GTD context tag at all — they have not been clarified.
        // Items on reference or routine lists (Shopping, Automations, …) are not
        // tasks waiting to be clarified, so they are counted per list instead of
        // listed one by one.
        var unclarified: [Reminder] = []
        var nonTaskLists: [String: Int] = [:]
        for reminder in open where reminder.tags.allSatisfy({ !$0.isGTDContext }) {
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

        let overdue = open.filter { reminder in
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
            nonTaskLists: nonTaskLists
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

    public init(
        focus: Reminder?,
        overdue: [Reminder],
        dueToday: [Reminder],
        deepWork: [Reminder],
        quickTasks: [Reminder],
        maintenance: [Reminder]
    ) {
        self.focus = focus
        self.overdue = overdue
        self.dueToday = dueToday
        self.deepWork = deepWork
        self.quickTasks = quickTasks
        self.maintenance = maintenance
    }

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
                "dueToday": .int(dueToday.count)
            ]),
            "overdue": Planner.section(overdue, limit: limit, excluding: shown),
            "dueToday": Planner.section(dueToday, limit: limit, excluding: shown),
            "deepWork": Planner.section(deepWork, limit: 3, excluding: shown),
            "quickTasks": Planner.section(quickTasks, limit: 3, excluding: shown),
            "maintenance": Planner.section(maintenance, limit: 3, excluding: shown)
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

    public init(
        unclarified: [Reminder],
        staleInbox: [Reminder],
        waitingOn: [Reminder],
        overdue: [Reminder],
        somedayMaybe: [Reminder],
        openCount: Int = 0,
        nonTaskLists: [String: Int] = [:]
    ) {
        self.unclarified = unclarified
        self.staleInbox = staleInbox
        self.waitingOn = waitingOn
        self.overdue = overdue
        self.somedayMaybe = somedayMaybe
        self.openCount = openCount
        self.nonTaskLists = nonTaskLists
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
                "somedayMaybe": .int(somedayMaybe.count)
            ]),
            "overdue": Planner.section(overdue, limit: limit),
            "staleInbox": Planner.section(staleInbox, limit: limit),
            "waitingOn": Planner.section(waitingOn, limit: limit),
            "unclarified": Planner.section(unclarified, limit: limit, excluding: overdueShown),
            "somedayMaybe": Planner.section(somedayMaybe, limit: limit),
            "unclarifiedByList": .object(byList.mapValues { .int($0) }),
            "notTaskLists": .object(nonTaskLists.mapValues { .int($0) })
        ])
    }
}
