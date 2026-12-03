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
