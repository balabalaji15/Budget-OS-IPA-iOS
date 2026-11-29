import SwiftUI
import Charts

enum MainTab: String,CaseIterable { case home="Home",budget="Budget",add="Add",spending="Spending",netWorth="Net Worth" }
enum ExtraScreen: String,CaseIterable { case loans="EMIs & Loans",jarvis="JARVIS",settings="Settings" }

struct RootView: View {
 @EnvironmentObject var store:BudgetStore
 @State private var tab:MainTab = .home
 @State private var extra:ExtraScreen?
 @State private var showEntry=false
 @State private var showCategory=false
 @State private var showLoan=false
 @State private var showGoogleInfo=false
 private var bg:Color { store.state.theme=="Light" ? Color(red:0.96,green:0.93,blue:1) : Color(red:0.035,green:0.018,blue:0.075) }
 var body: some View {
  Group {
   if !store.state.profile.onboardingComplete { WelcomeFlow(showGoogleInfo:$showGoogleInfo).environmentObject(store) }
   else {
    ZStack { bg.ignoresSafeArea()
     VStack(spacing:0) {
      HStack { Text("b").font(.system(size:25,weight:.black)).foregroundStyle(.white).frame(width:40,height:40).background(LinearGradient(colors:[.purple,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:13)); VStack(alignment:.leading,spacing:1){Text("BudgetOS").font(.headline);Text("PLAN · TRACK · GROW").font(.system(size:8,weight:.bold)).tracking(1.1).foregroundStyle(.secondary)}; Spacer(); Button {extra = .settings} label:{Image(systemName:"gearshape.fill").padding(11).background(.white.opacity(0.08),in:Circle())} }.padding(.horizontal).padding(.top,8)
      ScrollView { Group { if let extra { ExtraView(screen:extra,onBack:{self.extra=nil}) } else { switch tab {case .home: DashboardView(onLoans:{extra = .loans},onJarvis:{extra = .jarvis});case .budget:BudgetView(onAdd:{showCategory=true});case .add:EntryFormView(onDone:{tab = .home});case .spending:SpendingView();case .netWorth:NetWorthView(onLoans:{extra = .loans})} } }.padding(.horizontal,16).padding(.top,18).padding(.bottom,24) }
      if extra==nil { HStack { tabButton(.home,"house.fill");tabButton(.budget,"square.grid.2x2.fill");Button{showEntry=true}label:{Image(systemName:"plus").font(.system(size:23,weight:.bold)).foregroundStyle(.white).frame(width:55,height:55).background(LinearGradient(colors:[.purple,.pink],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle()).overlay(Circle().stroke(.white.opacity(0.4),lineWidth:1)).shadow(color:.purple.opacity(0.45),radius:12)}.offset(y:-12);tabButton(.spending,"chart.pie.fill");tabButton(.netWorth,"diamond.fill") }.padding(.horizontal,12).padding(.top,8).background(.ultraThinMaterial) }
     }
    }
   }
  }
  .tint(Color.purple)
  .sheet(isPresented:$showEntry){NavigationStack{EntryFormView(onDone:{showEntry=false}).environmentObject(store)}.presentationDetents([.large])}
  .sheet(isPresented:$showCategory){CategoryAddView().environmentObject(store).presentationDetents([.medium])}
  .sheet(isPresented:$showLoan){LoanAddView().environmentObject(store).presentationDetents([.medium])}
  .alert("Google sign-in setup required",isPresented:$showGoogleInfo){Button("OK",role:.cancel){}}message:{Text("Connect the Firebase project, Google OAuth client ID, URL scheme and Firestore security rules to enable secure account sign-in and cross-device sync. This experimental native build currently stores data locally on this device.")}
 }
 @ViewBuilder private func tabButton(_ value:MainTab,_ icon:String)->some View {Button{tab=value;extra=nil}label:{VStack(spacing:4){Image(systemName:icon).font(.system(size:17));Text(value.rawValue).font(.system(size:9,weight:.semibold))}.foregroundStyle(tab==value ? Color.purple : Color.secondary).frame(maxWidth:.infinity)}}
}

struct WelcomeFlow:View {
 @EnvironmentObject var store:BudgetStore
 @Binding var showGoogleInfo:Bool
 @State private var step=0
 @State private var name=""
 @State private var income=""
 var body:some View { GeometryReader{g in ZStack{LinearGradient(colors:[Color(red:0.08,green:0.025,blue:0.15),Color(red:0.025,green:0.015,blue:0.06)],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
  VStack(spacing:18){Spacer(minLength:10)
   if step==0 {Text("b").font(.system(size:42,weight:.black)).foregroundStyle(.white).frame(width:86,height:86).background(LinearGradient(colors:[.purple,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:25));Text("Welcome to BudgetOS").font(.system(size:27,weight:.bold));Text("Your money. Your clarity. Your control.").font(.subheadline).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center);Button{showGoogleInfo=true}label:{Label("Continue with Google",systemImage:"g.circle.fill").font(.headline).foregroundStyle(.black).frame(maxWidth:340,minHeight:54).background(.white,in:RoundedRectangle(cornerRadius:15))};Button("Continue on this device"){withAnimation{step=1}}.font(.subheadline.weight(.semibold)).foregroundStyle(Color(red:0.82,green:0.68,blue:1));Text("Google cloud sync can be enabled after Firebase and OAuth are configured.").font(.caption2).foregroundStyle(.white.opacity(0.5)).multilineTextAlignment(.center).frame(maxWidth:300)
   } else {Text("Let's set up your budget").font(.title2.bold());Text("STEP \(step) OF 3").font(.caption.bold()).tracking(2).foregroundStyle(.purple);if step==1{TextField("Your name",text:$name).textFieldStyle(.roundedBorder).frame(maxWidth:340);Text("A friendly name for your dashboard").font(.caption).foregroundStyle(.secondary)}else if step==2{TextField("Monthly income (₹)",text:$income).keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(maxWidth:340);Text("You can change this any time").font(.caption).foregroundStyle(.secondary)}else{Image(systemName:"checkmark.shield.fill").font(.system(size:54)).foregroundStyle(.purple);Text("Your data stays on this device for now.").multilineTextAlignment(.center)};Button(step==3 ? "Finish setup":"Continue"){if step==1{store.state.profile.name=name.isEmpty ? "Buddy":name};if step==2,let v=Double(income){store.state.profile.monthlyIncome=v};if step<3{step+=1}else{store.state.profile.onboardingComplete=true}}.buttonStyle(PrimaryButton()).frame(maxWidth:340)}
   Spacer(minLength:10)
  }.frame(maxWidth:.infinity).padding(24).frame(minHeight:g.size.height)
 }}
 }
}

struct DashboardView:View {
 @EnvironmentObject var store:BudgetStore
 var onLoans:()->Void;var onJarvis:()->Void
 var body:some View {VStack(alignment:.leading,spacing:16){Text("Good evening, \(store.state.profile.name) 👋").font(.title2.bold());Text("Your financial snapshot for this month").font(.caption).foregroundStyle(.secondary)
  VStack(alignment:.leading,spacing:12){Text("MONTHLY INCOME").font(.caption.bold()).foregroundStyle(.white.opacity(0.7));Text(store.state.profile.monthlyIncome,format:.currency(code:"INR").precision(.fractionLength(0))).font(.system(size:31,weight:.bold));HStack{metric("Spent",store.state.spent);Spacer();metric("Remaining",max(0,store.state.profile.monthlyIncome-store.state.spent))};ProgressView(value:min(1,store.state.spent/max(1,store.state.profile.monthlyIncome))).tint(.pink)}.padding(18).foregroundStyle(.white).background(LinearGradient(colors:[Color(red:0.35,green:0.08,blue:0.68),Color(red:0.19,green:0.06,blue:0.37)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:22))
  HStack{summary("Budget usage","\(Int(store.state.spent/max(1,store.state.totalBudget)*100))%","chart.bar.fill");summary("Active loans","\(store.state.loans.filter{!$0.isClosed}.count)","creditcard.fill");summary("Net worth",store.state.netWorth.formatted(.currency(code:"INR").precision(.fractionLength(0))),"sparkles")}
  SectionTitle("Category budgets");ForEach(store.state.categories.filter{$0.kind=="Expense"}){c in HStack{Image(systemName:c.icon).foregroundStyle(.purple).frame(width:34);VStack(alignment:.leading){Text(c.name).font(.subheadline.bold());ProgressView(value:min(1,c.spent/max(1,c.budget))).tint(.purple)};Text(c.budget,format:.currency(code:"INR").precision(.fractionLength(0))).font(.caption).monospacedDigit()}.padding(12).glassCard()}
  HStack{Button("EMIs & Loans",action:onLoans).buttonStyle(SecondaryButton());Button("Ask JARVIS",action:onJarvis).buttonStyle(PrimaryButton())}
 }}
 private func metric(_ t:String,_ v:Double)->some View{VStack(alignment:.leading){Text(t).font(.caption);Text(v,format:.currency(code:"INR").precision(.fractionLength(0))).font(.headline)}}
 private func summary(_ t:String,_ v:String,_ i:String)->some View{VStack(alignment:.leading,spacing:8){Image(systemName:i).foregroundStyle(.purple);Text(v).font(.headline);Text(t).font(.caption2).foregroundStyle(.secondary)}.frame(maxWidth:.infinity,alignment:.leading).padding(12).glassCard()}
}

struct BudgetView:View {
 @EnvironmentObject var store:BudgetStore;var onAdd:()->Void
 var body:some View{VStack(alignment:.leading,spacing:14){HStack{SectionTitle("Budget management");Spacer();Button(action:onAdd){Image(systemName:"plus.circle.fill").font(.title2)}};ForEach(store.state.categories){c in HStack{Image(systemName:c.icon).font(.title3).foregroundStyle(.purple).frame(width:36);VStack(alignment:.leading){Text(c.name).font(.subheadline.bold());Text(c.kind).font(.caption).foregroundStyle(.secondary);ProgressView(value:min(1,c.spent/max(1,c.budget))).tint(.purple)};Spacer();VStack(alignment:.trailing){Text(c.budget,format:.currency(code:"INR").precision(.fractionLength(0)));Text("\(Int(c.spent/max(1,c.budget)*100))% used").font(.caption2).foregroundStyle(.secondary)}}.padding(13).glassCard()}}}
}
struct SpendingView:View {
 @EnvironmentObject var store:BudgetStore
 var body:some View{VStack(alignment:.leading,spacing:16){SectionTitle("Spending analytics");Text(store.state.spent,format:.currency(code:"INR").precision(.fractionLength(0))).font(.largeTitle.bold());Text("Total spent this month").font(.caption).foregroundStyle(.secondary);Chart(store.state.categories.filter{$0.kind=="Expense"}){c in SectorMark(angle:.value("Spent",c.spent),innerRadius:.ratio(0.62),angularInset:3).foregroundStyle(by:.value("Category",c.name))}.frame(height:220);ForEach(store.state.categories.filter{$0.kind=="Expense"}){c in HStack{Text(c.name);Spacer();Text(c.spent,format:.currency(code:"INR").precision(.fractionLength(0))).monospacedDigit()}.font(.subheadline)}}}
}
struct NetWorthView:View {
 @EnvironmentObject var store:BudgetStore;var onLoans:()->Void
 var body:some View{VStack(alignment:.leading,spacing:16){SectionTitle("Net Worth");Text(store.state.netWorth,format:.currency(code:"INR").precision(.fractionLength(0))).font(.system(size:34,weight:.bold));Text("Assets minus liabilities").font(.caption).foregroundStyle(.secondary);HStack{summary("Assets",store.state.assetsTotal);summary("Liabilities",store.state.liabilities)};SectionTitle("Assets & accounts");ForEach(store.state.assets){a in HStack{Image(systemName:"building.columns.fill").foregroundStyle(.purple);Text(a.name);Spacer();Text(a.amount,format:.currency(code:"INR").precision(.fractionLength(0)))}.padding(14).glassCard()};Button("View EMIs & Loans",action:onLoans).buttonStyle(SecondaryButton())}}
 private func summary(_ t:String,_ v:Double)->some View{VStack(alignment:.leading){Text(t).font(.caption);Text(v,format:.currency(code:"INR").precision(.fractionLength(0))).font(.headline)}.frame(maxWidth:.infinity,alignment:.leading).padding(14).glassCard()}
}
struct ExtraView:View {
 @EnvironmentObject var store:BudgetStore
 let screen:ExtraScreen
 var onBack:()->Void
 @State private var prompt=""
 var body:some View {
  VStack(alignment:.leading,spacing:16) {
   Button(action:onBack){Label("Back",systemImage:"chevron.left")}
   SectionTitle(screen.rawValue)
   switch screen {
   case .loans: loansContent
   case .jarvis: jarvisContent
   case .settings: settingsContent
   }
  }
 }
 @ViewBuilder private var loansContent:some View {
  ForEach(store.state.loans) { loan in
   VStack(alignment:.leading,spacing:8) {
    HStack { Text(loan.name).font(.headline); Spacer(); Text(loan.isClosed ? "Closed":"Active").font(.caption).foregroundStyle(loan.isClosed ? Color.green:Color.purple) }
    Text("\(loan.monthlyEMI.formatted(.currency(code:"INR").precision(.fractionLength(0)))) / month")
    ProgressView(value:Double(loan.paid),total:Double(max(1,loan.total))).tint(.purple)
    HStack { Text("\(loan.paid) of \(loan.total) payments"); Spacer(); if !loan.isClosed { Button("Mark paid"){store.markInstallmentPaid(loan)} } }.font(.caption)
   }.padding(14).glassCard()
  }
 }
 @ViewBuilder private var jarvisContent:some View {
  Text("Your AI Financial Assistant").foregroundStyle(.secondary)
  Image(systemName:"waveform.circle.fill").font(.system(size:80)).foregroundStyle(.purple).frame(maxWidth:.infinity)
  ForEach(["Analyze my spending","Plan next month's budget","How can I save more?","Check EMI status","Create a savings plan"],id:\.self) { item in Button(item){prompt=item}.buttonStyle(SecondaryButton()) }
  TextField("Ask JARVIS…",text:$prompt).textFieldStyle(.roundedBorder)
  Text("Connect an AI service to enable live financial conversations.")
 }
 @ViewBuilder private var settingsContent:some View {
  VStack(alignment:.leading,spacing:12) {
   Text("Appearance")
   Picker("Theme",selection:$store.state.theme){Text("Dark").tag("Dark");Text("Light").tag("Light")}.pickerStyle(.segmented)
   Text("Display scaling")
   Slider(value:$store.state.uiScale,in:0.85...1.15)
   Text("Text size")
   Slider(value:$store.state.textScale,in:0.85...1.25)
   Label("Local device storage",systemImage:"iphone")
   Label("Cloud sync requires Firebase setup",systemImage:"icloud")
  }
 }
}
struct EntryFormView:View {
 @EnvironmentObject var store:BudgetStore;var onDone:()->Void
 @Environment(\.dismiss) private var dismiss
 @State private var title="";@State private var amount="";@State private var category="Groceries";@State private var kind:EntryKind = .expense;@State private var note=""
 var body:some View{NavigationStack{Form{Picker("Type",selection:$kind){ForEach(EntryKind.allCases){Text($0.rawValue).tag($0)}};TextField("Title",text:$title);TextField("Amount",text:$amount).keyboardType(.decimalPad);Picker("Category",selection:$category){ForEach(store.state.categories){Text($0.name).tag($0.name)}};TextField("Note (optional)",text:$note)}.navigationTitle("Add entry").toolbar{ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss();onDone()}};ToolbarItem(placement:.confirmationAction){Button("Save"){if let v=Double(amount),v>0{store.addEntry(title:title.isEmpty ? category:title,category:category,amount:v,kind:kind,note:note)};dismiss();onDone()}.disabled(Double(amount)==nil)}}}}
}
struct CategoryAddView:View {
 @EnvironmentObject var store:BudgetStore;@Environment(\.dismiss) var dismiss
 @State private var name="";@State private var budget=""
 var body:some View{NavigationStack{Form{TextField("Category name",text:$name);TextField("Monthly budget",text:$budget).keyboardType(.decimalPad)}.navigationTitle("Add category").toolbar{ToolbarItem(placement:.confirmationAction){Button("Save"){if let n=Double(budget),!name.isEmpty{store.addCategory(name:name,budget:n)};dismiss()}}}}}
}
struct LoanAddView:View {
 @EnvironmentObject var store:BudgetStore;@Environment(\.dismiss) var dismiss
 @State private var name="";@State private var emi="";@State private var balance="";@State private var months="12"
 var body:some View{NavigationStack{Form{TextField("Loan name",text:$name);TextField("Monthly EMI",text:$emi).keyboardType(.decimalPad);TextField("Remaining balance",text:$balance).keyboardType(.decimalPad);TextField("Total installments",text:$months).keyboardType(.numberPad)}.navigationTitle("Add loan").toolbar{ToolbarItem(placement:.confirmationAction){Button("Save"){if let e=Double(emi),let b=Double(balance),let m=Int(months),!name.isEmpty{store.addLoan(name:name,emi:e,remaining:b,total:m)};dismiss()}}}}}
}
struct SectionTitle:View{let title:String;init(_ t:String){title=t};var body:some View{Text(title).font(.title2.bold())}}
struct PrimaryButton:ButtonStyle{func makeBody(configuration:Configuration)->some View{configuration.label.font(.subheadline.bold()).foregroundStyle(.white).frame(maxWidth:.infinity,minHeight:48).background(LinearGradient(colors:[.purple,.pink],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:14)).opacity(configuration.isPressed ? 0.8:1)}}
struct SecondaryButton:ButtonStyle{func makeBody(configuration:Configuration)->some View{configuration.label.font(.subheadline.bold()).foregroundStyle(.purple).frame(maxWidth:.infinity,minHeight:46).background(.purple.opacity(0.12),in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(.purple.opacity(0.35),lineWidth:1))}}
extension View{func glassCard()->some View{padding(.zero).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:17)).overlay(RoundedRectangle(cornerRadius:17).stroke(.purple.opacity(0.22),lineWidth:1))}}
