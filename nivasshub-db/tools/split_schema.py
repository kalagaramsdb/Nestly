#!/usr/bin/env python3
"""
split_schema.py
---------------
Splits a single SSMS "Generate Scripts" export (one big .sql / text file) into
one file per database object, using the folder layout of this repo.

Usage:
    python tools/split_schema.py <schema_export.sql|.txt> [--out .]

Input:  a plain-text export (if you only have a .docx, run
        `pandoc DB_Schema.docx -t plain -o schema.sql` or copy the text out first).
Output: database/*, scripts/build_all.sql and docs/schema-inventory.md

The script never changes the SQL inside an object. It only cuts the export at
the "/****** Object: ... ******/" banners and re-files the pieces.
"""
import argparse
import re
import sys
from collections import OrderedDict
from pathlib import Path

HEADER_RE = re.compile(
    r"^/\*{6}\s+Object:\s+(?P<type>\w+)\s+(?:\[(?P<schema>[^\]]+)\]\.)?\[(?P<name>[^\]]+)\]",
    re.M,
)
GO_SPLIT_RE = re.compile(r"^GO\s*$", re.M | re.I)
TRAILING_USE_RE = re.compile(r"(?:\n\s*USE\s+\[[^\]]+\]\s*\nGO\s*)+\s*\Z", re.I)

FOLDERS = {
    "Sequence": "database/02_sequences",
    "UserDefinedFunction": "database/03_functions",
    "Table": "database/04_tables",
    "View": "database/05_views",
    "Index": "database/06_indexes",
    "StoredProcedure": "database/08_stored_procedures",
    "Trigger": "database/09_triggers",
}
CONSTRAINT_DIR = "database/07_constraints"
SECURITY_DIR = "database/01_security"


def safe(name: str) -> str:
    return re.sub(r"[^\w.\-]", "_", name)


def normalise(text: str) -> str:
    """Collapse the double blank lines that docx/text conversion adds."""
    text = text.replace("\r\n", "\n").replace("\ufeff", "")
    text = text.replace("\n\n", "\n")
    return text


def write(path: Path, content: str):
    path.parent.mkdir(parents=True, exist_ok=True)
    content = content.strip("\n") + "\n"
    path.write_text(content, encoding="utf-8", newline="\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("--out", default=".")
    args = ap.parse_args()

    root = Path(args.out)
    text = normalise(Path(args.input).read_text(encoding="utf-8", errors="replace"))

    matches = list(HEADER_RE.finditer(text))
    if not matches:
        sys.exit("No '/****** Object: ... ******/' banners found - is this an SSMS export?")

    preamble = text[: matches[0].start()]
    blocks = []
    for i, m in enumerate(matches):
        end = matches[i + 1].start() if i + 1 < len(matches) else len(text)
        blocks.append((m.group("type"), m.group("schema") or "dbo", m.group("name"), text[m.start():end]))

    # ---- footer (e.g. "USE [master] ... SET READ_WRITE") on the last block ----
    footer = ""
    t, s, n, body = blocks[-1]
    fm = re.search(r"\n\s*USE\s+\[master\]\s*\nGO\s*\n\s*ALTER DATABASE.*\Z", body, re.S | re.I)
    if fm:
        footer = body[fm.start():]
        blocks[-1] = (t, s, n, body[: fm.start()])

    used = {}  # lower-case relative path -> count, for collision detection
    build_order = []
    inventory = OrderedDict()
    table_columns = {}
    security_parts = []
    db_parts = [preamble]
    constraint_batches = OrderedDict()  # table -> [batches]

    def unique(path: str) -> str:
        key = path.lower()
        if key in used:
            used[key] += 1
            base, ext = path.rsplit(".", 1)
            path = f"{base}__{used[key]}.{ext}"
        else:
            used[key] = 1
        return path

    for typ, schema, name, body in blocks:
        body = TRAILING_USE_RE.sub("\n", body.rstrip()).rstrip() + "\n"
        inventory.setdefault(typ, []).append(name)

        if typ == "Database":
            db_parts.append(body)
            continue
        if typ == "User":
            security_parts.append(body)
            continue

        # Trailing "ALTER TABLE ..." batches (defaults / FK / CHECK constraints)
        # are emitted by SSMS at the end of the last object before the procs.
        # Peel them off and re-file them per table.
        if typ in ("Index", "View", "Table"):
            batches = GO_SPLIT_RE.split(body)
            keep, moved = [], []
            for b in batches:
                if re.match(r"ALTER TABLE\s+\[", b.strip(), re.I):
                    moved.append(b.strip())
                else:
                    keep.append(b)
            if moved:
                for b in moved:
                    tm = re.match(r"ALTER TABLE\s+\[[^\]]+\]\.\[([^\]]+)\]", b, re.I)
                    constraint_batches.setdefault(tm.group(1) if tm else "_unassigned", []).append(b)
                body = "GO\n".join(x for x in keep if x.strip()).rstrip() + "\nGO\n"

        folder = FOLDERS.get(typ, f"database/99_other/{safe(typ)}")
        fname = safe(name)
        if typ == "Index":
            tm = re.search(r"\bON\s+\[[^\]]+\]\.\[([^\]]+)\]", body)
            if tm:
                fname = f"{safe(tm.group(1))}.{safe(name)}"
        rel = unique(f"{folder}/{fname}.sql")
        write(root / rel, body)
        build_order.append(rel)

        if typ == "Table":
            cols = re.findall(r"^\s*\[([^\]]+)\]\s+(\[[^\]]+\](?:\([^)]*\))?|AS\b)", body, re.M)
            table_columns[name] = [f"{c} {t_}" for c, t_ in cols]

    # ---- constraints, one file per table ----
    constraint_files = []
    for table, batches in constraint_batches.items():
        rel = unique(f"{CONSTRAINT_DIR}/{safe(table)}.sql")
        content = f"-- Defaults / foreign keys / check constraints for [dbo].[{table}]\n"
        content += "".join(f"{b}\nGO\n\n" for b in batches)
        write(root / rel, content)
        constraint_files.append(rel)
    build_order.extend(sorted(constraint_files, key=str.lower))

    # ---- database + security files ----
    db_header = (
        "-- NOTE: file paths, sizes and AUTO_CLOSE below come straight from the export.\n"
        "-- Review them before using this script on another server.\n\n"
    )
    write(root / "database/00_create_database.sql", db_header + "\n".join(db_parts) + "\n" + footer)

    sec_header = (
        "-- !! REVIEW BEFORE COMMITTING TO A SHARED REPO !!\n"
        "-- Contains people's user names and role membership (many are db_owner).\n"
        "-- Consider keeping the real file private and committing a trimmed version.\n"
        "-- No passwords are present in this export.\n\n"
    )
    write(root / f"{SECURITY_DIR}/users_and_roles.sql", sec_header + "\n".join(security_parts))

    # ---- build_all.sql (sqlcmd mode, run from repo root) ----
    order = ["database/00_create_database.sql", f"{SECURITY_DIR}/users_and_roles.sql"]
    # objects in the order SSMS scripted them, but with sequences/functions/tables/views/indexes/constraints/procs
    rank = {"02_": 0, "03_": 1, "04_": 2, "05_": 3, "06_": 4, "07_": 5, "08_": 6, "09_": 7}
    rest = sorted(
        range(len(build_order)),
        key=lambda i: (rank.get(Path(build_order[i]).parts[1][:3], 9), i),
    )
    order += [build_order[i] for i in rest]
    lines = [
        "-- Build the whole database from source. Run from the repo root in SQLCMD mode:",
        "--   sqlcmd -S <server> -E -i scripts/build_all.sql",
        "-- (In SSMS: Query menu > SQLCMD Mode.)",
        "-- Order: database, security, sequences, functions, tables, views, indexes,",
        "--        constraints (FKs need all tables), stored procedures.",
        "",
        ":on error exit",
        "",
    ]
    for p in order:
        if p.endswith("00_create_database.sql"):
            lines.append(f":r {p}")
            lines.append("GO")
            lines.append("USE [nivasshub_clone]")
            lines.append("GO")
        else:
            lines.append(f":r {p}")
            lines.append("GO")
    write(root / "scripts/build_all.sql", "\n".join(lines))

    # ---- inventory doc ----
    inv = ["# Schema inventory", "", "_Generated by `tools/split_schema.py`. Do not edit by hand._", ""]
    inv.append("| Object type | Count |")
    inv.append("|---|---|")
    for typ, names in inventory.items():
        inv.append(f"| {typ} | {len(names)} |")
    inv.append("")
    for typ in ("Sequence", "View", "UserDefinedFunction", "StoredProcedure"):
        if typ in inventory:
            inv += [f"## {typ} ({len(inventory[typ])})", ""]
            inv += [f"- `{n}`" for n in sorted(inventory[typ], key=str.lower)]
            inv.append("")
    inv += [f"## Tables ({len(table_columns)})", ""]
    for t_, cols in sorted(table_columns.items(), key=lambda kv: kv[0].lower()):
        inv.append(f"<details><summary><code>{t_}</code> ({len(cols)} columns)</summary>\n")
        inv += [f"- {c}" for c in cols]
        inv.append("\n</details>\n")
    write(root / "docs/schema-inventory.md", "\n".join(inv))

    print("Done.")
    for typ, names in inventory.items():
        print(f"  {typ:<22}{len(names)}")
    print(f"  Constraint files      {len(constraint_files)} tables "
          f"({sum(len(v) for v in constraint_batches.values())} statements)")
    dup = {k: v for k, v in used.items() if v > 1}
    if dup:
        print("  WARNING: name collisions (case-insensitive) were suffixed with __N:", list(dup))


if __name__ == "__main__":
    main()
