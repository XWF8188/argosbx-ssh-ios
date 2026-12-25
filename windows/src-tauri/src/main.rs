#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager, State};

// ---------- 本地存储：服务器/预设/指纹/外观存 app config dir 的 JSON，密码存凭据管理器 ----------

#[derive(Default)]
struct Store {
    dir: PathBuf,
}

impl Store {
    fn file(&self, name: &str) -> PathBuf {
        self.dir.join(name)
    }
    fn read_json(&self, name: &str) -> Value {
        std::fs::read_to_string(self.file(name))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or(Value::Null)
    }
    fn write_json(&self, name: &str, value: &Value) -> Result<(), String> {
        let _ = std::fs::create_dir_all(&self.dir);
        let text = serde_json::to_string_pretty(value).map_err(|e| e.to_string())?;
        std::fs::write(self.file(name), text).map_err(|e| e.to_string())
    }
}

struct AppState {
    store: Store,
    cancels: Mutex<HashMap<String, Arc<AtomicBool>>>,
}

const KEYRING_SERVICE: &str = "com.weibreeze.argossh.ssh-password";

fn keyring_entry(server_id: &str) -> Result<keyring::Entry, String> {
    keyring::Entry::new(KEYRING_SERVICE, server_id).map_err(|e| e.to_string())
}

#[tauri::command]
fn load_state(state: State<'_, AppState>) -> Value {
    serde_json::json!({
        "servers": state.store.read_json("servers.json"),
        "presets": state.store.read_json("presets.json"),
        "appearance": state.store.read_json("appearance.json"),
    })
}

#[tauri::command]
fn save_servers(state: State<'_, AppState>, servers: Value) -> Result<(), String> {
    state.store.write_json("servers.json", &servers)
}

#[tauri::command]
fn save_presets(state: State<'_, AppState>, presets: Value) -> Result<(), String> {
    state.store.write_json("presets.json", &presets)
}

#[tauri::command]
fn save_appearance(state: State<'_, AppState>, appearance: Value) -> Result<(), String> {
    state.store.write_json("appearance.json", &appearance)
}

#[tauri::command]
fn set_password(server_id: String, password: String) -> Result<(), String> {
    let entry = keyring_entry(&server_id)?;
    if password.is_empty() {
        let _ = entry.delete_credential();
        Ok(())
    } else {
        entry.set_password(&password).map_err(|e| e.to_string())
    }
}

#[tauri::command]
fn has_password(server_id: String) -> bool {
    keyring_entry(&server_id)
        .and_then(|e| e.get_password().map_err(|err| err.to_string()))
        .is_ok()
}

#[tauri::command]
fn delete_password(server_id: String) {
    if let Ok(entry) = keyring_entry(&server_id) {
        let _ = entry.delete_credential();
    }
}

fn get_password(server_id: &str) -> Result<String, String> {
    keyring_entry(server_id)?
        .get_password()
        .map_err(|_| "这台服务器还没存 SSH 密码，先编辑服务器填上密码。".to_string())
}

// ---------- SSH（russh，密码认证，host key TOFU） ----------

#[derive(Clone, Serialize)]
struct LogEvent {
    run_id: String,
    kind: String, // log / notice / finished / failed
    text: String,
}

struct TofuHandler {
    expected: Option<String>, // 已记录的 OpenSSH 公钥串
    presented: Arc<Mutex<Option<String>>>,
    fingerprint: Arc<Mutex<Option<String>>>,
    first_seen: Arc<AtomicBool>,
    mismatched: Arc<AtomicBool>,
}

#[async_trait::async_trait]
impl russh::client::Handler for TofuHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &ssh_key::PublicKey,
    ) -> Result<bool, Self::Error> {
        let openssh = server_public_key.to_openssh().unwrap_or_default();
        let fp = server_public_key
            .fingerprint(ssh_key::HashAlg::Sha256)
            .to_string();
        *self.presented.lock().unwrap() = Some(openssh.clone());
        *self.fingerprint.lock().unwrap() = Some(fp);
        match &self.expected {
            None => {
                self.first_seen.store(true, Ordering::SeqCst);
                Ok(true)
            }
            Some(exp) if *exp == openssh => Ok(true),
            Some(_) => {
                self.mismatched.store(true, Ordering::SeqCst);
                Ok(false)
            }
        }
    }
}

#[derive(Clone, Deserialize)]
struct ServerArg {
    id: String,
    host: String,
    port: u16,
    username: String,
}

struct SshSession {
    handle: russh::client::Handle<TofuHandler>,
    notice: Option<String>,
}

async fn ssh_connect(state: &AppState, server: &ServerArg) -> Result<SshSession, String> {
    let password = get_password(&server.id)?;
    let mut hostkeys = state.store.read_json("hostkeys.json");
    let expected = hostkeys
        .get(&server.id)
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());

    let presented = Arc::new(Mutex::new(None));
    let fingerprint = Arc::new(Mutex::new(None));
    let first_seen = Arc::new(AtomicBool::new(false));
    let mismatched = Arc::new(AtomicBool::new(false));
    let handler = TofuHandler {
        expected: expected.clone(),
        presented: presented.clone(),
        fingerprint: fingerprint.clone(),
        first_seen: first_seen.clone(),
        mismatched: mismatched.clone(),
    };

    let mut config = russh::client::Config::default();
    config.inactivity_timeout = Some(std::time::Duration::from_secs(3600));
    let config = Arc::new(config);

    let connect = russh::client::connect(
        config,
        (server.host.as_str(), server.port),
        handler,
    );
    let mut handle = match tokio::time::timeout(std::time::Duration::from_secs(20), connect).await {
        Ok(Ok(h)) => h,
        Ok(Err(e)) => {
            if mismatched.load(Ordering::SeqCst) {
                return Err(
                    "服务器指纹和之前记录的不一致，已拒绝连接。确认是重装系统后，在服务器列表删掉这台重新添加即可重新记录。"
                        .to_string(),
                );
            }
            return Err(format!(
                "连不上 {}:{}（{}）。检查 IP、端口和网络，服务器防火墙有没有放行 SSH 端口。",
                server.host, server.port, e
            ));
        }
        Err(_) => {
            return Err(format!(
                "连接 {}:{} 超时。检查 IP、端口和网络。",
                server.host, server.port
            ))
        }
    };

    let auth = handle
        .authenticate_password(&server.username, &password)
        .await
        .map_err(|e| format!("SSH 认证出错：{}", e))?;
    if !auth {
        return Err("密码不对，登录被拒绝。检查用户名和密码（编辑服务器可改）。".to_string());
    }

    let mut notice = None;
    if first_seen.load(Ordering::SeqCst) {
        if let Some(key) = presented.lock().unwrap().clone() {
            if !hostkeys.is_object() {
                hostkeys = serde_json::json!({});
            }
            hostkeys[&server.id] = Value::String(key);
            let _ = state.store.write_json("hostkeys.json", &hostkeys);
        }
        let fp = fingerprint.lock().unwrap().clone().unwrap_or_default();
        notice = Some(format!(
            "首次连接，已记录服务器指纹 {}，以后指纹变了会拒绝连接。",
            fp
        ));
    } else if let Some(fp) = fingerprint.lock().unwrap().clone() {
        notice = Some(format!("服务器指纹核对通过 {}", fp));
    }

    Ok(SshSession { handle, notice })
}

/// 执行命令并收集全部输出（状态探针用）。
#[tauri::command]
async fn ssh_exec_collect(
    state: State<'_, AppState>,
    server: ServerArg,
    command: String,
) -> Result<String, String> {
    let mut session = ssh_connect(&state, &server).await?;
    let mut channel = session
        .handle
        .channel_open_session()
        .await
        .map_err(|e| format!("打开 SSH 通道失败：{}", e))?;
    channel
        .exec(true, command.as_str())
        .await
        .map_err(|e| format!("执行命令失败：{}", e))?;
    let mut output = String::new();
    let mut exit_code: Option<u32> = None;
    while let Some(msg) = channel.wait().await {
        match msg {
            russh::ChannelMsg::Data { ref data } => {
                output.push_str(&String::from_utf8_lossy(data));
            }
            russh::ChannelMsg::ExtendedData { ref data, .. } => {
                output.push_str(&String::from_utf8_lossy(data));
            }
            russh::ChannelMsg::ExitStatus { exit_status } => exit_code = Some(exit_status),
            russh::ChannelMsg::Eof | russh::ChannelMsg::Close => break,
            _ => {}
        }
    }
    let _ = session
        .handle
        .disconnect(russh::Disconnect::ByApplication, "", "en")
        .await;
    if let Some(code) = exit_code {
        if code != 0 {
            return Err(format!(
                "命令执行完了，但脚本返回了错误码 {}。看日志最后几行，一般会写明原因（比如端口被占用、下载失败）。",
                code
            ));
        }
    }
    Ok(output)
}

/// 流式执行命令，日志通过 ssh-log 事件推给前端。
#[tauri::command]
async fn ssh_run_stream(
    app: AppHandle,
    state: State<'_, AppState>,
    run_id: String,
    server: ServerArg,
    command: String,
) -> Result<(), String> {
    let cancel = Arc::new(AtomicBool::new(false));
    state
        .cancels
        .lock()
        .unwrap()
        .insert(run_id.clone(), cancel.clone());

    let emit = |kind: &str, text: String| {
        let _ = app.emit(
            "ssh-log",
            LogEvent {
                run_id: run_id.clone(),
                kind: kind.to_string(),
                text,
            },
        );
    };

    emit(
        "notice",
        format!("正在连接 {}:{} …", server.host, server.port),
    );
    let mut session = match ssh_connect(&state, &server).await {
        Ok(s) => s,
        Err(e) => {
            emit("failed", e);
            state.cancels.lock().unwrap().remove(&run_id);
            return Ok(());
        }
    };
    if let Some(notice) = session.notice.clone() {
        emit("notice", notice);
    }
    emit("notice", "已连接，开始执行…".to_string());

    // bash -c 包一层，保证 process substitution 在 SSH exec 里能跑（同 iOS 版）
    let wrapped = format!("bash -c {}", shell_quoted(&command));
    let mut channel = match session.handle.channel_open_session().await {
        Ok(c) => c,
        Err(e) => {
            emit("failed", format!("打开 SSH 通道失败：{}", e));
            state.cancels.lock().unwrap().remove(&run_id);
            return Ok(());
        }
    };
    if let Err(e) = channel.exec(true, wrapped.as_str()).await {
        emit("failed", format!("执行命令失败：{}", e));
        state.cancels.lock().unwrap().remove(&run_id);
        return Ok(());
    }

    let mut exit_code: Option<u32> = None;
    let mut cancelled = false;
    loop {
        if cancel.load(Ordering::SeqCst) {
            cancelled = true;
            break;
        }
        let msg = tokio::time::timeout(std::time::Duration::from_millis(300), channel.wait())
            .await;
        let msg = match msg {
            Err(_) => continue,
            Ok(None) => break,
            Ok(Some(m)) => m,
        };
        match msg {
            russh::ChannelMsg::Data { ref data } => {
                emit("log", String::from_utf8_lossy(data).into_owned());
            }
            russh::ChannelMsg::ExtendedData { ref data, .. } => {
                emit("log", String::from_utf8_lossy(data).into_owned());
            }
            russh::ChannelMsg::ExitStatus { exit_status } => exit_code = Some(exit_status),
            russh::ChannelMsg::Eof | russh::ChannelMsg::Close => break,
            _ => {}
        }
    }

    let _ = session
        .handle
        .disconnect(russh::Disconnect::ByApplication, "", "en")
        .await;
    state.cancels.lock().unwrap().remove(&run_id);

    if cancelled {
        emit(
            "failed",
            "已断开。注意：服务器上的脚本可能还在继续跑，断开只是关掉这边的连接。".to_string(),
        );
    } else if let Some(code) = exit_code {
        if code != 0 {
            emit(
                "failed",
                format!(
                    "命令执行完了，但脚本返回了错误码 {}。看上面的日志最后几行，一般会写明原因（比如端口被占用、下载失败）。",
                    code
                ),
            );
        } else {
            emit("finished", String::new());
        }
    } else {
        emit("finished", String::new());
    }
    Ok(())
}

#[tauri::command]
fn ssh_cancel(state: State<'_, AppState>, run_id: String) {
    if let Some(flag) = state.cancels.lock().unwrap().get(&run_id) {
        flag.store(true, Ordering::SeqCst);
    }
}

#[tauri::command]
fn forget_hostkey(state: State<'_, AppState>, server_id: String) {
    let mut hostkeys = state.store.read_json("hostkeys.json");
    if let Some(obj) = hostkeys.as_object_mut() {
        obj.remove(&server_id);
        let _ = state.store.write_json("hostkeys.json", &hostkeys);
    }
}

fn shell_quoted(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

fn main() {
    tauri::Builder::default()
        .setup(|app| {
            let dir = app
                .path()
                .app_config_dir()
                .unwrap_or_else(|_| PathBuf::from("."));
            let _ = std::fs::create_dir_all(&dir);
            app.manage(AppState {
                store: Store { dir },
                cancels: Mutex::new(HashMap::new()),
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            load_state,
            save_servers,
            save_presets,
            save_appearance,
            set_password,
            has_password,
            delete_password,
            ssh_exec_collect,
            ssh_run_stream,
            ssh_cancel,
            forget_hostkey
        ])
        .run(tauri::generate_context!())
        .expect("error while running ArgoSSH");
}
