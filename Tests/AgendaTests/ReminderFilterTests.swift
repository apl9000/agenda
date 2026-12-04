import XCTest
@testable import Agenda

final class ReminderFilterTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reminder(_ id: String, dueInDays: Int?, completed: Bool = false) -> Reminder {
        Reminder(
            id: id,
            title: id,
            dueDate: dueInDays.map { now.addingTimeInterval(Double($0) * 86_400) },
            isCompleted: completed,
            listName: "Inbox",
            listId: "list-1"
        )
    }

    private var sample: [Reminder] {
        [
            reminder("past", dueInDays: -3),
            reminder("soon", dueInDays: 1),
            reminder("later", dueInDays: 10),
            reminder("undated", dueInDays: nil),
            reminder("done", dueInDays: -1, completed: true)
        ]
    }

    func testDueBeforeAloneIsApplied() {
        var filter = ReminderFilter(isCompleted: false)
        filter.dueBefore = now.addingTimeInterval(2 * 86_400)
        let ids = RemindersManager.applyFilter(filter, to: sample).map(\.id)
        XCTAssertEqual(ids, ["past", "soon"])
    }

    func testDueAfterAloneIsApplied() {
        var filter = ReminderFilter(isCompleted: false)
        filter.dueAfter = now
        let ids = RemindersManager.applyFilter(filter, to: sample).map(\.id)
        XCTAssertEqual(ids, ["soon", "later"])
    }

    func testDateRangeHonoursCompletedTrue() {
        var filter = ReminderFilter(isCompleted: true)
        filter.dueAfter = now.addingTimeInterval(-2 * 86_400)
        filter.dueBefore = now
        let ids = RemindersManager.applyFilter(filter, to: sample).map(\.id)
        XCTAssertEqual(ids, ["done"])
    }

    func testUndatedRemindersNeverMatchDateBounds() {
        var filter = ReminderFilter()
        filter.dueBefore = now.addingTimeInterval(365 * 86_400)
        let ids = RemindersManager.applyFilter(filter, to: sample).map(\.id)
        XCTAssertFalse(ids.contains("undated"))
    }

    func testRequireParseThrowsOnGarbage() {
        XCTAssertThrowsError(try DateHelpers.requireParse("fridy at noonish", parameter: "due_before"))
        XCTAssertNoThrow(try DateHelpers.requireParse("2026-01-15", parameter: "due_before"))
    }
}
