-- the newest achievement snapshot is at most 2 days old (GitHub Actions runs daily)
SELECT IF(MAX(snapshot_date) < DATE_SUB(CURRENT_DATE('Europe/Zurich'), INTERVAL 2 DAY), 1, 0) AS failures
FROM stg_achievement_snapshot
