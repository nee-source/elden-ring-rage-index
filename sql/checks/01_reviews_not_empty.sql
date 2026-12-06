-- stg_reviews must not be empty (an empty lake or a broken filter)
SELECT IF(COUNT(*) = 0, 1, 0) AS failures FROM stg_reviews
