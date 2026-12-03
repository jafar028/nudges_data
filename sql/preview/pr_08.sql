-- GENERATED preview of PR-08: read-only, writes nothing.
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
  -- PR-08 Course gone quiet | scope course | lifecycle condition
  -- Holds while the student has done no learning work in a course for quiet_days or more (they have done some
  -- before, so the course was opened this term) and has learning activity in at least one other of their courses
  -- within quiet_days. Days are counted in Africa/Lagos dates against CURRENT_DATE('Africa/Lagos'), like MIND's fm_engagement.
  -- Source: Campus backend + telemetry (decision: same logic for all students); DBA results are cross-checked
  -- against mind_live_dba.fm_engagement.days_since_last_event.
  -- @param quiet_days INT64
  WITH touch AS (
        -- one row per student x course: when they last did learning work, and whether they ever opened it.
        -- 'learning' = progress rows, quiz attempts, assignment submissions, video watch progress, and
        --              learning telemetry (same family as MIND's src_learning_events, plus video_* and quiz_attempt_saved).
        -- 'open'     = navigation telemetry (course/module/gradebook viewed) and course_enrollments.last_access_at.
        SELECT user_id, course_id,
          MAX(IF(kind = 'learning', ts, NULL)) AS last_learning_at,
          MIN(ts) AS first_touch_at,
          MAX(ts) AS last_touch_at,
          ARRAY_TO_STRING(ARRAY_AGG(DISTINCT src ORDER BY src), ',') AS touch_sources
        FROM (
          SELECT l.user_id, SAFE_CAST(JSON_VALUE(l.properties, '$.course_id') AS INT64) AS course_id, l.occurred_at AS ts,
            IF(l.event_key IN ('course_viewed', 'module_viewed', 'gradebook_viewed'), 'open', 'learning') AS kind,
            'telemetry' AS src
          FROM `miva-production.miva_campus_public.lms_events_native` AS l
          WHERE l.occurred_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 130 DAY)   -- table keeps ~120 days
            AND l.occurred_at <= CURRENT_TIMESTAMP()
            AND (l.event_key IN ('course_viewed', 'module_viewed', 'gradebook_viewed',
                                 'activity_viewed', 'activity_started', 'activity_completed', 'module_completed',
                                 'file_downloaded', 'quiz_started', 'quiz_attempt_saved', 'quiz_submitted',
                                 'assignment_viewed', 'assignment_started', 'assignment_submitted')
                 OR STARTS_WITH(l.event_key, 'video_'))
            AND l.user_id IN (SELECT campus_user_id FROM roster)
          UNION ALL
          SELECT user_id, course_id, COALESCE(completed_at, created_at), 'learning', 'progress'
          FROM `miva-production.miva_campus_public.student_activity_progress`
          UNION ALL
          SELECT user_id, course_id, COALESCE(submitted_at, started_at, created_at), 'learning', 'quiz'
          FROM `miva-production.miva_campus_public.course_quiz_attempts`
          UNION ALL
          SELECT submitter_user_id, course_id, COALESCE(submitted_at, created_at), 'learning', 'assignment'
          FROM `miva-production.miva_campus_public.assignment_submissions` WHERE deleted_at IS NULL
          UNION ALL
          SELECT user_id, course_id, COALESCE(last_event_at, updated_at), 'learning', 'media'
          FROM `miva-production.miva_campus_public.student_media_watch_progress`
          UNION ALL
          SELECT user_id, course_id, last_access_at, 'open', 'last_access'
          FROM `miva-production.miva_campus_public.course_enrollments`
          WHERE last_access_at IS NOT NULL AND deleted_at IS NULL
        )
        WHERE course_id IS NOT NULL AND ts IS NOT NULL AND ts <= CURRENT_TIMESTAMP()
        GROUP BY user_id, course_id
  ),
  nxt AS (
        -- the next uncompleted activity per roster student x course, in course order
        -- (module position, then activity position, then id). Completed = a progress row with
        -- mark_as_done / mark_completed, a submitted quiz attempt, or an assignment submission.
        -- Pages titled "Announcement" / "Announcements" are skipped: they are not a useful next step
        -- (decision 3 Dec 2026).
        SELECT r.campus_user_id, r.course_id, ca.id AS course_activity_id, ca.title AS activity_title, ca.kind AS activity_kind
        FROM roster AS r
        JOIN `miva-production.miva_campus_public.course_activity` AS ca
          ON ca.course_id = r.course_id AND ca.state = 'published' AND ca.is_visible AND ca.deleted_at IS NULL
         AND NOT REGEXP_CONTAINS(LOWER(TRIM(ca.title)), r'^announcements?$')
        JOIN `miva-production.miva_campus_public.course_modules` AS m
          ON m.id = ca.module_id AND m.state = 'published' AND m.deleted_at IS NULL
        WHERE NOT EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.student_activity_progress` AS p
                          WHERE p.user_id = r.campus_user_id AND p.course_activity_id = ca.id
                            AND p.action IN ('mark_as_done', 'mark_completed'))
          AND NOT EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.course_quiz_attempts` AS a
                          WHERE a.user_id = r.campus_user_id AND a.course_activity_id = ca.id AND a.status IN ('submitted', 'graded'))
          AND NOT EXISTS (SELECT 1 FROM `miva-production.miva_campus_public.assignment_submissions` AS sb
                          WHERE sb.submitter_user_id = r.campus_user_id AND sb.course_activity_id = ca.id
                            AND sb.submitted_at IS NOT NULL AND sb.deleted_at IS NULL)
        QUALIFY ROW_NUMBER() OVER (PARTITION BY r.campus_user_id, r.course_id
                                   ORDER BY m.position, ca.position, ca.id) = 1
  ),
  rc AS (
    SELECT r.campus_user_id, r.sis_student_id, r.first_name, r.course_id, r.course_name,
           t.last_learning_at,
           DATE_DIFF(CURRENT_DATE('Africa/Lagos'), DATE(t.last_learning_at, 'Africa/Lagos'), DAY) AS days_since
    FROM roster AS r
    LEFT JOIN touch AS t ON t.user_id = r.campus_user_id AND t.course_id = r.course_id
  ),
  others AS (
    SELECT campus_user_id, COUNTIF(days_since < CAST(21 AS INT64)) AS active_courses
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
    AND rc.days_since >= CAST(21 AS INT64)
    AND o.active_courses >= 1          -- the quiet course itself is not counted (its days_since >= quiet_days)
)
