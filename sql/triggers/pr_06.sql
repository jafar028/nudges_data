-- PR-06 Assignment not submitted | scope item | lifecycle condition
-- Holds while an assignment is open to the student and they (or their group) have no submitted work for it.
-- Open: published, visible, not deleted, in a published module; available_from NULL or past; available_until NULL or future.
-- Assigned: assign_to_everyone (or no settings row), or the student / their cohort / their group is listed.
-- The audience arrays are JSON; only one live assignment uses them (Phase 0), but they are honoured.
-- Due-date filter (decision 3 Dec 2026): with require_due_date (default TRUE) only assignments that have a
-- due_date are nudged; past-due ones still count while they remain open (include_past_due, default TRUE).
-- Source: Campus backend.
-- @param require_due_date BOOL default TRUE
-- @param include_past_due BOOL default TRUE
WITH my_groups AS (
  SELECT DISTINCT user_id, course_id, group_id
  FROM `miva-production.miva_campus_public.course_group_memberships` WHERE status = 'active'
),
my_cohorts AS (
  SELECT DISTINCT r.campus_user_id, r.course_id, ec.cohort_id
  FROM roster AS r
  JOIN `miva-production.miva_campus_public.course_enrollment_cohorts` AS ec ON ec.course_enrollment_id = r.enrollment_id
),
open_asg AS (
  SELECT ca.id AS course_activity_id, ca.course_id, ca.title AS assignment_name,
         st.due_date, st.available_from, st.available_until,
         IFNULL(st.assign_to_everyone, TRUE) AS to_everyone,
         JSON_VALUE_ARRAY(st.cohort_ids) AS cohort_ids,
         JSON_VALUE_ARRAY(st.group_ids) AS group_ids,
         JSON_VALUE_ARRAY(st.student_ids) AS student_ids
  FROM `miva-production.miva_campus_public.course_activity` AS ca
  JOIN `miva-production.miva_campus_public.course_modules` AS m
    ON m.id = ca.module_id AND m.state = 'published' AND m.deleted_at IS NULL
  LEFT JOIN `miva-production.miva_campus_public.course_activity_settings` AS st
    ON st.course_activity_id = ca.id AND st.deleted_at IS NULL
  WHERE ca.kind = 'assignment' AND ca.state = 'published' AND ca.is_visible AND ca.deleted_at IS NULL
    AND (st.available_from IS NULL OR st.available_from <= v_as_of)
    AND (st.available_until IS NULL OR st.available_until > v_as_of)
    AND (NOT v_require_due_date OR st.due_date IS NOT NULL)
    AND (v_include_past_due OR st.due_date IS NULL OR st.due_date >= v_as_of)
    AND ca.course_id IN (SELECT course_id FROM roster)
),
pairs AS (
  SELECT r.campus_user_id, r.sis_student_id, r.first_name, r.course_id, r.course_name, o.*  EXCEPT (course_id)
  FROM roster AS r JOIN open_asg AS o ON o.course_id = r.course_id
),
cohort_hit AS (
  SELECT DISTINCT p.campus_user_id, p.course_activity_id
  FROM pairs AS p
  CROSS JOIN UNNEST(IFNULL(p.cohort_ids, [])) AS cid
  JOIN my_cohorts AS mc
    ON mc.campus_user_id = p.campus_user_id AND mc.course_id = p.course_id AND CAST(mc.cohort_id AS STRING) = cid
),
group_hit AS (
  SELECT DISTINCT p.campus_user_id, p.course_activity_id
  FROM pairs AS p
  CROSS JOIN UNNEST(IFNULL(p.group_ids, [])) AS gid
  JOIN my_groups AS mg
    ON mg.user_id = p.campus_user_id AND mg.course_id = p.course_id AND CAST(mg.group_id AS STRING) = gid
),
submitted AS (
  -- submitted work by the student, or by a group the student is in
  SELECT DISTINCT p.campus_user_id, p.course_activity_id
  FROM pairs AS p
  JOIN `miva-production.miva_campus_public.assignment_submissions` AS sb
    ON sb.course_activity_id = p.course_activity_id AND sb.submitted_at IS NOT NULL AND sb.deleted_at IS NULL
  LEFT JOIN my_groups AS mg
    ON mg.user_id = p.campus_user_id AND mg.course_id = p.course_id AND mg.group_id = sb.group_id
  WHERE sb.submitter_user_id = p.campus_user_id OR mg.group_id IS NOT NULL
)
SELECT
  p.campus_user_id, p.sis_student_id, p.course_id, p.course_activity_id AS item_id,
  TO_JSON(STRUCT(p.first_name AS first_name, p.course_id AS course_id, p.course_name AS course_name,
                 p.course_activity_id AS course_activity_id, p.assignment_name AS assignment_name,
                 p.due_date AS due_date)) AS payload,
  TO_JSON(STRUCT(p.available_from AS available_from, p.available_until AS available_until, p.due_date AS due_date,
                 p.to_everyone AS assign_to_everyone)) AS trigger_snapshot
FROM pairs AS p
LEFT JOIN cohort_hit AS ch USING (campus_user_id, course_activity_id)
LEFT JOIN group_hit  AS gh USING (campus_user_id, course_activity_id)
LEFT JOIN submitted  AS sb USING (campus_user_id, course_activity_id)
WHERE (p.to_everyone
       OR CAST(p.campus_user_id AS STRING) IN UNNEST(IFNULL(p.student_ids, []))
       OR ch.campus_user_id IS NOT NULL
       OR gh.campus_user_id IS NOT NULL)
  AND sb.campus_user_id IS NULL
