-- ============================================================================
-- 0084 · A teacher's private note stays private
-- ----------------------------------------------------------------------------
-- feedback_note.private_note is for staff only and is never shared, but row
-- rules let a family or student select a shared note's whole row, so the
-- column itself was readable. Reading it is now refused for every signed-in
-- user: the column is left out of the table's select grant. Nothing in the
-- app reads it back (the composer only writes it); the database's own
-- functions (export, retention) still can.
-- ============================================================================

revoke select on feedback_note from authenticated;
grant select (id, studio_id, student_id, class_id, session_id, author_id, headline, going_well, work_on, shared_at, share_with_student, share_with_guardian, created_at, updated_at, deleted_at, going_well_chips, work_on_chips, note, work_on_note, edited_at, work_on_resource_id, class_comment) on feedback_note to authenticated;
