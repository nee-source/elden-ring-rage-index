-- boss_funnel_daily + review_boss_mention + stg_reviews -> boss_rage_ranking
-- grain: one row per boss (state on the latest snapshot day, all reviews so far)
-- THE data product for the guide writer.
--
-- Two signals, each turned into a percentile rank from 0 to 1 among the bosses
-- that have it:
--   dropoff_pct    from achievements, main-path bosses only (see boss_funnel_daily)
--   negative_lift  from reviews: share of negative reviews among those mentioning
--                  the boss / share of negative reviews overall. Only for bosses
--                  with at least 30 mentions, so tiny samples don't top the list.
-- rage_index = average of the scores the boss has. Optional bosses have no
-- drop-off, so their index uses the review signal only (signals = 1).
-- No partitioning: about 30 rows, rebuilt in full every run.

CREATE OR REPLACE TABLE boss_rage_ranking AS
WITH bosses AS (   -- every boss we know: from the achievement map and the aliases
    SELECT boss_key, display_name, main_path_order
    FROM seed_achievement_boss
    WHERE is_boss
    UNION ALL
    SELECT DISTINCT boss_key, boss_key, NULL
    FROM seed_boss_alias
    WHERE boss_key NOT IN (SELECT boss_key FROM seed_achievement_boss WHERE is_boss)
),
latest_funnel AS (
    SELECT boss_key, snapshot_date, unlock_pct, dropoff_pct
    FROM boss_funnel_daily
    WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM boss_funnel_daily)
),
mentions AS (
    SELECT
        m.boss_key,
        COUNT(*)                AS mentions_total,
        COUNTIF(NOT r.voted_up) AS negative_mentions,
        ROUND(APPROX_QUANTILES(r.playtime_at_review_min, 2)[OFFSET(1)] / 60, 1) AS median_playtime_h
    FROM review_boss_mention AS m
    JOIN stg_reviews AS r USING (recommendationid)
    GROUP BY m.boss_key
),
overall AS (
    SELECT COUNTIF(NOT voted_up) / COUNT(*) AS negative_share FROM stg_reviews
),
signals AS (
    SELECT
        b.boss_key,
        b.display_name,
        b.main_path_order IS NOT NULL AS is_main_path,
        f.snapshot_date,
        f.unlock_pct,
        f.dropoff_pct,
        COALESCE(m.mentions_total, 0)    AS mentions_total,
        COALESCE(m.negative_mentions, 0) AS negative_mentions,
        IF(m.mentions_total >= 30,
           ROUND(m.negative_mentions / m.mentions_total / o.negative_share, 2),
           NULL) AS negative_lift,
        m.median_playtime_h
    FROM bosses AS b
    LEFT JOIN latest_funnel AS f USING (boss_key)
    LEFT JOIN mentions AS m USING (boss_key)
    CROSS JOIN overall AS o
),
scored AS (
    SELECT
        *,
        IF(dropoff_pct IS NULL, NULL,
           PERCENT_RANK() OVER (PARTITION BY dropoff_pct IS NULL ORDER BY dropoff_pct))     AS dropoff_score,
        IF(negative_lift IS NULL, NULL,
           PERCENT_RANK() OVER (PARTITION BY negative_lift IS NULL ORDER BY negative_lift)) AS lift_score
    FROM signals
),
indexed AS (
    SELECT
        *,
        IF(dropoff_score IS NULL, 0, 1) + IF(lift_score IS NULL, 0, 1) AS signals_used,
        ROUND(SAFE_DIVIDE(COALESCE(dropoff_score, 0) + COALESCE(lift_score, 0),
                          IF(dropoff_score IS NULL, 0, 1) + IF(lift_score IS NULL, 0, 1)), 3) AS rage_index
    FROM scored
)
SELECT
    IF(rage_index IS NULL, NULL, RANK() OVER (ORDER BY rage_index DESC)) AS rank,
    boss_key,
    display_name,
    is_main_path,
    rage_index,
    signals_used,
    dropoff_pct,
    negative_lift,
    mentions_total,
    negative_mentions,
    median_playtime_h,
    unlock_pct,
    snapshot_date
FROM indexed;
