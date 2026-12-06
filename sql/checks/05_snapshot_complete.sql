-- every snapshot day has exactly the achievements of our seed map (42), no unknown codes
SELECT COUNT(*) AS failures
FROM (
    SELECT s.snapshot_date
    FROM stg_achievement_snapshot AS s
    LEFT JOIN seed_achievement_boss AS b USING (achievement_code)
    GROUP BY s.snapshot_date
    HAVING COUNT(b.achievement_code) != (SELECT COUNT(*) FROM seed_achievement_boss)
        OR COUNT(*) != COUNT(b.achievement_code)
)
