# MIND student nudges: the data side

This repo builds the data behind the **MIND nudges** on Campus. These are the small reminders a student sees in the MIND widget, like *"Hi Ada, you haven't submitted Assignment 2 yet"*.

Everything runs in **BigQuery**, once a day. The app doesn't work anything out itself. It reads a finished list of who should see which nudge today.

If you only read one section, read [The picture](#the-picture) and [Common jobs](#common-jobs).

---

## Contents

1. [The picture](#the-picture)
2. [What happens every morning](#what-happens-every-morning)
3. [Where things live](#where-things-live)
4. [The tables](#the-tables)
5. [The nudges](#the-nudges)
6. [Getting set up](#getting-set-up)
7. [Common jobs](#common-jobs)
8. [Checking that things worked](#checking-that-things-worked)
9. [When something goes wrong](#when-something-goes-wrong)
10. [Rules you must follow](#rules-you-must-follow)
11. [Known gaps and open decisions](#known-gaps-and-open-decisions)
12. [Words used in this project](#words-used-in-this-project)

---

## The picture

```mermaid
flowchart LR
  subgraph SRC["Where the data comes from (read only)"]
    U["Campus tables<br/>students, courses, activities"]
    E["Campus click data<br/>lms_events_native"]
    S["SIS<br/>names, programme, advisor"]
  end

  CAT[("nudge_catalogue<br/>the list of nudges<br/>and their settings")]
  RD["sp_nudge_run_daily<br/>the daily run"]
  ST["sp_nudge_refresh_student_state<br/>update the student list"]
  SS[("nudge_student_state<br/>one row per student")]
  N["sp_nudge_&lt;id&gt;<br/>one per nudge"]
  Q[("nudge_queue<br/>every nudge, every day")]
  L[("nudge_run_log<br/>what ran, and how it went")]
  V{{"mart_nudges_active<br/>what the app reads"}}
  APP["MIND widget"]

  SCHED(["Schedule: 07:00 Lagos"]) --> RD
  RD --> ST --> SS
  RD --> N
  U --> ST
  S --> ST
  E --> ST
  SS --> N
  U --> N
  E --> N
  CAT --> N
  N --> Q
  N --> L
  Q --> V
  L --> V
  CAT --> V
  V --> APP
```

In plain words:

- **The schedule** starts the **daily run** at 07:00 Lagos time.
- The daily run **updates the student list**, then runs **one procedure per nudge**.
- Each nudge procedure asks one question, such as "who hasn't opened their course?". It saves each match as a row in `nudge_queue`, and notes in `nudge_run_log` that it ran.
- **`mart_nudges_active`** is a view. It shows only the nudges that should be on screen right now. This is the only thing the app reads.

All our objects live in **`gen-lang-client-0625543859.unified_schema_prod`** (region `europe-west1`).

---

## What happens every morning

| Time (Lagos) | What |
| --- | --- |
| Many times a day | Campus data is copied into BigQuery by a sync job (not ours). |
| 06:00 | The MIND engines run (not ours; DBA students only). |
| **07:00** | **Our daily run** (`sp_nudge_run_daily`), started by the scheduled query `mind_nudges_daily`. |

The daily run does four steps, in order:

```mermaid
flowchart TD
  A["1. Is the data fresh?"] -->|no| X["Stop. Log 'skipped_stale'.<br/>The app keeps showing yesterday's nudges."]
  A -->|yes| B["2. Update the student list"]
  B -->|fails| Y["Stop. Log 'failed'."]
  B -->|ok| C["3. Run each nudge that is switched on<br/>(one failing doesn't stop the others)"]
  C --> D["4. Log the overall result.<br/>If anything failed, the run ends red."]
```

**"Fresh"** means all three of these are true:

- every Campus table we use synced in the last 6 hours;
- there's at least one click event from the last 3 hours;
- SIS changed in the last 3 days.

The run takes 2 to 3 minutes and bills about 1.2 GB a day.

It's **not real time**. If a student submits an assignment at 10:00, the "not submitted" nudge stays up until the next morning's run.

---

## Where things live

```
README.md                      ← you are here
docs/
  MIND_nudges_build_brief.md   the original brief (don't edit)
  phase0_findings.md           what we learned about the data before building
  step2_pilot_nudges.md        how each nudge works, in plain words
  step3_results.md             first run, test results, changes since
  daily_run.md                 the daily run and the schedule
seed/
  nudge_catalogue_seed.csv     the original list of 36 nudges
sql/
  01_tables.sql                creates the 4 tables
  02_seed_catalogue.sql        loads the 36 nudges into the catalogue
  03_view.sql                  the app's view           ← GENERATED
  04_catalogue_params_step2.sql  setting changes made on 3 Dec
  10_sp_nudge_refresh_student_state.sql                 ← GENERATED
  20_sp_nudge_<id>.sql         one per nudge            ← GENERATED
  30_checks.sql                health checks (read only)
  40_sp_nudge_run_daily.sql    the daily run            ← GENERATED
  50_schedule_mind_nudges_daily.json   the schedule's settings
  triggers/                    ★ each nudge's rule: EDIT THESE
    _student_source.sql        who counts as a student
    on_01.sql, h24_02.sql, ...
  templates/                   ★ steps every procedure shares: EDIT THESE
  preview/                     read-only test queries   ← GENERATED
tools/
  build_procedures.py          turns triggers/ + templates/ into the procedures
  build_view.py                turns templates/view.sql.tmpl into the view
```

**The golden rule:** files marked GENERATED are written by the scripts in `tools/`. Never edit them by hand, because your change will be overwritten. Edit the file in `triggers/` or `templates/`, then run the script.

---

## The tables

### `nudge_catalogue`: the list of nudges

One row per nudge, with 36 nudges in all. This is where you **switch nudges on and off and change their numbers**, with no code change.

| Column | What it's for |
| --- | --- |
| `nudge_id` | e.g. `PR-06` |
| `is_active` | `TRUE` means it runs every day and shows in the app |
| `params` | the numbers the rule uses, e.g. `{"quiet_days": 21}` |
| `message_template` | the sentence with gaps, e.g. `Hi {first_name}, ...` |
| `scope` | what the nudge is about: `student`, `course`, or `item` (one activity) |
| `lifecycle` | `condition` (stays while true) or `event` (fires once) |
| `display_days` | events only: how many days it stays visible |
| `hidden_by` | other nudges that hide this one when both apply |
| `kind`, `sort_order`, `category` | for the app's display |

### `nudge_student_state`: the student list

One row per student, updated in place each morning. Students who leave are kept but marked `is_active = FALSE`. Some values are recorded once and never changed: the date the student was first seen, and their first login.

### `nudge_queue`: every nudge, every day

One row per nudge, per student, per day it applies. The history is kept and never edited. Partitioned by `run_date`.

The two IDs:

- **`nudge_instance_id`** stays the same for as long as the problem lasts. If a student hasn't submitted an assignment for 5 days, that's 5 rows with the same instance ID. **The app uses this ID to remember that a student read or dismissed a nudge.** If the problem goes away and comes back later, it gets a new ID.
- **`evaluation_id`** is the instance ID plus the date. It identifies one row.

### `nudge_run_log`: what ran

Each run of each nudge adds one row: `success`, `failed` or `skipped_stale`, with a message. The student list update is logged as `STUDENT_STATE`, and the daily run as a whole as `ORCHESTRATOR`.

### `mart_nudges_active`: what the app reads

A view, so it holds no data of its own. It shows:

- **ongoing nudges** from each nudge's latest successful run;
- **one-off nudges** for their `display_days`;
- only nudges switched on in the catalogue;
- nothing hidden by another nudge (`hidden_by`).

Useful columns for the app:

- `nudge_instance_id`: the ID to remember read or dismissed state.
- `message`: the finished sentence. Only link gaps like `{course_links}` are left, for the app to turn into real links.
- `payload`: the values behind the message, plus course and activity IDs for building links.

---

## The nudges

Six are switched on (the pilot). One more is built but switched off. The other 29 are in the catalogue but have no procedure yet.

| ID | Name | Shows when… | Type |
| --- | --- | --- | --- |
| ON-01 | Meet MIND | a student joins Campus after go-live (3 Dec 2026) | one-off, 7 days |
| H24-02 | Course not opened | 24 hours after term start (or enrolment, if later), a course still hasn't been opened | ongoing |
| H24-05 | No first activity | 24 hours after first login, the student hasn't done anything in any course | ongoing |
| PR-02 | Behind on quizzes | in a class of 10+, the student tried fewer than half the quizzes most of the class has done | ongoing |
| PR-06 | Assignment not submitted | an assignment with a due date is open and not submitted | ongoing |
| PR-08 | Course gone quiet | nothing done in one course for 21 days, but active in another | ongoing |
| ON-06 | Welcome back | first day of a new term, for returning students. **Switched off.** | one-off |

The full reasoning behind each rule is in [`docs/step2_pilot_nudges.md`](docs/step2_pilot_nudges.md).

**Who counts as a student:** someone with an active enrolment in a published course, the Student role on that course, no staff role, and a matching SIS record. That's about 2,150 people today. The rule lives in `sql/triggers/_student_source.sql`.

---

## Getting set up

You need:

- **BigQuery access** to read `miva-production` and to write to `gen-lang-client-0625543859.unified_schema_prod`. The project uses the service account `miva-mind2-0-runner@gen-lang-client-0625543859.iam.gserviceaccount.com`. Ask Jafar for access. **Never commit a key file.**
- The `bq` and `gcloud` command-line tools, signed in.
- **Python 3**, for the two build scripts. No extra packages are needed.

Always pass `--location=europe-west1` to `bq`.

> Tip: if `bq` says "Invalid Credentials" even though you signed in with the service account, check whether the environment variable `CLOUDSDK_AUTH_ACCESS_TOKEN` is set. It overrides your sign-in. Run `unset CLOUDSDK_AUTH_ACCESS_TOKEN`.

**Before you run anything that writes**, dry-run it first. That checks the SQL and tells you how much it will read:

```bash
bq query --use_legacy_sql=false --location=europe-west1 --dry_run < sql/20_sp_nudge_pr_06.sql
```

---

## Common jobs

### Change a number (e.g. "gone quiet" after 14 days instead of 21)

Change `params` in the catalogue. No code change is needed, and the next run uses it.

```sql
UPDATE `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`
SET params = JSON_SET(params, '$.quiet_days', 14), updated_at = CURRENT_TIMESTAMP()
WHERE nudge_id = 'PR-08';
```

To see which numbers a nudge uses, look at the `-- @param` lines at the top of its file in `sql/triggers/`.

### Switch a nudge on or off

```sql
UPDATE `gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue`
SET is_active = FALSE, updated_at = CURRENT_TIMESTAMP()
WHERE nudge_id = 'PR-02';
```

Switching it off removes it from the app straight away. Switching on only works for nudges that have a procedure (the seven in the table above).

### Change a message's wording

Edit `message_template` in the catalogue. Gaps are written `{like_this}`.

- If you use a gap name **that's already in** `sql/templates/placeholders.txt`, you're done.
- If it's a **new** gap name:
  1. Add it to `placeholders.txt`.
  2. Make sure the nudge's rule puts that value in its `payload`.
  3. Rebuild the view:
     ```bash
     python3 tools/build_view.py sql/templates/placeholders.txt
     ```
  4. Re-create the view from `sql/03_view.sql`.

Gap names ending in `_link` or `_links` are left for the app to fill.

### Change a nudge's rule

1. Edit its file in `sql/triggers/`, e.g. `pr_06.sql`.
2. Rebuild the procedures:
   ```bash
   python3 tools/build_procedures.py --params catalogue_params.json
   ```
   (See below for how to make `catalogue_params.json`.)
3. **Test without writing anything.** Run `sql/preview/pr_06.sql`. It's a plain SELECT that shows who would get the nudge today.
4. Dry-run, then re-create the procedure from `sql/20_sp_nudge_pr_06.sql`.
5. Optional: re-run today with `CALL ...sp_nudge_pr_06(CURRENT_DATE('Africa/Lagos'))`. This is safe, because it replaces today's rows.

**Making `catalogue_params.json`.** It's only used for the previews, so they use real numbers:

```bash
bq query --use_legacy_sql=false --location=europe-west1 --format=json \
  "SELECT nudge_id, TO_JSON_STRING(params) AS p FROM \`gen-lang-client-0625543859.unified_schema_prod.nudge_catalogue\`" \
| python3 -c "import json,sys; print(json.dumps({r['nudge_id']: (json.loads(r['p'] or 'null') or {}) for r in json.load(sys.stdin)}, indent=1))" \
> catalogue_params.json
```

Don't commit it.

### Add a brand-new nudge

The catalogue already has 29 nudges waiting. To build one, for example `PR-03`:

1. **Write the rule** in `sql/triggers/pr_03.sql`. The file name is the nudge ID in lowercase, with `_` instead of `-`. Copy an existing nudge of the same scope as a starting point. The rule is one SELECT that returns exactly these six columns:

   | Column | |
   | --- | --- |
   | `campus_user_id`, `sis_student_id` | who |
   | `course_id` | NULL for student-scope nudges |
   | `item_id` | the activity ID; only for item-scope nudges |
   | `payload` | JSON with every value the message needs (`first_name`, `course_name`, …) |
   | `trigger_snapshot` | JSON with the numbers that made it fire, for checking later |

   What you can use inside a rule:
   - **`roster`**: one row per student per course they're actively enrolled in, with `first_name`, `course_name`, `enrol_start_at`, and so on.
   - **`{{COURSE_TOUCH}}`**: when each student last did something in each course.
   - **`{{NEXT_ACTIVITY}}`**: the next unfinished activity in each course.
   - **`p_run_date`**: the day being run.
   - **Your own numbers:** declare each one with a line like `-- @param quiet_days INT64` at the top, then use it as `v_quiet_days`. The value comes from the catalogue's `params`. Add `default X` to the line if it may be missing.

2. **Put the numbers in the catalogue's `params`**, and check the `message_template`.
3. **Rebuild:** `python3 tools/build_procedures.py --params catalogue_params.json`. This also adds the new nudge to the daily run.
4. **Preview** with `sql/preview/pr_03.sql`. Check the numbers make sense; a nudge that hits more than half of students is usually wrong.
5. **Create** the new procedure from `sql/20_sp_nudge_pr_03.sql`, and **re-create the daily run** from `sql/40_sp_nudge_run_daily.sql`.
6. If the message uses new gap names, update the view (see above).
7. **Switch it on** in the catalogue (`is_active = TRUE`).

Why step 5 re-creates the daily run: BigQuery won't let a procedure call another procedure by a name it works out while running. So the daily run has to list every nudge by name, and the build script writes that list.

### Change who counts as a student

Edit `sql/triggers/_student_source.sql`, rebuild, then re-create `sql/10_sp_nudge_refresh_student_state.sql`. Be careful: this changes every nudge.

### Run everything by hand

```sql
CALL `gen-lang-client-0625543859.unified_schema_prod.sp_nudge_run_daily`();
```

It's safe to repeat on the same day.

### Switch the daily schedule on or off

It's **currently off**. In the BigQuery console, go to **Scheduled queries**, open **mind_nudges_daily**, and click **Enable** or **Disable**. A command-line way is in [`docs/daily_run.md`](docs/daily_run.md).

---

## Checking that things worked

**How did today go?**

```sql
SELECT nudge_id, status, rows_written, message
FROM `gen-lang-client-0625543859.unified_schema_prod.nudge_run_log`
WHERE run_date = CURRENT_DATE('Africa/Lagos')
ORDER BY finished_at;
```

**How many students see each nudge right now?**

```sql
SELECT nudge_id, COUNT(*) AS nudges, COUNT(DISTINCT campus_user_id) AS students
FROM `gen-lang-client-0625543859.unified_schema_prod.mart_nudges_active`
GROUP BY 1 ORDER BY 1;
```

**Fuller health check:** `sql/30_checks.sql` has read-only checks for duplicates, missing values and so on. Replace `@run_date` with the date you're checking.

---

## When something goes wrong

| You see | What it means | What to do |
| --- | --- | --- |
| `skipped_stale` in the run log | The Campus sync or SIS is behind. The message names the table. | Nothing to fix on our side. The app keeps showing the last good nudges. Once the data catches up, run the daily run by hand. |
| One nudge `failed` | That nudge's SQL broke. The others still ran. The app shows that nudge's last good day. | Read the message. Fix the rule in `triggers/`, rebuild, re-create, re-run. |
| `STUDENT_STATE` `failed` | The student list couldn't update, so no nudges ran. | Read the message, fix `_student_source.sql` or the template, re-run. |
| `X is switched on but has no procedure` | A nudge was switched on in the catalogue before it was built. | Switch it off, or build it (see "Add a brand-new nudge"). |
| A message still shows `{something}` | The nudge's payload has no value for that gap. | Add the value to the rule's payload, or change the wording. |

The scheduled query shows red in the BigQuery console whenever the run fails or skips, so you'll notice.

---

## Rules you must follow

1. **`miva-production` is read-only.** Never create, change or delete anything there.
2. **Only write to `gen-lang-client-0625543859.unified_schema_prod`**, and only to this project's objects (`nudge_*`, `mart_nudges_active`, `sp_nudge_*`). Other teams' tables live there too.
3. **Dry-run before you run** anything that writes or reads a lot.
4. **Never print student names, emails or phone numbers** in reports, logs or chat. Use counts and IDs.
5. **Don't edit generated files.** Edit `triggers/` or `templates/` and rebuild.
6. **Don't switch the schedule on, or switch on a new nudge**, without Jafar's OK.
7. **No made-up data.** If a nudge needs data that doesn't exist, say so. Don't invent a stand-in.

---

## Known gaps and open decisions

- **"No first activity" (H24-05)** still says "It takes about {duration}", and Campus has nothing to fill it with. The wording needs changing in the catalogue.
- **"Welcome back" (ON-06)** is switched off. Don't switch it on until the next term's start date is set in SIS. Otherwise every returning student gets it at once.
- **Campus data:** rows deleted outright in Campus don't disappear from BigQuery. Only rows marked deleted do.
- **Click data** is only kept for about 4 months.
- **Due dates:** few quizzes and assignments have them, which limits PR-06 and blocks some future nudges.
- **The MIND engine results** only cover DBA students (125), so the nudges use Campus data for everyone. The engines were used to double-check "course gone quiet", and the numbers matched.

More background is in [`docs/phase0_findings.md`](docs/phase0_findings.md).

---

## Words used in this project

| Word | Meaning |
| --- | --- |
| **Nudge** | One reminder type, e.g. PR-06 "Assignment not submitted". |
| **Instance** | One continuous occurrence of a nudge for one student (and course or activity). Keeps its ID while it lasts. |
| **Ongoing (condition)** | Shows every day while the situation is true, and disappears by itself when it isn't. |
| **One-off (event)** | Fires once, shows for a few days. |
| **Scope** | What a nudge is about: the student, one course, or one activity (item). |
| **Payload** | The values that fill a message's gaps, plus IDs for links. |
| **Catalogue** | `nudge_catalogue`, the master list of nudges and their settings. |
| **Roster** | Students × the courses they're actively enrolled in. Every nudge starts from it. |
| **Daily run / orchestrator** | `sp_nudge_run_daily`, which runs everything in order. |
| **Stale** | The source data hasn't updated recently enough to trust. |
| **Lagos time** | All dates are Africa/Lagos dates (UTC+1). |
