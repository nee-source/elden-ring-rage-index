# Elden Ring Boss Rage-Quit Index

> DENG HS26 — End-to-End Batch Data Pipeline · Team 14 · Status: **Milestone 3 (final, Architecture v1.0)**

Which Elden Ring boss makes players give up? This project combines two public Steam sources:

- **What players do:** the global achievement unlock rate for each boss
- **What players say:** Steam reviews that mention a boss

Together they give each boss a *Rage-Quit Index*, published as one BigQuery table: `boss_rage_ranking`.

## Use case

| | |
|---|---|
| **Stakeholder** | An Elden Ring guide writer or YouTuber who has to decide which boss guide to make next |
| **Questions** | 1. At which boss do the most players stop progressing? <br> 2. Which bosses show up more often in *negative* reviews? <br> 3. How many hours into the game does that happen? |
| **Data product** | One ranked table, `boss_rage_ranking` (one row per boss), built from two daily intermediate tables (see [docs/use-case.md](docs/use-case.md)) |

## Data sources

| Source | What | Access | Load pattern |
|---|---|---|---|
| Steam reviews API | ~573k English user reviews: text, thumbs up/down, playtime at review | public JSON, no key, cursor pagination | historical backfill, then daily incremental (high-water mark) |
| Steam global achievement % | unlock rate for 42 achievements, 30 of them boss kills | public JSON, no key | daily snapshot on GitHub Actions (the API only returns the current value) |

Plus two small hand-made seed tables in `seeds/`, versioned in git:
- `achievement_boss_map.csv`: achievement code → boss
- `boss_aliases.csv`: boss → the names players use in reviews

Details (schema, volume, quality risks): [docs/dataset.md](docs/dataset.md)

## Architecture v1.0

```mermaid
flowchart LR
    A[Steam achievement %] --> GA[GitHub Actions<br/>daily snapshot]
    GA --> SB[(snapshots branch)]
    R[Steam reviews API]
    K{{Kestra in Docker Compose<br/>daily 14:00, retries,<br/>reruns, backfill}} -.runs.-> P
    subgraph P[rage-pipeline image, one container per task]
        S1[snapshots_to_gcs] --> S2[reviews_to_gcs] --> S3[transform] --> S4[quality_checks]
    end
    SB -->|HTTPS| S1
    R --> S2
    S1 & S2 -->|from memory, no local files| GCS[(GCS lake<br/>rage-index-rage-lake)]
    GCS -->|external tables| BQ[(BigQuery rage_index:<br/>staging → marts →<br/>boss_rage_ranking)]
    S3 & S4 --> BQ
    SEED[seeds/*.csv] --> S3
    TF[Terraform] -.creates.-> GCS & BQ
    BQ --> U[Guide writer:<br/>BigQuery console / SQL]
```

- Terraform creates the bucket, the dataset, the two external tables over the lake and the run log.
- The ingestion modules stream every API response straight from memory to GCS. Nothing is stored locally before the upload.
- BigQuery reads the lake through external tables. SQL in [`sql/bigquery/`](sql/bigquery/) builds partitioned and clustered staging and mart tables, and [`sql/checks/`](sql/checks/) checks them.
- Kestra (locally in Docker Compose) runs the four steps every day.

Full description, the grain of every table, partitioning, failure handling, and how the design evolved from v0.1 and v0.2: **[docs/architecture-v1.0.md](docs/architecture-v1.0.md)**. Earlier versions: [v0.2 (midterm, local PostgreSQL)](docs/architecture-v0.2.md), [v0.1 (pitch)](docs/architecture-v0.1.md).

## Repository structure

```
.
├── docs/                 # dataset, use case, architecture v0.1 / v0.2 / v1.0, plan, ADRs
├── infra/terraform/      # GCS bucket, BigQuery dataset, external tables, run log
├── ingestion/            # snapshots_to_gcs, reviews_to_gcs, snapshot_achievements (GitHub Actions)
├── sql/bigquery/         # staging + mart SQL, run in file order
├── sql/checks/           # data-quality checks (each returns a failure count)
├── sql/init/             # creates Kestra's own database in Postgres
├── transform/            # run.py (seeds + sql/bigquery), checks.py (sql/checks)
├── orchestration/flows/  # Kestra flow (daily pipeline)
├── seeds/                # hand-maintained mapping tables
├── Dockerfile            # pipeline image
├── docker-compose.yml    # Kestra + its Postgres + the pipeline image on network rage-net
├── .github/workflows/    # daily achievement snapshot
└── .env.example          # environment variables (no real secrets)
```

## Milestones

| Milestone | Date | Status |
|---|---|---|
| 1. Pitch, Architecture v0.1 | 01.10.2026 | done |
| 2. Midterm: local pipeline (Docker, PostgreSQL, Kestra) | 22.10.2026 | done: tag `v0.2-midterm` |
| 3. Final: cloud pipeline (Terraform, GCS, BigQuery, modeling, DQ) | 10.12.2026 | this version: tag `v1.0-final` |

Plan and backlog: [docs/project-plan.md](docs/project-plan.md)

## Setup and run

You need:
- **Docker Desktop** (or Docker Engine + Compose v2)
- **Terraform** ≥ 1.6 (`winget install Hashicorp.Terraform`, `brew install terraform`, or [download](https://developer.hashicorp.com/terraform/install))
- A **Google Cloud project with billing enabled**. The pipeline costs a few cents (one full scan of ~600 MB of JSON per run).

No Steam API key and no local Python are needed.

### 1. Google Cloud project and service account (once, in the browser)

1. In the [Cloud Console](https://console.cloud.google.com), create a project (or pick one) and note its **Project ID**. Make sure billing is linked.
2. Under **APIs & Services → Library**, enable the **BigQuery API** and the **Cloud Storage API**.
3. Under **IAM & Admin → Service Accounts → Create service account**, create e.g. `rage-pipeline` with the roles **Storage Admin**, **BigQuery Admin** and **BigQuery Job User**.
4. Open the account, go to **Keys → Add key → Create new key → JSON**. Save the downloaded file **outside this repository**, e.g. `C:/Users/you/.gcp/rage-sa.json` or `~/.gcp/rage-sa.json`. Never commit it.

### 2. Configure

```bash
git clone https://github.com/nee-source/elden-ring-rage-index.git
cd elden-ring-rage-index
git checkout v1.0-final
cp .env.example .env
cp infra/terraform/terraform.tfvars.example infra/terraform/terraform.tfvars
```

Fill in both files (both are gitignored):

| File | Set |
|---|---|
| `infra/terraform/terraform.tfvars` | `project_id`, `credentials_file` (full path to the key, forward slashes) |
| `.env` | `GCP_PROJECT` (your project id), `GCS_BUCKET` = `<project id>-rage-lake`, `GCP_KEY_FILE` (same key path) |

If port 5432 or 8090 is already in use on your machine, change `POSTGRES_PORT` or `KESTRA_PORT` in `.env`.

### 3. Create the cloud resources with Terraform

```bash
cd infra/terraform
terraform init
terraform apply          # type "yes"; creates 5 resources
cd ../..
```

This creates, in `europe-west6` (Zurich):

| Resource | Name |
|---|---|
| GCS bucket (the lake) | `<project id>-rage-lake` |
| BigQuery dataset | `rage_index` |
| External table over `gs://…/reviews/*` | `rage_index.ext_reviews` |
| External table over `gs://…/achievements/*` | `rage_index.ext_achievement_snapshots` |
| Run log | `rage_index.ingestion_runs` |

`terraform output` prints the bucket name. All other tables are created by the pipeline.

### 4. Start Kestra and build the pipeline image

```bash
docker compose up -d                 # postgres (Kestra's state), key-init, kestra
docker compose build pipeline        # the image Kestra runs for every task
docker compose ps                    # rage-postgres "healthy", rage-kestra "Up"
```

`key-init` copies your key file into the Docker volume `rage-secrets` and exits. The task containers read the key from there, because Kestra starts them through the Docker API, which can't mount Windows paths. Kestra needs about 30 s before its UI answers.

### 5. Run the pipeline in Kestra

1. Open http://localhost:8090 and log in with `KESTRA_USER` / `KESTRA_PASSWORD` from `.env`.
2. Go to **Flows → rage → daily_pipeline** and click **Execute**.
   - For a quick first run (~2 min), set **since** to a date about 7 days ago, e.g. `2026-12-03`. That loads a few hundred reviews.
   - If you leave `since` empty on an empty lake, the first run is the **full backfill**: ~573k reviews in about 3 hours, because of Steam's rate limit.
3. Wait until all four tasks are green:

| Task | What it does |
|---|---|
| `snapshots_to_gcs` | streams the daily achievement files from the `snapshots` branch to `gs://<bucket>/achievements/<date>.json` |
| `reviews_to_gcs` | Steam reviews → `gs://<bucket>/reviews/<date>/run_<id>/page_NNNNN.jsonl` (incremental, high-water mark) |
| `transform` | loads the seeds, then runs [`sql/bigquery/`](sql/bigquery/) in order: staging → marts → `boss_rage_ranking` |
| `quality_checks` | runs [`sql/checks/`](sql/checks/); the task fails if any check fails |

### 6. Verify

Run these in the BigQuery console (replace `your-project`), or with `bq query --use_legacy_sql=false "…"`:

```sql
-- 1. the data product
SELECT rank, display_name, rage_index, dropoff_pct, negative_lift, mentions_total, median_playtime_h
FROM `your-project.rage_index.boss_rage_ranking` WHERE rank IS NOT NULL ORDER BY rank LIMIT 10;

-- 2. the run log: one row per ingestion run
SELECT run_id, source, status, files_written, rows_fetched, gcs_prefix
FROM `your-project.rage_index.ingestion_runs` ORDER BY started_at DESC LIMIT 5;

-- 3. lake vs staging: staging has one row per review, the lake may hold a review several times
SELECT (SELECT COUNT(*) FROM `your-project.rage_index.ext_reviews`) AS lake_rows,
       (SELECT COUNT(*) FROM `your-project.rage_index.stg_reviews`) AS staging_reviews;

-- 4. one snapshot per day with 42 achievements each
SELECT snapshot_date, COUNT(*) AS achievements
FROM `your-project.rage_index.stg_achievement_snapshot` GROUP BY 1 ORDER BY 1 DESC LIMIT 5;
```

You should see:
1. Up to 32 bosses with a rank. Bosses with too few mentions and no drop-off have no index (see [the definition](docs/architecture-v1.0.md#the-rage-quit-index)).
2. The latest `reviews` run with `success`, and one `achievements` run per execution.
3. `staging_reviews` ≤ `lake_rows`.
4. 42 achievements for every snapshot day since 2026-10-08 (2026-12-02 is missing, see [Known limitations](#known-limitations)).

In the bucket (Cloud Console → Cloud Storage) you see `achievements/` with one file per day and `reviews/<date>/run_<id>/` with one file per page.

**Idempotency check:** execute the flow again without `since`. `reviews_to_gcs` fetches 1–2 pages, and all table counts stay the same apart from reviews written in the meantime.

### 7. Schedule, retries, reruns and backfills

- **Schedule:** the trigger `daily` runs the flow every day at 14:00 Europe/Zurich, while the stack is up. The GitHub Actions snapshot is scheduled for 05:17 UTC, but GitHub often starts it hours late, so 14:00 leaves room.
- **Retries:** every task retries up to 3 times, 2 minutes apart. `reviews_to_gcs` has a 6 h timeout for the full backfill. Steam's rate limit is handled inside the loader (it waits 60 s on HTTP 429).
- **Reruns:** every step is idempotent:
  - Snapshot files have one fixed object name per day and are overwritten.
  - Review pages are new objects per run. `stg_reviews` keeps only the newest version of each review, so overlapping runs never create duplicates (check `02_reviews_unique`).
  - The transform rebuilds every table with `CREATE OR REPLACE TABLE`.
  
  So a failed execution can be restarted from the failed task (**Executions → Restart**), or the whole flow can be run again.
- **Backfill:**
  - **Reviews:** set the input `since`. Everything updated since then is fetched again.
  - **Missed schedule dates:** **Triggers → daily → Backfill**. Each run is incremental and catches up.
  - **Achievement history** can't be backfilled: Steam only returns today's values. That's why the snapshot runs on GitHub Actions and not on a laptop.
- **One run at a time:** `concurrency.limit: 1` queues a second execution until the first is done. After the stack was down, the trigger catches up the missed days, and each catch-up run is incremental.
- **Failure handling:** a run that crashes is logged as `failed` in `ingestion_runs` and does not move the high-water mark, so the next run fetches the same range again. A failed data-quality check fails the Kestra execution.

**Edit a flow:** change the file in `orchestration/flows/`, then run `docker compose restart kestra`.

### Run single steps without Kestra

```bash
docker compose run --rm pipeline                                               # all four steps in order
docker compose run --rm pipeline python -m ingestion.reviews_to_gcs --max-pages 3   # quick test, does not move the mark
docker compose run --rm pipeline python -m ingestion.reviews_to_gcs --since 2026-12-01
docker compose run --rm pipeline python -m transform.run
docker compose run --rm pipeline python -m transform.checks
```

### Tear down

```bash
docker compose down -v                       # stops Kestra, deletes its state and the rage-secrets volume
cd infra/terraform && terraform destroy      # deletes the bucket (with its files) and the dataset (with its tables)
```

## Daily achievement snapshots (GitHub Actions)

Steam only provides the *current* achievement percentages, so a missed day can never be recovered. This one job therefore doesn't depend on anyone's laptop. It runs every day on GitHub Actions ([`.github/workflows/snapshot-achievements.yml`](.github/workflows/snapshot-achievements.yml)) and commits the result to the **`snapshots`** branch as `achievements/<YYYY-MM-DD>/achievements.json`. The repo is public, so `snapshots_to_gcs` downloads that branch over HTTPS with no login.

## Known limitations

- **No history from the source:** Steam only provides today's achievement percentages. Our history starts on 2026-10-08 and can't be backfilled.
- **GitHub Actions is unreliable on timing:** scheduled runs start up to 18 h late. One day (2026-12-02) has no snapshot: the run for 01.12 started at 23:56 UTC and none ran for 02.12. Late snapshots are picked up by the next daily Kestra run. The freshness check tolerates a 2-day gap.
- **Orchestrator runs locally:** Kestra runs in Docker Compose on a laptop, so the daily trigger only fires while the stack is up. Missed days are caught up with a trigger backfill. The achievement snapshot doesn't depend on this, because it runs on GitHub Actions.
- **Full backfill is slow:** ~3 h because of Steam's undocumented rate limit. For a quick check, use the `since` input.
- **Full rebuild per run:** the transform reads the whole lake every day (~600 MB, a few cents). Fine at this size; an incremental `MERGE` would be the next step if the lake grew a lot.
- **Lake grows with every backfill:** a full backfill adds another ~600 MB of review pages. Staging deduplicates, but old pages are not deleted. Our own lake holds the full backfill twice (1.16M rows for 579k reviews): when Kestra first started, its catch-up of missed schedule days ran in parallel with our manual backfill. Since then the flow allows only one execution at a time. A bucket lifecycle rule could remove old pages.
- **English only:** we only analyse English reviews.
- **Name matching:** boss mentions are found by matching names and nicknames from our seed table. Expect some false positives (e.g. the spell *Meteorite of Astel*) and misses. Ambiguous aliases ("godfrey", "mohg") count for one boss only. Precision was not measured on a labelled sample.
- **Ranking mixes one- and two-signal bosses:** optional bosses only have the review signal, so a single high lift from few mentions can top the list (Loretta, 64 mentions). Filter on `signals_used = 2` for main-path bosses only.
- **Not true churn:** achievement % is a share of *all owners*, including people who never really played. Drop-offs compare bosses to each other; they don't measure how many players quit overall.
- **Deleted reviews** stay in the lake and in staging. Incremental loads can't see deletions.
- **Key handling:** the service account key is a JSON file on the developer's machine, copied into a local Docker volume. It has broad roles (Admin) for simplicity. In production we would use workload identity or a secret manager and narrower roles.
- **External API changes:** Valve retired the old Steam reviews endpoint on 2026-10-22. The loader now fails with a clear message if Steam answers with HTML instead of JSON. See [docs/dataset.md](docs/dataset.md).

## Team

Team 14: Elena Arganova and Leonardo Cesconi.

| | Main responsibility |
|---|---|
| Elena Arganova | review ingestion (pagination, incremental loads), boss matching, orchestration |
| Leonardo Cesconi | achievement snapshots, Docker, Terraform + BigQuery |

We build the transformations and the rage index together. We both review each other's work and can explain the whole pipeline.

## Data & terms

The pipeline reads public Steam endpoints only, at a low request rate. Raw data is not redistributed in this repository.
Elden Ring is © FromSoftware / Bandai Namco. This is a non-commercial university project.
