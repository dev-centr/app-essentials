use crate::manager::{AppEssentialsConfig, AppEssentialsManager, UpdatesDiagnosticsSnapshot};
use serde::Serialize;
use std::sync::Arc;
use tauri::{AppHandle, Manager, State};

#[derive(Clone)]
pub struct SharedAppEssentials(pub Arc<AppEssentialsManager>);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CopyResult {
    pub copied: bool,
    pub report: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportResult {
    pub path: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenResult {
    pub opened: bool,
    pub path: String,
}

#[tauri::command]
pub async fn app_essentials_get_snapshot(
    state: State<'_, SharedAppEssentials>,
) -> Result<UpdatesDiagnosticsSnapshot, String> {
    let mgr = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || mgr.get_snapshot())
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn app_essentials_check_for_updates(
    state: State<'_, SharedAppEssentials>,
) -> Result<UpdatesDiagnosticsSnapshot, String> {
    let mgr = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || mgr.check_for_updates())
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn app_essentials_install_update(
    app: AppHandle,
    state: State<'_, SharedAppEssentials>,
) -> Result<UpdatesDiagnosticsSnapshot, String> {
    let mgr = state.0.clone();
    let app_handle = app.clone();
    let snap = tauri::async_runtime::spawn_blocking(move || mgr.install_update())
        .await
        .map_err(|e| e.to_string())?;
    if snap.update_status == "ready_to_apply" {
        let exit_handle = app_handle.clone();
        std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(180));
            exit_handle.exit(0);
        });
    }
    Ok(snap)
}

#[tauri::command]
pub async fn app_essentials_set_auto_check(
    state: State<'_, SharedAppEssentials>,
    enabled: bool,
) -> Result<UpdatesDiagnosticsSnapshot, String> {
    Ok(state.0.set_auto_check(enabled))
}

#[tauri::command]
pub async fn app_essentials_set_verbose_logging(
    state: State<'_, SharedAppEssentials>,
    enabled: bool,
) -> Result<UpdatesDiagnosticsSnapshot, String> {
    Ok(state.0.set_verbose_logging(enabled))
}

#[tauri::command]
pub async fn app_essentials_copy_debug_info(
    state: State<'_, SharedAppEssentials>,
) -> Result<CopyResult, String> {
    let mgr = state.0.clone();
    let (copied, report) = tauri::async_runtime::spawn_blocking(move || mgr.copy_debug_info())
        .await
        .map_err(|e| e.to_string())?;
    Ok(CopyResult { copied, report })
}

#[tauri::command]
pub async fn app_essentials_export_debug_dump(
    state: State<'_, SharedAppEssentials>,
    destination_path: Option<String>,
) -> Result<ExportResult, String> {
    let mgr = state.0.clone();
    let path = tauri::async_runtime::spawn_blocking(move || {
        mgr.export_debug_dump_file(destination_path.as_deref())
    })
    .await
    .map_err(|e| e.to_string())??;
    Ok(ExportResult { path })
}

#[tauri::command]
pub async fn app_essentials_open_log_file(
    state: State<'_, SharedAppEssentials>,
) -> Result<OpenResult, String> {
    let (opened, path) = state.0.open_log_file();
    Ok(OpenResult { opened, path })
}

#[tauri::command]
pub async fn app_essentials_open_logs_folder(
    state: State<'_, SharedAppEssentials>,
) -> Result<OpenResult, String> {
    let (opened, path) = state.0.open_logs_folder();
    Ok(OpenResult { opened, path })
}

#[tauri::command]
pub async fn app_essentials_read_log_tail(
    state: State<'_, SharedAppEssentials>,
    max_lines: Option<usize>,
) -> Result<Vec<String>, String> {
    Ok(state.0.read_log_tail(max_lines))
}

#[tauri::command]
pub async fn app_essentials_log_client_event(
    state: State<'_, SharedAppEssentials>,
    level: String,
    message: String,
) -> Result<(), String> {
    state.0.log_client_event(&level, &message);
    Ok(())
}

pub fn setup_app_essentials(app: &AppHandle, config: AppEssentialsConfig) {
    let manager = Arc::new(AppEssentialsManager::new(config));
    app.manage(SharedAppEssentials(manager));
}
