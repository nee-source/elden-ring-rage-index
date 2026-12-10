# Architecture v1.0

Status: final version (10.12.2026). The pipeline now lands raw data in Google Cloud Storage and builds the curated tables in BigQuery; both are created with Terraform. [v0.1](architecture-v0.1.md) fixed the lifecycle stages, [v0.2](architecture-v0.2.md) ran everything locally on PostgreSQL. [How it evolved](#evolution-v01--v02--v10) is at the end.

## Overview

```mermaid
flowchart LR
    subgraph GH[GitHub]
        GA[GitHub Actions<br/>daily 05:17 UTC] --> SB[(snapshots branch<br/>achievements/date/*.json)]
    end
    A[Steam achievement %] --> GA
    R[Steam reviews API]

    subgraph DC[Docker Compose on a laptop · network rage-net]
        K{{Kestra 2.0<br/>daily 14:00, retries,<br/>reruns, backfill}}
        PG[(Postgres:<br/>Kestra state only)]
        subgraph P[rage-pipeline image · one container per task]
            S1[snapshots_to_gcs] --> S2[reviews_to_gcs] --> S3[transform] --> S4[quality_checks]
        end
        V[(rage-secrets volume<br/>service account key)]
    end

    subgraph GCP[Google Cloud · europe-west6 · created by Terraform]
        GCS[(GCS lake<br/>achievements/date.json<br/>reviews/date/run_id/page.jsonl)]
        subgraph BQ[BigQuery dataset rage_index]
            EXT[ext_reviews<br/>ext_achievement_snapshots] --> STG[stg_reviews<br/>stg_achievement_snapshot] --> INT[review_boss_mention<br/>boss_mentions_daily<br/>boss_funnel_daily] --> PROD[boss_rage_ranking]
            RUNS[ingestion_runs]
        end
    end

    SB -->|HTTPS tar.gz| S1
    R --> S2
    S1 & S2 -->|upload from memory| GCS
    GCS -.read by.-> EXT
    S1 & S2 --> RUNS
    SEED[seeds/*.csv] --> S3
    S3 --> STG & INT & PROD
    S4 -.checks.-> BQ
    K -.runs.-> P
    K --- PG
    V -.mounted read-only.-> P
    PROD --> U[Guide writer:<br/>BigQuery console]
```

## Components and why we chose them

| Component | Tool | Why |
|---|---|---|
| Infrastructure | **Terraform** (`infra/terraform/`) | Bucket, dataset, external tables and run log are code, so a reviewer gets the same setup in their own project with `terraform apply`, and `terraform destroy` removes it all |
| Achievement snapshot | Python script on **GitHub Actions**, committing to the `snapshots` branch | Unchanged since v0.2. The history can't be backfilled, so this job must not depend on a laptop |
| Ingestion | `ingestion/snapshots_to_gcs.py`, `ingestion/reviews_to_gcs.py` | Each API response goes **from memory straight to GCS** (`upload_from_string`). No local file, as the brief requires |
| Lake | **GCS** bucket `<project>-rage-lake` | Untouched raw responses, newline-delimited JSON so BigQuery can read them directly. Lets us rebuild every table without calling Steam again |
| Lake → warehouse | BigQuery **external tables** over the bucket | No separate load step and no load state: BigQuery always sees exactly what is in the lake. Staging turns them into native tables |
| Warehouse and transformations | **BigQuery**, SQL in `sql/bigquery/`, run in file order by `transform/run.py` | Plain SQL next to the data; each statement is a `CREATE OR REPLACE TABLE`, which is atomic per table |
| Data quality | `sql/checks/*.sql`, run by `transform/checks.py` | Every check returns a failure count. One failing check fails the Kestra task, so a bad ranking is never published silently |
| Orchestration | **Kestra 2.0** in Docker Compose | Course tool, kept from v0.2. Its own state is in Postgres, which is now the only thing Postgres is used for |
| Secrets | Service account key file → Docker volume `rage-secrets` → mounted read-only at `/secrets/gcp-key.json` | Never in git or in the image. A named volume works on Windows, Mac and Linux; a host path does not (Kestra's Docker client can't parse `C:/…`) |

## Lake layout

| Path | Content | Written by | Rerun behaviour |
|---|---|---|---|
| `achievements/<YYYY-MM-DD>.json` | one snapshot day, one line of JSON | `snapshots_to_gcs` | same name per day, overwritten |
| `reviews/<run date>/run_<run id>/page_NNNNN.jsonl` | one API page, one review per line, all fields untouched | `reviews_to_gcs` | new objects per run; deduplicated in staging |

## Tables and grain

All tables live in the dataset `rage_index`.

| Table | One row per … | Built by | Partitioning / clustering |
|---|---|---|---|
| `ext_reviews` | review per fetched page (lake) | Terraform (external) | none (external) |
| `ext_achievement_snapshots` | snapshot day, whole API response (lake) | Terraform (external) | none (external) |
| `ingestion_runs` | ingestion run | the ingestion modules (append) | none: a few rows a day |
| `seed_boss_alias` | boss × alias | `transform.run` from the CSV | none: 23 rows |
| `seed_achievement_boss` | achievement | `transform.run` from the CSV | none: 42 rows |
| `stg_reviews` | English review, newest version | `01_stg_reviews.sql` | **month of `review_date`**, cluster `recommendationid` |
| `stg_achievement_snapshot` | snapshot day × achievement | `02_stg_achievement_snapshot.sql` | **day `snapshot_date`**, cluster `achievement_code` |
| `review_boss_mention` | review × boss mentioned (bridge) | `03_review_boss_mention.sql` | cluster `boss_key` |
| `boss_mentions_daily` | review date × boss | `04_boss_mentions_daily.sql` | **month of `review_date`**, cluster `boss_key` |
| `boss_funnel_daily` | snapshot day × boss | `05_boss_funnel_daily.sql` | **day `snapshot_date`**, cluster `boss_key` |
| `boss_rage_ranking` | boss (latest snapshot, all reviews) | `06_boss_rage_ranking.sql` | none: ~30 rows |

**Model:** `boss_rage_ranking` is the data product. Underneath it, the model has two facts with different grains and sources:
- `boss_mentions_daily` (from reviews), with its bridge `review_boss_mention`
- `boss_funnel_daily` (from achievements)

The boss dimension comes from the two seeds. `boss_key` is the conformed key that joins everything.

### Why these partitioning and clustering choices

- **`stg_reviews`, `boss_mentions_daily`: monthly partitions on the review date.** The analytical questions filter on when a review was written. Daily partitions would give ~1,800 partitions of ~300 rows each. That is far below the size where partitioning pays off (BigQuery's guidance is to prefer clustering when partitions would be small), and every new day would add a partition to the metadata. Monthly partitions are ~60 partitions of ~10k rows.
- **`stg_achievement_snapshot`, `boss_funnel_daily`: daily partitions on `snapshot_date`.** There is one snapshot per day, and the ranking reads only the latest day, so BigQuery scans a single partition.
- **Clustering on the join and group key:** `recommendationid` for the join from the bridge to reviews, `boss_key` wherever we group or filter by boss.
- **No partitioning** for tables with fewer than ~20k rows (seeds, bridge, ranking). It would only add metadata.

## The Rage-Quit Index

Defined in [`06_boss_rage_ranking.sql`](../sql/bigquery/06_boss_rage_ranking.sql):

| Signal | Source | Definition |
|---|---|---|
| `dropoff_pct` | achievements, latest day, main-path bosses only | `100 × (1 − unlock_pct(boss) / unlock_pct(previous main-path boss))`: of the players who beat the boss before, how many % did not beat this one |
| `negative_lift` | reviews | (share of negative reviews among reviews mentioning the boss) / (share of negative reviews overall). > 1 = mentioned more in negative reviews. Only for bosses with ≥ 30 mentions |

- Each signal becomes a percentile rank from 0 to 1 among the bosses that have it. `rage_index` is the average of the available scores.
- `signals_used` says whether the index rests on 1 or 2 signals. Optional bosses only have the review signal.
- **Why percentile ranks:** the two signals have different units and scales. Ranks make them comparable without arbitrary weights, and a single outlier (Malenia's 5,000+ mentions) can't dominate.
- **Why lift and not counts:** Malenia is mentioned by far the most (5,237 times), but her lift is only 1.07, the lowest of all ranked bosses. Counts would measure popularity, not rage.
- **Every lift is above 1:** reviews that mention any boss are more negative than the average review (6.0 % negative overall). So the lift ranks bosses against each other; a lift of 1.5 does not mean a boss is "liked".
- **One or two signals:** optional bosses only have the review signal, so a single extreme lift can put them on top (Loretta: lift 5.96 from 64 mentions). Filter on `is_main_path` or `signals_used = 2` to compare like with like.

### Result on the full data (2026-12-06)

| Rank | Boss | rage_index | Signals | dropoff_pct | negative_lift | Mentions | Median playtime (h) |
|---|---|---|---|---|---|---|---|
| 1 | Royal Knight Loretta | 1.000 | 1 | – | 5.96 | 64 | 97.9 |
| 2 | Valiant Gargoyles | 0.947 | 1 | – | 3.66 | 245 | 104.8 |
| 3 | Astel | 0.895 | 1 | – | 3.47 | 225 | 120.5 |
| 3 | Morgott | 0.895 | 2 | 23.7 | 2.92 | 471 | 123.8 |
| 5 | Commander Niall | 0.842 | 1 | – | 3.05 | 125 | 81.9 |
| 6 | Fire Giant | 0.768 | 2 | 9.3 | 2.91 | 1,123 | 88.1 |

- **On the main path, Morgott is the wall:** 23.7 % of the players who beat the boss before him never beat him.
- 20 of 32 bosses get an index. The other 12 have no main-path drop-off and fewer than 30 mentions.
- The numbers come from 579,285 English reviews and 59 snapshot days. 13,586 of the reviews mention a boss, for 17,928 mentions in total.

## Data-quality checks

| Check | Fails when |
|---|---|
| `01_reviews_not_empty` | `stg_reviews` is empty |
| `02_reviews_unique` | a review appears more than once in staging (dedup broken) |
| `03_reviews_fresh` | the newest review update is older than 3 days (ingestion stalled) |
| `04_snapshot_fresh` | the newest snapshot is older than 2 days (GitHub Actions job broken) |
| `05_snapshot_complete` | a day does not have exactly the 42 achievements of the seed map, or has unknown codes (Steam changed the achievement list) |
| `06_mentions_consistent` | the daily mentions don't add up to the bridge table |
| `07_ranking_valid` | duplicate boss, `rage_index` outside 0–1, or a main-path boss without a drop-off |

## Failure handling, reruns and backfills

| Situation | What happens |
|---|---|
| Steam rate limit (HTTP 429) | The loader waits 60 s and tries again, up to 10 times |
| Other HTTP or network errors | Back-off after 2, 4 and 8 s, then the task fails |
| Steam answers with HTML instead of JSON (endpoint retired, as on 2026-10-22) | Clear error message, the task fails |
| Task fails | Kestra retries it up to 3 times, 2 minutes apart, then the execution is `FAILED` and can be restarted from the failed task |
| Ingestion run crashes | Logged as `failed` in `ingestion_runs`. The high-water mark doesn't move, so the next run fetches the same range again. The pages already uploaded stay in the lake and are deduplicated in staging |
| Data-quality check fails | `quality_checks` fails and the execution is red. The tables of that run are already replaced, so the failure must be looked at before the ranking is used |
| Kestra was down for days | The schedule catches up missed days. `concurrency.limit: 1` queues the runs, so two runs never fetch the same reviews in parallel |
| Rerun of any step | Safe: snapshot objects are overwritten, review pages are deduplicated, every table is rebuilt with `CREATE OR REPLACE` |
| Backfill reviews | Kestra input `since` (or `--since`) |
| Missed schedule days | Kestra trigger backfill. Each run is incremental and catches up |
| Missed achievement snapshot | Lost for good, because Steam has no history. That's why it runs on GitHub Actions |

## Evolution v0.1 → v0.2 → v1.0

| Topic | v0.1 (pitch) | v0.2 (midterm) | v1.0 (final) | Why it changed |
|---|---|---|---|---|
| Raw landing | "raw files by source and date" | local JSON files + `jsonb` in Postgres `raw` | **GCS**, uploaded from memory | Brief: no local storage before the cloud upload |
| Warehouse | open | PostgreSQL `raw` → `staging` → `mart` | **BigQuery** `ext_*` → `stg_*` → marts | Course target platform; external tables replace the raw schema |
| Load state | open | upserts on natural keys, run log in Postgres | lake is append/overwrite, **dedup in staging**, run log in BigQuery | BigQuery has no cheap row upserts; dedup with `QUALIFY ROW_NUMBER()` is simpler |
| Resume a failed backfill | open | `--resume` from the saved cursor | rerun; pages are deduplicated | Updating a cursor in BigQuery after every page would mean thousands of DML statements. A rerun is simpler and still safe |
| Infrastructure | open | Docker Compose only | **Terraform** for the cloud, Compose for Kestra | Brief; reproducible in any GCP project |
| Achievement snapshot | in the orchestrator | **GitHub Actions** | unchanged | A missed snapshot is lost for good |
| Orchestrator | open | **Kestra**, 4 tasks | Kestra, 4 tasks incl. **data-quality checks** | Failed checks must stop the run visibly |
| Output | three tables | one product planned, `boss_mentions_daily` built | **`boss_rage_ranking`** + two daily facts | Feedback from the pitch: one data product |
| Matching | regex idea | Postgres `~*` with `\m…\M` | BigQuery `REGEXP_CONTAINS` with `\b…\b` | Same logic in the new engine |
| Secrets | open | Postgres password in `.env` | key file outside the repo, read-only Docker volume | No secret in git, the image or the flow |

## Open / next steps

- Run Kestra in the cloud (e.g. a small VM or Cloud Run) so the schedule doesn't depend on a laptop.
- Measure matching precision on a labelled sample and fix ambiguous aliases ("godfrey", "mohg", "astel").
- Switch the transform to incremental `MERGE` if the lake grows much larger, and add a lifecycle rule for old review pages.
- Use a narrower service account role set and workload identity instead of a key file.
