"""Static source index for the stage 1 review. Run from repository root."""
from collections import defaultdict
from pathlib import Path
import json
import re

out = Path(__file__).parent
manifest = Path("scripts/boundaries/modules.txt")
owners, exports, schemas = {}, defaultdict(set), defaultdict(set)
for line in manifest.read_text().splitlines():
    owner, module, table, api = line.split()
    owners[module] = owner
    if table != "-":
        schemas[table].add(module)
    if api != "-":
        for op in api.split(","):
            exports[module, op.split("/")[0]].add(op)

tables = {row.split()[0]: row.split()[1:] for row in
          Path("priv/organization_storage/tables.tsv").read_text().splitlines()}
snapshot = json.loads(Path("docs/engineering/database/schema.json").read_text())
db = {t["name"].split(".")[-1] for t in snapshot["tables"]}
sources, uses, references = {}, defaultdict(set), defaultdict(set)
short = defaultdict(set)
for mod in owners:
    short[mod.split(".")[-1]].add(mod)
literal = re.compile(r'\b(' + '|'.join(map(re.escape, tables)) + r')\b')
call = re.compile(r'\b([A-Z]\w*(?:\.[A-Z]\w*)*)\.([a-z_]\w*[?!]?)\s*(?:\(|/\d)')
for file in sorted(Path("lib").rglob("*.ex")):
    body = file.read_text()
    aliases = {}
    for match in re.finditer(r'alias\s+([\w.]+)\{([^}]+)\}', body):
        for part in match[2].split(","):
            aliases[part.strip().split(".")[-1]] = match[1] + part.strip()
    for mod, name in re.findall(r'alias\s+([\w.]+)(?:, as: (\w+))?', body):
        if mod in owners:
            aliases[name or mod.split(".")[-1]] = mod
    current, function = "-", "-"
    for i, line in enumerate(body.splitlines(), 1):
        m = re.match(r'\s*defmodule ([\w.]+)', line)
        if m:
            current, function = m[1], "-"
            sources[current] = f"{file}:{i}"
        m = re.match(r'\s*def(?:p|delegate|macro)?\s+([\w?!]+)', line)
        if m:
            function = m[1]
        site = f"{file}:{i}#{function}"
        for table in literal.findall(line):
            references[table].add(site)
        for prefix, op in call.findall(line):
            first, _, tail = prefix.partition(".")
            targets = [prefix] if prefix in owners else (
                [aliases[first] + ("." + tail if tail else "")] if first in aliases
                else short[prefix])
            for target in targets:
                if (target, op) in exports:
                    uses[target, op].add(site)

with (out / "calls.tsv").open("w") as f:
    print("owner", "module", "exports", "definition", "consumer sites", sep="\t", file=f)
    for (mod, op), names in sorted(exports.items(), key=lambda row: (owners[row[0][0]], row)):
        print(owners[mod], mod, ",".join(sorted(names)), sources.get(mod, "-"),
              " ".join(sorted(uses[mod, op])) or "-", sep="\t", file=f)

with (out / "tables.tsv").open("w") as f:
    print("table", "storage", "snapshot", "schemas", "literal sites", sep="\t", file=f)
    for table, scope in sorted(tables.items()):
        print(table, "/".join(scope), "yes" if table in db else "-",
              " ".join(sorted(owners[m] + ":" + m for m in schemas[table])) or "-",
              " ".join(sorted(references[table])) or "-", sep="\t", file=f)
