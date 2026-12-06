-- the daily mentions add up to the bridge table (no rows lost in the aggregation)
SELECT ABS((SELECT COALESCE(SUM(mentions), 0) FROM boss_mentions_daily)
         - (SELECT COUNT(*) FROM review_boss_mention)) AS failures
