# How the nudges work

## The big picture

Every morning, the job does three things:

1. **Update the student list.** Who is a student today, their name, programme, advisor and first login.
2. **Check each nudge's rule.** For every student, does "you haven't opened this course" (or any other rule) apply today?
3. **Save the answers.** Each match is saved as one row. The app reads the matches that are current.

A student sees every nudge that applies to them. There's no ranking and no limit.

## The two kinds of nudge

- **Ongoing nudges** (most of them) stay up for as long as the situation lasts. "You haven't submitted this assignment" shows every day until the student submits, then it disappears by itself.
- **One-off nudges** fire once and stay visible for 7 days. "Welcome to MIND" is one.

An ongoing nudge keeps the same ID while it lasts, so the app shows one item that updates rather than a new item every day. If the situation ends and later comes back, that counts as a new nudge with a new ID.

## The nudges in the pilot

| Nudge | When it shows | Today |
| --- | --- | --- |
| **ON-01 Meet MIND** | A student added to Campus after go-live (3 Dec 2026). Fires once. | 0 students. Nobody is new yet. |
| **H24-02 Course not opened** | 24 hours after the student's term starts (or after they enrol, if that's later), and they still haven't opened a course. | 8 students |
| **H24-05 No first activity** | 24 hours after the student first logged in, and they haven't done anything in any course yet: no page, video, quiz or assignment. The nudge suggests a first step. | 406 students |
| **PR-02 Behind on quizzes** | In a class of 10 or more, the student has tried fewer than half of the quizzes most of the class has already done. Counts graded and ungraded quizzes. | 35 students |
| **PR-06 Assignment not submitted** | An assignment with a due date is open to the student and they haven't submitted it. | 464 students |
| **PR-08 Course gone quiet** | The student hasn't done anything in one course for 21 days, but is still active in another course. | 176 students |
| **ON-06 Welcome back** | Built but switched off. Fires once for returning students on the first day of a new term. | – |

The numbers (24 hours, 21 days, half the class and so on) are kept in the catalogue table (`nudge_catalogue`, in the `params` column), so they can be changed without touching any code.

## Where the information comes from

All nudges use the Campus data directly, for every student. The MIND engine results (DBA only) were used to double-check: for "course gone quiet", our numbers matched the engine's exactly.

## Choices worth knowing about

- **"Opened a course"** counts any sign at all that the student was in the course: a page view, a video, a quiz, an assignment, or Campus's own "last opened" date. Campus's "last opened" date on its own often misses visits.
- **"Done something"** (H24-05) also counts watching a video or opening an activity. Otherwise a student who had been watching lectures would still be nudged.
- **"Gone quiet"** only applies to courses where the student has done something before. A course they never touched comes under "course not opened" instead.
- **"Next activity"** is the first thing in the course the student hasn't finished, in course order. Pages called "Announcement" or "Announcements" are skipped, because they aren't a useful next step.
- **Exams set up as assignments** are nudged by "Assignment not submitted", like any other assignment.
- **ON-06 warning:** don't switch it on until the next term's start date is set. If the date is in the past, every returning student gets "Welcome back" straight away.

## Known gaps

- **H24-05 message:** it says "it takes about {duration}", but Campus doesn't record how long activities take. The message needs rewording.

## What the app reads

The app reads `mart_nudges_active`. Each row is one nudge a student should see right now. The columns that matter most:

- `nudge_instance_id`: the ID to use when remembering that a student has read or dismissed a nudge. It stays the same for as long as the nudge lasts.
- `message`: the finished sentence, e.g. *"Hi Ada, you haven't opened Operations Management yet. Here's a direct link: {course_links}."* The student's details are already filled in. Only link gaps (`{..._link}`, `{..._links}`) are left, for the app to swap in a real link using the IDs in `payload`.
- `message_template`: the same sentence with every gap still empty, in case the app wants to fill it itself.
- `payload`: the values behind the message, plus IDs (course, activity) for building links.

If a new nudge message uses a gap name that hasn't been used before, rebuild the view so it knows how to fill it: add the name to `sql/templates/placeholders.txt`, run `tools/build_view.py`, then re-create the view from `sql/03_view.sql`.

## Where things live

| What | Where |
| --- | --- |
| Each nudge's rule | `sql/triggers/<nudge>.sql` |
| The steps every nudge shares | `sql/templates/` |
| The script that builds the final procedures from the two above | `tools/build_procedures.py` |
| The built procedures (don't edit by hand) | `sql/10_*.sql`, `sql/20_*.sql` |

To change a rule, edit its file in `sql/triggers`, run the script, and re-create the procedure. To change a number, edit the catalogue.
