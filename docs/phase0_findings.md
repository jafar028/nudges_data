# What we found before building (Phase 0)

Checked on 2 December 2026. Nothing was changed during this check. We only looked.

## The short version

- Everything we need can be read, and everything lives in the same region (Europe), so one daily job can use it all.
- Campus has about **2,100 students**. Only **125 are DBA students**, and the MIND engines only cover those 125.
- The other **2,000 or so are new students** (undergraduate, MBA and others). Their term starts on **1 January 2027**, but they are already logging in.
- Some data the brief hoped to use doesn't exist, or isn't reliable. Details below.

## Can we reach the data?

Yes. The service account `miva-mind2-0-runner` can read:

- Campus data (`miva-production.miva_campus_public`)
- Student records from SIS (`miva-production.tables.st_sis_enrolled_students`)
- The MIND engine results (`mind_live_dba`)

It owns the dataset we write to (`unified_schema_prod`). All of these are in Europe (europe-west1). None of our new table names were already taken.

## How fresh is the Campus data?

- Campus data is copied into BigQuery many times a day by a custom sync job, not by Datastream as the brief assumed. The sync keeps a log of when each table last updated (`_campus_sync_state`).
- When something is deleted in Campus, we only see it if it was marked as deleted (`deleted_at`) or its status changed. Rows removed outright don't disappear from our copy.
- Login and click data (`lms_events_native`) is only kept for about **4 months**. Every query on it has to say which dates it wants.

## Who counts as a student?

There's no single "student" flag. A student is someone who:

- has an active enrolment in a live (published) course,
- has the Student role on that course,
- isn't staff or an admin,
- and can be matched to a SIS record.

That gives **2,125 students** today.

## When was each student added?

- DBA students were mostly added in August and September 2026.
- Non-DBA students are being added **right now, 50 to 100 a day**. Most log in within a few hours of being added.
- This matters for "Meet MIND" (ON-01). Anyone already on Campus at go-live counts as an existing student and won't get it.

## Student details from SIS

SIS has one row per student, with their programme, cohort, semester and success advisor. Almost everyone has an advisor (all but 4). SIS has no term calendar, but each student has a "current semester start date". For DBA students that's 1 September 2026; for most others it's 1 January 2027.

## MIND engine results

- They cover **DBA students only**.
- They run every day at **06:00 Lagos time** and finish in about two minutes.
- They include engagement, quiz scores, drop-off risk and the advisor intervention list.

## Things the brief asked us to check

| Question | Answer |
| --- | --- |
| Does Campus record when a student last opened a course? | Sometimes. It's there for 93% of DBA enrolments but only 19% of others, and it's often missing even when the student clearly did open the course. We can't rely on it alone. |
| Do quizzes and assignments have due dates? | Rarely. All 5 DBA assignments do, but almost nothing else does. |
| Are assignments ever given to only some students? | Only one: a DBA assignment for one cohort. Everything else goes to the whole class. |
| Can we see quizzes a student started but didn't finish? | Yes, 86 of them. |
| Is there an existing "behind on quizzes" flag? | No. The closest is "low quiz coverage", which counts every quiz, including ungraded ones and ones not yet due. |
| Are DBA quizzes graded? | No. All 24 DBA quizzes are marked as ungraded. |
| Where does "course gone quiet" come from? | From the advisor list: days since the student last did anything in a course. |

## Decisions made after this check

- **Who gets nudges:** every Campus student, not just DBA. All students go through the same rules.
- **Meet MIND (ON-01):** keep the rule as written. Only students added after go-live get it.
- **Behind on quizzes (PR-02):** count all quizzes, graded or not.
- **Old nudge rows:** keep them all during the pilot. Nothing is deleted automatically.
- **Who runs the daily job:** the `miva-mind2-0-runner` service account.
- **Names:** the table the app reads is `mart_nudges_active`. Our own tables start with `nudge_`.
- **Course not opened (H24-02, 3 Dec):** start the 24-hour countdown at the student's term start, so students whose term hasn't begun aren't nudged.
- **Assignment not submitted (PR-06, 3 Dec):** only nudge for assignments that have a due date.
