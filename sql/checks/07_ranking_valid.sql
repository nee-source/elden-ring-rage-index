-- boss_rage_ranking: one row per boss, rage_index between 0 and 1,
-- and every main-path boss except the first has a drop-off
SELECT
    (SELECT COUNT(*) - COUNT(DISTINCT boss_key) FROM boss_rage_ranking)
  + (SELECT COUNTIF(rage_index < 0 OR rage_index > 1) FROM boss_rage_ranking)
  + (SELECT COUNT(*) FROM boss_funnel_daily
     WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM boss_funnel_daily)
       AND main_path_order > 1 AND dropoff_pct IS NULL) AS failures
