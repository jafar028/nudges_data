-- The daily run: checks the data is fresh, updates the student list, then runs every switched-on nudge.
-- Called once a day by the scheduled query "mind_nudges_daily" (07:00 Lagos).
-- Safe to run again by hand on the same day: each step replaces that day's rows.
CREATE OR REPLACE PROCEDURE `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_run_daily`()
OPTIONS (description = "MIND nudges daily run: freshness check, student list, then each active nudge. Logs to nudge_run_log as ORCHESTRATOR. Raises at the end if any step failed, so the scheduled run shows as failed.")
BEGIN
  DECLARE v_run_date DATE DEFAULT CURRENT_DATE('Africa/Lagos');
  DECLARE v_started  TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
  DECLARE v_run_id   STRING DEFAULT FORMAT('ORCHESTRATOR_%s_%s', FORMAT_DATE('%Y%m%d', CURRENT_DATE('Africa/Lagos')), FORMAT_TIMESTAMP('%H%M%S', CURRENT_TIMESTAMP()));
  DECLARE v_stale    STRING;
  DECLARE v_failed   ARRAY<STRING> DEFAULT [];
  DECLARE v_ran      INT64 DEFAULT 0;
  DECLARE v_status   STRING;

  -- 1. Is the data fresh? Every Campus table the nudges read must have synced in the last 6 hours,
  --    the click data must have an event in the last 3 hours, and SIS must have changed in the last 3 days.
  SET v_stale = (
    WITH needed AS (
      SELECT t FROM UNNEST([
        'users','role_assignments','courses','course_enrollments','course_enrollment_cohorts',
        'course_group_memberships','course_modules','course_activity','course_activity_settings',
        'course_quizzes','course_quiz_attempts','assignment_submissions',
        'student_activity_progress','student_media_watch_progress']) AS t
    ),
    problems AS (
      SELECT FORMAT('Campus table %s last synced %s', n.t,
                    IFNULL(FORMAT_TIMESTAMP('%F %H:%M UTC', s.last_success_at), 'never')) AS p
      FROM needed AS n
      LEFT JOIN `miva-production.miva_campus_public._campus_sync_state` AS s ON s.table_name = n.t
      WHERE s.last_success_at IS NULL
         OR s.last_success_at < TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 6 HOUR)
      UNION ALL
      SELECT 'Campus click data (lms_events_native) has no events in the last 3 hours'
      FROM (SELECT MAX(occurred_at) AS latest
            FROM `miva-production.miva_campus_public.lms_events_native`
            WHERE occurred_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY))
      WHERE latest IS NULL OR latest < TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 3 HOUR)
      UNION ALL
      SELECT FORMAT('SIS student list last changed %t', MAX(updated_at))
      FROM `miva-production.tables.st_sis_enrolled_students`
      HAVING MAX(updated_at) IS NULL OR MAX(updated_at) < DATE_SUB(v_run_date, INTERVAL 3 DAY)
    )
    SELECT STRING_AGG(p, '; ') FROM problems
  );

  IF v_stale IS NOT NULL THEN
    -- Stop here. The app keeps showing the last good run.
    INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
      (run_id, nudge_id, run_date, status, rows_written, message, started_at, finished_at)
    SELECT v_run_id, x, v_run_date, 'skipped_stale', 0, v_stale, v_started, CURRENT_TIMESTAMP()
    FROM UNNEST(ARRAY_CONCAT(['ORCHESTRATOR', 'STUDENT_STATE'], ARRAY(
      SELECT nudge_id FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`
      WHERE is_active ORDER BY nudge_id))) AS x;
    RAISE USING MESSAGE = FORMAT('Skipped: data not fresh. %s', v_stale);
  END IF;

  -- 2. Update the student list. If this fails, stop: the nudges would use yesterday's list.
  BEGIN
    CALL `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_refresh_student_state`(v_run_date);
  EXCEPTION WHEN ERROR THEN
    INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
      (run_id, nudge_id, run_date, status, rows_written, message, started_at, finished_at)
    VALUES (v_run_id, 'ORCHESTRATOR', v_run_date, 'failed', 0,
            CONCAT('Student list update failed, nudges not run: ', @@error.message), v_started, CURRENT_TIMESTAMP());
    RAISE USING MESSAGE = CONCAT('Student list update failed: ', @@error.message);
  END;

  -- 3. Run every switched-on nudge. One nudge failing doesn't stop the others.
  FOR n IN (SELECT nudge_id FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`
            WHERE is_active ORDER BY sort_order, nudge_id) DO
    BEGIN
      EXECUTE IMMEDIATE FORMAT('CALL `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_%s`(@d)',
                               LOWER(REPLACE(n.nudge_id, '-', '_'))) USING v_run_date AS d;
      SET v_ran = v_ran + 1;
    EXCEPTION WHEN ERROR THEN
      -- Reached only if the nudge has no procedure (each nudge procedure logs its own failures).
      INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
        (run_id, nudge_id, run_date, status, rows_written, message, started_at, finished_at)
      VALUES (v_run_id, n.nudge_id, v_run_date, 'failed', 0, @@error.message, v_started, CURRENT_TIMESTAMP());
    END;
  END FOR;

  -- 4. Which nudges failed today (from their own log rows written during this run)?
  SET v_failed = ARRAY(
    SELECT DISTINCT nudge_id FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
    WHERE run_date = v_run_date AND started_at >= v_started AND status = 'failed'
      AND nudge_id NOT IN ('ORCHESTRATOR', 'STUDENT_STATE')
    ORDER BY nudge_id);
  SET v_status = IF(ARRAY_LENGTH(v_failed) = 0, 'success', 'failed');

  INSERT INTO `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
    (run_id, nudge_id, run_date, status, rows_written, message, started_at, finished_at)
  VALUES (v_run_id, 'ORCHESTRATOR', v_run_date, v_status, v_ran,
          IF(v_status = 'success', FORMAT('%d nudges ran', v_ran),
             FORMAT('%d nudges ran; failed: %s', v_ran, ARRAY_TO_STRING(v_failed, ', '))),
          v_started, CURRENT_TIMESTAMP());

  -- Make the scheduled run show as failed, so a failure is noticed.
  IF v_status = 'failed' THEN
    RAISE USING MESSAGE = FORMAT('Nudges failed: %s', ARRAY_TO_STRING(v_failed, ', '));
  END IF;
END;
