# Backup and recovery

How Swayvo keeps every school's data recoverable, how to bring one school
back, and how to prove it works (expert panel SW-005). The database pieces
are in migration `0075_backup_integrity.sql`; the tests are
`tests/backup-restore.test.ts`.

The browser demo keeps its data only in the viewer's own browser, so none of
this applies to it beyond the owner's export. Everything below is for a
hosted deployment on managed Postgres (decision R-002: UK or EEA region).

## 1. What is backed up

| Layer | What it holds | How it is protected |
|---|---|---|
| **The whole database** | Every school, every table, the platform's own tables (plans, Swayvo staff, sign-ups) | The hosting provider's **point-in-time recovery** (PITR): continuous write-ahead-log archiving on top of daily base backups |
| **Each school, on its own** | Every row the school has: every table with a `studio_id`, the `studio` row, the tables that hang off them without a `studio_id` of their own (message reads, session credits, routine dancers, invoice notices…), the people those rows name (`user_account`) and the school's plan | A **nightly logical export** per school: `app.school_export(studio)` as JSON, one file per school |
| **Files** (logos, photos, videos, resources) | Bytes in the private storage bucket; the database holds only their paths | The storage provider's versioning/replication. A school export lists the paths, not the bytes |
| **Sign-in identities** | The auth provider's user records (e-mail, password hash, MFA) | The auth provider's own backups. Swayvo's `user_account` rows are in the export; an identity with the same id is needed for that person to sign in |

Which tables belong to a school is not a hand-kept list: `app.school_tables()`
reads the catalogue, so a table a later migration adds is backed up without
anyone remembering to. A test fails if any table with a `studio_id` is
missing from it. The only table left out is `scope_grant`, whose rows exist
only inside a single function call.

### The owner's own export

**Account → Data and privacy → Export everything** downloads the same
document (owners only, also while the school is suspended or cancelled). It
leaves out live secrets — calendar feed links (`calendar_token`), which would
show children's timetables to anyone holding the file — and says so under
`omitted`. People make new feed links after a restore. An operator's export
(run as `service_role`) has everything and says `"complete": true`.

### The export document

```json
{
  "format": "swayvo-school-export", "version": 1,
  "exported_at": "…", "studio_id": "…", "school": "Northstar Dance Academy",
  "complete": true, "omitted": {},
  "counts":    { "family": 44, "invoice": 30, … },
  "checksums": { "families": 44, "invoices": 30, "payments": 28, "balance_minor": 61200,
                 "invoiced_minor": …, "paid_minor": …, "enrolments_active": … },
  "globals":   { "user_account": [ … ], "plan": [ … ] },
  "tables":    { "family": [ { every column … } ], … }
}
```

Each row is the table row exactly (`to_jsonb`), ids and derived figures
included. `checksums` are what a restore must reproduce.

## 2. How often, how long, where (production)

Recommended, to be confirmed with the hosting decision (R-002) and written
into the processor agreement:

- **PITR** on the managed Postgres, with a **14-day** window at least (35
  days if the provider allows). This is the main recovery path for anything
  that affects many schools: a bad migration, a lost region, an operator
  mistake.
- **Nightly logical export of every school** at a quiet hour (02:00 UK), by
  a server job running as `service_role`:
  `select app.school_export(id) from studio where status <> 'cancelled'`.
  Each file is gzipped, encrypted (the storage's server-side encryption with
  a key Swayvo controls), and written to a **separate** bucket in the same
  region with object lock. Keep **35 daily** copies and **12 monthly** ones.
  This is the fast path for one school: a school that deleted or imported
  the wrong thing can be put back without touching any other school.
- Backups are personal data about children. They stay in the UK or EEA,
  are readable only by the operator role, and every restore is logged.
- **Deletion and backups.** Erased or anonymised data stays in backups
  until they expire (at most 35 days for PITR and dailies; monthly copies:
  12 months, see RETENTION-POLICY-DRAFT §8). A restored school has the
  retention run applied again before anyone uses it (`app.apply_retention`,
  Account → Data and privacy → Apply now).

## 3. Restoring

### One school, from its export (the usual case)

An operator, with a `psql` session on the production database as a role
that can `set role service_role`:

1. **Freeze the school.** Suspend it from the console (`/platform`): its
   people can still sign in and look, nothing can change.
2. **Keep what is there now**, in case the restore must be undone:
   ```sql
   set role service_role;
   \copy (select app.school_export('<studio id>')) to 'before-restore.json'
   ```
3. **Choose the file**: the last nightly export before the problem. Check its
   `exported_at`, `school` and `checksums`.
4. **Wipe the broken copy and load the export, in one transaction**, so a
   failure leaves the school as it was:
   ```sql
   begin;
   set local role service_role;
   select app.school_wipe('<studio id>', '<school name exactly>');
   \set doc `cat export.json`
   select app.school_restore(:'doc'::jsonb);
   -- read the result: integrity_errors must be [], and
   -- checksums_restored must equal checksums_exported
   commit;   -- or rollback
   ```
   `app.school_restore` refuses a school that already exists (wipe first),
   loads rows exactly as they were — triggers set aside, so nothing is
   recalculated, re-notified or re-logged — moves serial sequences past the
   restored values, and logs the restore. Columns added by migrations since
   the export take their defaults; columns that no longer exist are ignored.
5. **Check the files.** Media and resources are referenced by path; confirm
   the bucket still has them (restore them from storage versioning if not).
6. **Reinstate** the school from the console and tell the owner what was
   restored and from when. Anything entered after the export was taken is
   gone; the `before-restore.json` file holds it if some of it must be
   re-entered.

Into a **new, empty database** (a disaster-recovery rehearsal, or moving a
school between regions) the same `app.school_restore` works with no wipe:
the people the school's rows name are added where missing, and the school
keeps its plan by its code. A person who already exists there under the
same e-mail with a different id is not added, and the integrity check then
reports the rows that name them (`missing_parent`): resolve by hand.

### The whole database

Use the provider's PITR to a new instance at a time just before the
incident, check it (§5), then switch the application over. If only some
schools were harmed, prefer restoring those schools from the PITR copy:
`app.school_export` on the recovered instance, `app.school_wipe` +
`app.school_restore` on production.

### Erasing a cancelled school

`app.platform_purge_studio` (super admins, after the notice period) uses the
same complete delete as `app.school_wipe`. It used to delete a fixed list of
tables and failed for any school with a refund or credit note; it now
removes every table the school has rows in. Audit entries stay, without the
school, as before.

## 4. Testing restores, quarterly

Every quarter (first week of January, April, July, October), the on-call
operator:

1. Restores last night's PITR to a **scratch** instance (never production).
2. Picks three schools — the largest, one with card payments, one chosen at
   random — and on the scratch instance runs, for each:
   `app.school_export` → `app.school_wipe` → `app.school_restore` from the
   **nightly export file** (not the one just taken).
3. Records, in the operations log: the PITR restore time and duration, each
   school's `checksums_exported` vs `checksums_restored`, `integrity_errors`
   (must be empty), and that the owner can sign in and sees the same
   outstanding total on Billing.
4. Also restores one school into an **empty** database (migrations only).
5. Destroys the scratch instance. Any mismatch is an incident.

The automated version of steps 2 and 4 runs on every change:
`tests/backup-restore.test.ts` exports a school, wipes it, restores it, and
checks every table's row count, the checksums and the integrity check; and
restores it into a database with no schools at all.

## 5. Integrity checks

`app.integrity_check(studio)` — owners and administrators (Account → Data and
privacy → **Check the data**), and operators. It returns one row per problem:
`check_name`, `severity`, `entity`, `entity_id`, `detail`.

| Check | Severity | Means |
|---|---|---|
| `invoice_subtotal` | error | An invoice's subtotal is not the sum of its live lines |
| `invoice_total` | error | Total is not subtotal less discount |
| `invoice_paid` | error | Paid is not the sum of its succeeded payments less refunds |
| `family_balance` | error | A family's balance is not what its open invoices and credit say |
| `credit_overallocated` | error | More credit was applied to invoices than the family holds |
| `refunds_exceed_payment` | error | Refund rows add up to more than the payment says was refunded |
| `missing_parent` | error | A row points at a row that does not exist (possible only after a restore or a manual fix; every foreign key out of the school's tables is checked) |
| `other_school` | error | A row points at another school's row |
| `live_under_deleted` | warning | An active place for a deleted child or class; a live child of a deleted family; an unpaid invoice of a deleted family |
| `over_capacity` | warning | A class holds more active places than it has |

When to run it: after every restore (the restore runs it and returns the
errors), nightly after the export (alert the operator on any error), and
whenever the office asks "why does this balance look wrong".

## 6. Related

- `docs/PAYMENTS.md` — the ledger, and duplicate protection for payments.
- `docs/compliance/RETENTION-POLICY-DRAFT.md` §8 — retention of backups.
- `docs/PLATFORM.md` — suspending, reinstating and erasing a school.
