-- ON-01 Meet MIND | scope student | lifecycle event
-- Fires once per NEW student: users record created after go_live_date, and no earlier ON-01 row.
-- Source: Campus users.created_at via nudge_student_state.first_seen_on_roster_date.
-- @param go_live_date DATE
SELECT
  s.campus_user_id, s.sis_student_id,
  CAST(NULL AS INT64) AS course_id, CAST(NULL AS INT64) AS item_id,
  TO_JSON(STRUCT(s.first_name AS first_name, s.programme AS programme, s.cohort AS cohort)) AS payload,
  TO_JSON(STRUCT(s.first_seen_on_roster_date AS first_seen_on_roster_date, v_go_live_date AS go_live_date)) AS trigger_snapshot
FROM {{STATE_TABLE}} AS s
WHERE s.is_active
  AND s.campus_user_id IN (SELECT campus_user_id FROM roster)
  AND s.first_seen_on_roster_date > v_go_live_date
  AND NOT EXISTS (SELECT 1 FROM `{{DS}}.nudge_queue` AS q
                  WHERE q.nudge_id = v_nudge_id AND q.campus_user_id = s.campus_user_id
                    AND q.run_date < p_run_date)
