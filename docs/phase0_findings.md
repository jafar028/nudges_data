# MIND nudges: Phase 0 findings

Run 2 December 2026, ~15:30–15:50 UTC, as `miva-mind2-0-runner@gen-lang-client-0625543859.iam.gserviceaccount.com`.
Nothing was created or changed. Every data query was dry-run first; total scanned across Phase 0 is about 260 MB.

## 1. Access and location

| Dataset | Location | Access |
| --- | --- | --- |
| `miva-production.miva_campus_public` | europe-west1 | read OK (via project-level role) |
| `miva-production.tables` (SIS) | europe-west1 | read OK |
| `gen-lang-client-0625543859.mind_live_dba` | europe-west1 | read OK |
| `gen-lang-client-0625543859.unified_schema_prod` | europe-west1 | SA is dataset OWNER |

All in the same location, so one scheduled query can read across all of them. (`mind_features` is in US, but it isn't needed.)

## 2. Target dataset

`unified_schema_prod` holds 58 views (Campus mirrors, `mart_*`, `vw_advisor_intervention_list`). There's **no clash** with `nudge_catalogue`, `student_nudge_state`, `nudge_queue`, `nudge_run_log`, `v_nudges_active` or `sp_nudge_*`.

## 3. Synced Campus tables

All tables in brief section 3 are present (138 tables in total). The real columns differ from the brief in a few places:

- `users`: also has `last_name`, `email`, `phone_number`, `full_name`, `metadata`, `sis_synced_at`, `updated_at`. The brief's columns all exist.
- `course_activity_settings`: `cohort_ids`, `group_ids`, `student_ids` are **JSON** (arrays, or JSON null), not ARRAY or STRING. Also has `course_id` and `due_date_version`.
- `course_quizzes`: no `title` column. Quiz names come from `course_activity.title`. `course_activity.activity_id` = `course_quizzes.id` / `course_assignments.id`.
- `course_quiz_attempts`: also `score_pct`, `graded_at`, `expires_at`, `course_id`.
- `assignment_submissions`: also `course_id`, `attempt_number`, `grading_status`.
- `lms_events_native`: `event_id, event_key, event_category_key, occurred_at, received_at, tenant_id, user_id, properties JSON, client_context JSON`. `course_id` is in `properties.$.course_id`. It is **day-partitioned on `occurred_at` with `requirePartitionFilter = true`**, the **partition expiry is 120 days**, and it's clustered by `event_key, tenant_id, user_id`.
- Group/cohort membership: `course_group_memberships (group_id, user_id, status)`, `course_enrollment_cohorts (course_enrollment_id, cohort_id)`.

## 4. Replication behaviour (not Datastream)

- There's no `datastream_metadata` column. Replication is a custom incremental sync logged in `miva_campus_public._campus_sync_state` (per table: `strategy` = timestamp or id watermark, `last_status`, `last_success_at`, `consecutive_failures`).
- It runs many times a day. At check time every relevant table had `last_success_at` = 2026-12-02 15:33 UTC with 0 failures.
- Deletes are visible only as soft deletes (`deleted_at`) and status changes (`course_enrollments.status` has `active`, `suspended`, `unenrolled`). A watermark sync can't see hard deletes. `role_assignments` syncs on an `id` watermark, so removed role assignments probably linger. This is a risk for the student filter, not a blocker.

## 5. `users.created_at`

- It holds original application values with real spread (many distinct days per month, `updated_at` later than `created_at`), not load time.
- **DBA students** were created in Aug–Sep 2026 (62 in Aug, 59 in Sep, then a trickle).
- **Non-DBA students are being created right now in bulk**: 644 in Oct, 1,180 in Nov, 143 on 1–2 Dec, with 50–100 per day (99 on 30 Nov, 95 on 1 Dec). First login usually follows within hours (median 4 h for non-DBA, 22 h for DBA).
- So any student created on or before go-live is "existing" and never gets Meet MIND, including the roughly 2,000 who joined in the last 8 weeks.

## 6. Who is a student

There's no reliable global role: `Student` (role_id 1) is a COURSE-scope role. The working filter matches the engines' `src_roster`:

- an active, non-deleted enrolment in a published, non-deleted course,
- `role_assignments.role_id = 1` for that course,
- no staff role (6, 7) on that course,
- not a system admin (2, 3),
- `users.deleted_at IS NULL`, non-null `external_id`, and matched in SIS.

| Group | Students |
| --- | --- |
| DBA courses (3 courses) | 127 pass (125 in the engines, which also filter on programme = DBA) |
| Non-DBA courses (98 published: ACC 101, BIO 101, GST 111, MBA 8101, …) | 1,966 pass |
| Excluded | 8 (admins, no `external_id`, or not in SIS) |

**SIS term:** 2,031 of these students have `current_semester_start_date = 2027-01-01`. Only 122 (DBA) are in the term that started 2026-09-01. Non-DBA students are pre-term but already active on Campus: 1,291 were active in the last 14 days.

## 7. SIS, feature tables, engine outputs

**SIS.** `miva-production.tables.st_sis_enrolled_students` (europe-west1) has one row per `student_id` (INT64; join on `CAST(student_id AS STRING) = users.external_id`). It was refreshed today at 15:16 UTC. Useful columns: `first_name`, `current_program`, `current_cohort`, `current_semester`, `current_semester_start_date`, `success_advisor` (filled for 2,141 of 2,155 Campus students), `enrolment_date`. There's no separate term calendar; `current_semester_start_date` per student is the nearest thing.

**MIND outputs.** `gen-lang-client-0625543859.mind_live_dba` covers **DBA only**: 125 students and 375 student × course rows. All feature and output tables are at user × course grain, except the `*_student` tables and `advisor_intervention_list` (per student).

- Refresh: the scheduled query "MIND live DBA engines - daily" runs `every day 05:00` **UTC** (06:00 Lagos) as the same SA. It finishes about 05:01:40 UTC and writes a `run_log` row with `stage = 'daily'`, `checks_failed = 0` (clean every day this week). It skips with `stage = 'skipped_stale_data'` if its own freshness assertions fail.
- `cfg_params` (a view): `score_date` = today, `term_start = 2026-09-01`, `term_end = 2027-01-01`, `as_of_ts`.
- `fm_engagement`: `user_id, course_id, last_event_date, days_since_last_event, events_total, active_days_*, login_days_*, last_login_date, days_since_login, score_date`. Today 25 of 375 rows have no events (`days_since_last_event` NULL) and 64 are at 21 days or more.
- `fm_assessment`: `quiz_avg_pct, quizzes_taken, quizzes_available, assignments_submitted, assignments_available, …`.
- `fm_student_course`: `enrolled_at, last_access_at, programme, cohort, current_semester, …`.

## 8. Pilot-specific checks

- **`course_enrollments.last_access_at`**: populated for 92.5% of DBA active enrolments but only 19% of non-DBA ones. It is **not sufficient alone**: of 10,375 non-DBA enrolments with NULL `last_access_at`, 1,016 have course events in telemetry. "Never opened" must be all three of: NULL `last_access_at`, no course event in telemetry, no `student_activity_progress` row.
- **`course_activity_settings.due_date`** (published, visible): DBA assignments 5 of 5, DBA quizzes 1 of 24, non-DBA assignments 8 of 140, non-DBA quizzes 6 of 2,178. This is too sparse to unblock PR-03 or PR-04 broadly, though due-reminder events (`assignment_due_reminder_3d` and similar) do appear in telemetry. There is one settings row per activity (no duplicates).
- **Array columns**: JSON. 10,954 rows are JSON null and 3,002 are `[]`. Targeting is used once: a DBA assignment with `cohort_ids = [5]` and `assign_to_everyone = FALSE`. Everything else is assigned to everyone.
- **`course_quiz_attempts.status`**: `submitted` 7,127 rows, `in_progress` 86 rows (with `submitted_at` NULL), no `graded` or `abandoned` values. PR-05 is therefore feasible.
- **`BEHIND_ON_QUIZZES`**: **does not exist for Campus.** The nearest flag is `LOW_QUIZ_COVERAGE` in `mind_live_dba.build_intervention_list`, which fires when `quizzes_available >= 3` and `quizzes_taken / quizzes_available < cfg_priority.low_quiz_coverage`, and is suppressed for the patterns Inactive, High drop-off and Assessment avoider. `quizzes_available` is every published, visible quiz, so it ignores the graded tag and includes quizzes not yet due. "Taken" counts `status = 'submitted'` attempts only. That differs from PR-02's "common quiz" rule.
- **Graded quizzes**: all 24 DBA quizzes are tagged `ungraded`. Non-DBA has 162 graded, 1,958 ungraded and 58 with no `course_quizzes` row. With the graded-only rule, PR-02 qualifies **0 courses today**.
- **`courses_quiet_21d`**: built in `build_intervention_list` as `dropoff_rule_outputs.days_since_last_activity >= 21`, formatted as a "CODE (n days)" string. It doesn't check that the student is active in another course or has opened the course before. `fm_engagement.days_since_last_event` is the same measure at the right grain.

## 9. Scheduler identity

- `miva-mind2-0-runner@…` already owns the DBA engine schedule and can read every source above. It owns `unified_schema_prod`.
- It can't read project IAM policy, so I couldn't confirm `iam.serviceAccounts.actAs` on itself (needed for `--service_account_name`). The existing schedules owned by it suggest the setup works.

## 10. Decisions after Phase 0 (Jafar, 2 Dec 2026)

- **Population: all Campus students** (DBA and non-DBA, ~2,090), using the section 6 filter. Pilot nudges are computed from Campus backend tables and telemetry for everyone, so both groups follow the same logic. DBA results are cross-checked against `mind_live_dba` outputs.
- **ON-01: rule kept as written.** `go_live_date` = date of the first student-state load. Students already on Campus never get Meet MIND.
- **PR-02: include ungraded quizzes.** The common-quiz rule counts all published, visible quizzes; `params.graded_only = false`. This deviates from the catalogue's "ONLY GRADED QUIZ".
- **`nudge_queue`: no partition expiry** during the pilot.
- **Scheduled query runs as** `miva-mind2-0-runner@gen-lang-client-0625543859.iam.gserviceaccount.com`.
- **Object names (changed from the brief):** the dev-team view is `mart_nudges_active` (was `v_nudges_active`), matching the dataset's `mart_*` convention for consumer-facing objects. `student_nudge_state` is now `nudge_student_state`, so internal tables sort together under `nudge_`. `nudge_catalogue`, `nudge_queue`, `nudge_run_log` and `sp_nudge_*` are unchanged.
- **H24-02 (3 Dec 2026):** start the grace period at the later of enrolment and SIS semester start, so pre-term students aren't nudged.
- **PR-06 (3 Dec 2026):** nudge only for assignments that have a due date.
