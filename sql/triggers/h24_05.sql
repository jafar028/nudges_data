-- H24-05 No first learning activity | scope student | lifecycle condition
-- Holds while first_login_at is more than grace_hours ago and the student has no learning activity in any course
-- (progress rows, quiz attempts, assignment submissions, video watch progress, learning telemetry).
-- Payload suggests a first step: the first published visible activity in the student's earliest-enrolled course.
-- Source: Campus backend + telemetry.
-- @param grace_hours INT64
WITH touch AS (
{{COURSE_TOUCH}}
),
nxt AS (
{{NEXT_ACTIVITY}}
),
learners AS (SELECT DISTINCT user_id FROM touch WHERE last_learning_at IS NOT NULL),
first_step AS (
  SELECT n.campus_user_id, n.course_id, r.course_name, n.course_activity_id, n.activity_title
  FROM nxt AS n JOIN roster AS r USING (campus_user_id, course_id)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY n.campus_user_id ORDER BY r.enrol_start_at, r.course_id) = 1
)
SELECT
  s.campus_user_id, s.sis_student_id,
  CAST(NULL AS INT64) AS course_id, CAST(NULL AS INT64) AS item_id,
  TO_JSON(STRUCT(s.first_name AS first_name, f.course_id AS course_id, f.course_name AS course_name,
                 f.course_activity_id AS course_activity_id, f.activity_title AS activity_title,
                 f.activity_title AS first_activity)) AS payload,
  TO_JSON(STRUCT(s.first_login_at AS first_login_at,
                 TIMESTAMP_DIFF(v_as_of, s.first_login_at, HOUR) AS hours_since_first_login)) AS trigger_snapshot
FROM {{STATE_TABLE}} AS s
LEFT JOIN first_step AS f USING (campus_user_id)
WHERE s.is_active
  AND s.campus_user_id IN (SELECT campus_user_id FROM roster)
  AND s.first_login_at <= TIMESTAMP_SUB(v_as_of, INTERVAL v_grace_hours HOUR)
  AND s.campus_user_id NOT IN (SELECT user_id FROM learners)
