# Step 3 results (3 December 2026)

Created in `gen-lang-client-0625543859.unified_schema_prod`: `sp_nudge_refresh_student_state`, `sp_nudge_on_01`,
`sp_nudge_h24_02`, `sp_nudge_h24_05`, `sp_nudge_pr_02`, `sp_nudge_pr_06`, `sp_nudge_pr_08`, `sp_nudge_on_06`.
Catalogue `params` updated with the step 2 decisions. First student-state load done; ON-01 `go_live_date` = **2026-12-03**.
All runs were done as `miva-mind2-0-runner`. The orchestrator and the schedule are not built yet.

## Section 8 checks

| # | Check | Result |
| --- | --- | --- |
| 1 | Catalogue: 36 rows, 6 active, no duplicate IDs | pass |
| 2 | Student state: one row per student, 2,125 = filter count, no NULL `sis_student_id` | pass (316 have no login yet; 4 have no advisor) |
| 3 | Every active nudge has a `success` row for today | pass (orchestrator pending, so the procedures were called directly) |
| 4 | Queue: no duplicate `evaluation_id`, no orphan students, `course_id` / `item_id` match scope | pass |
| 5 | Same-day re-run leaves counts unchanged | pass (identical for all 7 jobs) |
| 6 | Payload has a key for every non-link placeholder | pass except **H24-05 `{duration}`** (406/406 missing; Campus has no source) |
| 7 | Reasonableness | No nudge over 50%. ON-01 is 0 (correct on go-live day) |
| 8 | Spot checks | Every row re-verified against source tables: 0 violations (2,194 rows). Five samples per nudge reviewed |
| 9 | Second day (simulated 4 Dec, PR-08 `quiet_days` temporarily 30) | All held instances kept their `nudge_instance_id` and `first_triggered_date`; 194 resolved PR-08 instances left the view. Test rows deleted, threshold restored |
| 10 | View | 2,194 rows, 922 students |

Extra tests: `hidden_by` (PR-08 hidden by PR-06, made up) hid exactly the 44 expected rows, then was restored.
ON-01 with go-live pretended as 1 Dec: exactly the 82 students created 2–3 Dec, once only. ON-06 with a term start of
4 Dec: 0 before, all 2,125 returning students on the day, 0 the day after. All test rows deleted and params restored.

## Today's queue (run_date 2026-12-03)

| Nudge | Rows | Students | Share | Scanned (processed / billed) |
| --- | --- | --- | --- | --- |
| STUDENT_STATE | 2,125 | – | – | 38 MB / 105 MB |
| ON-01 | 0 | 0 | 0% | 1 MB / 84 MB |
| H24-02 | 14 | 8 | 0.4% | 41 MB / 199 MB |
| H24-05 | 406 | 406 | 19.1% | 42 MB / 210 MB |
| PR-02 | 71 | 35 | 1.6% | 4 MB / 168 MB |
| PR-06 | 1,384 | 464 | 21.8% | 5 MB / 189 MB |
| PR-08 | 319 | 176 | 8.3% | 42 MB / 210 MB |

A full daily run bills about 1.2 GB, mostly BigQuery's 10 MB minimum per statement inside the procedures.
Each procedure takes about 15 seconds.

## Issues found

- **"Next activity" is often an announcement.** H24-05 and PR-08 suggest the first uncompleted activity in course
  order, which is usually an "Announcement(s)" item at the top of a course. It's a weak first step. Possible fix:
  skip announcement items (title, or `kind = 'url'` / `page` at position 0) when choosing the suggestion.
- **H24-05 `{duration}`** needs the message template reworded, or a duration source.
- **PR-06 includes exams set up as assignments** (for example "First Semester Examination - September Cohort 2026").
  It also includes past-due assignments while they stay open, as decided.
