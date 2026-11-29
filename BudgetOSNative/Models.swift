import Foundation

enum EntryKind: String, Codable, CaseIterable, Identifiable { case expense = "Expense", income = "Income", transfer = "Transfer"; var id:String{rawValue} }
struct BudgetCategory: Codable, Identifiable { var id=UUID(); var name:String; var icon:String; var budget:Double; var spent:Double; var kind:String="Expense" }
struct BudgetEntry: Codable, Identifiable { var id=UUID(); var title:String; var category:String; var amount:Double; var date:Date=Date(); var kind:EntryKind = .expense; var note:String="" }
struct Loan: Codable, Identifiable { var id=UUID(); var name:String; var monthlyEMI:Double; var paid:Int; var total:Int; var remaining:Double; var dueDate:Date=Date(); var isClosed:Bool=false }
struct AssetItem: Codable, Identifiable { var id=UUID(); var name:String; var amount:Double; var kind:String }
struct BudgetProfile: Codable { var name:String="Buddy"; var currency:String="INR"; var monthlyIncome:Double=50000; var onboardingComplete:Bool=false; var localOnly=true }
struct BudgetState: Codable {
 var profile=BudgetProfile()
 var categories:[BudgetCategory]=[
  .init(name:"Housing",icon:"house.fill",budget:15000,spent:9200),.init(name:"Groceries",icon:"cart.fill",budget:7000,spent:4200),.init(name:"Transport",icon:"bicycle",budget:4000,spent:1800),.init(name:"Utilities",icon:"lightbulb.fill",budget:3000,spent:1650),.init(name:"Dining & Leisure",icon:"fork.knife",budget:3500,spent:2020),.init(name:"Health",icon:"heart.fill",budget:2000,spent:600),.init(name:"Savings",icon:"sparkles",budget:8000,spent:4800,kind:"Saving")
 ]
 var entries:[BudgetEntry]=[]
 var loans:[Loan]=[
  .init(name:"Bike EMI",monthlyEMI:8000,paid:6,total:12,remaining:48000),
  .init(name:"Camera EMI",monthlyEMI:5000,paid:9,total:18,remaining:45000),
  .init(name:"Personal Loan",monthlyEMI:2000,paid:12,total:12,remaining:0,isClosed:true)
 ]
 var assets:[AssetItem]=[.init(name:"Bank Accounts",amount:45000,kind:"Account"),.init(name:"Investments",amount:30000,kind:"Investment"),.init(name:"Gold & Assets",amount:15000,kind:"Asset")]
 var theme="Dark"
 var uiScale=1.0
 var textScale=1.0
 var spent:Double { categories.filter{$0.kind=="Expense"}.reduce(0){$0+$1.spent} }
 var totalBudget:Double { categories.filter{$0.kind=="Expense"}.reduce(0){$0+$1.budget} }
 var assetsTotal:Double { assets.reduce(0){$0+$1.amount} }
 var liabilities:Double { loans.filter{!$0.isClosed}.reduce(0){$0+$1.remaining} }
 var netWorth:Double { assetsTotal-liabilities }
}
