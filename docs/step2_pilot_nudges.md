# Step 2: student state and pilot nudge procedures

Written 3 December 2026. **Not yet created in BigQuery.** The procedure files have passed dry-runs. The trigger
logic was checked with read-only previews (`sql/preview/*.sql`) that read the student filter directly.

## Layout

| File | What it is |
| --- | --- |
| `sql/triggers/_student_source.sql` | Student filter and attributes (Phase 0, section 6) |
| `sql/triggers/<id>.sql` | One SELECT per nudge, with thresholds declared as `-- @param` lines |
| `sql/templates/nudge_procedure.sql.tmpl` | Steps shared by every nudge: params, previous run, roster, scope and duplicate guards, carry-forward, transaction, run log, error handling |
| `sql/templates/_roster.sql`, `_course_touch.sql`, `_next_activity.sql` | Shared fragments |
| `tools/build_procedures.py` | Generates `sql/10_*.sql`, `sql/20_sp_nudge_*.sql` and `sql/preview/*.sql`. Edit the inputs, then re-run it |

Factoring: BigQuery procedures can't take a table as an argument, so the shared part is a text template, not a
called procedure. Each generated procedure is self-contained.

## Procedure behaviour

- **`sp_nudge_refresh_student_state(p_run_date)`**: a MERGE on `campus_user_id`.
  - `first_seen_on_roster_date` is never overwritten.
  - `first_login_at` is set once: the earliest `user_logged_in` event, falling back to `users.last_login_at`.
  - A change of advisor is recorded in `previous_success_advisor` and `advisor_changed_date`. A blank advisor in SIS doesn't wipe the stored one.
  - Students who drop out of the filter get `is_active = FALSE`.
  - It refuses to run if the source returns 0 rows or has duplicate IDs.
  - It sets ON-01's `go_live_date` once, while that value is still null.
  - It logs `STUDENT_STATE` to `nudge_run_log` and re-raises on failure, so the orchestrator stops.
- **`sp_nudge_<id>(p_run_date)`**: brief section 6.1, plus:
  - `run_id` includes the start time, so same-day re-runs get distinct IDs.
  - A missing threshold fails the run (logged) instead of defaulting, except PR-02's `graded_only`, which defaults to TRUE.
  - The run fails if a candidate row doesn't match the nudge's scope, or if there are duplicate keys.
  - If the transaction fails, an inner handler rolls it back; the outer handler logs `failed` and doesn't re-raise.
- **Reference time** is `CURRENT_TIMESTAMP()` at the moment of the run. `p_run_date` labels the evaluation and is used for day counts (Africa/Lagos dates). A back-filled date is evaluated against current source data.

## Per nudge (previews on 3 Dec 2026; 2,125 students: 126 DBA, 1,999 non-DBA)

| Nudge | Source | Rows | Students | Share | Notes |
| --- | --- | --- | --- | --- | --- |
| ON-01 | Campus `users.created_at` via student state | 0 | 0 | – | Correct: nobody is newer than go-live yet |
| H24-02 | backend + telemetry | 9,645 | 1,835 | **86%** | Non-DBA 91% (5.3 courses each, pre-term); DBA 12 students |
| H24-05 | backend + telemetry | 407 | 407 | 19% | Non-DBA 404, DBA 3 |
| PR-02 | backend (common-quiz fallback, graded_only = false) | 71 | 35 | DBA 28% | 3 DBA courses qualify; no non-DBA course does yet |
| PR-06 | backend | 25,448 | 2,078 | **98%** | Non-DBA: 129 assignments with no due date, 12.7 per student. DBA: 102 students, mostly 6 assignments due in the future |
| PR-08 | backend + telemetry | 320 | 176 | 8% | DBA result matches `fm_engagement` exactly (30 of 30 pairs, same day counts) |
| ON-06 (inactive) | student state | 61 | 61 | – | Fires now because `term_start_date` is still 2026-09-01; see warning below |

No preview produced a duplicate key.

## Deviations from the brief's section 7

- **All pilot nudges use backend and telemetry for every student** (decision: same logic for DBA and non-DBA). MIND outputs are used only to cross-check.
- **H24-02 "never opened"**: requires all three of: no `last_access_at`, no course telemetry, and no progress, quiz, assignment or video rows. `last_access_at` alone isn't enough (Phase 0).
- **H24-05 "learning activity"**: also counts video watch progress and learning telemetry (`activity_viewed`, `video_*`, `quiz_*`, …), not just progress rows, quiz attempts and submissions. Otherwise a student who watched videos would be nudged.
- **H24-05 template**: `{duration}` has no source on Campus, so the payload omits it. The template needs editing (or a duration source).
- **PR-02**: no `BEHIND_ON_QUIZZES` flag exists on Campus. The common-quiz rule counts graded and ungraded quizzes. Quiz activities without a `course_quizzes` row are included when `graded_only = false`.
- **PR-08**: "opened this term" is read as "has done learning work in the course before". Opened-only courses with no learning work never go quiet.
- **Payload keys** follow the template placeholders, plus the brief's ID keys: `unopened_courses` (H24-02), `first_activity` (H24-05), `next_quiz` (PR-02), `next_activity` (PR-08).
- **Completion** (next activity): a progress row with `mark_as_done` or `mark_completed`, a submitted quiz attempt, or an assignment submission. Campus has no `completed` action.
- **ON-06**: the term calendar is `params.term_start_date`. Each student also has a no-second-row-this-term guard.
  **Warning:** activating ON-06 while `term_start_date` is in the past fires it at once for every returning student.
