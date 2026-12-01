/* BudgetOS iOS feature migration pack — adapted from the Android APK web feature set.
   Keeps the iOS screen system and local-first storage; Android-native-only APIs are guarded. */
(()=>{
'use strict';
const $=id=>document.getElementById(id);
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const uid2=()=>('ios-'+Date.now().toString(36)+'-'+Math.random().toString(36).slice(2,8));
const today=()=>new Date().toISOString().slice(0,10);
const money2=n=>'₹'+(Number(n)||0).toLocaleString('en-IN',{maximumFractionDigits:0});
const ensure=()=>{
 db.goals=Array.isArray(db.goals)?db.goals:[];
 db.recurringPayments=Array.isArray(db.recurringPayments)?db.recurringPayments:[];
 db.paymentCards=Array.isArray(db.paymentCards)?db.paymentCards:[];
 db.bankAccounts=Array.isArray(db.bankAccounts)?db.bankAccounts:[];
 db.chatHistory=Array.isArray(db.chatHistory)?db.chatHistory:[];
 db.jarvisMemory=Array.isArray(db.jarvisMemory)?db.jarvisMemory:[];
 db.onboarding=db.onboarding&&typeof db.onboarding==='object'?db.onboarding:{completed:!!db.profile?.onboardingCompleted};
};
ensure();
const style=document.createElement('style');
style.textContent=`
.bosx-backdrop{position:fixed;inset:0;z-index:100;background:#080514f2;display:none;align-items:flex-end;justify-content:center;padding:12px}
.bosx-backdrop.open{display:flex}.bosx-sheet{width:min(540px,100%);max-height:92dvh;overflow:auto;border:1px solid #6d3997;border-radius:25px;background:linear-gradient(145deg,#211438,#111020 80%);padding:20px;box-shadow:0 20px 80px #000b}
.bosx-progress{height:5px;border-radius:8px;background:#393047;margin:12px 0 20px;overflow:hidden}.bosx-progress i{display:block;height:100%;background:linear-gradient(90deg,#9220ff,#e047ff);transition:width .2s}
.bosx-field{display:block;width:100%;padding:13px;border:1px solid #48365f;border-radius:12px;background:#0e0c1c;color:#fff;margin:7px 0 13px}
.bosx-chiprow{display:flex;flex-wrap:wrap;gap:7px}.bosx-chip{border:1px solid #57406f;background:#201833;color:#e8d8ff;padding:9px 12px;border-radius:22px;font-size:11px}
.bosx-chip.selected{background:#7625b4;border-color:#df9aff}.bosx-budget-list{display:grid;gap:7px;margin-top:14px}.bosx-budget-item{display:flex!important;align-items:center;justify-content:space-between;gap:10px;margin:0!important;padding:9px 10px;border:1px solid #403253;border-radius:12px;background:#171326;color:#eee!important;font-size:11px!important}.bosx-budget-input{display:flex;align-items:center;gap:5px;width:48%;min-width:120px;padding:0 8px;border:1px solid #49365f;border-radius:9px;background:#0e0c1c}.bosx-budget-input b{color:#cda5f4}.bosx-budget-input input{width:100%;min-width:0;border:0;background:transparent;color:#fff;padding:9px 0;font-size:12px;outline:none}.bosx-row{display:flex;align-items:center;gap:9px;padding:11px 0;border-bottom:1px solid #ffffff13}.bosx-row:last-child{border:0}
.bosx-stat{display:grid;grid-template-columns:1fr 1fr;gap:8px}.bosx-stat .card{margin:0}
`;
document.head.appendChild(style);
/* Keep every screen's last row clear of the fixed bottom dock on iPhone. */
const dockFix=document.createElement('style');dockFix.textContent='body{padding-bottom:calc(124px + env(safe-area-inset-bottom))!important}.app{padding-bottom:calc(132px + env(safe-area-inset-bottom))!important}.screen{scroll-margin-bottom:132px}.bottom{padding-bottom:calc(12px + env(safe-area-inset-bottom));z-index:20}';document.head.appendChild(dockFix);
const more=document.getElementById('more');
if(more&&!document.getElementById('bosxTools')){
 const host=document.createElement('div');host.id='bosxTools';
 host.innerHTML=`
 <div class="section"><h2>Android feature migration</h2></div>
 <button class="menurow" style="width:100%;text-align:left" onclick="bosxOpen('goals')"><span class="ico">🎯</span><span class="grow">Savings Goals</span>›</button>
 <button class="menurow" style="width:100%;text-align:left" onclick="bosxOpen('recurring')"><span class="ico">🗓</span><span class="grow">Recurring Payments & Calendar</span>›</button>
 <button class="menurow" style="width:100%;text-align:left" onclick="bosxOpen('cards')"><span class="ico">💳</span><span class="grow">Payment Cards</span>›</button>
 <button class="menurow" style="width:100%;text-align:left" onclick="bosxExportCSV()"><span class="ico">⇩</span><span class="grow">Export Transactions CSV</span>›</button>
 <button class="menurow" style="width:100%;text-align:left" onclick="bosxImportAndroid()"><span class="ico">⤒</span><span class="grow">Import Android Full Backup</span>›</button>
 <button class="menurow" style="width:100%;text-align:left" onclick="bosxOpen('coach')"><span class="ico">✧</span><span class="grow">Budget Coach & Monthly Report</span>›</button>
 <div id="bosxPanel" class="card hidden" style="margin-top:10px"></div>`;
 more.appendChild(host);
}
const overlay=document.createElement('div');overlay.className='bosx-backdrop';overlay.id='bosxOnboarding';
overlay.innerHTML='<div class="bosx-sheet" role="dialog" aria-modal="true" aria-label="BudgetOS setup"><div class="eyebrow">BUDGETOS · FIRST-TIME SETUP</div><div class="row between"><h2 id="bosxTitle">Let’s set up your budget</h2><span class="tiny" id="bosxStep">1 / 4</span></div><div class="bosx-progress"><i id="bosxProgress" style="width:25%"></i></div><div id="bosxBody"></div><div class="row" style="margin-top:15px"><button class="secondary" id="bosxBack" style="flex:1">Back</button><button class="primary" id="bosxNext" style="flex:2">Continue</button></div><button class="link" id="bosxSkip" style="width:100%;margin-top:8px">Set up later</button></div>';
document.body.appendChild(overlay);
let step=0,setup={name:'',income:'',priority:'debt',categories:['Housing','Food & Groceries','Transport','Bills & Utilities','Personal','Savings'],categoryBudgets:{}};
const steps=[
 ()=>'<p class="sub">Create your local profile. Nothing is uploaded to a server.</p><label class="tiny">What should we call you?</label><input class="bosx-field" id="bosxName" autocomplete="name" placeholder="Your name" value="'+esc(setup.name)+'">',
 ()=>'<p class="sub">Set your regular take-home monthly income.</p><label class="tiny">Monthly income (₹)</label><input class="bosx-field" id="bosxIncome" type="number" min="0" inputmode="decimal" placeholder="Enter amount" value="'+esc(setup.income)+'">',
 ()=>'<p class="sub">Select the categories you need, then enter a monthly budget amount for each one.</p><div class="bosx-chiprow">'+['Housing','Food & Groceries','Transport','Bills & Utilities','Subscriptions','Health','Personal','Education','Savings','Debt / EMI'].map(x=>'<button type="button" class="bosx-chip '+(setup.categories.includes(x)?'selected':'')+'" data-bosx-cat="'+esc(x)+'">'+esc(x)+'</button>').join('')+'</div><div class="bosx-budget-list">'+setup.categories.map(x=>'<label class="bosx-budget-item"><span>'+esc(x)+'</span><span class="bosx-budget-input"><b>₹</b><input type="number" min="0" inputmode="decimal" data-bosx-budget="'+esc(x)+'" placeholder="Monthly value" value="'+esc(setup.categoryBudgets[x]??'')+'"></span></label>').join('')+'</div>',
 ()=>'<p class="sub">What should your BudgetOS coach prioritize?</p><div class="bosx-chiprow">'+[['debt','Debt first'],['balance','Balanced budget'],['savings','Build savings'],['goals','Reach a goal']].map(([v,n])=>'<button type="button" class="bosx-chip '+(setup.priority===v?'selected':'')+'" data-bosx-priority="'+v+'">'+n+'</button>').join('')+'</div><p class="tiny" style="margin-top:14px">You can change your categories and priorities anytime in the app.</p>'
];
function drawStep(){
 $('bosxTitle').textContent=['Your profile','Monthly income','Choose your categories','Set your priority'][step];
 $('bosxStep').textContent=(step+1)+' / 4';$('bosxProgress').style.width=((step+1)*25)+'%';
 $('bosxBody').innerHTML=steps[step]();
 $('bosxBack').style.visibility=step===0?'hidden':'visible';$('bosxNext').textContent=step===3?'Finish setup':'Continue';
 document.querySelectorAll('[data-bosx-cat]').forEach(b=>b.onclick=()=>{const x=b.dataset.bosxCat;setup.categories=setup.categories.includes(x)?setup.categories.filter(v=>v!==x):setup.categories.concat(x);drawStep()});
 document.querySelectorAll('[data-bosx-budget]').forEach(input=>input.oninput=()=>{setup.categoryBudgets[input.dataset.bosxBudget]=input.value});
 document.querySelectorAll('[data-bosx-priority]').forEach(b=>b.onclick=()=>{setup.priority=b.dataset.bosxPriority;document.querySelectorAll('[data-bosx-priority]').forEach(x=>x.classList.toggle('selected',x===b))});
}
function startOnboarding(force=false){
 ensure();if(!force&&db.onboarding.completed)return;
 step=0;setup.name=db.profile?.name||'';setup.income=String(db.income||'');setup.categories=['Housing','Food & Groceries','Transport','Bills & Utilities','Personal','Savings'];setup.categoryBudgets={};(db.categories||[]).forEach(c=>{if(setup.categories.includes(c.name))setup.categoryBudgets[c.name]=String(c.budget||'')});drawStep();overlay.classList.add('open');
}
$('bosxBack').onclick=()=>{if(step>0){step--;drawStep()}};
$('bosxNext').onclick=()=>{
 if(step===0){setup.name=$('bosxName').value.trim();if(!setup.name){$('bosxName').focus();return toast('Please enter your name')}}
 if(step===1){setup.income=$('bosxIncome').value;if(!setup.income||Number(setup.income)<0)return toast('Enter a valid monthly income')}
 if(step===2){document.querySelectorAll('[data-bosx-budget]').forEach(input=>setup.categoryBudgets[input.dataset.bosxBudget]=input.value)}
 if(step<3){step++;drawStep();return}
 const old=db.categories||[];const iconMap={'Housing':'🏠','Food & Groceries':'🛒','Transport':'🚗','Bills & Utilities':'💡','Subscriptions':'🎧','Health':'🩺','Personal':'👤','Education':'📚','Savings':'💰','Debt / EMI':'💳'};
 db.profile={...(db.profile||{}),name:setup.name,onboardingCompleted:true};
 db.income=Number(setup.income)||0;
 db.categories=setup.categories.map((name,i)=>({id:uid2(),name,kind:name==='Savings'?'saving':'expense',budget:Number(setup.categoryBudgets[name]??old.find(c=>c.name===name)?.budget??0)||0,icon:iconMap[name]||'•',group:name==='Savings'?'saving':name==='Debt / EMI'?'fixed':'living'}));
 db.onboarding={completed:true,priority:setup.priority,completedAt:new Date().toISOString()};
 saveData();overlay.classList.remove('open');toast('Your BudgetOS setup is complete');
};
$('bosxSkip').onclick=()=>{db.onboarding={completed:true,skipped:true};db.profile={...(db.profile||{}),onboardingCompleted:true};saveData();overlay.classList.remove('open');toast('You can complete your profile in Settings')};
window.bosxStartSetup=()=>startOnboarding(true);
function fullAndroidBackup(raw){return !!raw&&typeof raw==='object'&&raw.months&&typeof raw.months==='object'&&!Array.isArray(raw.months)&&Object.keys(raw.months).length>0}
function convertAndroidBackup(raw){
 if(!fullAndroidBackup(raw))throw Error('This is not a full Android BudgetOS backup (months data is missing).');
 const monthKeys=Object.keys(raw.months).filter(k=>/^\d{4}-\d{2}$/.test(k)).sort();
 if(!monthKeys.length)throw Error('No valid monthly records found.');
 const latest=raw.months[monthKeys[monthKeys.length-1]]||{};
 const allCats=new Map(),entries=[];
 monthKeys.forEach(k=>{
  const m=raw.months[k]||{},cats=Array.isArray(m.categories)?m.categories:[];
  cats.forEach(c=>{const id=String(c.id||c.name||uid2());allCats.set(id,{id,name:String(c.name||'Category'),kind:c.type==='saving'?'saving':'expense',budget:Number(c.budget)||0,icon:c.icon||'•',group:c.type==='saving'?'saving':'living'})});
  (m.transactions||[]).forEach(t=>{
   const cat=cats.find(c=>String(c.id)===String(t.categoryId))||cats.find(c=>c.name===t.category);
   entries.push({id:String(t.id||uid2()),type:t.kind==='income'?'income':(cat?.type==='saving'?'saving':'expense'),amount:Number(t.amount)||0,category:cat?.name||t.category||'Uncategorised',date:/^\d{4}-\d{2}-\d{2}$/.test(t.date||'')?t.date:k+'-01',note:t.note||'',paymentMethod:t.paymentMethod||'upi',source:'android-migration'});
  });
 });
 const categories=[...allCats.values()];
 const loans=(raw.netWorthLoans||[]).map(l=>({id:String(l.id||uid2()),name:l.name||'Loan',amount:Number(l.borrowedAmount)||0,balance:Number(l.currentOutstandingPrincipal??l.borrowedAmount)||0,emi:Number(l.emiAmount)||0,paid:Number(l.paidInstallments)||0,total:Math.max(1,Number(l.paidInstallments||0)+12),start:l.loanDate||today(),end:l.lastEmiDate||'',icon:'💳',interestRate:Number(l.interestRate)||0,lender:l.lender||''}));
 const assets=(raw.bankAccounts||[]).map(a=>({id:String(a.id||uid2()),name:a.name||'Bank account',accountName:a.name||'Bank account',institution:a.bank||'',accountType:'Bank account',amount:Number(a.opening||0)+Number(a.adjustments||0)+(a.transactions||[]).reduce((n,t)=>n+(t.kind==='credit'?1:-1)*(Number(t.amount)||0),0),kind:'account'}));
 (raw.otherAssets||[]).forEach(a=>assets.push({...a,id:String(a.id||uid2()),kind:'asset'}));
 const liabilities=(raw.otherLiabilities||[]).map(x=>({id:String(x.id||uid2()),name:x.name||'Liability',amount:Number(x.amount)||0}));
 const goalMap=new Map();monthKeys.forEach(k=>(raw.months[k]?.goals||[]).forEach(g=>goalMap.set(String(g.id||g.name),{id:String(g.id||uid2()),name:g.name||'Savings goal',target:Number(g.target)||0,saved:Number(g.saved)||0})));
 const current=raw.months[monthKeys[monthKeys.length-1]]||{};
 db={...db,income:Number(current.income??raw.defaultIncome)||0,categories:categories.length?categories:db.categories,entries,loans,assets,liabilities,
  goals:[...goalMap.values()],paymentCards:Array.isArray(raw.paymentCards)?raw.paymentCards.map(c=>{const z={...c};['number','pan','fullNumber','cardNumber','primaryAccountNumber','cvv','cvc','securityCode','pin'].forEach(k=>delete z[k]);return z}):[],
  recurringPayments:Array.isArray(raw.recurringPayments)?raw.recurringPayments:[],bankAccounts:Array.isArray(raw.bankAccounts)?raw.bankAccounts:[],
  chatHistory:Array.isArray(raw.chatHistory)?raw.chatHistory:[],researchMemory:Array.isArray(raw.researchMemory)?raw.researchMemory:[],
  androidDefaultIncome:Number(raw.defaultIncome)||0,planDrafts:raw.planDrafts||{},widgetPrefs:raw.widgetPrefs||{},jarvisBudgetMemory:raw.jarvisBudgetMemory||{},budgetHistory:raw.budgetHistory||[],budgetBrainFeedback:raw.budgetBrainFeedback||[],jarvisSession:raw.jarvisSession||null,jarvisProfile:raw.jarvisProfile||{},dashboardWidgetOrder:raw.dashboardWidgetOrder||[],
  profile:{...(db.profile||{}),name:raw.jarvisProfile?.preferredName||db.profile?.name||'',onboardingCompleted:true},
  onboarding:{completed:true,importedAndroidBackup:true,importedAt:new Date().toISOString()}};
 saveData();toast('Android backup imported · '+monthKeys.length+' months · '+entries.length+' transactions');
}
window.bosxImportAndroid=()=>{
 const input=document.createElement('input');input.type='file';input.accept='application/json,.json';
 input.onchange=()=>{const file=input.files?.[0];if(!file)return;const r=new FileReader();r.onload=()=>{try{const raw=JSON.parse(r.result);if(!confirm('Import this Android backup? Current iOS data will be replaced. Export a backup first if needed.'))return;convertAndroidBackup(raw)}catch(e){toast('Import failed: '+(e.message||'Invalid backup'))}};r.readAsText(file)};input.click();
};
window.bosxOpen=(section)=>{
 const p=$('bosxPanel');if(!p)return;p.classList.remove('hidden');
 if(section==='goals'){
  const rows=db.goals.map(g=>{const pct=g.target?Math.min(100,Number(g.saved)/Number(g.target)*100):0;return '<div class="bosx-row"><div class="grow"><b>'+esc(g.name)+'</b><div class="tiny">Saved '+money2(g.saved)+' of '+money2(g.target)+'</div><div class="progress"><i style="width:'+pct+'%"></i></div></div><button class="secondary" onclick="bosxEditGoal(\''+esc(g.id)+'\')">Edit</button></div>'}).join('');
  p.innerHTML='<div class="row between"><h2>Savings Goals</h2><button class="secondary" onclick="bosxAddGoal()">＋ Add</button></div>'+ (rows||'<p class="tiny">No goals yet. Create a savings goal to track progress.</p>');
 }else if(section==='recurring'){
  const rows=db.recurringPayments.map(x=>'<div class="bosx-row"><div class="grow"><b>'+esc(x.name)+'</b><div class="tiny">'+money2(x.amount)+' · due day '+esc(x.day||1)+' · '+(x.active===false?'Paused':'Active')+'</div></div><button class="secondary" onclick="bosxToggleRecurring(\''+esc(x.id)+'\')">'+(x.active===false?'Resume':'Pause')+'</button></div>').join('');
  p.innerHTML='<div class="row between"><h2>Recurring Payments</h2><button class="secondary" onclick="bosxAddRecurring()">＋ Add</button></div>'+ (rows||'<p class="tiny">No recurring rules yet.</p>')+'<p class="tiny">iOS web notifications depend on browser permission and may not run reliably while the app is closed.</p>';
 }else if(section==='cards'){
  const rows=db.paymentCards.map(c=>'<div class="bosx-row"><div class="grow"><b>'+esc(c.name)+'</b><div class="tiny">'+esc(c.issuer||'')+' · •••• '+esc(c.last4||'----')+' · '+money2(c.used)+' / '+money2(c.limit)+'</div></div><button class="secondary" onclick="bosxDeleteCard(\''+esc(c.id)+'\')">Remove</button></div>').join('');
  p.innerHTML='<div class="row between"><h2>Payment Cards</h2><button class="secondary" onclick="bosxAddCard()">＋ Add</button></div>'+ (rows||'<p class="tiny">No payment cards saved.</p>')+'<p class="tiny">For safety, only save the card nickname and last four digits. Never store a full number, CVV or PIN.</p>';
 }else if(section==='coach'){
  const totalSpent=spent(),largest=[...db.categories].map(c=>({name:c.name,amount:monthEntries().filter(e=>e.category===c.name&&e.type==='expense').reduce((n,e)=>n+Number(e.amount||0),0)})).sort((a,b)=>b.amount-a.amount)[0];
  const fixed=db.categories.filter(c=>c.group==='fixed').reduce((n,c)=>n+Number(c.budget||0),0);
  p.innerHTML='<h2>Budget Coach</h2><div class="bosx-stat" style="margin-top:12px"><div class="card"><small class="tiny">Monthly income</small><h2>'+money2(db.income)+'</h2></div><div class="card"><small class="tiny">Recorded spending</small><h2>'+money2(totalSpent)+'</h2></div><div class="card"><small class="tiny">Fixed category plan</small><h2>'+money2(fixed)+'</h2></div><div class="card"><small class="tiny">Top category</small><h2>'+esc(largest?.name||'—')+'</h2></div></div><p class="tiny" style="margin-top:12px">This local report uses the transactions and budgets stored on this device. It does not invent missing records.</p><button class="secondary" style="width:100%" onclick="bosxMonthlyReport()">Generate monthly report</button>';
 }
};
window.bosxAddGoal=()=>showModal('Add Savings Goal','<form onsubmit="bosxSaveGoal(event)"><label>Goal name</label><input id="bxGoalName" required><label>Target amount (₹)</label><input id="bxGoalTarget" type="number" min="1" required><label>Already saved (₹)</label><input id="bxGoalSaved" type="number" min="0" value="0"><div class="modalactions"><button class="primary">Save Goal</button></div></form>');
window.bosxSaveGoal=e=>{e.preventDefault();db.goals.push({id:uid2(),name:$('bxGoalName').value.trim(),target:Number($('bxGoalTarget').value),saved:Number($('bxGoalSaved').value)||0});saveData();closeModal();bosxOpen('goals')};
window.bosxEditGoal=id=>{const g=db.goals.find(x=>x.id===id);if(!g)return;showModal('Edit Savings Goal','<form onsubmit="bosxUpdateGoal(event,\''+esc(id)+'\')"><label>Goal name</label><input id="bxGoalName" value="'+esc(g.name)+'" required><label>Target (₹)</label><input id="bxGoalTarget" type="number" min="1" value="'+Number(g.target)+'" required><label>Saved (₹)</label><input id="bxGoalSaved" type="number" min="0" value="'+Number(g.saved)+'"><div class="modalactions"><button class="primary">Update</button><button type="button" class="secondary" onclick="bosxRemoveGoal(\''+esc(id)+'\')">Delete</button></div></form>')};
window.bosxUpdateGoal=(e,id)=>{e.preventDefault();const g=db.goals.find(x=>x.id===id);if(!g)return;Object.assign(g,{name:$('bxGoalName').value.trim(),target:Number($('bxGoalTarget').value),saved:Number($('bxGoalSaved').value)||0});saveData();closeModal();bosxOpen('goals')};
window.bosxRemoveGoal=id=>{db.goals=db.goals.filter(g=>g.id!==id);saveData();closeModal();bosxOpen('goals')};
window.bosxAddRecurring=()=>showModal('Add Recurring Payment','<form onsubmit="bosxSaveRecurring(event)"><label>Payment name</label><input id="bxRecName" required placeholder="Rent, subscription, EMI"><label>Amount (₹)</label><input id="bxRecAmount" type="number" min="1" required><label>Due day of month</label><input id="bxRecDay" type="number" min="1" max="31" value="5" required><label>Frequency</label><select id="bxRecFreq"><option>monthly</option><option>weekly</option><option>yearly</option></select><div class="modalactions"><button class="primary">Save Payment</button></div></form>');
window.bosxSaveRecurring=e=>{e.preventDefault();db.recurringPayments.push({id:uid2(),name:$('bxRecName').value.trim(),amount:Number($('bxRecAmount').value),day:Number($('bxRecDay').value),frequency:$('bxRecFreq').value,active:true,createdAt:new Date().toISOString()});saveData();closeModal();bosxOpen('recurring')};
window.bosxToggleRecurring=id=>{const x=db.recurringPayments.find(x=>x.id===id);if(x)x.active=x.active===false;saveData();bosxOpen('recurring')};
window.bosxAddCard=()=>showModal('Add Payment Card','<form onsubmit="bosxSaveCard(event)"><label>Card name</label><input id="bxCardName" required placeholder="Everyday card"><label>Issuer</label><input id="bxCardIssuer"><label>Card type</label><select id="bxCardType"><option>Debit</option><option>Credit</option><option>RuPay</option><option>Visa</option><option>Mastercard</option></select><label>Last four digits only</label><input id="bxCardLast4" inputmode="numeric" maxlength="4" pattern="[0-9]{0,4}"><label>Limit (₹)</label><input id="bxCardLimit" type="number" min="0" value="0"><label>Tracked use (₹)</label><input id="bxCardUsed" type="number" min="0" value="0"><div class="modalactions"><button class="primary">Save Card</button></div></form>');
window.bosxSaveCard=e=>{e.preventDefault();db.paymentCards.push({id:uid2(),name:$('bxCardName').value,issuer:$('bxCardIssuer').value,network:$('bxCardType').value,last4:$('bxCardLast4').value.replace(/\D/g,'').slice(-4),limit:Number($('bxCardLimit').value)||0,used:Number($('bxCardUsed').value)||0});saveData();closeModal();bosxOpen('cards')};
window.bosxDeleteCard=id=>{db.paymentCards=db.paymentCards.filter(c=>c.id!==id);saveData();bosxOpen('cards')};
window.bosxExportCSV=()=>{
 const rows=[['Date','Type','Category','Amount','Note','Payment method'],...db.entries.map(x=>[x.date,x.type,x.category,x.amount,x.note||'',x.paymentMethod||''])];
 const csv=rows.map(r=>r.map(v=>'"'+String(v??'').replace(/"/g,'""')+'"').join(',')).join('\r\n');
 const blob=new Blob([csv],{type:'text/csv;charset=utf-8'}),url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download='budgetos-transactions.csv';a.click();URL.revokeObjectURL(url);
};
window.bosxMonthlyReport=()=>{
 const rows=monthEntries(),inc=income(),out=rows.filter(x=>x.type==='expense').reduce((n,x)=>n+Number(x.amount||0),0),save=rows.filter(x=>x.type==='saving').reduce((n,x)=>n+Number(x.amount||0),0);
 showModal('Monthly Financial Report','<p class="tiny">'+esc(fmtMonth())+'</p><div class="bosx-stat"><div class="card"><small class="tiny">Income</small><h2>'+money2(inc)+'</h2></div><div class="card"><small class="tiny">Expenses</small><h2>'+money2(out)+'</h2></div><div class="card"><small class="tiny">Savings recorded</small><h2>'+money2(save)+'</h2></div><div class="card"><small class="tiny">Net cash flow</small><h2>'+money2(inc-out)+'</h2></div></div><p class="tiny">Based only on records available for this month.</p><div class="modalactions"><button class="primary" onclick="closeModal()">Close</button></div>');
};
/* Versioned JSON backup + planning import/export. */
 const BACKUP_APP='BudgetOS';
 const BACKUP_VERSION=1;
 function downloadJSON(payload,filename){
  const blob=new Blob([JSON.stringify(payload,null,2)],{type:'application/json;charset=utf-8'});
  const url=URL.createObjectURL(blob),a=document.createElement('a');
  a.href=url;a.download=filename;a.style.display='none';document.body.appendChild(a);
  a.click();setTimeout(()=>{a.remove();URL.revokeObjectURL(url)},1200);
 }
 function exportFullBackup(){
  const payload={app:BACKUP_APP,format:'budgetos-full-app',formatVersion:BACKUP_VERSION,exportedAt:new Date().toISOString(),data:db};
  downloadJSON(payload,'BudgetOS-Full-Backup.json');toast('Full app backup exported');
 }
 function exportPlanningJSON(){
  const payload={app:BACKUP_APP,format:'budgetos-planning',formatVersion:BACKUP_VERSION,exportedAt:new Date().toISOString(),
   data:{monthlyIncome:Number(db.income)||0,categories:(db.categories||[]).map(c=>({id:String(c.id||''),name:String(c.name||''),icon:c.icon||'•',budget:Number(c.budget)||0,kind:c.kind||c.type||'expense',group:c.group||'living'}))}};
  downloadJSON(payload,'BudgetOS-Budget-Planning.json');toast('Budget planning JSON exported');
 }
 function applyPlanningJSON(data){
  if(!data||!Array.isArray(data.categories)||!Number.isFinite(Number(data.monthlyIncome)))throw Error('Planning JSON must include monthlyIncome and a categories array.');
  const current=db.categories||[],byId=new Map(current.map(c=>[String(c.id),c])),byName=new Map(current.map(c=>[String(c.name).toLowerCase(),c]));
  const next=data.categories.map((c,i)=>{
   if(!c||!String(c.name||'').trim())throw Error('A category is missing its name.');
   const old=(c.id&&byId.get(String(c.id)))||byName.get(String(c.name).toLowerCase());
   return {...(old||{}),id:String(c.id||old?.id||uid2()),name:String(c.name).trim(),icon:c.icon||old?.icon||'•',
    budget:Math.max(0,Number(c.budget)||0),kind:c.kind||old?.kind||'expense',group:c.group||old?.group||'living',
    spent:Number(old?.spent)||0};
  });
  db={...db,income:Math.max(0,Number(data.monthlyIncome)||0),categories:next};
  saveData();toast('Planning imported · Existing transactions and loans were kept');
 }
 function decodeAndImportBackup(raw){
  if(fullAndroidBackup(raw)){convertAndroidBackup(raw);return}
  if(raw&&raw.app===BACKUP_APP&&raw.format==='budgetos-planning'){
   if(Number(raw.formatVersion)!==BACKUP_VERSION)throw Error('This planning file version is not supported.');
   applyPlanningJSON(raw.data);return;
  }
  let full=raw&&raw.app===BACKUP_APP&&raw.format==='budgetos-full-app'?raw.data:raw;
  if(raw&&raw.app===BACKUP_APP&&raw.format==='budgetos-full-app'&&Number(raw.formatVersion)!==BACKUP_VERSION)throw Error('This backup version is not supported.');
  if(!full||!Array.isArray(full.categories)||!Array.isArray(full.entries))throw Error('This is not a supported BudgetOS JSON file.');
  if(!confirm('Restore the full BudgetOS backup? This replaces the current local data on this iPhone. Export a backup first if needed.'))return;
  db=normalizeData(full);ensure();saveData();toast('Full backup restored');
 }
 window.exportBackup=exportFullBackup;
 window.exportData=exportFullBackup;
 window.bosxExportPlanningJSON=exportPlanningJSON;
 window.importBackup=function(e){
  const input=e?.target||e,file=input?.files?.[0];if(!file)return;
  if(!/\.json$/i.test(file.name||'')&&file.type&&file.type!=='application/json'&&!file.type.endsWith('+json')){toast('Please choose a .json backup file');input.value='';return}
  const reader=new FileReader();
  reader.onload=()=>{try{const raw=JSON.parse(String(reader.result||''));decodeAndImportBackup(raw)}catch(err){toast('Import failed: '+(err?.message||'Invalid JSON file'))}finally{input.value=''}};
  reader.onerror=()=>{toast('Could not read this file. Try saving it to Files and selecting it again.');input.value=''};
  reader.readAsText(file);
 };
 const priorOpenSettingsPanel=window.openSettingsPanel;
 window.openSettingsPanel=function(name){
  if(name!=='Backup & Restore'&&name!=='Manage Data'){return priorOpenSettingsPanel(name)}
  const panel=$('settingsPanel');if(!panel)return;
  panel.classList.remove('hidden');
  panel.innerHTML='<div class="row between"><b>Backup & Restore</b><button class="link" onclick="$(\'settingsPanel\').classList.add(\'hidden\')">Close</button></div>'+
   '<p class="tiny">Full backup restores all local app data. Planning JSON updates monthly income and category budgets while keeping transactions, loans and assets unchanged.</p>'+
   '<button class="menurow" style="width:100%;text-align:left" onclick="exportBackup()">⇩ Export Full App Backup</button>'+
   '<button class="menurow" style="width:100%;text-align:left" onclick="bosxExportPlanningJSON()">⇩ Export Budget Planning JSON</button>'+
   '<label class="tiny" for="budgetosJsonImport">Import a JSON file</label>'+
   '<input class="bosx-field" type="file" id="budgetosJsonImport" accept=".json,application/json,application/*+json" onchange="importBackup(event)">'+
   '<p class="tiny">Supported: BudgetOS full backup, BudgetOS planning JSON, legacy iOS JSON and Android full backup.</p>'+
   '<button class="menurow danger" style="width:100%;text-align:left" onclick="clearData()">Clear all local data</button>';
 };
 const oldJarvis=window.jarvisReply;
window.jarvisReply=function(q){
 const text=String(q||'').trim(),low=text.toLowerCase();
 if(/^remember\s+/i.test(text)){db.jarvisMemory.push({text:text.replace(/^remember\s+/i,''),date:new Date().toISOString()});db.jarvisMemory=db.jarvisMemory.slice(-50);saveData();return 'Saved that note in local JARVIS memory on this device.'}
 if(/show.*goal|savings goal/.test(low))return 'You have '+db.goals.length+' savings goals. Open More → Savings Goals to review them.';
 if(/recurring|fixed payment|upcoming bill/.test(low))return 'You have '+db.recurringPayments.filter(x=>x.active!==false).length+' active recurring payment rules. Open More → Recurring Payments to manage them.';
 if(/card|credit card|debit card/.test(low))return 'You have '+db.paymentCards.length+' saved card references. Only last-four digits are stored.';
 if(/report|monthly summary/.test(low))return 'This month: income '+money2(income())+', expenses '+money2(spent())+', savings '+money2(saved())+'.';
 if(/export.*csv/.test(low)){bosxExportCSV();return 'I started exporting your transaction CSV.'}
 return oldJarvis?oldJarvis(q):'I can summarize your BudgetOS records and help with goals, recurring payments, cards and monthly reports.';
};

/* First-run account gate and vertically centered onboarding for iOS. */
const authStyle=document.createElement('style');
authStyle.textContent=`
.bosx-backdrop{align-items:center!important;justify-content:center!important;overflow-y:auto!important;padding:calc(18px + env(safe-area-inset-top)) 14px calc(18px + env(safe-area-inset-bottom))!important}
.bosx-sheet{width:min(520px,100%)!important;max-height:calc(100dvh - 42px - env(safe-area-inset-top) - env(safe-area-inset-bottom))!important;margin:auto!important;display:flex!important;flex-direction:column;justify-content:center;overflow-y:auto!important}
.bosx-sheet>.eyebrow,.bosx-sheet>#bosxTitle,.bosx-sheet #bosxBody>p,.bosx-sheet #bosxBody>label{text-align:center}
.bosx-sheet #bosxBody .bosx-chiprow{justify-content:center}
.bosx-sheet #bosxBody .bosx-budget-list{max-height:25dvh;overflow-y:auto}
.bosx-sheet>.row:last-of-type{max-width:390px;width:100%;margin:16px auto 0}
.bosx-sheet #bosxSkip{align-self:center}
.bosx-auth-backdrop{position:fixed;inset:0;z-index:12050;display:none;align-items:center;justify-content:center;overflow-y:auto;padding:calc(24px + env(safe-area-inset-top)) 20px calc(24px + env(safe-area-inset-bottom));background:radial-gradient(ellipse at 50% 20%,#38205c 0%,#171027 45%,#090714 100%)}
.bosx-auth-backdrop.open{display:flex}
.bosx-auth-card{width:min(430px,100%);min-height:min(650px,86dvh);display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;padding:28px 22px;border-radius:28px;border:1px solid #69468a;background:linear-gradient(150deg,#24183aee,#120e20f5);box-shadow:0 24px 80px #0008}
.bosx-auth-logo{width:92px;height:92px;object-fit:cover;border-radius:23px;margin-bottom:22px;box-shadow:0 10px 35px #a04bff38}
.bosx-auth-title{font-size:28px;line-height:1.15;font-weight:850;letter-spacing:-.04em;margin:0 0 10px;color:#fff}
.bosx-auth-sub{font-size:13px;line-height:1.55;color:#c8bdd9;max-width:300px;margin:0 auto 27px}
.bosx-google-btn{width:100%;max-width:330px;min-height:52px;display:flex;align-items:center;justify-content:center;gap:12px;border:1px solid #e5e1eb;border-radius:15px;background:#fff;color:#272331;font-size:14px;font-weight:750;box-shadow:0 7px 20px #0003}
.bosx-google-g{font-family:Arial,sans-serif;font-size:22px;font-weight:900;color:#4285f4}
.bosx-local-btn{width:100%;max-width:330px;min-height:49px;border:1px solid #76579a;border-radius:15px;background:#302047;color:#f1e8ff;font-weight:700;font-size:13px;margin-top:12px}
.bosx-auth-note{max-width:310px;min-height:32px;margin:16px auto 0;color:#b6a9c7;font-size:10px;line-height:1.5}
.bosx-auth-status{max-width:330px;margin:14px auto 0;color:#ffd79a;font-size:11px;line-height:1.5}
.bosx-auth-divider{display:flex;align-items:center;gap:12px;width:100%;max-width:330px;margin:19px 0 4px;color:#9f91b2;font-size:10px}
.bosx-auth-divider:before,.bosx-auth-divider:after{content:"";height:1px;flex:1;background:#554267}
`;
document.head.appendChild(authStyle);
const authOverlay=document.createElement('div');
authOverlay.className='bosx-auth-backdrop';
authOverlay.id='bosxAuthGate';
authOverlay.innerHTML=`
 <div class="bosx-auth-card" role="dialog" aria-modal="true" aria-labelledby="bosxAuthTitle">
  <img class="bosx-auth-logo" src="./icons/icon-192.png" alt="BudgetOS">
  <div class="eyebrow" style="margin-bottom:10px">PLAN · TRACK · GROW</div>
  <h1 class="bosx-auth-title" id="bosxAuthTitle">Welcome to BudgetOS</h1>
  <p class="bosx-auth-sub">Sign in with Google to keep your budgets, transactions and settings in sync across your devices.</p>
  <button type="button" class="bosx-google-btn" id="bosxGoogleSignIn"><span class="bosx-google-g">G</span><span>Continue with Google</span></button>
  <div class="bosx-auth-status" id="bosxAuthStatus" role="status" aria-live="polite"></div>
  <div class="bosx-auth-divider">OR</div>
  <button type="button" class="bosx-local-btn" id="bosxContinueLocal">Skip for now</button>
  <p class="bosx-auth-note">You can use BudgetOS locally and connect Google Drive later from Settings. Your data stays on this iPhone until you choose to sync.</p>
 </div>`;
document.body.appendChild(authOverlay);
function authMessage(message){const host=$('bosxAuthStatus');if(host)host.textContent=message||''}
function continueLocally(){
 db.auth={...(db.auth||{}),mode:'local',localOnly:true,continuedAt:new Date().toISOString()};
 saveData();
 authOverlay.classList.remove('open');
 if(!db.onboarding?.completed&&!db.profile?.onboardingCompleted)startOnboarding(false);
 else toast('Using this device only · Cloud sync is off');
}
function openGoogleAccountGate(){
 authMessage('Google Drive sign-in is not configured in this iOS build yet. You can skip now and connect Drive later from Settings.');
 authOverlay.classList.add('open');
}
window.bosxOpenGoogleAccount=openGoogleAccountGate;
$('bosxGoogleSignIn').onclick=openGoogleAccountGate;
$('bosxContinueLocal').onclick=continueLocally;

window.addEventListener('load',()=>{ensure();const menu=$('settingsMenu');if(menu&&!menu.querySelector('[data-bosx-cloud-sync]')){const row=document.createElement('button');row.type='button';row.className='menurow';row.dataset.bosxCloudSync='1';row.style.cssText='width:100%;text-align:left';row.innerHTML='<span class="ico">☁</span><span class="grow">Google Account & Cloud Sync</span><span class="tiny">Manage</span>›';row.onclick=openGoogleAccountGate;menu.appendChild(row)}if(!db.auth?.mode){authOverlay.classList.add('open');return}if(!db.onboarding.completed&&!db.profile?.onboardingCompleted)startOnboarding(false)});
})();
