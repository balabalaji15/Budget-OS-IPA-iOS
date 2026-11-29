import Foundation
import SwiftUI

@MainActor final class BudgetStore: ObservableObject {
 @Published var state:BudgetState { didSet { save() } }
 private let key="budgetos.native.state.v1"
 init(){ if let d=UserDefaults.standard.data(forKey:key),let s=try? JSONDecoder().decode(BudgetState.self,from:d){state=s}else{state=BudgetState()} }
 private func save(){if let d=try? JSONEncoder().encode(state){UserDefaults.standard.set(d,forKey:key)}}
 func addEntry(title:String,category:String,amount:Double,kind:EntryKind,note:String=""){
  let e=BudgetEntry(title:title,category:category,amount:amount,kind:kind,note:note);state.entries.insert(e,at:0)
  if let i=state.categories.firstIndex(where:{$0.name==category}) { if kind == .expense {state.categories[i].spent += amount} else if kind == .income {state.profile.monthlyIncome += amount} }
 }
 func addCategory(name:String,budget:Double,icon:String="square.grid.2x2"){state.categories.append(.init(name:name,icon:icon,budget:budget,spent:0))}
 func addLoan(name:String,emi:Double,remaining:Double,total:Int){state.loans.append(.init(name:name,monthlyEMI:emi,paid:0,total:total,remaining:remaining))}
 func markInstallmentPaid(_ loan:Loan){guard let i=state.loans.firstIndex(where:{$0.id==loan.id}) else{return};state.loans[i].paid=min(state.loans[i].paid+1,state.loans[i].total);state.loans[i].remaining=max(0,state.loans[i].remaining-state.loans[i].monthlyEMI);state.loans[i].isClosed=state.loans[i].paid>=state.loans[i].total}
}
