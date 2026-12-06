-- the newest review is at most 3 days old (Steam gets new reviews every hour)
SELECT IF(MAX(updated_at) < TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 3 DAY), 1, 0) AS failures
FROM stg_reviews
