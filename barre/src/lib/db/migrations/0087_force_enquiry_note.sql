-- ============================================================================
-- 0087 · enquiry_note: row security forced, like every other table
-- ----------------------------------------------------------------------------
-- Row security was enabled on enquiry_note (the reception call log, 0050) but
-- not forced, so it did not also bind the table's owner. Found while loading
-- the schema into a Supabase-like database for hosting.
-- ============================================================================
alter table enquiry_note force row level security;
