-- H24-02 Registered course not opened | scope course | lifecycle condition
-- Holds while the enrolment started more than grace_hours ago and the student has never touched the course:
-- no last_access_at, no course telemetry, no progress / quiz / assignment / video rows (see _course_touch.sql).
-- Source: Campus backend + telemetry (last_access_at alone misses ~10% of opened courses; Phase 0).
-- @param grace_hours INT64
WITH touch AS (
{{COURSE_TOUCH}}
)
SELECT
  r.campus_user_id, r.sis_student_id, r.course_id, CAST(NULL AS INT64) AS item_id,
  TO_JSON(STRUCT(r.first_name AS first_name, r.course_id AS course_id, r.course_code AS course_code,
                 r.course_name AS course_name, r.course_name AS unopened_courses)) AS payload,
  TO_JSON(STRUCT(r.enrol_start_at AS enrolment_start_at,
                 TIMESTAMP_DIFF(v_as_of, r.enrol_start_at, HOUR) AS hours_since_enrolment)) AS trigger_snapshot
FROM roster AS r
LEFT JOIN touch AS t ON t.user_id = r.campus_user_id AND t.course_id = r.course_id
WHERE t.user_id IS NULL
  AND r.enrol_start_at <= TIMESTAMP_SUB(v_as_of, INTERVAL v_grace_hours HOUR)
