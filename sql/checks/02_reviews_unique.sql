-- one row per review in stg_reviews (the deduplication worked)
SELECT COUNT(*) - COUNT(DISTINCT recommendationid) AS failures FROM stg_reviews
