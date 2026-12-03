-- GENERATED preview of ON-01: read-only, writes nothing.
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
  -- ON-01 Meet MIND | scope student | lifecycle event
  -- Fires once per NEW student: users record created after go_live_date, and no earlier ON-01 row.
  -- Source: Campus users.created_at via nudge_student_state.first_seen_on_roster_date.
  -- @param go_live_date DATE
  SELECT
    s.campus_user_id, s.sis_student_id,
    CAST(NULL AS INT64) AS course_id, CAST(NULL AS INT64) AS item_id,
    TO_JSON(STRUCT(s.first_name AS first_name, s.programme AS programme, s.cohort AS cohort)) AS payload,
    TO_JSON(STRUCT(s.first_seen_on_roster_date AS first_seen_on_roster_date, CURRENT_DATE('Africa/Lagos') AS go_live_date)) AS trigger_snapshot
  FROM state_preview AS s
  WHERE s.is_active
    AND s.campus_user_id IN (SELECT campus_user_id FROM roster)
    AND s.first_seen_on_roster_date > CURRENT_DATE('Africa/Lagos')
    AND NOT EXISTS (SELECT 1 FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS q
                    WHERE q.nudge_id = "ON-01" AND q.campus_user_id = s.campus_user_id
                      AND q.run_date < CURRENT_DATE('Africa/Lagos'))
)
