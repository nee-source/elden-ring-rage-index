"""Run the transformations in BigQuery: load the seed CSVs, then every file in
sql/bigquery/ in order.

Every step is CREATE OR REPLACE TABLE (a full rebuild from the lake), and each
statement replaces its table atomically, so re-running is always safe and a
failing step leaves the previous version of its table in place.
"""

import csv
import logging
from pathlib import Path

from google.cloud import bigquery

from ingestion import cloud

ROOT = Path(__file__).parent.parent
SEEDS = ROOT / "seeds"
SQL = ROOT / "sql" / "bigquery"

log = logging.getLogger("transform")

SEED_TABLES = {
    # table: (csv file, schema, row builder)
    "seed_boss_alias": (
        "boss_aliases.csv",
        [bigquery.SchemaField("boss_key", "STRING"), bigquery.SchemaField("alias", "STRING"),
         bigquery.SchemaField("note", "STRING")],
        lambda r: {"boss_key": r["boss_key"], "alias": r["alias"].lower(), "note": r["note"] or None},
    ),
    "seed_achievement_boss": (
        "achievement_boss_map.csv",
        [bigquery.SchemaField("achievement_code", "STRING"), bigquery.SchemaField("display_name", "STRING"),
         bigquery.SchemaField("is_boss", "BOOL"), bigquery.SchemaField("boss_key", "STRING"),
         bigquery.SchemaField("main_path_order", "INT64")],
        lambda r: {"achievement_code": r["achievement_code"], "display_name": r["display_name"],
                   "is_boss": r["is_boss"] == "true", "boss_key": r["boss_key"] or None,
                   "main_path_order": int(r["main_path_order"]) if r["main_path_order"] else None},
    ),
}


def load_seeds(client):
    for table, (file, schema, build) in SEED_TABLES.items():
        with open(SEEDS / file, newline="", encoding="utf-8") as f:
            rows = [build(r) for r in csv.DictReader(f)]
        config = bigquery.LoadJobConfig(schema=schema, write_disposition="WRITE_TRUNCATE")
        client.load_table_from_json(rows, f"{cloud.PROJECT}.{cloud.DATASET}.{table}",
                                    job_config=config).result()
        log.info("%s: %d rows", table, len(rows))


def main():
    client = cloud.bq()
    load_seeds(client)
    for sql_file in sorted(SQL.glob("*.sql")):
        cloud.query(client, sql_file.read_text(encoding="utf-8"))
        table = sql_file.stem.split("_", 1)[1]
        rows = client.get_table(f"{cloud.PROJECT}.{cloud.DATASET}.{table}").num_rows
        log.info("%s: %d rows", sql_file.name, rows)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    main()
