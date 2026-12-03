# First run and test results (3 December 2026)

## What's now set up

- All 8 procedures exist in `unified_schema_prod`: the student-list update, plus one for each nudge.
- The student list has been loaded for the first time: **2,125 students**.
- "Meet MIND" counts **3 December 2026** as go-live. Only students added after today will get it.
- Today's nudges are saved: **2,194 nudges for 922 students**. All of them show in `mart_nudges_active`.
- The daily schedule isn't set up yet. That's the next step.

## Today's numbers

| Nudge | Students | Share of all students |
| --- | --- | --- |
| Meet MIND | 0 | 0% (correct: go-live is today) |
| Course not opened | 8 | 0.4% |
| No first activity | 406 | 19% |
| Behind on quizzes | 35 | 1.6% |
| Assignment not submitted | 464 | 22% |
| Course gone quiet | 176 | 8% |

A full run takes about two minutes and costs about 1.2 GB of BigQuery billing a day. Most of that is BigQuery's minimum charge per step, not data actually read.

## What we tested, and what happened

| Test | Result |
| --- | --- |
| The catalogue has 36 nudges, 6 switched on, no duplicates | ✅ |
| Every student appears once, each with a SIS ID | ✅ |
| Every nudge ran successfully today | ✅ |
| No duplicate nudges, and every nudge belongs to a known student | ✅ |
| Running the same day twice gives exactly the same result | ✅ |
| Each nudge carries every value its message needs | ✅ except "No first activity", whose `{duration}` has no data |
| No nudge hits more than half of students | ✅ |
| Every one of the 2,194 nudges was re-checked against the raw data | ✅ 0 mistakes |
| On a pretend second day, ongoing nudges kept the same ID, and ones that no longer applied disappeared | ✅ |
| The "hide this nudge when that one shows" rule works | ✅ |
| "Meet MIND" fires once for new students, and never for existing ones | ✅ (tested with a pretend go-live date) |
| "Welcome back" fires once on the first day of a term, and not again | ✅ (tested with a pretend term date) |

All test data was deleted afterwards, and every setting changed for a test was put back.

## Things to decide

1. **"No first activity" message:** reword it to drop "it takes about {duration}".
2. **Better suggestions:** skip "Announcements" items when suggesting what to do next.
3. **Exams:** should "Assignment not submitted" also nudge about exams set up as assignments?
