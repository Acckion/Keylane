"""Refresh display-only category membership from the public Raycast Store."""
import json
import re
import subprocess
from pathlib import Path


PAGE_SIZE = 100


def fetch(page):
    url = f"https://www.raycast.com/frontend_api/extensions/search?per_page={PAGE_SIZE}&page={page}&q="
    raw = subprocess.check_output(["curl", "--fail", "--silent", "--show-error", "--retry", "2",
                                   "--max-time", "35", "--max-filesize", "33554432", url])
    return json.loads(raw)


def main():
    result = {}
    total = None
    for page in range(1, 101):
        response = fetch(page)
        if total is None:
            total = response["total_results"]
        if abs(total - response["total_results"]) > 20 or not 1 <= total <= 10000:
            raise ValueError("Catalog changed too much during pagination")
        rows = response["data"]
        if len(rows) != min(PAGE_SIZE, response["total_results"] - (page - 1) * PAGE_SIZE):
            raise ValueError("Incomplete catalog page")
        for row in rows:
            name, categories = row["name"], row["categories"]
            if not re.fullmatch(r"[A-Za-z0-9_.-]{1,128}", name) or name in {".", ".."}:
                raise ValueError(f"Unexpected slug {name!r}")
            if not isinstance(categories, list) or not all(re.fullmatch(r"[A-Za-z ]{1,40}", c) for c in categories):
                raise ValueError("Invalid category")
            result[name] = sorted(set(categories))
        if page * PAGE_SIZE >= response["total_results"]:
            break
    if len(result) < total * 0.99:
        raise ValueError("Incomplete directory")
    target = Path(__file__).resolve().parents[1] / "Resources/StoreCategories.tsv"
    target.write_text("".join(name + "\t" + ",".join(result[name]) + "\n" for name in sorted(result) if result[name]))
    print(len(result), total, "public listings checked", sorted({c for cs in result.values() for c in cs}))


if __name__ == "__main__":
    main()
