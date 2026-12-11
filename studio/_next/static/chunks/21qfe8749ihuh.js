(globalThis.TURBOPACK||(globalThis.TURBOPACK=[])).push(["object"==typeof document?document.currentScript:void 0,72520,e=>{"use strict";let t=(0,e.i(75254).default)("arrow-right",[["path",{d:"M5 12h14",key:"1ays0h"}],["path",{d:"m12 5 7 7-7 7",key:"xquz4c"}]]);e.s(["ArrowRight",0,t],72520)},7233,e=>{"use strict";let t=(0,e.i(75254).default)("plus",[["path",{d:"M5 12h14",key:"1ays0h"}],["path",{d:"M12 5v14",key:"s699le"}]]);e.s(["Plus",0,t],7233)},95227,e=>{"use strict";var t=e.i(43476),i=e.i(71645),a=e.i(22016),n=e.i(72520),s=e.i(77326),d=e.i(13927),l=e.i(17658),r=e.i(21011),o=e.i(18086),c=e.i(50293),m=e.i(93055),_=e.i(33204),u=e.i(75379),f=e.i(45060),h=e.i(886);let p={ready:"ready to join",other_class:"better in another class",not_ready:"not ready yet"};function y(){let[e,a]=i.useMemo(()=>(0,u.dayRange)(0),[]),n=(0,d.useRows)(["sessions",e],r.SESSIONS_BETWEEN,[e,a]),o=(0,d.useRow)(["term-now"],r.TERM_NOW).data,c=(n.data??[]).filter(e=>"cancelled"!==e.status).find(e=>new Date(e.ends_at)>new Date)??null;return(0,t.jsx)(s.Shell,{title:"Today",allow:["owner","admin"],subtitle:(0,t.jsxs)("span",{className:"flex flex-wrap items-center gap-x-2",children:[(0,u.dateLong)(new Date),o&&(0,t.jsxs)(t.Fragment,{children:[(0,t.jsx)("span",{"aria-hidden":!0,className:"hidden sm:inline",children:"·"}),(0,t.jsxs)("span",{children:[o.name,", week ",o.week," of ",o.weeks]}),(0,t.jsx)(l.Beats,{value:o.week,max:o.weeks,size:"sm",label:`Week ${o.week} of ${o.weeks}`,className:"hidden sm:inline-flex"})]})]}),children:(0,t.jsxs)("div",{className:"mx-auto grid max-w-[1240px] gap-x-12 gap-y-10 lg:grid-cols-[minmax(0,7fr)_minmax(0,5fr)]",children:[(0,t.jsx)("div",{className:"min-w-0 lg:col-start-1 lg:row-start-1",children:(0,t.jsx)(g,{s:c,loading:n.isLoading})}),(0,t.jsxs)("div",{className:"min-w-0 space-y-10 lg:col-start-2 lg:row-span-2 lg:row-start-1",children:[(0,t.jsx)(b,{}),(0,t.jsx)(w,{})]}),(0,t.jsx)("div",{className:"min-w-0 lg:col-start-1 lg:row-start-2",children:(0,t.jsx)(x,{rows:n.data,loading:n.isLoading,error:n.error,retry:()=>n.refetch()})}),(0,t.jsxs)("div",{className:"grid gap-x-12 gap-y-8 border-t border-line pt-8 md:grid-cols-3 lg:col-span-2 lg:row-start-3",children:[(0,t.jsx)(N,{}),(0,t.jsx)(j,{}),(0,t.jsx)(E,{})]})]})})}function g({s:e,loading:i}){if(i)return(0,t.jsx)(l.Skeleton,{className:"h-36"});if(!e)return(0,t.jsxs)("div",{children:[(0,t.jsx)("p",{className:"label",children:"Next"}),(0,t.jsx)("p",{className:"mt-2 font-display text-[1.75rem] leading-tight",children:"No more classes today"}),(0,t.jsx)("p",{className:"mt-1 text-ink-3",children:"Tomorrow’s timetable is on the schedule."})]});let n=Math.round((new Date(e.starts_at).getTime()-Date.now())/6e4),s=n>0?n<90?`in ${n} min`:`at ${(0,u.time)(e.starts_at)}`:"on now";return(0,t.jsxs)("section",{"aria-labelledby":"next-h",className:"flex flex-col gap-x-8 gap-y-3 sm:flex-row sm:items-end",children:[(0,t.jsxs)("div",{children:[(0,t.jsxs)("p",{className:"label text-accent-text",children:["Next · ",s]}),(0,t.jsx)("p",{id:"next-h",className:"display-xl mt-1 text-[length:min(4.5rem,22vw)] text-ink sm:text-[length:min(5.5rem,22vw)]",children:(0,u.time)(e.starts_at)})]}),(0,t.jsxs)("div",{className:"min-w-0 flex-1 sm:pb-1.5",children:[(0,t.jsx)("p",{className:"font-display text-[1.5rem] leading-tight",children:e.name}),(0,t.jsx)("p",{className:"mt-1 text-[0.875rem] text-ink-3",children:[e.teacher,e.room,e.location].filter(Boolean).join(" · ")}),(0,t.jsxs)("p",{className:"mt-1 flex items-center gap-2 text-[0.875rem] text-ink-2",children:[(0,t.jsx)(l.Beats,{value:e.enrolled,max:e.capacity,label:`${e.enrolled} of ${e.capacity} places`}),(0,t.jsxs)("span",{className:"tnum",children:[e.enrolled," of ",e.capacity,e.trials?` \xb7 ${e.trials} trial${1===e.trials?"":"s"}`:""]})]}),(0,t.jsxs)("div",{className:"mt-4 flex flex-wrap gap-2",children:[(0,t.jsx)(a.default,{href:`/teach/register/?session=${e.id}`,children:(0,t.jsx)(l.Button,{variant:"primary",tabIndex:-1,children:"Open register"})}),(0,t.jsx)(a.default,{href:"/schedule",children:(0,t.jsx)(l.Button,{tabIndex:-1,children:"Timetable"})})]})]})]})}function x({rows:e,loading:i,error:n,retry:s}){return(0,t.jsxs)("section",{children:[(0,t.jsx)(l.SectionHead,{title:e?`Today \xb7 ${e.length} class${1===e.length?"":"es"}`:"Today",meta:"Booked of capacity",href:"/schedule",link:"Full schedule"}),i&&(0,t.jsx)("div",{className:"space-y-3 pt-3",children:[0,1,2].map(e=>(0,t.jsx)(l.Skeleton,{className:"h-12"},e))}),null!=n&&(0,t.jsx)(l.ErrorState,{error:n,onRetry:s}),e?.length===0&&(0,t.jsx)(l.EmptyState,{title:"Nothing on today",body:"Enjoy the quiet. Tomorrow’s classes are on the schedule."}),(0,t.jsx)("ul",{className:"divide-y divide-line",children:e?.map(e=>{let i="cancelled"===e.status;return(0,t.jsx)("li",{children:(0,t.jsxs)(a.default,{href:`/teach/register/?session=${e.id}`,className:"grid grid-cols-[4.25rem_minmax(0,1fr)_auto] items-center gap-x-4 py-3 hover:bg-surface-2/60 sm:grid-cols-[4.25rem_minmax(0,1fr)_auto_3.5rem]",children:[(0,t.jsx)("span",{className:(0,f.cn)("font-display text-[1.1875rem] tnum",i&&"text-ink-3 line-through"),children:(0,u.time)(e.starts_at)}),(0,t.jsxs)("span",{className:"min-w-0",children:[(0,t.jsx)("span",{className:(0,f.cn)("block truncate font-semibold",i&&"text-ink-3"),children:e.name}),(0,t.jsx)("span",{className:"block truncate text-[0.8125rem] text-ink-3",children:i?(0,t.jsxs)("span",{className:"font-semibold uppercase tracking-wide text-critical",children:["Cancelled",e.cancel_reason?` \xb7 ${e.cancel_reason}`:""]}):[e.covered?`${e.teacher} (cover)`:e.teacher,e.room].filter(Boolean).join(" · ")})]}),!i&&(0,t.jsx)(l.Beats,{value:e.enrolled,max:e.capacity,label:`${e.enrolled} of ${e.capacity} places`,className:"hidden sm:inline-flex"}),(0,t.jsx)("span",{className:"tnum text-right text-[0.8438rem] text-ink-2",children:i?"":`${e.enrolled}/${e.capacity}`})]})},e.id)})})]})}function b(){let e=(0,d.useRows)(["payment-exceptions"],c.PAYMENT_EXCEPTIONS),s=(0,d.useRows)(["att-cap"],r.ATTENTION_CAPACITY),y=(0,d.useRows)(["att-trial-follow-up"],r.ATTENTION_TRIAL_FOLLOW_UP),g=(0,d.useRows)(["att-retention"],r.ATTENTION_RETENTION),x=(0,d.useRow)(["att-overdue"],r.ATTENTION_OVERDUE),b=(0,d.useRow)(["att-requests"],r.ATTENTION_REQUESTS),w=(0,d.useRow)(["att-messages"],r.ATTENTION_MESSAGES),v=(0,d.useRow)(["att-delivery"],_.ATTENTION_DELIVERY),N=(0,d.useRows)(["att-follow-ups"],r.ATTENTION_FOLLOW_UPS),j=(0,d.useRows)(["att-checks"],o.CHECK_GAPS_TODAY),E=(0,d.useRows)(["att-registers"],r.ATTENTION_REGISTERS),$=(0,d.useRows)(["att-trial-feedback"],r.ATTENTION_TRIAL_FEEDBACK),T=(0,d.useRows)(["att-exam-fees"],r.ATTENTION_EXAM_FEES),S=(0,d.useRow)(["att-safeguarding"],o.SAFEGUARDING_TODAY),[I,k]=i.useState(!1),R=v.isLoading||S.isLoading||E.isLoading||$.isLoading||T.isLoading||j.isLoading||e.isLoading||s.isLoading||y.isLoading||g.isLoading||x.isLoading||b.isLoading||w.isLoading||N.isLoading,A=(e,t=3)=>e.slice(0,t).join(", ")+(e.length>t?"…":""),O=[],C=b.data;for(let e of(C&&C.medical_updates>0&&O.push({key:"med",n:C.medical_updates,when:"today",urgent:!0,href:"/requests",action:"Review",headline:`Medical update${1===C.medical_updates?"":"s"} to acknowledge`,detail:"Teachers see the change once you record it"}),E.data?.length&&O.push({key:"registers",n:E.data.length,when:"today",urgent:!0,href:`/teach/register/?session=${E.data[0].session_id}`,action:"Open",headline:`Register${1===E.data.length?"":"s"} not completed`,detail:E.data.slice(0,2).map(e=>`${e.class_name}, ${(0,u.relativeDay)(e.starts_at)}${e.teacher_name?` (${e.teacher_name})`:""}`).join(" · ")+(E.data.length>2?"…":"")}),T.data??[])){let t=e.unpaid+e.unbilled,i=new Date(e.exam_on).getTime()-Date.now()<1728e5;O.push({key:`exam-fees-${e.session_id}`,n:t,when:i?"today":"week",urgent:i,href:`/exams/register/?session=${e.session_id}`,action:"See who",headline:`Exam fee${1===t?"":"s"} unpaid: ${e.title}`,detail:`${(0,u.relativeDay)(e.exam_on)} \xb7 ${(0,u.money)(e.owed_minor)} owed${e.unbilled?` \xb7 ${e.unbilled} not billed yet`:""}`})}$.data?.length&&O.push({key:"trial-feedback",n:$.data.length,when:"today",href:"/enrolment",action:"Decide",headline:`Trial${1===$.data.length?"":"s"} to decide`,detail:$.data.slice(0,2).map(e=>`${e.child}, ${e.class_name}: ${p[e.recommendation??""]??"teacher’s comments in"}`).join(" · ")+($.data.length>2?"…":"")}),S.data?.no_lead&&O.push({key:"dsl",n:1,when:"today",urgent:!0,href:"/safeguarding",action:"Name your lead",headline:"No safeguarding lead named",detail:"Concerns come only to the owner, and one about the owner reaches nobody"}),S.data&&S.data.media_links>0&&O.push({key:"media-links",n:S.data.media_links,when:"week",href:"/safeguarding",action:"See which",headline:`Link${1===S.data.media_links?"":"s"} to another site showing children`,detail:"Hidden from families. Upload the file instead"}),S.data&&S.data.holds_due>0&&O.push({key:"holds",n:S.data.holds_due,when:"week",href:"/safeguarding",action:"Review",headline:`Legal hold${1===S.data.holds_due?"":"s"} to review`,detail:"Keep a hold only while it is still needed"}),j.data?.length&&O.push({key:"checks",n:j.data.length,when:"today",urgent:!0,href:"/safeguarding",action:"See who",headline:"Staff checks to sort",detail:j.data.slice(0,2).map(e=>`${e.name}: ${e.issue}`).join(" · ")+(j.data.length>2?"…":"")});let L=(0,m.liveExceptions)(e.data);L.length&&O.push({key:"pay",n:L.length,when:"today",urgent:L.some(e=>"held_credit"!==e.kind&&"unmatched"!==e.kind),href:"/billing",action:"Sort out",headline:`Payment exception${1===L.length?"":"s"}`,detail:(0,m.exceptionsSummary)(L)});let D=x.data;D&&D.families>0&&O.push({key:"overdue",n:D.families,when:"today",href:"/billing",action:"Chase",headline:`Account${1===D.families?"":"s"} overdue`,detail:`${(0,u.money)(D.overdue_minor)} on ${D.invoices} invoice${1===D.invoices?"":"s"}${D.oldest_due?` \xb7 oldest due ${(0,u.relativeDay)(D.oldest_due)}`:""}`});let M=(N.data??[]).filter(e=>e.due_now),F=(N.data??[]).filter(e=>!e.due_now);M.length&&O.push({key:"follow-now",n:M.length,when:"today",href:"/enrolment",action:"Follow up",headline:`Enquir${1===M.length?"y":"ies"} to follow up`,detail:A(M.map(e=>e.child_name??e.contact_name))}),v.data&&v.data.n>0&&O.push({key:"delivery",n:v.data.n,when:"today",urgent:!0,href:"/inbox?tab=delivery",action:"Fix",headline:`${1===v.data.n?"Email or text":"Emails or texts"} not delivered`,detail:`${A((v.data.names??"").split(", ").filter(Boolean))} \xb7 correct the address, resend or ring them`}),w.data&&w.data.awaiting>0&&O.push({key:"msg",n:w.data.awaiting,when:"today",href:"/inbox",action:"Reply",headline:`Famil${1===w.data.awaiting?"y":"ies"} waiting for a reply`,detail:(w.data.names??"")+(w.data.awaiting>3?"…":"")}),C&&(C.open_requests>0||C.pending_entries>0)&&O.push({key:"req",n:C.open_requests+C.pending_entries,when:"today",href:"/requests",action:"Open",headline:"Requests to answer",detail:[C.pending_entries?`${C.pending_entries} event entr${1===C.pending_entries?"y":"ies"}`:"",C.open_requests?`${C.open_requests} question${1===C.open_requests?"":"s"}`:""].filter(Boolean).join(" · ")}),F.length&&O.push({key:"follow-soon",n:F.length,when:"week",href:"/enrolment",action:"See who",headline:`Enquiry follow-up${1===F.length?"":"s"} later this week`,detail:F.slice(0,3).map(e=>`${e.child_name??e.contact_name} (${(0,u.relativeDay)(e.next_action_on)})`).join(", ")+(F.length>3?"…":"")});let P=(y.data??[]).filter(e=>!$.data?.some(t=>t.trial_id===e.trial_id));if(P.length&&O.push({key:"trial-follow-up",n:P.length,when:"today",action:"Follow up",href:1===P.length&&P[0].enquiry_id?`/enrolment?enquiry=${P[0].enquiry_id}`:"/enrolment",headline:`Trial${1===P.length?"":"s"} to follow up`,detail:P.slice(0,2).map(e=>`${e.child}, ${e.class_name}, ${e.days} day${1===e.days?"":"s"} ago${e.recommendation?` (${p[e.recommendation]})`:""}`).join(" · ")+(P.length>2?"…":"")}),s.data?.filter(e=>e.waiting>0).forEach(e=>O.push({key:e.id,n:e.waiting,when:"week",href:`/classes?id=${e.id}`,action:"Waiting list",headline:`Waiting for ${e.name}`,detail:`Class full \xb7 ${e.enrolled} of ${e.capacity}`})),g.data?.length){let e=new Set(g.data.map(e=>e.student_id)).size;O.push({key:"retention",n:e,when:"week",href:"/reports#r-signals",action:"See who",headline:`Student${1===e?"":"s"} to check on`,detail:g.data.slice(0,2).map(e=>`${e.student}: ${e.reason.charAt(0).toLowerCase()}${e.reason.slice(1)}`).join(" · ")+(g.data.length>2?"…":"")})}let B=(0,h.groupAttention)(O,5,I),U=O.some(e=>e.urgent),Y=e=>(0,t.jsx)("li",{children:(0,t.jsxs)(a.default,{href:e.href,className:"group grid grid-cols-[2.75rem_minmax(0,1fr)_auto] items-start gap-x-3 py-3",children:[(0,t.jsx)("span",{className:(0,f.cn)("font-display text-[1.75rem] leading-none tnum",e.urgent?"text-critical":"text-ink"),children:e.n}),(0,t.jsxs)("span",{className:"min-w-0",children:[(0,t.jsxs)("span",{className:"block font-semibold leading-snug",children:[e.headline,e.urgent&&(0,t.jsx)("span",{className:"sr-only",children:" (urgent)"})]}),e.detail&&(0,t.jsx)("span",{className:"line-clamp-2 text-[0.8125rem] text-ink-3",children:e.detail})]}),(0,t.jsxs)("span",{className:"flex items-center gap-1 pt-0.5 text-[0.8125rem] font-semibold text-accent-text group-hover:underline",children:[e.action,(0,t.jsx)(n.ArrowRight,{className:"size-3.5","aria-hidden":!0})]})]})},e.key),q=(e,i)=>i.length>0&&(0,t.jsxs)("div",{children:[(0,t.jsx)("h3",{className:"label pt-3",children:e}),(0,t.jsx)("ul",{className:"on-count divide-y divide-line",children:i.map(Y)})]});return(0,t.jsxs)("section",{children:[(0,t.jsx)(l.SectionHead,{title:"Needs attention",meta:R?void 0:O.length?`${O.length} thing${1===O.length?"":"s"}`:void 0}),R&&(0,t.jsx)("div",{className:"space-y-3 pt-3",children:[0,1,2].map(e=>(0,t.jsx)(l.Skeleton,{className:"h-12"},e))}),!R&&0===O.length&&(0,t.jsx)(l.EmptyState,{title:"Done for today",body:"Registers are complete, accounts are up to date and nobody is waiting on you."}),!R&&O.length>0&&!O.some(e=>"today"===e.when)&&(0,t.jsx)(l.StatusLine,{className:"pt-3",title:"Done for today",detail:"Nothing needs you today. Coming up this week:"}),q("Today",B.today),q("This week",B.week),!R&&U&&(0,t.jsx)("p",{className:"pt-2 text-[0.7812rem] text-ink-3",children:"Red numbers are urgent: deal with them first."}),B.hidden>0&&(0,t.jsxs)(l.Button,{size:"sm",variant:"ghost",className:"-ml-2 mt-1",onClick:()=>k(!0),children:[B.hidden," more"]}),I&&O.length>5&&(0,t.jsx)(l.Button,{size:"sm",variant:"ghost",className:"-ml-2 mt-1",onClick:()=>k(!1),children:"Show fewer"})]})}function w(){let e=(0,d.useRow)(["billing-summary"],c.SUMMARY).data;return(0,t.jsxs)("section",{children:[(0,t.jsx)(l.SectionHead,{title:"Money",href:"/billing",link:"Billing"}),e?(0,t.jsxs)("dl",{className:"grid grid-cols-2 gap-6 pt-3",children:[(0,t.jsxs)("div",{children:[(0,t.jsx)("dt",{className:"label",children:"Outstanding"}),(0,t.jsx)("dd",{className:"stat-number mt-1 text-[1.875rem] leading-none",children:(0,u.money)(e.outstanding_minor)}),(0,t.jsxs)("dd",{className:"mt-1 text-[0.8125rem] text-ink-3",children:[e.owing_families," famil",1===e.owing_families?"y":"ies",Number(e.overdue_minor)>0?` \xb7 ${(0,u.money)(e.overdue_minor)} overdue`:""]})]}),(0,t.jsxs)("div",{children:[(0,t.jsx)("dt",{className:"label",children:"Collected, 30 days"}),(0,t.jsx)("dd",{className:"stat-number mt-1 text-[1.875rem] leading-none",children:(0,u.money)(e.collected_30d_minor)}),(0,t.jsx)("dd",{className:"mt-1 text-[0.8125rem] text-ink-3",children:"Card, transfer and cash"})]})]}):(0,t.jsx)(l.Skeleton,{className:"mt-3 h-16"})]})}function v({title:e,rows:i,empty:n,render:s,href:d,link:r}){return(0,t.jsxs)("section",{className:"min-w-0",children:[(0,t.jsxs)("div",{className:"mb-1 flex items-baseline gap-3",children:[(0,t.jsx)("h2",{className:"section-title flex-1",children:e}),d&&(0,t.jsx)(a.default,{href:d,className:"text-[0.8125rem] font-semibold text-accent-text hover:underline",children:r})]}),i.isLoading&&(0,t.jsx)(l.Skeleton,{className:"mt-2 h-20"}),i.data?.length===0&&(0,t.jsx)("p",{className:"py-3 text-sm text-ink-3",children:n}),(0,t.jsx)("ul",{className:"divide-y divide-line",children:i.data?.slice(0,4).map((e,i)=>(0,t.jsx)("li",{className:"py-2.5",children:s(e)},i))})]})}function N(){let e=(0,d.useRows)(["recent-enrolments"],r.RECENT_ENROLMENTS);return(0,t.jsx)(v,{title:"New in class",rows:e,empty:"No new enrolments yet.",render:e=>(0,t.jsxs)("div",{className:"flex items-baseline justify-between gap-3",children:[(0,t.jsxs)("span",{className:"min-w-0",children:[(0,t.jsxs)("span",{className:"font-medium",children:[e.first_name," ",e.last_name]}),(0,t.jsx)("span",{className:"block truncate text-[0.8125rem] text-ink-3",children:e.class_name})]}),(0,t.jsx)("span",{className:"shrink-0 text-[0.7812rem] text-ink-3",children:(0,u.relativeDay)(e.started_on)})]})})}function j(){let e=(0,d.useRows)(["upcoming-trials"],r.UPCOMING_TRIALS);return(0,t.jsx)(v,{title:"Trials coming up",rows:e,href:"/enrolment",link:"Enrolment",empty:"No trials booked.",render:e=>(0,t.jsxs)("div",{className:"flex items-baseline justify-between gap-3",children:[(0,t.jsxs)("span",{className:"min-w-0",children:[(0,t.jsx)("span",{className:"font-medium",children:e.who}),(0,t.jsx)("span",{className:"block truncate text-[0.8125rem] text-ink-3",children:e.class_name})]}),(0,t.jsx)("span",{className:"shrink-0 text-[0.7812rem] text-ink-3",children:e.starts_at?(0,u.dayDateTime)(e.starts_at):"Not booked"})]})})}function E(){let e=(0,d.useRows)(["recent-messages"],r.RECENT_MESSAGES);return(0,t.jsx)(v,{title:"Recent messages",rows:e,href:"/inbox",link:"Messages",empty:"No messages yet.",render:e=>(0,t.jsxs)("div",{children:[(0,t.jsxs)("div",{className:"flex items-baseline justify-between gap-3",children:[(0,t.jsx)("span",{className:"min-w-0 truncate font-medium",children:e.subject||e.body}),(0,t.jsx)("span",{className:"shrink-0 text-[0.7812rem] text-ink-3",children:(0,u.relativeDay)(e.sent_at)})]}),(0,t.jsx)("span",{className:"block truncate text-[0.8125rem] text-ink-3",children:"direct"===e.kind?e.family_name:"class_broadcast"===e.kind?e.class_name:"Everyone"})]})})}e.s(["default",0,function(){return(0,t.jsx)(y,{})}],95227)},93055,e=>{"use strict";var t=e.i(43476),i=e.i(71645),a=e.i(22016),n=e.i(7233),s=e.i(65712),d=e.i(13927),l=e.i(60430),r=e.i(90514),o=e.i(26494),c=e.i(17658),m=e.i(50293),_=e.i(75379);let u={failed_card:{word:"Declined",tone:"critical"},disputed:{word:"Disputed",tone:"critical"},charged_back:{word:"Charged back",tone:"critical"},refund_failed:{word:"Refund failed",tone:"critical"},unmatched:{word:"Not matched",tone:"caution"},held_credit:{word:"Overpaid",tone:"ink"}},f=e=>"card"===e.source||"direct_debit"===e.source;function h({e,onOpenInvoice:i,onMatch:n,onResolve:s}){let d=(0,t.jsx)(c.Button,{size:"sm",variant:"ghost",onClick:s,children:"unmatched"===e.kind?"Dismiss":"held_credit"===e.kind?"Keep as credit":"Mark resolved"});switch(e.action){case"match":return(0,t.jsxs)(t.Fragment,{children:[(0,t.jsx)(c.Button,{size:"sm",onClick:n,children:"Match"}),d]});case"open_invoice":return(0,t.jsxs)(t.Fragment,{children:[e.invoice_id&&(0,t.jsxs)(c.Button,{size:"sm",onClick:()=>i(e.invoice_id),children:["Open ",e.invoice_number]}),d]});case"credit":return(0,t.jsxs)(t.Fragment,{children:[e.family_id&&(0,t.jsx)(a.default,{href:`/people?id=${e.family_id}`,children:(0,t.jsx)(c.Button,{size:"sm",tabIndex:-1,children:"Refund from family"})}),d]});default:return d}}function p({onClose:e}){let[a]=i.useState(o.newIdempotencyKey),[n,d]=i.useState(""),[r,u]=i.useState("bank_transfer"),[f,h]=i.useState((0,_.isoDate)(new Date)),[y,g]=i.useState(""),[x,b]=i.useState(""),w=(0,_.toMinor)(n),v=(0,l.useWrite)(m.RECORD_UNMATCHED_HERE,{onDone:e,saved:()=>`${(0,_.money)(w)} kept to match later`});return(0,t.jsxs)(s.RecordSheet,{title:"Money we can’t place yet",subtitle:"A bank transfer or cash that names no family or invoice you recognise. It waits under Payment exceptions until you match it.",onClose:e,onSave:()=>v.mutate([w,r,f||null,y.trim()||null,x.trim()||null,a]),saving:v.isPending,error:v.error,canSave:null!=w&&w>0,saveLabel:"Keep to match",children:[(0,t.jsx)(c.Field,{label:"Amount",htmlFor:"unp-a",required:!0,error:n&&null==w?"Enter an amount like 45.00":void 0,children:(0,t.jsx)(c.Input,{id:"unp-a",inputMode:"decimal",placeholder:"0.00",value:n,onChange:e=>d(e.target.value),className:"tnum"})}),(0,t.jsxs)("div",{className:"grid grid-cols-2 gap-3",children:[(0,t.jsx)(c.Field,{label:"How it came",htmlFor:"unp-m",children:(0,t.jsxs)(c.Select,{id:"unp-m",value:r,onChange:e=>u(e.target.value),children:[(0,t.jsx)("option",{value:"bank_transfer",children:"Bank transfer"}),(0,t.jsx)("option",{value:"cash",children:"Cash"})]})}),(0,t.jsx)(c.Field,{label:"Received",htmlFor:"unp-d",children:(0,t.jsx)(c.Input,{id:"unp-d",type:"date",max:(0,_.isoDate)(new Date),value:f,onChange:e=>h(e.target.value)})})]}),(0,t.jsx)(c.Field,{label:"Reference",htmlFor:"unp-r",hint:"As it appears on the bank statement.",children:(0,t.jsx)(c.Input,{id:"unp-r",value:y,onChange:e=>g(e.target.value),maxLength:120,placeholder:"J SMITH DANCE"})}),(0,t.jsx)(c.Field,{label:"Note",htmlFor:"unp-n",children:(0,t.jsx)(c.Input,{id:"unp-n",value:x,onChange:e=>b(e.target.value),maxLength:200})})]})}function y({e,onClose:a}){let n=(0,d.useRows)(["family-options"],m.FAMILY_OPTIONS),[r,o]=i.useState(""),[u,f]=i.useState(""),h=(0,d.useRows)(["family-open-invoices",r],m.FAMILY_OPEN_INVOICES,[r],{enabled:!!r}),p=h.data?.find(e=>e.id===u),g=p?Number(e.amount_minor)-Number(p.owed_minor):0,x=n.data?.find(e=>e.id===r)?.name,b=(0,l.useWrite)(m.MATCH_UNMATCHED,{onDone:a,saved:()=>`${(0,_.money)(e.amount_minor)} matched to ${x??"the family"}`});return(0,t.jsxs)(s.RecordSheet,{title:`Match ${(0,_.money)(e.amount_minor)}`,subtitle:e.detail??void 0,onClose:a,onSave:()=>b.mutate([e.unmatched_id,r,u||null]),saving:b.isPending,error:b.error,canSave:!!r,saveLabel:"Match",children:[(0,t.jsx)(c.Field,{label:"Family",htmlFor:"m-f",required:!0,children:(0,t.jsxs)(c.Select,{id:"m-f",value:r,onChange:e=>{o(e.target.value),f("")},children:[(0,t.jsx)("option",{value:"",children:"Choose a family"}),n.data?.map(e=>(0,t.jsxs)("option",{value:e.id,children:[e.name,e.guardian?` \xb7 ${e.guardian}`:""]},e.id))]})}),r&&(0,t.jsx)(c.Field,{label:"Invoice",htmlFor:"m-i",hint:p&&g>0?`${(0,_.money)(g)} more than it owes: the rest goes on their account, oldest invoice first.`:"Or leave it: the money is applied to their oldest open invoices first.",children:(0,t.jsxs)(c.Select,{id:"m-i",value:u,onChange:e=>f(e.target.value),children:[(0,t.jsx)("option",{value:"",children:"Oldest open invoices first"}),h.data?.map(e=>(0,t.jsxs)("option",{value:e.id,children:[e.number," · ",(0,_.money)(e.owed_minor)," owed",e.due_on?`, due ${(0,_.relativeDay)(e.due_on)}`:""]},e.id))]})})]})}let g={failed_card:{title:"Mark the declined card resolved",hint:"It clears by itself once the invoice is paid.",placeholder:"Paid by transfer instead"},disputed:{title:"Mark the dispute resolved",hint:"Respond with the card provider first; say what you sent.",placeholder:"Evidence sent: register and invoice"},charged_back:{title:"Mark the chargeback resolved",hint:"The invoice stays owed until it is paid or credited.",placeholder:"Family paid again by transfer"},refund_failed:{title:"Mark the failed refund resolved",hint:"Hand the money back another way first, then say how.",placeholder:"Refunded by bank transfer on 2 Dec"},unmatched:{title:"Dismiss this money",hint:"Only when it is not the school’s: say what happened to it.",placeholder:"Not ours: returned to the sender"},held_credit:{title:"Keep it as credit",hint:"It comes off their next invoices automatically.",placeholder:"Kept for the spring term"}};function x({e,onClose:a}){let n=g[e.kind],[d,r]=i.useState(""),o=(0,l.useWrite)(m.RESOLVE_EXCEPTION_HERE,{onDone:a,saved:()=>"Resolved, and noted in the history"});return(0,t.jsx)(s.RecordSheet,{title:n.title,subtitle:`${e.headline} \xb7 ${(0,_.money)(e.amount_minor)}${e.family_name?` \xb7 ${e.family_name}`:""}`,onClose:a,onSave:()=>o.mutate([e.key,d.trim()]),saving:o.isPending,error:o.error,canSave:d.trim().length>=3,saveLabel:"unmatched"===e.kind?"Dismiss":"held_credit"===e.kind?"Keep as credit":"Mark resolved",children:(0,t.jsx)(c.Field,{label:"What was done",htmlFor:"res-n",required:!0,hint:n.hint,children:(0,t.jsx)(c.Input,{id:"res-n",value:d,onChange:e=>r(e.target.value),maxLength:300,placeholder:n.placeholder})})})}e.s(["PaymentExceptions",0,function({onOpenInvoice:e}){let a=(0,d.useRows)(["payment-exceptions"],m.PAYMENT_EXCEPTIONS),[s,l]=i.useState(null),o=a.data??[];return(0,t.jsxs)("section",{"aria-labelledby":"exc-h",children:[(0,t.jsx)(c.SectionHead,{id:"exc-h",title:"Payment exceptions",meta:a.data?o.length?`${o.length} to sort out`:"None":void 0,action:(0,t.jsxs)(c.Button,{size:"sm",variant:"ghost",onClick:()=>l("record"),children:[(0,t.jsx)(n.Plus,{className:"size-4","aria-hidden":!0})," Money we can’t place"]})}),a.isLoading&&(0,t.jsx)("div",{className:"space-y-3 pt-3",children:[0,1].map(e=>(0,t.jsx)(c.Skeleton,{className:"h-14"},e))}),null!=a.error&&(0,t.jsx)("div",{className:"pt-3",children:(0,t.jsx)(c.ErrorState,{error:a.error,onRetry:()=>a.refetch()})}),a.data&&0===o.length&&(0,t.jsx)("p",{className:"py-3 text-[0.875rem] text-ink-3",children:"Nothing to sort out: no declined cards, disputes, failed refunds or money waiting to be matched."}),(0,t.jsx)("ul",{className:"divide-y divide-line",children:o.map(i=>(0,t.jsxs)("li",{className:"grid grid-cols-[minmax(0,1fr)_auto] gap-x-4 gap-y-2 py-3 sm:grid-cols-[7.5rem_minmax(0,1fr)_auto] sm:items-center",children:[(0,t.jsx)("span",{className:"hidden sm:block",children:(0,t.jsx)(c.Word,{tone:u[i.kind].tone,children:u[i.kind].word})}),(0,t.jsxs)("span",{className:"min-w-0",children:[(0,t.jsx)("span",{className:"sm:hidden",children:(0,t.jsx)(c.Word,{tone:u[i.kind].tone,children:u[i.kind].word})}),(0,t.jsxs)("span",{className:"block font-semibold leading-snug",children:[i.headline,f(i)&&!(0,r.cardPaymentsEnabled)()&&(0,t.jsx)("span",{className:"font-normal text-ink-3",children:" (demo)"})]}),(0,t.jsxs)("span",{className:"block text-[0.8125rem] text-ink-2",children:[i.family_name??"No family yet",i.happened_at?` \xb7 ${(0,_.relativeDay)(i.happened_at)}`:""]}),i.detail&&(0,t.jsx)("span",{className:"block text-[0.8125rem] text-ink-3",children:i.detail})]}),(0,t.jsx)("span",{className:"stat-number row-start-1 text-right text-[1.25rem] leading-none tnum sm:row-start-auto sm:col-start-3 sm:hidden",children:(0,_.money)(i.amount_minor)}),(0,t.jsxs)("div",{className:"col-span-2 flex flex-wrap items-center gap-2 sm:col-span-1 sm:col-start-3 sm:justify-end",children:[(0,t.jsx)("span",{className:"stat-number mr-2 hidden text-[1.25rem] leading-none tnum sm:inline",children:(0,_.money)(i.amount_minor)}),(0,t.jsx)(h,{e:i,onOpenInvoice:e,onMatch:()=>l({match:i}),onResolve:()=>l({resolve:i})})]})]},i.key))}),"record"===s&&(0,t.jsx)(p,{onClose:()=>l(null)}),s&&"object"==typeof s&&"match"in s&&(0,t.jsx)(y,{e:s.match,onClose:()=>l(null)}),s&&"object"==typeof s&&"resolve"in s&&(0,t.jsx)(x,{e:s.resolve,onClose:()=>l(null)})]})},"exceptionsSummary",0,function(e){let t=t=>e.filter(e=>e.kind===t).length,i=[[t("failed_card"),"declined"],[t("disputed")+t("charged_back"),"disputed"],[t("refund_failed"),"refund failed"],[t("unmatched"),"not matched"],[t("held_credit"),"overpaid"]].filter(([e])=>e>0).map(([e,t])=>`${e} ${t}`),a=e.reduce((e,t)=>e+Number(t.amount_minor),0);return`${(0,_.money)(a)} \xb7 ${i.join(" · ")}`},"liveExceptions",0,function(e){return(e??[]).filter(e=>(0,r.cardPaymentsEnabled)()||!f(e))}])},886,e=>{"use strict";e.s(["dateWithYear",0,function(e){if(!e)return"—";let t=e instanceof Date?e:new Date(10===String(e).length?`${e}T12:00:00Z`:e);return Number.isNaN(t.getTime())?"—":new Intl.DateTimeFormat("en-GB",{day:"numeric",month:"short",year:"numeric",timeZone:"Europe/London"}).format(t)},"groupAttention",0,function(e,t=5,i=!1){let a=[...e.filter(e=>"today"===e.when),...e.filter(e=>"week"===e.when)],n=i?a:a.slice(0,t);return{today:n.filter(e=>"today"===e.when),week:n.filter(e=>"week"===e.when),hidden:a.length-n.length}},"officeAgeFit",0,function(e,t){return null==e||null==t.age_min&&null==t.age_max?"fits":null!=t.age_min&&t.age_min>=18&&e<18||null!=t.age_max&&t.age_max<18&&e>=18?"never":null!=t.age_min&&e<t.age_min||null!=t.age_max&&e>t.age_max?"teacher":"fits"},"paidAndCredited",0,function(e){let t=Math.max(0,Number(e.credited_minor??0)),i=Math.max(0,Number(e.paid_minor)-t),a=Math.max(0,Number(e.total_minor)-Number(e.paid_minor));return{total:Number(e.total_minor),credited:t,paid:i,toPay:a}},"pastTense",0,function(e){return e.replace(/\bwill be\b/g,"were")},"pickerLabels",0,function(e){let t=new Map;for(let i of e)t.set(i.name.trim().toLowerCase(),(t.get(i.name.trim().toLowerCase())??0)+1);let i=new Map;for(let a of e){if((t.get(a.name.trim().toLowerCase())??0)<2){i.set(a.id,a.name);continue}let e=[a.guardian,a.children,a.postcode].map(e=>e?.trim()).filter(Boolean);i.set(a.id,e.length?`${a.name} (${e.join("; ")})`:a.name)}return i},"plural",0,function(e,t,i){let a=Number(e??0);return`${a.toLocaleString("en-GB")} ${1===a?t:i??t+"s"}`},"reminderReach",0,function(e){return{reached:e.filter(e=>e.uses_app),unreached:e.filter(e=>!e.uses_app)}}])},26494,e=>{"use strict";e.s(["newIdempotencyKey",0,function(){let e=globalThis.crypto;if(e&&"function"==typeof e.randomUUID)return`pay-${e.randomUUID()}`;let t=new Uint8Array(16);if(e&&"function"==typeof e.getRandomValues)e.getRandomValues(t);else for(let e=0;e<t.length;e++)t[e]=Math.floor(256*Math.random());return`pay-${[...t].map(e=>e.toString(16).padStart(2,"0")).join("")}`}])},90514,e=>{"use strict";var t=e.i(47167);e.s(["cardPaymentsEnabled",0,()=>"stripe"===t.default.env.NEXT_PUBLIC_PAYMENTS_PROVIDER])},50293,e=>{"use strict";let t=`
select
  coalesce((select sum(balance_minor) from family where deleted_at is null and balance_minor > 0), 0)::bigint as outstanding_minor,
  (select count(*)::int from family where deleted_at is null and balance_minor > 0) as owing_families,
  coalesce((select sum(total_minor - paid_minor) from invoice where deleted_at is null
             and status in ('issued','part_paid','refunded') and due_on < current_date), 0)::bigint as overdue_minor,
  (select count(*)::int from invoice where deleted_at is null
     and status in ('issued','part_paid','refunded') and due_on < current_date) as overdue_invoices,
  (select count(*)::int from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and exists (select 1 from invoice i where i.id = p.invoice_id
       and i.status in ('issued','part_paid'))) as failed_payments,
  coalesce((select sum(p.amount_minor) from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and exists (select 1 from invoice i where i.id = p.invoice_id
       and i.status in ('issued','part_paid'))), 0)::bigint as failed_minor,
  coalesce((select sum(amount_minor - refunded_minor) from payment where deleted_at is null
     and succeeded_at >= now() - interval '30 days' and method not in ('account','credit')), 0)::bigint
     as collected_30d_minor,
  coalesce((select -sum(balance_minor) from family where deleted_at is null and balance_minor < 0), 0)::bigint as credit_minor`,i=`
with loc as (select id from location where name = $1 and deleted_at is null),
m as (select lm.* from location_money lm where lm.location_id in (select id from loc)),
fam_here as (select distinct s.family_id from enrolment e join student s on s.id = e.student_id join class c on c.id = e.class_id
              where e.status = 'active' and e.deleted_at is null and c.location_id in (select id from loc)),
inv_here as (select i.* from invoice i where i.deleted_at is null and (
               exists (select 1 from invoice_item ii join class c on c.id = ii.class_id
                        where ii.invoice_id = i.id and ii.deleted_at is null and c.location_id in (select id from loc))
               or (not exists (select 1 from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null and ii.class_id is not null)
                   and i.family_id in (select family_id from fam_here))))
select
  coalesce((select sum(outstanding_minor) from m), 0)::bigint as outstanding_minor,
  (select count(distinct family_id)::int from inv_here where status in ('issued','part_paid')) as owing_families,
  coalesce((select sum(overdue_minor) from m), 0)::bigint as overdue_minor,
  (select count(*)::int from inv_here where status in ('issued','part_paid','refunded') and due_on < current_date) as overdue_invoices,
  (select count(*)::int from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and p.invoice_id in (select id from inv_here where status in ('issued','part_paid'))) as failed_payments,
  coalesce((select sum(p.amount_minor) from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and p.invoice_id in (select id from inv_here where status in ('issued','part_paid'))), 0)::bigint as failed_minor,
  coalesce((select sum(collected_30d_minor) from m), 0)::bigint as collected_30d_minor,
  coalesce((select -sum(balance_minor) from family where deleted_at is null and balance_minor < 0
     and id in (select family_id from fam_here)), 0)::bigint as credit_minor`,a=e=>`array(select distinct l.name from student s
   join enrolment e on e.student_id = s.id and e.status = 'active' and e.deleted_at is null
   join class c on c.id = e.class_id join location l on l.id = c.location_id
  where s.family_id = ${e} and s.deleted_at is null order by l.name)`,n=`coalesce(nullif(array(select distinct l.name from invoice_item it
   join class c on c.id = it.class_id join location l on l.id = c.location_id
  where it.invoice_id = i.id and it.deleted_at is null order by l.name), '{}'), ${a("f.id")})`,s=`
select i.id, i.number, i.status, i.issued_on, i.due_on, i.total_minor, i.paid_minor,
       f.id as family_id, f.name as family_name,
       (select g.full_name from guardian g where g.id = i.billed_guardian_id) as billed_to,
       (select coalesce(sum(p.amount_minor - p.refunded_minor), 0) from payment p
         where p.invoice_id = i.id and p.deleted_at is null and p.credit_note_id is not null)::bigint as credited_minor,
       (i.status in ('issued','part_paid','refunded') and i.due_on < current_date) as overdue,
       exists (select 1 from payment p where p.invoice_id = i.id and p.deleted_at is null
                and p.failure_code is not null and p.succeeded_at is null)
         and i.status in ('issued','part_paid') as failed,
       (select string_agg(description, ', ' order by created_at) from invoice_item it
         where it.invoice_id = i.id and it.deleted_at is null) as lines,
       exists (select 1 from invoice_view v where v.invoice_id = i.id) as seen,
       ${n} as locations
  from invoice i join family f on f.id = i.family_id
 where i.deleted_at is null
 order by (i.status = 'draft') desc,
          (i.status in ('issued','part_paid','refunded')) desc,
          i.due_on desc nulls last, i.number desc`,d=`
select i.id, i.number, i.status, i.issued_on, i.due_on, i.total_minor, i.paid_minor,
       i.subtotal_minor, i.discount_minor, i.note, i.void_reason,
       f.id as family_id, f.name as family_name, f.balance_minor as family_balance_minor,
       (select g.full_name from guardian g where g.id = i.billed_guardian_id) as billed_to,
       app.family_available_credit(f.id) as available_credit_minor,
       (select coalesce(sum(p.amount_minor - p.refunded_minor), 0) from payment p
         where p.invoice_id = i.id and p.deleted_at is null and p.credit_note_id is not null)::bigint as credited_minor,
       (i.status in ('issued','part_paid','refunded') and i.due_on < current_date) as overdue
  from invoice i join family f on f.id = i.family_id
 where i.id = $1`,l=`
select it.id, it.kind, it.description, it.quantity, it.unit_minor, it.discount_minor, it.total_minor,
       s.first_name as student_name
  from invoice_item it left join student s on s.id = it.student_id
 where it.invoice_id = $1 and it.deleted_at is null
 order by it.created_at`,r=`
select id, amount_minor, refunded_minor, method, provider, failure_code, succeeded_at, created_at, note, credit_note_id
  from payment where invoice_id = $1 and deleted_at is null
 order by created_at`,o=`
select f.id, f.name, f.balance_minor,
       (select g.full_name from guardian g
         where g.family_id = f.id and g.deleted_at is null order by g.is_primary desc, g.created_at limit 1) as guardian,
       (select string_agg(s.first_name, ', ' order by s.first_name) from student s
         where s.family_id = f.id and s.deleted_at is null) as children,
       f.postcode
  from family f where f.deleted_at is null order by f.name`,c=`
select s.id as student_id, s.first_name as student_name, c.id as class_id, c.name as class_name,
       coalesce(e.price_minor, c.price_minor) as price_minor, c.pricing
  from enrolment e
  join student s on s.id = e.student_id
  join class c on c.id = e.class_id
 where s.family_id = $1 and e.status = 'active' and e.deleted_at is null and c.deleted_at is null
 order by s.first_name, c.name`,m=`
select id, number, amount_minor, reason, applied_minor, refunded_minor, account_minor, created_at
  from credit_note where invoice_id = $1 order by created_at`,_=`
select f.id, f.name, f.balance_minor, app.family_available_credit(f.id) as credit_minor,
       coalesce((select sum(total_minor - paid_minor) from invoice i where i.family_id = f.id and i.deleted_at is null
                  and i.status in ('issued','part_paid','refunded')), 0)::bigint as open_minor,
       app.payment_reference(f.name, f.id) as reference
  from family f where f.id = $1 and f.deleted_at is null`,u=`
with l as (
  select i.created_at as at, coalesce(i.issued_on, i.created_at::date) as on_date, 'invoice' as kind, i.number as ref,
         (select string_agg(it.description, ', ' order by it.created_at) from invoice_item it
           where it.invoice_id = i.id and it.deleted_at is null) as detail,
         i.total_minor as amount_minor
    from invoice i where i.family_id = $1 and i.deleted_at is null and i.status not in ('draft', 'void')
  union all
  select p.succeeded_at, p.succeeded_at::date, 'payment', i.number, p.method, -p.amount_minor
    from payment p left join invoice i on i.id = p.invoice_id
   where p.family_id = $1 and p.deleted_at is null and p.succeeded_at is not null
     and p.method in ('card', 'direct_debit', 'bank_transfer', 'cash')
  union all
  select p.succeeded_at, p.succeeded_at::date, 'credit', null, p.note, -p.amount_minor
    from payment p where p.family_id = $1 and p.deleted_at is null and p.succeeded_at is not null
     and p.method = 'credit' and p.credit_note_id is null
  union all
  select cn.created_at, cn.created_at::date, 'credit_note', cn.number, i.number || ' \xb7 ' || cn.reason, -cn.amount_minor
    from credit_note cn join invoice i on i.id = cn.invoice_id where cn.family_id = $1
  union all
  select r.created_at, r.created_at::date, 'refund', i.number, r.reason, r.amount_minor
    from refund r join payment p on p.id = r.payment_id left join invoice i on i.id = p.invoice_id
   where r.family_id = $1 and r.status = 'succeeded'
  union all
  -- Refunds from before they were itemised, and chargebacks. A refund that
  -- failed (0074) is not money handed back.
  select p.updated_at, p.updated_at::date, 'refund', i.number, null,
         p.refunded_minor - coalesce((select sum(r.amount_minor) from refund r where r.payment_id = p.id and r.status = 'succeeded'), 0)
    from payment p left join invoice i on i.id = p.invoice_id
   where p.family_id = $1 and p.deleted_at is null
     and p.refunded_minor > coalesce((select sum(r.amount_minor) from refund r where r.payment_id = p.id and r.status = 'succeeded'), 0)
)
select on_date, kind, ref, detail, amount_minor,
       sum(amount_minor) over (order by at, array_position(array['invoice','payment','credit','credit_note','refund'], kind)
                               rows unbounded preceding) as balance_minor
  from l order by at, array_position(array['invoice','payment','credit','credit_note','refund'], kind)`,f=`
select f.id as family_id, f.name as family_name, sum(i.total_minor - i.paid_minor)::bigint as overdue_minor,
       string_agg(i.number, ', ' order by i.due_on, i.number) as invoices, min(i.due_on) as oldest_due,
       app.last_payment_reminder(f.id) as last_reminded,
       exists (select 1 from guardian g where g.family_id = f.id and g.user_id is not null and g.deleted_at is null) as uses_app,
       ${a("f.id")} as locations
  from invoice i join family f on f.id = i.family_id
 where i.deleted_at is null and i.status in ('issued','part_paid','refunded')
   and i.total_minor > i.paid_minor and i.due_on < current_date
 group by f.id, f.name order by min(i.due_on), f.name`,h=`
select app.fill_payment_reminder($1, $2) as subject, app.fill_payment_reminder($1, $3) as body`,p=`
select b.studio_id, b.payee_name, b.sort_code, b.account_number, b.iban, b.updated_at
  from studio_bank_details b where b.studio_id = $1`,y=`
select f.id as family_id, app.payment_reference(f.name, f.id) as reference,
       b.payee_name, b.sort_code, b.account_number, b.iban, app.cards_enabled(f.studio_id) as cards
  from family f left join studio_bank_details b on b.studio_id = f.studio_id
 where f.deleted_at is null and f.id in (select app.guardian_family_ids())
 order by f.created_at limit 1`,g=`
select subject, body from communication_template
 where name = 'Payment reminder' and deleted_at is null limit 1`,x=`
select split_part(full_name, ' ', 1) as first_name from guardian
 where family_id = $1 and deleted_at is null order by is_primary desc limit 1`,b=`
insert into communication (studio_id, kind, channel, family_id, subject, body, sent_by)
select studio_id, 'direct', 'in_app', id, $2, $3, auth.uid() from family where id = $1
returning id`,w=`
select r.id, t.name as term_name, r.period_month, r.status, r.due_on, r.invoice_count, r.total_minor, r.created_at, r.issued_at
  from billing_run r join term t on t.id = r.term_id
 where r.status <> 'discarded' order by r.created_at desc limit 10`,v=`
select d.id, d.family_id, f.name as family_name, d.kind, d.amount, d.reason, d.note, d.starts_on, d.ends_on
  from family_discount d join family f on f.id = d.family_id
 where d.deleted_at is null and d.ended_at is null and (d.ends_on is null or d.ends_on >= current_date)
 order by f.name`,N=`
insert into family_discount (family_id, kind, amount, reason, note, starts_on, ends_on)
values ($1, $2, $3, $4, nullif($5, ''), coalesce($6::date, current_date), $7::date) returning id`,j=`
select f.id, f.name,
       (select g.full_name from guardian g
         where g.family_id = f.id and g.deleted_at is null order by g.is_primary desc, g.created_at limit 1) as guardian,
       (select string_agg(s.first_name, ', ' order by s.first_name) from student s
         where s.family_id = f.id and s.deleted_at is null) as children,
       f.postcode
  from family f where f.deleted_at is null and not f.is_prospect order by f.name`,E=`
with lines as (
  select i.id, i.number, f.name as contact, (select g.email from guardian g where g.family_id = f.id and g.deleted_at is null
            order by g.is_primary desc, g.created_at limit 1) as email,
         coalesce(i.issued_on, i.created_at::date) as inv_date, i.due_on, t.name as term,
         ii.description, ii.quantity, ii.total_minor, ii.created_at, 0 as ord
    from invoice i join family f on f.id = i.family_id join invoice_item ii on ii.invoice_id = i.id and ii.deleted_at is null
    left join term t on t.id = i.term_id
   where i.deleted_at is null and i.status not in ('draft', 'void')
  union all
  select i.id, i.number, f.name, null, coalesce(i.issued_on, i.created_at::date), i.due_on, t.name,
         'Discount', 1, -i.discount_minor, i.created_at, 1
    from invoice i join family f on f.id = i.family_id left join term t on t.id = i.term_id
   where i.deleted_at is null and i.status not in ('draft', 'void') and i.discount_minor > 0
  union all
  -- Credit notes: a negative sales invoice, which Xero imports as a credit note.
  select cn.id, cn.number, f.name, null, cn.created_at::date, cn.created_at::date, i.number,
         'Credit note for ' || i.number || ': ' || cn.reason, 1, -cn.amount_minor, cn.created_at, 2
    from credit_note cn join invoice i on i.id = cn.invoice_id join family f on f.id = cn.family_id
)
select contact as "*ContactName", coalesce(email, '') as "EmailAddress", number as "*InvoiceNumber", coalesce(term, '') as "Reference",
       to_char(inv_date, 'DD/MM/YYYY') as "*InvoiceDate", to_char(due_on, 'DD/MM/YYYY') as "*DueDate",
       description as "*Description", quantity as "*Quantity", round(total_minor / quantity / 100.0, 2) as "*UnitAmount",
       '200' as "*AccountCode", 'No VAT' as "*TaxType", 'GBP' as "Currency"
  from lines order by number, ord, created_at`,$=`
select family_name as family, round(current_minor / 100.0, 2) as "0-30 days", round(d31_60 / 100.0, 2) as "31-60 days",
       round(d61_90 / 100.0, 2) as "61-90 days", round(d90_plus / 100.0, 2) as "90+ days", round(total / 100.0, 2) as total
  from app.aged_debt((select id from studio where app.is_admin(id) order by name limit 1)) a
 where $1::text is null or $1::text = any(${a("a.family_id")})`,T=`
select i.number, f.name as family, i.status::text as status, i.issued_on, i.due_on,
       round(i.subtotal_minor / 100.0, 2) as subtotal, round(i.discount_minor / 100.0, 2) as discount,
       round(i.total_minor / 100.0, 2) as total, round(i.paid_minor / 100.0, 2) as paid,
       round((i.total_minor - i.paid_minor) / 100.0, 2) as outstanding, t.name as term
  from invoice i join family f on f.id = i.family_id left join term t on t.id = i.term_id
 where i.deleted_at is null order by i.number`,S=`
select p.succeeded_at::date as date, f.name as family, i.number as invoice, p.method,
       round(p.amount_minor / 100.0, 2) as amount,
       case when p.failure_code is not null then 'failed' when p.succeeded_at is null then 'pending' else 'succeeded' end as status,
       p.provider_ref as reference
  from payment p join family f on f.id = p.family_id left join invoice i on i.id = p.invoice_id
 where p.deleted_at is null order by p.created_at`,I=`
select coalesce(b.mode, 'family') as mode, b.guardian_a, b.guardian_b, b.percent_a
  from family f left join family_billing b on b.family_id = f.id
 where f.id = $1`,k=`
select id, full_name from guardian where family_id = $1 and deleted_at is null order by is_primary desc, full_name`,R=`
select s.id, s.first_name, x.guardian_id
  from student s left join family_billing_child x on x.student_id = s.id
 where s.family_id = $1 and s.deleted_at is null order by s.date_of_birth`,A=`
select ac.id, ac.created_at, ac.family_id, f.name as family_name, s.first_name as child,
       app.session_label(ac.session_id) as session_label, ac.amount_minor, ac.status
  from absence_credit ac join family f on f.id = ac.family_id join student s on s.id = ac.student_id
 order by ac.created_at desc limit 50`,O=`
select id, absence_credit, absence_credit_fixed_minor, makeup_policy from studio where id in (select app.studio_ids()) limit 1`,C=`
update studio set absence_credit = $2, absence_credit_fixed_minor = $3 where id = $1 returning id`,L="(select id from studio where id in (select app.studio_ids()) limit 1)",D=`select * from app.payment_exceptions(${L})`,M=`select app.record_unmatched_payment(${L}, $1, $2, $3::date, $4, $5, $6) as id`,F=`select app.resolve_payment_exception(${L}, $1, $2)`,P=`
select id, number, total_minor - paid_minor as owed_minor, due_on from invoice
 where family_id = $1 and deleted_at is null and status in ('issued','part_paid','refunded') and total_minor > paid_minor
 order by due_on nulls last, number`,B=`select account_id, charges_enabled, payouts_enabled, details_submitted, requirements_due, updated_at
  from studio_stripe where studio_id = $1`;e.s(["ABSENCE_CREDITS",0,A,"ABSENCE_CREDIT_SETTING",0,O,"ADD_FAMILY_CREDIT",0,"select app.add_family_credit($1, $2, $3) as id","ADD_FAMILY_DISCOUNT",0,N,"AGED_DEBT_EXPORT",0,$,"BANK_DETAILS",0,p,"BILLING_LINES",0,"select * from app.billing_lines($1, $2::date, $3::uuid[])","BILLING_RUNS",0,w,"BILLING_SKIPPED",0,"select * from app.billing_skipped($1, $2::date)","BILLING_TERMS",0,"select id, name, starts_on, ends_on from term where deleted_at is null order by starts_on desc","CLASS_LOCATIONS",0,"select c.id, l.name as location from class c join location l on l.id = c.location_id where c.deleted_at is null","CREATE_BILLING_RUN",0,"select app.create_billing_run($1, $2::date, $3::date, $4::uuid[], $5) as id","CREATE_INVOICE",0,"select app.create_invoice($1, $2::jsonb, $3::date, $4, $5, $6) as id","DISCARD_BILLING_RUN",0,"select app.discard_billing_run($1)","DISCOUNT_RULES",0,"select id, kind, from_nth, percent, enabled from discount_rule order by kind desc","END_FAMILY_DISCOUNT",0,"select app.end_family_discount($1)","FAMILY_ACCOUNT",0,_,"FAMILY_BILLABLE",0,c,"FAMILY_BILLING",0,I,"FAMILY_BILLING_CHILDREN",0,R,"FAMILY_DISCOUNTS",0,v,"FAMILY_GUARDIANS",0,k,"FAMILY_OPEN_INVOICES",0,P,"FAMILY_OPTIONS",0,o,"FAMILY_PICK",0,j,"FAMILY_STATEMENT",0,u,"INVOICE",0,d,"INVOICES",0,s,"INVOICES_EXPORT",0,T,"INVOICE_CREDIT_NOTES",0,m,"INVOICE_ITEMS",0,l,"INVOICE_PAYMENTS",0,r,"INVOICE_SEEN",0,"select * from app.invoice_seen_summary($1)","ISSUE_BILLING_RUN",0,"select app.issue_billing_run($1) as n","ISSUE_CREDIT_NOTE",0,"select app.issue_credit_note($1, $2, $3, $4) as id","ISSUE_INVOICE",0,"select app.issue_invoice($1)","MARK_INVOICES_SEEN",0,"select app.mark_invoices_seen($1::uuid[]) as n","MATCH_UNMATCHED",0,"select app.match_unmatched_payment($1, $2, $3) as id","MY_PAYMENT_INFO",0,y,"NOTIFY_DUE",0,"select app.notify_invoices_due() as n","OVERDUE_FAMILIES",0,f,"PAYMENTS_EXPORT",0,S,"PAYMENT_EXCEPTIONS",0,D,"PRIMARY_GUARDIAN",0,x,"RECORD_PAYMENT_ONCE",0,"select app.record_payment($1, $2, $3, $4, $5, $6) as id","RECORD_UNMATCHED_HERE",0,M,"REFUND_PAYMENT",0,"select app.refund_payment($1, $2, $3, $4)","REMINDER_PREVIEW",0,h,"REMINDER_TEMPLATE",0,g,"RESOLVE_EXCEPTION_HERE",0,F,"SEND_DIRECT",0,b,"SEND_REMINDERS",0,"select app.send_payment_reminders($1::uuid[], $2, $3) as sent","SET_ABSENCE_CREDIT",0,C,"SET_BANK_DETAILS",0,"select app.set_bank_details($1, $2, $3, $4, $5)","SET_DISCOUNT_RULE",0,"update discount_rule set enabled = $2, percent = $3, from_nth = $4 where id = $1 returning id","SET_FAMILY_BILLING",0,"select app.set_family_billing($1, $2, $3, $4, $5, $6::jsonb)","STRIPE_STATE",0,B,"SUMMARY",0,t,"SUMMARY_AT",0,i,"UPCOMING_COSTS",0,"select * from app.upcoming_costs($1::uuid)","VOID_INVOICE",0,"select app.void_invoice($1, $2)","XERO_EXPORT",0,E])},21011,e=>{"use strict";let t=`
select c.id, c.name,
       c.capacity,
       app.class_enrolled_count(c.id) as enrolled,
       app.class_waitlist_count(c.id) as waiting,
       round(100.0 * app.class_enrolled_count(c.id) / nullif(c.capacity, 0))::int as pct
  from class c
 where c.deleted_at is null
   and app.class_enrolled_count(c.id) >= greatest(c.capacity - 1, 1)
 order by waiting desc, pct desc`,i=`
select cs.id, cs.class_id, c.name, cs.starts_at, cs.ends_at, cs.status,
       ds.name as style, ds.colour, lv.name as level,
       coalesce(cover.display_name, st.display_name) as teacher,
       coalesce(sr.name, r.name) as room, l.name as location,
       app.class_enrolled_count(c.id) as enrolled, c.capacity,
       (select count(*)::int from trial t
         where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null) as trials,
       cs.teacher_id is not null and cs.teacher_id is distinct from c.teacher_id as covered,
       cs.cancel_reason, cs.original_starts_at is not null as moved, st.display_name as usual_teacher,
       coalesce(cs.room_id, c.room_id) as room_id, cs.register_closed_at is not null as register_closed
  from class_session cs
  join class c on c.id = cs.class_id and c.deleted_at is null
  left join dance_style ds on ds.id = c.dance_style_id
  left join level lv on lv.id = c.level_id
  left join staff_member st on st.id = c.teacher_id
  left join staff_member cover on cover.id = cs.teacher_id
  left join room r on r.id = c.room_id
  left join room sr on sr.id = cs.room_id
  left join location l on l.id = c.location_id
 where cs.deleted_at is null
   and cs.starts_at >= $1::timestamptz and cs.starts_at < $2::timestamptz
 order by cs.starts_at, c.name`,a=i.replace("and cs.starts_at >= $1::timestamptz and cs.starts_at < $2::timestamptz","and cs.id = $1"),n=`
select e.id, e.started_on, s.first_name, s.last_name, c.name as class_name
  from enrolment e
  join student s on s.id = e.student_id
  join class c on c.id = e.class_id
 where e.deleted_at is null and e.status = 'active'
 order by e.started_on desc, e.created_at desc
 limit 6`,s=`
select t.id, t.status, cs.starts_at, c.name as class_name,
       coalesce(eq.child_name, s.first_name || ' ' || s.last_name) as who,
       eq.contact_name
  from trial t
  join class c on c.id = t.class_id
  left join class_session cs on cs.id = t.session_id
  left join enquiry eq on eq.id = t.enquiry_id
  left join student s on s.id = t.student_id
 where t.deleted_at is null and t.status in ('requested','booked')
 order by cs.starts_at nulls last
 limit 6`,d=`
select cm.id, cm.kind, cm.subject, cm.body, cm.sent_at,
       f.name as family_name, c.name as class_name
  from communication cm
  left join family f on f.id = cm.family_id
  left join class c on c.id = cm.class_id
 where cm.deleted_at is null
 order by cm.sent_at desc
 limit 5`,l=`
select count(*)::int as awaiting,
       string_agg(name, ', ' order by last_at) filter (where rn <= 3) as names
  from (select f.name, last.sent_at as last_at, row_number() over (order by last.sent_at) rn
          from family f
          join lateral (select inbound, sent_at from communication c
                         where c.family_id = f.id and c.kind = 'direct' and c.deleted_at is null
                         order by c.sent_at desc limit 1) last on last.inbound
         where f.deleted_at is null) t`,r=`
select
  (select count(*)::int from studio_request
    where deleted_at is null and status in ('open','in_progress')) as open_requests,
  (select count(*)::int from event_participant
    where deleted_at is null and status = 'requested') as pending_entries,
  (select count(*)::int from studio_request
    where deleted_at is null and status = 'open' and kind = 'medical_update') as medical_updates`,o=`select r.id, l.name || ' \xb7 ' || r.name as name from room r join location l on l.id = r.location_id
  where r.deleted_at is null order by l.name, r.name`,c=`
select count(distinct st.family_id)::int as n from enrolment e join student st on st.id = e.student_id
 where e.class_id = (select class_id from class_session where id = $1) and e.status = 'active' and e.deleted_at is null`,m=`
select t.name, (current_date - t.starts_on) / 7 + 1 as week, (t.ends_on - t.starts_on) / 7 + 1 as weeks
  from term t where t.deleted_at is null and current_date between t.starts_on and t.ends_on
 order by t.starts_on desc limit 1`,_=`
select e.id, e.stage::text as stage, e.contact_name, e.child_name, e.next_action_on,
       e.next_action_on <= current_date as due_now
  from enquiry e
 where e.deleted_at is null and e.stage not in ('enrolled', 'closed_lost')
   and e.next_action_on is not null and e.next_action_on < current_date + 7
 order by e.next_action_on, e.created_at`,u=`
select cs.starts_at, t.name as term_name,
       not exists (select 1 from class_session e join class ec on ec.id = e.class_id
                    where ec.term_id = c.term_id and e.deleted_at is null and e.starts_at < cs.starts_at) as term_start
  from class_session cs join class c on c.id = cs.class_id
  left join term t on t.id = c.term_id
 where cs.deleted_at is null and c.deleted_at is null and cs.status <> 'cancelled' and cs.starts_at >= $1::timestamptz
 order by cs.starts_at limit 1`,f=`select r.* from app.overdue_registers(
  (select id from studio where id in (select app.studio_ids()) limit 1)) r`,h=`select * from app.trials_to_decide(
  (select id from studio where id in (select app.studio_ids()) limit 1))`,p=`select * from app.exam_fees_unpaid(
  (select id from studio where id in (select app.studio_ids()) limit 1))`,y=`
select count(distinct family_id)::int as families, count(*)::int as invoices,
       coalesce(sum(total_minor - paid_minor), 0)::bigint as overdue_minor, min(due_on) as oldest_due
  from invoice
 where deleted_at is null and status in ('issued','part_paid') and due_on < current_date and total_minor > paid_minor`,g=`select * from app.trials_to_follow_up(
  (select id from studio where id in (select app.studio_ids()) limit 1))`,x=`select * from app.retention_signals(
  (select id from studio where id in (select app.studio_ids()) limit 1)) where open`;e.s(["ATTENTION_CAPACITY",0,t,"ATTENTION_EXAM_FEES",0,p,"ATTENTION_FOLLOW_UPS",0,_,"ATTENTION_MESSAGES",0,l,"ATTENTION_OVERDUE",0,y,"ATTENTION_REGISTERS",0,f,"ATTENTION_REQUESTS",0,r,"ATTENTION_RETENTION",0,x,"ATTENTION_TRIAL_FEEDBACK",0,h,"ATTENTION_TRIAL_FOLLOW_UP",0,g,"CANCEL_SESSION",0,"select app.cancel_session($1, $2, $3, $4)","COVER_CLASHES",0,"select session_id, class_name, starts_at, ends_at, location, needs_travel from app.cover_clashes($1, $2)","COVER_SESSION",0,"select app.cover_session($1, $2, $3, $4, $5, $6)","MOVE_SESSION",0,"select app.move_session($1, $2::timestamptz, $3, $4, $5)","NEXT_CLASS_WEEK",0,u,"RECENT_ENROLMENTS",0,n,"RECENT_MESSAGES",0,d,"ROOM_OPTIONS",0,o,"SESSIONS_BETWEEN",0,i,"SESSION_BY_ID",0,a,"SESSION_FAMILIES",0,c,"SESSION_HANDOVER",0,"select note as handover_note from app.cover_handovers($1)","STAFF_OPTIONS",0,"select id, display_name from staff_member where status = 'active' and deleted_at is null order by display_name","TERM_NOW",0,m,"UPCOMING_TRIALS",0,s])},60430,e=>{"use strict";var t=e.i(54616),i=e.i(12598),a=e.i(30224),n=e.i(31502),s=e.i(38325);async function d(e){await e.invalidateQueries({queryKey:["db"]})}e.s(["refreshAfterWrite",0,d,"useWrite",0,function(e,l){let{session:r}=(0,n.useSession)(),o=(0,i.useQueryClient)(),c="function"==typeof l?{onDone:l}:l??{};return(0,t.useMutation)({mutationFn:async t=>{let i=await (0,a.runAs)(r,i=>i(e,t));return await d(o),i},onSuccess:e=>{let t="function"==typeof c.saved?c.saved(e):c.saved;t&&(0,s.announceSaved)(t),c.onDone?.(e)}})}])}]);