"""Incremental load of English Steam reviews for Elden Ring into the GCS lake.

How it works:
- Steam's IUserReviewsService/GetAppReviews returns reviews newest-updated first
  (filter 2 = updated), 100 per page, with a cursor for the next page. It replaced
  the old store.steampowered.com/appreviews endpoint, which Valve retired on
  2026-10-22.
- The high-water mark is the highest timestamp_updated of the last successful
  run (table ingestion_runs). We page until a whole page is older than the mark
  (the order is only roughly sorted, so one old review is not enough to stop).
- Every page goes straight from memory to the bucket as newline-delimited JSON,
  one review per line, untouched:
      gs://<bucket>/reviews/<run date>/run_<run id>/page_00001.jsonl
  Nothing is written to local disk.
- A review that is fetched again later lands in the lake again. stg_reviews keeps
  only its newest version, so reruns and overlapping backfills are safe.
- Each run is logged in ingestion_runs. Only a successful run moves the mark, so
  a failed run is simply fetched again by the next run.
- Steam rate-limits (HTTP 429) after roughly 150 quick requests and unblocks
  after a few minutes, so on a 429 we wait a minute and try again.

Usage:
    python -m ingestion.reviews_to_gcs                      # incremental (first run = full backfill)
    python -m ingestion.reviews_to_gcs --since 2026-12-01   # backfill everything updated since a date
    python -m ingestion.reviews_to_gcs --full               # fetch all reviews again
    python -m ingestion.reviews_to_gcs --max-pages 3        # test run, does not move the mark
"""

import argparse
import json
import logging
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

from ingestion import cloud

URL = "https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?{query}"
MAX_TRIES = 4             # other errors: retry after 2, 4, 8 s
RATE_LIMIT_WAIT = 60      # HTTP 429: wait this many seconds ...
RATE_LIMIT_TRIES = 10     # ... up to this many times

log = logging.getLogger("reviews_to_gcs")


def fetch_page(app_id, language, cursor):
    """One page of up to 100 reviews. Waits on rate limits, retries other errors."""
    # the parameters go as one JSON object; the options are numbers (enums)
    params = {
        "appid": int(app_id),
        "filter": 2,               # 2 = sort by last update
        "languages": [language],
        "num_per_page": 100,
        "purchase_type": 1,        # 1 = all, also keys not bought on Steam
        "review_type": 0,          # 0 = positive and negative
        "cursor": cursor,
    }
    query = urllib.parse.urlencode({"input_json": json.dumps(params)})
    req = urllib.request.Request(URL.format(query=query),
                                 headers={"User-Agent": "deng-hs26-rage-index"})
    errors = rate_limits = 0
    while True:
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                if "json" not in resp.headers.get("Content-Type", ""):
                    # the retired endpoint answered with the store's HTML page
                    raise RuntimeError(f"Steam answered with {resp.headers.get('Content-Type')}, not JSON")
                return json.load(resp)["response"]
        except urllib.error.HTTPError as err:
            if err.code != 429:
                errors += 1
                if errors == MAX_TRIES:
                    raise
                wait = 2 ** errors
            else:
                rate_limits += 1
                if rate_limits == RATE_LIMIT_TRIES:
                    raise
                wait = RATE_LIMIT_WAIT
            log.warning("%s, waiting %d s", err, wait)
            time.sleep(wait)
        except Exception as err:  # network errors, timeouts
            errors += 1
            if errors == MAX_TRIES:
                raise
            wait = 2 ** errors
            log.warning("%s, waiting %d s", err, wait)
            time.sleep(wait)


def main():
    parser = argparse.ArgumentParser()
    # REVIEWS_SINCE lets the orchestrator pass a backfill date; empty = incremental
    parser.add_argument("--since", default=os.getenv("REVIEWS_SINCE") or None,
                        help="load everything updated since this date (YYYY-MM-DD)")
    parser.add_argument("--full", action="store_true", help="ignore the high-water mark")
    parser.add_argument("--max-pages", type=int, help="stop after N pages (test run)")
    parser.add_argument("--sleep", type=float, default=1.0, help="pause between pages in seconds")
    parser.add_argument("--app-id", default=os.getenv("STEAM_APP_ID", "1245620"))
    parser.add_argument("--language", default=os.getenv("REVIEW_LANGUAGE", "english"))
    args = parser.parse_args()

    bq = cloud.bq()
    bucket = cloud.bucket()

    # where to start: only reviews updated after the mark of the last successful run
    rows = list(cloud.query(bq, """
        SELECT high_water_mark FROM ingestion_runs
        WHERE source = 'reviews' AND status = 'success'
        ORDER BY started_at DESC LIMIT 1
    """))
    previous_mark = rows[0].high_water_mark if rows else 0
    if args.full:
        mark = 0
    elif args.since:
        mark = int(datetime.fromisoformat(args.since).replace(tzinfo=timezone.utc).timestamp())
    else:
        mark = previous_mark

    started_at = datetime.now(timezone.utc)
    run_id = started_at.strftime("%Y%m%dT%H%M%SZ")
    prefix = f"reviews/{started_at.date().isoformat()}/run_{run_id}"
    log.info("run %s: loading reviews updated after %s", run_id,
             datetime.fromtimestamp(mark, timezone.utc).isoformat() if mark else "the beginning")

    page = fetched = 0
    newest = previous_mark
    cursor = "*"
    status = "failed"
    try:
        while True:
            data = fetch_page(args.app_id, args.language, cursor)
            reviews = data.get("reviews", [])
            if not reviews:
                break
            page += 1
            lines = "".join(json.dumps(r) + "\n" for r in reviews)
            bucket.blob(f"{prefix}/page_{page:05d}.jsonl").upload_from_string(
                lines, content_type="application/x-ndjson")

            new = [r for r in reviews if r["timestamp_updated"] > mark]
            fetched += len(new)
            newest = max([newest] + [r["timestamp_updated"] for r in reviews])

            if page % 50 == 0:
                log.info("page %d, %d new reviews so far", page, fetched)
            if not new:
                break  # the whole page is older than the mark
            if data["cursor"] == cursor or (args.max_pages and page >= args.max_pages):
                break
            cursor = data["cursor"]
            time.sleep(args.sleep)
        # a test run may stop early, so it must not move the mark
        status = "partial" if args.max_pages else "success"
    finally:
        # also on errors and Ctrl+C, so every run shows up in the log
        cloud.log_run(bq, run_id=run_id, source="reviews", started_at=started_at,
                      finished_at=datetime.now(timezone.utc), status=status,
                      mark_from=mark, high_water_mark=newest if status == "success" else previous_mark,
                      files_written=page, rows_fetched=fetched,
                      gcs_prefix=f"gs://{cloud.BUCKET}/{prefix}/")

    log.info("run %s %s: %d pages, %d new or updated reviews -> gs://%s/%s/",
             run_id, status, page, fetched, cloud.BUCKET, prefix)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    main()
