-- H24-02 Registered course not opened | scope course | lifecycle condition
-- Holds while the enrolment started more than grace_hours ago and the student has never touched the course:
-- no last_access_at, no course telemetry, no progress / quiz / assignment / video rows (see _course_touch.sql).
-- Clock: with start_at_term_start (default TRUE, decision 3 Dec 2026) the grace period runs from the later of
-- enrolment start and the student's SIS current_semester_start_date, so pre-term students (non-DBA, term
-- starting 1 Jan 2027) are not nudged before their term begins. A missing SIS date falls back to enrolment start.
-- Source: Campus backend + telemetry (last_access_at alone misses ~10% of opened courses; Phase 0) + SIS.
-- @param grace_hours INT64
-- @param start_at_term_start BOOL default TRUE
WITH touch AS (
{{COURSE_TOUCH}}
),
sis_term AS (
  SELECT CAST(student_id AS STRING) AS sis_student_id, current_semester_start_date AS term_start_at
  FROM `miva-production.tables.st_sis_enrolled_students`
  WHERE student_id IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY student_id ORDER BY updated_at DESC, enrolment_date DESC) = 1
),
clock AS (
  SELECT r.*, st.term_start_at,
    IF(v_start_at_term_start AND st.term_start_at > r.enrol_start_at, st.term_start_at, r.enrol_start_at) AS clock_start_at
  FROM roster AS r LEFT JOIN sis_term AS st USING (sis_student_id)
)
SELECT
  r.campus_user_id, r.sis_student_id, r.course_id, CAST(NULL AS INT64) AS item_id,
  TO_JSON(STRUCT(r.first_name AS first_name, r.course_id AS course_id, r.course_code AS course_code,
                 r.course_name AS course_name, r.course_name AS unopened_courses)) AS payload,
  TO_JSON(STRUCT(r.enrol_start_at AS enrolment_start_at,
                 TIMESTAMP_DIFF(v_as_of, r.enrol_start_at, HOUR) AS hours_since_enrolment,
                 r.term_start_at AS term_start_at, r.clock_start_at AS clock_start_at,
                 TIMESTAMP_DIFF(v_as_of, r.clock_start_at, HOUR) AS hours_since_clock_start)) AS trigger_snapshot
FROM clock AS r
LEFT JOIN touch AS t ON t.user_id = r.campus_user_id AND t.course_id = r.course_id
WHERE t.user_id IS NULL
  AND r.clock_start_at <= TIMESTAMP_SUB(v_as_of, INTERVAL v_grace_hours HOUR)
