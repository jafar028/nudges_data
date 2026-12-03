#!/usr/bin/env python3
"""Generate the MIND nudge procedures and read-only preview queries.

Inputs (all in sql/):
  templates/nudge_procedure.sql.tmpl          shared steps for every sp_nudge_<id>
  templates/student_state_procedure.sql.tmpl  sp_nudge_refresh_student_state
  templates/_roster.sql, _course_touch.sql, _next_activity.sql   shared fragments
  triggers/<id>.sql                           one SELECT per nudge; '-- @param name TYPE [default X]' header lines
  triggers/_student_source.sql                student filter + attributes

Outputs:
  sql/10_sp_nudge_refresh_student_state.sql
  sql/20_sp_nudge_<id>.sql                    CREATE OR REPLACE PROCEDURE, one per trigger
  sql/40_sp_nudge_run_daily.sql               the daily run, from templates/run_daily.sql.tmpl
  sql/preview/<id>.sql                        the trigger as one standalone SELECT, for dry-runs and
                                              read-only previews before anything is created. It reads the
                                              student filter directly instead of nudge_student_state.

Usage: python3 tools/build_procedures.py [--params catalogue_params.json]
  The params file maps nudge_id -> params object; it supplies literal thresholds to the previews.
"""
import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQL = ROOT / "sql"
DS = "gen-lang-client-0625543859.unified_schema_prod"
TYPES = {"INT64", "FLOAT64", "BOOL", "DATE", "STRING"}


def read(p):
    return (SQL / p).read_text()


def indent(text, n):
    pad = " " * n
    return "\n".join(pad + line if line.strip() else line for line in text.rstrip("\n").split("\n"))


def parse_params(trigger_text):
    params = []
    for m in re.finditer(r"^--\s*@param\s+(\w+)\s+(\w+)(?:\s+default\s+(.+?))?\s*$", trigger_text, re.M):
        name, typ, default = m.group(1), m.group(2).upper(), m.group(3)
        assert typ in TYPES, f"unknown type {typ} for {name}"
        params.append((name, typ, default))
    return params


def fill_fragments(text, state_table):
    return (text.replace("{{COURSE_TOUCH}}", read("templates/_course_touch.sql").rstrip("\n"))
                .replace("{{NEXT_ACTIVITY}}", read("templates/_next_activity.sql").rstrip("\n"))
                .replace("{{STATE_TABLE}}", state_table)
                .replace("{{DS}}", DS))


def sql_literal(value, typ):
    if value is None:
        return f"CAST(NULL AS {typ})"
    if typ == "BOOL":
        return "TRUE" if value is True or str(value).lower() == "true" else "FALSE"
    if typ in ("INT64", "FLOAT64"):
        return f"CAST({value} AS {typ})"
    if typ == "DATE":
        return f"DATE '{value}'"
    return json.dumps(str(value))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--params", help="JSON file: {nudge_id: params} from nudge_catalogue, for previews")
    args = ap.parse_args()
    cat_params = json.loads(Path(args.params).read_text()) if args.params else {}

    state_table = f"`{DS}.nudge_student_state`"
    roster_proc = fill_fragments(read("templates/_roster.sql"), state_table)
    student_src = read("triggers/_student_source.sql")

    # student state procedure
    sp_state = (read("templates/student_state_procedure.sql.tmpl")
                .replace("{{STUDENT_SOURCE}}", indent(student_src.replace("{{AS_OF}}", "v_as_of"), 4))
                .replace("{{DS}}", DS))
    (SQL / "10_sp_nudge_refresh_student_state.sql").write_text(sp_state)
    written = ["10_sp_nudge_refresh_student_state.sql"]

    # previews read the student filter directly (nudge_student_state is empty until step 3 runs)
    preview_state = ("(SELECT *, TRUE AS is_active FROM (\n"
                     + indent(student_src.replace("{{AS_OF}}", "CURRENT_TIMESTAMP()"), 2) + "\n))")
    roster_preview = fill_fragments(read("templates/_roster.sql"), "state_preview")

    tmpl = read("templates/nudge_procedure.sql.tmpl")
    for trig in sorted((SQL / "triggers").glob("[!_]*.sql")):
        slug = trig.stem                                  # e.g. pr_06
        nudge_id = slug.upper().replace("_", "-")         # e.g. PR-06
        text = trig.read_text()
        params = parse_params(text)

        declares = "\n".join(f"  DECLARE v_{n} {t};" for n, t, _ in params)
        sets = []
        for n, t, default in params:
            expr = f"SAFE_CAST(JSON_VALUE(v_params, '$.{n}') AS {t})"
            if default is not None:
                sets.append(f"    SET v_{n} = COALESCE({expr}, {default});")
            else:
                sets.append(f"    SET v_{n} = {expr};")
                sets.append(f"    IF v_{n} IS NULL THEN\n"
                            f"      RAISE USING MESSAGE = FORMAT('%s: params.{n} is missing or not a valid {t}', v_nudge_id);\n"
                            f"    END IF;")
        proc = (tmpl.replace("{{TRIGGER}}", indent(fill_fragments(text, state_table), 6))
                    .replace("{{ROSTER}}", roster_proc.rstrip("\n"))
                    .replace("{{DECLARES}}", declares)
                    .replace("{{PARAM_SETS}}", "\n".join(sets))
                    .replace("{{TRIGGER_FILE}}", trig.name)
                    .replace("{{SLUG}}", slug)
                    .replace("{{NUDGE_ID}}", nudge_id)
                    .replace("{{DS}}", DS))
        assert "{{" not in proc, f"unfilled placeholder in {slug}"
        out = SQL / f"20_sp_nudge_{slug}.sql"
        out.write_text(proc)
        written.append(out.name)

        # standalone preview: variables become literals
        body = fill_fragments(text, "state_preview")
        p = cat_params.get(nudge_id, {})
        subs = {"p_run_date": "CURRENT_DATE('Africa/Lagos')", "v_as_of": "CURRENT_TIMESTAMP()",
                "v_nudge_id": json.dumps(nudge_id), "v_prev_run": "CAST(NULL AS DATE)"}
        for n, t, default in params:
            val = p.get(n)
            if val is None and n == "go_live_date":
                val = "PREVIEW_TODAY"
            subs[f"v_{n}"] = ("CURRENT_DATE('Africa/Lagos')" if val == "PREVIEW_TODAY"
                              else sql_literal(val, t) if val is not None else (default or f"CAST(NULL AS {t})"))
        for var, lit in subs.items():
            body = re.sub(rf"\b{var}\b", lit, body)
        roster_lit = re.sub(r"\bv_as_of\b", "CURRENT_TIMESTAMP()", roster_preview)
        preview = (f"-- GENERATED preview of {nudge_id}: read-only, writes nothing.\n"
                   f"WITH state_preview AS {preview_state},\n"
                   f"roster AS (\n{roster_lit.rstrip()}\n)\n"
                   f"SELECT * FROM (\n{indent(body, 2)}\n)\n")
        (SQL / "preview" / f"{slug}.sql").write_text(preview)

    # daily run: one CALL per nudge procedure (BigQuery can't CALL a name built at run time)
    slugs = [t.stem for t in sorted((SQL / "triggers").glob("[!_]*.sql"))]
    lines = []
    for i, slug in enumerate(slugs):
        nid = slug.upper().replace("_", "-")
        lines.append(f"      {'IF' if i == 0 else 'ELSEIF'} n.nudge_id = '{nid}' THEN\n"
                     f"        CALL `{DS}.sp_nudge_{slug}`(v_run_date);")
    lines.append("      ELSE\n        RAISE USING MESSAGE = FORMAT('%s is switched on but has no procedure', n.nudge_id);\n"
                 "      END IF;\n      SET v_ran = v_ran + 1;")
    daily = read("templates/run_daily.sql.tmpl").replace("{{DISPATCH}}", "\n".join(lines))
    assert "{{" not in daily
    (SQL / "40_sp_nudge_run_daily.sql").write_text(daily)
    written.append("40_sp_nudge_run_daily.sql")

    print("\n".join(written))


if __name__ == "__main__":
    main()
