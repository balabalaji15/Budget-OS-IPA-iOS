import SwiftUI

@main struct BudgetOSNativeApp: App {
 @StateObject private var store=BudgetStore()
 var body: some Scene { WindowGroup { RootView().environmentObject(store).preferredColorScheme(store.state.theme=="Light" ? .light : .dark) } }
}
