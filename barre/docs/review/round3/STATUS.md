# Expert panel review (November 2026): status of every recommendation

The panel's text is in `PANEL-REVIEW.txt` beside this file. It reviewed a compiled demo without the source, so
several items already existed; those were checked and extended rather than rebuilt. Migrations 0074–0086.
Full test suite: 923 tests pass.

Status words: **Done** (built and tested here) · **Ready** (built and tested here; only the live provider or hosting is
missing) · **Needs you** (a decision, an account or real people) · **Deferred** (the panel itself says wait).

## P0 · Production readiness

| ID | Recommendation | Status | What was done |
|---|---|---|---|
| SW-001 | Production authentication and server-side permissions | Ready · Needs you | Permissions are enforced in the database (row rules + checked functions). A new test calls every user-callable function with another school's ids for every role; 9 real holes found and closed (0077, 0085). `docs/security/SECURITY-MODEL.md` explains the model and lists what an independent tester should try. Production sign-in waits for the hosting decision. |
| SW-002 | Tenant isolation and sensitive data protection | Done | `tests/tenant-isolation.test.ts`: a second school's owner, admin, teacher, parent, student and a signed-out caller read none of the first school's rows in any table; writes refused. Teachers' private feedback notes (0084), class notes and handover notes (0083, 0086) are now unreadable by families. |
| SW-003 | Live payment processing and reconciliation | Ready · Needs you | Provider events recorded once by event id (`app.record_provider_event`), duplicate-payment protection with idempotency keys, reconciliation tests (partial refunds after discounts, cancelled-class credit, voids, aged debt). 3 money bugs fixed. Needs a Stripe account. |
| SW-004 | Reliable external communication delivery | Ready · Needs you | Delivery status per recipient and channel, bounces not retried, provider receipts recorded once, a Delivery tab to fix addresses and resend. Needs email/text providers. |
| SW-005 | Backup, recovery and data integrity | Ready · Needs you | Complete per-school export, tested restore (export → wipe → restore → identical counts and money checksums), `app.integrity_check`, `docs/operations/BACKUP-AND-RECOVERY.md`. Production backups depend on hosting. |
| SW-006 | Comprehensive functional regression testing | Done | 923 automated tests on real Postgres, including the panel's cross-feature cases (cancellation credits, refunds after discounts, imported balances, progression history, class moves, consent). Tests no longer depend on the day they run. |
| SW-007 | Safeguarding and data protection assurance | Needs you | DPIA draft updated for message delivery, minimised content and the isolation results; DECISION NEEDED markers kept. Needs specialist sign-off. |
| SW-008 | Offline synchronisation and conflict testing | Done (existing) | Covered by the existing offline register queue and its tests; the merged suite passes. Real-device testing recommended in the pilot. |

## P1 · Workflow refinement

| ID | Recommendation | Status | What was done |
|---|---|---|---|
| SW-009 | Connected student development loop | Done | "Now working on" for students and families: current goals, latest feedback, linked practice material, practice streak, next review. Goals link to skills and material; reflections link to goals; history kept after class changes. |
| SW-010 | Rapid teacher feedback workflow | Done | Register → "Feedback for this class": one class comment, then each present child with their current goal inline, chips, a personal line; drafts save themselves; "Feedback to finish" on the teacher's Today. |
| SW-011 | Consolidated owner action centre | Done | Today adds accounts overdue, payment exceptions, undelivered messages, children to check on; every item links to its fix and clears when done; location-limited admins see only their locations. |
| SW-012 | Consolidated family action centre | Done | One "To do" across children (payments explained, consents, invitations, costume sizes, re-enrolment, make-ups, missing emergency contact, medical check), split billing respected, upcoming costs line. |
| SW-013 | Guided school onboarding | Done | Size and offers asked at setup; getting-started checklist with percentage and next step; activation recorded for the platform. |
| SW-014 | Migration validation and reconciliation | Done | Import review (invalid rows with reasons, duplicates in file and against existing records, merge or skip), completion report, opening-balance reconciliation, CSV downloads. |
| SW-015 | Actionable student retention insights | Done | "Children to check on" with the reason in words; follow-up recorded with who and when; on Reports and Today; no predictions. |
| SW-016 | Term transition preview | Done | Preview before starting a term: places, capacity conflicts, room and teacher clashes, fee changes per family, unanswered re-enrolment, and what will not change. |
| SW-017 | Communication priority and delivery management | Done | Urgent / normal / for the summary; urgent class changes arrive at once on every allowed channel; private details stay in the app. |
| SW-018 | Payment exception management | Done | Payment exceptions on Billing and Today: declined cards, disputes, failed refunds, unmatched money, overpayments; match, refund, resolve with a note. |
| SW-019 | Comprehensive accessibility testing | Done · Needs you | axe on every role's routes at phone and desktop, 200% text, 24px targets, focus not hidden, non-drag alternative; `docs/accessibility/WCAG-2.2-REPORT.md`. Testing with disabled users still needed. |
| SW-020 | Role-specific usability testing | Needs you | Needs real owners, teachers, parents and students in the pilot. |

## P2 · Selected improvements

| ID | Recommendation | Status | What was done |
|---|---|---|---|
| SW-021 | Configurable family weekly summaries | Done | Weekly email on a chosen day, alongside the daily digest; in-app preview. |
| SW-022 | Personalised student development summaries | Done | Printable summary per student and per class (`/summary`). |
| SW-023 | Event readiness tracking | Done | "Ready?" tab per event; families see their own child's checklist. |
| SW-024 | Configurable competency framework templates | Done | Templates for Ballet, Tap, Jazz, Contemporary, Street/Commercial and Musical theatre; Light / Structured / Advanced tracking per class. |
| SW-025 | Trial student follow-up | Done | Office reminded N days after an attended trial; links to the teacher's trial feedback. |
| SW-026 | Teaching handover | Done | Private handover note and reply between the usual and cover teacher, on the register and Today. |
| SW-027 | Product adoption analytics | Done | Weekly counts per school from existing records, on the platform screen; no individual tracking. |
| SW-028 | School configuration simplification | Done | Simpler mode for small and growing schools: advanced tools behind "Show advanced settings"; settings map with plain descriptions. Billing runs stay visible. |

## P3 · Deferred (as the panel recommends)

SW-029 benchmarking, SW-030 more accounting integrations, SW-031 freelance teacher tools, SW-032 expanded
portfolios — wait for pilot evidence.

## Decisions and actions for the owner

1. Hosting and sign-in (R-001/R-002) — unlocks SW-001 and SW-005 in production.
2. Payment provider account (Stripe) — unlocks SW-003.
3. Email and text providers (R-003) — unlocks SW-004.
4. Data protection specialist review of the DPIA and retention drafts (SW-007).
5. A structured pilot with one or two schools for usability and accessibility testing (SW-019, SW-020).
