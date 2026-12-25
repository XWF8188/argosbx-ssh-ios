// ArgoSSH 逻辑层：与 iOS 版 DeployConfig/CommandBuilder/ServerStatus 对齐
"use strict";

const PROTOCOLS = [
  { variable: "vlpt", title: "Vless-tcp-reality-enc", group: "Xray 协议" },
  { variable: "xhpt", title: "Vless-xhttp-reality-enc", group: "Xray 协议" },
  { variable: "vxpt", title: "Vless-xhttp-enc", group: "Xray 协议" },
  { variable: "vwpt", title: "Vless-ws-enc", group: "Xray 协议" },
  { variable: "xupt", title: "Vless-xhttp-tls-UDP", group: "Xray 协议" },
  { variable: "xcpt", title: "Vless-xhttp-tls-TCP/UDP", group: "Xray 协议" },
  { variable: "vmpt", title: "Vmess-ws", group: "Sing-box 协议" },
  { variable: "hypt", title: "Hysteria2", group: "Sing-box 协议" },
  { variable: "tupt", title: "Tuic", group: "Sing-box 协议" },
  { variable: "anpt", title: "AnyTLS", group: "Sing-box 协议" },
  { variable: "snpt", title: "Snell-v6", group: "Sing-box 协议" },
  { variable: "nvpt", title: "Naiveproxy", group: "Sing-box 协议" },
  { variable: "arpt", title: "Any-reality", group: "Sing-box 协议" },
  { variable: "sspt", title: "Shadowsocks-2022", group: "Sing-box 协议" },
  { variable: "sopt", title: "Socks5", group: "Sing-box 协议" },
];

const WARP_OPTIONS = [
  ["", "不套 WARP（服务器本地 IP 出站）"],
  ["s", "Sing-box 套 WARP IPv4+IPv6，Xray 本地 IP"],
  ["s4", "Sing-box 套 WARP IPv4，Xray 本地 IP"],
  ["s6", "Sing-box 套 WARP IPv6，Xray 本地 IP"],
  ["x", "Sing-box 本地 IP，Xray 套 WARP IPv4+IPv6"],
  ["x4", "Sing-box 本地 IP，Xray 套 WARP IPv4"],
  ["x6", "Sing-box 本地 IP，Xray 套 WARP IPv6"],
  ["s4x4", "Sing-box + Xray 同时套 WARP IPv4"],
  ["s4x6", "Sing-box 套 WARP IPv4，Xray 套 WARP IPv6"],
  ["s6x4", "Sing-box 套 WARP IPv6，Xray 套 WARP IPv4"],
  ["s6x6", "Sing-box + Xray 同时套 WARP IPv6"],
  ["sx4", "Sing-box 套 WARP IPv4+IPv6，Xray 套 WARP IPv4"],
  ["sx6", "Sing-box 套 WARP IPv4+IPv6，Xray 套 WARP IPv6"],
  ["s4x", "Sing-box 套 WARP IPv4，Xray 套 WARP IPv4+IPv6"],
  ["s6x", "Sing-box 套 WARP IPv6，Xray 套 WARP IPv4+IPv6"],
  ["sx", "Sing-box + Xray 同时套 WARP IPv4+IPv6"],
];

const ARGO_VARS = ["vwpt", "vmpt", "vxpt"];

function defaultConfig() {
  return {
    protocols: {},
    uuid: "", reym: "apple.com", name: "", warp: "",
    subEnabled: false, subid: "", subpt: "",
    argoMode: "", agn: "", agk: "", agqcUDP: false,
    cfip: "", cdnym: "", alns: false, hyjpt: "", ippz: "", oap: false,
    commandType: "curl",
  };
}

function protoState(config, variable) {
  return config.protocols[variable] || { enabled: false, port: "" };
}
function enabledVars(config) {
  return PROTOCOLS.map((p) => p.variable).filter((v) => protoState(config, v).enabled);
}
function anyEnabled(config, vars) {
  return vars.some((v) => protoState(config, v).enabled);
}

const SCRIPT_CURL = "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)";
const SCRIPT_WGET = "bash <(wget -qO- https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)";
function scriptCommand(config) {
  return config.commandType === "wget" ? SCRIPT_WGET : SCRIPT_CURL;
}
function shellQuoted(value) {
  return "'" + String(value).replace(/'/g, "'\\''") + "'";
}
function isValidPort(text) {
  const t = String(text).trim();
  if (t === "") return true;
  if (!/^\d+$/.test(t)) return false;
  const v = parseInt(t, 10);
  return v >= 1 && v <= 65535;
}

function validateConfig(config) {
  const problems = [];
  const enabled = enabledVars(config);
  if (enabled.length === 0) problems.push("至少选一个协议才能部署。");
  for (const v of enabled) {
    if (!isValidPort(protoState(config, v).port)) {
      const title = (PROTOCOLS.find((p) => p.variable === v) || {}).title || v;
      problems.push(title + " 的端口不对：留空是随机端口，填就填 1-65535 的数字。");
    }
  }
  if (config.subEnabled && !isValidPort(config.subpt)) {
    problems.push("订阅端口不对：留空是随机端口，填就填 1-65535 的数字。");
  }
  if (config.argoMode && !protoState(config, config.argoMode).enabled) {
    const title = (PROTOCOLS.find((p) => p.variable === config.argoMode) || {}).title || config.argoMode;
    problems.push("Argo 隧道选的是 " + title + "，但这个协议还没启用，先把上面的 " + title + " 开关打开。");
  }
  if (config.argoMode === "vxpt" && (!config.agn.trim() || !config.agk.trim())) {
    problems.push("Vless-xhttp-enc 的 Argo 隧道只支持固定隧道，固定域名（agn）和 Token（agk）都要填。");
  }
  return problems;
}

function variableAssignments(config) {
  const pairs = [];
  for (const v of enabledVars(config)) {
    pairs.push([v, protoState(config, v).port.trim()]);
  }
  const add = (k, val) => {
    const t = String(val || "").trim();
    if (t) pairs.push([k, t]);
  };
  add("warp", config.warp);
  add("uuid", config.uuid);
  if (anyEnabled(config, ["vlpt", "xhpt", "arpt"])) add("reym", config.reym);
  if (anyEnabled(config, ["vmpt", "xcpt", "vwpt", "vxpt"])) add("cfip", config.cfip);
  if (config.alns) pairs.push(["alns", "y"]);
  if (protoState(config, "hypt").enabled) add("hyjpt", config.hyjpt);
  if (anyEnabled(config, ["vmpt", "vwpt", "vxpt"])) add("cdnym", config.cdnym);
  add("name", config.name);
  add("ippz", config.ippz);
  if (config.subEnabled) {
    pairs.push(["sub", "y"]);
    add("subid", config.subid);
    add("subpt", config.subpt);
  }
  if (config.argoMode) {
    pairs.push(["argo", config.argoMode]);
    pairs.push(["agqc", config.agqcUDP ? "y" : ""]);
    add("agn", config.agn);
    add("agk", config.agk);
  }
  if (config.oap) pairs.push(["oap", "y"]);
  return pairs.map(([k, v]) => k + "=" + shellQuoted(v)).join(" ");
}

function deployCommand(config) {
  const vars = variableAssignments(config);
  return vars ? vars + " " + scriptCommand(config) : scriptCommand(config);
}

function maintenanceCommand(subcommand, config) {
  if (subcommand === "list" && (config.ippz === "4" || config.ippz === "6")) {
    return "ippz=" + shellQuoted(config.ippz) + " " + scriptCommand(config) + " list";
  }
  return scriptCommand(config) + " " + subcommand;
}

// ---------- 命令反解析（同 iOS CommandParser） ----------
function parseCommand(text) {
  let head = text;
  const idx = text.indexOf("bash <(");
  if (idx >= 0) head = text.slice(0, idx);
  const re = /([A-Za-z_][A-Za-z0-9_]*)=('(?:[^']|'\\'')*'|"[^"]*"|[^\s]*)/g;
  const vars = [];
  let m;
  while ((m = re.exec(head)) !== null) {
    let value = m[2];
    if (value.length >= 2 && value.startsWith("'") && value.endsWith("'")) {
      value = value.slice(1, -1).replace(/'\\''/g, "'");
    } else if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.slice(1, -1);
    }
    vars.push([m[1], value]);
  }
  const known = new Set([
    ...PROTOCOLS.map((p) => p.variable),
    "warp", "uuid", "reym", "cfip", "alns", "hyjpt", "cdnym", "name", "ippz",
    "sub", "subid", "subpt", "argo", "agqc", "agn", "agk", "oap",
  ]);
  const recognized = vars.filter(([k]) => known.has(k));
  if (recognized.length === 0) return null;

  const config = defaultConfig();
  const notes = [];
  if (text.includes("wget -qO-")) config.commandType = "wget";
  else if (text.includes("curl -Ls")) config.commandType = "curl";

  for (const [key, value] of recognized) {
    if (PROTOCOLS.some((p) => p.variable === key)) {
      config.protocols[key] = { enabled: true, port: value };
      continue;
    }
    switch (key) {
      case "warp": config.warp = value; break;
      case "uuid": config.uuid = value; break;
      case "reym": config.reym = value; break;
      case "cfip": config.cfip = value; break;
      case "alns": config.alns = value !== ""; break;
      case "hyjpt": config.hyjpt = value; break;
      case "cdnym": config.cdnym = value; break;
      case "name": config.name = value; break;
      case "ippz": config.ippz = value; break;
      case "sub": config.subEnabled = true; break;
      case "subid": config.subid = value; config.subEnabled = true; break;
      case "subpt": config.subpt = value; config.subEnabled = true; break;
      case "argo": config.argoMode = value; break;
      case "agqc": config.agqcUDP = value === "y"; break;
      case "agn": config.agn = value; break;
      case "agk": config.agk = value; break;
      case "oap": config.oap = value !== ""; break;
    }
  }
  const trio = ARGO_VARS.filter((v) => protoState(config, v).enabled);
  if (trio.length > 1) {
    const keep = trio.includes(config.argoMode) ? config.argoMode : trio[0];
    for (const v of trio) {
      if (v !== keep) config.protocols[v] = { enabled: false, port: "" };
    }
    const title = (PROTOCOLS.find((p) => p.variable === keep) || {}).title || keep;
    notes.push("三个隧道协议互斥，已只保留 " + title + "。");
    if (!config.argoMode) config.argoMode = keep;
  }
  if (config.argoMode && PROTOCOLS.some((p) => p.variable === config.argoMode)
      && !protoState(config, config.argoMode).enabled) {
    const st = protoState(config, config.argoMode);
    config.protocols[config.argoMode] = { enabled: true, port: st.port };
  }
  return { config, recognized: recognized.length, notes };
}

function extractRecoveredCommand(log) {
  for (const line of log.split("\n")) {
    const marker = "上次输入的完整脚本：";
    const idx = line.indexOf(marker);
    if (idx < 0) continue;
    const command = line.slice(idx + marker.length).trim();
    if (command.includes("argosbx.sh") && parseCommand(command)) return command;
  }
  return null;
}

// ---------- 链接提取与注释（同 iOS LinkExtractor） ----------
const LINK_SCHEMES = ["vless", "vmess", "hysteria2", "hy2", "tuic", "anytls",
  "ss", "socks5", "socks", "snell", "naive+https", "trojan"];

function extractLinks(text) {
  const pattern = new RegExp(
    "(?:(?:" + LINK_SCHEMES.map((s) => s.replace("+", "\\+")).join("|") +
    ")://[^\\s\"'<>\\[\\]{}|]+|https?://[^\\s\"'<>\\[\\]{}|]+)", "g");
  const found = [];
  const seen = new Set();
  let m;
  while ((m = pattern.exec(text)) !== null) {
    let link = m[0];
    while (link.length && "，。；、,.);".includes(link[link.length - 1])) {
      link = link.slice(0, -1);
    }
    if (link.includes("raw.githubusercontent.com")) continue;
    if (link.includes("yonggekkk.github.io")) continue;
    if (link.includes("github.com/yonggekkk")) continue;
    if (link.endsWith(".sh")) continue;
    if (link.startsWith("http://") || link.startsWith("https://")) {
      const lower = link.toLowerCase();
      const isSub = lower.includes("sub") || lower.endsWith(".txt") ||
        lower.endsWith(".json") || lower.endsWith(".yaml") || lower.endsWith(".yml");
      if (!isSub) continue;
    }
    if (!seen.has(link)) {
      seen.add(link);
      found.push(link);
    }
  }
  return found;
}

function annotateLink(link) {
  if (link.startsWith("http://") || link.startsWith("https://")) {
    let file = "", port = "";
    try {
      const u = new URL(link);
      file = u.pathname.split("/").filter(Boolean).pop() || "";
      port = u.port;
    } catch (e) { /* ignore */ }
    let kind = "订阅链接";
    const lf = file.toLowerCase();
    if (lf === "jhsub.txt") kind = "聚合订阅";
    else if (lf === "sbox.json") kind = "Sing-box 订阅";
    else if (lf === "clash.yaml" || lf === "clash.yml") kind = "Clash 订阅";
    const parts = [kind];
    if (port) parts.push("端口 " + port);
    if (file) parts.push(file);
    return parts.join(" · ");
  }
  const scheme = (link.split("://")[0] || "").toLowerCase();
  const names = {
    vless: "VLESS", vmess: "VMess", hysteria2: "Hysteria2", hy2: "Hysteria2",
    tuic: "TUIC", anytls: "AnyTLS", ss: "Shadowsocks", socks5: "Socks5",
    socks: "Socks5", snell: "Snell", "naive+https": "NaiveProxy", trojan: "Trojan",
  };
  const parts = [names[scheme] || scheme.toUpperCase()];
  if (scheme === "vmess") {
    try {
      const json = JSON.parse(atob(link.slice("vmess://".length)));
      if (json.port) parts.push("端口 " + json.port);
      if (json.net) parts.push(json.net);
      if (json.host && (json.host.includes("trycloudflare") || json.host.includes("cfargotunnel"))) {
        parts.push("Argo 隧道");
      }
      if (json.ps) parts.push(json.ps);
    } catch (e) { /* ignore */ }
    return parts.join(" · ");
  }
  try {
    const u = new URL(link.replace("naive+https://", "https://"));
    if (u.port) {
      const p = parseInt(u.port, 10);
      parts.push(p === 443 || p === 80 ? p + " 端口" : "端口 " + p);
    }
    const q = {};
    u.searchParams.forEach((v, k) => { q[k.toLowerCase()] = v; });
    if (q.type) parts.push(q.type);
    if (q.security) parts.push(q.security);
    const hostText = [u.hostname, q.host || "", q.sni || ""].join(" ");
    if (hostText.includes("trycloudflare") || hostText.includes("cfargotunnel")) {
      parts.push("Argo 隧道");
    }
    if (u.hash) parts.push(decodeURIComponent(u.hash.slice(1)));
  } catch (e) { /* ignore */ }
  return parts.join(" · ");
}

// ---------- VPS 状态探针与解析（同 iOS ServerStatus） ----------
const PROBE_COMMAND = [
  'os=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")',
  '[ -z "$os" ] && os=$(uname -sr)',
  'echo "os=$os"',
  'echo "uptime=$(cut -d. -f1 /proc/uptime)"',
  "echo \"load=$(cut -d' ' -f1-3 /proc/loadavg)\"",
  'echo "cores=$(grep -c ^processor /proc/cpuinfo)"',
  "awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{print \"mem=\" t \" \" a}' /proc/meminfo",
  "df -Pk / | awk 'NR==2{print \"disk=\" $2 \" \" $3}'",
  'echo "cpu1=$(head -1 /proc/stat)"',
  "awk 'NR>2{gsub(\":\",\"\",$1); if($1!=\"lo\"){rx+=$2; tx+=$10}} END{printf \"net1=%.0f %.0f\\n\", rx, tx}' /proc/net/dev",
  "sleep 1",
  'echo "cpu2=$(head -1 /proc/stat)"',
  "awk 'NR>2{gsub(\":\",\"\",$1); if($1!=\"lo\"){rx+=$2; tx+=$10}} END{printf \"net2=%.0f %.0f\\n\", rx, tx}' /proc/net/dev",
].join("\n");

function parseStatus(output) {
  const st = {
    osName: "", uptimeSeconds: 0, load1: 0, load5: 0, load15: 0, cores: 0,
    cpuPercent: 0, memTotalKB: 0, memAvailableKB: 0, diskTotalKB: 0, diskUsedKB: 0,
    netRxPerSec: 0, netTxPerSec: 0, netRxTotal: 0, netTxTotal: 0,
  };
  let cpu1 = [], cpu2 = [], net1 = [], net2 = [];
  for (const line of output.split("\n")) {
    const eq = line.indexOf("=");
    if (eq < 0) continue;
    const key = line.slice(0, eq);
    const value = line.slice(eq + 1).trim();
    const numbers = value.split(/\s+/).map(Number).filter((n) => !Number.isNaN(n));
    switch (key) {
      case "os": st.osName = value; break;
      case "uptime": st.uptimeSeconds = Math.trunc(numbers[0] || 0); break;
      case "load":
        if (numbers.length >= 3) { st.load1 = numbers[0]; st.load5 = numbers[1]; st.load15 = numbers[2]; }
        break;
      case "cores": st.cores = Math.trunc(numbers[0] || 0); break;
      case "mem":
        if (numbers.length >= 2) { st.memTotalKB = numbers[0]; st.memAvailableKB = numbers[1]; }
        break;
      case "disk":
        if (numbers.length >= 2) { st.diskTotalKB = numbers[0]; st.diskUsedKB = numbers[1]; }
        break;
      case "cpu1": cpu1 = value.split(/\s+/).slice(1).map(Number); break;
      case "cpu2": cpu2 = value.split(/\s+/).slice(1).map(Number); break;
      case "net1": net1 = value.split(/\s+/).map(Number); break;
      case "net2": net2 = value.split(/\s+/).map(Number); break;
    }
  }
  if (cpu1.length >= 5 && cpu2.length >= 5) {
    const total1 = cpu1.reduce((a, b) => a + b, 0);
    const total2 = cpu2.reduce((a, b) => a + b, 0);
    const idle1 = cpu1[3] + cpu1[4];
    const idle2 = cpu2[3] + cpu2[4];
    const diff = total2 - total1;
    if (diff > 0) {
      const busy = 1 - (idle2 - idle1) / diff;
      st.cpuPercent = Math.min(Math.max(busy * 100, 0), 100);
    }
  }
  if (net1.length >= 2 && net2.length >= 2) {
    st.netRxPerSec = Math.max(net2[0] - net1[0], 0);
    st.netTxPerSec = Math.max(net2[1] - net1[1], 0);
    st.netRxTotal = net2[0];
    st.netTxTotal = net2[1];
  }
  st.memUsedKB = Math.max(st.memTotalKB - st.memAvailableKB, 0);
  st.memPercent = st.memTotalKB > 0 ? (st.memUsedKB / st.memTotalKB) * 100 : 0;
  st.diskPercent = st.diskTotalKB > 0 ? (st.diskUsedKB / st.diskTotalKB) * 100 : 0;
  return st;
}

function formatBytes(bytes) {
  const units = ["B", "K", "M", "G", "T"];
  let value = bytes, unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  if (unit === 0) return Math.trunc(value) + " B";
  return value >= 100
    ? Math.round(value) + " " + units[unit]
    : value.toFixed(1) + " " + units[unit];
}
function formatKB(kb) { return formatBytes(kb * 1024); }
function uptimeText(seconds) {
  const days = Math.floor(seconds / 86400);
  const hours = Math.floor((seconds % 86400) / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  if (days > 0) return days + " 天 " + hours + " 小时";
  if (hours > 0) return hours + " 小时 " + minutes + " 分";
  return minutes + " 分钟";
}
