-- stg_achievement_snapshot + seed_achievement_boss -> boss_funnel_daily
-- grain: one row per snapshot day x boss (bosses with a Steam achievement)
--
-- dropoff_pct, main-path bosses only: of the players who beat the previous
-- main-path boss, how many % have not beaten this one.
--   dropoff_pct = 100 * (1 - unlock_pct(boss) / unlock_pct(previous main-path boss))
-- The first main-path boss (Margit) and optional bosses have no drop-off.

CREATE OR REPLACE TABLE boss_funnel_daily
PARTITION BY snapshot_date
CLUSTER BY boss_key
AS
SELECT
    s.snapshot_date,
    b.boss_key,
    b.display_name,
    b.main_path_order,
    s.unlock_pct,
    IF(b.main_path_order IS NULL, NULL,
       ROUND(100 * (1 - s.unlock_pct / LAG(s.unlock_pct) OVER (
           PARTITION BY s.snapshot_date, b.main_path_order IS NULL
           ORDER BY b.main_path_order)), 1)) AS dropoff_pct
FROM stg_achievement_snapshot AS s
JOIN seed_achievement_boss AS b USING (achievement_code)
WHERE b.is_boss;
