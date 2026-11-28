/* BudgetOS iOS reference alignment layer.
   Additive presentation and interaction layer; keeps the existing local-first data model. */
(()=>{'use strict';
const $=id=>document.getElementById(id);
const style=document.createElement('style');
style.textContent=`
:root{--bg:#090414;--panel:#170d2a;--panel2:#211239;--stroke:#58317c;--purple:#823cff;--purple2:#a04bff;--lavender:#d7b9ff;--glow:0 0 22px #9b4dff55}
html,body{background:#090414!important}
body{background:radial-gradient(ellipse at 50% -5%,#351052 0%,#130a22 42%,#090414 78%)!important}
.app{max-width:560px}
.top{padding:7px 2px 14px}
.brandmark{background:linear-gradient(145deg,#f0caff,#823cff 52%,#3a0873)!important;box-shadow:0 0 23px #a04bff88!important}
.topbtn,.card,.monthbar,.pilltabs,.menurow,.fieldrow{border-color:#553078!important}
.card,.menurow{box-shadow:inset 0 1px #ffffff0b,0 9px 25px #0005,0 0 14px #813cff12!important}
.hero{border-color:#9a53d4!important;background:linear-gradient(125deg,#2c1748,#190f2d 65%,#40105e)!important;box-shadow:inset 0 0 25px #a04bff2c,0 0 22px #923bff22!important}
.primary,.pilltabs button.active,.fab{background:linear-gradient(105deg,#823cff,#a04bff 60%,#d34cff)!important;box-shadow:0 0 18px #a04bff66!important}
.bottom{background:#120b20eF!important;border:1px solid #75449a!important;box-shadow:0 -5px 30px #a04bff24,0 0 18px #a04bff22!important;backdrop-filter:blur(24px)}
.navbtn.active{color:#e7cfff!important;text-shadow:0 0 10px #bd73ff}
.fab{border:2px solid #e1baff!important;box-shadow:0 0 22px #a04bffbb!important}
.bos-ref-quick{display:grid;grid-template-columns:repeat(3,1fr);gap:7px;margin:12px 0}
.bos-ref-quick button{min-width:0;border:1px solid #553078;border-radius:13px;padding:10px 5px;background:linear-gradient(145deg,#211437,#130d20);color:#e8d7ff;font-size:10px;font-weight:700}
.bos-ref-quick button span{display:block;font-size:17px;margin-bottom:4px}
.bos-ref-usage{display:grid;grid-template-columns:1fr auto;align-items:center;gap:12px;margin-top:10px}
.bos-ref-ring{width:66px;height:66px;border-radius:50%;display:grid;place-items:center;background:conic-gradient(#a04bff var(--p),#38264e 0);position:relative}
.bos-ref-ring:before{content:"";position:absolute;inset:7px;border-radius:50%;background:#1a102b}
.bos-ref-ring b{position:relative;font-size:13px}
.bos-ref-meter{height:6px;background:#3a2a4d;border-radius:9px;overflow:hidden;margin-top:7px}
.bos-ref-meter i{display:block;height:100%;background:linear-gradient(90deg,#823cff,#d34cff);border-radius:9px}
.bos-ref-section{margin-top:12px}
.bos-ref-tabs{display:flex;gap:6px;overflow:auto;margin:10px 0}
.bos-ref-tabs button{white-space:nowrap;border:1px solid #50306c;background:#1b1229;color:#d8c4ef;border-radius:18px;padding:8px 12px;font-size:10px}
.bos-ref-tabs button.active{background:linear-gradient(100deg,#823cff,#a04bff);color:white}
.bos-ref-category-progress{height:5px;background:#3b2a4d;border-radius:9px;overflow:hidden;margin-top:7px}
.bos-ref-category-progress i{display:block;height:100%;background:linear-gradient(90deg,#823cff,#df63ff)}
.bos-ref-statgrid{display:grid;grid-template-columns:1fr 1fr;gap:8px;margin:10px 0}
.bos-ref-stat{border:1px solid #573477;border-radius:14px;padding:12px;background:linear-gradient(145deg,#211437,#120c20)}
.bos-ref-stat small{display:block;color:#bba9d0;font-size:9px}
.bos-ref-stat b{display:block;margin-top:6px;font-size:16px}
.orb{box-shadow:0 0 30px #9e43ff88,0 0 70px #7b29c955!important}
.screen.active{animation:bosRefPage .34s cubic-bezier(.2,.7,.2,1)}
@keyframes bosRefPage{from{opacity:.4;transform:translateY(12px)}to{opacity:1;transform:none}}
@media(prefers-reduced-motion:reduce){.screen.active{animation:none}}
`;
document.head.appendChild(style);
const top=document.querySelector('.top');
if(top&&!document.getElementById('bosRefTopActions')){
 const box=document.createElement('div');box.id='bosRefTopActions';box.className='row';box.style.gap='5px';
 box.innerHTML='<button class="topbtn" aria-label="EMIs and Loans" title="EMIs & Loans" onclick="navigate(\'emi\')">▤</button><button class="topbtn" aria-label="JARVIS" title="JARVIS" onclick="navigate(\'jarvis\')">✧</button><button class="topbtn" aria-label="Settings" title="Settings" onclick="navigate(\'settings\')">⚙</button>';
 top.appendChild(box);
}
const home=$('home');
if(home&&!$('bosRefHomeUsage')){
 const card=document.createElement('div');card.id='bosRefHomeUsage';card.className='card bos-ref-section';
 card.innerHTML='<div class="row between"><b style="font-size:11px">This Month Overview</b><small class="tiny">Budget health</small></div><div class="bos-ref-usage"><div><div class="row between"><small class="tiny">Budget usage</small><b id="bosRefUsageLabel" style="font-size:12px">0%</b></div><div class="bos-ref-meter"><i id="bosRefUsageBar" style="width:0%"></i></div><div class="row between" style="margin-top:10px"><small class="tiny">Savings progress</small><b id="bosRefSavingsLabel" style="font-size:11px">—</b></div><div class="bos-ref-meter"><i id="bosRefSavingsBar" style="width:0%"></i></div></div><div class="bos-ref-ring" id="bosRefRing" style="--p:0%"><b id="bosRefRingLabel">0%</b></div></div><div class="bos-ref-statgrid"><div class="bos-ref-stat"><small>Active EMIs</small><b id="bosRefEmiCount">0</b></div><div class="bos-ref-stat"><small>Upcoming bills</small><b id="bosRefBillCount">0</b></div></div>';
 const anchor=home.querySelector('.hero');if(anchor)anchor.insertAdjacentElement('afterend',card);
}
const budget=$('budget');
if(budget&&!$('bosRefBudgetHint')){
 const hint=document.createElement('div');hint.id='bosRefBudgetHint';hint.className='tiny';hint.textContent='Tap any category to view its budget, spending and edit options.';hint.style.margin='-4px 2px 10px';$('budgetFilters').insertAdjacentElement('afterend',hint);
}
const spending=$('spending');
if(spending&&!$('bosRefCompareTab')){
 const tabs=spending.querySelector('.pilltabs');
 if(tabs){const b=document.createElement('button');b.id='bosRefCompareTab';b.textContent='Compare';b.onclick=()=>window.bosRefSpendingMode('compare',b);tabs.appendChild(b)}
 const panel=document.createElement('div');panel.id='bosRefComparePanel';panel.className='card hidden';panel.innerHTML='<div class="row between"><h2>Month Comparison</h2><small class="tiny">Current vs previous</small></div><div id="bosRefCompareRows"></div>';spending.appendChild(panel);
}
window.bosRefSpendingMode=(mode,button)=>{
 const overview=$('spendTransactions'),trend=$('spendChartCard'),compare=$('bosRefComparePanel');
 ['spendOverviewTab','spendTrendsTab','bosRefCompareTab'].forEach(id=>$(id)?.classList.remove('active'));
 button?.classList.add('active');
 overview?.classList.toggle('hidden',mode!=='overview');
 trend?.classList.toggle('hidden',mode!=='trends');
 compare?.classList.toggle('hidden',mode!=='compare');
 if(mode==='compare')window.bosRefRenderCompare();
};
window.bosRefRenderCompare=()=>{
 const host=$('bosRefCompareRows');if(!host)return;
 const now=new Date(currentDate.getFullYear(),currentDate.getMonth(),1),prev=new Date(now.getFullYear(),now.getMonth()-1,1);
 const sum=d=>db.entries.filter(e=>e.type==='expense'&&String(e.date||'').slice(0,7)===d.getFullYear()+'-'+String(d.getMonth()+1).padStart(2,'0')).reduce((n,e)=>n+Number(e.amount||0),0);
 const a=sum(now),b=sum(prev),diff=a-b,pct=b?Math.round(diff/b*100):0;
 host.innerHTML='<div class="bos-ref-statgrid"><div class="bos-ref-stat"><small>'+now.toLocaleDateString('en-IN',{month:'short',year:'numeric'})+'</small><b>'+money(a)+'</b></div><div class="bos-ref-stat"><small>'+prev.toLocaleDateString('en-IN',{month:'short',year:'numeric'})+'</small><b>'+money(b)+'</b></div></div><p class="tiny">'+(diff>0?'Spending increased by ':diff<0?'Spending decreased by ':'Spending is unchanged by ')+money(Math.abs(diff))+(b?' ('+Math.abs(pct)+'%)':' · no previous-month records')+'</p>';
};
const emi=$('emi');
if(emi&&!$('bosRefEmiFilters')){
 const filter=document.createElement('div');filter.id='bosRefEmiFilters';filter.className='bos-ref-tabs';filter.innerHTML='<button class="active" data-emi-filter="all">All</button><button data-emi-filter="active">Active</button><button data-emi-filter="closed">Closed</button>';
 const list=$('loanCards');if(list)list.insertAdjacentElement('beforebegin',filter);
 filter.addEventListener('click',e=>{const b=e.target.closest('button[data-emi-filter]');if(!b)return;filter.querySelectorAll('button').forEach(x=>x.classList.toggle('active',x===b));const f=b.dataset.emiFilter;list?.querySelectorAll('.emi-card').forEach((card,i)=>{const loan=db.loans[i];const closed=loan&&(Number(loan.paid)>=Number(loan.total)||Number(loan.balance)<=0);card.classList.toggle('hidden',f==='active'&&closed||f==='closed'&&!closed)})});
}
const jarvis=$('jarvis');
if(jarvis&&!$('bosRefJarvisQuick')){
 const quick=document.createElement('div');quick.id='bosRefJarvisQuick';quick.className='bos-ref-quick';
 const prompts=['Plan next month','How can I save more?','Analyze my spending','Check EMI status','Create savings plan','Review my budget'];
 quick.innerHTML=prompts.map((p,i)=>'<button type="button" data-jarvis-prompt="'+p.replace(/"/g,'&quot;')+'"><span>'+['✦','♡','◉','▤','◎','▦'][i]+'</span>'+p+'</button>').join('');
 const log=$('chatLog');if(log)log.insertAdjacentElement('beforebegin',quick);
 quick.addEventListener('click',e=>{const b=e.target.closest('[data-jarvis-prompt]');if(!b)return;$('jarvisInput').value=b.dataset.jarvisPrompt;$('jarvisInput').focus()});
}
const settings=$('settings');
if(settings){const labels=[['Profile','Profile & Account'],['Themes','Appearance & Themes'],['Notifications','Notifications & Alerts'],['Backup & Restore','Backup & Restore'],['Manage Data','Manage Data'],['App Lock','App Lock'],['About','Security, Privacy & About']];const menu=$('settingsMenu');if(menu)menu.querySelectorAll('.menurow').forEach((b,i)=>{if(labels[i]){const text=b.querySelector('.grow');if(text)text.textContent=labels[i][1]}})}
function updateHome(){
 if(!$('bosRefHomeUsage'))return;
 const expenseCats=db.categories.filter(c=>c.kind==='expense'),plan=expenseCats.reduce((n,c)=>n+Number(c.budget||0),0),actual=typeof spent==='function'?spent():0;
 const pct=plan?Math.min(100,Math.round(actual/plan*100)):0;
 $('bosRefUsageLabel').textContent=pct+'%';$('bosRefUsageBar').style.width=pct+'%';$('bosRefRing').style.setProperty('--p',pct+'%');$('bosRefRingLabel').textContent=pct+'%';
 const savings=monthEntries().filter(e=>e.type==='saving').reduce((n,e)=>n+Number(e.amount||0),0),target=db.categories.filter(c=>c.kind==='saving').reduce((n,c)=>n+Number(c.budget||0),0),sp=target?Math.min(100,Math.round(savings/target*100)):0;
 $('bosRefSavingsLabel').textContent=target?sp+'%':'Not set';$('bosRefSavingsBar').style.width=sp+'%';
 $('bosRefEmiCount').textContent=db.loans.filter(l=>Number(l.balance)>0&&Number(l.paid)<Number(l.total)).length;
 $('bosRefBillCount').textContent=db.categories.filter(c=>c.fixedEnabled||c.dueDay).length;
}
const oldRenderAll=window.renderAll;
if(typeof oldRenderAll==='function'){window.renderAll=function(){const r=oldRenderAll.apply(this,arguments);updateHome();return r}}
const oldNavigate=window.navigate;
if(typeof oldNavigate==='function'){window.navigate=function(id){const r=oldNavigate.apply(this,arguments);if(id==='emi')window.renderLoans?.();if(id==='home')updateHome();return r}}
const oldRenderBudget=window.renderBudget;
if(typeof oldRenderBudget==='function'){window.renderBudget=function(){const r=oldRenderBudget.apply(this,arguments);const list=$('budgetList');list?.querySelectorAll(':scope > button.card').forEach((el,i)=>{const c=db.categories.filter(x=>budgetFilter==='all'||x.kind===budgetFilter)[i];if(!c)return;const used=monthEntries().filter(e=>e.type==='expense'&&e.category===c.name).reduce((n,e)=>n+Number(e.amount||0),0),pct=c.budget?Math.min(100,used/Number(c.budget)*100):0;let bar=el.querySelector('.bos-ref-category-progress');if(!bar){bar=document.createElement('div');bar.className='bos-ref-category-progress';const grow=el.querySelector('.grow');grow?.appendChild(bar)}bar.innerHTML='<i style="width:'+pct+'%"></i>';});return r}}
const oldRenderSpending=window.renderSpending;
if(typeof oldRenderSpending==='function'){window.renderSpending=function(){const r=oldRenderSpending.apply(this,arguments);if($('spendOverviewTab')?.classList.contains('active'))window.bosRefSpendingMode('overview',$('spendOverviewTab'));return r}}
const oldRenderLoans=window.renderLoans;
if(typeof oldRenderLoans==='function'){window.renderLoans=function(){const r=oldRenderLoans.apply(this,arguments);return r}}\n
/* Settings cleanup, accessible scaling, consistent light theme and safe floating dock. */
const polishStyle=document.createElement('style');
polishStyle.textContent=`
:root{--bos-ui-scale:1;--bos-text-scale:1}
html{font-size:calc(16px * var(--bos-text-scale))}
body{overflow-x:hidden}
.screen.active{zoom:var(--bos-ui-scale)}
.screen.active>.section,.screen.active>.card,.screen.active>.menurow{max-width:100%}
.bottom{bottom:calc(7px + env(safe-area-inset-bottom))!important;zoom:var(--bos-ui-scale);width:calc((100% - 28px)/var(--bos-ui-scale))!important;max-width:520px!important;min-height:76px!important;height:76px!important;padding:7px 12px!important;border-radius:999px!important}
.bottom .navbtn{transform:none!important}
.bottom .fab{transform:none!important}
.app{padding-bottom:calc(100px + env(safe-area-inset-bottom))!important}
.toast{bottom:calc(96px + env(safe-area-inset-bottom))!important}
#settingsMenu{display:grid;gap:8px;margin-top:12px}
.bos-settings-group{display:grid;gap:7px;margin:0 0 9px}
.bos-settings-heading{font-size:10px;font-weight:800;letter-spacing:.12em;text-transform:uppercase;color:var(--muted);padding:9px 4px 2px}
#settingsMenu .menurow{margin:0!important;min-height:54px;padding:11px 13px!important;border-radius:15px!important;display:flex;align-items:center}
#settingsPanel{padding:16px!important;line-height:1.5}
#settingsPanel label{display:block;font-size:11px;color:var(--muted);margin:12px 0 5px}
#settingsPanel input:not([type=file]),#settingsPanel select,#settingsPanel textarea{width:100%;min-height:44px;padding:11px 12px;border-radius:12px;border:1px solid var(--stroke);background:var(--panel2);color:var(--text)}
.bos-scale-card{margin-top:12px;padding:15px;border-radius:16px;border:1px solid var(--stroke);background:var(--panel)}
.bos-scale-row{display:grid;grid-template-columns:1fr auto;gap:8px;align-items:center;margin:12px 0}
.bos-scale-row input[type=range]{grid-column:1/-1;width:100%;accent-color:var(--purple);margin:4px 0 8px}
.bos-scale-value{font-size:11px;font-weight:800;color:var(--purple)}
.bos-scale-help{font-size:10px;line-height:1.45;color:var(--muted)}
:root[data-mode="light"] body{background:linear-gradient(135deg,#f4edff 0%,#f8f7fc 52%,#eaf0ff 100%)!important;color:#28213c!important}
:root[data-mode="light"] .bottom{background:rgba(255,255,255,.94)!important;border:1px solid #e5ddef!important;border-bottom:1px solid #e5ddef!important;box-shadow:0 7px 24px rgba(69,48,100,.16)!important}
:root[data-mode="light"] .menurow,:root[data-mode="light"] .card,:root[data-mode="light"] .assetbox,:root[data-mode="light"] .emi-card,:root[data-mode="light"] .account-detail-card,:root[data-mode="light"] .fieldrow,:root[data-mode="light"] .monthbar,:root[data-mode="light"] .pilltabs,:root[data-mode="light"] .chatinput,:root[data-mode="light"] .bubble,:root[data-mode="light"] .quickpanel,:root[data-mode="light"] .modal,:root[data-mode="light"] .net-expand{background:#fff!important;color:#29213d!important;border-color:#e5ddef!important;box-shadow:0 5px 18px rgba(69,48,100,.08)!important}
:root[data-mode="light"] .hero{background:linear-gradient(120deg,#fff,#eee6ff)!important;color:#29213d!important;border-color:#ded2ef!important}
:root[data-mode="light"] .hero-foot span,:root[data-mode="light"] .hero-foot b,:root[data-mode="light"] .hero .tiny,:root[data-mode="light"] .hero .money{color:#302744!important}
:root[data-mode="light"] .topbtn{background:#fff!important;color:#68458a!important;border-color:#e5ddef!important}
:root[data-mode="light"] .fieldrow input,:root[data-mode="light"] .fieldrow select,:root[data-mode="light"] input,:root[data-mode="light"] select,:root[data-mode="light"] textarea{color:#29213d!important;background:#fff!important;border-color:#ded5eb!important}
:root[data-mode="light"] .secondary{background:#f5effc!important;color:#583578!important;border-color:#e2d5ef!important}
:root[data-mode="light"] .pilltabs button{color:#716780!important}
:root[data-mode="light"] .pilltabs button.active{color:#fff!important}
:root[data-mode="light"] .bubble.user{background:#efe2ff!important;color:#39224f!important;border-color:#dfc8f5!important}
:root[data-mode="light"] .orb{background:radial-gradient(circle,#fff,#e9d8ff)!important}
:root[data-mode="light"] .progress,:root[data-mode="light"] .emi-track{background:#e6dfef!important}
:root[data-mode="light"] .emi-meta strong,:root[data-mode="light"] .lineitem b,:root[data-mode="light"] .menurow .grow{color:#302744!important}
:root[data-mode="light"] .bottom .navbtn{color:#776b89!important}
:root[data-mode="light"] .bottom .navbtn.active{color:var(--purple)!important}
@media(max-width:380px){.bottom{width:calc((100% - 18px)/var(--bos-ui-scale))!important}}
`;
document.head.appendChild(polishStyle);
function buildSettingsGroups(){
 const menu=$('settingsMenu');if(!menu||menu.dataset.organized==='1')return;
 const rows=[...menu.querySelectorAll(':scope > .menurow')];
 if(rows.length<6)return;
 const groups=[
  ['PERSONAL',[rows[0],rows[1]]],
  ['PREFERENCES',[rows[2]]],
  ['DATA & BACKUP',[rows[3],rows[4]]],
  ['SECURITY',[rows[5]]],
  ['INFORMATION',[rows[6]]]
 ];
 menu.innerHTML='';
 groups.forEach(([title,items])=>{
  const valid=items.filter(Boolean);if(!valid.length)return;
  const section=document.createElement('div');section.className='bos-settings-group';
  const heading=document.createElement('div');heading.className='bos-settings-heading';heading.textContent=title;section.appendChild(heading);
  valid.forEach(row=>section.appendChild(row));menu.appendChild(section);
 });
 menu.dataset.organized='1';
}
function applyScale(){
 const s=db.settings||{};
 const ui=Math.min(1.15,Math.max(.85,Number(s.uiScale)||1));
 const tx=Math.min(1.25,Math.max(.85,Number(s.textScale)||1));
 document.documentElement.style.setProperty('--bos-ui-scale',String(ui));
 document.documentElement.style.setProperty('--bos-text-scale',String(tx));
 const uiInput=$('bosUiScale'),txInput=$('bosTextScale');
 if(uiInput)uiInput.value=String(Math.round(ui*100));
 if(txInput)txInput.value=String(Math.round(tx*100));
 if($('bosUiScaleValue'))$('bosUiScaleValue').textContent=Math.round(ui*100)+'%';
 if($('bosTextScaleValue'))$('bosTextScaleValue').textContent=Math.round(tx*100)+'%';
}
function saveScale(key,value){
 db.settings=db.settings||{};
 db.settings[key]=Math.min(key==='uiScale'?1.15:1.25,Math.max(.85,Number(value)/100));
 applyScale();saveData();
}
function addScaleControls(){
 const appearance=$('appearance');if(!appearance||$('bosScaleControls'))return;
 const card=document.createElement('div');card.id='bosScaleControls';card.className='bos-scale-card';
 card.innerHTML='<div class="row between"><b style="font-size:13px">Display Scaling</b><span class="tiny">Adjust to your comfort</span></div>'+
 '<div class="bos-scale-row"><label for="bosUiScale" style="font-size:11px;font-weight:700">UI Size</label><span class="bos-scale-value" id="bosUiScaleValue">100%</span><input id="bosUiScale" type="range" min="85" max="115" step="5" value="100"></div>'+
 '<div class="bos-scale-row"><label for="bosTextScale" style="font-size:11px;font-weight:700">Text Size</label><span class="bos-scale-value" id="bosTextScaleValue">100%</span><input id="bosTextScale" type="range" min="85" max="125" step="5" value="100"></div>'+
 '<div class="bos-scale-help">UI Size adjusts screen layout and controls. Text Size adjusts the base text scale. Your choices are saved on this device.</div>';
 const toggles=$('appearanceToggles');if(toggles)toggles.insertAdjacentElement('beforebegin',card);else appearance.appendChild(card);
 card.querySelector('#bosUiScale').addEventListener('input',e=>saveScale('uiScale',e.target.value));
 card.querySelector('#bosTextScale').addEventListener('input',e=>saveScale('textScale',e.target.value));
}
const originalRenderAppearance=window.renderAppearance;
if(typeof originalRenderAppearance==='function'){
 window.renderAppearance=function(){const result=originalRenderAppearance.apply(this,arguments);addScaleControls();applyScale();return result};
}
buildSettingsGroups();
addScaleControls();
applyScale();
\nupdateHome();\n})();