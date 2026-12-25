// ArgoSSH Windows 前端：服务器列表 / 部署表单 / 日志，逻辑与 iOS 版对齐
"use strict";

const invoke = window.__TAURI__.core.invoke;
const listen = window.__TAURI__.event.listen;

let servers = [];            // [{id,name,host,port,username}]
let presets = {};            // serverId -> config
let appearance = "system";   // system / light / dark
let selectedId = null;
let config = defaultConfig();
let repMode = false;
let commandDraft = "";
let lastGenerated = "";
let sorting = false;
const statusCache = {};      // serverId -> {status} | {error} | {loading:true}
let currentRun = null;       // {runId, title, subcommand, log}

const $ = (id) => document.getElementById(id);
const esc = (s) => String(s).replace(/[&<>"']/g, (c) =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

function toast(text) {
  const t = $("toast");
  t.textContent = text;
  t.classList.remove("hidden");
  setTimeout(() => t.classList.add("hidden"), 2200);
}

function selectedServer() {
  return servers.find((s) => s.id === selectedId) || null;
}
function displayName(server) {
  return server.name.trim() ? server.name : server.host;
}
function serverArg(server) {
  return { id: server.id, host: server.host, port: server.port, username: server.username };
}

// ---------- 外观 ----------
function applyAppearance() {
  const dark = appearance === "dark" ||
    (appearance === "system" && window.matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
  $("btn-appearance").textContent =
    appearance === "light" ? "☀" : appearance === "dark" ? "☾" : "◐";
  $("btn-appearance").title = "显示模式：" +
    (appearance === "light" ? "日间" : appearance === "dark" ? "夜间" : "跟随系统") + "（点击切换）";
}
$("btn-appearance").addEventListener("click", async () => {
  appearance = appearance === "system" ? "light" : appearance === "light" ? "dark" : "system";
  applyAppearance();
  await invoke("save_appearance", { appearance });
});
window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", applyAppearance);

// ---------- 服务器列表 ----------
function ringSVG(percent, c1, c2) {
  const r = 26, circ = 2 * Math.PI * r;
  const filled = Math.min(Math.max(percent, 0), 100) / 100 * circ;
  const warn = percent >= 90;
  const col1 = warn ? "#e0483e" : c1, col2 = warn ? "#f59e0b" : c2;
  const gid = "g" + Math.random().toString(36).slice(2, 8);
  return '<svg width="64" height="64" viewBox="0 0 64 64">' +
    '<defs><linearGradient id="' + gid + '" x1="0" y1="0" x2="1" y2="1">' +
    '<stop offset="0%" stop-color="' + col1 + '"/><stop offset="100%" stop-color="' + col2 + '"/>' +
    "</linearGradient></defs>" +
    '<circle cx="32" cy="32" r="' + r + '" fill="none" stroke="rgba(140,140,170,.30)" stroke-width="7"/>' +
    '<circle cx="32" cy="32" r="' + r + '" fill="none" stroke="url(#' + gid + ')" stroke-width="7" ' +
    'stroke-linecap="round" stroke-dasharray="' + filled.toFixed(1) + " " + circ.toFixed(1) + '" ' +
    'transform="rotate(-90 32 32)"/>' +
    '<text x="32" y="37" text-anchor="middle" font-size="14" font-weight="700" fill="currentColor">' +
    Math.round(percent) + "%</text></svg>";
}

function statusHTML(server, detailed) {
  const entry = statusCache[server.id];
  if (!entry || entry.loading) {
    return '<div class="status-area"><span class="status-error"><span class="spin">✳</span> 正在读取状态…</span></div>';
  }
  if (entry.error) {
    return '<div class="status-area"><div class="rings"><span class="status-error">⚠ ' +
      esc(entry.error) + '</span><button class="card-btn" data-refresh="' + server.id +
      '" title="重试">↻</button></div></div>';
  }
  const st = entry.status;
  let html = '<div class="status-area"><div class="rings">' +
    '<div class="ring">' + ringSVG(st.cpuPercent, "#2f7fe0", "#29c7e0") + '<div class="ring-label">CPU</div></div>' +
    '<div class="ring">' + ringSVG(st.memPercent, "#a04fe0", "#e04f9a") + '<div class="ring-label">内存</div></div>' +
    '<div class="ring">' + ringSVG(st.diskPercent, "#e04f9a", "#f59e0b") + '<div class="ring-label">硬盘</div></div>' +
    '<div class="net-speed"><span class="up">↑ ' + formatBytes(st.netTxPerSec) + '/s</span><br>' +
    '<span class="down">↓ ' + formatBytes(st.netRxPerSec) + '/s</span><br>' +
    '<span class="net-label">网络</span></div>' +
    '<button class="card-btn" data-refresh="' + server.id + '" title="刷新状态" style="margin-left:auto"><span class="' + (refreshing.has(server.id) ? "spin" : "") + '">↻</span></button>' +
    "</div>";
  html += '<div class="status-meta">' + esc(st.osName) + " · " + st.cores + " 核 · 运行 " +
    uptimeText(st.uptimeSeconds) + " · 负载 " +
    st.load1.toFixed(2) + " / " + st.load5.toFixed(2) + " / " + st.load15.toFixed(2) + "</div>";
  if (detailed) {
    html += '<div class="status-meta">内存 ' + formatKB(st.memUsedKB) + " / " + formatKB(st.memTotalKB) +
      " · 硬盘 " + formatKB(st.diskUsedKB) + " / " + formatKB(st.diskTotalKB) +
      " · 累计 ↑" + formatBytes(st.netTxTotal) + " ↓" + formatBytes(st.netRxTotal) + "</div>";
  }
  return html + "</div>";
}

function renderServerList() {
  const list = $("server-list");
  list.innerHTML = servers.map((server, i) => {
    const sortBtns = sorting
      ? '<button class="card-btn" data-move="-1" data-id="' + server.id + '"' +
        (i === 0 ? " disabled" : "") + ' title="上移">↑</button>' +
        '<button class="card-btn" data-move="1" data-id="' + server.id + '"' +
        (i === servers.length - 1 ? " disabled" : "") + ' title="下移">↓</button>'
      : '<button class="card-btn" data-edit="' + server.id + '" title="编辑">✎</button>' +
        '<button class="card-btn danger" data-delete="' + server.id + '" title="删除">🗑</button>';
    return '<div class="card server-card' + (server.id === selectedId ? " selected" : "") +
      '" data-select="' + server.id + '">' +
      '<div class="server-top"><span class="server-name">' + esc(displayName(server)) + "</span>" +
      sortBtns + "</div>" +
      '<div class="server-addr">' + esc(server.username) + "@" + esc(server.host) + ":" + server.port + "</div>" +
      statusHTML(server, false) + "</div>";
  }).join("");
  $("btn-sort").disabled = servers.length < 2;
  $("btn-sort").classList.toggle("active", sorting);
  $("btn-sort").textContent = sorting ? "✓" : "⇅";
  renderDeployHead();
}

function renderDeployHead() {
  const server = selectedServer();
  $("empty-state").classList.toggle("hidden", !!server);
  $("deploy").classList.toggle("hidden", !server);
  if (!server) return;
  $("deploy-title").textContent = displayName(server);
  $("deploy-addr").textContent = server.username + "@" + server.host + ":" + server.port;
  $("deploy-status").innerHTML = statusHTML(server, true);
}

const refreshing = new Set();
async function refreshStatus(server) {
  if (refreshing.has(server.id)) return;
  refreshing.add(server.id);
  renderServerList();
  const prev = statusCache[server.id];
  if (!prev || prev.error) {
    statusCache[server.id] = { loading: true };
    renderServerList();
  }
  try {
    const output = await invoke("ssh_exec_collect", {
      server: serverArg(server), command: PROBE_COMMAND,
    });
    const status = parseStatus(output);
    if (status.memTotalKB === 0 && !status.osName) {
      throw new Error("没读到服务器状态，可能是系统不支持 /proc（只支持 Linux）。");
    }
    statusCache[server.id] = { status };
  } catch (e) {
    // 刷新失败时保留上次状态（同 iOS 版）
    if (!prev || !prev.status) statusCache[server.id] = { error: String(e) };
  }
  refreshing.delete(server.id);
  renderServerList();
}

function refreshAllStatus() {
  for (const server of servers) refreshStatus(server);
}
// 前台每 10 秒自动刷新，窗口隐藏时停（同 iOS 版省电逻辑）
setInterval(() => {
  if (!document.hidden && servers.length) refreshAllStatus();
}, 10000);

$("server-list").addEventListener("click", async (ev) => {
  const refreshBtn = ev.target.closest("[data-refresh]");
  if (refreshBtn) {
    ev.stopPropagation();
    const s = servers.find((x) => x.id === refreshBtn.dataset.refresh);
    if (s) refreshStatus(s);
    return;
  }
  const moveBtn = ev.target.closest("[data-move]");
  if (moveBtn) {
    ev.stopPropagation();
    const i = servers.findIndex((x) => x.id === moveBtn.dataset.id);
    const j = i + parseInt(moveBtn.dataset.move, 10);
    if (i >= 0 && j >= 0 && j < servers.length) {
      [servers[i], servers[j]] = [servers[j], servers[i]];
      await invoke("save_servers", { servers });
      renderServerList();
    }
    return;
  }
  const editBtn = ev.target.closest("[data-edit]");
  if (editBtn) {
    ev.stopPropagation();
    openEdit(servers.find((x) => x.id === editBtn.dataset.edit));
    return;
  }
  const delBtn = ev.target.closest("[data-delete]");
  if (delBtn) {
    ev.stopPropagation();
    const s = servers.find((x) => x.id === delBtn.dataset.delete);
    if (s) confirmDelete(s);
    return;
  }
  const card = ev.target.closest("[data-select]");
  if (card && card.dataset.select !== selectedId) {
    selectServer(card.dataset.select);
  }
});

$("btn-sort").addEventListener("click", () => {
  sorting = !sorting;
  renderServerList();
});
$("btn-add").addEventListener("click", () => openEdit(null));

function selectServer(id) {
  selectedId = id;
  config = Object.assign(defaultConfig(), presets[id] || {});
  config.protocols = config.protocols || {};
  // Naiveproxy 依赖 alns：旧预设残留时强制关闭
  if (!config.alns && protoState(config, "nvpt").enabled) {
    config.protocols.nvpt = { enabled: false, port: "" };
  }
  repMode = false;
  commandDraft = effectiveCommand();
  lastGenerated = commandDraft;
  $("parse-message").textContent = "";
  renderServerList();
  renderForm();
}

// ---------- 服务器增删改 ----------
let editingId = null;
function openEdit(server) {
  editingId = server ? server.id : null;
  $("edit-title").textContent = server ? "编辑服务器" : "添加服务器";
  $("e-name").value = server ? server.name : "";
  $("e-host").value = server ? server.host : "";
  $("e-port").value = server ? String(server.port) : "22";
  $("e-username").value = server ? server.username : "root";
  $("e-password").value = "";
  $("e-password").placeholder = server ? "留空不改密码" : "存 Windows 凭据管理器";
  $("edit-error").textContent = "";
  $("edit-delete").classList.toggle("hidden", !server);
  $("edit-modal").classList.remove("hidden");
}
$("edit-cancel").addEventListener("click", () => $("edit-modal").classList.add("hidden"));
$("edit-save").addEventListener("click", async () => {
  const name = $("e-name").value.trim();
  const host = $("e-host").value.trim();
  const port = parseInt($("e-port").value.trim(), 10);
  const username = $("e-username").value.trim();
  const password = $("e-password").value;
  if (!host) { $("edit-error").textContent = "主机不能为空，填 VPS 的 IP 或域名。"; return; }
  if (!username) { $("edit-error").textContent = "用户名不能为空，一般是 root。"; return; }
  if (!port || port < 1 || port > 65535) { $("edit-error").textContent = "SSH 端口要在 1-65535 之间。"; return; }

  let server;
  if (editingId) {
    server = servers.find((s) => s.id === editingId);
    Object.assign(server, { name, host, port, username });
  } else {
    server = { id: crypto.randomUUID(), name, host, port, username };
    servers.push(server);
  }
  await invoke("save_servers", { servers });
  if (password) await invoke("set_password", { serverId: server.id, password });
  $("edit-modal").classList.add("hidden");
  selectServer(server.id);
  refreshStatus(server);
});
$("edit-delete").addEventListener("click", () => {
  const s = servers.find((x) => x.id === editingId);
  $("edit-modal").classList.add("hidden");
  if (s) confirmDelete(s);
});

function confirmDelete(server) {
  showConfirm("删除这台 VPS？",
    "只删 App 里保存的「" + displayName(server) + "」和它的 SSH 密码，不影响服务器本身和上面已部署的节点。",
    "删除", async () => {
      servers = servers.filter((s) => s.id !== server.id);
      delete presets[server.id];
      delete statusCache[server.id];
      await invoke("save_servers", { servers });
      await invoke("save_presets", { presets });
      await invoke("delete_password", { serverId: server.id });
      await invoke("forget_hostkey", { serverId: server.id });
      if (selectedId === server.id) {
        selectedId = servers.length ? servers[0].id : null;
        if (selectedId) { selectServer(selectedId); return; }
      }
      renderServerList();
    });
}

// ---------- 确认弹窗 ----------
let confirmCallback = null;
function showConfirm(title, message, okText, callback) {
  $("confirm-title").textContent = title;
  $("confirm-message").textContent = message;
  $("confirm-ok").textContent = okText;
  confirmCallback = callback;
  $("confirm-modal").classList.remove("hidden");
}
$("confirm-cancel").addEventListener("click", () => $("confirm-modal").classList.add("hidden"));
$("confirm-ok").addEventListener("click", () => {
  $("confirm-modal").classList.add("hidden");
  if (confirmCallback) confirmCallback();
});

// ---------- 部署表单 ----------
function effectiveCommand() {
  return deployCommand(config) + (repMode ? " rep" : "");
}

function savePreset() {
  if (!selectedId) return;
  presets[selectedId] = config;
  invoke("save_presets", { presets });
}

function syncPreview() {
  const generated = effectiveCommand();
  if (commandDraft === lastGenerated) {
    commandDraft = generated;
    $("command-draft").value = generated;
  }
  lastGenerated = generated;
  $("parse-actions").classList.toggle("hidden", commandDraft === generated);
  const problems = validateConfig(config);
  $("problems").innerHTML = problems.map((p) => "<p>⚠ " + esc(p) + "</p>").join("");
}

function onConfigChange() {
  savePreset();
  renderFormStates();
  syncPreview();
}

function disableOtherArgo(except) {
  for (const v of ARGO_VARS) {
    if (v !== except && protoState(config, v).enabled) {
      config.protocols[v] = { enabled: false, port: "" };
    }
  }
}

function buildProtocolRows() {
  for (const group of ["Xray 协议", "Sing-box 协议"]) {
    const container = $(group === "Xray 协议" ? "proto-xray" : "proto-singbox");
    container.innerHTML = PROTOCOLS.filter((p) => p.group === group).map((p) =>
      '<div class="proto-row" id="row-' + p.variable + '">' +
      '<div class="proto-name">' + esc(p.title) +
      '<span class="proto-var" id="var-' + p.variable + '">' + p.variable + "</span></div>" +
      '<input class="proto-port hidden" id="port-' + p.variable + '" type="text" placeholder="随机端口" spellcheck="false">' +
      '<input type="checkbox" class="switch" id="sw-' + p.variable + '">' +
      "</div>").join("");
  }
  for (const p of PROTOCOLS) {
    $("sw-" + p.variable).addEventListener("change", (ev) => {
      const on = ev.target.checked;
      const st = protoState(config, p.variable);
      config.protocols[p.variable] = { enabled: on, port: on ? st.port : "" };
      // Argo 联动（互斥）：打开隧道协议自动切 Argo 模式并关另外两个；关掉正在走 Argo 的回不开
      if (on && ARGO_VARS.includes(p.variable)) {
        config.argoMode = p.variable;
        disableOtherArgo(p.variable);
      } else if (!on && config.argoMode === p.variable) {
        config.argoMode = "";
      }
      onConfigChange();
    });
    $("port-" + p.variable).addEventListener("input", (ev) => {
      const st = protoState(config, p.variable);
      config.protocols[p.variable] = { enabled: st.enabled, port: ev.target.value };
      savePreset();
      syncPreview();
    });
  }
}

function renderFormStates() {
  for (const p of PROTOCOLS) {
    const st = protoState(config, p.variable);
    const lockedByArgo = ARGO_VARS.includes(p.variable) && !st.enabled &&
      ARGO_VARS.some((v) => v !== p.variable && protoState(config, v).enabled);
    const lockedByAlns = p.variable === "nvpt" && !config.alns;
    const row = $("row-" + p.variable);
    row.classList.toggle("enabled", st.enabled);
    row.classList.toggle("locked", lockedByArgo || lockedByAlns);
    const sw = $("sw-" + p.variable);
    sw.checked = st.enabled;
    sw.disabled = lockedByArgo || lockedByAlns;
    $("var-" + p.variable).textContent = lockedByAlns
      ? p.variable + " · 需先开域名 IP 证书 TLS（alns）" : p.variable;
    const port = $("port-" + p.variable);
    port.classList.toggle("hidden", !st.enabled);
    if (document.activeElement !== port) port.value = st.port;
  }
  // 参数字段按协议启用/变灰（同 iOS 版规则）
  const fieldStates = [
    ["row-reym", anyEnabled(config, ["vlpt", "xhpt", "arpt"])],
    ["row-cfip", anyEnabled(config, ["vmpt", "xcpt", "vwpt", "vxpt"])],
    ["row-cdnym", anyEnabled(config, ["vmpt", "vwpt", "vxpt"])],
    ["row-hyjpt", protoState(config, "hypt").enabled],
  ];
  for (const [rowId, enabled] of fieldStates) {
    $(rowId).classList.toggle("disabled", !enabled);
    $(rowId).querySelector("input").disabled = !enabled;
  }
  $("sub-fields").classList.toggle("hidden", !config.subEnabled);
  $("argo-fields").classList.toggle("hidden", !config.argoMode);
  $("oap-warn").classList.toggle("hidden", !config.oap);
  $("btn-rep").textContent = repMode ? "已加 rep（再点取消）" : "调整并更新（rep）";
  $("cmd-curl").classList.toggle("active", config.commandType !== "wget");
  $("cmd-wget").classList.toggle("active", config.commandType === "wget");
}

function renderForm() {
  $("f-uuid").value = config.uuid;
  $("f-reym").value = config.reym;
  $("f-name").value = config.name;
  $("f-warp").value = config.warp;
  $("f-sub").checked = config.subEnabled;
  $("f-subid").value = config.subid;
  $("f-subpt").value = config.subpt;
  $("f-argo").value = config.argoMode;
  $("f-agqc").checked = config.agqcUDP;
  $("f-agn").value = config.agn;
  $("f-agk").value = config.agk;
  $("f-cfip").value = config.cfip;
  $("f-cdnym").value = config.cdnym;
  $("f-alns").checked = config.alns;
  $("f-hyjpt").value = config.hyjpt;
  $("f-ippz").value = config.ippz;
  $("f-oap").checked = config.oap;
  $("command-draft").value = commandDraft;
  renderFormStates();
  syncPreview();
}

function bindField(id, key, isCheckbox) {
  $(id).addEventListener(isCheckbox ? "change" : "input", (ev) => {
    config[key] = isCheckbox ? ev.target.checked : ev.target.value;
    onConfigChange();
  });
}

function initForm() {
  $("f-warp").innerHTML = WARP_OPTIONS.map(([v, t]) =>
    '<option value="' + v + '">' + esc(t) + "</option>").join("");
  buildProtocolRows();
  bindField("f-uuid", "uuid");
  bindField("f-reym", "reym");
  bindField("f-name", "name");
  bindField("f-warp", "warp");
  bindField("f-sub", "subEnabled", true);
  bindField("f-subid", "subid");
  bindField("f-subpt", "subpt");
  bindField("f-agqc", "agqcUDP", true);
  bindField("f-agn", "agn");
  bindField("f-agk", "agk");
  bindField("f-cfip", "cfip");
  bindField("f-cdnym", "cdnym");
  bindField("f-hyjpt", "hyjpt");
  bindField("f-ippz", "ippz");
  bindField("f-oap", "oap", true);

  $("btn-uuid").addEventListener("click", () => {
    config.uuid = crypto.randomUUID();
    $("f-uuid").value = config.uuid;
    onConfigChange();
  });
  // Argo 选择器双向联动：选哪个走 Argo 就打开对应协议、关另外两个
  $("f-argo").addEventListener("change", (ev) => {
    config.argoMode = ev.target.value;
    if (config.argoMode) {
      const st = protoState(config, config.argoMode);
      if (!st.enabled) {
        config.protocols[config.argoMode] = { enabled: true, port: st.port };
      }
      disableOtherArgo(config.argoMode);
    }
    onConfigChange();
  });
  // alns 关闭时 Naiveproxy 一并关闭；开启后恢复可手动打开（不自动开）
  $("f-alns").addEventListener("change", (ev) => {
    config.alns = ev.target.checked;
    if (!config.alns && protoState(config, "nvpt").enabled) {
      config.protocols.nvpt = { enabled: false, port: "" };
    }
    onConfigChange();
  });
  $("btn-agk-eye").addEventListener("click", () => {
    const input = $("f-agk");
    const show = input.type === "password";
    input.type = show ? "text" : "password";
    $("btn-agk-eye").textContent = show ? "隐藏" : "显示";
  });
  $("btn-advanced").addEventListener("click", () => {
    const body = $("advanced-body");
    body.classList.toggle("hidden");
    $("advanced-arrow").textContent = body.classList.contains("hidden") ? "›" : "⌄";
  });

  // 命令预览：编辑 / 解析 / 恢复 / 重置 / curl-wget / 复制 / 部署
  $("command-draft").addEventListener("input", (ev) => {
    commandDraft = ev.target.value;
    $("parse-actions").classList.toggle("hidden", commandDraft === lastGenerated);
  });
  $("btn-parse").addEventListener("click", () => {
    const result = parseCommand(commandDraft);
    if (!result) {
      $("parse-message").textContent = "没认出变量，请粘贴完整的一键命令（变量组 + bash <(...) 形式）。";
      return;
    }
    applyParsedConfig(result, commandDraft);
    let msg = "已解析 " + result.recognized + " 个变量，协议开关和参数已按命令打开并保存。";
    if (result.notes.length) msg += result.notes.join("");
    if (applyParsedConfig.lastNote) msg += applyParsedConfig.lastNote;
    $("parse-message").textContent = msg;
  });
  $("btn-restore").addEventListener("click", () => {
    commandDraft = effectiveCommand();
    lastGenerated = commandDraft;
    $("command-draft").value = commandDraft;
    $("parse-actions").classList.add("hidden");
    $("parse-message").textContent = "";
  });
  $("btn-reset").addEventListener("click", () => {
    showConfirm("重置部署参数？",
      "协议开关、端口和全部参数恢复初始命令，服务器列表和密码不受影响。",
      "重置", () => {
        config = defaultConfig();
        repMode = false;
        commandDraft = effectiveCommand();
        lastGenerated = commandDraft;
        $("parse-message").textContent = "";
        savePreset();
        renderForm();
      });
  });
  $("cmd-curl").addEventListener("click", () => { config.commandType = "curl"; onConfigChange(); });
  $("cmd-wget").addEventListener("click", () => { config.commandType = "wget"; onConfigChange(); });
  $("btn-copy").addEventListener("click", async () => {
    await navigator.clipboard.writeText(commandDraft);
    toast("命令已复制");
  });
  $("btn-rep").addEventListener("click", () => {
    repMode = !repMode;
    renderFormStates();
    syncPreview();
  });
  $("btn-deploy").addEventListener("click", () => {
    const server = selectedServer();
    if (!server) return;
    const problems = validateConfig(config);
    if (problems.length) {
      toast(problems[0]);
      return;
    }
    const names = PROTOCOLS.filter((p) => protoState(config, p.variable).enabled)
      .map((p) => p.title);
    let message = "将部署到 " + displayName(server) + "（" + server.host + "），共 " +
      names.length + " 个协议：" + names.join("、") +
      "。若这台已装过 argosbx，旧节点链接可能失效。";
    if (repMode) message += "本次命令末尾带 rep，按新变量调整并更新脚本。";
    showConfirm(repMode ? "确定要调整并更新吗？" : "确定要一键部署吗？", message,
      repMode ? "开始调整并更新（rep）" : "开始部署",
      () => runCommand(repMode ? "调整并更新（rep）" : "一键部署", commandDraft, null));
  });

  // 维护按钮
  const maintInfo = {
    list: ["查看节点", null],
    res: ["重启服务", "确定要重启这台服务器上的 argosbx 服务吗？重启期间节点会短暂断开。"],
    upx: ["更新 Xray 内核", "确定要更新 Xray 内核吗？更新期间节点会短暂断开。"],
    ups: ["更新 Sing-box 内核", "确定要更新 Sing-box 内核吗？更新期间节点会短暂断开。"],
    upa: ["更新 Argo 内核", "确定要更新 Argo（cloudflared）内核吗？隧道会短暂断开。"],
    del: ["卸载 argosbx", "确定要卸载这台服务器上的 argosbx 吗？所有节点和订阅链接都会失效，此操作不可恢复。"],
  };
  document.querySelectorAll("[data-maint]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const sub = btn.dataset.maint;
      const [title, confirmMsg] = maintInfo[sub];
      const run = () => runCommand(title, maintenanceCommand(sub, config), sub);
      if (confirmMsg) showConfirm("确定要" + title + "吗？", confirmMsg, title, run);
      else run();
    });
  });
}

function applyParsedConfig(result, sourceText) {
  const parsed = result.config;
  applyParsedConfig.lastNote = "";
  if (!parsed.alns && protoState(parsed, "nvpt").enabled) {
    parsed.protocols.nvpt = { enabled: false, port: "" };
    applyParsedConfig.lastNote =
      "Naiveproxy 需要域名 IP 证书 TLS（alns），命令里没开 alns，已自动关闭 Naiveproxy。";
  }
  config = parsed;
  repMode = sourceText.trim().endsWith(" rep");
  commandDraft = effectiveCommand();
  lastGenerated = commandDraft;
  savePreset();
  renderForm();
}

// ---------- SSH 日志窗口 ----------
async function runCommand(title, command, subcommand) {
  const server = selectedServer();
  if (!server) return;
  const runId = crypto.randomUUID();
  currentRun = { runId, title, subcommand, log: "", serverId: server.id };
  $("log-title").textContent = title + " · " + displayName(server);
  $("log-body").textContent = "";
  $("log-links").innerHTML = "";
  $("log-copy-all").classList.add("hidden");
  setLogStatus("running", "执行中");
  $("log-modal").classList.remove("hidden");
  await invoke("ssh_run_stream", {
    runId, server: serverArg(server), command,
  });
}

function setLogStatus(kind, text) {
  const pill = $("log-status");
  pill.className = "status-pill " + kind;
  pill.textContent = text;
}

function finishRun(kind, text) {
  if (kind === "failed") {
    appendLog("\n" + text + "\n");
    setLogStatus("fail", "失败");
  } else {
    setLogStatus("ok", "完成");
  }
  // 提取节点/订阅链接
  const links = extractLinks(currentRun.log);
  if (links.length) {
    $("log-links").innerHTML = links.map((link) =>
      '<button class="link-row" data-link="' + esc(link) + '">' +
      '<span class="link-note">' + esc(annotateLink(link)) + "（点击复制）</span>" +
      '<span class="link-text">' + esc(link) + "</span></button>").join("");
    $("log-copy-all").classList.remove("hidden");
    $("log-copy-all").onclick = async () => {
      await navigator.clipboard.writeText(links.join("\n"));
      toast("全部链接已复制");
    };
    document.querySelectorAll(".link-row").forEach((row) => {
      row.addEventListener("click", async () => {
        await navigator.clipboard.writeText(row.dataset.link);
        toast("链接已复制");
      });
    });
  }
  // 查看节点后恢复原命令进预览（没装过的服务器没有这一行，不动）
  if (kind === "finished" && currentRun.subcommand === "list" &&
      currentRun.serverId === selectedId) {
    const recovered = extractRecoveredCommand(currentRun.log);
    if (recovered) {
      const result = parseCommand(recovered);
      if (result) {
        const keepType = config.commandType;
        applyParsedConfig(result, recovered);
        config.commandType = keepType;
        commandDraft = recovered;
        lastGenerated = recovered;
        $("command-draft").value = recovered;
        savePreset();
        renderFormStates();
        $("parse-message").textContent =
          "已从服务器恢复上次完整命令，协议开关和参数已同步为原设置。";
        appendLog("\n已把原完整命令恢复到部署命令预览。\n");
      }
    }
  }
}

function appendLog(text) {
  const body = $("log-body");
  body.textContent += text;
  body.scrollTop = body.scrollHeight;
}

$("log-close").addEventListener("click", () => $("log-modal").classList.add("hidden"));
$("log-disconnect").addEventListener("click", async () => {
  if (currentRun) await invoke("ssh_cancel", { runId: currentRun.runId });
});

// ---------- 启动 ----------
(async function init() {
  const state = await invoke("load_state");
  servers = Array.isArray(state.servers) ? state.servers : [];
  presets = state.presets && typeof state.presets === "object" ? state.presets : {};
  appearance = typeof state.appearance === "string" ? state.appearance : "system";
  applyAppearance();
  initForm();
  if (servers.length) selectServer(servers[0].id);
  else renderServerList();
  refreshAllStatus();

  await listen("ssh-log", (event) => {
    const { run_id, kind, text } = event.payload;
    if (!currentRun || run_id !== currentRun.runId) return;
    if (kind === "log") {
      currentRun.log += text;
      appendLog(text);
    } else if (kind === "notice") {
      appendLog(text + "\n");
    } else {
      finishRun(kind, text);
    }
  });
})();

// 左右分栏拖动调整（宽度记住）
(function () {
  const sidebar = document.querySelector(".sidebar");
  const splitter = document.getElementById("splitter");
  if (!sidebar || !splitter) return;
  const saved = parseInt(localStorage.getItem("argossh.sidebarWidth") || "", 10);
  if (saved >= 340) sidebar.style.width = saved + "px";
  let dragging = false;
  splitter.addEventListener("mousedown", (e) => { dragging = true; splitter.classList.add("dragging"); e.preventDefault(); });
  window.addEventListener("mousemove", (e) => {
    if (!dragging) return;
    const w = Math.max(340, Math.min(window.innerWidth * 0.62, e.clientX));
    sidebar.style.width = w + "px";
  });
  window.addEventListener("mouseup", () => {
    if (!dragging) return;
    dragging = false; splitter.classList.remove("dragging");
    localStorage.setItem("argossh.sidebarWidth", String(parseInt(sidebar.style.width, 10) || 560));
  });
})();

// 自定义标题栏（无边框，光晕通顶，同 Muse 桌面端效果）
(function () {
  const w = window.__TAURI__ && window.__TAURI__.window && window.__TAURI__.window.getCurrentWindow();
  if (!w) return;
  document.getElementById("tb-min").addEventListener("click", () => w.minimize());
  document.getElementById("tb-max").addEventListener("click", () => w.toggleMaximize());
  document.getElementById("tb-close").addEventListener("click", () => w.close());
})();
