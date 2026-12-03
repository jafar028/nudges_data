-- Brief section 8 checks, read-only. Replace @run_date with the date being checked.
-- 1. Catalogue
SELECT 'catalogue' AS chk, COUNT(*) AS n_rows, COUNTIF(is_active) AS n_active, COUNT(*) - COUNT(DISTINCT nudge_id) AS dup_ids
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`;

-- 2. Student state
SELECT 'student_state' AS chk, COUNT(*) AS n_rows, COUNT(DISTINCT campus_user_id) AS ids,
       COUNTIF(is_active) AS active, COUNTIF(sis_student_id IS NULL) AS null_sis
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_student_state`;

-- 3. Run log for the date
SELECT nudge_id, status, rows_written, message
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
WHERE run_date = @run_date
QUALIFY ROW_NUMBER() OVER (PARTITION BY nudge_id ORDER BY started_at DESC) = 1
ORDER BY nudge_id;

-- 4. Queue integrity for the date
SELECT q.nudge_id, c.scope, COUNT(*) AS n_rows,
  COUNT(*) - COUNT(DISTINCT q.evaluation_id) AS dup_eval_ids,
  COUNTIF(s.campus_user_id IS NULL) AS orphan_students,
  COUNTIF((c.scope = 'student') != (q.course_id IS NULL)) AS bad_course_id,
  COUNTIF((c.scope = 'item') != (q.item_id IS NOT NULL)) AS bad_item_id
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS q
JOIN `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue` AS c USING (nudge_id)
LEFT JOIN `gen-lang-client-0625543859.unified_schema_prod.nudge_student_state` AS s USING (campus_user_id)
WHERE q.run_date = @run_date
GROUP BY 1, 2 ORDER BY 1;

-- 6. Payload covers every non-link placeholder (links: *_link / *_links)
WITH ph AS (
  SELECT nudge_id, p
  FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`,
       UNNEST(REGEXP_EXTRACT_ALL(message_template, r'\{(\w+)\}')) AS p
  WHERE is_active AND NOT REGEXP_CONTAINS(p, r'_links?$')
)
SELECT ph.nudge_id, ph.p AS placeholder, COUNT(q.nudge_id) AS rows_checked,
       COUNTIF(q.nudge_id IS NOT NULL AND ph.p NOT IN UNNEST(JSON_KEYS(q.payload, 1))) AS rows_missing_key
FROM ph
LEFT JOIN `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS q
  ON q.nudge_id = ph.nudge_id AND q.run_date = @run_date
GROUP BY 1, 2 ORDER BY 1, 2;

-- 7. Reasonableness
SELECT q.nudge_id, COUNT(*) AS n_rows, COUNT(DISTINCT q.campus_user_id) AS students,
  ROUND(COUNT(DISTINCT q.campus_user_id) / (SELECT COUNTIF(is_active) FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_student_state`), 3) AS share_of_students
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_queue` AS q
WHERE q.run_date = @run_date GROUP BY 1 ORDER BY 1;

-- 10. View
SELECT nudge_id, COUNT(*) AS showing, COUNT(DISTINCT campus_user_id) AS students
FROM `gen-lang-client-0625543859.unified_schema_prod.mart_nudges_active`
GROUP BY ROLLUP (nudge_id) ORDER BY nudge_id;
