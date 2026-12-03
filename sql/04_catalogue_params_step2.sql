-- Record the step 2 decisions (3 Dec 2026) in the catalogue, so the thresholds live in params.
-- The procedures default to the same values, so behaviour is identical before and after this runs.
UPDATE `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`
SET params = JSON_SET(params, '$.start_at_term_start', TRUE),
    notes = CONCAT(IFNULL(CONCAT(notes, ' '), ''), 'Campus pilot: the grace period runs from the later of enrolment start and the SIS semester start (params.start_at_term_start). Decision by Jafar, 3 Dec 2026.'),
    updated_at = CURRENT_TIMESTAMP()
WHERE nudge_id = 'H24-02' AND JSON_TYPE(params.start_at_term_start) IS NULL;

UPDATE `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`
SET params = JSON_SET(JSON_SET(params, '$.require_due_date', TRUE), '$.include_past_due', TRUE),
    notes = CONCAT(IFNULL(CONCAT(notes, ' '), ''), 'Campus pilot: only assignments with a due date are nudged (params.require_due_date); past-due ones count while still open (params.include_past_due). Decision by Jafar, 3 Dec 2026.'),
    updated_at = CURRENT_TIMESTAMP()
WHERE nudge_id = 'PR-06' AND JSON_TYPE(params.require_due_date) IS NULL;
