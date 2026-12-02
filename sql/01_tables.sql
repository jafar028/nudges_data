-- Step 1a: core tables (brief section 5). All CREATE ... IF NOT EXISTS: never replaces anything.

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
PARTITION BY run_date          -- no partition expiry during the pilot (decision 2 Dec 2026)
CLUSTER BY nudge_id, campus_user_id;

CREATE TABLE IF NOT EXISTS `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log` (
  run_id        STRING NOT NULL,
  nudge_id      STRING NOT NULL,   -- or 'STUDENT_STATE' / 'ORCHESTRATOR'
  run_date      DATE NOT NULL,
  status        STRING NOT NULL,   -- success | skipped_stale | failed
  rows_written  INT64,
  message       STRING,
  started_at    TIMESTAMP NOT NULL,
  finished_at   TIMESTAMP NOT NULL
)
PARTITION BY run_date;
