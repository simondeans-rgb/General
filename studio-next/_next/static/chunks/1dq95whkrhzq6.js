(globalThis.TURBOPACK||(globalThis.TURBOPACK=[])).push(["object"==typeof document?document.currentScript:void 0,71689,e=>{"use strict";let s=(0,e.i(75254).default)("arrow-left",[["path",{d:"m12 19-7-7 7-7",key:"1l729n"}],["path",{d:"M19 12H5",key:"x3x0zl"}]]);e.s(["ArrowLeft",0,s],71689)},72520,e=>{"use strict";let s=(0,e.i(75254).default)("arrow-right",[["path",{d:"M5 12h14",key:"1ays0h"}],["path",{d:"m12 5 7 7-7 7",key:"xquz4c"}]]);e.s(["ArrowRight",0,s],72520)},64659,e=>{"use strict";let s=(0,e.i(75254).default)("chevron-down",[["path",{d:"m6 9 6 6 6-6",key:"qrunsl"}]]);e.s(["ChevronDown",0,s],64659)},63059,e=>{"use strict";let s=(0,e.i(75254).default)("chevron-right",[["path",{d:"m9 18 6-6-6-6",key:"mthhwq"}]]);e.s(["ChevronRight",0,s],63059)},7233,e=>{"use strict";let s=(0,e.i(75254).default)("plus",[["path",{d:"M5 12h14",key:"1ays0h"}],["path",{d:"M12 5v14",key:"s699le"}]]);e.s(["Plus",0,s],7233)},14764,e=>{"use strict";let s=(0,e.i(75254).default)("send",[["path",{d:"M14.536 21.686a.5.5 0 0 0 .937-.024l6.5-19a.496.496 0 0 0-.635-.635l-19 6.5a.5.5 0 0 0-.024.937l7.93 3.18a2 2 0 0 1 1.112 1.11z",key:"1ffxy3"}],["path",{d:"m21.854 2.147-10.94 10.939",key:"12cjpa"}]]);e.s(["Send",0,s],14764)},49096,e=>{"use strict";var s=e.i(43476),t=e.i(22016),a=e.i(7233),i=e.i(17658),n=e.i(45060);e.s(["PrimaryAction",0,function({label:e,onClick:l,href:r,icon:d=a.Plus,className:o}){let c=(0,s.jsxs)(s.Fragment,{children:[(0,s.jsx)(d,{className:"size-4","aria-hidden":!0}),(0,s.jsx)("span",{className:"hidden sm:inline",children:e})]}),_=(0,n.cn)("min-w-11 [@media(pointer:coarse)]:h-11",o);return r?(0,s.jsx)(t.default,{href:r,"aria-label":e,className:(0,n.cn)("inline-flex h-9 items-center justify-center gap-2 rounded-[var(--radius-md)] bg-accent px-3 text-[0.8125rem] font-semibold text-on-accent hover:bg-accent-hover",_),children:c}):(0,s.jsx)(i.Button,{size:"sm",variant:"primary","aria-label":e,onClick:l,className:_,children:c})}])},85351,e=>{"use strict";var s=e.i(43476),t=e.i(71645),a=e.i(54616),i=e.i(12598),n=e.i(7233),l=e.i(37727),r=e.i(17658),d=e.i(45060),o=e.i(13927),c=e.i(30224),_=e.i(31502),u=e.i(36261);function m({className:e,children:t,...a}){return(0,s.jsx)("section",{...a,className:(0,d.cn)("min-w-0",e),children:t})}function h({title:e,subtitle:t,action:a,className:i}){return(0,s.jsxs)("div",{className:(0,d.cn)("border-b-2 border-ink pb-2",i),children:[(0,s.jsxs)("div",{className:"flex min-h-9 items-center gap-3",children:[(0,s.jsx)("h2",{className:"section-title min-w-0 flex-1",children:e}),a]}),t&&(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:t})]})}function p(){let{session:e}=(0,_.useSession)(),s=(0,i.useQueryClient)();return(0,a.useMutation)({mutationFn:s=>(0,c.runAs)(e,e=>e(s.sql,s.params)),onSuccess:()=>s.invalidateQueries({queryKey:["db"]})})}function f(){let e=(0,o.useRows)(["tracking-default"],u.TRACKING_DEFAULT),t=p(),a=e.data?.[0];if(!a)return null;let i=[["","By age","Up to 8 Light, up to 12 Structured, older Advanced."],...u.DEPTHS.map(e=>[e.key,e.label,`${e.hint} ${e.pace}.`])];return(0,s.jsxs)("fieldset",{className:"pt-4",children:[(0,s.jsx)("legend",{className:"text-[0.875rem] font-semibold",children:"How much classes track, unless a class chooses"}),(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Teachers can change it for their own class. Nothing is ever ranked or shown to other families."}),null!=t.error&&(0,s.jsx)("div",{className:"pt-2",children:(0,s.jsx)(r.ErrorState,{error:t.error})}),i.map(([e,i,n])=>(0,s.jsxs)("label",{className:"flex min-h-11 cursor-pointer items-start gap-3 py-1",children:[(0,s.jsx)("input",{type:"radio",name:"tracking-default",className:"mt-1 size-4 accent-[var(--color-accent)]",checked:(a.tracking_default??"")===e,onChange:()=>t.mutate({sql:u.SET_TRACKING_DEFAULT,params:[a.id,e||null]})}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"block text-[0.9375rem] font-medium",children:i}),(0,s.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:n})]})]},e||"age"))]})}function b(){let e=(0,o.useRows)(["tracking-default"],u.TRACKING_DEFAULT).data?.[0],n=(0,o.useRows)(["framework-templates"],u.TEMPLATES),l=(0,o.useRows)(["styles"],u.STYLES),[d,m]=t.useState(""),[h,p]=t.useState(""),[f,b]=t.useState(null),{session:x}=(0,_.useSession)(),g=(0,i.useQueryClient)(),k=(0,a.useMutation)({mutationFn:()=>(0,c.runAs)(x,s=>s(u.COPY_TEMPLATE,[e.id,d,h||null])),onSuccess:e=>{let s=e[0]?.added??0;b(s?`${s} skill${1===s?"":"s"} added. Rename or remove any below.`:"Nothing new to add: the list already has these skills."),g.invalidateQueries({queryKey:["db"]})}}),y=n.data?.find(e=>e.key===d);return e&&n.data?.length?(0,s.jsxs)("div",{className:"space-y-2 pt-4",children:[(0,s.jsx)("p",{className:"text-[0.875rem] font-semibold",children:"Start from a ready-made list"}),(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Ballet, Tap, Jazz, Contemporary, Street and Musical theatre. The copy is yours to change; only missing skills are added."}),(0,s.jsxs)("div",{className:"flex flex-wrap gap-2",children:[(0,s.jsxs)(r.Select,{"aria-label":"Ready-made list",value:d,onChange:e=>{m(e.target.value),b(null)},className:"h-10 w-auto min-w-0 flex-1 basis-48 text-[0.875rem]",children:[(0,s.jsx)("option",{value:"",children:"Choose a style"}),n.data.map(e=>(0,s.jsx)("option",{value:e.key,children:e.style},e.key))]}),(0,s.jsxs)(r.Select,{"aria-label":"Copy onto",value:h,onChange:e=>p(e.target.value),className:"h-10 w-auto min-w-0 flex-1 basis-48 text-[0.875rem]",children:[(0,s.jsx)("option",{value:"",children:y?`A style called ${y.style}`:"The style of that name"}),l.data?.map(e=>(0,s.jsx)("option",{value:e.id,children:e.name},e.id))]}),(0,s.jsx)(r.Button,{disabled:!d,loading:k.isPending,onClick:()=>k.mutate(),children:"Copy"})]}),y&&(0,s.jsxs)("p",{className:"text-[0.8125rem] text-ink-2",children:[y.summary," ",y.skills.map(e=>e.name).join(", "),"."]}),f&&(0,s.jsx)(r.StatusLine,{title:f}),null!=k.error&&(0,s.jsx)(r.ErrorState,{error:k.error})]}):null}function x(){let e=(0,o.useRows)(["skill-publish"],u.SKILL_PUBLISH),t=p(),a=e.data?.[0];return a?(0,s.jsxs)("fieldset",{className:"pt-4",children:[(0,s.jsx)("legend",{className:"text-[0.875rem] font-semibold",children:"When families see a new level"}),null!=t.error&&(0,s.jsx)("div",{className:"pt-2",children:(0,s.jsx)(r.ErrorState,{error:t.error})}),[["with_share","When the teacher shares it","Levels wait with the class feedback until the teacher taps Share. A mistake can be put right first."],["immediate","Straight away","Each level is visible to the family as soon as it is set."]].map(([e,i,n])=>(0,s.jsxs)("label",{className:"flex min-h-11 cursor-pointer items-start gap-3 py-1",children:[(0,s.jsx)("input",{type:"radio",name:"skill-publish",className:"mt-1 size-4 accent-[var(--color-accent)]",checked:a.skill_publish===e,onChange:()=>t.mutate({sql:u.SET_SKILL_PUBLISH,params:[a.id,e]})}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"block text-[0.9375rem] font-medium",children:i}),(0,s.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:n})]})]},e))]}):null}e.s(["ChipSettings",0,function(){let e=(0,o.useRows)(["chips"],u.CHIPS),a=p(),[i,d]=t.useState({});return(0,s.jsxs)(m,{children:[(0,s.jsx)(h,{title:"Feedback phrases",subtitle:"What teachers tap after class. Keep them short and kind. Teachers can keep their own set for a class."}),null!=a.error&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(r.ErrorState,{error:a.error})}),["standard","under_8"].map(t=>(0,s.jsxs)("div",{className:"pt-4",children:["under_8"===t&&(0,s.jsxs)("p",{className:"mb-1 text-[0.875rem] font-semibold",children:["For classes up to age 8 ",(0,s.jsx)("span",{className:"font-normal text-ink-3",children:"· simple words, a sticker each"})]}),(0,s.jsx)("div",{className:"grid gap-x-10 gap-y-6 pt-2 sm:grid-cols-2",children:["going_well","work_on"].map(o=>{let c=`${t}-${o}`;return(0,s.jsxs)("div",{children:[(0,s.jsx)("p",{className:"mb-2 font-semibold",children:"going_well"===o?"Going well":"To work on"}),(0,s.jsx)("div",{className:"flex flex-wrap gap-1.5",children:e.data?.filter(e=>e.kind===o&&(e.band??"standard")===t).map(e=>(0,s.jsxs)("span",{className:"inline-flex items-center gap-0.5 rounded-[var(--radius-md)] border border-line-strong bg-surface py-0.5 pl-2.5 pr-0.5 text-[0.875rem]",children:[e.sticker&&(0,s.jsx)("span",{"aria-hidden":!0,className:"mr-1",children:e.sticker}),e.label,(0,s.jsx)("button",{"aria-label":`Remove ${e.label}`,onClick:()=>a.mutate({sql:u.REMOVE_CHIP,params:[e.id]}),className:"grid size-8 place-items-center rounded-[var(--radius-sm)] text-ink-3 hover:bg-surface-2 hover:text-critical",children:(0,s.jsx)(l.X,{className:"size-3.5","aria-hidden":!0})})]},e.id))}),(0,s.jsxs)("form",{className:"mt-2 flex gap-1.5",onSubmit:e=>{e.preventDefault();let s=(i[c]??"").trim();s&&(a.mutate("standard"===t?{sql:u.ADD_CHIP,params:[o,s]}:{sql:u.ADD_YOUNG_CHIP,params:[o,s,""]}),d(e=>({...e,[c]:""})))},children:[(0,s.jsx)(r.Input,{"aria-label":`Add a ${"going_well"===o?"going well":"to work on"} phrase${"under_8"===t?" for young classes":""}`,placeholder:"Add a phrase",maxLength:40,value:i[c]??"",onChange:e=>d(s=>({...s,[c]:e.target.value})),className:"h-9 text-[0.875rem]"}),(0,s.jsx)(r.Button,{size:"sm",type:"submit","aria-label":"Add",children:(0,s.jsx)(n.Plus,{className:"size-4","aria-hidden":!0})})]})]},o)})})]},t))]})},"FrameworkSettings",0,function(){let e=(0,o.useRows)(["frameworks"],u.FRAMEWORKS),a=p(),[i,d]=t.useState({});return(0,s.jsxs)(m,{children:[(0,s.jsx)(h,{title:"Skills teachers assess",subtitle:"One list per style. Teachers set each child’s level; families and students see it."}),(0,s.jsx)(f,{}),(0,s.jsx)(x,{}),(0,s.jsx)(b,{}),e.isLoading&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(r.Skeleton,{className:"h-24"})}),null!=a.error&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(r.ErrorState,{error:a.error})}),(0,s.jsx)("div",{className:"grid gap-x-10 gap-y-6 pt-4 sm:grid-cols-2",children:e.data?.map(e=>(0,s.jsxs)("div",{className:"min-w-0",children:[(0,s.jsx)("p",{className:"border-b border-line pb-1.5 font-semibold",children:e.style??e.name}),(0,s.jsx)("ul",{className:"divide-y divide-line",children:e.skills.map(e=>(0,s.jsxs)("li",{className:"group flex min-h-10 items-center gap-1 text-[0.875rem]",children:[(0,s.jsx)("input",{"aria-label":`Rename ${e.name}`,defaultValue:e.name,onBlur:s=>s.target.value.trim()&&s.target.value.trim()!==e.name&&a.mutate({sql:u.RENAME_SKILL,params:[e.id,s.target.value]}),className:"min-w-0 flex-1 rounded-[var(--radius-sm)] bg-transparent px-1 py-1.5 hover:bg-surface-2 focus:bg-surface-2 focus:outline-none focus-visible:ring-2 focus-visible:ring-accent-line"}),(0,s.jsx)("button",{"aria-label":`Remove ${e.name}`,onClick:()=>a.mutate({sql:u.REMOVE_SKILL,params:[e.id]}),className:"grid size-9 place-items-center rounded-[var(--radius-sm)] text-ink-3 hover:bg-surface-2 hover:text-critical",children:(0,s.jsx)(l.X,{className:"size-3.5","aria-hidden":!0})})]},e.id))}),(0,s.jsxs)("form",{className:"mt-2 flex gap-1.5",onSubmit:s=>{s.preventDefault();let t=(i[e.id]??"").trim();t&&(a.mutate({sql:u.ADD_SKILL,params:[e.id,t]}),d(s=>({...s,[e.id]:""})))},children:[(0,s.jsx)(r.Input,{"aria-label":`Add a skill to ${e.style}`,placeholder:"Add a skill",value:i[e.id]??"",onChange:s=>d(t=>({...t,[e.id]:s.target.value})),className:"h-9 text-[0.875rem]"}),(0,s.jsx)(r.Button,{size:"sm",type:"submit","aria-label":"Add",children:(0,s.jsx)(n.Plus,{className:"size-4","aria-hidden":!0})})]})]},e.id))})]})},"SettingsHead",0,h,"SettingsSection",0,m])},45799,e=>{"use strict";var s=e.i(43476),t=e.i(71645),a=e.i(22016),i=e.i(54616),n=e.i(12598),l=e.i(64659),r=e.i(63059);let d=(0,e.i(75254).default)("sliders-horizontal",[["path",{d:"M10 5H3",key:"1qgfaw"}],["path",{d:"M12 19H3",key:"yhmn1j"}],["path",{d:"M14 3v4",key:"1sua03"}],["path",{d:"M16 17v4",key:"1q0r14"}],["path",{d:"M21 12h-9",key:"1o4lsq"}],["path",{d:"M21 19h-5",key:"1rlt1p"}],["path",{d:"M21 5h-7",key:"1oszz2"}],["path",{d:"M8 10v4",key:"tgpxqk"}],["path",{d:"M8 12H3",key:"a7s4jb"}]]);var o=e.i(13927),c=e.i(30224),_=e.i(31502),u=e.i(17658),m=e.i(85351),h=e.i(18565);function p(){return(0,s.jsx)("p",{className:"border-t border-line pt-3",children:(0,s.jsxs)("button",{type:"button",onClick:()=>(0,h.setAdvancedShown)(!1),"aria-expanded":!0,className:"inline-flex min-h-11 items-center gap-1 text-[0.8125rem] font-semibold text-ink-2 hover:text-ink hover:underline",children:[(0,s.jsx)(l.ChevronDown,{className:"size-4","aria-hidden":!0})," Hide advanced settings"]})})}let f=[{href:"/studio",title:"Details",does:"Your school’s name, contact details, waiting lists and consent wording."},{href:"/studio#places",title:"Places",does:"Where classes happen, and the rooms in each place."},{href:"/studio#terms",title:"Terms",does:"Term dates and breaks, so classes run on the right days."},{href:"/studio#teaching",title:"Teaching",does:"Dance styles, levels, the skills you track and how registers work."},{href:"/studio#money",title:"Money",does:"How families pay you, class packs and credit for missed classes."},{href:"/safeguarding",title:"Safeguarding",does:"Your safeguarding lead, concerns and staff checks."},{href:"/account",title:"Brand",does:"Your logo, colours and the look families see."},{href:"/account#plan",title:"Plan",does:"Your Swayvo plan and what it includes."},{href:"/account#people",title:"People and access",does:"Who can sign in, and what each person can do."}];e.s(["Advanced",0,function({children:e,what:t}){let{hide:a,simple:i,revealed:n,settled:l}=(0,h.useSimpleMode)();return l?a?(0,s.jsxs)("section",{"aria-label":"Advanced settings",className:"border-t border-line pt-4",children:[(0,s.jsxs)("p",{className:"text-[0.875rem] text-ink-2",children:[(0,s.jsx)(d,{className:"mr-1.5 inline size-4 align-[-0.15em] text-ink-3","aria-hidden":!0}),"Simpler mode keeps some settings out of the way here: ",t,". They still work, and nothing is lost."]}),(0,s.jsxs)("button",{type:"button",onClick:()=>(0,h.setAdvancedShown)(!0),"aria-expanded":!1,className:"mt-1 inline-flex min-h-11 items-center gap-1 text-[0.875rem] font-semibold text-accent-text hover:underline",children:[(0,s.jsx)(r.ChevronRight,{className:"size-4","aria-hidden":!0})," Show advanced settings"]})]}):(0,s.jsxs)(s.Fragment,{children:[e,i&&n&&(0,s.jsx)(p,{})]}):null},"SETTINGS_MAP",0,f,"SchoolProfileCard",0,function(){let{session:e}=(0,_.useSession)(),a=(0,n.useQueryClient)(),l=(0,o.useRows)(["school-profile"],h.PROFILE),r=l.data?.[0],[d,p]=t.useState(null),[f,b]=t.useState(null),[x,g]=t.useState(null),[k,y]=t.useState(!1),v=d??r?.school_size??null,w=f??r?.school_offers??[],S=x??(r?.school_size?r.simple_mode:"large"!==v),j=(0,i.useMutation)({mutationFn:()=>(0,c.runAs)(e,e=>e("select app.set_school_profile($1, $2::text[], $3)",[v,w,S])),onSuccess:()=>{y(!0),p(null),b(null),g(null),a.invalidateQueries({queryKey:["db"]})}}),E=null!=d||null!=f||null!=x;return(0,s.jsxs)(m.SettingsSection,{"aria-labelledby":"sp-h",children:[(0,s.jsx)(m.SettingsHead,{title:(0,s.jsx)("span",{id:"sp-h",children:"Your school"}),subtitle:"What kind of school you are decides what Swayvo shows first. Change it whenever you like."}),l.isPending&&(0,s.jsx)("div",{className:"pt-3",children:(0,s.jsx)(u.Skeleton,{className:"h-24"})}),l.isSuccess&&(0,s.jsxs)("div",{className:"space-y-5 pt-4",children:[(0,s.jsxs)("div",{children:[(0,s.jsx)("p",{id:"sp-size",className:"mb-2 text-[0.875rem] font-semibold",children:"Size"}),(0,s.jsx)(u.Choice,{label:"Size of your school",layout:"stack",value:v,onChange:e=>{p(e),null==x&&g("large"!==e),y(!1)},options:h.SIZES})]}),(0,s.jsxs)("div",{children:[(0,s.jsxs)("p",{className:"mb-2 text-[0.875rem] font-semibold",children:["You also do ",(0,s.jsx)("span",{className:"font-normal text-ink-3",children:"(optional)"})]}),(0,s.jsx)(u.Choice,{label:"You also do",multiple:!0,value:w,onChange:e=>{b(e),y(!1)},options:h.OFFERS})]}),(0,s.jsxs)("label",{className:"flex min-h-11 items-start gap-2.5 text-[0.9062rem]",children:[(0,s.jsx)("input",{type:"checkbox",className:"mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]",checked:S,onChange:e=>{g(e.target.checked),y(!1)}}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"font-semibold",children:"Simpler mode"}),(0,s.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:"Keeps advanced tools out of the way: other sites, billing runs and discount rules, automations, the Xero file, timetable sharing and legal holds. They still work and nothing is deleted; anyone in the office can show them with “Show advanced settings”. Safeguarding basics are always shown."})]})]}),(0,s.jsxs)("div",{className:"flex flex-wrap items-center gap-3",children:[(0,s.jsx)(u.Button,{size:"sm",variant:"primary",disabled:!v||!E&&!!r?.school_size,loading:j.isPending,onClick:()=>j.mutate(),children:"Save"}),k&&!E&&(0,s.jsx)(u.StatusLine,{title:"Saved",live:!0})]}),null!=j.error&&(0,s.jsx)(u.ErrorState,{error:j.error})]})]})},"SettingsMap",0,function(){return(0,s.jsxs)(m.SettingsSection,{"aria-labelledby":"sm-h",children:[(0,s.jsx)(m.SettingsHead,{title:(0,s.jsx)("span",{id:"sm-h",children:"All settings"}),subtitle:"Each section in one line"}),(0,s.jsx)("ul",{className:"divide-y divide-line",children:f.map(e=>(0,s.jsx)("li",{children:(0,s.jsxs)(a.default,{href:e.href,className:"flex min-h-12 items-baseline gap-3 py-2.5 hover:bg-surface-2/60",children:[(0,s.jsx)("span",{className:"w-32 shrink-0 font-semibold",children:e.title}),(0,s.jsx)("span",{className:"min-w-0 flex-1 text-[0.875rem] text-ink-2",children:e.does}),(0,s.jsx)(r.ChevronRight,{className:"size-4 shrink-0 self-center text-ink-3","aria-hidden":!0})]})},e.href))})]})}],45799)},14979,e=>{"use strict";var s=e.i(43476),t=e.i(22016),a=e.i(17658),i=e.i(75379),n=e.i(45060);e.s(["SessionRow",0,function({session:e,href:l,onSelect:r}){let d="cancelled"===e.status,o=!d&&e.enrolled>=e.capacity,c=(0,s.jsxs)("span",{className:"grid grid-cols-[4.25rem_minmax(0,1fr)_auto] items-center gap-x-4 px-1 py-3 sm:grid-cols-[4.25rem_minmax(0,1fr)_auto_3.75rem]",children:[(0,s.jsxs)("span",{className:"self-start pt-0.5",children:[(0,s.jsx)("span",{className:(0,n.cn)("block font-display text-[1.1875rem] leading-none tnum",d&&"text-ink-3 line-through"),children:(0,i.time)(e.starts_at)}),(0,s.jsx)("span",{className:"mt-1 block text-[0.7812rem] text-ink-3 tnum",children:(0,i.time)(e.ends_at)})]}),(0,s.jsxs)("span",{className:"min-w-0",children:[(0,s.jsxs)("span",{className:"flex min-w-0 flex-wrap items-baseline gap-x-2",children:[(0,s.jsx)("span",{className:(0,n.cn)("truncate font-semibold",d&&"text-ink-3 line-through"),children:e.name}),e.style&&(0,s.jsx)(a.StyleMark,{colour:e.colour,name:e.style,className:"text-[0.8125rem] text-ink-3"})]}),(0,s.jsx)("span",{className:"mt-0.5 flex min-w-0 flex-wrap items-baseline gap-x-2 text-[0.8125rem] text-ink-3",children:d?(0,s.jsxs)(s.Fragment,{children:[(0,s.jsx)(a.Word,{tone:"critical",children:"Cancelled"}),e.cancel_reason&&(0,s.jsx)("span",{className:"text-ink-2",children:e.cancel_reason})]}):(0,s.jsxs)(s.Fragment,{children:[e.moved&&(0,s.jsx)(a.Word,{children:"Moved"}),e.covered&&(0,s.jsx)(a.Word,{tone:"caution",children:"Cover"}),(0,s.jsxs)("span",{className:"truncate",children:[[e.teacher,e.room].filter(Boolean).join(" · "),e.trials>0?` \xb7 ${e.trials} trial${1===e.trials?"":"s"}`:""]})]})})]}),!d&&(0,s.jsx)(a.Beats,{value:e.enrolled,max:e.capacity,label:`${e.enrolled} of ${e.capacity} places`,tone:o?"caution":"accent",className:"hidden sm:inline-flex"}),(0,s.jsx)("span",{className:(0,n.cn)("text-right text-[0.8438rem] tnum",o?"font-semibold text-caution":"text-ink-2",d&&"sm:col-span-2"),children:d?"":(0,s.jsxs)(s.Fragment,{children:[e.enrolled,"/",e.capacity,o&&(0,s.jsx)("span",{className:"block text-[0.75rem]",children:"Full"})]})})]}),_="block w-full text-left transition-colors hover:bg-surface-2/60";return r?(0,s.jsx)("button",{onClick:r,className:_,children:c}):l?(0,s.jsx)(t.default,{href:l,className:_,children:c}):c}])},27389,e=>{"use strict";let s=`r.shows_children, r.for_all_staff, r.no_identifiable_children,
       cs.named, cs.without_consent, cs.family_visible, cs.needs_names`,t="left join lateral app.resource_child_status(r.id) cs on r.shows_children",a=`
select r.id, r.kind, r.title, r.description, r.category, r.url, r.poster_url, r.duration_sec,
       r.storage_path, f.file_name, f.mime_type, f.size_bytes, ${s},
       (select string_agg(distinct coalesce(c.name, lv.name, 'Everyone'), ', ')
          from resource_assignment a
          left join class c on c.id = a.class_id
          left join level lv on lv.id = a.level_id
         where a.resource_id = r.id and a.deleted_at is null) as scope_label
  from resource r
  left join resource_file f on f.resource_id = r.id and f.deleted_at is null
  ${t}
 where r.deleted_at is null
 order by r.kind, r.category nulls last, r.title`,i=`
select f.id, f.headline, f.going_well, f.work_on, f.created_at, f.shared_at, f.edited_at, f.class_comment,
       c.name as class_name, sm.display_name as author, ds.name as style, f.class_id,
       r.title as resource_title, r.url as resource_url,
       s.first_name || ' ' || s.last_name as student_name, s.id as student_id
  from feedback_note f
  join student s on s.id = f.student_id
  left join class c on c.id = f.class_id
  left join dance_style ds on ds.id = c.dance_style_id
  left join resource r on r.id = f.work_on_resource_id and r.deleted_at is null
  left join staff_member sm on sm.id = f.author_id
 where f.deleted_at is null and f.shared_at is not null
 order by f.shared_at desc`,n=`
select ev.id, ev.kind, ev.title, ev.description, ev.starts_at, ev.ends_at, ev.venue,
       ev.cost_minor, ev.capacity, ev.entries_close_on, ev.requests_open,
       sm.display_name as teacher, ev.student_id,
       app.event_places(ev.id) as going,
       -- Each of my children on this event, with their own status (UR-50).
       -- RLS keeps event_participant to my own children.
       coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'student_id', s.id, 'first_name', s.first_name, 'status', p.status::text)
                                  order by s.date_of_birth)
                   from event_participant p join student s on s.id = p.student_id
                  where p.event_id = ev.id and p.deleted_at is null), '[]') as mine,
       (select p.status::text from event_participant p
         where p.event_id = ev.id and p.deleted_at is null
         order by array_position(array['confirmed','invited','requested','waitlisted','declined','withdrawn'], p.status::text) limit 1) as my_status,
       (select string_agg(s.first_name, ' & ' order by s.date_of_birth) from event_participant p join student s on s.id = p.student_id
         where p.event_id = ev.id and p.deleted_at is null and p.status not in ('declined', 'withdrawn')) as my_student,
       (select p.id from event_participant p where p.event_id = ev.id and p.deleted_at is null
           and p.status = 'invited' limit 1) as my_invite,
       coalesce((select jsonb_agg(jsonb_build_object('subject', cm.subject, 'body', cm.body, 'sent_at', cm.sent_at) order by cm.sent_at desc)
                   from communication cm where cm.event_id = ev.id and cm.deleted_at is null), '[]') as notices,
       coalesce((select jsonb_agg(jsonb_build_object('title', r.title, 'starts_at', r.starts_at) order by r.starts_at)
                   from studio_event r where r.parent_event_id = ev.id and r.deleted_at is null and r.status = 'published'), '[]') as rehearsals,
       coalesce((select jsonb_agg(jsonb_build_object('title', rt.title, 'costume', rt.costume, 'position', rt.position) order by rt.position)
                   from event_routine rt where rt.event_id = ev.id and rt.deleted_at is null
                    and (exists (select 1 from routine_dancer d where d.routine_id = rt.id)
                         or rt.class_id in (select e.class_id from enrolment e where e.status = 'active' and e.deleted_at is null))), '[]') as routines
  from studio_event ev
  left join staff_member sm on sm.id = ev.teacher_id
 where ev.deleted_at is null and ev.starts_at > now() - interval '1 day' and ev.parent_event_id is null
 order by ev.starts_at`,l=`
insert into event_participant (studio_id, event_id, student_id, status, requested_by, note)
select s.studio_id, $1, s.id, 'requested', auth.uid(), $3
  from student s where s.id = $2
returning id, status`,r=`
select r.id, r.kind, r.status, r.subject, r.body, r.answer, r.created_at, r.answered_at,
       s.first_name as student_name, f.name as family_name
  from studio_request r
  left join student s on s.id = r.student_id
  left join family f on f.id = r.family_id
 where r.deleted_at is null
 order by r.created_at desc`,d=`
insert into studio_request (studio_id, family_id, student_id, kind, subject, body, raised_by)
select s.studio_id, s.family_id, s.id, $2::request_kind, $3, $4, auth.uid()
  from student s where s.id = $1
returning id`,o=`
select cs.id, c.id as class_id, c.name, cs.starts_at, cs.ends_at, cs.status,
       ds.name as style, ds.colour, coalesce(sr.name, r.name) as room, l.name as location,
       coalesce(cover.display_name, st.display_name) as teacher,
       'class' as entry_kind
  from class_session cs
  join class c on c.id = cs.class_id
  join enrolment e on e.class_id = c.id and e.status = 'active' and e.deleted_at is null
  left join dance_style ds on ds.id = c.dance_style_id
  left join staff_member st on st.id = c.teacher_id
  left join staff_member cover on cover.id = cs.teacher_id
  left join room r on r.id = c.room_id
  left join room sr on sr.id = cs.room_id
  left join location l on l.id = c.location_id
 where cs.deleted_at is null and cs.starts_at >= $1::timestamptz and cs.starts_at < $2::timestamptz
union all
select ev.id, null::uuid, ev.title, ev.starts_at, ev.ends_at, 'scheduled',
       ev.kind::text, 'indigo', null, ev.venue, sm.display_name, 'event'
  from studio_event ev
  join event_participant p on p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
  left join staff_member sm on sm.id = ev.teacher_id
 where ev.deleted_at is null and ev.starts_at >= $1::timestamptz and ev.starts_at < $2::timestamptz
 order by starts_at`,c=`
insert into feedback_note (studio_id, student_id, class_id, author_id, headline, going_well,
                           work_on, private_note, shared_at, share_with_student, share_with_guardian)
select s.studio_id, s.id, $2,
       (select id from staff_member where user_id = auth.uid() and deleted_at is null limit 1),
       $3, $4, $5, $6,
       case when $7::boolean then now() else null end, true, true
  from student s where s.id = $1
returning id`,_=`
select r.id, r.kind, r.status, r.subject, r.body, r.created_at, r.session_id, r.action,
       (select name from class where id = r.class_id) as class_name,
       r.student_id, s.first_name || ' ' || s.last_name as student_name,
       r.family_id, f.name as family_name,
       coalesce(u.full_name, (select g.full_name from guardian g where g.family_id = r.family_id
                                and g.deleted_at is null order by g.is_primary desc limit 1)) as guardian_name,
       coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.first_name || ' ' || c.last_name)
                                  order by c.date_of_birth)
                   from student c where c.family_id = r.family_id and c.deleted_at is null), '[]'::jsonb) as children
  from studio_request r
  left join student s on s.id = r.student_id
  left join family f on f.id = r.family_id
  left join user_account u on u.id = r.raised_by
 where r.deleted_at is null and r.status in ('open','in_progress')
 order by (r.kind = 'medical_update') desc, r.created_at`,u=`
select p.id, p.status, ev.title as event_title, ev.starts_at,
       s.first_name || ' ' || s.last_name as student_name
  from event_participant p
  join studio_event ev on ev.id = p.event_id
  join student s on s.id = p.student_id
 where p.deleted_at is null and p.status = 'requested'
 order by ev.starts_at`,m=`
update event_participant
   set status = $2::participant_status, decided_by = auth.uid(), decided_at = now()
 where id = $1
returning id, status`,h=`
update studio_request
   set status = 'answered', answer = $2, answered_by = auth.uid(), answered_at = now()
 where id = $1
returning id`,p=`
select c.id, c.name, c.description,
       ds.name as style, ds.colour, lv.name as level,
       st.display_name as teacher, asst.display_name as assistant,
       r.name as room, l.name as location,
       c.day_of_week, c.start_time, c.duration_min, c.capacity,
       app.class_enrolled_count(c.id) as enrolled,
       t.name as term_name,
       (c.id in (select app.teacher_class_ids())) as i_teach
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
  left join level lv on lv.id = c.level_id
  left join staff_member st on st.id = c.teacher_id
  left join staff_member asst on asst.id = c.assistant_id
  left join room r on r.id = c.room_id
  left join location l on l.id = c.location_id
  left join term t on t.id = c.term_id
 where c.id = $1 and c.deleted_at is null`,f=`
select r.id, r.kind, r.title, r.description, r.category, r.url, r.poster_url,
       r.duration_sec, r.storage_path, r.created_at,
       f.file_name, f.mime_type, f.size_bytes, ${s},
       u.full_name as added_by,
       (r.created_by = auth.uid()) as mine,
       case when a.class_id is null then 'Everyone' else null end as scope_label
  from resource r
  left join resource_assignment a
         on a.resource_id = r.id and a.deleted_at is null and a.class_id = $1
  left join resource_file f on f.resource_id = r.id and f.deleted_at is null
  left join user_account u on u.id = r.created_by
  ${t}
 where r.deleted_at is null
   and (a.id is not null
        or not exists (select 1 from resource_assignment a2
                        where a2.resource_id = r.id and a2.deleted_at is null))
 order by (a.id is null), r.kind, r.created_at desc`,b=`
insert into resource (studio_id, kind, title, description, category, url,
                      duration_sec, visible_to_students, visible_to_guardians, created_by,
                      shows_children, for_all_staff)
select c.studio_id, $2::resource_kind, $3, $4, $5, $6, $7, $8, $9, auth.uid(),
       coalesce($10::boolean, false), coalesce($11::boolean, false)
  from class c where c.id = $1
returning id, studio_id`,x=`
with kids as (
  select e.student_id as id, true as in_class from enrolment e
   where e.class_id = $1 and e.status = 'active' and e.deleted_at is null
  union
  select rc.student_id, false from resource_child rc where rc.resource_id = $2::uuid
)
select s.id, s.first_name || ' ' || s.last_name as name,
       bool_or(k.in_class) as in_class,
       exists (select 1 from resource_child rc where rc.resource_id = $2::uuid and rc.student_id = s.id) as named,
       app.consent_now(s.id, 'video') as video, app.consent_now(s.id, 'photography') as photo
  from kids k join student s on s.id = k.id and s.deleted_at is null
 group by s.id, s.first_name, s.last_name
 order by s.first_name, s.last_name`,g=`
delete from resource_child where resource_id = $1 and not (student_id = any($2::uuid[]))`,k=`
insert into resource_child (studio_id, resource_id, student_id)
select r.studio_id, r.id, x from resource r, unnest($2::uuid[]) x where r.id = $1
on conflict (resource_id, student_id) do nothing`,y=`
update resource set shows_children = $2, no_identifiable_children = $3 and $2,
                    for_all_staff = $4, updated_at = now()
 where id = $1 returning id`,v=`
insert into resource_assignment (studio_id, resource_id, scope, class_id)
select c.studio_id, $2, 'class', c.id from class c where c.id = $1
returning id`,w=`
select app.retire_resource($1) as ok`,S=`
select c.id, c.name, ds.name as style, ds.colour,
       (select count(*)::int from resource_assignment a
         where a.class_id = c.id and a.deleted_at is null) as resources
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
 where c.deleted_at is null and c.id in (select app.teacher_class_ids())
 order by c.day_of_week, c.start_time`;e.s(["ACK_MEDICAL",0,"select app.acknowledge_medical_update($1, $2::jsonb, $3, $4)","ADD_RESOURCE_CHILDREN",0,k,"ANSWER_INVITE",0,"select app.answer_invitation($1, $2) as r","ANSWER_REQUEST",0,h,"APPROVE_CHILD",0,"select app.approve_new_child($1) as id","APPROVE_PLACE",0,"select app.approve_class_request($1, $2) as outcome","APPROVE_TRIAL",0,"select app.approve_trial_request($1) as id","ASSIGN_RESOURCE_TO_CLASS",0,v,"CLASS_CHILDREN_CONSENT",0,x,"CLASS_DETAIL",0,p,"CLASS_RESOURCES",0,f,"CLEAR_RESOURCE_CHILDREN",0,g,"CREATE_RESOURCE",0,b,"DECIDE_ENTRY",0,m,"DELETE_RESOURCE",0,w,"EVENTS",0,n,"MY_REQUESTS",0,r,"MY_TEACHING_CLASSES",0,S,"MY_TIMETABLE",0,o,"PENDING_ENTRIES",0,u,"PENDING_REQUESTS",0,_,"RAISE_REQUEST",0,d,"REQUEST_MEDIA_CONSENT",0,"select * from app.request_media_consent($1)","REQUEST_PLACE",0,l,"RESOURCES",0,a,"RESOURCE_CHILD_STATUS",0,"select * from app.resource_child_status($1)","STUDENT_FEEDBACK",0,i,"UPDATE_RESOURCE_MEDIA",0,y,"WRITE_FEEDBACK",0,c])},36261,e=>{"use strict";let s=`select id, kind, label, position, band, sticker from feedback_chip where class_id is null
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
 where f.deleted_at is null order by ds.name`,r=`
insert into framework_skill (studio_id, framework_id, name, position)
select f.studio_id, f.id, btrim($2), coalesce((select max(position) + 1 from framework_skill where framework_id = f.id), 1)
  from skill_framework f where f.id = $1 returning id`,d=`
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
 where r.class_id = $1 and r.deleted_at is null order by s.first_name`,u=`
select r.id, r.student_id, s.first_name || ' ' || s.last_name as student_name, c.name as class_name, t.name as term_name,
       r.summary, r.comment, r.status, r.shared_at
  from progress_report r join student s on s.id = r.student_id join term t on t.id = r.term_id
  left join class c on c.id = r.class_id
 where r.deleted_at is null and r.status = 'shared' order by r.shared_at desc`,m=`select id, student_id, text, status, review_note, created_at, skill_id, resource_id, achieved_at from student_goal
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
 order by cs.starts_at desc limit 5`,b=`
select c.id, c.name, ds.name as style, app.class_depth(c.id) as depth,
       exists (select 1 from skill_framework f join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null
                where f.deleted_at is null and f.dance_style_id = c.dance_style_id)
       and exists (select 1 from enrolment e where e.class_id = c.id and e.status = 'active' and e.deleted_at is null) as has_skills
  from class c left join dance_style ds on ds.id = c.dance_style_id
 where c.deleted_at is null and c.id in (select app.teacher_class_ids())
 order by ds.name nulls last, c.name`,x=`
select g.id, g.student_id, g.text, g.status, g.skill_id, g.resource_id, k.name as skill, r.title as resource_title
  from student_goal g
  left join framework_skill k on k.id = g.skill_id
  left join resource r on r.id = g.resource_id and r.deleted_at is null
 where g.deleted_at is null and g.status in ('proposed', 'agreed')
   and g.student_id in (select a.student_id from attendance_record a where a.session_id = $1 and a.deleted_at is null)
 order by g.created_at`,g=`select id, name, starts_on, ends_on from term where deleted_at is null and starts_on <= current_date + 30
                       order by starts_on desc limit 8`;e.s(["ADD_CHIP",0,t,"ADD_CLASS_CHIP",0,"select app.add_class_chip($1, $2, $3, $4) as id","ADD_GOAL",0,h,"ADD_REFLECTION",0,"select app.add_reflection($1, $2, $3, $4::uuid) as id","ADD_SKILL",0,r,"ADD_YOUNG_CHIP",0,a,"CHIPS",0,s,"CLASS_CHIPS",0,"select * from app.class_chips($1)","CLASS_DEPTH",0,n,"CLASS_PROGRESS",0,"select * from app.class_progress($1)","CLASS_REPORTS",0,_,"COPY_TEMPLATE",0,"select * from app.copy_framework_template($1, $2, $3::uuid)","DEPTHS",0,i,"DEV_SUMMARY",0,"select app.development_summary($1, $2::uuid) as s","DRAFT_REPORTS",0,"select app.draft_class_reports($1) as n","FEEDBACK_TO_FINISH",0,"select * from app.my_feedback_to_finish()","FRAMEWORKS",0,l,"GOALS",0,m,"LAST_FEEDBACK",0,c,"LEVELS",0,[{key:"not_started",label:"Not started",short:"–"},{key:"developing",label:"Developing",short:"D"},{key:"secure",label:"Secure",short:"S"},{key:"mastered",label:"Mastered",short:"M"}],"MILESTONES",0,"select id, kind, title, reached_on from milestone where student_id = $1 order by reached_on desc","MOODS",0,["😣","😕","😐","🙂","🤩"],"MY_PROGRESS_CLASSES",0,b,"MY_RECENT_CLASSES",0,f,"MY_REPORTS",0,u,"NOW_WORKING_ON",0,"select app.now_working_on($1) as w","PREVIOUS_SESSION_CHIPS",0,o,"PROPOSE_GOAL",0,"insert into student_goal (student_id, text, status, proposed_by) values ($1, btrim($2), $3, auth.uid()) returning id","RECORD_SKILL",0,"select app.record_skill($1, $2, $3::assessment_level, $4) as id","REFLECTIONS",0,p,"REMOVE_CHIP",0,"select app.soft_delete('feedback_chip', $1)","REMOVE_CLASS_CHIP",0,"select app.remove_class_chip($1, $2, $3) as ok","REMOVE_SKILL",0,"select app.soft_delete('framework_skill', $1)","RENAME_SKILL",0,"update framework_skill set name = btrim($2), updated_at = now() where id = $1 returning id","RESET_CLASS_CHIPS",0,"select app.reset_class_chips($1) as n","SAVE_CLASS_FEEDBACK",0,"select app.save_class_feedback($1, $2::jsonb, $3) as n","SESSION_COMMENT",0,"select app.session_class_comment($1) as comment","SESSION_FEEDBACK",0,d,"SESSION_GOALS",0,x,"SET_CLASS_DEPTH",0,"select app.set_class_depth($1, $2) as depth","SET_GOAL",0,"update student_goal set status = $2, review_note = coalesce(nullif(btrim($3), ''), review_note), updated_at = now() where id = $1 returning id","SET_GOAL_LINKS",0,"update student_goal set skill_id = $2::uuid, resource_id = $3::uuid, updated_at = now() where id = $1 returning id","SET_REPORT_COMMENT",0,"update progress_report set comment = nullif(btrim($2), ''), updated_at = now() where id = $1 returning id","SET_SESSION_COMMENT",0,"select app.set_session_comment($1, $2) as comment","SET_SKILL_DEMO",0,"select app.set_skill_demo($1, nullif(btrim($2), ''))","SET_SKILL_PUBLISH",0,"select app.set_skill_publish($1, $2) as mode","SET_SKILL_TRACKING",0,"select app.set_skill_tracking($1, $2) as tracked","SET_SUPPORT_NOTE",0,"select app.set_support_note($1, $2) as ok","SET_TRACKING_DEFAULT",0,"select app.set_tracking_default($1, $2) as depth","SHARE_REPORTS",0,"select app.share_reports($1::uuid[]) as n","SHARE_SESSION_FEEDBACK",0,"select app.share_session_feedback($1) as n","SHARE_SKILLS",0,"select app.share_skills($1) as n","SKILL_DEMOS",0,"select id, demo_url from framework_skill where demo_url is not null and deleted_at is null","SKILL_HISTORY",0,"select * from app.skill_history($1)","SKILL_PUBLISH",0,"select id, skill_publish from studio where id in (select app.studio_ids()) limit 1","STUDENT_SKILLS",0,"select * from app.student_skills($1)","STYLES",0,"select id, name from dance_style where deleted_at is null order by sort_order, name","SUPPORT_NEEDS",0,"select * from app.support_needs()","TEMPLATES",0,"select key, style, name, summary, skills from framework_template order by position","TERMS",0,g,"TIMELINE",0,"select * from app.student_timeline($1) limit 200","TRACKING_DEFAULT",0,"select id, tracking_default from studio where id in (select app.studio_ids()) limit 1","UNSHARED_SKILLS",0,"select count(*)::int as n from skill_assessment where student_id = $1 and published_at is null and deleted_at is null","depthLabel",0,e=>i.find(s=>s.key===e)?.label??"Advanced"])},55831,e=>{"use strict";var s=e.i(71645),t=e.i(18566);e.s(["useSelection",0,function(e="id"){let a=(0,t.useRouter)(),i=(0,t.usePathname)(),n=(0,t.useSearchParams)();return{selected:n.get(e),select:s.useCallback(s=>{let t=new URLSearchParams(Array.from(n.entries()));s?t.set(e,s):t.delete(e);let l=t.toString();a.replace(l?`${i}?${l}`:i,{scroll:!1})},[n,i,a,e])}}])}]);