#!/usr/bin/env python3
"""End-to-end smoke test for a running ShopStack system: web + API together (any platform).

Uses only the Python standard library, so it runs anywhere Python 3 does: a
laptop, a CI runner, a Kubernetes Job, an Ansible control node.

    python scripts/smoke_test.py --web-url http://localhost:8080 --api-url http://localhost:8000
    python scripts/smoke_test.py ... --write          # also places a real test order

Read-only by default, so it is safe to run against production after a deploy.
Each service repo has its own smoke test for that service alone. This one checks
that the deployed versions work together: the web tier reaches the API, pages
render real data, and an order placed through the API shows up in the web tier.
Exit code 0 = all checks passed, 1 = at least one failed.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

RESULTS: list[tuple[bool, str]] = []


def request(method: str, url: str, body: dict | None = None, timeout: float = 5.0) -> tuple[int, dict, str]:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)  # noqa: S310 - URL comes from the operator
    req.add_header("X-Request-ID", f"smoke-{int(time.time())}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:  # noqa: S310
            text = resp.read().decode()
            return resp.status, dict(resp.headers), text
    except urllib.error.HTTPError as exc:
        return exc.code, dict(exc.headers), exc.read().decode(errors="replace")


def check(name: str, ok: bool, detail: str = "") -> bool:
    RESULTS.append((ok, name))
    print(f"[{'PASS' if ok else 'FAIL'}] {name}{f'  ({detail})' if detail else ''}")
    return ok


def run(web: str, api: str, write: bool, retries: int) -> None:
    # The first check retries, so the script can run right after a deploy starts.
    for attempt in range(1, retries + 1):
        try:
            status, _, _ = request("GET", f"{api}/readyz")
            if status == 200:
                break
        except OSError:
            pass
        if attempt < retries:
            time.sleep(3)
    for base, name in ((api, "api"), (web, "web")):
        try:
            status, _, body = request("GET", f"{base}/healthz")
            check(f"{name} /healthz is 200", status == 200, f"got {status}")
            status, _, body = request("GET", f"{base}/readyz")
            check(f"{name} /readyz is 200", status == 200, body.strip()[:120])
            status, _, body = request("GET", f"{base}/version")
            version = json.loads(body) if status == 200 else {}
            check(f"{name} /version", status == 200, f"{version.get('version')} {version.get('git_sha')}")
            status, _, body = request("GET", f"{base}/metrics")
            check(f"{name} /metrics exposes http_requests_total", status == 200 and "http_requests_total" in body)
        except OSError as exc:
            check(f"{name} reachable at {base}", False, str(exc))

    try:
        status, _, body = request("GET", f"{api}/api/v1/products")
        products = json.loads(body) if status == 200 else []
        check("api lists products", status == 200 and len(products) > 0, f"{len(products)} products")
        status, _, body = request("GET", f"{web}/")
        check("web home page renders products", status == 200 and "Products" in body, f"got {status}")
        if products:
            status, _, body = request("GET", f"{web}/products/{products[0]['id']}")
            check("web product page renders", status == 200 and products[0]["name"] in body, f"got {status}")

        if write:
            in_stock = [p for p in products if p.get("stock", 0) > 0]
            if not check("an in-stock product exists for the test order", bool(in_stock)):
                return
            order = {
                "customer_email": "smoke-test@example.com",
                "items": [{"product_id": in_stock[0]["id"], "quantity": 1}],
            }
            status, _, body = request("POST", f"{api}/api/v1/orders", order)
            created = json.loads(body) if status == 201 else {}
            check("api places an order", status == 201, f"order {created.get('id')}" if created else body[:120])
            if created:
                status, _, body = request("GET", f"{web}/orders/{created['id']}")
                check("web shows the order", status == 200 and f"Order #{created['id']}" in body, f"got {status}")
    except OSError as exc:
        check("business checks", False, str(exc))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--web-url", default="http://localhost:8080")
    parser.add_argument("--api-url", default="http://localhost:8000")
    parser.add_argument("--write", action="store_true", help="also place a test order (changes data)")
    parser.add_argument("--retries", type=int, default=10, help="wait for API readiness up to N x 3 seconds")
    args = parser.parse_args()

    run(args.web_url.rstrip("/"), args.api_url.rstrip("/"), args.write, args.retries)
    failed = [name for ok, name in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
