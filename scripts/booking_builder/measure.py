"""Measure a seeded booking builder over HTTP against one or two local app nodes."""

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from http.client import HTTPConnection
from itertools import cycle
import json
from statistics import median, quantiles
from threading import Barrier, Lock
from time import monotonic, sleep
from urllib.parse import urlencode, urlsplit
from uuid import uuid4

OPERATIONS = ("page", "catalog", "week", "time", "confirm")


def request(connections, node, endpoint, query=None, payload=None):
    if query:
        endpoint += "?" + urlencode(query)
    headers = {"Accept": "text/html" if query is None and payload is None else "application/json"}
    if payload is not None:
        headers.update({"Content-Type": "application/json", "Idempotency-Key": str(uuid4())})
    conn = connections[node]
    started = monotonic()
    conn.request("GET" if payload is None else "POST", endpoint, json.dumps(payload) if payload else None, headers)
    response = conn.getresponse()
    body = response.read()
    return response.status, body, (monotonic() - started) * 1000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seed", type=argparse.FileType())
    parser.add_argument("nodes", nargs="+", help="Local URLs of app instances")
    parser.add_argument("--warmup", type=int, default=120)
    parser.add_argument("--duration", type=int, default=600)
    parser.add_argument("--readers", type=int, default=20)
    parser.add_argument("--writers", type=int, default=2)
    parser.add_argument("--time-first", action="store_true", help="Read weekly starts before choosing a service")
    parser.add_argument("--baseline", action="store_true", help="Compare seven requests to the existing daily endpoint")
    args = parser.parse_args()
    addresses = [urlsplit(node) for node in args.nodes]
    if any(addr.hostname not in ("127.0.0.1", "localhost") for addr in addresses):
        parser.error("Use a local benchmark sandbox")

    studios = json.load(args.seed)
    contexts = [(studio, branch) for studio in studios for branch in studio["branches"]]
    metrics = defaultdict(list)
    failures = Counter()
    lock = Lock()
    barrier = Barrier(args.readers + args.writers + 1)
    warm = end = None

    def record(op, status, body, elapsed):
        if monotonic() >= warm:
            with lock:
                metrics[op].append((elapsed, len(body)))
                if status != 200:
                    failures[f"{op}:{status}"] += 1

    def run(index, writer=False):
        connections = [HTTPConnection(addr.hostname, addr.port, timeout=15) for addr in addresses]
        barrier.wait()
        sequence = cycle(range(len(contexts)))
        iteration = 0
        try:
            while monotonic() < end:
                number = next(sequence)
                iteration += 1
                studio, branch = contexts[(index + number) % len(contexts)]
                node = (index + number) % len(connections)
                variant = "by-time" if args.time_first else "classic"
                path = f"/public/{studio['slug']}/f/{variant}"
                calendar = path + "/availability"
                filters = {"branch_id": branch["id"], "service_id": studio["service"], "performer_id": "any"}
                if args.time_first and not writer:
                    filters = {"branch_id": branch["id"]}
                # Readers use the closest week. Writers spread out across business days.
                today = date.fromisoformat(branch["today"])
                if writer:
                    offset = (iteration * 13 + index * 3) % 61
                    day = today + timedelta(days=offset)
                    if day.isoweekday() == 7:
                        offset = offset + 1 if offset < 60 else offset - 1
                        day = today + timedelta(days=offset)
                    start = today + timedelta(days=offset // 7 * 7)
                    filters["performer_id"] = branch["writer"]
                else:
                    start = day = today
                week_query = {**filters, "view": "week", "week_start": start, "date": day}

                if not writer:
                    record("page", *request(connections, node, path))
                    record("catalog", *request(connections, node, path + "/catalog", {"format": "compact"}))

                if args.baseline and not writer:
                    elapsed, size, status = 0, 0, 200
                    for day in range(7):
                        label = date.fromisoformat(start) + timedelta(days=day)
                        old_path = f"/public/{studio['slug']}/form/availability"
                        _, body, millis = response = request(connections, node, old_path, {**filters, "date": label})
                        status = max(status, response[0])
                        size += len(body)
                        elapsed += millis
                    record("week", status, bytes(size), elapsed)
                else:
                    response = request(connections, node, calendar, week_query)
                    if not writer:
                        record("week", *response)

                week = request(connections, node, calendar, week_query) if args.baseline and not writer else response
                if week[0] != 200:
                    sleep(0.1)
                    continue

                times = json.loads(week[1])["data"]["times"]
                if not times:
                    sleep(0.1)
                    continue

                # Stay off the grid edge and exercise actual quoted terms.
                starts = times[min(len(times) - 1, (index + number) % 12)]["starts_at"]
                # The exact request represents the stage after a service has been chosen.
                exact_filters = {**week_query, "view": "time", "starts_at": starts}
                if args.time_first and not writer:
                    exact_filters["service_id"] = studio["service"]
                exact = request(connections, node, calendar, exact_filters)
                if not writer:
                    record("time", *exact)
                elif exact[0] == 200 and (options := json.loads(exact[1])["data"]["options"]):
                    offer = options[0]
                    selection = {key: offer[key] for key in ("starts_at", "performer_id", "service_id", "offer_token")}
                    selection["branch_id"] = branch["id"]
                    payload = {"name": "Load test", "phone": "+79990000001", "requests": [selection]}
                    record("confirm", *request(connections, node, path + "/bookings", payload=payload))
                sleep(0.65 if writer else 0.05)
        finally:
            for connection in connections:
                connection.close()

    with ThreadPoolExecutor(max_workers=args.readers + args.writers) as executor:
        tasks = [executor.submit(run, index, False) for index in range(args.readers)]
        tasks += [executor.submit(run, index, True) for index in range(args.writers)]
        warm = monotonic() + args.warmup
        end = warm + args.duration
        barrier.wait()
        for task in tasks:
            task.result()

    report = {}
    for operation in OPERATIONS:
        samples = metrics[operation]
        if len(samples) < 2:
            report[operation] = {"samples": len(samples)}
            continue
        delays, sizes = zip(*samples)
        percentiles = quantiles(delays, n=100, method="inclusive")
        report[operation] = {
            "samples": len(samples), "rps": round(len(samples) / args.duration, 2),
            "p50_ms": round(median(delays), 1), "p95_ms": round(percentiles[94], 1),
            "p99_ms": round(percentiles[98], 1), "max_bytes": max(sizes),
        }
    print(json.dumps({"duration": args.duration, "results": report, "errors": failures}, indent=2))


if __name__ == "__main__":
    main()
