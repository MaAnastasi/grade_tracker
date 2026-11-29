"""Measure real HTTP latency with 50 independently authenticated clients."""
import concurrent.futures
import os
import statistics
import threading
import time

from acceptance import Client

ENDPOINTS = {
    "/students": (list, 1000),
    "/plan-items": (list, 20),
    "/sheets": (list, 400),
    "/reports/students?form_id=full_time": (dict, {"count": 333}),
    "/reports/discipline?discipline_id=1": (list, 1),
    "/reports/average": (dict, {"average": 4}),
}


def main():
    clients = [Client() for _ in range(50)]
    for index, client in enumerate(clients, 1):
        client.login(f"load{index}", os.environ["LOAD_PASSWORD"])

    start = threading.Barrier(len(clients))

    def evaluate(client, round_number):
        start.wait(timeout=10)
        durations = []
        for _ in range(3):
            for endpoint, (kind, expected) in ENDPOINTS.items():
                tick = time.perf_counter()
                result = client.call(endpoint)
                durations.append((endpoint, time.perf_counter() - tick))
                assert isinstance(result, kind)
                assert (len(result) if kind is list else result) == expected, (endpoint, round_number)
        return durations

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(clients)) as pool:
        results = [pool.submit(evaluate, client, index) for index, client in enumerate(clients)]
        timings = [duration for result in results for duration in result.result()]
    for endpoint in ENDPOINTS:
        times = [value for path, value in timings if path == endpoint]
        p95 = statistics.quantiles(times, n=100)[94]
        print(f"{endpoint:46} n={len(times)} p95={p95:.3f} с max={max(times):.3f} с")
    assert max(duration for _, duration in timings) <= 2.0, "Превышен предел 2 с"


if __name__ == "__main__":
    main()
