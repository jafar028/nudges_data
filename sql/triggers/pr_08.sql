-- PR-08 Course gone quiet | scope course | lifecycle condition
-- Holds while the student has done no learning work in a course for quiet_days or more (they have done some
-- before, so the course was opened this term) and has learning activity in at least one other of their courses
-- within quiet_days. Days are counted in Africa/Lagos dates against p_run_date, like MIND's fm_engagement.
-- Source: Campus backend + telemetry (decision: same logic for all students); DBA results are cross-checked
-- against mind_live_dba.fm_engagement.days_since_last_event.
-- @param quiet_days INT64
WITH touch AS (
{{COURSE_TOUCH}}
),
nxt AS (
{{NEXT_ACTIVITY}}
),
rc AS (
  SELECT r.campus_user_id, r.sis_student_id, r.first_name, r.course_id, r.course_name,
         t.last_learning_at,
         DATE_DIFF(p_run_date, DATE(t.last_learning_at, 'Africa/Lagos'), DAY) AS days_since
  FROM roster AS r
  LEFT JOIN touch AS t ON t.user_id = r.campus_user_id AND t.course_id = r.course_id
),
others AS (
  SELECT campus_user_id, COUNTIF(days_since < v_quiet_days) AS active_courses
  FROM rc GROUP BY campus_user_id
)
SELECT
  rc.campus_user_id, rc.sis_student_id, rc.course_id, CAST(NULL AS INT64) AS item_id,
  TO_JSON(STRUCT(rc.first_name AS first_name, rc.course_id AS course_id, rc.course_name AS course_name,
                 rc.days_since AS days_since_last_event,
                 n.course_activity_id AS course_activity_id, n.activity_title AS activity_title,
                 n.activity_title AS next_activity)) AS payload,
  TO_JSON(STRUCT(rc.last_learning_at AS last_event_at, rc.days_since AS days_since_last_event,
                 o.active_courses AS other_courses_active)) AS trigger_snapshot
FROM rc
JOIN others AS o USING (campus_user_id)
LEFT JOIN nxt AS n USING (campus_user_id, course_id)
WHERE rc.last_learning_at IS NOT NULL
  AND rc.days_since >= v_quiet_days
  AND o.active_courses >= 1          -- the quiet course itself is not counted (its days_since >= quiet_days)
