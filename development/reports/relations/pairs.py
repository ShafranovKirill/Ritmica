"""Audit two alternating blocks from the same runner. Timings require human review."""
import sys
from pathlib import Path
from compare import CASES, SIZES, load, summary


def main(root):
    blocks = []
    signature = None
    samples = []
    for name in ("first", "reverse"):
        block = []
        for variant in ("old", "new"):
            env, runs = load(root / name / variant)
            if signature is not None and env != signature:
                raise ValueError("runner configuration differs")
            signature = env
            if any(run in samples for run in runs):
                raise ValueError("repeated samples")
            samples.extend(runs)
            block.append(runs)
        blocks.append(block)

    print("# Парные серии " + ("service-v1" if "G1" in CASES else "money-v1" if "M1" in CASES else "visits-v1" if "V1" in CASES else "people-v1" if "D1" in CASES else "A/S/P/W/C") + "\n")
    print("Первый блок AB BA AB, второй BA AB BA. A — прежний путь, B — Relix. "
          "Время в мс. Показаны медианы по трём сериям и максимумы SQL и строк.\n")
    regressions = []
    for size in SIZES:
        print(f"## N = {size}\n")
        print("| Код | Блок | p50 | p95 | Δ p95 | SQL | Строки | БД p95 | Очередь p95 | Декодирование p95 | Пары >5% |")
        print("|---|---|---|---|---|---|---|---|---|---|---|")
        for key in CASES:
            flags = []
            slower = 0
            for number, (a, b) in enumerate(blocks, 1):
                old, new = (summary(runs, size, key) for runs in (a, b))
                expected_sql = old[2]
                if key == "D4":
                    if (expected_sql - 4, old[3] - 2) != new[2:4]:
                        raise ValueError(f"{key} N={size}: expected consolidated grants")
                elif key == "D5":
                    if (expected_sql - 3, old[3] - 2) != new[2:4]:
                        raise ValueError(f"{key} N={size}: expected read-only membership scope")
                elif key in {"M2", "M3", "M4"}:
                    if new[2] > expected_sql or new[3] > old[3]:
                        raise ValueError(f"{key} N={size}: SQL or rows grew")
                elif (expected_sql, old[3]) != new[2:4]:
                    raise ValueError(f"{key} N={size}: different SQL or rows")
                count = sum(summary([right], size, key)[1] > summary([left], size, key)[1] * 1.05
                            for left, right in zip(a, b))
                slower += count
                flags.append(new[1] > 1.05 * old[1])
                cells = [f"{x:.3f} → {y:.3f}" if i not in (2, 3) else f"{x} → {y}"
                         for i, (x, y) in enumerate(zip(old, new))]
                cells.insert(2, f"{100 * (new[1] / old[1] - 1):+.1f}%")
                print(f"| {key} | {number} | " + " | ".join(cells) + f" | {count}/3 |")
            if all(flags) and slower >= 4:
                regressions.append(f"{key} N={size} ({slower}/6)")
        print()
    print("Порог обоих блоков и четырёх пар превысили " + (", ".join(regressions) or "0 строк") + ".")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
