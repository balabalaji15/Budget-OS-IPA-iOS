#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_auth_session::init())
        .plugin(tauri_plugin_http::init())
        .plugin(tauri_plugin_secure_keystore::init())
        .run(tauri::generate_context!())
        .expect("BudgetOS failed");
}