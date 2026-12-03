# The daily run

## What runs, and when

One scheduled query, **`mind_nudges_daily`**, calls the daily run procedure `sp_nudge_run_daily` every day at **07:00 Lagos time** (06:00 UTC). That's an hour after the MIND engines start. It runs as the `miva-mind2-0-runner` service account.

**It is switched off (paused) until Jafar says to switch it on.** It was created on 3 December 2026.

## What the daily run does

1. **Checks the data is fresh.** If any of these fails, it stops and the app keeps showing the last good nudges:
   - every Campus table the nudges read has synced in the last 6 hours,
   - the click data (`lms_events_native`) has an event from the last 3 hours,
   - the SIS student list has changed in the last 3 days.
2. **Updates the student list.** If this fails, it stops.
3. **Runs every nudge that's switched on** in `nudge_catalogue` (`is_active = TRUE`). If one fails, the others still run.
4. **Notes the result** in `nudge_run_log` (as `ORCHESTRATOR`). If anything failed or the data was stale, the run ends as failed, so it shows red in BigQuery's list of scheduled queries.

It's safe to run again by hand on the same day:

```sql
CALL `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_run_daily`();
```

A full run takes about 2 to 3 minutes and bills about 1.2 GB.

## Checking how a day went

```sql
SELECT nudge_id, status, rows_written, message
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
WHERE run_date = CURRENT_DATE('Africa/Lagos')
ORDER BY finished_at;
```

- `success`: done.
- `skipped_stale`: the data wasn't fresh. The message says which table.
- `failed`: the message says why.

## Switching the schedule on or off

In the BigQuery console: **Scheduled queries → mind_nudges_daily → Enable** (or **Disable**).

Or from the command line, signed in as the service account:

```bash
TOKEN=$(gcloud auth print-access-token)
curl -X PATCH -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  "https://bigquerydatatransfer.googleapis.com/v1/projects/687774565901/locations/europe-west1/transferConfigs/6b3d7620-0000-271c-9978-582429bff810?updateMask=disabled" \
  --data '{"disabled": false}'
```

Use `"disabled": true` to switch it off again.

## Adding or removing a nudge

- **Switching an existing nudge on or off:** set `is_active` in `nudge_catalogue`. The next run picks it up, with no code change.
- **A brand-new nudge:** add its rule file to `sql/triggers`, then run `tools/build_procedures.py`. Create the new nudge's procedure, then re-create the daily run from `sql/40_sp_nudge_run_daily.sql`. The daily run has to list every nudge by name, because BigQuery won't let it call a procedure by a name it works out while running. If a nudge is switched on but has no procedure, the run logs it as failed and carries on with the rest.

## Notes from setting it up

- BigQuery's `bq mk` can't create a schedule with a daily time *and* switched off: it treats the two as conflicting. The schedule was created through BigQuery's API instead, with the time saved and the schedule paused. Its settings are in `sql/50_schedule_mind_nudges_daily.json`.
- The service account isn't allowed to name itself as the runner. Because it created the schedule itself, the schedule runs as that same account anyway (its owner is `miva-mind2-0-runner`).
- The MIND engine results aren't part of the freshness check, because none of the six nudges reads them.
