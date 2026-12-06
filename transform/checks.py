"""Data-quality checks on the BigQuery tables.

Every file in sql/checks/ returns one number, `failures`. 0 means the check
passed. If any check fails, the script exits with an error, so the orchestrator
marks the run as failed instead of publishing a bad ranking silently.
"""

import logging
import sys
from pathlib import Path

from ingestion import cloud

CHECKS = Path(__file__).parent.parent / "sql" / "checks"

log = logging.getLogger("checks")


def main():
    client = cloud.bq()
    failed = []
    for sql_file in sorted(CHECKS.glob("*.sql")):
        failures = next(iter(cloud.query(client, sql_file.read_text(encoding="utf-8")))).failures
        log.info("%s %s (failures: %d)", "PASS" if failures == 0 else "FAIL", sql_file.stem, failures)
        if failures:
            failed.append(sql_file.stem)
    if failed:
        log.error("%d check(s) failed: %s", len(failed), ", ".join(failed))
        sys.exit(1)
    log.info("all checks passed")


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    main()
