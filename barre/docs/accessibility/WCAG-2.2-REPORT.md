# WCAG 2.2 AA check — round 6 (SW-019)

Date: 29 November 2026. Build: branch `fix6/setup`, run against `next dev` with the
in-browser demo database (synthetic data only). This complements
[`../ACCESSIBILITY.md`](../ACCESSIBILITY.md), which covers the earlier screen-reader and
keyboard review.

## What was tested

| Check | How | Where |
| --- | --- | --- |
| Automated WCAG 2.0/2.1/2.2 A and AA rules (contrast, names, roles, ARIA, landmarks, `target-size`) | `scripts/a11y.mts` (axe-core in Chromium), tags `wcag2a wcag2aa wcag21a wcag21aa wcag22aa` | Every main route for the public, owner, admin, teacher (Classic and the dark Urban style), parent, student and platform roles, at 390px (phone, touch) and 1280px — 44 routes, 88 runs |
| Text resized to 200% (1.4.4) and reflow (1.4.10) | Root font size set to 200% at 390px and 1280px; page must not scroll sideways | Owner: Today, Timetable, Classes, People, Inbox, Billing, Settings, Safeguarding, Setup. Teacher: Today, Students, Messages. Parent: Home, Schedule, Payments, Family. Student: Today, Timetable. Platform: Schools |
| Focus not obscured (2.4.11, new in 2.2) | Tab through the first 60 stops of each page; a stop fails when none of its centre or corners is visible (covered by the sticky header, the phone tab bar or a register's action bar, or off screen) | Same routes, 390px and 1280px |
| Target size, minimum (2.5.8, new in 2.2) | axe `target-size`, plus a scan for controls under 24px outside running text at 200% text | Same routes |
| Dragging movements (2.5.7, new in 2.2) | Code review of every drag-and-drop | Timetable week grid, enrolment board, resource rows |
| Consistent help, redundant entry, accessible authentication (3.2.6, 3.3.7, 3.3.8) | Review | Help button is in the same place on every screen; the demo has no password; forms do not ask for the same thing twice in a flow |

The axe run is `BASE_URL=… npx tsx scripts/a11y.mts` (this round added the start page,
the administrator, student and platform routes to it). The 200%, focus and target checks
were a one-off Playwright script kept with the round's working files, not in the repository.

## Results

| Check | Before fixes | After fixes |
| --- | --- | --- |
| axe serious/critical | 4 nodes on 2 runs: the database start-up screen listed steps still to come in a faint grey (contrast 3.18:1) | 0 across 88 runs |
| 200% text, sideways scrolling | 0px on every route | 0px |
| Focus hidden (phone) | 28 stops on 8 routes: People, Settings, Safeguarding, Setup, teacher Students, parent Home and Family — rows scrolled into view stopped under the fixed tab bar | 0 |
| Focus hidden (desktop) | 1 stop (parent Home, a cancelled-class card under the sticky header) | 0 |
| Targets under 24px | Tick boxes drawn at 18–20px (Safeguarding, teacher "Just registers"); each sits in a label at least 44px tall, so they passed axe, but the box itself was small | All tick boxes and radios at least 24px |
| Dragging | Timetable week grid: a class could be moved by dragging; the same move was available by opening the class and choosing Move, but nothing said so. Enrolment board: a card menu already does the same as dragging | Week grid caption and hint now say "Open a class and choose Move, or drag it to another day" |

## Fixes, all in shared code

- `src/app/globals.css` — `scroll-padding-top` and `scroll-padding-bottom` on the page,
  so the browser scrolls a focused control clear of the sticky header, the phone tab bar
  and a register's action bar (2.4.11). Smaller bottom padding from 64rem up.
- `src/app/globals.css` — tick boxes and radios at least 24px (2.5.8).
- `src/components/app/database-gate.tsx` — start-up steps no longer told apart by a faint
  grey: steps to come use the normal secondary text colour and finished ones say "done"
  (1.4.3, and 1.4.1 not by colour alone).
- `src/components/app/week-grid.tsx` — the single-pointer alternative to dragging is now
  named in the table caption and the hint under the grid (2.5.7).
- New screens this round (school profile, getting-started checklist, simpler-mode
  disclosure, handover notes, import review and report, platform activation) were built
  with the shared components: chips with a radio or pressed state, labelled text areas with
  hints tied by `aria-describedby`, `aria-expanded` on "Show advanced settings", table
  captions and row headers on the platform figures, and status lines announced politely.

## Not covered by automated checks — needs testing with disabled people

Automated checks find perhaps a third of real problems. Before calling the product AA,
test with people who use these, on their own devices:

1. **Screen readers on phones** (VoiceOver on iPhone, TalkBack on Android): a parent paying
   an invoice and reporting an absence; a teacher taking a register one-handed, marking the
   rest and closing it; a teacher reading a cover handover and sending a note back.
2. **Switch access and voice control** (Voice Control, Voice Access): the register's mark
   buttons, the chips on the school profile, and moving a class on the timetable through
   its Move option.
3. **Screen magnification at 300–400%** on a laptop (ZoomText, Windows Magnifier): the
   timetable grid and the import review list, where context can be lost off screen.
4. **Cognitive load**: an owner of a small school setting up with simpler mode on — does
   "Show advanced settings" make sense, can they find billing runs when they need them,
   and is the getting-started checklist clear about what is next.
5. **Low vision and colour**: the dark Urban style and school brand colours chosen by
   owners — the brand picker checks contrast, but real schools' logos and photos are not
   checked.
6. **Keyboard-only office work** on a desktop: the import wizard from file choice to
   downloaded report, and the billing run, without a mouse.
7. **Time limits**: register windows and invitation links expire; check people who need
   more time are not caught out (2.2.1).

## Known limits

- The check runs against the demo database in the browser; the first page load shows a
  start-up screen, which is now part of the axe run.
- Focus checks stop after 60 Tab stops per page, so very long pages (all families, all
  invoices) were sampled, not exhausted.
- Dialogs and sheets were checked where they open on load (import wizard, register); each
  sheet's own focus trap was reviewed in earlier rounds and not re-tested here.
