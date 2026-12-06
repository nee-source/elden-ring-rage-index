-- review_boss_mention + stg_reviews -> boss_mentions_daily
-- grain: one row per review date x boss
-- review_date = the day the review was written (UTC)
-- Median playtime uses APPROX_QUANTILES: BigQuery has no exact median
-- aggregate. For the small groups per day and boss it is exact in practice.

CREATE OR REPLACE TABLE boss_mentions_daily
PARTITION BY DATE_TRUNC(review_date, MONTH)
CLUSTER BY boss_key
AS
SELECT
    r.review_date,
    m.boss_key,
    COUNT(*)                AS mentions,
    COUNTIF(NOT r.voted_up) AS negative_mentions,
    ROUND(APPROX_QUANTILES(r.playtime_at_review_min, 2)[OFFSET(1)] / 60, 1) AS median_playtime_h
FROM review_boss_mention AS m
JOIN stg_reviews AS r USING (recommendationid)
GROUP BY r.review_date, m.boss_key;
