# 0014. Live-safety diagnostics

- Status: Accepted
- Date: 2026-12-01

## Context

When a church reports "it froze during the second song", there is nothing to look at: the app writes no log, keeps no record of what the operator did, detects no stalled main thread outside the developer measurement, and drops the cause of an error once it becomes an alert ([the MxU study](../research/mxu-architecture.md), section 1.3). Item 3 of the reliability gate in the [roadmap](../roadmap.md) asks to log what happens, detect a stalled main thread, and let the operator build a problem report that stays on the Mac until they send it. The roadmap rules out telemetry that identifies a church, and [ADR 0013](0013-recovery.md) section 6 left diagnostics to this record.

## Decision

### 1. Logs

- **`os.Logger`, subsystem `GlobalServiceStudio`, with fixed categories:** `app` (launch, stalls, the journal itself), `library` (songs, services, the library folder), `output` (going live, clears, outputs), `media` (images and videos imported into the Media bin) and `import` (files opened from outside the library, such as OpenLyrics). A new category needs a change to this record. One owner, `Diagnostics` (`Sources/GSSApp/Diagnostics.swift`), holds them, the journal and the watchdog.
- **Every caught error is logged with its cause before it becomes an alert.** The alert's English title and the error's type, domain and code are public; the error's description is logged as private, because it can name a file, and file names are made from titles.

### 2. The journal

- **Where:** `~/Library/Application Support/GlobalServiceStudio/Diagnostics/`, never inside the library folder, so no sync tool copies it to another computer.
- **Format:** `journal.jsonl`, one JSON object per line, keys sorted, with `time` (ISO 8601, UTC, milliseconds) and `name`, and only the fields that apply: `kind` (plan item kind, `other` for a kind the app does not know), `item` (an id, kept only when it is a UUID), `slide` (index within the item), `output` (`audience`, `key` or `stage`), `ms`, `activity` (a command name or an alert's English title) and `error` (type, domain and code).
- **What it records:** launch, a slide going live, Clear Slide and Clear All, an output shown, hidden or lost with its display, a service opened or saved, a song saved, the library folder chosen, each failure that becomes an alert, each main-thread stall, and each hang (below).
- **Never recorded:** titles, lyrics or other words, notes, file contents, file names, paths of any kind (inside or outside the library) and error descriptions. Ids are the plan item's, song's or plan's id, which mean something only to someone who has the library; a service file written by hand or by another app can put words in an item's id or kind, so those are checked first.
- **Size:** a file that would pass 1 MB becomes `journal.1.jsonl` and the older files move up; 5 files are kept, at most 5 MB, about 30,000 events.
- **Off the main thread:** events are appended on the journal's own serial queue, never the main thread and never `fileQueue`, so a slow or unreachable library cannot delay them. A write that fails is dropped and logged once until a write succeeds again; the app never sees it, and the next event tries again.

### 3. The watchdog in normal use

- `MainThreadWatchdog` starts at launch and runs all session with the numbers of the [live measurement](../live-measurement.md): a ping every 50 ms, and a stall when the answer comes more than 100 ms later, six frames at 60 Hz, which the room sees on outputs that share the main thread ([ADR 0012](0012-concurrency-policy.md)).
- Its activity is the name of the operator command performed last, without its values (`nextSlide`, `saveService`), and `launch` until the first one; a stall is logged and journaled with that name and its duration once the main thread answers.
- **A hang:** a ping still unanswered after 2 s is logged and journaled once, as `hang`, with the activity and the time waited so far, while the main thread is still blocked, so a freeze the operator ends with Force Quit still leaves a record. The journal's queue does not need the main thread. If the main thread answers later, the stall is journaled too, with its full duration.
- **Cost:** twenty wake-ups per second on a utility queue. On the main thread a ping only takes a lock and reads the clock; naming the activity in `perform` costs a `Mirror` lookup of the command's name and a lock, and journaling the command a small event handed to the journal's queue. Logging and journaling a stall or a hang run on the watchdog's queue, or, for a stall answered just as the watchdog stops, on the thread that calls `stop()`. Stalls go to the journal and are not kept in memory, so the watchdog does not grow during a session. The developer measurement (`--measure-live`) runs its own watchdog and stops this one, so only one pings the main thread.

### 4. Nothing leaves the Mac

- Logs stay in the system log and the journal in its folder; nothing is sent anywhere, and the app has no network access for diagnostics.
- **Help > Report a Problem** builds `GlobalServiceStudio-Report-<UTC time>.zip` in the Downloads folder, off the main thread, and shows it in Finder; the operator decides whether and how to send it. It holds:
  - `system.txt`: the app's version, the macOS version, the architecture, the Mac's model, processors and memory, the size of each display and the preferred language. Never the Mac's name, the account's name or a path.
  - the journal's files, copied as they are, between two events.
  - the files macOS wrote for this app in `~/Library/Logs/DiagnosticReports` (crashes and hangs) in the last 30 days, copied unchanged. The system writes them, so they can hold the account's short name inside paths; the operator can open the zip before sending it.
- A report that cannot be built is logged and journaled like any other failure and becomes an alert.

## Alternatives considered

- **A crash reporting service.** Ready-made symbolication and dashboards, but it sends data about the church's Mac without the operator choosing to, needs a network, and identifies a church. Rejected by the roadmap.
- **MetricKit only.** Hang and crash diagnostics from the system for free, but they arrive after the fact, at most about once a day, and carry nothing of what the operator was doing. It can be added beside the journal later.
- **No journal, only `os.Logger`.** Cheapest, but the system log keeps a limited history, mixes every process and is hard for an operator to export; a report needs a small file the app owns.

## Consequences

- "It froze during the second song" can be matched to a stall, the command before it, and the item and slide on air.
- Every new event or failure has to fit these fields; a field that could hold a title, words or a path is refused in review. Up to 5 MB of disk, and small writes on a utility queue during a service. An error description is readable only in the system log of the Mac where it happened.
- A stall can be journaled while App Nap or a debugger pauses the app; the uptime clock keeps a sleeping Mac from counting.
