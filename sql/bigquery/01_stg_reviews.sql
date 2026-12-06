-- ext_reviews (lake) -> stg_reviews
-- grain: one row per English review, newest version
--
-- A review is in the lake once for every run that fetched it, so we keep the
-- row with the highest timestamp_updated. Steam sometimes returns non-English
-- reviews despite languages=[english], so we filter again here.
-- Partitioned by month of the review date: questions filter on when a review
-- was written, and monthly partitions stay reasonably large (~10k rows each)
-- instead of ~1,800 tiny daily ones. Clustered by recommendationid, the join
-- key of review_boss_mention.
-- Full rebuild from the lake, so a rerun always gives the same table.

CREATE OR REPLACE TABLE stg_reviews
PARTITION BY DATE_TRUNC(review_date, MONTH)
CLUSTER BY recommendationid
AS
SELECT
    recommendationid,
    review,
    voted_up,
    TIMESTAMP_SECONDS(timestamp_created)       AS created_at,
    DATE(TIMESTAMP_SECONDS(timestamp_created)) AS review_date,   -- UTC
    TIMESTAMP_SECONDS(timestamp_updated)       AS updated_at,
    author.playtime_at_review                  AS playtime_at_review_min
FROM ext_reviews
WHERE language = 'english'
QUALIFY ROW_NUMBER() OVER (PARTITION BY recommendationid ORDER BY timestamp_updated DESC) = 1;
