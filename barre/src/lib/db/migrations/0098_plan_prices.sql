-- ============================================================================
-- 0098  New plan prices: Starter £39, Studio £79, Academy £139 a month.
--
-- Only rows still at the original prices change, so a price Swayvo has set
-- by hand in the platform console is left alone. Stripe prices are found by
-- lookup key (swayvo_<code>_<pence>_gbp_month), so new subscriptions pick
-- up the new amount; existing subscriptions keep theirs until moved.
-- ============================================================================

update plan set price_minor = 3900,  updated_at = now() where code = 'starter' and price_minor = 4900;
update plan set price_minor = 7900,  updated_at = now() where code = 'studio'  and price_minor = 9900;
update plan set price_minor = 13900, updated_at = now() where code = 'academy' and price_minor = 17900;
