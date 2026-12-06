"""Google Cloud clients and settings, all from environment variables.

GOOGLE_APPLICATION_CREDENTIALS points to the service account key file;
the Google client libraries read it themselves.
"""

import os

from dotenv import load_dotenv
from google.cloud import bigquery, storage

load_dotenv()

PROJECT = os.environ["GCP_PROJECT"]
BUCKET = os.environ["GCS_BUCKET"]
DATASET = os.getenv("BQ_DATASET", "rage_index")


def bucket():
    return storage.Client(project=PROJECT).bucket(BUCKET)


def bq():
    return bigquery.Client(project=PROJECT)


def query(client, sql, params=None):
    """Run SQL with the project dataset as default, so SQL files use bare table names."""
    config = bigquery.QueryJobConfig(
        default_dataset=f"{PROJECT}.{DATASET}",
        query_parameters=params or [],
    )
    return client.query(sql, job_config=config).result()


def log_run(client, **run):
    """Append one row to the run log (ingestion_runs, created by Terraform)."""
    columns = ", ".join(run)
    values = ", ".join(f"@{name}" for name in run)
    params = [bigquery.ScalarQueryParameter(name, _type(value), value) for name, value in run.items()]
    query(client, f"INSERT INTO ingestion_runs ({columns}) VALUES ({values})", params)


def _type(value):
    if isinstance(value, bool):
        return "BOOL"
    if isinstance(value, int):
        return "INT64"
    if hasattr(value, "isoformat"):
        return "TIMESTAMP"
    return "STRING"
