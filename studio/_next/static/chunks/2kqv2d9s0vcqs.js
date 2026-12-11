(globalThis.TURBOPACK||(globalThis.TURBOPACK=[])).push(["object"==typeof document?document.currentScript:void 0,40160,e=>{"use strict";let t=(0,e.i(75254).default)("download",[["path",{d:"M12 15V3",key:"m9g1x1"}],["path",{d:"M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4",key:"ih7n3h"}],["path",{d:"m7 10 5 5 5-5",key:"brsn70"}]]);e.s(["Download",0,t],40160)},78917,e=>{"use strict";let t=(0,e.i(75254).default)("external-link",[["path",{d:"M15 3h6v6",key:"1q9fwt"}],["path",{d:"M10 14 21 3",key:"gplh6r"}],["path",{d:"M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6",key:"a6xqqp"}]]);e.s(["ExternalLink",0,t],78917)},87066,e=>{"use strict";var t=e.i(43476),s=e.i(71645),i=e.i(77326),a=e.i(15790),n=e.i(13927),r=e.i(17658),d=e.i(27389);function l({allow:e,title:o}){let[c,u]=s.useState("all"),[m,_]=s.useState(""),h=(0,n.useRows)(["resources"],d.RESOURCES),f=(h.data??[]).filter(e=>("all"===c||e.kind===c||"document"===c&&"link"===e.kind)&&(!m||`${e.title} ${e.category??""}`.toLowerCase().includes(m.toLowerCase()))),p={all:h.data?.length??0,video:h.data?.filter(e=>"video"===e.kind).length??0,audio:h.data?.filter(e=>"audio"===e.kind).length??0,document:h.data?.filter(e=>"document"===e.kind||"link"===e.kind).length??0};return(0,t.jsx)(i.Shell,{title:o,subtitle:"Everything your teachers have shared with you",allow:e,children:(0,t.jsxs)("div",{className:"mx-auto max-w-2xl space-y-4",children:[(0,t.jsxs)("div",{className:"flex flex-wrap items-center gap-3",children:[(0,t.jsx)(r.Input,{type:"search",value:m,onChange:e=>_(e.target.value),className:"h-11 w-full",placeholder:"Search videos, tracks and handouts","aria-label":"Search the library"}),(0,t.jsx)(r.FilterTabs,{label:"Kind",value:c,onChange:u,className:"mx-0 w-full border-b border-line",options:[["all","All"],["video","Videos"],["audio","Tracks"],["document","Resources"]].map(([e,t])=>[e,t,p[e]])})]}),h.isLoading&&(0,t.jsx)("div",{className:"space-y-3",children:[0,1,2].map(e=>(0,t.jsx)(r.Skeleton,{className:"h-16"},e))}),h.error&&(0,t.jsx)(r.ErrorState,{error:h.error,onRetry:()=>h.refetch()}),0===f.length&&!h.isLoading&&(0,t.jsx)(r.EmptyState,{title:m?"Nothing matches that search":"Nothing here yet",body:m?"Try a class name or a step.":"Videos, music and handouts your teachers share show here."}),f.length>0&&(0,t.jsx)("ul",{className:"-mx-4 divide-y divide-line",children:f.map(e=>(0,t.jsx)(a.ResourceRow,{r:e},e.id))}),(0,t.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Uploaded files play here. Links open in a new tab."})]})})}e.s(["default",0,function(){return(0,t.jsx)(l,{allow:["student"],title:"Library"})}])},15790,48946,3053,61807,e=>{"use strict";let t;var s=e.i(43476),i=e.i(71645),a=e.i(54616),n=e.i(12598),r=e.i(78917),d=e.i(40160),l=e.i(27612),o=e.i(61911),c=e.i(17658),u=e.i(30224),m=e.i(31502),_=e.i(27389),h=e.i(56172);let f=["video/mp4","video/quicktime","video/webm","video/x-m4v","audio/mpeg","audio/mp4","audio/x-m4a","audio/wav","audio/x-wav","audio/aac","audio/webm","image/jpeg","image/png","image/webp","application/pdf","application/msword","application/vnd.openxmlformats-officedocument.wordprocessingml.document"],p="video/mp4,video/quicktime,video/webm,.m4v,audio/*,image/jpeg,image/png,image/webp,.pdf,.doc,.docx";function y(e,t){return f.includes(e)?t>0?t>0x3200000?{code:"TOO_LARGE",message:"That file is over the 50 MB limit."}:null:{code:"INVALID",message:"That file is empty."}:{code:"UNSUPPORTED",message:"That kind of file cannot be uploaded. Use a video (MP4, MOV, WebM), music (MP3, M4A, WAV), a photo (JPEG, PNG, WebP), a PDF or a Word document."}}e.s(["HOSTED_UPLOAD_ACCEPT",0,p,"HOSTED_UPLOAD_MAX_BYTES",0,0x3200000,"MEDIA_URL_TTL_MAX",0,300,"MEDIA_URL_TTL_SECONDS",0,60,"uploadProblem",0,y],48946);let v="object:",x="Something went wrong on the server. Try again in a moment.",w={label:"this browser",maxBytes:0x1400000,accept:"video/*,audio/*,.pdf,.doc,.docx,image/*",urlLifetime:null,async upload(e,{q:t,resourceId:s,studioId:i}){if(e.size>0x1400000)throw Error(`That file is ${g(e.size)}. The demo stores files in the browser, so it caps them at ${g(0x1400000)}.`);let a=new Uint8Array(await e.arrayBuffer()),n=e.type||k(e.name),[r]=await t(`insert into resource_file (studio_id, resource_id, file_name, mime_type, size_bytes, bytes, uploaded_by)
       values ($1, $2, $3, $4, $5, $6, auth.uid())
       on conflict (resource_id) do update
         set file_name = excluded.file_name, mime_type = excluded.mime_type,
             size_bytes = excluded.size_bytes, bytes = excluded.bytes, updated_at = now()
       returning id`,[i,s,e.name,n,e.size,a]);if(!r)throw Error("The database refused the upload.");let d=`local:${r.id}`;return await t("update resource set storage_path = $2, url = null where id = $1",[s,d]),{path:d,size:e.size,mime:n,name:e.name}},async resolve(e,t){let s=e.startsWith("local:")?e.slice(6):null;if(!s)return null;let i=(await (0,u.runAs)(t,e=>e("select bytes, mime_type from resource_file where id = $1 and deleted_at is null",[s])))[0];return i?URL.createObjectURL(new Blob([function(e){if(e instanceof Uint8Array||e instanceof ArrayBuffer)return new Uint8Array(e);if("string"==typeof e){let t=e.startsWith("\\x")?e.slice(2):e,s=new Uint8Array(t.length/2);for(let e=0;e<s.length;e++)s[e]=parseInt(t.substr(2*e,2),16);return s}throw Error("Unrecognised binary value from the database")}(i.bytes)],{type:i.mime_type})):null},release(e){e.startsWith("blob:")&&URL.revokeObjectURL(e)}},b=h.HOSTED?(t=function(e){let t=e.fetch??fetch;async function s(s,i){let a,n=await e.token();if(!n)throw Error("SIGNED_OUT: Sign in again to use files.");let r=await t(`${e.base}/api/files/${s}/`,{method:"POST",cache:"no-store",headers:{"content-type":"application/json",authorization:`Bearer ${n}`},body:JSON.stringify(i)});try{a=await r.json()}catch{throw Error(x)}if(!r.ok)throw Error(a.error??x);return a}return{async upload(t,i,a,n,r){let d=y(i,t.size);if(d)throw Error(`${d.code}: ${d.message}`);let{upload:l,url:o}=await s("upload",{resource:a,name:t.name,type:i,size:t.size,studio:n});await (e.put??function(e,t,s,i){return new Promise((a,n)=>{let r=new XMLHttpRequest;r.open("PUT",e),r.setRequestHeader("content-type",s),r.setRequestHeader("x-upsert","false"),r.setRequestHeader("cache-control","private, max-age=0"),i&&(r.upload.onprogress=e=>{e.lengthComputable&&i(e.loaded/e.total)}),r.onload=()=>r.status>=200&&r.status<300?a():n(Error("The file store refused the upload. Try again.")),r.onerror=()=>n(Error("The upload stopped: check the connection and try again.")),r.send(t)})})(o,t,i,r);let{path:c}=await s("complete",{upload:l,studio:n});return c},async sign(e,t){if(!(e.startsWith(v)?e.slice(v.length):null))return null;try{let{url:i}=await s("download",{path:e,studio:t});return i&&!i.includes("/object/public/")?i:null}catch(e){if(/^NOT_FOUND/.test(e.message))return null;throw e}}}}({base:"/General/studio",...{token:u.hostedAccessToken}}),{label:"the school’s private file store",maxBytes:0x3200000,accept:p,urlLifetime:60,async upload(e,{resourceId:s,studioId:i,onProgress:a}){let n=e.type||k(e.name);return{path:await t.upload(e,n,s,i,a),size:e.size,mime:n,name:e.name}},resolve:async(e,s)=>e.startsWith("local:")?w.resolve(e,s):t.sign(e,s?.studio??null),release(e){e.startsWith("blob:")&&URL.revokeObjectURL(e)}}):w;function g(e){return e<1024?`${e} B`:e<1048576?`${Math.round(e/1024)} KB`:`${(e/1048576).toFixed(+(e<0xa00000))} MB`}let j={mp4:"video/mp4",mov:"video/quicktime",webm:"video/webm",m4v:"video/x-m4v",mp3:"audio/mpeg",m4a:"audio/mp4",wav:"audio/wav",aac:"audio/aac",pdf:"application/pdf",png:"image/png",jpg:"image/jpeg",jpeg:"image/jpeg",webp:"image/webp",doc:"application/msword",docx:"application/vnd.openxmlformats-officedocument.wordprocessingml.document"};function k(e){return j[e.split(".").pop()?.toLowerCase()??""]??"application/octet-stream"}function E(e){let t=e.type||k(e.name);return t.startsWith("video/")?"video":t.startsWith("audio/")?"audio":"document"}e.s(["formatBytes",0,g,"guessMime",0,k,"kindForFile",0,E,"probeDuration",0,function(e){return new Promise(t=>{let s=E(e);if("document"===s)return t(null);let i=URL.createObjectURL(e),a=document.createElement("video"===s?"video":"audio"),n=e=>{URL.revokeObjectURL(i),t(e)};a.preload="metadata",a.onloadedmetadata=()=>{let e=Number.isFinite(a.duration)?Math.round(a.duration):0;n(e>0?e:null)},a.onerror=()=>n(null),setTimeout(()=>n(null),5e3),a.src=i})},"storage",0,b],3053);var N=e.i(45060),S=e.i(37727),$=e.i(13927);let C=e=>"video"===e||"audio"===e?"video":"photography",R={video:"video",photography:"photo"};function T({value:e,kind:t}){let i=`${R[t]} consent: `;return!0===e?(0,s.jsxs)(c.Word,{tone:"positive",children:[(0,s.jsx)("span",{className:"sr-only",children:i}),"Given"]}):!1===e?(0,s.jsxs)(c.Word,{tone:"critical",children:[(0,s.jsx)("span",{className:"sr-only",children:i}),"Withdrawn"]}):(0,s.jsxs)(c.Word,{tone:"caution",children:[(0,s.jsx)("span",{className:"sr-only",children:i}),"Not recorded"]})}function L({classId:e,resourceId:t,consentKind:i,shows:a,onShows:n,picked:r,onPicked:d,isOffice:l,noneIdentifiable:o,onNoneIdentifiable:u,lockedYes:m,required:h}){let f=(0,$.useRows)(["class-children-consent",e,t??""],_.CLASS_CHILDREN_CONSENT,[e,t],{enabled:!0===a}),p=f.data??[],y=p.filter(e=>r.includes(e.id)&&("video"===i?e.video:e.photo)!==!0).length;return(0,s.jsxs)("fieldset",{className:"space-y-2",children:[(0,s.jsxs)("legend",{className:"mb-1 text-[0.8125rem] font-medium text-ink-2",children:["Does this show children?",h&&(0,s.jsx)("span",{className:"text-critical",children:" *"})]}),(0,s.jsxs)("div",{className:"flex flex-wrap gap-x-6",children:[(0,s.jsxs)("label",{className:"flex min-h-[44px] items-center gap-3 text-[0.875rem]",children:[(0,s.jsx)("input",{type:"radio",name:"shows-children",checked:!0===a,onChange:()=>n(!0),className:"size-[18px] accent-[var(--color-accent)]"}),"Yes, children can be seen"]}),(0,s.jsxs)("label",{className:"flex min-h-[44px] items-center gap-3 text-[0.875rem]",children:[(0,s.jsx)("input",{type:"radio",name:"shows-children",checked:!1===a,disabled:m,onChange:()=>n(!1),className:"size-[18px] accent-[var(--color-accent)]"}),"No children in it"]})]}),m&&(0,s.jsx)("p",{className:"text-[0.7812rem] text-ink-3",children:"Only the office can change this back once it is set."}),!0===a&&(0,s.jsxs)("div",{className:"space-y-2 border-l-2 border-line pl-3",children:[(0,s.jsxs)("p",{className:"text-[0.8125rem] text-ink-2",children:["Who is in it? Families see it only while every child named has ",R[i]," consent."]}),f.isLoading&&(0,s.jsx)(c.Skeleton,{className:"h-20"}),null!=f.error&&(0,s.jsx)(c.ErrorState,{error:f.error}),f.isSuccess&&0===p.length&&(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"No children in this class yet."}),p.length>0&&(0,s.jsx)("ul",{className:"divide-y divide-line","aria-label":"Children in this class",children:p.map(e=>(0,s.jsx)("li",{children:(0,s.jsxs)("label",{className:"flex min-h-[44px] flex-wrap items-center gap-x-3 gap-y-1 py-1.5 text-[0.875rem]",children:[(0,s.jsx)("input",{type:"checkbox",checked:r.includes(e.id),onChange:t=>{let s;return s=e.id,d(t.target.checked?[...new Set([...r,s])]:r.filter(e=>e!==s))},className:"size-[18px] accent-[var(--color-accent)]"}),(0,s.jsxs)("span",{className:"min-w-0 flex-1 font-medium",children:[e.name,!e.in_class&&(0,s.jsx)("span",{className:"font-normal text-ink-3",children:" · not in this class now"})]}),(0,s.jsx)(T,{value:"video"===i?e.video:e.photo,kind:i})]})},e.id))}),0===r.length&&(l?(0,s.jsxs)("label",{className:"flex min-h-[44px] items-center gap-3 text-[0.875rem]",children:[(0,s.jsx)("input",{type:"checkbox",checked:o,onChange:e=>u(e.target.checked),className:"size-[18px] accent-[var(--color-accent)]"}),"No child can be identified in it (backs, silhouettes, far away)"]}):(0,s.jsx)("p",{className:"text-[0.7812rem] text-ink-3",children:"With nobody named it stays with staff until you name the children, or the office confirms none can be identified."})),y>0&&(0,s.jsxs)("p",{className:"text-[0.8125rem] font-semibold text-caution",children:["Staff only for now: ",y," ",1===y?"child has":"children have"," no ",R[i]," consent yet. You can ask their families once it is saved."]})]})]})}async function A(e,t,s){await e(_.CLEAR_RESOURCE_CHILDREN,[t,s]),s.length&&await e(_.ADD_RESOURCE_CHILDREN,[t,s])}function D({r:e}){if(!e.shows_children||!1!==e.family_visible)return null;let t=e.without_consent??0,i=e.needs_names?"Hidden from families: nobody named yet":`Hidden from families: no consent yet for ${t} ${1===t?"child":"children"}`,a=e.needs_names?"Name the children in it, or the office can confirm none can be identified.":"It shows again on its own once every named child has consent.";return(0,s.jsx)(c.Notice,{className:"mt-2",word:"Limited",tone:"caution",title:i,detail:a})}function U({r:e,classId:t,isOffice:r,onClose:d}){let{session:l}=(0,m.useSession)(),o=(0,n.useQueryClient)(),h=C(e.kind),f=(0,$.useRows)(["class-children-consent",t,e.id],_.CLASS_CHILDREN_CONSENT,[t,e.id]),[p,y]=i.useState(e.shows_children??!1),[v,x]=i.useState(null),[w,b]=i.useState(!!e.no_identifiable_children),[g,j]=i.useState(!!e.for_all_staff),k=v??(f.data??[]).filter(e=>e.named).map(e=>e.id),E=(0,a.useMutation)({mutationFn:()=>(0,u.runAs)(l,async t=>{let[s]=await t(_.UPDATE_RESOURCE_MEDIA,[e.id,!!p,w&&0===k.length,g]);if(!s)throw Error("You cannot change this material.");await A(t,e.id,p?k:[])}),onSuccess:()=>{o.invalidateQueries({queryKey:["db"]}),d()}});return(0,s.jsx)("div",{className:"fixed inset-0 z-50 flex items-end justify-center bg-ink/30 sm:items-center sm:p-6",onClick:d,children:(0,s.jsxs)("div",{role:"dialog","aria-modal":"true","aria-labelledby":"edit-children-t",onClick:e=>e.stopPropagation(),className:"flex max-h-[90dvh] w-full max-w-lg flex-col overflow-hidden rounded-t-[var(--radius-xl)]\n                   border border-line bg-surface shadow-lg sm:rounded-[var(--radius-xl)]",children:[(0,s.jsxs)("div",{className:"flex items-start gap-3 border-b border-line px-5 pb-3 pt-4",children:[(0,s.jsxs)("div",{className:"min-w-0 flex-1",children:[(0,s.jsx)("h2",{id:"edit-children-t",className:"font-display text-[1.25rem] leading-tight",children:"Who can see it"}),(0,s.jsx)("p",{className:"mt-1 truncate text-[0.8438rem] text-ink-3",children:e.title})]}),(0,s.jsx)(c.Button,{size:"sm",variant:"ghost","aria-label":"Close",onClick:d,className:"-mr-2 -mt-1",children:(0,s.jsx)(S.X,{className:"size-4","aria-hidden":!0})})]}),(0,s.jsxs)("div",{className:"min-h-0 flex-1 space-y-4 overflow-y-auto overscroll-contain px-5 py-4",children:[f.isLoading?(0,s.jsx)(c.Skeleton,{className:"h-24"}):(0,s.jsx)(L,{classId:t,resourceId:e.id,consentKind:h,shows:p,onShows:y,picked:k,onPicked:x,isOffice:r,noneIdentifiable:w,onNoneIdentifiable:b,lockedYes:!r&&!!e.shows_children}),r&&(0,s.jsxs)("label",{className:"flex min-h-[44px] items-center gap-3 text-[0.875rem]",children:[(0,s.jsx)("input",{type:"checkbox",checked:g,onChange:e=>j(e.target.checked),className:"size-[18px] accent-[var(--color-accent)]"}),"For all staff, not only this class’s teachers"]}),E.isError&&(0,s.jsx)(c.ErrorState,{error:E.error})]}),(0,s.jsxs)("div",{className:"flex flex-wrap items-center gap-2 border-t border-line px-5 py-3 pb-safe sm:justify-end",children:[(0,s.jsx)(c.Button,{className:"flex-1 sm:flex-none",variant:"ghost",onClick:d,children:"Cancel"}),(0,s.jsx)(c.Button,{className:"flex-[2] sm:flex-none",variant:"primary",loading:E.isPending,disabled:f.isLoading,onClick:()=>E.mutate(),children:"Save"})]})]})})}e.s(["ChildrenQuestion",0,L,"EditChildren",0,U,"HiddenFromFamilies",0,D,"SavedConfirmation",0,function({resourceId:e,status:t,className:i,titleId:r}){let d,{session:l}=(0,m.useSession)(),o=(0,n.useQueryClient)(),h=(0,a.useMutation)({mutationFn:()=>(0,u.runAs)(l,async t=>(await t(_.REQUEST_MEDIA_CONSENT,[e]))[0]),onSuccess:()=>o.invalidateQueries({queryKey:["db"]})});if(!t||t.family_visible)return(0,s.jsxs)(s.Fragment,{children:[(0,s.jsxs)("h2",{id:r,className:"sr-only",children:["Shared with ",i]}),(0,s.jsx)(c.StatusLine,{title:`Shared with ${i}`,detail:"Everyone in the class finds it when they open this class from their timetable."})]});let f="video"===t.consent_kind?"video":"photo",p=t.without_consent,y=e=>`${e} ${1===e?"child":"children"}`,v=t.needs_names?"Saved for staff only":`Staff only — consent needed for ${y(p)}`,x=t.needs_names?"Families see it once you name the children in it, or the office confirms none can be identified.":`Families in ${i} see it once every child named has ${f} consent. It shows on its own then.`,w=h.data;return(0,s.jsxs)("div",{className:"space-y-4",children:[(0,s.jsx)("h2",{id:r,className:"sr-only",children:v}),(0,s.jsx)(c.Notice,{word:"Limited",tone:"caution",title:v,detail:x}),!t.needs_names&&p>0&&!w&&(0,s.jsxs)("div",{className:"space-y-1.5",children:[(0,s.jsx)(c.Button,{loading:h.isPending,onClick:()=>h.mutate(),children:"Ask families for consent"}),(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"Sends one message in the app to the families of the children with nothing recorded. Families who said no are not asked."})]}),null!=h.error&&(0,s.jsx)(c.ErrorState,{error:h.error}),w&&(0,s.jsxs)("p",{role:"status",className:"text-[0.875rem] text-ink-2",children:[w.asked>0?`Asked ${d=w.families,`${d} ${1===d?"family":"families"}`} in the app. `:"Nobody new to ask. ",w.already_asked>0&&`${y(w.already_asked)} already asked in the last two weeks. `,w.declined>0&&`${y(w.declined)}: the family said no, so they are not asked again. `,w.unreachable>0&&`${y(w.unreachable)} with no one signed in to the app; the office can ask them.`]})]})},"consentKindFor",0,C,"saveChildren",0,A],61807);let O={video:"Video",audio:"Track",document:"Document",link:"Link"};e.s(["ResourceRow",0,function({r:e,canManage:t,classId:h,isOffice:f}){let{session:p}=(0,m.useSession)(),y=(0,n.useQueryClient)(),v=(e=>{if(!e)return null;let t=Math.floor(e/60);return t>=60?`${Math.floor(t/60)}h ${t%60}m`:`${t}:${String(e%60).padStart(2,"0")}`})(e.duration_sec),x=!!e.storage_path,w=p?.role==="guardian"||p?.role==="student",j=w&&!!e.shows_children,k=(e.mime_type??"").startsWith("image/"),[E,S]=i.useState(!1),[$,C]=i.useState(null),[R,T]=i.useState(!1),[L,A]=i.useState(null);i.useEffect(()=>()=>{$&&b.release($)},[$]);let I=i.useRef(0),z=i.useRef(!1),P=async t=>{let s=t.currentTarget;if(!e.storage_path||null==b.urlLifetime||z.current)return;z.current=!0;let i=s.currentTime,a=!s.paused;try{let t=await b.resolve(e.storage_path,p);if(!t){C(null),A("That file is no longer available.");return}I.current=Date.now(),s.src=t,s.currentTime=i,a&&await s.play().catch(()=>void 0)}catch{A("Could not open that file.")}finally{setTimeout(()=>{z.current=!1},5e3)}},M=async t=>{if(!e.storage_path||!(null!=b.urlLifetime&&Date.now()-I.current>(b.urlLifetime-10)*1e3))return;t.preventDefault();let s=window.open("about:blank","_blank");try{let t=await b.resolve(e.storage_path,p);if(!t){s?.close(),C(null),A("That file is no longer available.");return}I.current=Date.now(),C(t),s&&(s.opener=null,s.location.href=t)}catch{s?.close(),A("Could not open that file.")}},q=async()=>{if(e.storage_path&&!$){T(!0),A(null);try{let t=await b.resolve(e.storage_path,p);if(!t)throw Error("That file is no longer available.");I.current=Date.now(),C(t)}catch(e){A(e instanceof Error?(0,c.errorText)(e):"Could not open that file.")}finally{T(!1)}}},B=(0,a.useMutation)({mutationFn:async()=>(0,u.runAs)(p,t=>t(_.DELETE_RESOURCE,[e.id])),onSuccess:()=>y.invalidateQueries({queryKey:["db"]})});return(0,s.jsxs)("li",{className:"px-4 py-3.5",children:[(0,s.jsxs)("div",{className:"flex items-start gap-3",children:[(0,s.jsxs)("div",{className:"min-w-0 flex-1",children:[(0,s.jsx)("p",{className:"font-semibold",children:e.title}),e.description&&(0,s.jsx)("p",{className:"mt-0.5 text-[0.875rem] leading-relaxed text-ink-2",children:e.description}),(0,s.jsxs)("p",{className:"mt-0.5 text-[0.8125rem] text-ink-3",children:[(0,s.jsx)("span",{className:(0,N.cn)("font-semibold","video"===e.kind||"audio"===e.kind?"text-ink-2":"text-ink-3"),children:O[e.kind]??e.kind}),[e.category,e.scope_label,v,null!=e.size_bytes?g(e.size_bytes):null,e.added_by?`added by ${e.added_by}`:null].filter(Boolean).map((e,t)=>(0,s.jsxs)("span",{className:"tnum",children:[" · ",e]},t))]})]}),(0,s.jsxs)("div",{className:"flex shrink-0 items-center gap-1",children:[x&&!$&&(0,s.jsx)(c.Button,{size:"sm",onClick:q,loading:R,children:"video"===e.kind||"audio"===e.kind?"Play":"Open"}),!x&&e.url&&(0,s.jsxs)(c.Button,{size:"sm",onClick:()=>window.open(e.url,"_blank","noopener,noreferrer"),children:[(0,s.jsx)(r.ExternalLink,{className:"size-3.5","aria-hidden":!0})," Open"]}),t&&h&&(0,s.jsx)(c.Button,{size:"sm",variant:"ghost",className:"size-10 p-0","aria-label":`Children in ${e.title}`,onClick:()=>S(!0),children:(0,s.jsx)(o.Users,{className:"size-4","aria-hidden":!0})}),t&&(0,s.jsx)(c.Button,{size:"sm",variant:"ghost",className:"size-10 p-0","aria-label":`Remove ${e.title}`,loading:B.isPending,onClick:()=>B.mutate(),children:(0,s.jsx)(l.Trash2,{className:"size-4","aria-hidden":!0})})]})]}),!w&&(0,s.jsx)(D,{r:e}),E&&h&&(0,s.jsx)(U,{r:e,classId:h,isOffice:!!f,onClose:()=>S(!1)}),L&&(0,s.jsx)("p",{role:"alert",className:"mt-2 text-[0.7812rem] text-critical",children:L}),B.isError&&(0,s.jsx)("div",{className:"mt-2",children:(0,s.jsx)(c.ErrorState,{error:B.error})}),$&&(0,s.jsxs)("div",{className:"mt-3",children:["video"===e.kind&&(0,s.jsx)("video",{src:$,controls:!0,playsInline:!0,preload:"metadata",onError:P,...j?{controlsList:"nodownload",disablePictureInPicture:!0,onContextMenu:e=>e.preventDefault()}:{},className:"w-full rounded-[var(--radius-md)] bg-ink"}),"audio"===e.kind&&(0,s.jsx)("audio",{src:$,controls:!0,className:"w-full",onError:P,...j?{controlsList:"nodownload",onContextMenu:e=>e.preventDefault()}:{}}),"video"!==e.kind&&"audio"!==e.kind&&j&&k&&(0,s.jsx)("img",{src:$,alt:e.title,draggable:!1,onContextMenu:e=>e.preventDefault(),className:"w-full select-none rounded-[var(--radius-md)]"}),"video"!==e.kind&&"audio"!==e.kind&&j&&!k&&(0,s.jsx)("p",{className:"text-[0.8125rem] text-ink-3",children:"This shows children, so it is view-only. Ask the studio if you need a copy."}),"video"!==e.kind&&"audio"!==e.kind&&!j&&(0,s.jsxs)("a",{href:$,download:e.file_name??e.title,target:"_blank",rel:"noopener noreferrer",onClick:M,className:"inline-flex items-center gap-2 text-sm font-medium text-accent-ink hover:underline",children:[(0,s.jsx)(d.Download,{className:"size-4","aria-hidden":!0}),e.file_name??"Download"]})]})]})}],15790)},27389,e=>{"use strict";let t=`r.shows_children, r.for_all_staff, r.no_identifiable_children,
       cs.named, cs.without_consent, cs.family_visible, cs.needs_names`,s="left join lateral app.resource_child_status(r.id) cs on r.shows_children",i=`
select r.id, r.kind, r.title, r.description, r.category, r.url, r.poster_url, r.duration_sec,
       r.storage_path, f.file_name, f.mime_type, f.size_bytes, ${t},
       (select string_agg(distinct coalesce(c.name, lv.name, 'Everyone'), ', ')
          from resource_assignment a
          left join class c on c.id = a.class_id
          left join level lv on lv.id = a.level_id
         where a.resource_id = r.id and a.deleted_at is null) as scope_label
  from resource r
  left join resource_file f on f.resource_id = r.id and f.deleted_at is null
  ${s}
 where r.deleted_at is null
 order by r.kind, r.category nulls last, r.title`,a=`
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
 order by ev.starts_at`,r=`
insert into event_participant (studio_id, event_id, student_id, status, requested_by, note)
select s.studio_id, $1, s.id, 'requested', auth.uid(), $3
  from student s where s.id = $2
returning id, status`,d=`
select r.id, r.kind, r.status, r.subject, r.body, r.answer, r.created_at, r.answered_at,
       s.first_name as student_name, f.name as family_name
  from studio_request r
  left join student s on s.id = r.student_id
  left join family f on f.id = r.family_id
 where r.deleted_at is null
 order by r.created_at desc`,l=`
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
returning id`,u=`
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
 order by (r.kind = 'medical_update') desc, r.created_at`,m=`
select p.id, p.status, ev.title as event_title, ev.starts_at,
       s.first_name || ' ' || s.last_name as student_name
  from event_participant p
  join studio_event ev on ev.id = p.event_id
  join student s on s.id = p.student_id
 where p.deleted_at is null and p.status = 'requested'
 order by ev.starts_at`,_=`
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
       f.file_name, f.mime_type, f.size_bytes, ${t},
       u.full_name as added_by,
       (r.created_by = auth.uid()) as mine,
       case when a.class_id is null then 'Everyone' else null end as scope_label
  from resource r
  left join resource_assignment a
         on a.resource_id = r.id and a.deleted_at is null and a.class_id = $1
  left join resource_file f on f.resource_id = r.id and f.deleted_at is null
  left join user_account u on u.id = r.created_by
  ${s}
 where r.deleted_at is null
   and (a.id is not null
        or not exists (select 1 from resource_assignment a2
                        where a2.resource_id = r.id and a2.deleted_at is null))
 order by (a.id is null), r.kind, r.created_at desc`,y=`
insert into resource (studio_id, kind, title, description, category, url,
                      duration_sec, visible_to_students, visible_to_guardians, created_by,
                      shows_children, for_all_staff)
select c.studio_id, $2::resource_kind, $3, $4, $5, $6, $7, $8, $9, auth.uid(),
       coalesce($10::boolean, false), coalesce($11::boolean, false)
  from class c where c.id = $1
returning id, studio_id`,v=`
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
 order by s.first_name, s.last_name`,x=`
delete from resource_child where resource_id = $1 and not (student_id = any($2::uuid[]))`,w=`
insert into resource_child (studio_id, resource_id, student_id)
select r.studio_id, r.id, x from resource r, unnest($2::uuid[]) x where r.id = $1
on conflict (resource_id, student_id) do nothing`,b=`
update resource set shows_children = $2, no_identifiable_children = $3 and $2,
                    for_all_staff = $4, updated_at = now()
 where id = $1 returning id`,g=`
insert into resource_assignment (studio_id, resource_id, scope, class_id)
select c.studio_id, $2, 'class', c.id from class c where c.id = $1
returning id`,j=`
select app.retire_resource($1) as ok`,k=`
select c.id, c.name, ds.name as style, ds.colour,
       (select count(*)::int from resource_assignment a
         where a.class_id = c.id and a.deleted_at is null) as resources
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
 where c.deleted_at is null and c.id in (select app.teacher_class_ids())
 order by c.day_of_week, c.start_time`;e.s(["ACK_MEDICAL",0,"select app.acknowledge_medical_update($1, $2::jsonb, $3, $4)","ADD_RESOURCE_CHILDREN",0,w,"ANSWER_INVITE",0,"select app.answer_invitation($1, $2) as r","ANSWER_REQUEST",0,h,"APPROVE_CHILD",0,"select app.approve_new_child($1) as id","APPROVE_PLACE",0,"select app.approve_class_request($1, $2) as outcome","APPROVE_TRIAL",0,"select app.approve_trial_request($1) as id","ASSIGN_RESOURCE_TO_CLASS",0,g,"CLASS_CHILDREN_CONSENT",0,v,"CLASS_DETAIL",0,f,"CLASS_RESOURCES",0,p,"CLEAR_RESOURCE_CHILDREN",0,x,"CREATE_RESOURCE",0,y,"DECIDE_ENTRY",0,_,"DELETE_RESOURCE",0,j,"EVENTS",0,n,"MY_REQUESTS",0,d,"MY_TEACHING_CLASSES",0,k,"MY_TIMETABLE",0,o,"PENDING_ENTRIES",0,m,"PENDING_REQUESTS",0,u,"RAISE_REQUEST",0,l,"REQUEST_MEDIA_CONSENT",0,"select * from app.request_media_consent($1)","REQUEST_PLACE",0,r,"RESOURCES",0,i,"RESOURCE_CHILD_STATUS",0,"select * from app.resource_child_status($1)","STUDENT_FEEDBACK",0,a,"UPDATE_RESOURCE_MEDIA",0,b,"WRITE_FEEDBACK",0,c])}]);