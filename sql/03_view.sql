-- Step 1c: the dev-team view (brief section 5.5). One row per nudge currently showing.
CREATE OR REPLACE VIEW `gen-lang-client-0625543859.unified_schema_prod.mart_nudges_active` AS
WITH last_run AS (
  -- latest successful evaluation of each nudge in the last 7 days
  SELECT nudge_id, MAX(run_date) AS run_date
  FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
  WHERE status = 'success'
    AND run_date >= DATE_SUB(CURRENT_DATE('Africa/Lagos'), INTERVAL 7 DAY)
  GROUP BY nudge_id
),
live AS (
  SELECT
    q.nudge_instance_id, q.nudge_id, q.campus_user_id, q.sis_student_id,
    q.course_id, q.item_id, q.first_triggered_date, q.run_date AS last_evaluated_date,
    q.payload,
    c.category, c.name, c.kind, c.sort_order, c.message_template, c.hidden_by
  FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS q
  JOIN `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue` AS c USING (nudge_id)
  LEFT JOIN last_run AS r USING (nudge_id)
  WHERE c.is_active
    AND q.run_date >= DATE_SUB(CURRENT_DATE('Africa/Lagos'), INTERVAL 60 DAY)
    AND (
      (c.lifecycle = 'condition' AND q.run_date = r.run_date)
      OR
      (c.lifecycle = 'event'
        AND q.run_date > DATE_SUB(CURRENT_DATE('Africa/Lagos'), INTERVAL c.display_days DAY))
    )
)
SELECT l.* EXCEPT (hidden_by)
FROM live AS l
WHERE NOT EXISTS (
  SELECT 1
  FROM live AS w
  WHERE w.campus_user_id = l.campus_user_id
    AND w.nudge_id IN UNNEST(l.hidden_by)
    AND (l.course_id IS NULL OR w.course_id IS NULL OR w.course_id = l.course_id)
);
