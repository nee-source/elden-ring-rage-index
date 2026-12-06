-- stg_reviews x seed_boss_alias -> review_boss_mention
-- grain: one row per review x boss mentioned in it (bridge table)
--
-- A review mentions a boss when one of the boss's aliases appears as a whole
-- word (\b = word boundary), case-insensitive (we lower-case the review; the
-- aliases are stored lower-case). "malenia" matches "Malenia's", but "mohg"
-- does not match "mohgwyn". Several aliases of the same boss count once (DISTINCT).
-- Clustered by boss_key, because every query on it groups or filters by boss.

CREATE OR REPLACE TABLE review_boss_mention
CLUSTER BY boss_key
AS
SELECT DISTINCT
    r.recommendationid,
    a.boss_key
FROM stg_reviews AS r
CROSS JOIN seed_boss_alias AS a
WHERE REGEXP_CONTAINS(LOWER(r.review), CONCAT(r'\b', a.alias, r'\b'));
