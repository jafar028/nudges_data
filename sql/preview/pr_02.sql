-- GENERATED preview of PR-02: read-only, writes nothing.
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
  -- PR-02 Behind on quizzes | scope course | lifecycle condition
  -- No BEHIND_ON_QUIZZES flag exists for Campus (Phase 0), so this is the brief's fallback "common quiz" rule:
  -- a common quiz is a published, visible quiz (in a published module) attempted (submitted/graded) by more than
  -- majority_share of the course's active students. If the course has >= min_common_quizzes common quizzes and
  -- >= min_class_size students, the nudge holds for a student who attempted fewer than behind_ratio of them.
  -- graded_only = false (decision 2 Dec 2026) counts ungraded quizzes too; all DBA quizzes are tagged ungraded.
  -- @param min_common_quizzes INT64
  -- @param majority_share FLOAT64
  -- @param behind_ratio FLOAT64
  -- @param min_class_size INT64
  -- @param graded_only BOOL default TRUE
  WITH quizzes AS (
    SELECT ca.course_id, ca.id AS course_activity_id, ca.title AS quiz_name, m.position AS module_pos, ca.position AS act_pos
    FROM `miva-production.miva_campus_public.course_activity` AS ca
    JOIN `miva-production.miva_campus_public.course_modules` AS m
      ON m.id = ca.module_id AND m.state = 'published' AND m.deleted_at IS NULL
    LEFT JOIN `miva-production.miva_campus_public.course_quizzes` AS q ON q.id = ca.activity_id
    WHERE ca.kind = 'quiz' AND ca.state = 'published' AND ca.is_visible AND ca.deleted_at IS NULL
      AND (NOT FALSE OR q.grading_tag = 'graded')
      AND ca.course_id IN (SELECT course_id FROM roster)
  ),
  class AS (SELECT course_id, COUNT(DISTINCT campus_user_id) AS class_size FROM roster GROUP BY course_id),
  att AS (
    SELECT DISTINCT a.user_id, a.course_activity_id
    FROM `miva-production.miva_campus_public.course_quiz_attempts` AS a
    JOIN roster AS r ON r.campus_user_id = a.user_id AND r.course_id = a.course_id
    WHERE a.status IN ('submitted', 'graded')
  ),
  common AS (
    SELECT q.course_id, q.course_activity_id, q.quiz_name, q.module_pos, q.act_pos, c.class_size
    FROM quizzes AS q
    JOIN class AS c USING (course_id)
    LEFT JOIN att USING (course_activity_id)
    GROUP BY q.course_id, q.course_activity_id, q.quiz_name, q.module_pos, q.act_pos, c.class_size
    HAVING COUNT(att.user_id) > CAST(0.5 AS FLOAT64) * c.class_size
  ),
  eligible AS (
    SELECT course_id, class_size, COUNT(*) AS common_quizzes
    FROM common GROUP BY course_id, class_size
    HAVING COUNT(*) >= CAST(3 AS INT64) AND class_size >= CAST(10 AS INT64)
  ),
  per_student AS (
    SELECT r.campus_user_id, r.sis_student_id, r.first_name, r.course_id, r.course_name,
           e.common_quizzes, e.class_size, COUNT(att.user_id) AS student_attempted
    FROM roster AS r
    JOIN eligible AS e USING (course_id)
    JOIN common AS cq USING (course_id)
    LEFT JOIN att ON att.user_id = r.campus_user_id AND att.course_activity_id = cq.course_activity_id
    GROUP BY r.campus_user_id, r.sis_student_id, r.first_name, r.course_id, r.course_name, e.common_quizzes, e.class_size
  ),
  next_quiz AS (
    SELECT r.campus_user_id, cq.course_id, cq.course_activity_id, cq.quiz_name
    FROM roster AS r
    JOIN common AS cq USING (course_id)
    LEFT JOIN att ON att.user_id = r.campus_user_id AND att.course_activity_id = cq.course_activity_id
    WHERE att.user_id IS NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY r.campus_user_id, cq.course_id
                               ORDER BY cq.module_pos, cq.act_pos, cq.course_activity_id) = 1
  )
  SELECT
    p.campus_user_id, p.sis_student_id, p.course_id, CAST(NULL AS INT64) AS item_id,
    TO_JSON(STRUCT(p.first_name AS first_name, p.course_id AS course_id, p.course_name AS course_name,
                   p.common_quizzes - p.student_attempted AS quizzes_missed,
                   n.course_activity_id AS course_activity_id, n.quiz_name AS quiz_name, n.quiz_name AS next_quiz)) AS payload,
    TO_JSON(STRUCT(p.common_quizzes AS common_quizzes, p.student_attempted AS student_attempted,
                   p.class_size AS class_size, FALSE AS graded_only)) AS trigger_snapshot
  FROM per_student AS p
  LEFT JOIN next_quiz AS n USING (campus_user_id, course_id)
  WHERE p.student_attempted < CAST(0.5 AS FLOAT64) * p.common_quizzes
)
