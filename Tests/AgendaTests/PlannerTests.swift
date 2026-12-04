import XCTest
@testable import Agenda

final class PlannerTests: XCTestCase {

    // Fixed reference time for deterministic tests: 2026-06-16 12:00 local.
    private let now: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 16
        components.hour = 12
        components.minute = 0
        return Calendar.current.date(from: components) ?? Date()
    }()

    private func makeReminder(
        id: String,
        title: String = "Task",
        dueDate: Date? = nil,
        isCompleted: Bool = false,
        priority: Int = 0,
        tags: [String] = [],
        createdDate: Date? = nil,
        listName: String = "Inbox",
        notes: String? = nil,
        recurrence: Recurrence? = nil
    ) -> Reminder {
        Reminder(
            id: id,
            title: title,
            notes: notes,
            dueDate: dueDate,
            isCompleted: isCompleted,
            priority: priority,
            listName: listName,
            listId: "list-1",
            tags: tags.map { Tag(name: $0) },
            createdDate: createdDate,
            recurrence: recurrence
        )
    }

    private func daysFromNow(_ days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
    }

    // MARK: - Ranking

    func testRankExcludesCompleted() {
        let reminders = [
            makeReminder(id: "1", dueDate: daysFromNow(-1), isCompleted: true),
            makeReminder(id: "2", dueDate: daysFromNow(-1))
        ]
        let ranked = Planner.rankNextActions(reminders, now: now)
        XCTAssertEqual(ranked.map { $0.id }, ["2"])
    }

    func testOverdueRanksAboveDueToday() {
        let overdue = makeReminder(id: "overdue", dueDate: daysFromNow(-2))
        let dueToday = makeReminder(id: "today", dueDate: now)
        let ranked = Planner.rankNextActions([dueToday, overdue], now: now)
        XCTAssertEqual(ranked.first?.id, "overdue")
    }

    func testNextActionTagBeatsUntagged() {
        let tagged = makeReminder(id: "tagged", tags: ["next-action"])
        let untagged = makeReminder(id: "untagged")
        let ranked = Planner.rankNextActions([untagged, tagged], now: now)
        XCTAssertEqual(ranked.first?.id, "tagged")
    }

    func testSomedayMaybeIsDeprioritized() {
        let someday = makeReminder(id: "someday", priority: 1, tags: ["someday-maybe"])
        let normal = makeReminder(id: "normal")
        let ranked = Planner.rankNextActions([someday, normal], now: now)
        XCTAssertEqual(ranked.last?.id, "someday")
    }

    func testPriorityBreaksTieAmongUntaggedDatelessTasks() {
        let high = makeReminder(id: "high", priority: 1)
        let low = makeReminder(id: "low", priority: 9)
        let ranked = Planner.rankNextActions([low, high], now: now)
        XCTAssertEqual(ranked.first?.id, "high")
    }

    // MARK: - Day Plan

    func testPlanDayBucketsByFrameworkTags() {
        let reminders = [
            makeReminder(id: "deep", tags: ["deep-work"]),
            makeReminder(id: "quick", tags: ["quick-task"]),
            makeReminder(id: "maint", tags: ["maintenance"]),
            makeReminder(id: "overdue", dueDate: daysFromNow(-1)),
            makeReminder(id: "today", dueDate: now)
        ]
        let plan = Planner.planDay(reminders, now: now)

        XCTAssertEqual(plan.deepWork.map { $0.id }, ["deep"])
        XCTAssertEqual(plan.quickTasks.map { $0.id }, ["quick"])
        XCTAssertEqual(plan.maintenance.map { $0.id }, ["maint"])
        XCTAssertEqual(plan.overdue.map { $0.id }, ["overdue"])
        XCTAssertEqual(plan.dueToday.map { $0.id }, ["today"])
        XCTAssertEqual(plan.focus?.id, "overdue")
    }

    func testPlanDayCapsBucketsAtThree() {
        let reminders = (1...5).map { makeReminder(id: "d\($0)", tags: ["deep-work"]) }
        let plan = Planner.planDay(reminders, now: now)
        XCTAssertEqual(plan.deepWork.count, 3)
    }

    // MARK: - Review

    func testReviewFlagsUnclarifiedAndStaleInbox() {
        let reminders = [
            makeReminder(id: "unclarified"),
            makeReminder(id: "clarified", tags: ["next-action"]),
            makeReminder(id: "stale", tags: ["inbox"], createdDate: daysFromNow(-30)),
            makeReminder(id: "fresh", tags: ["inbox"], createdDate: daysFromNow(-1))
        ]
        let report = Planner.review(reminders, now: now, staleAfterDays: 7)

        XCTAssertTrue(report.unclarified.contains { $0.id == "unclarified" })
        XCTAssertFalse(report.unclarified.contains { $0.id == "clarified" })
        XCTAssertEqual(report.staleInbox.map { $0.id }, ["stale"])
    }

    func testReviewGroupsWaitingAndOverdue() {
        let reminders = [
            makeReminder(id: "waiting", tags: ["waiting-on"]),
            makeReminder(id: "overdue", dueDate: daysFromNow(-3)),
            makeReminder(id: "someday", tags: ["someday-maybe"])
        ]
        let report = Planner.review(reminders, now: now)

        XCTAssertEqual(report.waitingOn.map { $0.id }, ["waiting"])
        XCTAssertEqual(report.overdue.map { $0.id }, ["overdue"])
        XCTAssertEqual(report.somedayMaybe.map { $0.id }, ["someday"])
    }

    // MARK: - Compact output

    private func object(_ value: JSONValue) -> [String: JSONValue] {
        value.objectValue ?? [:]
    }

    private func ids(_ value: JSONValue?) -> [String] {
        (value?.arrayValue ?? []).compactMap { $0.objectValue?["id"]?.stringValue }
    }

    func testReviewCountsReferenceListsInsteadOfListingThem() {
        let reminders = [
            makeReminder(id: "jeans", listName: "Shopping"),
            makeReminder(id: "trash", listName: "Automations"),
            makeReminder(id: "call", listName: "Life")
        ]
        let report = Planner.review(reminders, now: now)
        XCTAssertEqual(report.unclarified.map { $0.id }, ["call"])
        XCTAssertEqual(report.nonTaskLists, ["Shopping": 1, "Automations": 1])
    }

    func testIsNonTaskList() {
        XCTAssertTrue(Planner.isNonTaskList("Shopping"))
        XCTAssertTrue(Planner.isNonTaskList("Automations"))
        XCTAssertTrue(Planner.isNonTaskList("Gift ideas"))
        XCTAssertFalse(Planner.isNonTaskList("Inbox"))
        XCTAssertFalse(Planner.isNonTaskList("Business Platform"))
    }

    func testReviewJSONCapsSectionsAndDedupesOverdue() {
        var reminders = (1...12).map { makeReminder(id: "u\($0)") }
        reminders.append(makeReminder(id: "late", dueDate: daysFromNow(-2)))
        let json = object(Planner.review(reminders, now: now).toJSONValue(limit: 5))

        XCTAssertEqual(ids(json["overdue"]), ["late"])
        let unclarified = ids(json["unclarified"])
        XCTAssertEqual(unclarified.count, 5)
        XCTAssertFalse(unclarified.contains("late"))
        XCTAssertEqual(object(json["counts"] ?? .null)["unclarified"]?.intValue, 13)
        XCTAssertEqual(object(json["unclarifiedByList"] ?? .null)["Inbox"]?.intValue, 13)
    }

    func testPlanJSONDoesNotRepeatFocus() {
        let reminders = [
            makeReminder(id: "late-deep", dueDate: daysFromNow(-1), tags: ["deep-work"]),
            makeReminder(id: "deep2", tags: ["deep-work"])
        ]
        let json = object(Planner.planDay(reminders, now: now).toJSONValue())
        XCTAssertEqual(object(json["focus"] ?? .null)["id"]?.stringValue, "late-deep")
        XCTAssertEqual(ids(json["overdue"]), [])
        XCTAssertEqual(ids(json["deepWork"]), ["deep2"])
        XCTAssertEqual(object(json["counts"] ?? .null)["overdue"]?.intValue, 1)
    }

    func testSummaryDropsNoiseAndTruncatesNotes() {
        let longNotes = String(repeating: "a", count: 300) + " #next-action"
        let summary = object(makeReminder(id: "x", tags: ["next-action"], notes: longNotes).toSummaryJSONValue())
        XCTAssertNil(summary["listId"])
        XCTAssertNil(summary["createdDate"])
        XCTAssertNil(summary["isCompleted"])
        XCTAssertNil(summary["priority"])
        XCTAssertEqual(summary["notes"]?.stringValue?.count, Reminder.summaryNotesLimit + 1)
        XCTAssertEqual(summary["tags"]?.arrayValue?.count, 1)
    }

    func testToolJSONIsCompact() {
        let result = ToolResult.json(.object(["a": .int(1), "b": .array([.string("x/y")])]))
        guard case .text(let text) = result.content.first else { return XCTFail("expected text") }
        XCTAssertEqual(text, #"{"a":1,"b":["x/y"]}"#)
    }

    // MARK: - Routines

    private let weekly = Recurrence(frequency: .weekly)

    func testMissedRoutineIsNotOverdue() {
        let chore = makeReminder(id: "trash", dueDate: daysFromNow(-3), listName: "Automations", recurrence: weekly)
        let task = makeReminder(id: "task", dueDate: daysFromNow(-1))
        let plan = Planner.planDay([chore, task], now: now)

        XCTAssertEqual(plan.overdue.map(\.id), ["task"])
        XCTAssertEqual(plan.focus?.id, "task")
        XCTAssertEqual(plan.missedRoutines.map(\.reminder.id), ["trash"])
        // Weekly, 3 days late: comes round again in 4 days.
        XCTAssertTrue(Calendar.current.isDate(plan.missedRoutines[0].nextDue, inSameDayAs: daysFromNow(4)))
    }

    func testRoutineDueTodayGoesToRoutinesNotDueToday() {
        let chore = makeReminder(id: "plants", dueDate: now, recurrence: weekly)
        let plan = Planner.planDay([chore], now: now)

        XCTAssertEqual(plan.routinesToday.map(\.id), ["plants"])
        XCTAssertTrue(plan.dueToday.isEmpty)
        XCTAssertNil(plan.focus)
    }

    func testMissedDailyRoutineIsDueTodayAgain() {
        let habit = makeReminder(id: "stretch", dueDate: daysFromNow(-2), recurrence: Recurrence(frequency: .daily))
        let plan = Planner.planDay([habit], now: now)

        XCTAssertEqual(plan.routinesToday.map(\.id), ["stretch"])
        XCTAssertTrue(plan.missedRoutines.isEmpty)
    }

    func testMissedRoutineRanksBelowOverdueTask() {
        let chore = makeReminder(id: "chore", dueDate: daysFromNow(-5), recurrence: weekly)
        let task = makeReminder(id: "task", dueDate: daysFromNow(-1))
        XCTAssertEqual(Planner.rankNextActions([chore, task], now: now).first?.id, "task")
    }

    func testReviewCountsRoutinesApart() {
        let chore = makeReminder(id: "compost", dueDate: daysFromNow(-10), listName: "Chores list", recurrence: weekly)
        let task = makeReminder(id: "task", dueDate: daysFromNow(-1))
        let report = Planner.review([chore, task], now: now)

        XCTAssertEqual(report.overdue.map(\.id), ["task"])
        XCTAssertFalse(report.unclarified.contains { $0.id == "compost" })
        XCTAssertEqual(report.routineCount, 1)
        XCTAssertEqual(report.missedRoutines.map(\.reminder.id), ["compost"])
    }

    // MARK: - Recurrence

    func testRecurrenceParseAndDescription() throws {
        XCTAssertNil(try Recurrence.parse("none"))
        XCTAssertEqual(try Recurrence.parse("weekly", every: 2)?.description, "Every 2 weeks")
        XCTAssertEqual(try Recurrence.parse("weekdays")?.description, "Every weekday")
        XCTAssertThrowsError(try Recurrence.parse("fortnightly"))
    }

    func testMonthlyNextDateKeepsDayOfMonth() {
        var c = DateComponents()
        c.year = 2026; c.month = 1; c.day = 31; c.hour = 9
        let due = Calendar.current.date(from: c)!
        let next = Recurrence(frequency: .monthly).nextDate(from: due, onOrAfter: now)
        // From 2026-06-16, the next 31st-anchored occurrence is 2026-06-30 (June has 30 days).
        let parts = Calendar.current.dateComponents([.month, .day, .hour], from: next)
        XCTAssertEqual(parts.month, 6)
        XCTAssertEqual(parts.day, 30)
        XCTAssertEqual(parts.hour, 9)
    }

    func testWeekdayRoutineNextDate() {
        // now is Tuesday 2026-06-16; a Monday-only routine due last Monday is next due on 2026-06-22.
        let monday = daysFromNow(-1)
        let next = Recurrence(frequency: .weekly, weekdays: [2]).nextDate(from: daysFromNow(-8), onOrAfter: now)
        XCTAssertEqual(Calendar.current.component(.weekday, from: monday), 2)
        XCTAssertTrue(Calendar.current.isDate(next, inSameDayAs: daysFromNow(6)))
    }

    func testMissedRoutineDoesNotBeatLaterOrUndatedTasks() {
        // Weekly chore missed 5 days ago comes round in 2 days; a task due tomorrow is sooner.
        let chore = makeReminder(id: "chore", dueDate: daysFromNow(-5), recurrence: weekly)
        let tomorrow = makeReminder(id: "tomorrow", dueDate: daysFromNow(1))
        XCTAssertEqual(Planner.rankNextActions([chore, tomorrow], now: now).first?.id, "tomorrow")
    }

    func testMissedRoutinesSortBySoonestNextDue() {
        // Missed yearly (next due months away) is older than a missed weekly (next due in days).
        let yearly = makeReminder(id: "yearly", dueDate: daysFromNow(-30), recurrence: Recurrence(frequency: .yearly))
        let weeklyChore = makeReminder(id: "weekly", dueDate: daysFromNow(-3), recurrence: weekly)
        let missed = Planner.splitRoutines([yearly, weeklyChore], now: now).missed
        XCTAssertEqual(missed.map(\.reminder.id), ["weekly", "yearly"])
    }
}
