"""Copy the daily achievement snapshots from the `snapshots` branch to GCS.

GitHub Actions commits one file per day to that branch. The repo is public, so we
stream the branch as a tar.gz over HTTPS and upload each file straight from
memory to the bucket. Nothing is written to local disk.

Output: gs://<bucket>/achievements/<YYYY-MM-DD>.json, one line of JSON per file
(newline-delimited JSON, so BigQuery can read it as an external table).
Uploading the same day again overwrites the object, so reruns are safe.
"""

import argparse
import json
import logging
import os
import tarfile
import urllib.request
from datetime import datetime, timezone

from ingestion import cloud

URL = "https://codeload.github.com/{repo}/tar.gz/refs/heads/snapshots"

log = logging.getLogger("snapshots_to_gcs")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", default=os.getenv("GITHUB_REPO", "nee-source/elden-ring-rage-index"))
    args = parser.parse_args()

    started_at = datetime.now(timezone.utc)
    bucket = cloud.bucket()
    req = urllib.request.Request(URL.format(repo=args.repo),
                                 headers={"User-Agent": "deng-hs26-rage-index"})
    count = 0
    with urllib.request.urlopen(req, timeout=60) as resp, tarfile.open(fileobj=resp, mode="r|gz") as tar:
        for member in tar:
            # names look like "<repo>-snapshots/achievements/<date>/achievements.json"
            parts = member.name.split("/")
            if not member.isfile() or len(parts) != 4 or parts[1] != "achievements":
                continue
            record = json.load(tar.extractfile(member))
            # same content, written on one line for newline-delimited JSON
            blob = bucket.blob(f"achievements/{record['snapshot_date']}.json")
            blob.upload_from_string(json.dumps(record) + "\n", content_type="application/json")
            count += 1

    if count == 0:
        raise SystemExit("no snapshot files found on the snapshots branch")

    cloud.log_run(cloud.bq(), run_id=started_at.strftime("%Y%m%dT%H%M%SZ"), source="achievements",
                  started_at=started_at, finished_at=datetime.now(timezone.utc), status="success",
                  files_written=count, gcs_prefix=f"gs://{cloud.BUCKET}/achievements/")
    log.info("uploaded %d snapshot files to gs://%s/achievements/", count, cloud.BUCKET)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    main()
