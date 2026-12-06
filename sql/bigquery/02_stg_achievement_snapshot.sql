-- ext_achievement_snapshots (lake) -> stg_achievement_snapshot
-- grain: one row per snapshot day x achievement
--
-- One lake file per day (overwritten on re-upload), unnested into one row per
-- achievement. Steam sends the percentage as text ("74.9"), cast here.
-- Partitioned by snapshot day: the ranking reads only the latest day.

CREATE OR REPLACE TABLE stg_achievement_snapshot
PARTITION BY snapshot_date
CLUSTER BY achievement_code
AS
SELECT
    s.snapshot_date,
    a.name                     AS achievement_code,
    CAST(a.percent AS NUMERIC) AS unlock_pct
FROM ext_achievement_snapshots AS s,
     UNNEST(s.response.achievementpercentages.achievements) AS a;
