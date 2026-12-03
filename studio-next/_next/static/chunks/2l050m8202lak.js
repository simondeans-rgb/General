(globalThis.TURBOPACK||(globalThis.TURBOPACK=[])).push(["object"==typeof document?document.currentScript:void 0,71689,e=>{"use strict";let s=(0,e.i(75254).default)("arrow-left",[["path",{d:"m12 19-7-7 7-7",key:"1l729n"}],["path",{d:"M19 12H5",key:"x3x0zl"}]]);e.s(["ArrowLeft",0,s],71689)},64659,e=>{"use strict";let s=(0,e.i(75254).default)("chevron-down",[["path",{d:"m6 9 6 6 6-6",key:"qrunsl"}]]);e.s(["ChevronDown",0,s],64659)},95468,e=>{"use strict";let s=(0,e.i(75254).default)("circle-check",[["circle",{cx:"12",cy:"12",r:"10",key:"1mglay"}],["path",{d:"m9 12 2 2 4-4",key:"dzmm74"}]]);e.s(["CheckCircle2",0,s],95468)},5899,e=>{"use strict";let s=(0,e.i(75254).default)("flag",[["path",{d:"M4 22V4a1 1 0 0 1 .4-.8A6 6 0 0 1 8 2c3 0 5 2 7.333 2q2 0 3.067-.8A1 1 0 0 1 20 4v10a1 1 0 0 1-.4.8A6 6 0 0 1 16 16c-3 0-5-2-8-2a6 6 0 0 0-4 1.528",key:"1jaruq"}]]);e.s(["Flag",0,s],5899)},7233,e=>{"use strict";let s=(0,e.i(75254).default)("plus",[["path",{d:"M5 12h14",key:"1ays0h"}],["path",{d:"M12 5v14",key:"s699le"}]]);e.s(["Plus",0,s],7233)},49381,e=>{"use strict";var s=e.i(43476),t=e.i(71645),a=e.i(22016),i=e.i(18566),n=e.i(54616),l=e.i(12598),r=e.i(71689),d=e.i(43531),o=e.i(95468),c=e.i(64659),_=e.i(5899),u=e.i(7233),m=e.i(37727),h=e.i(77326),f=e.i(43805),p=e.i(13927),g=e.i(30224),w=e.i(31502),b=e.i(17658),k=e.i(36261),x=e.i(27389),S=e.i(75379),v=e.i(45060);let j=e=>({going_well:e.going_well_chips??[],work_on:e.work_on_chips??[],note:e.note??"",work_on_note:e.work_on_note??"",resource:e.work_on_resource_id??null,skills:{}}),y=(e,s)=>e.going_well.join("|")===s.going_well.join("|")&&e.work_on.join("|")===s.work_on.join("|")&&e.note.trim()===s.note.trim()&&e.work_on_note.trim()===s.work_on_note.trim()&&e.resource===s.resource&&0===Object.keys(e.skills).length&&0===Object.keys(s.skills).length;function E(){let e=(0,i.useSearchParams)().get("session")??"",{session:o}=(0,w.useSession)(),u=(0,l.useQueryClient)(),E=(0,p.useRows)(["session-meta",e],"select cs.id, cs.class_id, c.name, cs.starts_at from class_session cs join class c on c.id = cs.class_id where cs.id = $1",[e],{enabled:!!e}),T=E.data?.[0],R=T?.class_id??"",O=(0,p.useRows)(["session-feedback",e],k.SESSION_FEEDBACK,[e],{enabled:!!e}),I=(0,p.useRows)(["class-chips",R],k.CLASS_CHIPS,[R],{enabled:!!R}),D=(0,p.useRows)(["class-depth",R],k.CLASS_DEPTH,[R],{enabled:!!R}),P=(0,p.useRows)(["previous-chips",e],k.PREVIOUS_SESSION_CHIPS,[e],{enabled:!!e}),M=(0,p.useRows)(["class-resources",R],x.CLASS_RESOURCES,[R],{enabled:!!R}),F=(0,p.useRows)(["session-goals",e],k.SESSION_GOALS,[e],{enabled:!!e}),H=D.data?.[0]?.depth??"full",K=k.DEPTHS.find(e=>e.key===H),[U,G]=t.useState({}),[z,q]=t.useState(null),[B,V]=t.useState(new Set),[Q,Y]=t.useState(null),[W,X]=t.useState(null),J=(O.data??[]).filter(e=>"present"===e.status||"late"===e.status||"trial"===e.status),Z=(O.data??[]).filter(e=>null==e.status&&!e.visiting).length,ee=new Map(J.map(e=>[e.student_id,e])),es=e=>U[e]??(ee.get(e)?j(ee.get(e)):j({})),et=Object.entries(U).filter(([e,s])=>ee.get(e)&&!y(s,j(ee.get(e)))),ea=t.useRef(!1),ei=(e,s)=>{ea.current||G(t=>({...t,[e]:s(t[e]??es(e))}))},en=(P.data??[]).filter(e=>ee.has(e.student_id)&&(e.going_well_chips?.length??0)+(e.work_on_chips?.length??0)>0),el=(0,n.useMutation)({mutationFn:async({share:s})=>{let t=et.map(([e,s])=>({student_id:e,going_well:s.going_well,work_on:s.work_on,note:s.note,work_on_note:s.work_on_note,work_on_resource_id:s.resource,replace:!0,skills:Object.entries(s.skills).map(([e,s])=>({skill_id:e,level:s}))})),a=et.filter(([e])=>ee.get(e)?.shared).length,i=Object.fromEntries(et);return(0,g.runAs)(o,async n=>{let[l]=t.length?await n(k.SAVE_CLASS_FEEDBACK,[e,JSON.stringify(t),!1]):[{n:0}];return s&&await n(k.SHARE_SESSION_FEEDBACK,[e]),{n:l?.n??0,share:s,edits:a,sent:i}})},onSuccess:async({n:s,share:t,edits:a,sent:i},{auto:n})=>{u.setQueriesData({predicate:s=>s.queryKey.includes("session-feedback")&&s.queryKey.includes(e)},e=>e?.map(e=>{let s=i[e.student_id],a=s?s.going_well.length||s.work_on.length||s.note.trim()||s.work_on_note.trim():e.going_well||e.work_on,n=s?{...e,going_well_chips:s.going_well,work_on_chips:s.work_on,note:s.note,work_on_note:s.work_on_note,work_on_resource_id:s.resource,going_well:a?e.going_well??"…":null,work_on:s.work_on.length||s.work_on_note?e.work_on??"…":null}:e;return t&&a?{...n,shared:!0}:n})),G(e=>Object.fromEntries(Object.entries(e).filter(([e,s])=>i[e]!==s))),X(new Date),n||(q(null),V(new Set),Y(t?"Shared with each child’s family, and they have been told.":a&&a===s?"Saved. Families see the change, marked as edited.":`${s-a} draft${s-a==1?"":"s"} saved. Nothing new is shared yet.`)),await u.invalidateQueries({queryKey:["db"]})}});ea.current=el.isPending&&!el.variables?.auto;let er=ea.current;t.useEffect(()=>{if(!et.length||el.isPending)return;let e=window.setTimeout(()=>el.mutate({share:!1,auto:!0}),1200);return()=>window.clearTimeout(e)},[U,el.isPending]);let ed=(O.data??[]).filter(e=>ee.has(e.student_id)&&(e.going_well||e.work_on)).length,eo=(O.data??[]).filter(e=>ee.has(e.student_id)&&e.shared).length,ec=(O.data??[]).filter(e=>(e.going_well||e.work_on)&&!e.shared).length,e_=J.length>0&&J.every(e=>B.has(e.student_id)),eu=e=>(I.data??[]).filter(s=>s.kind===e);return(0,s.jsx)(h.Shell,{title:T?T.name:"Class feedback",subtitle:T?`Feedback \xb7 ${(0,S.dateLong)(T.starts_at)} \xb7 ${(0,S.time)(T.starts_at)}`:void 0,allow:["owner","admin","teacher"],actions:(0,s.jsx)(a.default,{href:`/teach/register/?session=${e}`,"aria-label":"Back to the register",className:"grid size-11 place-items-center rounded-full text-ink-2 hover:bg-surface-2",children:(0,s.jsx)(r.ArrowLeft,{className:"size-5","aria-hidden":!0})}),children:(0,s.jsxs)("div",{className:"mx-auto max-w-2xl space-y-6",children:[Q&&(0,s.jsx)("div",{role:"status",children:(0,s.jsx)(b.StatusLine,{live:!1,title:Q,action:(0,s.jsx)(a.default,{href:"/teach",className:"shrink-0 text-[0.8125rem] font-semibold text-accent-text hover:underline",children:"Feedback to finish"})})}),null!=el.error&&(0,s.jsx)(b.ErrorState,{error:el.error}),O.isLoading&&(0,s.jsx)(b.Skeleton,{className:"h-40"}),O.data&&0===J.length&&(0,s.jsx)(b.EmptyState,{title:Z?"Take the register first":"Nobody to give feedback to",body:"Feedback is for the children who were there. Mark them present on the register.",action:(0,s.jsx)(a.default,{href:`/teach/register/?session=${e}`,children:(0,s.jsx)(b.Button,{tabIndex:-1,children:"Open register"})})}),J.length>0&&K&&(0,s.jsxs)("p",{className:"text-[0.8125rem] text-ink-3",children:[(0,s.jsx)(b.Word,{tone:"muted",children:K.label})," ",(0,s.jsxs)("span",{className:"ml-1",children:[K.pace,"notes"===H?" · no levels shown to children":""]})]}),J.length>0&&(0,s.jsx)($,{sessionId:e,count:J.length}),J.length>0&&(0,s.jsxs)("section",{"aria-labelledby":"fb-h",children:[(0,s.jsxs)("div",{className:"mb-1 flex flex-wrap items-center gap-x-3 gap-y-1 border-b-2 border-ink pb-2",children:[(0,s.jsx)("h2",{id:"fb-h",className:"section-title flex-1",children:"Each child"}),(0,s.jsxs)("span",{className:"tnum text-[0.8125rem] text-ink-3",children:[ed," of ",J.length," done",eo?` \xb7 ${eo} shared`:""]}),(0,s.jsx)(b.Beats,{value:ed,max:J.length,label:`${ed} of ${J.length} have feedback`})]}),(0,s.jsxs)("fieldset",{disabled:er,className:"m-0 min-w-0 border-0 p-0",children:[(0,s.jsx)("legend",{className:"sr-only",children:"Feedback for each child"}),er&&(0,s.jsx)("p",{role:"status",className:"pt-3 text-[0.8125rem] font-semibold text-ink-2",children:"Sharing with families… Editing waits until it has gone."}),(0,s.jsxs)("div",{className:"flex flex-wrap items-center gap-2 py-3",children:[(0,s.jsx)(b.Button,{size:"sm","aria-pressed":e_,onClick:()=>V(e_?new Set:new Set(J.map(e=>e.student_id))),children:e_?(0,s.jsxs)(s.Fragment,{children:[(0,s.jsx)(m.X,{className:"size-4","aria-hidden":!0})," Clear selection"]}):(0,s.jsxs)(s.Fragment,{children:[(0,s.jsx)(d.Check,{className:"size-4","aria-hidden":!0})," Select all ",J.length]})}),en.length>0&&(0,s.jsx)(b.Button,{size:"sm",onClick:()=>!ea.current&&G(e=>{let s={...e};return en.forEach(e=>{let t=s[e.student_id]??es(e.student_id);s[e.student_id]={...t,going_well:[...t.going_well,...(e.going_well_chips??[]).filter(e=>!t.going_well.includes(e))],work_on:[...t.work_on,...(e.work_on_chips??[]).filter(e=>!t.work_on.includes(e))]}}),s}),children:"Same as last week"}),en.length>0&&(0,s.jsxs)("span",{className:"text-[0.8125rem] text-ink-3",children:[en.length," had phrases on ",(0,S.dateShort)(P.data[0].starts_at)]})]}),B.size>0&&(0,s.jsxs)("div",{className:"space-y-3 border-y border-line bg-surface-2/50 px-3 py-3",role:"region","aria-label":"Phrases for the selected children",children:[(0,s.jsxs)("p",{className:"text-[0.875rem] font-semibold",children:["For ",B.size===J.length?`all ${B.size}`:`${B.size} selected`]}),["going_well","work_on"].map(e=>(0,s.jsx)(C,{kind:e,chips:eu(e),on:s=>[...B].every(t=>es(t)[e].includes(s)),onTap:s=>((e,s)=>{if(ea.current)return;let t=[...B],a=t.every(t=>es(t)[e].includes(s));G(i=>{let n={...i};return t.forEach(t=>{let i=n[t]??es(t);n[t]={...i,[e]:a?i[e].filter(e=>e!==s):i[e].includes(s)?i[e]:[...i[e],s]}}),n})})(e,s)},e))]}),(0,s.jsx)("ul",{className:"divide-y divide-line",children:J.map(t=>{let a,i=es(t.student_id),n=z===t.student_id,l=U[t.student_id]&&!y(U[t.student_id],j(t))?["Saving soon","text-ink-2"]:t.shared?[t.edited_at?"Shared · edited":"Shared","text-positive font-semibold"]:t.going_well||t.work_on?["Draft","text-ink-2"]:null,r=[...i.going_well,...i.work_on].join(", "),d=(a=t.student_id,(F.data??[]).filter(e=>e.student_id===a));return(0,s.jsxs)("li",{className:"flex items-start gap-1",children:[(0,s.jsx)("label",{className:"grid min-h-14 w-11 shrink-0 cursor-pointer place-items-center",children:(0,s.jsx)("input",{type:"checkbox",className:"size-5 accent-[var(--color-accent)]",checked:B.has(t.student_id),"aria-label":`Select ${t.first_name} ${t.last_name}`,onChange:()=>V(e=>{let s=new Set(e);return s.has(t.student_id)?s.delete(t.student_id):s.add(t.student_id),s})})}),(0,s.jsxs)("div",{className:"min-w-0 flex-1",children:[(0,s.jsxs)("button",{className:"flex min-h-14 w-full items-center gap-3 py-3 text-left hover:bg-surface-2/60","aria-expanded":n,onClick:()=>q(n?null:t.student_id),children:[(0,s.jsxs)("span",{className:"min-w-0 flex-1",children:[(0,s.jsxs)("span",{className:"block text-[1rem] font-semibold",children:[t.first_name," ",t.last_name,t.visiting&&(0,s.jsx)("span",{className:"ml-2 rounded-[var(--radius-sm)] bg-peach-soft px-1.5 py-px text-[0.75rem] font-semibold text-ink",children:"trial"===t.visiting?"Trial":"Drop-in"})]}),d.length>0&&(0,s.jsxs)("span",{className:"flex items-center gap-1 truncate text-[0.8125rem] text-ink-2",children:[(0,s.jsx)(_.Flag,{className:"size-3.5 shrink-0 text-accent-text","aria-hidden":!0}),(0,s.jsx)("span",{className:"sr-only",children:"Goal: "}),d.map(e=>e.text).join(" · ")]}),r&&!n&&(0,s.jsx)("span",{className:"block truncate text-[0.8125rem] text-ink-3",children:r})]}),l&&(0,s.jsx)("span",{className:(0,v.cn)("text-[0.8125rem]",l[1]),children:l[0]}),(0,s.jsx)(c.ChevronDown,{className:(0,v.cn)("size-4 shrink-0 text-ink-3 transition-transform",n&&"rotate-180"),"aria-hidden":!0})]}),n&&(0,s.jsxs)("div",{className:"space-y-4 pb-5 pr-1",children:[(0,s.jsx)(f.LastFeedback,{studentId:t.student_id,exceptSession:e,name:t.first_name}),["going_well","work_on"].map(e=>(0,s.jsx)(C,{kind:e,chips:eu(e),on:s=>i[e].includes(s),onTap:s=>{let a;return a=t.student_id,ei(a,t=>({...t,[e]:t[e].includes(s)?t[e].filter(e=>e!==s):[...t[e],s]}))}},e)),(0,s.jsx)(b.Input,{"aria-label":`A personal line for ${t.first_name}`,placeholder:`A personal line for ${t.first_name} (optional)`,value:i.note,onChange:e=>ei(t.student_id,s=>({...s,note:e.target.value}))}),(0,s.jsx)(b.Input,{"aria-label":`To work on, in your words, for ${t.first_name}`,placeholder:"To work on, in your words (optional)",value:i.work_on_note,onChange:e=>ei(t.student_id,s=>({...s,work_on_note:e.target.value}))}),!!M.data?.length&&(0,s.jsxs)("select",{"aria-label":`Class material for ${t.first_name} to practise with`,value:i.resource??"",onChange:e=>ei(t.student_id,s=>({...s,resource:e.target.value||null})),className:"h-10 w-full rounded-[var(--radius-md)] border border-line-strong bg-surface px-3 text-[0.875rem]",children:[(0,s.jsx)("option",{value:"",children:"Link “to work on” to class material (optional)"}),M.data.map(e=>(0,s.jsx)("option",{value:e.id,children:e.title},e.id))]}),"notes"!==H&&(0,s.jsx)(A,{studentId:t.student_id,value:i.skills,onChange:e=>ei(t.student_id,s=>({...s,skills:e}))}),(0,s.jsx)(N,{studentId:t.student_id,name:t.first_name,goals:d,resources:M.data??[]}),t.shared&&(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Already shared. If you change it, the family sees it marked as edited."})]})]})]},t.student_id)})})]})]}),J.length>0&&(0,s.jsxs)("div",{className:"space-y-2 border-t border-line pt-4",children:[(0,s.jsx)("p",{role:"status",className:"min-h-[1.25rem] text-[0.8125rem] text-ink-3",children:el.isPending&&el.variables?.auto?"Saving draft…":et.length?"Unsaved changes, saving in a moment.":W?`Draft saved ${(0,S.time)(W.toISOString())}. Open this class on any device to carry on.`:"Drafts save as you go. Open this class on any device to carry on."}),(0,s.jsx)(b.Button,{className:"w-full",size:"lg",variant:"primary",disabled:!et.length&&!ec,loading:er,onClick:()=>el.mutate({share:!0}),children:"Share with families"}),(0,s.jsxs)("p",{className:"text-[0.8125rem] text-ink-3",children:["Each child’s feedback goes to their own family and, if they have an account, to them. Nothing is shared until you tap Share.",ec?` ${ec} draft${1===ec?"":"s"} waiting.`:""]})]}),R&&(0,s.jsx)(L,{classId:R,chips:I.data??[],depthRow:D.data?.[0]})]})})}function $({sessionId:e,count:a}){let{session:i}=(0,w.useSession)(),l=(0,p.useRows)(["session-comment",e],k.SESSION_COMMENT,[e]),[r,d]=t.useState(null),o=l.data?.[0]?.comment??"",c=r??o,_=(0,n.useMutation)({mutationFn:s=>(0,g.runAs)(i,t=>t(k.SET_SESSION_COMMENT,[e,s]))});return t.useEffect(()=>{if(null==r||r===o)return;let e=window.setTimeout(()=>_.mutate(r),1200);return()=>window.clearTimeout(e)},[r]),(0,s.jsxs)("section",{"aria-labelledby":"cc-h",children:[(0,s.jsx)(b.SectionHead,{id:"cc-h",title:"For the whole class",meta:_.isPending?"Saving…":_.isSuccess?"Saved":"Optional"}),(0,s.jsx)("textarea",{id:"class-comment","aria-labelledby":"cc-h",rows:2,maxLength:600,value:c,onChange:e=>d(e.target.value),placeholder:"What the class worked on today, for every family",className:"mt-2 w-full rounded-[var(--radius-md)] border border-line-strong bg-surface p-3 text-[0.9375rem]\n                   focus:border-accent-line focus:outline-none focus:ring-4 focus:ring-accent-line/12"}),(0,s.jsxs)("p",{className:"text-[0.8125rem] text-ink-3",children:["Goes with the feedback for all ",a," who were there, once you share."]}),null!=_.error&&(0,s.jsx)(b.ErrorState,{error:_.error})]})}function N({studentId:e,name:a,goals:i,resources:r}){let{session:d}=(0,w.useSession)(),c=(0,l.useQueryClient)(),[u,m]=t.useState(""),[h,f]=t.useState(""),[p,x]=t.useState(null),S=(0,n.useMutation)({mutationFn:e=>(0,g.runAs)(d,s=>s(e.sql,e.params)).then(()=>e.said),onSuccess:e=>{x(e),m(""),f(""),c.invalidateQueries({queryKey:["db"]})}});return(0,s.jsxs)("div",{className:"space-y-2 border-t border-line pt-3",children:[(0,s.jsx)("p",{className:"text-[0.8125rem] font-semibold text-ink-2",children:"Goal"}),i.map(e=>(0,s.jsxs)("div",{className:"flex flex-wrap items-center gap-2 text-[0.9375rem]",children:[(0,s.jsx)(_.Flag,{className:"size-3.5 text-accent-text","aria-hidden":!0}),(0,s.jsxs)("span",{className:"min-w-0 flex-1",children:[e.text,"proposed"===e.status&&(0,s.jsxs)("span",{className:"ml-2 text-[0.8125rem] text-caution",children:[a," suggested it"]}),e.resource_title&&(0,s.jsxs)("span",{className:"block text-[0.8125rem] text-ink-3",children:["Practise with: ",e.resource_title]})]}),"proposed"===e.status&&(0,s.jsx)(b.Button,{size:"sm",onClick:()=>S.mutate({sql:k.SET_GOAL,params:[e.id,"agreed",null],said:"Goal agreed."}),children:"Agree"}),"agreed"===e.status&&(0,s.jsxs)(b.Button,{size:"sm",onClick:()=>S.mutate({sql:k.SET_GOAL,params:[e.id,"achieved",null],said:`Goal met. Well done, ${a}.`}),children:[(0,s.jsx)(o.CheckCircle2,{className:"size-4","aria-hidden":!0})," Goal met"]}),!e.resource_id&&r.length>0&&(0,s.jsxs)("select",{"aria-label":`Material for “${e.text}”`,value:"",onChange:s=>s.target.value&&S.mutate({sql:k.SET_GOAL_LINKS,params:[e.id,e.skill_id,s.target.value],said:"Material linked to the goal."}),className:"h-9 max-w-full rounded-[var(--radius-md)] border border-line-strong bg-surface px-2 text-[0.8125rem]",children:[(0,s.jsx)("option",{value:"",children:"Link material…"}),r.map(e=>(0,s.jsx)("option",{value:e.id,children:e.title},e.id))]})]},e.id)),i.length<2&&(0,s.jsxs)("form",{className:"flex flex-wrap gap-2",onSubmit:s=>{s.preventDefault(),u.trim().length>=3&&S.mutate({sql:k.ADD_GOAL,params:[e,u,"agreed",null,h||null],said:"New goal set. The family can see it."})},children:[(0,s.jsx)(b.Input,{"aria-label":`A new goal for ${a}`,placeholder:i.length?"Another goal (optional)":`A goal for ${a}`,maxLength:200,value:u,onChange:e=>m(e.target.value),className:"h-10 min-w-0 flex-1 basis-48 text-[0.875rem]"}),r.length>0&&u.trim().length>=3&&(0,s.jsxs)("select",{"aria-label":"Material to practise with",value:h,onChange:e=>f(e.target.value),className:"h-10 rounded-[var(--radius-md)] border border-line-strong bg-surface px-2 text-[0.8125rem]",children:[(0,s.jsx)("option",{value:"",children:"No material"}),r.map(e=>(0,s.jsx)("option",{value:e.id,children:e.title},e.id))]}),(0,s.jsx)(b.Button,{type:"submit",disabled:u.trim().length<3,loading:S.isPending,children:"Set goal"})]}),p&&(0,s.jsx)(b.StatusLine,{title:p}),null!=S.error&&(0,s.jsx)(b.ErrorState,{error:S.error})]})}function C({kind:e,chips:t,on:a,onTap:i}){return(0,s.jsxs)("div",{children:[(0,s.jsx)("p",{"aria-hidden":!0,className:"mb-1.5 text-[0.8125rem] font-semibold text-ink-2",children:"going_well"===e?"Going well":"To work on"}),(0,s.jsx)(b.Choice,{multiple:!0,label:"going_well"===e?"Going well":"To work on",value:t.filter(e=>a(e.label)).map(e=>e.label),onChange:e=>{let s=t.find(s=>e.includes(s.label)!==a(s.label));s&&i(s.label)},options:t.map(e=>({value:e.label,label:(0,s.jsxs)(s.Fragment,{children:[e.sticker&&(0,s.jsx)("span",{"aria-hidden":!0,className:"mr-1.5",children:e.sticker}),e.label]})}))})]})}function A({studentId:e,value:a,onChange:i}){let n=(0,p.useRows)(["skills",e],k.STUDENT_SKILLS,[e]),[l,r]=t.useState("");if(!n.data?.length)return null;let d=n.data.find(e=>e.skill_id===l);return(0,s.jsxs)("div",{className:"flex flex-wrap items-center gap-2 text-sm",children:[(0,s.jsxs)("select",{"aria-label":"Skill",value:l,onChange:e=>r(e.target.value),className:"h-10 rounded-[var(--radius-md)] border border-line-strong bg-surface px-3 text-[0.875rem]",children:[(0,s.jsx)("option",{value:"",children:"Move a skill on…"}),n.data.map(e=>(0,s.jsxs)("option",{value:e.skill_id,children:[e.skill,e.level?` (${k.LEVELS.find(s=>s.key===e.level)?.label})`:""]},e.skill_id))]}),d&&(0,s.jsx)(b.Choice,{label:`${d.skill}: new level`,value:a[d.skill_id]??null,onChange:e=>i({...a,[d.skill_id]:e}),options:k.LEVELS.slice(1).map(e=>({value:e.key,label:e.label}))})]})}function L({classId:e,chips:a,depthRow:i}){let{session:r}=(0,w.useSession)(),d=(0,l.useQueryClient)(),o=(0,n.useMutation)({mutationFn:e=>(0,g.runAs)(r,s=>s(e.sql,e.params)),onSuccess:()=>d.invalidateQueries({queryKey:["db"]})}),[_,h]=t.useState({going_well:"",work_on:""}),f=a.some(e=>e.own),p=i&&(null!=i.age_min||null!=i.age_max)?`ages ${i.age_min??""}–${i.age_max??""}`:"this class";return(0,s.jsxs)("details",{className:"group border-t border-line pt-2",children:[(0,s.jsxs)("summary",{className:"flex min-h-11 cursor-pointer list-none items-center gap-2 [&::-webkit-details-marker]:hidden",children:[(0,s.jsx)("span",{className:"section-title flex-1",children:"Phrases and tracking for this class"}),(0,s.jsx)(c.ChevronDown,{className:"size-4 text-ink-3 transition-transform group-open:rotate-180","aria-hidden":!0})]}),(0,s.jsxs)("div",{className:"space-y-6 pb-4 pt-2",children:[null!=o.error&&(0,s.jsx)(b.ErrorState,{error:o.error}),(0,s.jsxs)("fieldset",{children:[(0,s.jsx)("legend",{className:"mb-1 text-[0.875rem] font-semibold",children:"How much to track"}),(0,s.jsxs)("p",{className:"mb-2 text-[0.8125rem] text-ink-3",children:["The default for ",p," is ",k.DEPTHS.find(e=>e.key===i?.default_depth)?.label,". Reminders to give feedback follow the choice."]}),(0,s.jsx)("div",{className:"space-y-1",children:k.DEPTHS.map(t=>(0,s.jsxs)("label",{className:"flex min-h-11 cursor-pointer items-start gap-3 py-1",children:[(0,s.jsx)("input",{type:"radio",name:"depth",className:"mt-1 size-4 accent-[var(--color-accent)]",checked:i?.depth===t.key,onChange:()=>o.mutate({sql:k.SET_CLASS_DEPTH,params:[e,t.key===i?.default_depth?null:t.key]})}),(0,s.jsxs)("span",{children:[(0,s.jsx)("span",{className:"block text-[0.9375rem] font-medium",children:t.label}),(0,s.jsxs)("span",{className:"block text-[0.8125rem] text-ink-3",children:[t.hint," ",t.pace,"."]})]})]},t.key))})]}),(0,s.jsxs)("div",{children:[(0,s.jsx)("p",{className:"text-[0.875rem] font-semibold",children:"Phrases"}),(0,s.jsx)("p",{className:"mb-2 text-[0.8125rem] text-ink-3",children:f?"Your own set for this class.":"The school’s set for this age. Change one and the class gets its own copy."}),["going_well","work_on"].map(t=>(0,s.jsxs)("div",{className:"mb-3",children:[(0,s.jsx)("p",{className:"mb-1.5 text-[0.8125rem] font-semibold text-ink-2",children:"going_well"===t?"Going well":"To work on"}),(0,s.jsx)("div",{className:"flex flex-wrap gap-1.5",children:a.filter(e=>e.kind===t).map(a=>(0,s.jsxs)("span",{className:"inline-flex items-center gap-0.5 rounded-[var(--radius-md)] border border-line-strong bg-surface py-0.5 pl-2.5 pr-0.5 text-[0.875rem]",children:[a.sticker&&(0,s.jsx)("span",{"aria-hidden":!0,className:"mr-1",children:a.sticker}),a.label,(0,s.jsx)("button",{"aria-label":`Remove ${a.label}`,onClick:()=>o.mutate({sql:k.REMOVE_CLASS_CHIP,params:[e,t,a.label]}),className:"grid size-9 place-items-center rounded-[var(--radius-sm)] text-ink-3 hover:bg-surface-2 hover:text-critical",children:(0,s.jsx)(m.X,{className:"size-3.5","aria-hidden":!0})})]},a.id))}),(0,s.jsxs)("form",{className:"mt-2 flex gap-1.5",onSubmit:s=>{s.preventDefault();let a=_[t].trim();a.length>=2&&(o.mutate({sql:k.ADD_CLASS_CHIP,params:[e,t,a,null]}),h(e=>({...e,[t]:""})))},children:[(0,s.jsx)(b.Input,{"aria-label":`Add a ${"going_well"===t?"going well":"to work on"} phrase for this class`,placeholder:"Add a phrase",maxLength:40,value:_[t],onChange:e=>h(s=>({...s,[t]:e.target.value})),className:"h-10 text-[0.875rem]"}),(0,s.jsx)(b.Button,{type:"submit","aria-label":"Add",children:(0,s.jsx)(u.Plus,{className:"size-4","aria-hidden":!0})})]})]},t)),f&&(0,s.jsx)(b.Button,{size:"sm",variant:"ghost",onClick:()=>o.mutate({sql:k.RESET_CLASS_CHIPS,params:[e]}),children:"Go back to the school’s phrases"})]})]})]})}e.s(["default",0,function(){return(0,s.jsx)(t.Suspense,{fallback:(0,s.jsx)("div",{className:"min-h-dvh"}),children:(0,s.jsx)(E,{})})}])},43805,e=>{"use strict";var s=e.i(43476),t=e.i(64659),a=e.i(13927),i=e.i(36261),n=e.i(75379);e.s(["LastFeedback",0,function({studentId:e,exceptSession:l,name:r,empty:d}){let o=(0,a.useRows)(["last-feedback",e,l??""],i.LAST_FEEDBACK,[e,l??null]),c=o.data?.[0];return c?(0,s.jsxs)("details",{className:"group border-l-2 border-line-strong pl-3",children:[(0,s.jsxs)("summary",{className:"flex min-h-11 cursor-pointer list-none items-center gap-2 text-[0.875rem] [&::-webkit-details-marker]:hidden",children:[(0,s.jsxs)("span",{className:"min-w-0 flex-1",children:[(0,s.jsxs)("span",{className:"block text-[0.8125rem] text-ink-3",children:["Last feedback",r?(0,s.jsxs)("span",{className:"sr-only",children:[" for ",r]}):null," · ",(0,n.relativeDay)(c.at),c.class_name?` \xb7 ${c.class_name}`:""]}),c.work_on?(0,s.jsxs)("span",{className:"block truncate",children:[(0,s.jsx)("span",{className:"font-semibold",children:"To work on:"})," ",c.work_on]}):(0,s.jsx)("span",{className:"block truncate text-ink-2",children:c.going_well})]}),(0,s.jsx)(t.ChevronDown,{className:"size-4 shrink-0 text-ink-3 transition-transform group-open:rotate-180","aria-hidden":!0})]}),(0,s.jsxs)("div",{className:"space-y-1 pb-2 text-[0.875rem]",children:[c.going_well&&(0,s.jsxs)("p",{children:[(0,s.jsx)("span",{className:"font-semibold",children:"Going well:"})," ",c.going_well]}),c.work_on&&(0,s.jsxs)("p",{children:[(0,s.jsx)("span",{className:"font-semibold",children:"To work on:"})," ",c.work_on,c.resource_title?` \xb7 ${c.resource_title}`:""]}),(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:c.shared?"Shared with the family":"Draft, not shared yet"})]})]}):d&&o.data?(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:d}):null}])},27389,e=>{"use strict";let s=`r.shows_children, r.for_all_staff, r.no_identifiable_children,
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
returning id`,f=`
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
 where c.id = $1 and c.deleted_at is null`,p=`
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
 order by (a.id is null), r.kind, r.created_at desc`,g=`
insert into resource (studio_id, kind, title, description, category, url,
                      duration_sec, visible_to_students, visible_to_guardians, created_by,
                      shows_children, for_all_staff)
select c.studio_id, $2::resource_kind, $3, $4, $5, $6, $7, $8, $9, auth.uid(),
       coalesce($10::boolean, false), coalesce($11::boolean, false)
  from class c where c.id = $1
returning id, studio_id`,w=`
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
 order by s.first_name, s.last_name`,b=`
delete from resource_child where resource_id = $1 and not (student_id = any($2::uuid[]))`,k=`
insert into resource_child (studio_id, resource_id, student_id)
select r.studio_id, r.id, x from resource r, unnest($2::uuid[]) x where r.id = $1
on conflict (resource_id, student_id) do nothing`,x=`
update resource set shows_children = $2, no_identifiable_children = $3 and $2,
                    for_all_staff = $4, updated_at = now()
 where id = $1 returning id`,S=`
insert into resource_assignment (studio_id, resource_id, scope, class_id)
select c.studio_id, $2, 'class', c.id from class c where c.id = $1
returning id`,v=`
select app.retire_resource($1) as ok`,j=`
select c.id, c.name, ds.name as style, ds.colour,
       (select count(*)::int from resource_assignment a
         where a.class_id = c.id and a.deleted_at is null) as resources
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
 where c.deleted_at is null and c.id in (select app.teacher_class_ids())
 order by c.day_of_week, c.start_time`;e.s(["ACK_MEDICAL",0,"select app.acknowledge_medical_update($1, $2::jsonb, $3, $4)","ADD_RESOURCE_CHILDREN",0,k,"ANSWER_INVITE",0,"select app.answer_invitation($1, $2) as r","ANSWER_REQUEST",0,h,"APPROVE_CHILD",0,"select app.approve_new_child($1) as id","APPROVE_PLACE",0,"select app.approve_class_request($1, $2) as outcome","APPROVE_TRIAL",0,"select app.approve_trial_request($1) as id","ASSIGN_RESOURCE_TO_CLASS",0,S,"CLASS_CHILDREN_CONSENT",0,w,"CLASS_DETAIL",0,f,"CLASS_RESOURCES",0,p,"CLEAR_RESOURCE_CHILDREN",0,b,"CREATE_RESOURCE",0,g,"DECIDE_ENTRY",0,m,"DELETE_RESOURCE",0,v,"EVENTS",0,n,"MY_REQUESTS",0,r,"MY_TEACHING_CLASSES",0,j,"MY_TIMETABLE",0,o,"PENDING_ENTRIES",0,u,"PENDING_REQUESTS",0,_,"RAISE_REQUEST",0,d,"REQUEST_MEDIA_CONSENT",0,"select * from app.request_media_consent($1)","REQUEST_PLACE",0,l,"RESOURCES",0,a,"RESOURCE_CHILD_STATUS",0,"select * from app.resource_child_status($1)","STUDENT_FEEDBACK",0,i,"UPDATE_RESOURCE_MEDIA",0,x,"WRITE_FEEDBACK",0,c])},36261,e=>{"use strict";let s=`select id, kind, label, position, band, sticker from feedback_chip where class_id is null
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
  values ($1, btrim($2), $3, auth.uid(), $4::uuid, $5::uuid) returning id`,f=`
select r.id, r.mood, r.text, r.created_at, c.name as class_name, g.text as goal from student_reflection r
  left join class_session cs on cs.id = r.session_id left join class c on c.id = cs.class_id
  left join student_goal g on g.id = r.goal_id
 where r.student_id = $1 and r.deleted_at is null order by r.created_at desc limit 20`,p=`
select cs.id, c.name, cs.starts_at from attendance_record a join class_session cs on cs.id = a.session_id
  join class c on c.id = cs.class_id
 where a.student_id = app.student_self_id() and a.status in ('present', 'late') and a.deleted_at is null
   and cs.starts_at > now() - interval '14 days'
   and not exists (select 1 from student_reflection r where r.session_id = cs.id and r.deleted_at is null)
 order by cs.starts_at desc limit 5`,g=`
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
 order by g.created_at`,b=`select id, name, starts_on, ends_on from term where deleted_at is null and starts_on <= current_date + 30
                       order by starts_on desc limit 8`;e.s(["ADD_CHIP",0,t,"ADD_CLASS_CHIP",0,"select app.add_class_chip($1, $2, $3, $4) as id","ADD_GOAL",0,h,"ADD_REFLECTION",0,"select app.add_reflection($1, $2, $3, $4::uuid) as id","ADD_SKILL",0,r,"ADD_YOUNG_CHIP",0,a,"CHIPS",0,s,"CLASS_CHIPS",0,"select * from app.class_chips($1)","CLASS_DEPTH",0,n,"CLASS_PROGRESS",0,"select * from app.class_progress($1)","CLASS_REPORTS",0,_,"COPY_TEMPLATE",0,"select * from app.copy_framework_template($1, $2, $3::uuid)","DEPTHS",0,i,"DEV_SUMMARY",0,"select app.development_summary($1, $2::uuid) as s","DRAFT_REPORTS",0,"select app.draft_class_reports($1) as n","FEEDBACK_TO_FINISH",0,"select * from app.my_feedback_to_finish()","FRAMEWORKS",0,l,"GOALS",0,m,"LAST_FEEDBACK",0,c,"LEVELS",0,[{key:"not_started",label:"Not started",short:"–"},{key:"developing",label:"Developing",short:"D"},{key:"secure",label:"Secure",short:"S"},{key:"mastered",label:"Mastered",short:"M"}],"MILESTONES",0,"select id, kind, title, reached_on from milestone where student_id = $1 order by reached_on desc","MOODS",0,["😣","😕","😐","🙂","🤩"],"MY_PROGRESS_CLASSES",0,g,"MY_RECENT_CLASSES",0,p,"MY_REPORTS",0,u,"NOW_WORKING_ON",0,"select app.now_working_on($1) as w","PREVIOUS_SESSION_CHIPS",0,o,"PROPOSE_GOAL",0,"insert into student_goal (student_id, text, status, proposed_by) values ($1, btrim($2), $3, auth.uid()) returning id","RECORD_SKILL",0,"select app.record_skill($1, $2, $3::assessment_level, $4) as id","REFLECTIONS",0,f,"REMOVE_CHIP",0,"select app.soft_delete('feedback_chip', $1)","REMOVE_CLASS_CHIP",0,"select app.remove_class_chip($1, $2, $3) as ok","REMOVE_SKILL",0,"select app.soft_delete('framework_skill', $1)","RENAME_SKILL",0,"update framework_skill set name = btrim($2), updated_at = now() where id = $1 returning id","RESET_CLASS_CHIPS",0,"select app.reset_class_chips($1) as n","SAVE_CLASS_FEEDBACK",0,"select app.save_class_feedback($1, $2::jsonb, $3) as n","SESSION_COMMENT",0,"select app.session_class_comment($1) as comment","SESSION_FEEDBACK",0,d,"SESSION_GOALS",0,w,"SET_CLASS_DEPTH",0,"select app.set_class_depth($1, $2) as depth","SET_GOAL",0,"update student_goal set status = $2, review_note = coalesce(nullif(btrim($3), ''), review_note), updated_at = now() where id = $1 returning id","SET_GOAL_LINKS",0,"update student_goal set skill_id = $2::uuid, resource_id = $3::uuid, updated_at = now() where id = $1 returning id","SET_REPORT_COMMENT",0,"update progress_report set comment = nullif(btrim($2), ''), updated_at = now() where id = $1 returning id","SET_SESSION_COMMENT",0,"select app.set_session_comment($1, $2) as comment","SET_SKILL_DEMO",0,"select app.set_skill_demo($1, nullif(btrim($2), ''))","SET_SKILL_PUBLISH",0,"select app.set_skill_publish($1, $2) as mode","SET_SKILL_TRACKING",0,"select app.set_skill_tracking($1, $2) as tracked","SET_SUPPORT_NOTE",0,"select app.set_support_note($1, $2) as ok","SET_TRACKING_DEFAULT",0,"select app.set_tracking_default($1, $2) as depth","SHARE_REPORTS",0,"select app.share_reports($1::uuid[]) as n","SHARE_SESSION_FEEDBACK",0,"select app.share_session_feedback($1) as n","SHARE_SKILLS",0,"select app.share_skills($1) as n","SKILL_DEMOS",0,"select id, demo_url from framework_skill where demo_url is not null and deleted_at is null","SKILL_HISTORY",0,"select * from app.skill_history($1)","SKILL_PUBLISH",0,"select id, skill_publish from studio where id in (select app.studio_ids()) limit 1","STUDENT_SKILLS",0,"select * from app.student_skills($1)","STYLES",0,"select id, name from dance_style where deleted_at is null order by sort_order, name","SUPPORT_NEEDS",0,"select * from app.support_needs()","TEMPLATES",0,"select key, style, name, summary, skills from framework_template order by position","TERMS",0,b,"TIMELINE",0,"select * from app.student_timeline($1) limit 200","TRACKING_DEFAULT",0,"select id, tracking_default from studio where id in (select app.studio_ids()) limit 1","UNSHARED_SKILLS",0,"select count(*)::int as n from skill_assessment where student_id = $1 and published_at is null and deleted_at is null","depthLabel",0,e=>i.find(s=>s.key===e)?.label??"Advanced"])}]);