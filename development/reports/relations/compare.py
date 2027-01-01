"""Summarise three independent Relations runs or compare two sets. Standard library only."""
import argparse
import os
import json
from pathlib import Path
from statistics import median

CASES = {
    "A1": "Услуги → локации", "A2": "Локация → определения услуг",
    "A3": "Исполнители → локации", "A4": "Локация → исполнители",
    "S1": "Пространства сети", "S2": "Локация, все услуги", "S3": "Локация, явный список",
    "P1": "Размещения услуги в сети", "P2": "Размещения в локации", "P3": "Условия оказания",
    "W1": "Сеть, список", "W2": "Сеть, карточка", "W3": "Сеть, редактор",
    "W4": "Локация, список", "W5": "Локация, карточка",
    "C1": "Сегменты со счётчиками", "C2": "Состав по снимку",
    "C3": "До первого расчёта", "C4": "Поиск по снимку",
}
if os.environ.get("RELATIONS_SUITE") == "people-v1":
    CASES = dict(zip((f"D{i}" for i in range(1, 10)), [
        "Компании сотрудника", "Локации владельца", "Явные локации", "Команда",
        "Членства", "Локации оператора", "Компания оператора", "Поиск клиентов", "Пустой поиск"
    ]))
if os.environ.get("RELATIONS_SUITE") == "visits-v1":
    CASES = dict(zip((f"V{i}" for i in range(1, 8)), [
        "Master", "Pro", "Журнал", "Предпросмотр", "Календарь", "Фоновый расчёт", "Пустой день"
    ]))
if os.environ.get("RELATIONS_SUITE") == "money-v1":
    CASES = dict(zip((f"M{i}" for i in range(1, 6)), [
        "Касса", "Доли и чеки", "Наличные", "Повтор платежа", "История сертификата"
    ]))
if os.environ.get("RELATIONS_SUITE") == "service-v1":
    CASES = dict(zip((f"G{i}" for i in range(1, 11)), [
        "Аудитория", "Снимок", "Правила", "Доставки", "Отчёт", "Аудит", "Диагностика", "Импорт", "Сеть", "Подключения"
    ]))
SIZES = ["1", "10", "100"]
COLUMNS = ["wall_us", "sql", "rows", "db_us", "queue_us", "decode_us"]


def load(prefix):
    runs = []
    signature = None
    for i in range(1, 4):
        path = Path(f"{prefix}-{i}.json")
        data = json.loads(path.read_text())
        rows = data.pop("samples")
        if signature is not None and signature != data:
            raise ValueError(f"{path}: inconsistent environment")
        signature = data
        if data["columns"] != COLUMNS or data["repeats"] != 40 or data["warmup"] != 5:
            raise ValueError(f"{path}: wrong protocol")
        if set(rows) != set(SIZES) or any(set(cases) != set(CASES) for cases in rows.values()):
            raise ValueError(f"{path}: wrong scenarios")
        for cases in rows.values():
            for case, values in cases.items():
                if len(values) != 40 or any(
                    len(v) != 6 or any(type(x) is not int or x < 0 for x in v)
                    or not v[0] or not v[1] for v in values
                ):
                    raise ValueError(f"{path}: invalid samples for {case}")
        if rows in runs:
            raise ValueError(f"{path}: duplicated run")
        runs.append(rows)
    return signature, runs


def summary(runs, size, case):
    samples = [run[size][case] for run in runs]

    def ms(column, rank):
        return median(sorted(row[column] for row in series)[rank - 1] for series in samples) / 1000

    def peak(column):
        return max(row[column] for series in samples for row in series)

    return ms(0, 20), ms(0, 38), peak(1), peak(2), ms(3, 38), ms(4, 38), ms(5, 38)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", help="prefix without -1.json")
    parser.add_argument("candidate", nargs="?")
    args = parser.parse_args()
    signature, before = load(args.baseline)
    after = None
    if args.candidate:
        other, after = load(args.candidate)
        if other != signature:
            raise ValueError("Environment differs. Repeat both sets on the same host.")
        if any(run in before for run in after):
            raise ValueError("Identical samples. Provide an independent candidate run.")

    flagged = 0
    for size in SIZES:
        print(f"\n### N = {size}\n")
        if after:
            print("| Код | Сценарий | p50 до → после | p95 до → после | Δ p95 | SQL | Строки | Пары >5% | Проверить |")
            print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
        else:
            print("| Код | Сценарий | p50 | p95 | SQL | Строки | БД p95 | Очередь p95 | Декодирование p95 |")
            print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for case, title in CASES.items():
            m, p, q, r, db, wait, decode = summary(before, size, case)
            label = f"| {case} | {title} |"
            if not after:
                print(f"{label} {m:.3f} | {p:.3f} | {q} | {r} | {db:.3f} | {wait:.3f} | {decode:.3f} |")
                continue
            m2, p2, q2, r2, *_ = summary(after, size, case)
            pairs = sum(
                summary([new], size, case)[1] > 1.05 * summary([old], size, case)[1]
                for old, new in zip(before, after)
            )
            flags = []
            if q2 > q:
                flags.append("SQL")
            if r2 > r:
                flags.append("строки")
            if p2 > 1.05 * p:
                flags.append("p95")
            flagged += bool(flags)
            print(f"{label} {m:.3f} → {m2:.3f} | {p:.3f} → {p2:.3f} | {100*(p2/p-1):+.1f}% | "
                  f"{q} → {q2} | {r} → {r2} | {pairs}/3 | {', '.join(flags) or '—'} |")
    if after:
        print(f"\nТребуют проверки {flagged} из {len(CASES)*len(SIZES)} сочетаний.")
    return 2 if flagged else 0


if __name__ == "__main__":
    raise SystemExit(main())
