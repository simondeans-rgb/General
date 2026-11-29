-- ============================================================================
-- 0085 · The scheduled tick runs round 6's jobs
-- ----------------------------------------------------------------------------
-- As in 0072, plus: feedback reminders at each class's tracking pace
-- (app.tick_develop, 0078), and trial follow-ups and weekly family summaries
-- (app.tick_actions, 0080/0081), and setup milestones (app.tick_setup, 0082). Each school's jobs are isolated so one
-- failing never stops the rest.
-- ============================================================================

create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0; ret int := 0; regs int := 0; exams int := 0; fb int := 0; acts int := 0; setup int := 0;
begin
  holds := app.expire_held_drop_ins();
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
    -- Waiting-list offers past their expiry go to the next family (UR-19).
    begin
      n := app.expire_waitlist_offers(s.id);
      offers := offers + coalesce(n, 0);
    exception when others then null;   -- one school's data must not stop the rest
    end;
    -- Planned class moves whose day has come (UR-52).
    begin
      moves := moves + coalesce(app.complete_class_moves(s.id), 0);
    exception when others then null;
    end;
    due := due + coalesce(app.notify_invoices_due(s.id), 0);
    -- Monthly retention preview, and the opt-in automatic apply.
    begin
      if app.retention_tick(s.id) is not null then ret := ret + 1; end if;
    exception when others then null;
    end;
    -- Registers left incomplete: the teacher, then the office (0070).
    begin
      regs := regs + coalesce(app.register_reminders(s.id), 0);
    exception when others then null;
    end;
    -- Exam fees unpaid 24 hours before the exam: the family and the office (0072).
    begin
      exams := exams + coalesce(app.exam_fee_reminders(s.id), 0);
    exception when others then null;
    end;
    -- Feedback reminders at each class's pace (0078).
    begin
      fb := fb + coalesce(app.tick_develop(s.id), 0);
    exception when others then null;
    end;
    -- Trial follow-ups and weekly family summaries (0080/0081).
    begin
      acts := acts + coalesce(app.tick_actions(s.id), 0);
    exception when others then null;
    end;
    -- Setup milestones for the getting-started checklist (0082).
    begin
      setup := setup + coalesce(app.tick_setup(s.id), 0);
    exception when others then null;
    end;
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'retention', ret,
                            'register_reminders', regs, 'exam_fee_reminders', exams, 'feedback_reminders', fb, 'actions', acts, 'setup', setup, 'at', now());
end $$;

-- Whether a child is on a session's register is only asked by the feedback
-- functions (0049, 0078), which run as the database. Signed-in users could
-- call it with any ids and learn whether a child of another school was
-- booked into a class (found by the isolation test, SW-001).
revoke execute on function app.session_has_student(uuid, uuid) from public, anon, authenticated;
