# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- `list_reminders` applies `due_before` or `due_after` on its own; it used to ignore a single bound and return everything. A date range no longer forces incomplete reminders when `completed: true` is set.
- Tag inference matches keywords on word boundaries. "email" no longer counts as "mail" (errands), "current" as "rent" (finance), or "homepage" as "home".
- `list_reminders` and `list_events` return an invalid-params error for a date they can't parse instead of silently dropping the filter.

- Embed `Info.plist` in the `agenda` executable (`__TEXT,__info_plist`) so EventKit can read `NSCalendarsFullAccessUsageDescription`, `NSRemindersFullAccessUsageDescription`, and the legacy calendar and reminders usage strings. `Scripts/sign-adhoc.sh` (`make sign-adhoc`) replaces the linker-signed signature, which leaves that plist unbound, with `codesign --force --sign - --identifier cloud.rives.agenda`. No Developer ID.
- `check_permissions` no longer collapses `notDetermined`, `restricted`, `denied`, and a failed full-access request into `denied`. It reports the EventKit status, whether a request was attempted, and the request result or error domain and code separately.

### Added

- Routines: repeating reminders (chores, habits). Reminders show how they repeat (`repeats`), and `create_reminder` / `update_reminder` take `repeat` (`none`, `daily`, `weekdays`, `weekly`, `monthly`, `yearly`) and `repeat_every`. A repeat needs a due date.
- `plan_my_day` has a `routines` section: up to 3 routines to do today, and missed ones with the next date they come round. Routines stay out of overdue, due today, the focus item, and the 3-3-3 sections, and a missed routine no longer outranks real tasks in `whats_next`.
- `weekly_review` counts routines and lists missed ones in `missedRoutines` instead of under overdue or unclarified.
- `agenda --check-permissions` prints that diagnostic as JSON and exits, without listing events or reminders.
- Debug logs of MCP responses redact `requestError.description`. The client JSON still includes it. The Info.plist verifier requires an exact `Identifier=` line.
- macOS CI runs `otool -s __TEXT __info_plist` on the release binary and checks the embedded usage-description keys. The job runs on `macos-15` because hosted `macos-14` runners no longer schedule.
- Automatic tag inference so users never deal with hashtags. The assistant
  classifies items via structured params and Agenda fills any gaps with keyword
  heuristics:
  - Reminders gain `gtd_status`, `effort`, and `contexts` params
  - Events gain a `categories` param
  - New pure, unit-tested `TagInference` engine
- MCP server `instructions` telling the assistant to infer classifications
  silently and never surface tags/hashtags to the user
- Events now carry inferred category tags (exposed via `tags`)

### Changed

- Tool results are compact JSON instead of pretty-printed.
- `whats_next`, `plan_my_day` and `weekly_review` return compact reminder summaries (id, title, list, due date, priority, tags, a 140-character notes excerpt). Use `get_reminder` for the full record.
- `weekly_review` shows up to `limit` items per section (default 5) with totals in `counts`, does not repeat overdue items under `unclarified`, adds `unclarifiedByList`, and counts untagged items on reference or routine lists (Shopping, Automations, …) in `notTaskLists` instead of listing them.
- `plan_my_day` lists each item once (the focus item is not repeated) and caps overdue and due-today at 5 with totals in `counts`.

- Reminder/event `notes` are returned without internal #hashtags; classification
  is surfaced via the `tags` array instead
- **Breaking (pre-1.0):** `create_reminder` drops the freeform `tags` param and
  `update_reminder` drops `add_tags`/`remove_tags`, replaced by `gtd_status` /
  `effort` / `contexts`

## [0.2.0] - 2026-06-16

### Added

- List management tools:
  - `create_reminder_list` - Create a new reminder list
  - `rename_reminder_list` - Rename an existing list
  - `delete_reminder_list` - Delete a list and its reminders
- Move reminders between lists via the `list` parameter on `update_reminder`
- Bulk operations:
  - `complete_reminders` - Complete many reminders in one commit
  - `delete_reminders` - Delete many reminders in one commit
- Opinionated planning tools backed by pure, unit-tested logic:
  - `whats_next` - Recommend the single best next action
  - `plan_my_day` - Build a 3-3-3 day plan (deep work / quick / maintenance)
  - `weekly_review` - GTD-style review of unclarified, stale, waiting, and overdue items
- `check_permissions` tool to check/request Reminders & Calendar access
- 3-3-3 framework tags (`#deep-work`, `#quick-task`, `#maintenance`)
- GitHub Actions CI building and testing on macOS

### Changed

- Rewrote README for publishing (accurate tool list, real repo URLs, deduplicated)

### Fixed

- Removed force-unwraps that violated the project's no-force-unwrap rule
  (`try!` regex in `Tag`, `errors.first!` in `PermissionsHandler`)

## [0.1.0] - 2025-12-17

### Added

- Initial release
- MCP server implementation with JSON-RPC 2.0 protocol
- Reminders integration:
  - `list_reminders` - List reminders with filtering
  - `create_reminder` - Create new reminders
  - `get_reminder` - Get reminder details
  - `update_reminder` - Update existing reminders
  - `complete_reminder` - Mark reminders as complete
  - `delete_reminder` - Delete reminders
  - `list_reminder_lists` - List available reminder lists
- Calendar integration:
  - `list_events` - List calendar events
  - `create_event` - Create new events
  - `get_event` - Get event details
  - `update_event` - Update existing events
  - `delete_event` - Delete events
  - `list_calendars` - List available calendars
- Tag system with #hashtag extraction from notes
- GTD context tags support (#inbox, #next-action, #waiting-on, etc.)
- Natural language date parsing
- Actionable task title validation
- Debug logging mode
- Claude Desktop configuration support
