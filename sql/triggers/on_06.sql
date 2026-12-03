-- ON-06 Welcome back | scope student | lifecycle event | built and tested, left INACTIVE
-- Fires once per returning student when a new term starts: p_run_date >= term_start_date, the previous successful
-- ON-06 run was before term_start_date, the student's users record predates the term, they have an active
-- enrolment now, and they have no ON-06 row yet this term.
-- term_start_date comes from params (Jafar sets it each term). SIS has only a per-student
-- current_semester_start_date, not a term calendar (Phase 0).
-- WARNING: activating ON-06 while term_start_date is in the past makes it fire at once for every existing student.
-- @param term_start_date DATE
SELECT
  s.campus_user_id, s.sis_student_id,
  CAST(NULL AS INT64) AS course_id, CAST(NULL AS INT64) AS item_id,
  TO_JSON(STRUCT(s.first_name AS first_name, c.course_list AS course_list, s.success_advisor AS success_advisor)) AS payload,
  TO_JSON(STRUCT(v_term_start_date AS term_start_date, s.first_seen_on_roster_date AS first_seen_on_roster_date,
                 ARRAY_LENGTH(c.course_list) AS courses_this_term)) AS trigger_snapshot
FROM {{STATE_TABLE}} AS s
JOIN (SELECT campus_user_id, ARRAY_AGG(course_name ORDER BY course_name) AS course_list
      FROM roster GROUP BY campus_user_id) AS c USING (campus_user_id)
WHERE s.is_active
  AND p_run_date >= v_term_start_date
  AND (v_prev_run IS NULL OR v_prev_run < v_term_start_date)
  AND s.first_seen_on_roster_date < v_term_start_date
  AND NOT EXISTS (SELECT 1 FROM `{{DS}}.nudge_queue` AS q
                  WHERE q.nudge_id = v_nudge_id AND q.campus_user_id = s.campus_user_id
                    AND q.run_date >= v_term_start_date AND q.run_date < p_run_date)
