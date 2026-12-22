import json
import math
import sys
from pathlib import Path

samples = [r for f in Path(sys.argv[1]).glob("*.json") for r in json.loads(f.read_text())]
print("rate kind n errors p50 p95 p99 maxLag SQL DBms pool95 meanBytes")
for rate, kind in sorted({(r["rate"], r["kind"]) for r in samples}):
    rows = [r for r in samples if (r["rate"], r["kind"]) == (rate, kind)]
    def percentile(key, p):
        return round(sorted(r[key] for r in rows)[math.ceil(p * len(rows)) - 1], 2)
    print(rate, kind, len(rows), sum(not r["ok"] for r in rows),
          *(percentile("ms", p) for p in (.5, .95, .99)), percentile("lag", 1),
          sum(r["sql"] for r in rows), round(sum(r["db"] for r in rows)),
          percentile("pool", .95), round(sum(r["bytes"] for r in rows) / len(rows)))
if not samples or not all(r["ok"] for r in samples):
    sys.exit(1)
