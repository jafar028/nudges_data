# MIND student nudges: BigQuery build brief

Brief for Claude Code. Owner: Jafar (Data Engineer, MIND team, Miva Open University). Written 2 December 2026.

Companion file: `nudge_catalogue_seed.csv` (36 rows, one per nudge). Keep it next to this brief.

## 1. What you are building

MIND is the student companion widget inside Miva's LMS, Campus. The widget will show each student a blinking call-to-action alert that opens a list of "nudges": short prompts such as "you have an assignment you haven't started".

Your job is the data layer only. Build tables in BigQuery that say, each day, which nudges apply to which student, so the dev team can read them. You are not building the widget, the delivery mechanism or any message rendering.

Scope:

- Campus only. Do not use any Moodle data, even where the catalogue lists a Moodle source.
- Pilot first: six nudges end to end (section 7), plus ON-06 built and tested but left inactive. The rest are seeded in the catalogue as inactive.
- Daily batch. Nothing here is real time.

Definitions, set by Jafar:

- **Existing student:** a student who already has a record in `miva-production.miva_campus_public.users`.
- **New student:** a student with no record in that table. They become new on the day their `users` record is created.

`users.created_at` is therefore the test. A student whose record was created on or before go-live is existing; one created after go-live is new.

## 2. Rules for this session

1. `miva-production` is read-only. Never create, alter or delete anything there.
2. Write only to `gen-lang-client-0625543859.unified_schema_prod`, and only the objects named in section 5. Do not replace or drop anything that already exists in that dataset; if a name is taken, stop and ask.
3. Do Phase 0 (section 4) before writing any trigger SQL. Column names in this brief come from a schema document, not from BigQuery. Anything marked `VERIFY` must be checked against the real tables.
4. Show Jafar the plan and the SQL before each create step and wait for his go-ahead.
5. Dry-run every statement (`bq query --dry_run`) and report bytes scanned before running it.
6. Create scheduled queries with auto-scheduling off. Do not switch any schedule on until Jafar confirms.
7. Do not print student names, emails or phone numbers in output. Use counts and IDs when reporting results.
8. If a source needed for a pilot nudge is missing or empty, do not invent a substitute. Report it and move on to the next nudge.

## 3. Sources

| Source | Location | Notes |
| --- | --- | --- |
| Campus backend tables | `miva-production.miva_campus_public` | Postgres replicated by Datastream. 108 tables in the schema doc; confirm which are synced. |
| Campus telemetry | `miva-production.miva_campus_public.lms_events_native` | Partitioned; keeps about 4 months, so it cannot be the long-term record of anything. Event name column is `event_key`; times are `occurred_at` / `received_at`. `VERIFY` |
| SIS | Likely `miva-production.tables` (for example `st_sis_enrolled_students`, `st_sis_course_enrollment`) | `VERIFY` location. Source of programme, cohort, semester and success advisor. |
| MIND feature tables | `fm_student_course`, `fm_engagement`, `fm_assessment`, `fm_content_type`, `fm_trend` | Location unknown. Find them. |
| MIND engine outputs | `mind_live_dba.*` (for example `dropoff_rule_outputs`, `learning_pattern_outputs`, `shallow_learning_outputs`), plus an "intervention list" with `all_flags` and `courses_quiet_21d` | Location unknown. Find them. The engines run daily at 06:00. `VERIFY` time zone and typical finish time. |

Join key: Campus `users.external_id` is the SIS student ID. Campus IDs (`users.id`, `courses.id`, `course_activity.id`) are `bigint`, so `INT64` in BigQuery.

Campus tables this build is likely to touch, with columns as documented:

- `users`: `id`, `external_id`, `first_name`, `status`, `last_login_at`, `created_at`, `deleted_at`
- `roles`, `role_assignments`: `roles.name` (for example 'Student'), `role_assignments.user_id`, `role_id`, `course_id`
- `courses`: `id`, `code`, `title`, `state` (draft, published, archived), `deleted_at`
- `course_enrollments`: `course_id`, `user_id`, `status` (active, completed, withdrawn, suspended), `start_at`, `end_at`, `last_access_at`, `deleted_at`
- `course_activity`: `id`, `course_id`, `module_id`, `kind` (quiz, assignment, page, media, document, lti, discussion), `title`, `position`, `activity_id`, `state`, `is_visible`, `deleted_at`
- `course_activity_settings`: `course_activity_id`, `due_date`, `available_from`, `available_until`, `assign_to_everyone`, `cohort_ids`, `group_ids`, `student_ids`, `deleted_at`
- `course_quizzes`: `id`, `course_id`, `grading_tag` (graded, ungraded)
- `course_quiz_attempts`: `course_activity_id`, `quiz_id`, `user_id`, `status` (in_progress, submitted, graded, abandoned), `started_at`, `submitted_at`
- `course_assignments`: `id`, `course_id`, `title`, `grading_tag`
- `assignment_submissions`: `course_activity_id`, `course_assignment_id`, `submitter_user_id`, `group_id`, `submitted_at` (NULL means draft), `deleted_at`
- `student_activity_progress`: `course_id`, `course_activity_id`, `user_id`, `action` (viewed, submitted, graded, completed), `completed_at`

Sourcing rule: where a MIND feature table or engine flag already computes a measure, use it, so student nudges agree with what advisors see. Fall back to the Campus backend tables only where no MIND output exists. Say which you used for each nudge.

## 4. Phase 0: discover and verify

Report back on each point before building.

1. **Access and location.** Confirm you can read `miva-production.miva_campus_public` and write to `gen-lang-client-0625543859.unified_schema_prod`. Report both datasets' locations. If they differ, stop: a scheduled query cannot read across locations.
2. **Target dataset.** List what already exists in `unified_schema_prod` and flag any name clash with section 5.
3. **Synced Campus tables.** List the tables in `miva_campus_public` and confirm each table in section 3 is present, with its real column names and types from `INFORMATION_SCHEMA.COLUMNS`.
4. **Datastream behaviour.** Check how deletes and soft deletes appear (a `datastream_metadata` column, an `is_deleted` flag, `deleted_at`), and how stale the tables are (latest `updated_at` or metadata timestamp).
5. **`users.created_at`.** Confirm it is replicated with the original Postgres value (not the Datastream load time), and report the spread of creation dates for students. If accounts are created in bulk by the SIS sync well before a student starts, say so, because "new" is defined by this column.
6. **Who is a student.** Work out a reliable filter: student role, active status, non-null `external_id`, excluding staff and test accounts. Report the count.
7. **SIS, feature tables and engine outputs.** Locate them, report their columns, their grain (per student, or per student and course) and their refresh time.
8. **Specific checks the pilot depends on:**
   - Is `course_enrollments.last_access_at` populated? Share of active enrolments with a value.
   - Is `course_activity_settings.due_date` populated? Share of assignment and quiz activities with a value. (Not needed for the pilot, but it unblocks nudges PR-03 and PR-04.)
   - Do the array columns on `course_activity_settings` arrive as arrays, strings or JSON?
   - Does `course_quiz_attempts.status` contain `in_progress` rows?
   - Where is the existing `BEHIND_ON_QUIZZES` flag and `courses_quiet_21d` computed, and what is the exact logic?
9. **Scheduler identity.** Which service account will run the scheduled queries, and does it have `bigquery.dataViewer` on the sources and write access on the target dataset?

## 5. Objects to create

All in `gen-lang-client-0625543859.unified_schema_prod`.

| Object | Type | Grain | Written by |
| --- | --- | --- | --- |
| `nudge_catalogue` | table | one row per nudge ID | seed load, then manual edits |
| `student_nudge_state` | table | one row per student | daily procedure (updated in place) |
| `nudge_queue` | table | one row per nudge occurrence per day it holds | nudge procedures (history is never edited) |
| `nudge_run_log` | table | one row per nudge per run | nudge procedures |
| `v_nudges_active` | view | one row per nudge currently showing | read by the dev team |
| `sp_nudge_refresh_student_state`, `sp_nudge_<id>`, `sp_nudge_run_daily` | procedures | | |

### How the model works

There are two kinds of nudge, set by `lifecycle` in the catalogue:

- **`condition`**: shows while something is true ("assignment not submitted"). It is re-evaluated every day. Each day the condition holds, one row is written for that day. When the condition stops holding, no row is written and the nudge drops out of the view. This is how a nudge resolves itself.
- **`event`**: something that happened once ("you joined the roster"). One row is written on the day it fires, and the view shows it for `display_days`.

Two IDs:

- `nudge_instance_id` identifies one continuous occurrence. It is stable from the first day a condition holds until it resolves, so the list shows one item whose numbers update, not a new item every day. The dev team keys read and dismissed state on it. If a condition resolves and later returns, that is a new instance.
- `evaluation_id` is the instance plus the run date. It is the row key.

There is no priority and no cap. A student sees every nudge that applies. The view only removes contradictions (section 5.5).

### 5.1 `nudge_catalogue`

```sql
CREATE TABLE IF NOT EXISTS `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue` (
  nudge_id           STRING NOT NULL,   -- e.g. PR-06
  category           STRING NOT NULL,   -- Onboarding | First hours | Progress | Retention | Mastery
  name               STRING NOT NULL,
  scope              STRING NOT NULL,   -- student | course | item
  lifecycle          STRING NOT NULL,   -- condition | event
  kind               STRING NOT NULL,   -- action | info | positive (widget blinks for action)
  sort_order         INT64,             -- display order in the list, low first
  display_days       INT64,             -- events only: days the nudge stays visible
  params             JSON,              -- thresholds, e.g. {"quiet_days": 21}
  hidden_by          ARRAY<STRING>,     -- nudge IDs that hide this one when both apply
  message_template   STRING,            -- text with {placeholders}; the widget fills them from payload
  trigger_definition STRING,            -- plain-language rule, for humans
  source_platform    STRING,            -- as in the original catalogue: Both | MIVA Campus | Moodle
  data_status        STRING,            -- Available now | Partial | Blocked
  is_active          BOOL NOT NULL,
  notes              STRING,
  updated_at         TIMESTAMP NOT NULL
);
```

Seed it from `nudge_catalogue_seed.csv` (36 rows; 6 active). Load the CSV into a temporary staging table with all columns as `STRING`, then insert with `PARSE_JSON(params_json)`, `IF(hidden_by = '', [], SPLIT(hidden_by, '|'))`, `SAFE_CAST(display_days AS INT64)`, `CAST(is_active AS BOOL)` and `CURRENT_TIMESTAMP()`. Check for 36 rows, 6 of them active (ON-06 stays inactive).

Thresholds live in `params` so they can be changed without editing SQL. Procedures must read them from the catalogue, not hard-code them.

### 5.2 `student_nudge_state`

One row per Campus student. It holds the attributes most payloads need, plus facts that must outlive the sources.

```sql
CREATE TABLE IF NOT EXISTS `gen-lang-client-0625543859.unified_schema_prod.student_nudge_state` (
  campus_user_id            INT64 NOT NULL,   -- users.id
  sis_student_id            STRING NOT NULL,  -- users.external_id
  first_name                STRING,
  programme                 STRING,
  cohort                    STRING,
  current_semester          STRING,
  success_advisor           STRING,
  previous_success_advisor  STRING,
  advisor_changed_date      DATE,
  enrolled_at               TIMESTAMP,
  first_seen_on_roster_date DATE NOT NULL,    -- DATE(users.created_at, 'Africa/Lagos'); never overwritten
  first_login_at            TIMESTAMP,        -- set once, never overwritten
  last_login_at             TIMESTAMP,
  is_active                 BOOL NOT NULL,
  updated_at                TIMESTAMP NOT NULL
)
CLUSTER BY campus_user_id;
```

`sp_nudge_refresh_student_state(p_run_date DATE)` is a `MERGE` on `campus_user_id`:

- New row: insert, with `first_seen_on_roster_date = DATE(users.created_at, 'Africa/Lagos')`.
- Existing student: update the attributes. Never overwrite `first_seen_on_roster_date`. Set `first_login_at` only when it is currently NULL.
- When `success_advisor` changes, copy the old value to `previous_success_advisor` and set `advisor_changed_date`.
- Students who no longer pass the student filter get `is_active = FALSE`; do not delete them.
- `first_login_at` comes from the earliest `user_logged_in` event in `lms_events_native`, falling back to `users.last_login_at` for the initial load. `VERIFY` which is more reliable.

Record the date of the first load as `go_live_date` in ON-01's `params`. ON-01 uses it to leave existing students out (section 7).

### 5.3 `nudge_queue`

```sql
CREATE TABLE IF NOT EXISTS `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` (
  evaluation_id        STRING NOT NULL,  -- nudge_instance_id + run_date
  nudge_instance_id    STRING NOT NULL,  -- stable for one continuous occurrence
  nudge_id             STRING NOT NULL,
  run_date             DATE NOT NULL,    -- Africa/Lagos date of the evaluation
  first_triggered_date DATE NOT NULL,    -- first day of this occurrence
  campus_user_id       INT64 NOT NULL,
  sis_student_id       STRING NOT NULL,
  course_id            INT64,            -- NULL for student-scope nudges
  item_id              INT64,            -- course_activity.id; NULL unless scope = item
  payload              JSON,             -- values for the message placeholders, plus IDs for deep links
  trigger_snapshot     JSON,             -- the numbers that fired the nudge, for audit
  run_id               STRING NOT NULL,
  inserted_at          TIMESTAMP NOT NULL
)
PARTITION BY run_date
CLUSTER BY nudge_id, campus_user_id;
```

Rules:

- Payload carries IDs, not URLs. The dev team builds links. Use `first_name` only; no email, phone or surname.
- Payload keys must cover every placeholder in the nudge's `message_template` except link placeholders, which become ID keys (for example `{assignment_link}` becomes `course_activity_id`).
- Ask Jafar whether to set a partition expiry. Suggested default: none during the pilot.

### 5.4 `nudge_run_log`

```sql
CREATE TABLE IF NOT EXISTS `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log` (
  run_id        STRING NOT NULL,
  nudge_id      STRING NOT NULL,   -- or 'STUDENT_STATE'
  run_date      DATE NOT NULL,
  status        STRING NOT NULL,   -- success | skipped_stale | failed
  rows_written  INT64,
  message       STRING,
  started_at    TIMESTAMP NOT NULL,
  finished_at   TIMESTAMP NOT NULL
)
PARTITION BY run_date;
```

The log is what lets the view tell "nobody qualified today" (a success with zero rows) apart from "the job did not run" (no success row). Without it, a day with no qualifying students would leave yesterday's nudges showing.

### 5.5 `v_nudges_active`

```sql
CREATE OR REPLACE VIEW `gen-lang-client-0625543859.unified_schema_prod.v_nudges_active` AS
WITH last_run AS (
  -- latest successful evaluation of each nudge in the last 7 days
  SELECT nudge_id, MAX(run_date) AS run_date
  FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
  WHERE status = 'success'
    AND run_date >= DATE_SUB(CURRENT_DATE('Africa/Lagos'), INTERVAL 7 DAY)
  GROUP BY nudge_id
),
live AS (
  SELECT
    q.nudge_instance_id, q.nudge_id, q.campus_user_id, q.sis_student_id,
    q.course_id, q.item_id, q.first_triggered_date, q.run_date AS last_evaluated_date,
    q.payload,
    c.category, c.name, c.kind, c.sort_order, c.message_template, c.hidden_by
  FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS q
  JOIN `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue` AS c USING (nudge_id)
  LEFT JOIN last_run AS r USING (nudge_id)
  WHERE c.is_active
    AND q.run_date >= DATE_SUB(CURRENT_DATE('Africa/Lagos'), INTERVAL 60 DAY)
    AND (
      (c.lifecycle = 'condition' AND q.run_date = r.run_date)
      OR
      (c.lifecycle = 'event'
        AND q.run_date > DATE_SUB(CURRENT_DATE('Africa/Lagos'), INTERVAL c.display_days DAY))
    )
)
SELECT l.* EXCEPT (hidden_by)
FROM live AS l
WHERE NOT EXISTS (
  SELECT 1
  FROM live AS w
  WHERE w.campus_user_id = l.campus_user_id
    AND w.nudge_id IN UNNEST(l.hidden_by)
    AND (l.course_id IS NULL OR w.course_id IS NULL OR w.course_id = l.course_id)
);
```

Notes:

- A condition nudge whose last successful run is more than 7 days old disappears. Stale nudges are worse than none.
- `hidden_by` handles contradictions, for example "On track" (PR-11) is hidden when a drop-off nudge (RT-01) applies. No pilot nudge uses it yet, but test the logic with a made-up pair.
- If BigQuery rejects the correlated `NOT EXISTS`, rewrite it as an anti-join. Keep the behaviour the same.

## 6. Procedures and scheduling

### 6.1 Pattern for every nudge procedure

One procedure per nudge, `sp_nudge_<id>(p_run_date DATE)`, for example `sp_nudge_pr_06`. Each follows the same steps:

1. Read its thresholds from `nudge_catalogue.params`.
2. Build a temp table of candidates with exactly these columns: `campus_user_id`, `sis_student_id`, `course_id`, `item_id`, `payload`, `trigger_snapshot`. One row per student, per student and course, or per student and item, matching the nudge's `scope`.
3. Find the previous successful run date for this nudge from `nudge_run_log`.
4. Carry `first_triggered_date` forward: if the same student, course and item had a row on the previous successful run date, reuse its `first_triggered_date`; otherwise use `p_run_date`.
5. In one transaction, delete this nudge's rows for `p_run_date`, then insert the candidates. This makes a same-day re-run exact. Rows for earlier dates are never touched.
6. Write a `success` row to `nudge_run_log` with the row count.
7. On any error, write a `failed` row with `@@error.message` and do not re-raise, so one broken nudge does not stop the others.

Skeleton:

```sql
CREATE OR REPLACE PROCEDURE `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_pr_06`(p_run_date DATE)
BEGIN
  DECLARE v_nudge_id STRING DEFAULT 'PR-06';
  DECLARE v_run_id   STRING DEFAULT FORMAT('%s_%s', v_nudge_id, FORMAT_DATE('%Y%m%d', p_run_date));
  DECLARE v_started  TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
  DECLARE v_prev_run DATE;
  DECLARE v_rows     INT64;

  BEGIN
    SET v_prev_run = (
      SELECT MAX(run_date)
      FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
      WHERE nudge_id = v_nudge_id AND status = 'success' AND run_date < p_run_date
    );

    CREATE OR REPLACE TEMP TABLE candidates AS
    SELECT campus_user_id, sis_student_id, course_id, item_id, payload, trigger_snapshot
    FROM ( /* trigger query for this nudge: section 7 */ );

    CREATE OR REPLACE TEMP TABLE to_insert AS
    SELECT
      c.*,
      COALESCE(p.first_triggered_date, p_run_date) AS first_triggered_date
    FROM candidates AS c
    LEFT JOIN `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS p
      ON  p.run_date = v_prev_run
      AND p.nudge_id = v_nudge_id
      AND p.campus_user_id = c.campus_user_id
      AND IFNULL(p.course_id, -1) = IFNULL(c.course_id, -1)
      AND IFNULL(p.item_id, -1)   = IFNULL(c.item_id, -1);

    BEGIN TRANSACTION;
      DELETE FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_queue`
      WHERE run_date = p_run_date AND nudge_id = v_nudge_id;

      INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_queue`
        (evaluation_id, nudge_instance_id, nudge_id, run_date, first_triggered_date,
         campus_user_id, sis_student_id, course_id, item_id, payload, trigger_snapshot,
         run_id, inserted_at)
      SELECT
        CONCAT(instance_id, '_', FORMAT_DATE('%Y%m%d', p_run_date)),
        instance_id, v_nudge_id, p_run_date, first_triggered_date,
        campus_user_id, sis_student_id, course_id, item_id, payload, trigger_snapshot,
        v_run_id, CURRENT_TIMESTAMP()
      FROM (
        SELECT t.*,
          TO_HEX(MD5(CONCAT(
            v_nudge_id, '|', CAST(campus_user_id AS STRING), '|',
            IFNULL(CAST(course_id AS STRING), ''), '|',
            IFNULL(CAST(item_id AS STRING), ''), '|',
            CAST(first_triggered_date AS STRING)))) AS instance_id
        FROM to_insert AS t
      );
      SET v_rows = @@row_count;
    COMMIT TRANSACTION;

    INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
    VALUES (v_run_id, v_nudge_id, p_run_date, 'success', v_rows, NULL, v_started, CURRENT_TIMESTAMP());

  EXCEPTION WHEN ERROR THEN
    -- if the transaction is still open, roll it back first (VERIFY the right handling)
    INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
    VALUES (v_run_id, v_nudge_id, p_run_date, 'failed', NULL, @@error.message, v_started, CURRENT_TIMESTAMP());
  END;
END;
```

Treat this as a starting point: test it, fix what BigQuery scripting rejects, and factor out the shared part if you can do so cleanly. Event nudges use the same pattern; their trigger query returns only what fired since the previous successful run, so a missed day does not lose events.

### 6.2 Orchestrator

`sp_nudge_run_daily()`:

1. `run_date = CURRENT_DATE('Africa/Lagos')`.
2. Freshness guard. If the Campus tables or the MIND engine outputs have not refreshed today, write `skipped_stale` rows and stop. The view then keeps showing the last good run. Define "refreshed today" from what Phase 0 finds.
3. `CALL sp_nudge_refresh_student_state(run_date)`. If it fails, stop.
4. For each nudge with `is_active = TRUE` in the catalogue, call its procedure.

### 6.3 Schedule

One scheduled query calls the orchestrator, so steps run in order without relying on clock gaps.

- Engines run at 06:00. Schedule this for 07:00 Africa/Lagos, which is 06:00 UTC. `VERIFY` the engines' time zone and finish time and adjust.
- Create it in the target project, in the same location as the datasets, run by the service account from Phase 0.

```bash
bq mk --transfer_config \
  --project_id=gen-lang-client-0625543859 \
  --location=<LOCATION> \
  --data_source=scheduled_query \
  --display_name='mind_nudges_daily' \
  --schedule='every day 06:00' \
  --service_account_name=<SERVICE_ACCOUNT> \
  --no_auto_scheduling \
  --params='{"query":"CALL `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_run_daily`();"}'
```

`VERIFY` the flags with `bq mk --help`, in particular the one that creates the schedule switched off. No destination table is set because the query is a procedure call.

Jafar's original idea was separate scheduled queries per job. If he prefers that to one orchestrator, split it into a student-state schedule and a nudges schedule 30 minutes apart, and keep the freshness guard in both.

## 7. Pilot nudges

Six nudges, chosen to cover all three scopes and both lifecycles, and because a student can only see a widget nudge while logged in.

| ID | Name | Scope | Lifecycle |
| --- | --- | --- | --- |
| ON-01 | Meet MIND | student | event |
| H24-02 | Registered course not opened | course | condition |
| H24-05 | No first learning activity | student | condition |
| PR-02 | Behind on quizzes | course | condition |
| PR-06 | Assignment not submitted | item | condition |
| PR-08 | Course gone quiet | course | condition |

Message templates and thresholds for each are in the seed CSV. Base population for every nudge: students with `is_active = TRUE` in `student_nudge_state`, in courses where the enrolment is `active` and the course is `published` and not deleted.

### ON-01 Meet MIND

- **Fires for new students only:** the student's `users` record was created after `go_live_date` (`first_seen_on_roster_date > go_live_date`), and the student has no earlier ON-01 row in `nudge_queue`. Checking for an earlier row, not the run date, means a missed run or a late-replicated record still gets its welcome exactly once.
- **Never for existing students.** Decided by Jafar: a student whose `users` record already exists at go-live does not get Meet MIND. Set `go_live_date` in ON-01's `params` to the date of the first student-state load. Existing students are covered by ON-06 instead.
- **Payload:** `first_name`, `programme`, `cohort`.
- **Visible for:** `display_days` (7).

### H24-02 Registered course not opened

- **Holds while:** the enrolment started more than `grace_hours` (24) ago and the student has never opened the course.
- **"Never opened":** `course_enrollments.last_access_at IS NULL` if Phase 0 shows that column is populated. Otherwise, no event for that student and course in `lms_events_native` and no row in `student_activity_progress`.
- **Payload:** `first_name`, `course_id`, `course_name`. One row per unopened course.
- **Snapshot:** `enrolment_start_at`, `hours_since_enrolment`.

### H24-05 No first learning activity

- **Holds while:** `first_login_at` is more than `grace_hours` (24) ago and the student has no learning activity in any course.
- **"Learning activity":** use `events_total` from `fm_engagement` if it exists for Campus. Otherwise any row in `student_activity_progress`, any quiz attempt or any assignment submission.
- **Payload:** `first_name`, plus a suggested first step: `course_id`, `course_name`, `course_activity_id` and `activity_title` of the first published, visible activity (lowest module position, then activity position) in one of the student's courses.
- **Snapshot:** `first_login_at`, `hours_since_first_login`.

### PR-02 Behind on quizzes

- **Catalogue rule:** the student has attempted fewer than half of the quizzes most classmates have attempted, where there are at least 3 such quizzes. Graded quizzes only.
- **Preferred source:** the existing `BEHIND_ON_QUIZZES` flag, if it exists for Campus and applies the graded-only rule. Report its exact logic and any difference from the rule here.
- **Fallback definition:** per course, a "common quiz" is a graded, published quiz that more than `majority_share` (0.5) of active enrolled students have attempted (any attempt with status `submitted` or `graded`). If the course has at least `min_common_quizzes` (3) common quizzes and at least `min_class_size` (10) active students, the nudge holds for a student who has attempted fewer than `behind_ratio` (0.5) of them.
- **Payload:** `first_name`, `course_id`, `course_name`, `quizzes_missed`, and `course_activity_id` and `quiz_name` of the earliest common quiz not yet attempted.
- **Snapshot:** `common_quizzes`, `student_attempted`, `class_size`.
- **Known issue:** the catalogue notes that the current Campus count includes quizzes not yet due. The "common quiz" definition avoids that; say whether the existing flag does.

### PR-06 Assignment not submitted

- **Holds while:** an assignment is open to the student and they have no submitted work for it.
- **Open:** `course_activity.kind = 'assignment'`, `state = 'published'`, `is_visible`, not deleted; `available_from` is NULL or in the past; `available_until` is NULL or in the future.
- **Assigned to the student:** `assign_to_everyone`, or the student is in `student_ids`, or one of their cohorts or groups is in `cohort_ids` / `group_ids`. `VERIFY` the array handling. If audience targeting is unused in practice, say so and simplify.
- **No submission:** no `assignment_submissions` row with `submitted_at IS NOT NULL` for that activity by the student, or by a group the student belongs to for group assignments.
- **Payload:** `first_name`, `course_id`, `course_name`, `course_activity_id`, `assignment_name`, and `due_date` if present.
- **Snapshot:** `available_from`, `available_until`, `due_date`.

### PR-08 Course gone quiet

- **Holds while:** the student has had no activity in a course for `quiet_days` (21) or more, has opened that course at least once this term, and has been active in at least one other course within the same period.
- **Preferred source:** `courses_quiet_21d` on the intervention list and `days_since_last_event` in `fm_engagement`. Fall back to the latest of `course_enrollments.last_access_at` and the student's latest activity rows per course.
- **Payload:** `first_name`, `course_id`, `course_name`, `days_since_last_event`, and `course_activity_id` and `activity_title` of the next uncompleted activity.
- **Snapshot:** `last_event_at`, `days_since_last_event`, `other_courses_active`.

### ON-06 Welcome back (build and test, leave inactive)

ON-06 is what a returning student sees in place of Meet MIND. Build and test it with the pilot, but leave `is_active = FALSE`: it fires at the start of a term, and the current term is already under way.

- **Lifecycle:** event, student scope, visible for `display_days` (7).
- **Fires when:** a new term has started (`p_run_date` is on or after `term_start_date`, and the previous successful ON-06 run was before it) and the student is returning.
- **Returning:** an existing student, by Jafar's definition: their `users` record was created before the term started (`first_seen_on_roster_date < term_start_date`), and they have at least one active enrolment in the new term.
- **Term start:** read `term_start_date` from ON-06's `params`. Look for a term calendar in SIS; if there is one, use it and report where. If not, Jafar sets the date in the catalogue each term. The current term started 1 September 2026, so ON-06 will not fire again until the next term's date is set.
- **Payload:** `first_name`, `course_list` (array of the student's course names this term), `success_advisor`.
- **Snapshot:** `term_start_date`, `first_seen_on_roster_date`, `courses_this_term`.
- **Template caveat:** the catalogue message says "Well done on finishing last term" and the intent mentions recapping last term's results. No prior-term results exist on Campus yet, so the payload carries none. Flag this to Jafar; do not invent a results field.
- **Test:** call the procedure with a made-up `term_start_date` later than the go-live date on a copy or a rolled-back run, confirm existing students qualify once and only once, then restore the real value. Leave no test rows in `nudge_queue`.

A student never gets both for the same term: ON-01 is for a student whose `users` record is new, ON-06 for a student whose record already existed when a term starts.

## 8. Checks before handing back

Run these and report the results as counts.

1. Catalogue: 36 rows, 6 active, no duplicate `nudge_id`.
2. Student state: one row per `campus_user_id`; count matches the Phase 0 student count; no NULL `sis_student_id`.
3. Run the orchestrator manually for today. Every active nudge has a `success` row in `nudge_run_log`.
4. Queue: no duplicate `evaluation_id`; every row's `campus_user_id` exists in student state; `course_id` is NULL exactly when scope is `student`; `item_id` is non-NULL exactly when scope is `item`.
5. Re-run the orchestrator the same day. Row counts per nudge do not change.
6. Payloads: for each pilot nudge, every non-link placeholder in `message_template` has a key in `payload`.
7. Reasonableness: rows per nudge and share of active students affected. Flag any nudge that hits more than half of students or none at all; either may be right, but Jafar should see it.
8. Spot check: for five instances per nudge, show the `trigger_snapshot` and the source rows that justify it, with names removed.
9. Run for a second day (or simulate with `p_run_date + 1`) and confirm `nudge_instance_id` and `first_triggered_date` stay the same for a condition that still holds, and that a resolved condition drops out of `v_nudges_active`.
10. View: `SELECT COUNT(*)` and a per-nudge breakdown from `v_nudges_active`.

## 9. Hand back to Jafar

1. Phase 0 findings, including every `VERIFY` item and what the real answer was.
2. For each pilot nudge: source used (MIND output or backend), final SQL, row count, and any deviation from the definition in section 7.
3. Anything that blocked a nudge.
4. The scheduled query's name and its state (off), and the exact command to switch it on.
5. A short description of `v_nudges_active` for the dev team: columns, what one row means, and that `nudge_instance_id` is the key for read and dismissed state.

## 10. Decisions already made, and open ones

Made:

- Campus only; no Moodle data.
- The MIND widget renders nudges itself, separately from the Campus notification module.
- No priority score and no cap; all applicable nudges show.
- An existing student has a record in Campus `users`; a new student does not. Meet MIND (ON-01) fires only for new students. Existing students get Welcome back (ON-06) at the start of a term.
- A repeating nudge is one list item that updates, not a new item each period. This is Jafar's working assumption from the design note; it is built into `nudge_instance_id`.

Open, for Jafar:

- How the dev team will consume `v_nudges_active` (not decided; not needed for this build).
- Whether ON-06 should also fire once at go-live for every existing student, or only from the next term start (the brief assumes next term start).
- The start date of the next term, for ON-06, unless SIS has a term calendar.
- ON-06's message refers to last term's results, which Campus does not have yet.
- Whether `nudge_queue` needs a partition expiry.
- H24-01, RT-05 and RT-06 target students who are not logging in, so a widget nudge cannot reach them. They need an out-of-app channel and are seeded inactive.
