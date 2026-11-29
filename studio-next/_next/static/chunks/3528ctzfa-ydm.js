(globalThis.TURBOPACK||(globalThis.TURBOPACK=[])).push(["object"==typeof document?document.currentScript:void 0,64659,e=>{"use strict";let s=(0,e.i(75254).default)("chevron-down",[["path",{d:"m6 9 6 6 6-6",key:"qrunsl"}]]);e.s(["ChevronDown",0,s],64659)},63059,e=>{"use strict";let s=(0,e.i(75254).default)("chevron-right",[["path",{d:"m9 18 6-6-6-6",key:"mthhwq"}]]);e.s(["ChevronRight",0,s],63059)},7233,e=>{"use strict";let s=(0,e.i(75254).default)("plus",[["path",{d:"M5 12h14",key:"1ays0h"}],["path",{d:"M12 5v14",key:"s699le"}]]);e.s(["Plus",0,s],7233)},85351,e=>{"use strict";var s=e.i(43476),t=e.i(71645),a=e.i(54616),i=e.i(12598),n=e.i(7233),l=e.i(37727),d=e.i(17658),r=e.i(45060),o=e.i(13927),c=e.i(30224),_=e.i(31502),m=e.i(36261);function u({className:e,children:t,...a}){return(0,s.jsx)("section",{...a,className:(0,r.cn)("min-w-0",e),children:t})}function h({title:e,subtitle:t,action:a,className:i}){return(0,s.jsxs)("div",{className:(0,r.cn)("border-b-2 border-ink pb-2",i),children:[(0,s.jsxs)("div",{className:"flex min-h-9 items-center gap-3",children:[(0,s.jsx)("h2",{className:"section-title min-w-0 flex-1",children:e}),a]}),t&&(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:t})]})}function p(){let{session:e}=(0,_.useSession)(),s=(0,i.useQueryClient)();return(0,a.useMutation)({mutationFn:s=>(0,c.runAs)(e,e=>e(s.sql,s.params)),onSuccess:()=>s.invalidateQueries({queryKey:["db"]})})}function f(){let e=(0,o.useRows)(["tracking-default"],m.TRACKING_DEFAULT),t=p(),a=e.data?.[0];if(!a)return null;let i=[["","By age","Up to 8 Light, up to 12 Structured, older Advanced."],...m.DEPTHS.map(e=>[e.key,e.label,`${e.hint} ${e.pace}.`])];return(0,s.jsxs)("fieldset",{className:"pt-4",children:[(0,s.jsx)("legend",{className:"text-[0.875rem] font-semibold",children:"How much classes track, unless a class chooses"}),(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Teachers can change it for their own class. Nothing is ever ranked or shown to other families."}),null!=t.error&&(0,s.jsx)("div",{className:"pt-2",children:(0,s.jsx)(d.ErrorState,{error:t.error})}),i.map(([e,i,n])=>(0,s.jsxs)("label",{className:"flex min-h-11 cursor-pointer items-start gap-3 py-1",children:[(0,s.jsx)("input",{type:"radio",name:"tracking-default",className:"mt-1 size-4 accent-[var(--color-accent)]",checked:(a.tracking_default??"")===e,onChange:()=>t.mutate({sql:m.SET_TRACKING_DEFAULT,params:[a.id,e||null]})}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"block text-[0.9375rem] font-medium",children:i}),(0,s.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:n})]})]},e||"age"))]})}function S(){let e=(0,o.useRows)(["tracking-default"],m.TRACKING_DEFAULT).data?.[0],n=(0,o.useRows)(["framework-templates"],m.TEMPLATES),l=(0,o.useRows)(["styles"],m.STYLES),[r,u]=t.useState(""),[h,p]=t.useState(""),[f,S]=t.useState(null),{session:w}=(0,_.useSession)(),g=(0,i.useQueryClient)(),b=(0,a.useMutation)({mutationFn:()=>(0,c.runAs)(w,s=>s(m.COPY_TEMPLATE,[e.id,r,h||null])),onSuccess:e=>{let s=e[0]?.added??0;S(s?`${s} skill${1===s?"":"s"} added. Rename or remove any below.`:"Nothing new to add: the list already has these skills."),g.invalidateQueries({queryKey:["db"]})}}),y=n.data?.find(e=>e.key===r);return e&&n.data?.length?(0,s.jsxs)("div",{className:"space-y-2 pt-4",children:[(0,s.jsx)("p",{className:"text-[0.875rem] font-semibold",children:"Start from a ready-made list"}),(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Ballet, Tap, Jazz, Contemporary, Street and Musical theatre. The copy is yours to change; only missing skills are added."}),(0,s.jsxs)("div",{className:"flex flex-wrap gap-2",children:[(0,s.jsxs)(d.Select,{"aria-label":"Ready-made list",value:r,onChange:e=>{u(e.target.value),S(null)},className:"h-10 w-auto min-w-0 flex-1 basis-48 text-[0.875rem]",children:[(0,s.jsx)("option",{value:"",children:"Choose a style"}),n.data.map(e=>(0,s.jsx)("option",{value:e.key,children:e.style},e.key))]}),(0,s.jsxs)(d.Select,{"aria-label":"Copy onto",value:h,onChange:e=>p(e.target.value),className:"h-10 w-auto min-w-0 flex-1 basis-48 text-[0.875rem]",children:[(0,s.jsx)("option",{value:"",children:y?`A style called ${y.style}`:"The style of that name"}),l.data?.map(e=>(0,s.jsx)("option",{value:e.id,children:e.name},e.id))]}),(0,s.jsx)(d.Button,{disabled:!r,loading:b.isPending,onClick:()=>b.mutate(),children:"Copy"})]}),y&&(0,s.jsxs)("p",{className:"text-[0.8125rem] text-ink-2",children:[y.summary," ",y.skills.map(e=>e.name).join(", "),"."]}),f&&(0,s.jsx)(d.StatusLine,{title:f}),null!=b.error&&(0,s.jsx)(d.ErrorState,{error:b.error})]}):null}function w(){let e=(0,o.useRows)(["skill-publish"],m.SKILL_PUBLISH),t=p(),a=e.data?.[0];return a?(0,s.jsxs)("fieldset",{className:"pt-4",children:[(0,s.jsx)("legend",{className:"text-[0.875rem] font-semibold",children:"When families see a new level"}),null!=t.error&&(0,s.jsx)("div",{className:"pt-2",children:(0,s.jsx)(d.ErrorState,{error:t.error})}),[["with_share","When the teacher shares it","Levels wait with the class feedback until the teacher taps Share. A mistake can be put right first."],["immediate","Straight away","Each level is visible to the family as soon as it is set."]].map(([e,i,n])=>(0,s.jsxs)("label",{className:"flex min-h-11 cursor-pointer items-start gap-3 py-1",children:[(0,s.jsx)("input",{type:"radio",name:"skill-publish",className:"mt-1 size-4 accent-[var(--color-accent)]",checked:a.skill_publish===e,onChange:()=>t.mutate({sql:m.SET_SKILL_PUBLISH,params:[a.id,e]})}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"block text-[0.9375rem] font-medium",children:i}),(0,s.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:n})]})]},e))]}):null}e.s(["ChipSettings",0,function(){let e=(0,o.useRows)(["chips"],m.CHIPS),a=p(),[i,r]=t.useState({});return(0,s.jsxs)(u,{children:[(0,s.jsx)(h,{title:"Feedback phrases",subtitle:"What teachers tap after class. Keep them short and kind. Teachers can keep their own set for a class."}),null!=a.error&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(d.ErrorState,{error:a.error})}),["standard","under_8"].map(t=>(0,s.jsxs)("div",{className:"pt-4",children:["under_8"===t&&(0,s.jsxs)("p",{className:"mb-1 text-[0.875rem] font-semibold",children:["For classes up to age 8 ",(0,s.jsx)("span",{className:"font-normal text-ink-3",children:"· simple words, a sticker each"})]}),(0,s.jsx)("div",{className:"grid gap-x-10 gap-y-6 pt-2 sm:grid-cols-2",children:["going_well","work_on"].map(o=>{let c=`${t}-${o}`;return(0,s.jsxs)("div",{children:[(0,s.jsx)("p",{className:"mb-2 font-semibold",children:"going_well"===o?"Going well":"To work on"}),(0,s.jsx)("div",{className:"flex flex-wrap gap-1.5",children:e.data?.filter(e=>e.kind===o&&(e.band??"standard")===t).map(e=>(0,s.jsxs)("span",{className:"inline-flex items-center gap-0.5 rounded-[var(--radius-md)] border border-line-strong bg-surface py-0.5 pl-2.5 pr-0.5 text-[0.875rem]",children:[e.sticker&&(0,s.jsx)("span",{"aria-hidden":!0,className:"mr-1",children:e.sticker}),e.label,(0,s.jsx)("button",{"aria-label":`Remove ${e.label}`,onClick:()=>a.mutate({sql:m.REMOVE_CHIP,params:[e.id]}),className:"grid size-8 place-items-center rounded-[var(--radius-sm)] text-ink-3 hover:bg-surface-2 hover:text-critical",children:(0,s.jsx)(l.X,{className:"size-3.5","aria-hidden":!0})})]},e.id))}),(0,s.jsxs)("form",{className:"mt-2 flex gap-1.5",onSubmit:e=>{e.preventDefault();let s=(i[c]??"").trim();s&&(a.mutate("standard"===t?{sql:m.ADD_CHIP,params:[o,s]}:{sql:m.ADD_YOUNG_CHIP,params:[o,s,""]}),r(e=>({...e,[c]:""})))},children:[(0,s.jsx)(d.Input,{"aria-label":`Add a ${"going_well"===o?"going well":"to work on"} phrase${"under_8"===t?" for young classes":""}`,placeholder:"Add a phrase",maxLength:40,value:i[c]??"",onChange:e=>r(s=>({...s,[c]:e.target.value})),className:"h-9 text-[0.875rem]"}),(0,s.jsx)(d.Button,{size:"sm",type:"submit","aria-label":"Add",children:(0,s.jsx)(n.Plus,{className:"size-4","aria-hidden":!0})})]})]},o)})})]},t))]})},"FrameworkSettings",0,function(){let e=(0,o.useRows)(["frameworks"],m.FRAMEWORKS),a=p(),[i,r]=t.useState({});return(0,s.jsxs)(u,{children:[(0,s.jsx)(h,{title:"Skills teachers assess",subtitle:"One list per style. Teachers set each child’s level; families and students see it."}),(0,s.jsx)(f,{}),(0,s.jsx)(w,{}),(0,s.jsx)(S,{}),e.isLoading&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(d.Skeleton,{className:"h-24"})}),null!=a.error&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(d.ErrorState,{error:a.error})}),(0,s.jsx)("div",{className:"grid gap-x-10 gap-y-6 pt-4 sm:grid-cols-2",children:e.data?.map(e=>(0,s.jsxs)("div",{className:"min-w-0",children:[(0,s.jsx)("p",{className:"border-b border-line pb-1.5 font-semibold",children:e.style??e.name}),(0,s.jsx)("ul",{className:"divide-y divide-line",children:e.skills.map(e=>(0,s.jsxs)("li",{className:"group flex min-h-10 items-center gap-1 text-[0.875rem]",children:[(0,s.jsx)("input",{"aria-label":`Rename ${e.name}`,defaultValue:e.name,onBlur:s=>s.target.value.trim()&&s.target.value.trim()!==e.name&&a.mutate({sql:m.RENAME_SKILL,params:[e.id,s.target.value]}),className:"min-w-0 flex-1 rounded-[var(--radius-sm)] bg-transparent px-1 py-1.5 hover:bg-surface-2 focus:bg-surface-2 focus:outline-none focus-visible:ring-2 focus-visible:ring-accent-line"}),(0,s.jsx)("button",{"aria-label":`Remove ${e.name}`,onClick:()=>a.mutate({sql:m.REMOVE_SKILL,params:[e.id]}),className:"grid size-9 place-items-center rounded-[var(--radius-sm)] text-ink-3 hover:bg-surface-2 hover:text-critical",children:(0,s.jsx)(l.X,{className:"size-3.5","aria-hidden":!0})})]},e.id))}),(0,s.jsxs)("form",{className:"mt-2 flex gap-1.5",onSubmit:s=>{s.preventDefault();let t=(i[e.id]??"").trim();t&&(a.mutate({sql:m.ADD_SKILL,params:[e.id,t]}),r(s=>({...s,[e.id]:""})))},children:[(0,s.jsx)(d.Input,{"aria-label":`Add a skill to ${e.style}`,placeholder:"Add a skill",value:i[e.id]??"",onChange:s=>r(t=>({...t,[e.id]:s.target.value})),className:"h-9 text-[0.875rem]"}),(0,s.jsx)(d.Button,{size:"sm",type:"submit","aria-label":"Add",children:(0,s.jsx)(n.Plus,{className:"size-4","aria-hidden":!0})})]})]},e.id))})]})},"SettingsHead",0,h,"SettingsSection",0,u])},45799,e=>{"use strict";var s=e.i(43476),t=e.i(71645),a=e.i(22016),i=e.i(54616),n=e.i(12598),l=e.i(64659),d=e.i(63059);let r=(0,e.i(75254).default)("sliders-horizontal",[["path",{d:"M10 5H3",key:"1qgfaw"}],["path",{d:"M12 19H3",key:"yhmn1j"}],["path",{d:"M14 3v4",key:"1sua03"}],["path",{d:"M16 17v4",key:"1q0r14"}],["path",{d:"M21 12h-9",key:"1o4lsq"}],["path",{d:"M21 19h-5",key:"1rlt1p"}],["path",{d:"M21 5h-7",key:"1oszz2"}],["path",{d:"M8 10v4",key:"tgpxqk"}],["path",{d:"M8 12H3",key:"a7s4jb"}]]);var o=e.i(13927),c=e.i(30224),_=e.i(31502),m=e.i(17658),u=e.i(85351),h=e.i(18565);function p(){return(0,s.jsx)("p",{className:"border-t border-line pt-3",children:(0,s.jsxs)("button",{type:"button",onClick:()=>(0,h.setAdvancedShown)(!1),"aria-expanded":!0,className:"inline-flex min-h-11 items-center gap-1 text-[0.8125rem] font-semibold text-ink-2 hover:text-ink hover:underline",children:[(0,s.jsx)(l.ChevronDown,{className:"size-4","aria-hidden":!0})," Hide advanced settings"]})})}let f=[{href:"/studio",title:"Details",does:"Your school’s name, contact details, waiting lists and consent wording."},{href:"/studio#places",title:"Places",does:"Where classes happen, and the rooms in each place."},{href:"/studio#terms",title:"Terms",does:"Term dates and breaks, so classes run on the right days."},{href:"/studio#teaching",title:"Teaching",does:"Dance styles, levels, the skills you track and how registers work."},{href:"/studio#money",title:"Money",does:"How families pay you, class packs and credit for missed classes."},{href:"/safeguarding",title:"Safeguarding",does:"Your safeguarding lead, concerns and staff checks."},{href:"/account",title:"Brand",does:"Your logo, colours and the look families see."},{href:"/account#plan",title:"Plan",does:"Your Swayvo plan and what it includes."},{href:"/account#people",title:"People and access",does:"Who can sign in, and what each person can do."}];e.s(["Advanced",0,function({children:e,what:t}){let{hide:a,simple:i,revealed:n,settled:l}=(0,h.useSimpleMode)();return l?a?(0,s.jsxs)("section",{"aria-label":"Advanced settings",className:"border-t border-line pt-4",children:[(0,s.jsxs)("p",{className:"text-[0.875rem] text-ink-2",children:[(0,s.jsx)(r,{className:"mr-1.5 inline size-4 align-[-0.15em] text-ink-3","aria-hidden":!0}),"Simpler mode keeps some settings out of the way here: ",t,". They still work, and nothing is lost."]}),(0,s.jsxs)("button",{type:"button",onClick:()=>(0,h.setAdvancedShown)(!0),"aria-expanded":!1,className:"mt-1 inline-flex min-h-11 items-center gap-1 text-[0.875rem] font-semibold text-accent-text hover:underline",children:[(0,s.jsx)(d.ChevronRight,{className:"size-4","aria-hidden":!0})," Show advanced settings"]})]}):(0,s.jsxs)(s.Fragment,{children:[e,i&&n&&(0,s.jsx)(p,{})]}):null},"SETTINGS_MAP",0,f,"SchoolProfileCard",0,function(){let{session:e}=(0,_.useSession)(),a=(0,n.useQueryClient)(),l=(0,o.useRows)(["school-profile"],h.PROFILE),d=l.data?.[0],[r,p]=t.useState(null),[f,S]=t.useState(null),[w,g]=t.useState(null),[b,y]=t.useState(!1),k=r??d?.school_size??null,x=f??d?.school_offers??[],$=w??(d?.school_size?d.simple_mode:"large"!==k),E=(0,i.useMutation)({mutationFn:()=>(0,c.runAs)(e,e=>e("select app.set_school_profile($1, $2::text[], $3)",[k,x,$])),onSuccess:()=>{y(!0),p(null),S(null),g(null),a.invalidateQueries({queryKey:["db"]})}}),v=null!=r||null!=f||null!=w;return(0,s.jsxs)(u.SettingsSection,{"aria-labelledby":"sp-h",children:[(0,s.jsx)(u.SettingsHead,{title:(0,s.jsx)("span",{id:"sp-h",children:"Your school"}),subtitle:"What kind of school you are decides what Swayvo shows first. Change it whenever you like."}),l.isPending&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(m.Skeleton,{className:"h-24"})}),l.isSuccess&&(0,s.jsxs)("div",{className:"space-y-5 pt-4",children:[(0,s.jsxs)("div",{children:[(0,s.jsx)("p",{id:"sp-size",className:"mb-2 text-[0.875rem] font-semibold",children:"Size"}),(0,s.jsx)(m.Choice,{label:"Size of your school",layout:"stack",value:k,onChange:e=>{p(e),null==w&&g("large"!==e),y(!1)},options:h.SIZES})]}),(0,s.jsxs)("div",{children:[(0,s.jsxs)("p",{className:"mb-2 text-[0.875rem] font-semibold",children:["You also do ",(0,s.jsx)("span",{className:"font-normal text-ink-3",children:"(optional)"})]}),(0,s.jsx)(m.Choice,{label:"You also do",multiple:!0,value:x,onChange:e=>{S(e),y(!1)},options:h.OFFERS})]}),(0,s.jsxs)("label",{className:"flex min-h-11 items-start gap-2.5 text-[0.9062rem]",children:[(0,s.jsx)("input",{type:"checkbox",className:"mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]",checked:$,onChange:e=>{g(e.target.checked),y(!1)}}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"font-semibold",children:"Simpler mode"}),(0,s.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:"Keeps advanced tools out of the way: other sites, billing runs and discount rules, automations, the Xero file, timetable sharing and legal holds. They still work and nothing is deleted; anyone in the office can show them with “Show advanced settings”. Safeguarding basics are always shown."})]})]}),(0,s.jsxs)("div",{className:"flex flex-wrap items-center gap-3",children:[(0,s.jsx)(m.Button,{size:"sm",variant:"primary",disabled:!k||!v&&!!d?.school_size,loading:E.isPending,onClick:()=>E.mutate(),children:"Save"}),b&&!v&&(0,s.jsx)(m.StatusLine,{title:"Saved",live:!0})]}),null!=E.error&&(0,s.jsx)(m.ErrorState,{error:E.error})]})]})},"SettingsMap",0,function(){return(0,s.jsxs)(u.SettingsSection,{"aria-labelledby":"sm-h",children:[(0,s.jsx)(u.SettingsHead,{title:(0,s.jsx)("span",{id:"sm-h",children:"All settings"}),subtitle:"Each section in one line"}),(0,s.jsx)("ul",{className:"divide-y divide-line",children:f.map(e=>(0,s.jsx)("li",{children:(0,s.jsxs)(a.default,{href:e.href,className:"flex min-h-12 items-baseline gap-3 py-2.5 hover:bg-surface-2/60",children:[(0,s.jsx)("span",{className:"w-32 shrink-0 font-semibold",children:e.title}),(0,s.jsx)("span",{className:"min-w-0 flex-1 text-[0.875rem] text-ink-2",children:e.does}),(0,s.jsx)(d.ChevronRight,{className:"size-4 shrink-0 self-center text-ink-3","aria-hidden":!0})]})},e.href))})]})}],45799)},29074,e=>{"use strict";let s=`
select c.id, c.name, ds.name as style, ds.colour, lv.name as level,
       st.display_name as teacher, l.name as location, r.name as room,
       c.day_of_week, c.start_time, c.duration_min, c.capacity,
       app.class_enrolled_count(c.id) as enrolled,
       app.class_waitlist_count(c.id) as waiting,
       round(100.0 * app.class_enrolled_count(c.id) / nullif(c.capacity,0))::int as pct,
       c.age_min, c.age_max, c.price_minor, c.trials_enabled, c.term_id, c.pricing::text as pricing,
       (select count(*)::int from class_session cs
         where cs.class_id = c.id and cs.deleted_at is null
           and cs.starts_at > now() and cs.status = 'scheduled') as sessions_left
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
  left join level lv on lv.id = c.level_id
  left join staff_member st on st.id = c.teacher_id
  left join location l on l.id = c.location_id
  left join room r on r.id = c.room_id
 where c.deleted_at is null
 order by c.day_of_week, c.start_time`,t=`
select s.id, e.id as enrolment_id, s.first_name, s.last_name, s.date_of_birth, e.started_on,
       -- A planned move (UR-52): leaving on ended_on, or joining on started_on.
       case when e.moved_to is not null then e.ended_on end as leaving_on,
       (select c2.name from enrolment e2 join class c2 on c2.id = e2.class_id where e2.id = e.moved_to) as leaving_to,
       case when e.moved_from is not null and e.started_on > current_date then e.started_on end as joining_on,
       f.name as family_name, f.id as family_id,
       coalesce((select m.requires_alert from medical_record m
                  where m.student_id = s.id and m.deleted_at is null), false) as has_alert,
       (select round(100.0 * count(*) filter (where ar.status in ('present','late'))
                     / nullif(count(*),0))::int
          from attendance_record ar
          join class_session cs on cs.id = ar.session_id and cs.class_id = e.class_id
         where ar.student_id = s.id and ar.deleted_at is null) as attendance_pct
  from enrolment e
  join student s on s.id = e.student_id
  join family f on f.id = s.family_id
 where e.class_id = $1 and e.status = 'active' and e.deleted_at is null
 order by s.last_name, s.first_name`,a=`
select w.id, (row_number() over (order by w.position))::int as position, w.status, w.offer_expires_at,
       s.first_name, s.last_name, s.date_of_birth, f.name as family_name
  from waitlist_entry w
  join student s on s.id = w.student_id
  join family f on f.id = s.family_id
 where w.class_id = $1 and w.status in ('waiting','offered') and w.deleted_at is null
 order by w.position`,i=`
select
  count(*)::int as total,
  count(*) filter (where stage in ('trial_booked','trial_attended','trial_missed','enrolled'))::int as booked,
  count(*) filter (where stage in ('trial_attended','enrolled'))::int as attended,
  count(*) filter (where stage = 'enrolled')::int as converted,
  count(*) filter (where stage = 'closed_lost')::int as lost
from enquiry where deleted_at is null`,n=`
select e.id, e.stage, e.contact_name, e.contact_email, e.contact_phone,
       e.child_name, e.child_dob, e.source, e.next_action_on, e.created_at,
       c.name as class_name, ds.colour, e.interest_class_id, e.student_id, e.closed_reason,
       exists (select 1 from trial t where t.enquiry_id = e.id and t.deleted_at is null
                 and t.status in ('requested','booked')) as live_trial,
       (select cs.starts_at from trial t join class_session cs on cs.id = t.session_id
         where t.enquiry_id = e.id and t.deleted_at is null and t.status in ('requested','booked')
         order by cs.starts_at limit 1) as trial_starts_at
  from enquiry e
  left join class c on c.id = e.interest_class_id
  left join dance_style ds on ds.id = c.dance_style_id
 where e.deleted_at is null
 order by
   array_position(array['trial_attended','follow_up','trial_booked','trial_requested',
                        'enquiry','trial_missed','enrolled','closed_lost']::text[], e.stage::text),
   e.next_action_on nulls last`,l=`
select l.id, l.name, l.address_line1, l.city, l.postcode,
       (select count(*)::int from room r where r.location_id = l.id and r.deleted_at is null) as rooms,
       (select count(*)::int from class c where c.location_id = l.id and c.deleted_at is null) as classes
  from location l where l.deleted_at is null order by l.name`,d=`select r.id, r.name, r.location_id, r.capacity, l.name as location
                            from room r join location l on l.id = r.location_id
                           where r.deleted_at is null order by l.name, r.name`,r=`select id, display_name from staff_member
                           where deleted_at is null and status = 'active' order by display_name`,o=`select id, name, starts_on, ends_on from term
                            where deleted_at is null and status <> 'archived'
                            order by starts_on desc`,c=`
insert into class (studio_id, term_id, dance_style_id, level_id, location_id, room_id,
                   teacher_id, name, day_of_week, start_time, duration_min, capacity,
                   age_min, age_max, price_minor, pricing, trials_enabled, waitlist_enabled,
                   visibility, trial_price_minor, assistant_id, prerequisites,
                   description, trial_needs_approval)
select t.studio_id, t.id, $2, $3, $4, $5, $6, $7, $8, $9::time, $10, $11,
       $12, $13, $14, $18::pricing_model, $15, $16, $17::class_visibility,
       $19, $20, nullif(btrim($21), ''), nullif(btrim($22), ''), $23
  from term t where t.id = $1
returning id`,_=`
update class set dance_style_id = $2, level_id = $3, location_id = $4, room_id = $5,
                 teacher_id = $6, name = $7, day_of_week = $8, start_time = $9::time,
                 duration_min = $10, capacity = $11, age_min = $12, age_max = $13,
                 price_minor = $14, trials_enabled = $15, waitlist_enabled = $16,
                 visibility = $17::class_visibility, pricing = $18::pricing_model,
                 trial_price_minor = $19, assistant_id = $20, prerequisites = nullif(btrim($21), ''),
                 description = nullif(btrim($22), ''), trial_needs_approval = $23, updated_at = now()
 where id = $1
returning id`,m=`
select c.id, c.name, c.term_id, c.dance_style_id, c.level_id, c.location_id, c.room_id,
       c.teacher_id, c.day_of_week, c.start_time, c.duration_min, c.capacity,
       c.age_min, c.age_max, c.price_minor, c.trials_enabled, c.waitlist_enabled,
       c.visibility::text as visibility, c.pricing::text as pricing, c.trial_price_minor,
       c.assistant_id, c.prerequisites, c.description, c.trial_needs_approval,
       (select count(*)::int from class_session cs
         where cs.class_id = c.id and cs.deleted_at is null and cs.starts_at > now()) as future_sessions
  from class c where c.id = $1 and c.deleted_at is null`,u=`
insert into enrolment (studio_id, class_id, student_id, status, started_on, note, created_by)
select c.studio_id, c.id, $2, 'active', coalesce($3::date, current_date),
       nullif(btrim($4),''), auth.uid()
  from class c where c.id = $1
returning id`,h=`
insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
select c.studio_id, c.id, $2, 'waiting', 0, nullif(btrim($3),'')
  from class c where c.id = $1
returning id, position`,p=`
select c.id, c.name, app.class_enrolled_count(c.id) as enrolled, c.capacity
  from class c where c.deleted_at is null order by c.day_of_week, c.start_time`,f=`
select c.id, c.name, c.day_of_week, c.start_time, c.age_min, c.age_max, c.price_minor, c.pricing::text as pricing,
       c.capacity, app.class_free_places(c.id) as free
  from class c
 where c.deleted_at is null and c.id <> $1
   and c.term_id in (select t.id from term t where t.deleted_at is null and t.status <> 'archived')
 order by c.day_of_week, c.start_time`,S=`
select e.id as enrolment_id, c.id as class_id, c.name, c.day_of_week, c.start_time, c.price_minor, c.pricing::text as pricing,
       case when e.moved_to is not null then e.ended_on end as leaving_on,
       case when e.moved_from is not null and e.started_on > current_date then e.started_on end as joining_on
  from enrolment e join class c on c.id = e.class_id
 where e.student_id = $1 and e.status = 'active' and e.deleted_at is null
 order by c.day_of_week, c.start_time`,w=`
select t.id, t.status::text as status, cs.starts_at, c.name as class_name,
       case when s.id is null then null
            else s.first_name || ' ' || s.last_name end as student_name,
       s.id as student_id, e.contact_name, t.enquiry_id
  from trial t
  join class c on c.id = t.class_id
  left join class_session cs on cs.id = t.session_id
  left join student s on s.id = t.student_id
  left join enquiry e on e.id = t.enquiry_id
 where t.deleted_at is null
 order by (t.status in ('requested','booked')) desc, cs.starts_at nulls last`,g=`
select cs.id, cs.starts_at
  from class_session cs
 where cs.class_id = $1 and cs.deleted_at is null
   and cs.starts_at > now() and cs.status = 'scheduled'
 order by cs.starts_at limit 8`,b=`
select s.id, s.first_name, s.last_name, s.date_of_birth, f.name as family_name
  from student s
  join family f on f.id = s.family_id
 where s.deleted_at is null and s.left_on is null
   and not exists (select 1 from enrolment e
                    where e.student_id = s.id and e.class_id = $1
                      and e.status = 'active' and e.deleted_at is null)
 order by s.last_name, s.first_name`,y=`
select app.class_free_places($1) as free, app.class_live_offers($1) as offers,
       (select waitlist_offer_days from studio s join class c on c.studio_id = s.id where c.id = $1) as offer_days`,k=`
select n.id, n.body, n.created_at, u.full_name as author
  from enquiry_note n left join user_account u on u.id = n.created_by
 where n.enquiry_id = $1 and n.deleted_at is null
 order by n.created_at desc, n.id`,x=`
update enquiry set stage = $2::enquiry_stage, updated_at = now(),
       next_action_on = $3::date
 where id = $1
returning id`,$=`
select t.id, t.name, t.starts_on, t.ends_on, current_date between t.starts_on and t.ends_on as current,
       (select count(*)::int from class c where c.term_id = t.id and c.deleted_at is null) as classes
  from term t where t.deleted_at is null and t.status <> 'archived' order by t.starts_on desc`,E=`
insert into enquiry (studio_id, contact_name, contact_phone, contact_email, child_name, child_dob,
                     interest_class_id, source, next_action_on, created_by)
select s.id, btrim($1), nullif(btrim($2), ''), nullif(lower(btrim($3)), ''), nullif(btrim($4), ''), $5::date,
       $6::uuid, $7, coalesce($8::date, current_date + 2), auth.uid()
  from studio s where s.deleted_at is null and app.is_admin(s.id) limit 1
returning id`,v=`
update class set level_note = nullif(btrim($2), ''), what_to_bring = nullif(btrim($3), ''), updated_at = now()
 where id = $1 returning id`;e.s(["ACCEPT_PLACE",0,"select app.accept_waitlist_place($1) as enrolment_id","ADD_ENQUIRY_NOTE",0,"select app.add_enquiry_note($1, $2, $3::date) as id","BOOK_TRIAL",0,"select app.book_trial($1, $2, $3::jsonb) as id","CANCEL_MOVE",0,"select app.cancel_class_move($1)","CLASSES",0,s,"CLASS_CANDIDATES",0,"select * from app.class_candidates($1) where not enrolled and not waiting","CLASS_FOR_EDIT",0,m,"CLASS_FREE",0,y,"CLASS_OPTIONS",0,p,"CLASS_PUBLIC_EXTRA",0,"select level_note, what_to_bring from class where id = $1","CLASS_ROSTER",0,t,"CLASS_SESSIONS_AHEAD",0,g,"CLASS_WAITLIST",0,a,"CLOSE_ENQUIRY",0,"select app.close_enquiry($1, $2) as ok","CONVERT_TRIAL",0,"select app.convert_trial($1, $2) as enrolment_id","COPY_CLASSES",0,"select app.copy_classes($1::uuid[], $2, $3) as r","CREATE_CLASS",0,c,"CREATE_ENQUIRY",0,E,"DECLINE_PLACE",0,"select app.decline_waitlist_place($1, $2) as ok","ENQUIRIES",0,n,"ENQUIRY_NOTES",0,k,"ENROL",0,u,"ENROLLABLE_STUDENTS",0,b,"FUNNEL",0,i,"GENERATE_SESSIONS",0,"select app.generate_class_sessions($1) as made","JOIN_WAITLIST",0,h,"LEVELS",0,"select id, name from level where deleted_at is null order by sort_order, name","LOCATIONS",0,l,"MOVE_OPTIONS",0,f,"MOVE_PREVIEW",0,"select * from app.move_preview($1, $2, $3::date)","OFFER_PLACE",0,"select app.offer_waitlist_place($1, $2) as ok","OPEN_TERMS",0,o,"RESCHEDULE_CLASS",0,"select app.reschedule_class($1) as net","ROOMS",0,d,"SET_CLASS_PUBLIC_EXTRA",0,v,"SET_ENQUIRY_FOLLOW_UP",0,"select app.set_enquiry_follow_up($1, $2::date) as ok","SET_ENQUIRY_STAGE",0,x,"STUDENT_PLACES",0,S,"STYLES",0,"select id, name, colour from dance_style where deleted_at is null order by name","TEACHERS",0,r,"TERM_PREVIEW",0,"select app.term_transition_preview($1::uuid[], $2, $3) as p","TERM_TABS",0,$,"TRANSFER",0,"select app.transfer_enrolment($1, $2, $3, $4::date) as id","TRIALS",0,w,"TRIAL_OUTCOME",0,"select app.record_trial_outcome($1, $2, $3) as ok","UPDATE_CLASS",0,_,"WITHDRAW",0,"select app.withdraw_enrolment($1, $2) as offered"])},36261,e=>{"use strict";let s=`select id, kind, label, position, band, sticker from feedback_chip where class_id is null
                       order by band, kind, position, label`,t=`
insert into feedback_chip (studio_id, kind, label, position)
select m.studio_id, $1, btrim($2), coalesce((select max(position) + 1 from feedback_chip where kind = $1 and class_id is null and band = 'standard'), 1)
  from membership m where m.user_id = auth.uid() and m.role in ('owner', 'admin') and m.deleted_at is null limit 1 returning id`,a=`
insert into feedback_chip (studio_id, kind, label, position, band, sticker)
select m.studio_id, $1, btrim($2), coalesce((select max(position) + 1 from feedback_chip where kind = $1 and class_id is null and band = 'under_8'), 1),
       'under_8', nullif(btrim($3), '')
  from membership m where m.user_id = auth.uid() and m.role in ('owner', 'admin') and m.deleted_at is null limit 1 returning id`,i=[{key:"notes",label:"Light",hint:"Recreational. Goals and encouragement only; no levels or marks shown to the child.",pace:"Feedback once a term"},{key:"notes_skills",label:"Structured",hint:"Skills and current levels, alongside notes and goals.",pace:"Feedback every few weeks"},{key:"full",label:"Advanced",hint:"Competitive. Full skills, levels over time and more frequent reviews.",pace:"Feedback after each class"}],n=`select c.id, c.tracking_depth, app.class_depth(c.id) as depth, c.age_min, c.age_max,
       app.default_class_depth(c.id) as default_depth from class c where c.id = $1`,l=`
select f.id, f.name, ds.name as style,
       coalesce((select jsonb_agg(jsonb_build_object('id', fs.id, 'name', fs.name, 'position', fs.position) order by fs.position)
                   from framework_skill fs where fs.framework_id = f.id and fs.deleted_at is null), '[]') as skills
  from skill_framework f left join dance_style ds on ds.id = f.dance_style_id
 where f.deleted_at is null order by ds.name`,d=`
insert into framework_skill (studio_id, framework_id, name, position)
select f.studio_id, f.id, btrim($2), coalesce((select max(position) + 1 from framework_skill where framework_id = f.id), 1)
  from skill_framework f where f.id = $1 returning id`,r=`
with cs as (select id, class_id, starts_at from class_session where id = $1),
kids as (
  select e.student_id, null::text as visiting, 0 as pri from cs
    join enrolment e on e.class_id = cs.class_id and e.deleted_at is null
         and (e.status = 'active' or e.ended_on >= cs.starts_at::date)
  union all
  select t.student_id, 'trial', 1 from cs join trial t on t.session_id = cs.id and t.student_id is not null
         and t.deleted_at is null and t.status in ('booked', 'attended', 'converted')
  union all
  select d.student_id, 'drop_in', 2 from cs join drop_in_booking d on d.session_id = cs.id and d.status = 'booked'
),
one as (select distinct on (student_id) student_id, visiting from kids order by student_id, pri)
select s.id as student_id, s.first_name, s.last_name, a.status::text as status, one.visiting,
       f.going_well, f.work_on, f.shared_at is not null as shared, f.edited_at,
       f.going_well_chips, f.work_on_chips, f.note, f.work_on_note, f.work_on_resource_id
  from one
  join cs on true
  join student s on s.id = one.student_id and s.deleted_at is null
  left join attendance_record a on a.session_id = cs.id and a.student_id = s.id and a.deleted_at is null
  left join feedback_note f on f.session_id = cs.id and f.student_id = s.id and f.deleted_at is null
-- One order everywhere, the register's: by last name. It must not move
 -- between saves (round 2 panel), so nothing that changes is in it.
 order by s.last_name, s.first_name, s.id`,o=`
select f.student_id, f.going_well_chips, f.work_on_chips, p.starts_at
  from class_session me
  join lateral (select cs.id, cs.starts_at from class_session cs
                 where cs.class_id = me.class_id and cs.starts_at < me.starts_at and cs.deleted_at is null
                   and exists (select 1 from feedback_note f2 where f2.session_id = cs.id and f2.deleted_at is null)
                 order by cs.starts_at desc limit 1) p on true
  join feedback_note f on f.session_id = p.id and f.deleted_at is null
 where me.id = $1`,c=`
select f.id, f.going_well, f.work_on, coalesce(cs.starts_at, f.shared_at, f.created_at) as at, c.name as class_name,
       f.shared_at is not null as shared, r.title as resource_title
  from feedback_note f
  left join class_session cs on cs.id = f.session_id
  left join class c on c.id = f.class_id
  left join resource r on r.id = f.work_on_resource_id and r.deleted_at is null
 where f.student_id = $1 and f.deleted_at is null and (f.going_well is not null or f.work_on is not null)
   and f.session_id is distinct from $2::uuid
 order by coalesce(cs.starts_at, f.created_at) desc limit 1`,_=`
select r.id, r.student_id, s.first_name || ' ' || s.last_name as student_name, c.name as class_name, t.name as term_name,
       r.summary, r.comment, r.status, r.shared_at
  from progress_report r join student s on s.id = r.student_id join term t on t.id = r.term_id
  left join class c on c.id = r.class_id
 where r.class_id = $1 and r.deleted_at is null order by s.first_name`,m=`
select r.id, r.student_id, s.first_name || ' ' || s.last_name as student_name, c.name as class_name, t.name as term_name,
       r.summary, r.comment, r.status, r.shared_at
  from progress_report r join student s on s.id = r.student_id join term t on t.id = r.term_id
  left join class c on c.id = r.class_id
 where r.deleted_at is null and r.status = 'shared' order by r.shared_at desc`,u=`select id, student_id, text, status, review_note, created_at, skill_id, resource_id, achieved_at from student_goal
                       where student_id = $1 and deleted_at is null order by created_at desc`,h=`insert into student_goal (student_id, text, status, proposed_by, skill_id, resource_id)
  values ($1, btrim($2), $3, auth.uid(), $4::uuid, $5::uuid) returning id`,p=`
select r.id, r.mood, r.text, r.created_at, c.name as class_name, g.text as goal from student_reflection r
  left join class_session cs on cs.id = r.session_id left join class c on c.id = cs.class_id
  left join student_goal g on g.id = r.goal_id
 where r.student_id = $1 and r.deleted_at is null order by r.created_at desc limit 20`,f=`
select cs.id, c.name, cs.starts_at from attendance_record a join class_session cs on cs.id = a.session_id
  join class c on c.id = cs.class_id
 where a.student_id = app.student_self_id() and a.status in ('present', 'late') and a.deleted_at is null
   and cs.starts_at > now() - interval '14 days'
   and not exists (select 1 from student_reflection r where r.session_id = cs.id and r.deleted_at is null)
 order by cs.starts_at desc limit 5`,S=`
select c.id, c.name, ds.name as style, app.class_depth(c.id) as depth,
       exists (select 1 from skill_framework f join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null
                where f.deleted_at is null and f.dance_style_id = c.dance_style_id)
       and exists (select 1 from enrolment e where e.class_id = c.id and e.status = 'active' and e.deleted_at is null) as has_skills
  from class c left join dance_style ds on ds.id = c.dance_style_id
 where c.deleted_at is null and c.id in (select app.teacher_class_ids())
 order by ds.name nulls last, c.name`,w=`
select g.id, g.student_id, g.text, g.status, g.skill_id, g.resource_id, k.name as skill, r.title as resource_title
  from student_goal g
  left join framework_skill k on k.id = g.skill_id
  left join resource r on r.id = g.resource_id and r.deleted_at is null
 where g.deleted_at is null and g.status in ('proposed', 'agreed')
   and g.student_id in (select a.student_id from attendance_record a where a.session_id = $1 and a.deleted_at is null)
 order by g.created_at`,g=`select id, name, starts_on, ends_on from term where deleted_at is null and starts_on <= current_date + 30
                       order by starts_on desc limit 8`;e.s(["ADD_CHIP",0,t,"ADD_CLASS_CHIP",0,"select app.add_class_chip($1, $2, $3, $4) as id","ADD_GOAL",0,h,"ADD_REFLECTION",0,"select app.add_reflection($1, $2, $3, $4::uuid) as id","ADD_SKILL",0,d,"ADD_YOUNG_CHIP",0,a,"CHIPS",0,s,"CLASS_CHIPS",0,"select * from app.class_chips($1)","CLASS_DEPTH",0,n,"CLASS_PROGRESS",0,"select * from app.class_progress($1)","CLASS_REPORTS",0,_,"COPY_TEMPLATE",0,"select * from app.copy_framework_template($1, $2, $3::uuid)","DEPTHS",0,i,"DEV_SUMMARY",0,"select app.development_summary($1, $2::uuid) as s","DRAFT_REPORTS",0,"select app.draft_class_reports($1) as n","FEEDBACK_TO_FINISH",0,"select * from app.my_feedback_to_finish()","FRAMEWORKS",0,l,"GOALS",0,u,"LAST_FEEDBACK",0,c,"LEVELS",0,[{key:"not_started",label:"Not started",short:"–"},{key:"developing",label:"Developing",short:"D"},{key:"secure",label:"Secure",short:"S"},{key:"mastered",label:"Mastered",short:"M"}],"MILESTONES",0,"select id, kind, title, reached_on from milestone where student_id = $1 order by reached_on desc","MOODS",0,["😣","😕","😐","🙂","🤩"],"MY_PROGRESS_CLASSES",0,S,"MY_RECENT_CLASSES",0,f,"MY_REPORTS",0,m,"NOW_WORKING_ON",0,"select app.now_working_on($1) as w","PREVIOUS_SESSION_CHIPS",0,o,"PROPOSE_GOAL",0,"insert into student_goal (student_id, text, status, proposed_by) values ($1, btrim($2), $3, auth.uid()) returning id","RECORD_SKILL",0,"select app.record_skill($1, $2, $3::assessment_level, $4) as id","REFLECTIONS",0,p,"REMOVE_CHIP",0,"select app.soft_delete('feedback_chip', $1)","REMOVE_CLASS_CHIP",0,"select app.remove_class_chip($1, $2, $3) as ok","REMOVE_SKILL",0,"select app.soft_delete('framework_skill', $1)","RENAME_SKILL",0,"update framework_skill set name = btrim($2), updated_at = now() where id = $1 returning id","RESET_CLASS_CHIPS",0,"select app.reset_class_chips($1) as n","SAVE_CLASS_FEEDBACK",0,"select app.save_class_feedback($1, $2::jsonb, $3) as n","SESSION_COMMENT",0,"select app.session_class_comment($1) as comment","SESSION_FEEDBACK",0,r,"SESSION_GOALS",0,w,"SET_CLASS_DEPTH",0,"select app.set_class_depth($1, $2) as depth","SET_GOAL",0,"update student_goal set status = $2, review_note = coalesce(nullif(btrim($3), ''), review_note), updated_at = now() where id = $1 returning id","SET_GOAL_LINKS",0,"update student_goal set skill_id = $2::uuid, resource_id = $3::uuid, updated_at = now() where id = $1 returning id","SET_REPORT_COMMENT",0,"update progress_report set comment = nullif(btrim($2), ''), updated_at = now() where id = $1 returning id","SET_SESSION_COMMENT",0,"select app.set_session_comment($1, $2) as comment","SET_SKILL_DEMO",0,"select app.set_skill_demo($1, nullif(btrim($2), ''))","SET_SKILL_PUBLISH",0,"select app.set_skill_publish($1, $2) as mode","SET_SKILL_TRACKING",0,"select app.set_skill_tracking($1, $2) as tracked","SET_SUPPORT_NOTE",0,"select app.set_support_note($1, $2) as ok","SET_TRACKING_DEFAULT",0,"select app.set_tracking_default($1, $2) as depth","SHARE_REPORTS",0,"select app.share_reports($1::uuid[]) as n","SHARE_SESSION_FEEDBACK",0,"select app.share_session_feedback($1) as n","SHARE_SKILLS",0,"select app.share_skills($1) as n","SKILL_DEMOS",0,"select id, demo_url from framework_skill where demo_url is not null and deleted_at is null","SKILL_HISTORY",0,"select * from app.skill_history($1)","SKILL_PUBLISH",0,"select id, skill_publish from studio where id in (select app.studio_ids()) limit 1","STUDENT_SKILLS",0,"select * from app.student_skills($1)","STYLES",0,"select id, name from dance_style where deleted_at is null order by sort_order, name","SUPPORT_NEEDS",0,"select * from app.support_needs()","TEMPLATES",0,"select key, style, name, summary, skills from framework_template order by position","TERMS",0,g,"TIMELINE",0,"select * from app.student_timeline($1) limit 200","TRACKING_DEFAULT",0,"select id, tracking_default from studio where id in (select app.studio_ids()) limit 1","UNSHARED_SKILLS",0,"select count(*)::int as n from skill_assessment where student_id = $1 and published_at is null and deleted_at is null","depthLabel",0,e=>i.find(s=>s.key===e)?.label??"Advanced"])}]);