'use client';

import * as React from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Download, FileSpreadsheet, X } from 'lucide-react';
import { Notice, Button, Choice, ErrorState, Input, Select, ViewTabs, StatusLine, FileField } from '@/components/ui';
import { cn } from '@/lib/cn';
import { useRows } from '@/lib/query';
import { money, dateShort } from '@/lib/format';
import { inviteLink } from '@/lib/repos/platform';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import { plural, pastTense } from '@/lib/office-words';
import { downloadCsv, parseCsv } from '@/lib/csv';

/** Our fields, and the column headings schools tend to use for each. */
const FIELDS: { key: string; label: string; required?: boolean; match: RegExp }[] = [
  { key: 'parent_name', label: 'Parent name', required: true, match: /^(parent|guardian|carer|contact|mother|father)( ?1)?( full)? ?name$|^parent$|^guardian$/i },
  { key: 'parent_email', label: 'Parent email', match: /^(parent|guardian|contact)?( ?1)? ?e-?mail/i },
  { key: 'parent_phone', label: 'Parent phone', match: /^(parent|guardian|contact)?( ?1)? ?(phone|mobile|tel)/i },
  { key: 'second_parent_name', label: 'Second parent name', match: /(parent|guardian|contact) ?2 ?name|second (parent|guardian)/i },
  { key: 'second_parent_email', label: 'Second parent email', match: /(parent|guardian|contact) ?2 ?e-?mail/i },
  { key: 'second_parent_phone', label: 'Second parent phone', match: /(parent|guardian|contact) ?2 ?(phone|mobile)/i },
  { key: 'child_first_name', label: 'Child first name', required: true, match: /^(child|student|dancer|pupil)?( ?first| ?fore)( ?name)?$|^first ?name$/i },
  { key: 'child_last_name', label: 'Child last name', match: /^(child|student|dancer|pupil)?( ?last| ?sur)( ?name)?$|^surname$/i },
  { key: 'child_dob', label: 'Date of birth', required: true, match: /d\.?o\.?b|date of birth|birth ?date|birthday/i },
  { key: 'emergency_name', label: 'Emergency contact name', match: /emergency.*name|^emergency contact$/i },
  { key: 'emergency_phone', label: 'Emergency contact phone', match: /emergency.*(phone|number|tel|mobile)/i },
  { key: 'allergies', label: 'Allergies', match: /allerg/i },
  { key: 'medical_notes', label: 'Medical notes', match: /medical|health|condition/i },
  { key: 'photo_consent', label: 'Photo consent', match: /photo/i },
  { key: 'classes', label: 'Classes', match: /class|course/i },
];

const CLASS_FIELDS: typeof FIELDS = [
  { key: 'name', label: 'Class name', required: true, match: /^(class|course)?( ?name)?$|^class$|^title$/i },
  { key: 'style', label: 'Dance style', required: true, match: /style|genre|discipline/i },
  { key: 'level', label: 'Level', match: /level|grade/i },
  { key: 'day', label: 'Day', required: true, match: /^day|weekday/i },
  { key: 'time', label: 'Start time', required: true, match: /time|start/i },
  { key: 'duration', label: 'Minutes', match: /duration|minutes|length|mins/i },
  { key: 'location', label: 'Location', match: /location|venue|site|studio$/i },
  { key: 'room', label: 'Room', match: /room|hall/i },
  { key: 'teacher', label: 'Teacher', match: /teacher|instructor|tutor/i },
  { key: 'capacity', label: 'Places', required: true, match: /capacity|places|max|size/i },
  { key: 'age_min', label: 'Youngest age', match: /age ?(min|from)|min(imum)? ?age|youngest/i },
  { key: 'age_max', label: 'Oldest age', match: /age ?(max|to)|max(imum)? ?age|oldest/i },
  { key: 'price', label: 'Price (£)', match: /price|fee|cost/i },
  { key: 'pricing', label: 'Charged per', match: /pricing|per|billing/i },
  { key: 'term', label: 'Term', match: /^term$/i },
];
const BALANCE_FIELDS: typeof FIELDS = [
  { key: 'parent_email', label: 'Parent email', match: /e-?mail/i },
  { key: 'family', label: 'Family name', match: /family|account|surname|name/i },
  { key: 'balance', label: 'Balance owed (£)', required: true, match: /balance|owed|owing|outstanding|due/i },
  { key: 'credit', label: 'Credit held (£)', match: /credit/i },
];

// History from the previous system (UR-32): a record, never money owed.
const CHILD_FIELDS: typeof FIELDS = [
  { key: 'child_first_name', label: 'Child first name', required: true, match: /^(child|student|dancer|pupil)?( ?first| ?fore)( ?name)?$|^first ?name$/i },
  { key: 'child_last_name', label: 'Child last name', match: /^(child|student|dancer|pupil)?( ?last| ?sur)( ?name)?$|^surname$/i },
  { key: 'child_dob', label: 'Date of birth', match: /d\.?o\.?b|date of birth|birth ?date|birthday/i },
  { key: 'parent_email', label: 'Parent email', match: /e-?mail/i },
];
const INVOICE_FIELDS: typeof FIELDS = [
  { key: 'parent_email', label: 'Parent email', match: /e-?mail/i },
  { key: 'family', label: 'Family name', match: /family|account|customer|contact|surname/i },
  { key: 'number', label: 'Invoice number', required: true, match: /^(invoice )?(number|no\.?|#|ref(erence)?)$|invoice ?(no|number|#)/i },
  { key: 'issued_on', label: 'Invoice date', required: true, match: /^(invoice )?date$|issued|raised/i },
  { key: 'due_on', label: 'Due date', match: /due/i },
  { key: 'description', label: 'Description', match: /desc|detail|item|memo/i },
  { key: 'total', label: 'Total (£)', required: true, match: /total|amount|gross/i },
  { key: 'paid', label: 'Paid (£)', match: /paid|received/i },
];
const ATTENDANCE_FIELDS: typeof FIELDS = [...CHILD_FIELDS,
  { key: 'period', label: 'Term', required: true, match: /term|period|season/i },
  { key: 'class', label: 'Class', match: /class|course/i },
  { key: 'attended', label: 'Attended', required: true, match: /attend|present/i },
  { key: 'absent', label: 'Absent', match: /absen|missed/i },
];
const EXAM_FIELDS: typeof FIELDS = [...CHILD_FIELDS,
  { key: 'board', label: 'Exam board', required: true, match: /board|society|syllabus/i },
  { key: 'grade', label: 'Grade', required: true, match: /grade|level|exam$/i },
  { key: 'exam_date', label: 'Exam date', required: true, match: /date|taken|sat/i },
  { key: 'result', label: 'Result', match: /result|outcome|award/i },
  { key: 'mark', label: 'Mark', match: /mark|score/i },
  { key: 'title', label: 'Exam session', match: /session|title/i },
];

type Kind = 'families' | 'classes' | 'balances' | 'invoices' | 'attendance' | 'exams';
type Tab = 'classes' | 'families' | 'balances' | 'history' | 'invites';
const HISTORY: Kind[] = ['invoices', 'attendance', 'exams'];
/* Whole statements, not built at run time: hosted mode runs only SQL it knows (allowlist). */
const FN: Record<Exclude<Kind, 'balances'>, string> = {
  families: `select app.import_families($1::jsonb, $2) r`,
  classes: `select app.import_classes($1::jsonb, $2) r`,
  invoices: `select app.import_invoice_history($1::jsonb, $2) r`,
  attendance: `select app.import_attendance_history($1::jsonb, $2) r`,
  exams: `select app.import_exam_results($1::jsonb, $2) r`,
};
const KINDS: Record<Kind, { title: string; sub: string; fields: typeof FIELDS; unit: [string, string]; template: Record<string, string> }> = {
  families: { title: 'Import families', sub: 'One row per child, from a CSV file.', fields: FIELDS, unit: ['child', 'children'], template: {
    'Parent name': 'Ruth Okafor', 'Parent email': 'ruth@example.com', 'Parent phone': '07700 900400',
    'Second parent name': '', 'Second parent email': '', 'Second parent phone': '',
    'Child first name': 'Ada', 'Child last name': 'Okafor', 'Date of birth': '14/03/2018',
    'Emergency contact name': 'Grace Okafor', 'Emergency contact phone': '07700 900401',
    'Allergies': 'Peanuts', 'Medical notes': '', 'Photo consent': 'Yes', 'Classes': 'Pre-School Ballet; Junior Tap' } },
  classes: { title: 'Import your timetable', sub: 'One row per weekly class. Each class gets its sessions for the term.', fields: CLASS_FIELDS, unit: ['class', 'classes'], template: {
    'Class name': 'Junior Jazz', 'Style': 'Jazz', 'Level': 'Grade 1', 'Day': 'Wednesday', 'Time': '17:30', 'Minutes': '45',
    'Location': '', 'Room': 'Studio 1', 'Teacher': '', 'Places': '16', 'Age min': '7', 'Age max': '10', 'Price': '54.00', 'Pricing': 'term', 'Term': '' } },
  balances: { title: 'Import opening balances', sub: 'One row per family: what they owe, or credit they hold, on a date.', fields: BALANCE_FIELDS, unit: ['family', 'families'], template: {
    'Parent email': 'ruth@example.com', 'Family': 'Okafor', 'Balance': '45.00', 'Credit': '' } },
  invoices: { title: 'Import past invoices', sub: 'One row per invoice from your previous system, kept as history.', fields: INVOICE_FIELDS, unit: ['invoice', 'invoices'], template: {
    'Parent email': 'ruth@example.com', 'Family': 'Okafor', 'Invoice number': 'INV-1042', 'Invoice date': '01/09/2025', 'Due date': '15/09/2025',
    'Description': 'Autumn term fees', 'Total': '120.00', 'Paid': '120.00' } },
  attendance: { title: 'Import attendance history', sub: 'One row per child, term and class: how many classes they came to.', fields: ATTENDANCE_FIELDS, unit: ['row', 'rows'], template: {
    'Child first name': 'Ada', 'Child last name': 'Okafor', 'Date of birth': '14/03/2018', 'Parent email': 'ruth@example.com',
    'Term': 'Autumn 2025', 'Class': 'Pre-School Ballet', 'Attended': '11', 'Absent': '1' } },
  exams: { title: 'Import exam results', sub: 'One row per child and exam already taken.', fields: EXAM_FIELDS, unit: ['result', 'results'], template: {
    'Child first name': 'Ada', 'Child last name': 'Okafor', 'Date of birth': '14/03/2018', 'Parent email': 'ruth@example.com',
    'Exam board': 'RAD', 'Grade': 'Primary', 'Exam date': '20/06/2025', 'Result': 'Merit', 'Mark': '72', 'Exam session': 'RAD summer exams' } },
};

type Check = { ok: boolean; rows: number; families?: number; children?: number; enrolled?: number; skipped?: number;
  medical?: number; classes?: number; sessions?: number; invoices?: number; credits?: number; owed_minor?: number; credit_minor?: number;
  records?: number; results?: number;
  errors: { row: number; message: string }[]; warnings: { message: string }[];
  // SW-014: the families review, and the completion report.
  review?: Review[]; counts?: { new: number; invalid: number; duplicates: number; existing_families: number };
  merged?: number; invalid?: number; already_here?: number; outcomes?: { row: number; child: string; outcome: string; detail: string | null }[];
  file_owed_minor?: number; file_credit_minor?: number; skipped_owed_minor?: number; skipped_credit_minor?: number;
  ledger_owed_minor?: number | null; ledger_credit_minor?: number | null; reconciled?: boolean | null };
type Review = { row: number; status: 'new' | 'invalid' | 'duplicate_in_file' | 'child_exists' | 'family_exists';
  reasons: string[]; child: string; match: string | null; default: 'merge' | 'skip' | null };
const STATUS_WORD: Record<Review['status'], string> = {
  new: 'New', invalid: 'Needs fixing', duplicate_in_file: 'Twice in the file', child_exists: 'Already here', family_exists: 'Family already here',
};

/**
 * Bring a school's families in from a spreadsheet (R-013): choose a CSV, match
 * its columns, see every problem before anything is written, then import it all
 * in one go — or nothing at all.
 */
export function ImportWizard({ onClose, initial: asked }: { onClose: () => void; initial?: Kind | 'invites' }) {
  const initial = asked ?? 'families';
  const { session } = useSession();
  const qc = useQueryClient();
  const [kind, setKind] = React.useState<Kind>(initial === 'invites' ? 'families' : initial);
  const [tab, setTab] = React.useState<Tab>(initial === 'invites' ? 'invites' : HISTORY.includes(initial) ? 'history' : initial as Tab);
  const K = KINDS[kind];
  const FIELDS = K.fields;
  // Columns nothing is matched to are not imported: say so, and ask (UR-32).
  const [ackUnmapped, setAckUnmapped] = React.useState(false);
  const [asAt, setAsAt] = React.useState(() => new Date().toISOString().slice(0, 10));
  const [termBilled, setTermBilled] = React.useState(false);
  const terms = useRows<{ id: string; name: string; current: boolean }>(['import-terms'],
    `select id, name, current_date between starts_on and ends_on as current from term where deleted_at is null order by starts_on desc`);
  const currentTerm = terms.data?.find(t => t.current) ?? null;
  const [file, setFile] = React.useState<string | null>(null);
  const [table, setTable] = React.useState<string[][]>([]);
  const [map, setMap] = React.useState<Record<string, number | -1>>({});
  const [check, setCheck] = React.useState<Check | null>(null);
  const [done, setDone] = React.useState<Check | null>(null);
  const [choices, setChoices] = React.useState<Record<number, 'merge' | 'skip'>>({});
  const [skipInvalid, setSkipInvalid] = React.useState(false);

  const head = table[0] ?? [];
  const body = table.slice(1);
  const rows = React.useMemo(() => body.map(r => Object.fromEntries(
    FIELDS.filter(f => (map[f.key] ?? -1) >= 0).map(f => [f.key, (r[map[f.key] as number] ?? '').trim()]))), [body, map]);
  const missing = FIELDS.filter(f => f.required && (map[f.key] ?? -1) < 0);
  const mapped = new Set(Object.values(map).filter(i => i >= 0));
  const unmapped = head.map((h, i) => ({ h: h.trim() || `Column ${i + 1}`, i })).filter(c => !mapped.has(c.i)
    && body.some(r => (r[c.i] ?? '').trim() !== ''));
  const switchKind = (k: Kind) => { setKind(k); setFile(null); setTable([]); setMap({}); setCheck(null); setDone(null); setAckUnmapped(false); setChoices({}); setSkipInvalid(false); };
  const switchTab = (t: Tab) => { setTab(t); if (t !== 'invites') switchKind(t === 'history' ? 'invoices' : t); };
  // A school with no classes yet starts at step 1, the timetable (owners U11).
  const classCount = useRows<{ n: number }>(['import-class-count'], `select count(*)::int n from class where deleted_at is null`, [], { enabled: !asked });
  const opened = React.useRef(false);
  React.useEffect(() => {
    if (asked || opened.current || !classCount.data) return;
    opened.current = true;
    if (classCount.data[0]?.n === 0) switchTab('classes');
  }, [asked, classCount.data]); // eslint-disable-line react-hooks/exhaustive-deps

  const read = async (f: File) => {
    const t = parseCsv(await f.text());
    setFile(f.name); setTable(t); setCheck(null); setDone(null); setAckUnmapped(false); setChoices({}); setSkipInvalid(false);
    const used = new Set<number>();
    const guess: Record<string, number> = {};
    for (const fld of FIELDS) {
      const i = (t[0] ?? []).findIndex((h, n) => !used.has(n) && fld.match.test(h.trim()));
      guess[fld.key] = i; if (i >= 0) used.add(i);
    }
    setMap(guess);
  };

  const call = useMutation({
    mutationFn: async (commit: boolean) => (await runAs(session, q => kind === 'families'
      // Families are reviewed row by row, then imported with the school's choices (SW-014).
      ? (commit ? q<{ r: Check }>(`select app.import_families_reconciled($1::jsonb, $2::jsonb, $3) r`, [JSON.stringify(rows), JSON.stringify(choices), skipInvalid])
                : q<{ r: Check }>(`select app.import_families_review($1::jsonb) r`, [JSON.stringify(rows)]))
      : kind !== 'balances'
      ? q<{ r: Check }>(FN[kind], [JSON.stringify(rows), commit])
      : q<{ r: Check }>(`select app.import_opening_balances_reconciled($1::jsonb, $2::date, $3, $4) r`,
          [JSON.stringify(rows), asAt, commit, termBilled ? currentTerm?.id ?? null : null])))[0]!.r,
    onSuccess: (r, commit) => { if (commit) { setDone(r); qc.invalidateQueries({ queryKey: ['db'] }); } else setCheck(r); },
  });

  const template = () => downloadCsv(`swayvo-${kind === 'classes' ? 'timetable' : kind}-template.csv`, [K.template]);

  return (
    <div className="fixed inset-0 z-50 flex items-end justify-center bg-ink/30 sm:items-center sm:p-6" onClick={onClose}>
      <div role="dialog" aria-modal="true" aria-labelledby="imp-t" onClick={e => e.stopPropagation()}
        className="flex max-h-[90dvh] w-full max-w-2xl flex-col overflow-hidden rounded-t-[var(--radius-xl)]
                   border border-line bg-surface shadow-lg sm:rounded-[var(--radius-xl)]">
        <div className="flex items-start gap-3 border-b border-line px-5 pb-3 pt-4">
          <div className="min-w-0 flex-1">
            <h2 id="imp-t" className="font-display text-[1.25rem] leading-tight">{tab === 'invites' ? 'Invitation links' : K.title}</h2>
            <p className="mt-1 text-[0.8438rem] text-ink-3">{tab === 'invites' ? 'A link for everyone who cannot sign in yet, to send from your own email.' : K.sub}</p>
          </div>
          <Button size="sm" variant="ghost" onClick={onClose} aria-label="Close" className="-mr-2 -mt-1">
            <X className="size-4" aria-hidden />
          </Button>
        </div>

        <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-5 py-4">
        {done ? (
          <div className="space-y-3 text-[0.875rem]">
            {kind === 'families' && <StatusLine title={`${plural(done.families, 'new family', 'new families')} and ${plural(done.children, 'child', 'children')}`}
              detail={`${plural(done.enrolled, 'class place')} taken${done.medical ? `; ${plural(done.medical, 'medical note')} added to records` : ''}.`} />}
            {kind === 'families' && <FamiliesReport r={done} file={file} />}
            {kind === 'classes' && <StatusLine title={`${plural(done.classes, 'class', 'classes')} with ${plural(done.sessions, 'session')}`}
              detail={done.skipped ? `${plural(done.skipped, 'class was', 'classes were')} already here and left alone.` : 'They are on Classes and the Schedule now.'} />}
            {kind === 'balances' && <StatusLine
              title={`${plural(done.invoices, 'opening-balance invoice')} (${money(done.owed_minor ?? 0)}) and ${plural(done.credits, 'credit')} (${money(done.credit_minor ?? 0)})`}
              detail={`Each is labelled “Opening balance as at …” on the family’s account.${done.skipped ? ` ${plural(done.skipped, 'family', 'families')} already had an opening balance and ${done.skipped === 1 ? 'was' : 'were'} left alone.` : ''}`} />}
            {kind === 'balances' && <BalancesReport r={done} file={file} />}
            {HISTORY.includes(kind) && <StatusLine
              title={kind === 'invoices' ? plural(done.invoices, 'past invoice') : kind === 'attendance' ? plural(done.records, 'attendance record') : plural(done.results, 'exam result')}
              detail={`${kind === 'invoices' ? 'They are on each family’s record, marked “Imported”. They are history only: balances, aged debt and billing runs do not use them.'
                : kind === 'attendance' ? 'They are on each child’s record, under earlier attendance.' : 'They are with each child’s exams and on their timetable.'}${done.skipped ? ` ${done.skipped} ${done.skipped === 1 ? 'was' : 'were'} already here and left alone.` : ''}`} />}
            {done.warnings.map((w, i) => <p key={i} className="text-caution">{pastTense(w.message)}.</p>)}
            <p className="text-ink-2">{kind === 'families' ? 'Next: import opening balances, then make invitation links so parents can sign in.'
              : kind === 'classes' ? 'Next: import your families, then their opening balances.' : 'Next: make invitation links so parents can sign in.'}</p>
            {kind !== 'classes' && <Button size="sm" onClick={() => { setDone(null); setTab('invites'); }}>Make invitation links</Button>}
          </div>
        ) : (
          <div className="space-y-6">
            <ViewTabs label="What to import" value={tab} onChange={switchTab}
              options={[['classes', '1. Timetable'], ['families', '2. Families'], ['balances', '3. Balances'], ['history', '4. History'], ['invites', '5. Invitations']]} />
            {tab === 'invites' ? <BulkInvites /> : <>
            {tab === 'history' && (
              <label className="grid gap-1 text-[0.875rem]"><span className="font-semibold">Which history</span>
                <Select value={kind} onChange={e => switchKind(e.target.value as Kind)} className="w-full sm:w-64">
                  <option value="invoices">Past invoices</option>
                  <option value="attendance">Attendance, per term</option>
                  <option value="exams">Exam results</option>
                </Select>
              </label>
            )}
            <section className="space-y-3">
              <p className="text-[0.875rem] text-ink-2">Export from your current system or spreadsheet as CSV.{' '}
                {kind === 'families' && 'Brothers and sisters go into one family by their parent’s email or phone number.'}
                {kind === 'classes' && 'New dance styles and rooms are added for you; a teacher not on your staff list is left blank to fill in later.'}
                {kind === 'balances' && 'Families are matched by parent email, else family name, so import families first. A negative balance is credit.'}
                {kind === 'invoices' && 'Families are matched by parent email, else family name. Past invoices are kept as a record only — what is still owed comes in as an opening balance.'}
                {(kind === 'attendance' || kind === 'exams') && 'Children are matched by name, with date of birth or a parent email when two share a name, so import families first.'}</p>
              {kind === 'balances' && (
                <div className="flex flex-wrap items-end gap-4">
                  <label className="grid gap-1 text-[0.875rem]"><span className="font-semibold">Balances as at</span>
                    <Input type="date" value={asAt} max={new Date().toISOString().slice(0, 10)} onChange={e => { setAsAt(e.target.value); setCheck(null); }} className="w-44" /></label>
                  {currentTerm && (
                    <label className="flex min-h-[44px] items-center gap-2 text-[0.875rem]">
                      <input type="checkbox" className="size-[18px] accent-[var(--color-accent)]" checked={termBilled} onChange={e => { setTermBilled(e.target.checked); setCheck(null); }} />
                      These balances already include {currentTerm.name} fees (so the next billing run skips them)
                    </label>
                  )}
                </div>
              )}
              <div className="flex flex-wrap items-center gap-2">
                <FileField className="w-full" label={file ? 'Choose another file' : 'Choose a CSV file'} accept=".csv,text/csv"
                  onFiles={f => f[0] && read(f[0])} chosen={file ? `${file} · ${plural(body.length, 'row')}` : undefined}
                  hint="A spreadsheet saved as CSV. Drop it here or choose it." />
                <Button size="sm" variant="ghost" onClick={template}><Download className="size-4" aria-hidden /> Template</Button>
              </div>
            </section>

            {head.length > 0 && (
              <section>
                <h3 className="mb-2 border-b border-ink pb-1.5 text-[0.875rem] font-semibold">Match your columns</h3>
                <div className="grid gap-x-6 gap-y-2 sm:grid-cols-2">
                  {FIELDS.map(f => (
                    <label key={f.key} className="flex items-center gap-2 text-[0.875rem]">
                      <span className="w-36 shrink-0">{f.label}{f.required && <span className="text-critical" aria-hidden> *</span>}</span>
                      <Select aria-label={f.label} value={String(map[f.key] ?? -1)}
                        onChange={e => { setMap(m => ({ ...m, [f.key]: Number(e.target.value) })); setCheck(null); }}>
                        <option value="-1">—</option>
                        {head.map((h, i) => <option key={i} value={i}>{h || `Column ${i + 1}`}</option>)}
                      </Select>
                    </label>
                  ))}
                </div>
              </section>
            )}

            {head.length > 0 && unmapped.length > 0 && (
              <section className="space-y-2 border-l-2 border-caution pl-3">
                <p className="text-[0.875rem] font-semibold">{unmapped.length} column{unmapped.length === 1 ? '' : 's'} will not be imported</p>
                <p className="text-[0.8438rem] text-ink-2">{unmapped.map(c => `“${c.h}”`).join(', ')}. Match them above if they belong somewhere; otherwise keep a copy of the file.</p>
                <label className="flex min-h-[44px] items-center gap-2 text-[0.875rem]">
                  <input type="checkbox" className="size-[18px] accent-[var(--color-accent)]" checked={ackUnmapped} onChange={e => setAckUnmapped(e.target.checked)} />
                  I understand these columns will not be imported
                </label>
              </section>
            )}
            {check && kind === 'families' && check.review && (
              <FamiliesReview check={check} choices={choices} setChoices={setChoices} skipInvalid={skipInvalid} setSkipInvalid={setSkipInvalid} />
            )}
            {check && kind === 'balances' && check.ok && check.file_owed_minor != null && (
              <p className="text-[0.875rem] text-ink-2">The file adds up to <b className="tnum font-semibold text-ink">{money(check.file_owed_minor)}</b> owed
                and <b className="tnum font-semibold text-ink">{money(check.file_credit_minor ?? 0)}</b> credit.
                {check.skipped_owed_minor || check.skipped_credit_minor ? ` ${money(check.skipped_owed_minor ?? 0)} owed and ${money(check.skipped_credit_minor ?? 0)} credit belong to families who already have an opening balance and will be left alone.` : ''}
                {' '}After the import, the families’ accounts are checked against these totals.</p>
            )}
            {kind === 'balances' && <LedgerNow />}
            {check && kind !== 'families' && (
              <section className="space-y-2" aria-live="polite">
                {check.ok
                  ? <StatusLine title={check.rows === 1 ? 'The row is fine' : `All ${plural(check.rows, 'row')} are fine`} />
                  : <Notice word="Check" tone="critical" title={`${check.errors.length} problem${check.errors.length === 1 ? '' : 's'} to fix in the file`} detail="Nothing has been imported." />}
                {check.errors.length > 0 && (
                  <ul className="max-h-48 divide-y divide-line overflow-y-auto border-y border-line text-[0.8438rem]">
                    {check.errors.map((e, i) => (
                      <li key={i} className="flex gap-3 py-1.5">
                        <span className="w-14 shrink-0 font-semibold text-critical tnum">Row {e.row + 1}</span> {e.message}
                      </li>
                    ))}
                  </ul>
                )}
                {check.warnings.map((w, i) => <p key={i} className="text-[0.8125rem] text-caution">{w.message}.</p>)}
              </section>
            )}
            {call.error != null && <ErrorState error={call.error} />}
            </>}
          </div>
        )}
        </div>

        {tab !== 'invites' && (done || head.length > 0) && (
          <div className="flex gap-2 border-t border-line px-5 py-3 pb-safe sm:justify-end">
            {done ? <Button className="w-full sm:w-auto" variant="primary" onClick={onClose}>Done</Button> : <>
              <Button className="flex-1 sm:flex-none" disabled={missing.length > 0 || body.length === 0} loading={call.isPending && call.variables === false}
                onClick={() => call.mutate(false)}>
                {missing.length ? `Match ${missing.map(m => m.label.toLowerCase()).join(', ')}` : 'Check the file'}
              </Button>
              <Button className="flex-1 sm:flex-none" variant="primary"
                disabled={!(check?.ok || (kind === 'families' && skipInvalid && (check?.counts?.invalid ?? 0) < (check?.rows ?? 0))) || (unmapped.length > 0 && !ackUnmapped)}
                loading={call.isPending && call.variables === true}
                onClick={() => call.mutate(true)}>
                {kind === 'families' && check?.review
                  ? `Import ${plural(check.review.filter(x => x.status === 'new'
                      || ((x.status === 'family_exists' || x.status === 'child_exists') && (choices[x.row] ?? x.default) === 'merge')).length, 'row')}`
                  : `Import ${plural(body.length, K.unit[0], K.unit[1])}`}
              </Button>
            </>}
          </div>
        )}
      </div>
    </div>
  );
}

/**
 * Every row before anything is written (SW-014): what is new, what needs
 * fixing and why, and what looks like someone already here — with the choice
 * to merge or skip each of those.
 */
function FamiliesReview({ check, choices, setChoices, skipInvalid, setSkipInvalid }: {
  check: Check; choices: Record<number, 'merge' | 'skip'>; setChoices: (f: (c: Record<number, 'merge' | 'skip'>) => Record<number, 'merge' | 'skip'>) => void;
  skipInvalid: boolean; setSkipInvalid: (v: boolean) => void;
}) {
  const c = check.counts!;
  const [show, setShow] = React.useState<'attention' | 'all'>('attention');
  const list = check.review!.filter(r => show === 'all' || r.status !== 'new');
  return (
    <section className="space-y-3" aria-live="polite" aria-labelledby="imp-rev">
      <h3 id="imp-rev" className="border-b border-ink pb-1.5 text-[0.875rem] font-semibold">What the file holds</h3>
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {([['New', c.new], ['Family already here', c.existing_families], ['Possible duplicates', c.duplicates], ['Need fixing', c.invalid]] as const).map(([l, n]) => (
          <div key={l}><dt className="text-[0.8125rem] text-ink-3">{l}</dt><dd className={cn('stat-number text-[1.375rem] leading-none', l === 'Need fixing' && n > 0 && 'text-critical')}>{n}</dd></div>
        ))}
      </dl>
      {c.invalid > 0 && (
        <label className="flex min-h-[44px] items-center gap-2 text-[0.875rem]">
          <input type="checkbox" className="size-[18px] accent-[var(--color-accent)]" checked={skipInvalid} onChange={e => setSkipInvalid(e.target.checked)} />
          Leave out the {plural(c.invalid, 'row')} that need fixing, and import the rest
        </label>
      )}
      <ViewTabs label="Rows to show" value={show} onChange={setShow}
        options={[['attention', `Need a look · ${check.review!.length - c.new}`], ['all', `All rows · ${check.review!.length}`]]} />
      {list.length === 0 && <p className="text-[0.875rem] text-ink-3">Every row is new. Nothing needs a decision.</p>}
      <ul className="max-h-[22rem] divide-y divide-line overflow-y-auto border-y border-line text-[0.8438rem]">
        {list.map(r => {
          const pick = choices[r.row] ?? r.default;
          return (
            <li key={r.row} className="grid gap-x-3 gap-y-1 py-2 sm:grid-cols-[4rem_minmax(0,1fr)_auto]">
              <span className={cn('font-semibold tnum', r.status === 'invalid' ? 'text-critical' : 'text-ink-2')}>Row {r.row + 1}</span>
              <span className="min-w-0">
                <span className="font-semibold">{r.child || 'No child name'}</span>
                <span className={cn('ml-2 text-[0.8125rem] font-semibold', r.status === 'invalid' ? 'text-critical' : r.status === 'new' ? 'text-positive' : 'text-caution')}>{STATUS_WORD[r.status]}</span>
                {r.status === 'invalid' && <span className="block text-ink-2">{r.reasons.join('. ')}.</span>}
                {r.match && <span className="block text-ink-3">{r.match}</span>}
              </span>
              {r.default && (
                <Choice size="sm" label={`Row ${r.row + 1}: merge or skip`} value={pick}
                  onChange={v => setChoices(cs => ({ ...cs, [r.row]: v }))}
                  options={[{ value: 'merge', label: r.status === 'family_exists' ? 'Add to that family' : 'Merge' }, { value: 'skip', label: 'Skip' }]} />
              )}
            </li>
          );
        })}
      </ul>
      <p className="text-[0.8125rem] text-ink-3">Rows are numbered as in your spreadsheet, counting the heading row. Merging a child already here adds their classes, and medical notes only if none are recorded; nothing already here is overwritten.</p>
      {check.warnings.map((w, i) => <p key={i} className="text-[0.8125rem] text-caution">{w.message}.</p>)}
    </section>
  );
}

/** What happened to every row, to keep (SW-014). */
function FamiliesReport({ r, file }: { r: Check; file: string | null }) {
  const outcomes = r.outcomes ?? [];
  const download = () => downloadCsv(`swayvo-import-report-${new Date().toISOString().slice(0, 10)}.csv`, [
    ...outcomes.map(o => ({ row: String(o.row + 1), child: o.child, outcome: o.outcome, detail: o.detail ?? '' })),
    { row: '', child: 'Totals', outcome: `${r.children ?? 0} imported, ${r.merged ?? 0} merged, ${r.skipped ?? 0} skipped, ${r.invalid ?? 0} left out`,
      detail: `${r.families ?? 0} new families; ${r.enrolled ?? 0} class places${file ? `; from ${file}` : ''}` },
  ]);
  return (
    <section aria-labelledby="imp-rep" className="space-y-3">
      <h3 id="imp-rep" className="border-b border-ink pb-1.5 text-[0.875rem] font-semibold">Import report</h3>
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {([['Imported', r.children ?? 0], ['Merged', r.merged ?? 0], ['Skipped', (r.skipped ?? 0) + (r.already_here ?? 0)], ['Left out', r.invalid ?? 0]] as const).map(([l, n]) => (
          <div key={l}><dt className="text-[0.8125rem] text-ink-3">{l}</dt><dd className="stat-number text-[1.375rem] leading-none">{n}</dd></div>
        ))}
      </dl>
      {(r.invalid ?? 0) > 0 && <p className="text-caution">{plural(r.invalid, 'row')} needed fixing and {r.invalid === 1 ? 'was' : 'were'} left out. Fix them in the report and import just those rows.</p>}
      <Button size="sm" onClick={download}><Download className="size-4" aria-hidden /> Download the report</Button>
    </section>
  );
}

/** The file's totals beside what reached the families' accounts (SW-014). */
function BalancesReport({ r, file }: { r: Check; file: string | null }) {
  const want = (r.file_owed_minor ?? 0) - (r.skipped_owed_minor ?? 0);
  const wantCredit = (r.file_credit_minor ?? 0) - (r.skipped_credit_minor ?? 0);
  const lines: [string, number, number | null | undefined, number][] = [
    ['Owed', r.file_owed_minor ?? 0, r.ledger_owed_minor, r.skipped_owed_minor ?? 0],
    ['Credit', r.file_credit_minor ?? 0, r.ledger_credit_minor, r.skipped_credit_minor ?? 0],
  ];
  const download = () => downloadCsv(`swayvo-opening-balances-report-${new Date().toISOString().slice(0, 10)}.csv`, lines.map(([l, f, led, sk]) => ({
    what: l, 'in the file': (f / 100).toFixed(2), 'left alone (already had one)': (sk / 100).toFixed(2), 'on family accounts': ((led ?? 0) / 100).toFixed(2),
    agrees: led === f - sk ? 'Yes' : 'No', file: file ?? '',
  })));
  return (
    <section aria-labelledby="imp-rec" className="space-y-3">
      <h3 id="imp-rec" className="border-b border-ink pb-1.5 text-[0.875rem] font-semibold">Do the totals agree?</h3>
      <table className="w-full text-[0.875rem]">
        <thead><tr className="text-left text-[0.8125rem] text-ink-3"><th scope="col" className="py-1 font-normal"><span className="sr-only">Amount</span></th>
          <th scope="col" className="py-1 text-right font-normal">In the file</th><th scope="col" className="py-1 text-right font-normal">Left alone</th>
          <th scope="col" className="py-1 text-right font-normal">On accounts</th></tr></thead>
        <tbody className="divide-y divide-line">
          {lines.map(([l, f, led, sk]) => (
            <tr key={l}><th scope="row" className="py-1.5 text-left font-semibold">{l}</th>
              <td className="tnum py-1.5 text-right">{money(f)}</td><td className="tnum py-1.5 text-right">{money(sk)}</td>
              <td className="tnum py-1.5 text-right font-semibold">{money(led ?? 0)}</td></tr>
          ))}
        </tbody>
      </table>
      {r.reconciled
        ? <StatusLine title="The totals agree" detail={`${money(want)} owed and ${money(wantCredit)} credit reached the families’ accounts, as the file said.`} />
        : <Notice word="Check" tone="caution" title="The totals do not agree" detail="Download the report and compare it with your previous system before sending any invoices." />}
      <Button size="sm" onClick={download}><Download className="size-4" aria-hidden /> Download the report</Button>
    </section>
  );
}

/** What opening balances the ledgers hold already. */
function LedgerNow() {
  const q = useRows<{ families: number; owed_minor: number; invoiced_minor: number; still_owed_minor: number; credit_minor: number }>(
    ['opening-balance-summary'], `select * from app.opening_balance_summary()`);
  const s = q.data?.[0];
  if (!s || !Number(s.families)) return null;
  return (
    <p className="text-[0.8125rem] text-ink-3">Already on your accounts: opening balances for {plural(Number(s.families), 'family', 'families')},
      {' '}{money(s.owed_minor)} owed ({money(s.still_owed_minor)} still unpaid) and {money(s.credit_minor)} credit.</p>
  );
}

type Invite = { role: 'teacher' | 'guardian'; full_name: string; email: string | null; family_name: string | null;
  token: string | null; expires_at: string | null; note: string | null };

/**
 * Invitation links for everyone imported who cannot sign in yet (UR-32), as a
 * spreadsheet the school sends from its own email: Swayvo does not send email
 * yet (UR-14). Each link is an ordinary invitation — one use, 14 days — and is
 * shown only now: the database keeps a fingerprint of it, never the link.
 */
function BulkInvites() {
  const { session } = useSession();
  const qc = useQueryClient();
  const [reissue, setReissue] = React.useState(false);
  const make = useMutation({
    mutationFn: () => runAs(session, q => q<Invite>(`select * from app.bulk_invitations($1)`, [reissue])),
    onSuccess: rows => {
      const linked = rows.filter(r => r.token);
      if (linked.length) downloadCsv(`swayvo-invitation-links-${new Date().toISOString().slice(0, 10)}.csv`, linked.map(r => ({
        name: r.full_name, email: r.email, role: r.role === 'teacher' ? 'Teacher' : 'Parent', family: r.family_name ?? '',
        link: inviteLink(r.token!), expires: r.expires_at ? dateShort(r.expires_at) : '',
      })));
      qc.invalidateQueries({ queryKey: ['db'] });
    },
  });
  const rows = make.data ?? [];
  const linked = rows.filter(r => r.token);
  const missing = rows.filter(r => !r.token && /No email/.test(r.note ?? ''));
  const others = rows.filter(r => !r.token && !/No email/.test(r.note ?? ''));
  return (
    <section className="space-y-4 text-[0.875rem]">
      <p className="text-ink-2">Every parent and teacher with an email address and no login gets their own invitation link,
        in a spreadsheet with their name and email. Send each person their link from your own email or mailing tool.
        Each link works once and lasts 14 days, like any invitation.</p>
      <label className="flex min-h-[44px] items-center gap-2">
        <input type="checkbox" className="size-[18px] accent-[var(--color-accent)]" checked={reissue} onChange={e => setReissue(e.target.checked)} />
        Also make new links for people already invited (their earlier link stops working)
      </label>
      <Button variant="primary" loading={make.isPending} onClick={() => make.mutate()}>
        <Download className="size-4" aria-hidden /> Make links and download
      </Button>
      {make.error != null && <ErrorState error={make.error} />}
      {make.data && (
        <div className="space-y-3" aria-live="polite">
          <StatusLine tone={linked.length ? 'positive' : 'ink'}
            title={linked.length ? `${linked.length} invitation link${linked.length === 1 ? '' : 's'}` : 'Everyone with an email already has a link or a login'}
            detail={linked.length ? 'The spreadsheet is in your downloads. The links are not shown again — keep the file until you have sent them.' : undefined} />
          {missing.length > 0 && (
            <div className="border-l-2 border-caution pl-3">
              <p className="font-semibold">{missing.length} without an email address</p>
              <p className="text-[0.8438rem] text-ink-2">{missing.map(m => m.full_name + (m.family_name ? ` (${m.family_name})` : '')).join(', ')}.
                Add their email on People, then make the links again.</p>
            </div>
          )}
          {others.length > 0 && (
            <p className="text-[0.8438rem] text-ink-3">{others.length} left alone: {others.map(o => `${o.full_name} — ${o.note?.toLowerCase()}`).join('; ')}.</p>
          )}
        </div>
      )}
    </section>
  );
}
