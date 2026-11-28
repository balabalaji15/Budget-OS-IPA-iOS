/* BudgetOS iOS completion layer. Additive only; keeps the existing local-first data model. */
(()=>{'use strict';
const $=id=>document.getElementById(id);
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const cash=n=>money(Number(n)||0);
const today=()=>new Date().toISOString().slice(0,10);
const originalEditCategory=window.editCategory;
const originalRenderSpending=window.renderSpending;
const originalRenderNetWorth=window.renderNetWorth;
const originalAskJarvis=window.askJarvis;
const css='.bosx-actions{display:flex;flex-wrap:wrap;gap:7px;margin:10px 0}.bosx-actions button,.bosx-mini{border:1px solid #70449a;border-radius:11px;padding:9px 12px;background:linear-gradient(145deg,#25143a,#160d24);color:#eadcff;font-size:11px;font-weight:700}.bosx-grid{display:grid;grid-template-columns:1fr 1fr;gap:8px;margin:12px 0}.bosx-stat{border:1px solid #59367b;border-radius:13px;padding:11px;background:#211432}.bosx-stat small{display:block;color:#bea9d5;font-size:10px}.bosx-stat b{display:block;margin-top:5px;font-size:15px}.bosx-row{display:flex;justify-content:space-between;align-items:center;gap:9px;padding:9px 0;border-bottom:1px solid #ffffff13;font-size:11px}.bosx-row:last-child{border:0}.bosx-muted{color:#bca9d1;font-size:10px}.bosx-net{margin-top:9px;padding:12px;border:1px solid #59367b;border-radius:15px;background:linear-gradient(145deg,#1d1230,#100b1c)}.bosx-netrow{display:flex;align-items:center;gap:8px;padding:9px 0;border-bottom:1px solid #ffffff13}.bosx-netrow:last-child{border:0}.bosx-netrow .grow{min-width:0}.bosx-pill{display:inline-flex;padding:4px 8px;border-radius:20px;background:#3a2059;color:#e8d5ff;font-size:9px}.bosx-print{background:#fff!important;color:#111!important}body.bosx-glass-mode .card,body.bosx-glass-mode .hero,body.bosx-glass-mode .menurow{backdrop-filter:blur(22px);background-color:#241536bb!important;border-color:#a36ad088!important}@media print{body *{visibility:hidden!important}.bosx-print,.bosx-print *{visibility:visible!important}.bosx-print{position:absolute;inset:0;background:white!important;color:#111!important;padding:24px}.bosx-print *{color:#111!important;box-shadow:none!important}}';
const style=document.createElement('style');style.textContent=css;document.head.appendChild(style);

/* Category detail, edit, reorder and archive. */
window.bosCategoryDetail=id=>{
 const c=db.categories.find(x=>x.id===id);if(!c)return;
 const tx=db.entries.filter(e=>e.category===c.name).slice().sort((a,b)=>b.date.localeCompare(a.date));
 const active=tx.filter(e=>e.date.slice(0,7)===dateKey(currentDate)&&e.type===(c.kind==='saving'?'saving':'expense'));
 const used=active.reduce((n,e)=>n+Number(e.amount||0),0),left=Math.max(0,Number(c.budget||0)-used),pct=c.budget?Math.min(100,Math.round(used/Number(c.budget)*100)):0;
 const days={};active.forEach(e=>days[e.date]=(days[e.date]||0)+Number(e.amount||0));
 const daily=Object.entries(days).sort((a,b)=>b[0].localeCompare(a[0])).slice(0,7);
 const recent=tx.slice(0,10).map(e=>'<div class="bosx-row"><span>'+esc(e.date)+' · '+esc(e.note||e.type)+'</span><b>'+cash(e.amount)+'</b></div>').join('');
 showModal('Category Details','<div class="row between"><div class="row"><div class="ico">'+esc(c.icon||'•')+'</div><div><b>'+esc(c.name)+'</b><div class="bosx-muted">'+(c.kind==='saving'?'Savings category':'Expense category')+'</div></div></div><span class="bosx-pill">'+(c.fixedEnabled?'Fixed':'Flexible')+'</span></div><div class="bosx-grid"><div class="bosx-stat"><small>Monthly budget</small><b>'+cash(c.budget)+'</b></div><div class="bosx-stat"><small>Spent this month</small><b>'+cash(used)+'</b></div><div class="bosx-stat"><small>Remaining</small><b>'+cash(left)+'</b></div><div class="bosx-stat"><small>Budget used</small><b>'+pct+'%</b></div></div><div class="progress-track"><i style="display:block;width:'+pct+'%;height:100%;background:linear-gradient(90deg,#823cff,#d34cff)"></i></div><h3 style="margin:14px 0 6px">Daily breakdown</h3>'+(daily.map(x=>'<div class="bosx-row"><span>'+esc(x[0])+'</span><b>'+cash(x[1])+'</b></div>').join('')||'<p class="bosx-muted">No spending recorded this month.</p>')+'<h3 style="margin:14px 0 6px">Recent transactions</h3>'+(recent||'<p class="bosx-muted">No transactions recorded yet.</p>')+'<div class="bosx-actions"><button onclick="bosEditCategory(\''+esc(id)+'\')">Edit</button><button onclick="bosMoveCategory(\''+esc(id)+'\',-1)">Move up</button><button onclick="bosMoveCategory(\''+esc(id)+'\',1)">Move down</button><button onclick="bosArchiveCategory(\''+esc(id)+'\')">Archive</button><button onclick="deleteCategory(\''+esc(id)+'\')">Delete</button></div>');
};
window.editCategory=id=>window.bosCategoryDetail(id);
window.bosEditCategory=id=>{closeModal();if(typeof originalEditCategory==='function')originalEditCategory(id)};
window.bosMoveCategory=(id,d)=>{
 const i=db.categories.findIndex(c=>c.id===id),j=i+d;if(i<0||j<0||j>=db.categories.length)return;
 const x=db.categories.splice(i,1)[0];db.categories.splice(j,0,x);saveData();window.bosCategoryDetail(id);
};
window.bosArchiveCategory=id=>{const c=db.categories.find(x=>x.id===id);if(!c)return;c.archived=true;closeModal();saveData();toast('Category archived')};
const originalRenderBudget=window.renderBudget;
if(typeof originalRenderBudget==='function')window.renderBudget=function(){const r=originalRenderBudget.apply(this,arguments);$('budgetList')?.querySelectorAll(':scope > button.card').forEach(el=>{const n=el.querySelector('.grow b')?.textContent;if(db.categories.find(c=>c.name===n)?.archived)el.remove()});return r};

/* Spending category drill-down plus CSV and print-to-PDF. */
if(typeof originalRenderSpending==='function')window.renderSpending=function(){
 const r=originalRenderSpending.apply(this,arguments);
 const cats=db.categories.filter(c=>c.kind==='expense'&&Number(c.budget)>0);
 $('spendLegend')?.querySelectorAll(':scope > div').forEach((el,i)=>{const c=cats[i];if(!c)return;el.style.cursor='pointer';el.setAttribute('role','button');el.setAttribute('tabindex','0');el.onclick=()=>window.bosCategoryDetail(c.id);el.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();window.bosCategoryDetail(c.id)}}});
 return r;
};
const spend=$('spending');
if(spend&&!$('bosxSpendActions')){const a=document.createElement('div');a.id='bosxSpendActions';a.className='bosx-actions';a.innerHTML='<button onclick="bosxExportSpendingCSV()">Export CSV</button><button onclick="bosxPrintSpending()">Print / Save PDF</button>';spend.querySelector('.monthbar')?.insertAdjacentElement('afterend',a)}
window.bosxExportSpendingCSV=()=>{
 const rows=[['Date','Category','Amount','Note'],...monthEntries().filter(e=>e.type==='expense').map(e=>[e.date,e.category,e.amount,e.note||''])];
 const csv=rows.map(row=>row.map(v=>'"'+String(v??'').replace(/"/g,'""')+'"').join(',')).join('\r\n');
 const blob=new Blob([csv],{type:'text/csv;charset=utf-8'}),url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download='budgetos-spending-'+dateKey(currentDate)+'.csv';document.body.appendChild(a);a.click();a.remove();URL.revokeObjectURL(url);
};
window.bosxPrintSpending=()=>{
 const rows=monthEntries().filter(e=>e.type==='expense').slice().sort((a,b)=>a.date.localeCompare(b.date));
 const w=window.open('','_blank');if(!w){toast('Allow pop-ups to print this report');return}
 const body=rows.map(e=>'<tr><td>'+esc(e.date)+'</td><td>'+esc(e.category)+'</td><td style="text-align:right">'+cash(e.amount)+'</td><td>'+esc(e.note||'')+'</td></tr>').join('');
 w.document.write('<!doctype html><html><head><meta name="viewport" content="width=device-width"><title>BudgetOS Spending Report</title><style>body{font:14px Arial;padding:24px;color:#17132d}table{width:100%;border-collapse:collapse;margin-top:20px}td,th{padding:9px;border-bottom:1px solid #ddd;text-align:left}th{background:#f1eaff}</style></head><body><h1>BudgetOS · Spending Report</h1><p>'+esc(fmtMonth())+'</p><h2>Total expenses: '+cash(rows.reduce((n,e)=>n+Number(e.amount||0),0))+'</h2><table><thead><tr><th>Date</th><th>Category</th><th>Amount</th><th>Note</th></tr></thead><tbody>'+body+'</tbody></table><script>window.onload=()=>window.print()<\/script></body></html>');w.document.close();
};

/* Loan detail, edit form and payment ledger. */
window.bosLoanDetail=id=>{
 const l=db.loans.find(x=>x.id===id);if(!l)return;l.paymentHistory=Array.isArray(l.paymentHistory)?l.paymentHistory:[];
 const count=Math.max(1,Number(l.total)||1),paid=Math.min(count,Number(l.paid)||0),closed=l.status==='closed'||paid>=count||Number(l.balance)<=0;
 const hist=l.paymentHistory.slice().reverse().map(p=>'<div class="bosx-row"><span>'+esc(p.date||'')+' · EMI payment</span><b>'+cash(p.amount)+'</b></div>').join('');
 showModal('Loan Details','<div class="row between"><div><b>'+esc(l.name)+'</b><div class="bosx-muted">'+esc(l.lender||'Lender not specified')+'</div></div><span class="bosx-pill">'+(closed?'Closed':'Active')+'</span></div><div class="bosx-grid"><div class="bosx-stat"><small>Outstanding</small><b>'+cash(l.balance)+'</b></div><div class="bosx-stat"><small>Monthly EMI</small><b>'+cash(l.emi)+'</b></div><div class="bosx-stat"><small>Installments</small><b>'+paid+' / '+count+'</b></div><div class="bosx-stat"><small>Interest rate</small><b>'+(Number(l.interestRate)||0)+'% p.a.</b></div></div><div class="bosx-row"><span>Original loan</span><b>'+cash(l.amount)+'</b></div><div class="bosx-row"><span>Start</span><b>'+esc(l.start||'—')+'</b></div><div class="bosx-row"><span>End</span><b>'+esc(l.end||'—')+'</b></div><div class="bosx-row"><span>Next due</span><b>'+esc(l.nextDueDate||'Not set')+'</b></div><h3 style="margin:14px 0 6px">Payment history</h3>'+(hist||'<p class="bosx-muted">No EMI payments recorded yet.</p>')+'<div class="bosx-actions"><button onclick="bosEditLoan(\''+esc(id)+'\')">Edit loan</button><button '+(closed?'disabled':'')+' onclick="payEmi(\''+esc(id)+'\')">Mark paid</button><button onclick="bosCloseLoan(\''+esc(id)+'\')">'+(closed?'Reopen':'Close loan')+'</button><button onclick="bosDeleteLoan(\''+esc(id)+'\')">Delete</button></div>');
};
window.openLoanModal=()=>window.bosLoanForm(null);
window.bosEditLoan=id=>{closeModal();window.bosLoanForm(id)};
window.bosLoanForm=id=>{
 const l=id?db.loans.find(x=>x.id===id):null;if(id&&!l)return;
 showModal(id?'Edit Loan / EMI':'Add Loan / EMI','<form onsubmit="bosSaveLoan(event,\''+(id||'')+'\')"><label>Loan name</label><input id="bosLoanName" required value="'+esc(l?.name||'')+'"><label>Lender (optional)</label><input id="bosLoanLender" value="'+esc(l?.lender||'')+'"><label>Original loan amount (₹)</label><input id="bosLoanAmount" type="number" min="0" step="0.01" required value="'+(Number(l?.amount)||'')+'"><label>Outstanding balance (₹)</label><input id="bosLoanBalance" type="number" min="0" step="0.01" required value="'+(Number(l?.balance)||'')+'"><label>Monthly EMI (₹)</label><input id="bosLoanEmi" type="number" min="0" step="0.01" required value="'+(Number(l?.emi)||'')+'"><label>Interest rate (% p.a.)</label><input id="bosLoanInterest" type="number" min="0" step="0.01" value="'+(Number(l?.interestRate)||0)+'"><label>Installments paid</label><input id="bosLoanPaid" type="number" min="0" value="'+(Number(l?.paid)||0)+'"><label>Total installments</label><input id="bosLoanTotal" type="number" min="1" value="'+(Number(l?.total)||12)+'"><label>Start date</label><input id="bosLoanStart" type="date" required value="'+esc(l?.start||'')+'"><label>Last EMI date</label><input id="bosLoanEnd" type="date" value="'+esc(l?.end||'')+'"><label>Next due date</label><input id="bosLoanDue" type="date" value="'+esc(l?.nextDueDate||'')+'"><div class="modalactions"><button class="primary">'+(id?'Save Changes':'Add Loan')+'</button></div></form>');
};
window.bosSaveLoan=(e,id)=>{
 e.preventDefault();const old=id?db.loans.find(x=>x.id===id):null;if(id&&!old)return;
 const item={id:id||('loan-'+Date.now()),name:$('bosLoanName').value.trim(),lender:$('bosLoanLender').value.trim(),amount:Number($('bosLoanAmount').value),balance:Number($('bosLoanBalance').value),emi:Number($('bosLoanEmi').value),interestRate:Number($('bosLoanInterest').value)||0,paid:Number($('bosLoanPaid').value)||0,total:Math.max(1,Number($('bosLoanTotal').value)||12),start:$('bosLoanStart').value,end:$('bosLoanEnd').value,nextDueDate:$('bosLoanDue').value,icon:old?.icon||'💳',paymentHistory:Array.isArray(old?.paymentHistory)?old.paymentHistory:[]};
 if(old)Object.assign(old,item);else db.loans.push(item);closeModal();saveData();window.renderLoans?.();toast(old?'Loan updated':'Loan added');
};
window.payEmi=id=>{
 const l=db.loans.find(x=>x.id===id);if(!l||Number(l.paid)>=Number(l.total)||Number(l.balance)<=0)return;
 const amount=Math.min(Number(l.emi)||0,Number(l.balance)||0);if(!confirm('Record one EMI payment of '+cash(amount)+'?'))return;
 l.paid=Math.min(Number(l.total)||1,(Number(l.paid)||0)+1);l.balance=Math.max(0,(Number(l.balance)||0)-amount);
 l.paymentHistory=Array.isArray(l.paymentHistory)?l.paymentHistory:[];l.paymentHistory.push({date:today(),amount,balanceAfter:l.balance});
 if(l.nextDueDate){const d=new Date(l.nextDueDate+'T12:00:00');if(!Number.isNaN(d.getTime())){d.setMonth(d.getMonth()+1);l.nextDueDate=d.toISOString().slice(0,10)}}
 saveData();window.renderLoans?.();toast('EMI payment recorded');
};
window.bosCloseLoan=id=>{const l=db.loans.find(x=>x.id===id);if(!l)return;if(l.status==='closed'){l.status='active'}else{l.status='closed';l.balance=0}closeModal();saveData();window.renderLoans?.();toast(l.status==='closed'?'Loan marked closed':'Loan reopened')};
window.bosDeleteLoan=id=>{if(!confirm('Delete this loan and its payment history?'))return;db.loans=db.loans.filter(x=>x.id!==id);closeModal();saveData();window.renderLoans?.();toast('Loan deleted')};
window.renderLoans=(targetId='loanCards')=>{
 const target=$(targetId);if(!target)return;
 target.innerHTML=db.loans.map(l=>{const total=Math.max(1,Number(l.total)||1),paid=Math.min(total,Number(l.paid)||0),pct=Math.round(paid/total*100),balance=Math.max(0,Number(l.balance)||0),closed=l.status==='closed'||paid>=total||balance<=0;
 return '<article class="emi-card"><div class="emi-head"><div class="ico">'+esc(l.icon||'💳')+'</div><div class="grow"><div class="emi-name">'+esc(l.name)+'</div><div class="emi-monthly">'+cash(l.emi)+' / month</div></div><div class="emi-circle" style="--progress:'+pct+'"><b>'+pct+'%</b></div></div><div class="emi-track"><i style="width:'+pct+'%"></i></div><div class="emi-meta"><span>'+(closed?'Closed':'Active')+' · '+paid+' of '+total+' paid</span><strong>'+cash(balance)+' left</strong></div><div class="bosx-actions"><button onclick="bosLoanDetail(\''+esc(l.id)+'\')">Details</button><button onclick="bosEditLoan(\''+esc(l.id)+'\')">Edit</button><button '+(closed?'disabled':'')+' onclick="payEmi(\''+esc(l.id)+'\')">Mark paid</button></div></article>';
 }).join('')||'<div class="card tiny">No loans yet. Add an EMI to start tracking.</div>';
};

/* Net worth: manage other assets and liabilities in the same shared totals. */
const net=$('networth');
if(net&&!$('bosxNetExtra')){
 const box=document.createElement('div');box.id='bosxNetExtra';box.innerHTML='<div class="section"><h2>Other Assets & Liabilities</h2><span class="tiny">Included in net worth</span></div><div class="bosx-actions"><button onclick="bosxToggleNet(\'assets\')">Assets</button><button onclick="bosxToggleNet(\'liabilities\')">Liabilities</button><button onclick="bosxNetForm(\'asset\')">＋ Add asset</button><button onclick="bosxNetForm(\'liability\')">＋ Add liability</button></div><div id="bosxNetAssets" class="bosx-net hidden"></div><div id="bosxNetLiabilities" class="bosx-net hidden"></div>';
 $('netPanelLoans')?.insertAdjacentElement('afterend',box);
}
window.bosxToggleNet=kind=>{const k=String(kind).startsWith('asset')?'asset':'liability';const p=$(k==='asset'?'bosxNetAssets':'bosxNetLiabilities');if(!p)return;p.classList.toggle('hidden');if(!p.classList.contains('hidden'))window.bosxRenderNet(k)};
window.bosxRenderNet=kind=>{
 const p=$(kind==='asset'?'bosxNetAssets':'bosxNetLiabilities');if(!p)return;const rows=kind==='asset'?db.assets.filter(x=>x.kind==='asset'):db.liabilities;
 p.innerHTML='<div class="row between"><b>'+(kind==='asset'?'Other assets':'Liabilities')+'</b><button class="secondary" onclick="bosxNetForm(\''+kind+'\')">＋ Add</button></div>'+(rows.map(x=>'<div class="bosx-netrow"><div class="grow"><b>'+esc(x.name||'Record')+'</b><div class="bosx-muted">'+(kind==='asset'?'Asset':'Liability')+'</div></div><b>'+cash(x.amount)+'</b><button class="bosx-mini" onclick="bosxNetForm(\''+kind+'\',\''+esc(x.id)+'\')">Edit</button><button class="bosx-mini" onclick="bosxDeleteNet(\''+kind+'\',\''+esc(x.id)+'\')">×</button></div>').join('')||'<p class="bosx-muted">No records added yet.</p>');
};
window.bosxNetForm=(kind,id)=>{
 const list=kind==='asset'?db.assets:db.liabilities,old=id?list.find(x=>x.id===id):null;
 if(id&&!old)return;
 showModal((id?'Edit ':'Add ')+(kind==='asset'?'Asset':'Liability'),'<form onsubmit="bosxSaveNet(event,\''+kind+'\',\''+(id||'')+'\')"><label>Name</label><input id="bosxNetName" required value="'+esc(old?.name||'')+'"><label>Current value (₹)</label><input id="bosxNetAmount" type="number" min="0" step="0.01" required value="'+(Number(old?.amount)||'')+'"><div class="modalactions"><button class="primary">Save</button></div></form>');
};
window.bosxSaveNet=(e,kind,id)=>{e.preventDefault();const list=kind==='asset'?db.assets:db.liabilities,old=id?list.find(x=>x.id===id):null,item={id:id||('nw-'+Date.now()),name:$('bosxNetName').value.trim(),amount:Number($('bosxNetAmount').value)};if(old)Object.assign(old,item);else list.push(kind==='asset'?{...item,kind:'asset'}:item);closeModal();saveData();window.bosxRenderNet(kind);toast('Net worth record saved')};
window.bosxDeleteNet=(kind,id)=>{if(!confirm('Delete this record?'))return;if(kind==='asset')db.assets=db.assets.filter(x=>x.id!==id);else db.liabilities=db.liabilities.filter(x=>x.id!==id);saveData();window.bosxRenderNet(kind)};
if(typeof originalRenderNetWorth==='function')window.renderNetWorth=function(){const r=originalRenderNetWorth.apply(this,arguments);['asset','liability'].forEach(k=>{const p=$(k==='asset'?'bosxNetAssets':'bosxNetLiabilities');if(p&&!p.classList.contains('hidden'))window.bosxRenderNet(k)});return r};

/* JARVIS quick prompts send immediately; local chat history is persisted without sending data off-device. */
if(typeof originalAskJarvis==='function')window.askJarvis=function(e){
 const log=$('chatLog'),before=log?.children.length||0;originalAskJarvis.apply(this,arguments);
 if(log&&log.children.length>=before+2){db.chatHistory=Array.isArray(db.chatHistory)?db.chatHistory:[];const nodes=[...log.children];db.chatHistory.push({question:nodes[nodes.length-2]?.textContent||'',answer:nodes[nodes.length-1]?.textContent||'',at:new Date().toISOString()});db.chatHistory=db.chatHistory.slice(-60);try{localStorage.setItem('budgetos-local-v1',JSON.stringify(db))}catch(_){}}
};
$('bosRefJarvisQuick')?.addEventListener('click',e=>{const b=e.target.closest('[data-jarvis-prompt]');if(!b)return;setTimeout(()=>{const input=$('jarvisInput');if(input&&input.value.trim())window.askJarvis({preventDefault(){}})},0)});
const log=$('chatLog');if(log&&Array.isArray(db.chatHistory)&&db.chatHistory.length&&log.children.length<=1)db.chatHistory.slice(-20).forEach(x=>{const u=document.createElement('div');u.className='bubble user';u.textContent=x.question||'';log.appendChild(u);const a=document.createElement('div');a.className='bubble';a.textContent=x.answer||'';log.appendChild(a)});

/* Glass presentation preset. */
const modes=document.querySelector('.theme-mode-grid');
if(modes&&!$('bosxGlassChoice')){const b=document.createElement('button');b.id='bosxGlassChoice';b.type='button';b.className='themechoice';b.innerHTML='<div class="swatch" style="background:linear-gradient(145deg,#211239,#090414)"></div>Glass Mode';b.onclick=()=>{db.settings=db.settings||{};db.settings.glassMode=!db.settings.glassMode;document.body.classList.toggle('bosx-glass-mode',!!db.settings.glassMode);try{localStorage.setItem('budgetos-local-v1',JSON.stringify(db))}catch(_){}b.classList.toggle('active',!!db.settings.glassMode);toast(db.settings.glassMode?'Glass Mode enabled':'Glass Mode disabled')};modes.appendChild(b)}
if(db.settings?.glassMode)document.body.classList.add('bosx-glass-mode');
})();