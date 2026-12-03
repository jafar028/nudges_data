#!/usr/bin/env python3
"""Build sql/03_view.sql (mart_nudges_active) from sql/templates/view.sql.tmpl.

The `message` column fills every {gap} in message_template from the payload. BigQuery can't look up a
JSON key named at run time, so the view lists every gap name used in the catalogue's templates.
Re-run this script (and re-create the view) whenever a template gets a new gap name.

Usage: python3 tools/build_view.py placeholders.txt   (one gap name per line, from the catalogue)
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
names = sorted({n.strip() for n in Path(sys.argv[1]).read_text().split() if n.strip()})
names = [n for n in names if re.fullmatch(r"\w+", n) and not re.search(r"_links?$", n)]  # links stay for the app

# lay the nested REPLACE out one gap per line so it can be read
lines = ["    " + "REPLACE(" * len(names) + "c.message_template"]
for n in names:
    val = ("LTRIM(FORMAT_TIMESTAMP('%d %B %Y', SAFE.TIMESTAMP(JSON_VALUE(q.payload, '$.due_date')), 'Africa/Lagos'), '0')"
           if n == "due_date" else
           f"COALESCE(JSON_VALUE(q.payload, '$.{n}'), ARRAY_TO_STRING(JSON_VALUE_ARRAY(q.payload, '$.{n}'), ', '))")
    lines.append(f"      , '{{{n}}}', COALESCE({val}, '{{{n}}}'))")
tmpl = (ROOT / "sql/templates/view.sql.tmpl").read_text()
(ROOT / "sql/03_view.sql").write_text(tmpl.replace("{{MESSAGE_EXPR}}", "\n".join(lines)))
print(f"{len(names)} gaps filled; link gaps left for the app")
