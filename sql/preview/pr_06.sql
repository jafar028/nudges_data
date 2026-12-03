-- GENERATED preview of PR-06: read-only, writes nothing.
WITH state_preview AS (SELECT *, TRUE AS is_active FROM (
  -- Source rows for nudge_student_state: one row per Campus student who passes the student filter today.
  -- Used by sp_nudge_refresh_student_state (MERGE source) and by the read-only previews.
  -- Placeholders filled by tools/build_procedures.py: CURRENT_TIMESTAMP() (TIMESTAMP).
  SELECT
    u.id                                         AS campus_user_id,
    u.external_id                                AS sis_student_id,
    -- Campus stores first names in lowercase. Prefer the SIS spelling when it is the same name, then
    -- capitalise any name that is still all lower or all upper case (decision 3 Dec 2026).
    (SELECT IF(nm IN (LOWER(nm), UPPER(nm)), INITCAP(nm), nm)
     FROM UNNEST([CASE
       WHEN LOWER(TRIM(sis.first_name)) = LOWER(TRIM(u.first_name)) THEN TRIM(sis.first_name)
       ELSE COALESCE(NULLIF(TRIM(u.first_name), ''), NULLIF(TRIM(sis.first_name), ''))
     END]) AS nm) AS first_name,
    sis.current_program                          AS programme,
    sis.current_cohort                           AS cohort,
    sis.current_semester                         AS current_semester,
    NULLIF(TRIM(sis.success_advisor), '')        AS success_advisor,
    q.enrolled_at                                AS enrolled_at,
    DATE(u.created_at, 'Africa/Lagos')           AS first_seen_on_roster_date,
    COALESCE(ev.first_login_event_at, u.last_login_at) AS first_login_at,
    CASE WHEN u.last_login_at IS NULL THEN ev.last_login_event_at
         WHEN ev.last_login_event_at IS NULL THEN u.last_login_at
         ELSE GREATEST(u.last_login_at, ev.last_login_event_at) END AS last_login_at
  FROM `miva-production.miva_campus_public.users` AS u
  JOIN (
    -- qualifying enrolments: active, in a published live course, Student role on that course, no staff role on it
    SELECT e.user_id, MIN(COALESCE(e.start_at, e.created_at)) AS enrolled_at
    FROM `miva-production.miva_campus_public.course_enrollments` AS e
    JOIN `miva-production.miva_campus_public.courses` AS c
      ON c.id = e.course_id AND c.state = 'published' AND c.deleted_at IS NULL
    WHERE e.status = 'active' AND e.deleted_at IS NULL
      AND EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.role_assignments` AS ra
                  WHERE ra.user_id = e.user_id AND ra.course_id = e.course_id AND ra.role_id = 1)
      AND NOT EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.role_assignments` AS ra
                      WHERE ra.user_id = e.user_id AND ra.course_id = e.course_id AND ra.role_id IN (6, 7))
    GROUP BY e.user_id
  ) AS q ON q.user_id = u.id
  JOIN (
    SELECT * FROM `miva-production.tables.st_sis_enrolled_students`
    WHERE student_id IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY student_id ORDER BY updated_at DESC, enrolment_date DESC) = 1
  ) AS sis ON CAST(sis.student_id AS STRING) = u.external_id
  LEFT JOIN (
    -- telemetry keeps ~120 days; scan the whole retained window (clustered on event_key, ~30 MB)
    SELECT user_id, MIN(occurred_at) AS first_login_event_at, MAX(occurred_at) AS last_login_event_at
    FROM `miva-production.miva_campus_public.lms_events_native`
    WHERE occurred_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 130 DAY)
      AND occurred_at <= CURRENT_TIMESTAMP()
      AND event_key = 'user_logged_in'
    GROUP BY user_id
  ) AS ev ON ev.user_id = u.id
  WHERE u.deleted_at IS NULL
    AND u.external_id IS NOT NULL
    AND u.id NOT IN (SELECT user_id FROM `miva-production.miva_campus_public.role_assignments`
                     WHERE role_id IN (2, 3) AND course_id IS NULL AND user_id IS NOT NULL)
)),
roster AS (
    SELECT
      s.campus_user_id, s.sis_student_id, s.first_name,
      e.id AS enrollment_id, c.id AS course_id, c.code AS course_code, c.title AS course_name,
      COALESCE(e.start_at, e.created_at) AS enrol_start_at, e.last_access_at
    FROM state_preview AS s
    JOIN `miva-production.miva_campus_public.course_enrollments` AS e
      ON e.user_id = s.campus_user_id AND e.status = 'active' AND e.deleted_at IS NULL
    JOIN `miva-production.miva_campus_public.courses` AS c
      ON c.id = e.course_id AND c.state = 'published' AND c.deleted_at IS NULL
    WHERE s.is_active
      AND EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.role_assignments` AS ra
                  WHERE ra.user_id = e.user_id AND ra.course_id = e.course_id AND ra.role_id = 1)
      AND NOT EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.role_assignments` AS ra
                      WHERE ra.user_id = e.user_id AND ra.course_id = e.course_id AND ra.role_id IN (6, 7))
    QUALIFY ROW_NUMBER() OVER (PARTITION BY s.campus_user_id, c.id ORDER BY e.start_at DESC, e.id DESC) = 1
)
SELECT * FROM (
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
      AND (st.available_from IS NULL OR st.available_from <= CURRENT_TIMESTAMP())
      AND (st.available_until IS NULL OR st.available_until > CURRENT_TIMESTAMP())
      AND (NOT TRUE OR st.due_date IS NOT NULL)
      AND (TRUE OR st.due_date IS NULL OR st.due_date >= CURRENT_TIMESTAMP())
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
)
