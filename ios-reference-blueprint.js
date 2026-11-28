/* BudgetOS Reference Blueprint — reference-driven screen completion */
(()=>{
'use strict';
const $=id=>document.getElementById(id);
const cash=n=>'₹'+Math.round(Number(n)||0).toLocaleString('en-IN');
const getDB=()=>{try{return db}catch(_){return {loans:[],categories:[],entries:[]}}};
const getNum=id=>Number(String($(id)?.textContent||'').replace(/[^0-9.-]/g,''))||0;
const insertAfter=(node,html)=>{if(node&&!document.getElementById('referenceOverview'))node.insertAdjacentHTML('afterend',html)};
function buildHome(){
 const home=$('home');if(!home||$('referenceOverview'))return;
 const hero=home.querySelector('.hero');
 const html='<div class="section"><h2>This Month Overview</h2><span class="tiny">Monthly snapshot</span></div><div class="card reference-overview-list" id="referenceOverview"><div class="reference-overview-row"><span>🟣</span><span>Budget Usage</span><strong id="refBudgetUsage">0%</strong></div><div class="reference-overview-row"><span>🟢</span><span>Savings Progress</span><strong id="refSavingsProgress">0%</strong></div><div class="reference-overview-row"><span>🟣</span><span>EMIs & Loans</span><strong id="refEmiCount">0 Active</strong></div><div class="reference-overview-row"><span>🟣</span><span>Upcoming Bills</span><strong id="refBillsCount">0 Bills</strong></div></div>';
 insertAfter(hero,html);
 const ring=document.createElement('div');ring.className='reference-ring';ring.id='referenceIncomeRing';ring.innerHTML='<b id="referenceIncomePct">0%</b>';
 const head=hero?.querySelector('.row');if(head&&!hero.querySelector('.reference-ring'))head.appendChild(ring);
 const catSection=[...home.querySelectorAll('.section')].find(x=>x.textContent.includes('Category Budgets'));
 if(catSection)catSection.querySelector('h2').textContent='Category Budgets';
}
function updateHome(){
 const income=getNum('homeIncome'),spent=getNum('homeSpent'),pct=income?Math.min(100,Math.round(spent/income*100)):0;
 const ring=$('referenceIncomeRing');if(ring)ring.style.setProperty('--pct',pct+'%');
 if($('referenceIncomePct'))$('referenceIncomePct').textContent=pct+'%';
 if($('refBudgetUsage'))$('refBudgetUsage').textContent=pct+'%';
 const savings=income?Math.max(0,Math.round((income-spent)/income*100)):0;
 if($('refSavingsProgress'))$('refSavingsProgress').textContent=savings+'%';
 const loans=getDB().loans||[];
 if($('refEmiCount'))$('refEmiCount').textContent=loans.filter(x=>x.status!=='closed'&&Number(x.balance)>0).length+' Active';
 const bills=getDB().categories||[];
 if($('refBillsCount'))$('refBillsCount').textContent=bills.filter(x=>x.fixedEnabled).length+' Bills';
}
function buildSpending(){
 const s=$('spending');if(!s||$('referenceSpendCompare'))return;
 const tabs=s.querySelector('.pilltabs');
 if(tabs){
  const b=document.createElement('button');b.type='button';b.textContent='Compare';b.id='referenceCompareTab';b.onclick=()=>showCompare();
  tabs.appendChild(b);
 }
 const card=document.createElement('div');card.id='referenceSpendCompare';card.className='card hidden';
 card.innerHTML='<div class="row between"><h2>Month Comparison</h2><span class="tiny">This month vs previous</span></div><div class="reference-compare" style="margin-top:10px"><div class="card"><span class="tiny">This month</span><b id="refCurrentSpend" style="display:block;font-size:18px;margin-top:5px">₹0</b></div><div class="card"><span class="tiny">Previous month</span><b id="refPreviousSpend" style="display:block;font-size:18px;margin-top:5px">₹0</b></div></div><p class="tiny" id="refSpendDelta" style="margin:10px 0 0">Comparison of recorded expenses.</p>';
 s.appendChild(card);
}
function showCompare(){
 const panel=$('referenceSpendCompare');if(!panel)return;
 document.querySelectorAll('#spending .pilltabs button').forEach(x=>x.classList.toggle('active',x.id==='referenceCompareTab'));
 ['spendTransactions','spendChartCard'].forEach(id=>$(id)?.classList.add('hidden'));
 panel.classList.remove('hidden');
 const data=getDB(),now=new Date(),cur=(data.entries||[]).filter(x=>x.type==='expense'&&String(x.date||'').slice(0,7)===now.toISOString().slice(0,7)).reduce((a,x)=>a+Number(x.amount||0),0);
 const prev=new Date(now.getFullYear(),now.getMonth()-1,1).toISOString().slice(0,7);
 const old=(data.entries||[]).filter(x=>x.type==='expense'&&String(x.date||'').slice(0,7)===prev).reduce((a,x)=>a+Number(x.amount||0),0);
 if($('refCurrentSpend'))$('refCurrentSpend').textContent=cash(cur);
 if($('refPreviousSpend'))$('refPreviousSpend').textContent=cash(old);
 if($('refSpendDelta'))$('refSpendDelta').textContent=old?(((cur-old)>=0?'Spending increased by ':'Spending decreased by ')+cash(Math.abs(cur-old))+' compared with last month.'):'No previous-month transactions are available yet.';
}
function buildLoans(){
 const s=$('emi');if(!s||$('referenceLoanFilters'))return;
 const filters=document.createElement('div');filters.id='referenceLoanFilters';filters.className='loan-filter';
 filters.innerHTML='<button class="active" data-loan-filter="all">All</button><button data-loan-filter="active">Active</button><button data-loan-filter="closed">Closed</button>';
 s.querySelector('#loanCards')?.insertAdjacentElement('beforebegin',filters);
 filters.addEventListener('click',e=>{const b=e.target.closest('button[data-loan-filter]');if(!b)return;filters.querySelectorAll('button').forEach(x=>x.classList.toggle('active',x===b));const mode=b.dataset.loanFilter;document.querySelectorAll('#loanCards .emi-card').forEach(card=>{const status=card.textContent.includes('EMI Completed')?'closed':'active';card.classList.toggle('hidden',mode!=='all'&&status!==mode)})});
}
function buildJarvis(){
 const s=$('jarvis');if(!s||$('referenceJarvisPrompts'))return;
 const prompts=document.createElement('div');prompts.id='referenceJarvisPrompts';prompts.className='jarvis-prompts';
 prompts.innerHTML=['Plan next month’s budget','How can I save more?','Analyze my spending','Suggest investments','Check EMI status','Create a savings plan'].map((p,i)=>'<button class="jarvis-prompt" type="button" data-prompt="'+i+'">✧　'+p+'</button>').join('');
 const orb=s.querySelector('.orbwrap');orb?.insertAdjacentElement('afterend',prompts);
 prompts.addEventListener('click',e=>{const b=e.target.closest('[data-prompt]');if(!b)return;const input=$('jarvisInput');if(input){input.value=b.textContent.replace('✧','').trim();input.closest('form')?.requestSubmit()}});
 const voice=s.querySelector('.chatinput');if(voice&&!$('referenceVoiceBars'))voice.insertAdjacentHTML('beforebegin','<div class="jarvis-voicebar" id="referenceVoiceBars">'+[12,20,29,16,34,23,13,27,18,32,14,22,11].map(h=>'<i style="--h:'+h+'px"></i>').join('')+'</div>');
}
function buildSettings(){
 const s=$('settings');if(!s)return;s.querySelector('#settingsMenu')?.classList.add('settings-ref');
 const labels=[['Profile & Account','Profile'],['Appearance & Themes','Appearance'],['Notifications & Alerts','Notifications'],['Backup & Restore','Backup & Restore'],['Manage Data','Manage Data'],['App Lock','App Lock'],['Security & Privacy','Security & Privacy'],['About','About']];
 const menu=$('settingsMenu');if(menu&&!menu.dataset.referenceComplete){
  menu.dataset.referenceComplete='1';
  const existing=[...menu.querySelectorAll('button')];
  const names=existing.map(x=>x.textContent.trim().toLowerCase());
  labels.forEach(([label,target])=>{if(names.some(n=>n.includes(label.toLowerCase().split(' ')[0])))return;const b=document.createElement('button');b.className='menurow';b.style='width:100%;text-align:left';b.innerHTML='<span class="ico">✧</span><span class="grow">'+label+'</span>›';b.onclick=()=>target==='Appearance'?navigate('appearance'):openSettingsPanel(target);menu.appendChild(b)});
 }
}
function decorate(){
 buildHome();buildSpending();buildLoans();buildJarvis();buildSettings();updateHome();
}
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',decorate);else decorate();
const watch=new MutationObserver(()=>{updateHome()});
['homeIncome','homeSpent','homeRemain','homeLiving','homeEmiSummary'].forEach(id=>{const n=$(id);if(n)watch.observe(n,{childList:true,subtree:true,characterData:true})});
const originalNav=window.navigate;
if(typeof originalNav==='function'&&!originalNav.__referenceWrapped){window.navigate=function(id){const r=originalNav.apply(this,arguments);if(id==='emi')window.renderLoans?.();if(id==='home')updateHome();return r};window.navigate.__referenceWrapped=true}
})();
