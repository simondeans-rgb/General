-- ============================================================================
-- 0086 · A teacher's notes on a class stay with staff
-- ----------------------------------------------------------------------------
-- class_session.notes ("Notes on this class: you and the office only") sat on
-- a table families and students can read for their own classes' times, so a
-- parent could read them through the row rules (found while merging round 6;
-- the old handover_note column had the same problem and 0083 moved it out).
-- Both columns are now left out of the table's select grant, and staff read
-- the notes through app.session_notes, which answers only the office, the
-- class's teachers and the session's cover teacher.
-- ============================================================================

revoke select on class_session from authenticated;
grant select (id, studio_id, class_id, starts_at, ends_at, status, room_id, teacher_id, cancel_reason, register_closed_at, created_at, updated_at, deleted_at, original_starts_at, changed_at, changed_by) on class_session to authenticated;

create or replace function app.session_notes(p_session uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.notes
    from class_session cs
    left join staff_member sm on sm.id = cs.teacher_id and sm.deleted_at is null
   where cs.id = p_session and cs.deleted_at is null and not app.is_support_viewer(cs.studio_id)
     and (app.is_admin(cs.studio_id)
          or cs.class_id in (select app.teacher_class_ids())
          or sm.user_id = auth.uid());
$$;
revoke all on function app.session_notes(uuid) from public;
grant execute on function app.session_notes(uuid) to authenticated;
