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
    AND (NOT v_graded_only OR q.grading_tag = 'graded')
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
  HAVING COUNT(att.user_id) > v_majority_share * c.class_size
),
eligible AS (
  SELECT course_id, class_size, COUNT(*) AS common_quizzes
  FROM common GROUP BY course_id, class_size
  HAVING COUNT(*) >= v_min_common_quizzes AND class_size >= v_min_class_size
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
                 p.class_size AS class_size, v_graded_only AS graded_only)) AS trigger_snapshot
FROM per_student AS p
LEFT JOIN next_quiz AS n USING (campus_user_id, course_id)
WHERE p.student_attempted < v_behind_ratio * p.common_quizzes
