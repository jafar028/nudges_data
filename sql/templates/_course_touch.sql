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
        WHERE l.occurred_at >= TIMESTAMP_SUB(v_as_of, INTERVAL 130 DAY)   -- table keeps ~120 days
          AND l.occurred_at <= v_as_of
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
      WHERE course_id IS NOT NULL AND ts IS NOT NULL AND ts <= v_as_of
      GROUP BY user_id, course_id
