#if DASHBOARD
/// The dashboard's page. It reads `macserv.json` and `live/status.json` every 30 seconds and
/// builds everything with textContent, so nothing in them can add markup or scripts.
let dashboardPage = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:">
<title>Server</title>
<style>
  :root {
    --bg: #f3f3f3; --panel: #ffffff; --text: #1b1b1b; --muted: #5c5c5c; --line: #dcdcdc;
    --good: #107c10; --warn: #9d5d00; --bad: #c42b1c; --off: #6e6e6e;
    --tile-0: #1f5fad; --tile-1: #6b3fa0; --tile-2: #a3336d; --tile-3: #1e6f75;
    --tile-4: #8a5300; --tile-5: #3d6b2a; --tile-6: #474fa3; --tile-7: #9c3d1e;
  }
  @media (prefers-color-scheme: dark) {
    :root { --bg: #1b1b1b; --panel: #262626; --text: #f2f2f2; --muted: #b0b0b0; --line: #3a3a3a;
            --good: #6ccb5f; --warn: #fce100; --bad: #ff99a4; --off: #9a9a9a; }
  }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--text);
         font: 15px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif; }
  main { max-width: 1180px; margin: 0 auto; padding: 32px 24px 48px; }
  header { display: flex; flex-wrap: wrap; align-items: baseline; gap: 8px 24px; margin-bottom: 24px; }
  h1 { font-weight: 300; font-size: 40px; margin: 0; letter-spacing: -0.5px; }
  h2 { font-weight: 400; font-size: 20px; margin: 32px 0 12px; }
  .muted { color: var(--muted); }
  .notice { background: var(--panel); border-left: 4px solid var(--warn); padding: 10px 14px; margin: 0 0 16px; }

  .tiles { display: grid; grid-template-columns: repeat(auto-fill, minmax(176px, 1fr)); gap: 8px; }
  .tile { position: relative; display: flex; flex-direction: column; justify-content: space-between;
          min-height: 128px; padding: 12px 14px; color: #fff; text-decoration: none; border-radius: 4px;
          transition: transform .08s ease-out, outline-color .08s; outline: 2px solid transparent; outline-offset: 2px; }
  .tile:hover { transform: scale(1.02); }
  .tile:focus-visible { outline-color: var(--text); }
  .tile .letter { font-size: 40px; font-weight: 300; line-height: 1; opacity: .9; }
  .tile .name { font-size: 16px; font-weight: 600; }
  .tile .kind { font-size: 12px; opacity: .85; }
  .tile .state { position: absolute; top: 10px; right: 12px; font-size: 12px; background: rgba(0,0,0,.35);
                 padding: 1px 8px 1px 6px; border-radius: 10px; display: flex; align-items: center; gap: 5px; }
  .dot { width: 8px; height: 8px; border-radius: 50%; display: inline-block; flex: none; }
  .tile .dot.up { background: #8ee68a; } .tile .dot.down { background: #ffb3ba; } .tile .dot.unknown { background: #d0d0d0; }

  .status { display: grid; grid-template-columns: repeat(auto-fit, minmax(210px, 1fr)); gap: 8px; }
  .card { background: var(--panel); border-radius: 4px; padding: 14px 16px; }
  .card .label { font-size: 12px; color: var(--muted); text-transform: uppercase; letter-spacing: .4px; }
  .card .value { font-size: 26px; font-weight: 300; margin: 2px 0 6px; }
  .meter { height: 6px; background: var(--line); border-radius: 3px; overflow: hidden; }
  .meter > span { display: block; height: 100%; background: var(--tile-0); border-radius: 3px; }
  .meter.high > span { background: var(--bad); }

  .services { display: flex; flex-wrap: wrap; gap: 8px; list-style: none; padding: 0; margin: 0; }
  .services li { background: var(--panel); border-radius: 4px; padding: 8px 12px; display: flex; align-items: center; gap: 8px; }
  .dot.running { background: var(--good); } .dot.partly { background: var(--warn); }
  .dot.stopped { background: var(--off); } .dot.unknown { background: var(--off); }

  .alerts { list-style: none; padding: 0; margin: 0; display: grid; gap: 8px; }
  .alerts li { background: var(--panel); border-radius: 4px; padding: 10px 14px; border-left: 4px solid var(--off); }
  .alerts li.warning { border-left-color: var(--warn); } .alerts li.critical { border-left-color: var(--bad); }
  .alerts .title { font-weight: 600; }
  footer { margin-top: 40px; font-size: 13px; color: var(--muted); }
</style>
</head>
<body>
<main>
  <header>
    <h1 id="title">Server</h1>
    <span class="muted" id="subtitle"></span>
  </header>
  <div id="notices"></div>
  <section id="groups" aria-live="polite"></section>
  <h2>Server</h2>
  <div class="status" id="status"></div>
  <h2>Services</h2>
  <ul class="services" id="services"></ul>
  <div id="alerts-section" hidden>
    <h2>Alerts</h2>
    <ul class="alerts" id="alerts"></ul>
  </div>
  <footer id="footer">Made by MacServ. This page only shows the server; manage it in MacServ.</footer>
</main>
<script src="dashboard.js"></script>
</body>
</html>
"""#

/// The page's script, a file of its own so the page's Content-Security-Policy allows no inline
/// scripts at all.
let dashboardScript = #"""
"use strict";
const STALE_SECONDS = 180;

function el(tag, attrs, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs || {})) {
    if (key === "class") node.className = value; else node.setAttribute(key, value);
  }
  for (const child of children) node.append(child);
  return node;
}

function bytes(n) {
  const units = ["bytes", "KB", "MB", "GB", "TB"];
  let i = 0;
  while (n >= 1000 && i < units.length - 1) { n /= 1000; i++; }
  return (i >= 3 ? n.toFixed(1) : Math.round(n)) + " " + units[i];
}

function duration(seconds) {
  const days = Math.floor(seconds / 86400), hours = Math.floor(seconds % 86400 / 3600), minutes = Math.floor(seconds % 3600 / 60);
  if (days > 0) return days + (days === 1 ? " day, " : " days, ") + hours + (hours === 1 ? " hour" : " hours");
  if (hours > 0) return hours + (hours === 1 ? " hour, " : " hours, ") + minutes + " min";
  return minutes + " min";
}

function safeURL(url) {
  try { const parsed = new URL(url); return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.href : null; }
  catch { return null; }
}

async function load(path) {
  try {
    const response = await fetch(path, { cache: "no-store" });
    return response.ok ? await response.json() : null;
  } catch { return null; }
}

const tileStates = { up: "Running", down: "Not answering", unknown: "Checking" };
const serviceStates = { running: "Running", partly: "Partly running", stopped: "Stopped", unknown: "Unknown" };

function render(content, status) {
  const now = Date.now() / 1000;
  const title = content && content.title ? content.title : "Server";
  document.getElementById("title").textContent = title;
  document.title = title;

  const notices = document.getElementById("notices");
  notices.replaceChildren();
  if (!status) {
    notices.append(el("p", { class: "notice" }, "The server's status isn't available yet. It's checked every minute."));
  } else if (now - status.time > STALE_SECONDS) {
    notices.append(el("p", { class: "notice" },
      "The status was last checked at " + new Date(status.time * 1000).toLocaleTimeString() + ". Its job may have stopped: open \#(Edition.productName) to check."));
  }

  // Tiles, by group.
  const groups = document.getElementById("groups");
  groups.replaceChildren();
  const tiles = content ? content.tiles : [];
  const states = status ? status.tiles : {};
  for (const group of ["Apps", "Websites"]) {
    const members = tiles.filter(t => t.group === group);
    if (members.length === 0) continue;
    const grid = el("div", { class: "tiles" });
    for (const tile of members) {
      const state = states[tile.id] || "unknown";
      const url = safeURL(tile.url);
      const box = el(url ? "a" : "div", { class: "tile", style: "background: var(--tile-" + (tile.colour % 8) + ")" },
        el("span", { class: "state" }, el("span", { class: "dot " + state, "aria-hidden": "true" }), tileStates[state] || state),
        el("span", { class: "letter", "aria-hidden": "true" }, tile.name.slice(0, 1).toUpperCase()),
        el("span", {}, el("div", { class: "name" }, tile.name), el("div", { class: "kind" }, tile.kind)));
      if (url) { box.href = url; box.setAttribute("aria-label", tile.name + ", " + (tileStates[state] || state)); }
      grid.append(box);
    }
    groups.append(el("h2", {}, group), grid);
  }
  if (tiles.length === 0) {
    groups.append(el("p", { class: "muted" }, "\#(Edition.usesSystemServices ? "No apps or websites yet. Install apps in MacServ's Apps." : "No websites yet. Add one in Web.")"));
  }

  // Server status.
  const cards = document.getElementById("status");
  cards.replaceChildren();
  function card(label, value, detail, fraction) {
    const node = el("div", { class: "card" }, el("div", { class: "label" }, label), el("div", { class: "value" }, value));
    if (fraction !== undefined) {
      const meter = el("div", { class: "meter" + (fraction > 0.9 ? " high" : ""), role: "meter",
                                "aria-valuemin": "0", "aria-valuemax": "100", "aria-valuenow": String(Math.round(fraction * 100)), "aria-label": label },
                       el("span", { style: "width: " + Math.min(100, Math.round(fraction * 100)) + "%" }));
      node.append(meter);
    }
    if (detail) node.append(el("div", { class: "muted" }, detail));
    cards.append(node);
  }
  if (status) {
    card("Up for", duration(status.time - status.boot), "Since " + new Date(status.boot * 1000).toLocaleString());
    const load = status.load[0] / Math.max(1, status.cpus);
    card("Load", Math.round(load * 100) + "%", "Averages " + status.load.map(n => n.toFixed(2)).join(", ") + " on " + status.cpus + " cores", load);
    const memory = status.memory.used / Math.max(1, status.memory.total);
    card("Memory in use", bytes(status.memory.used), "Of " + bytes(status.memory.total), memory);
    const disk = 1 - status.disk.free / Math.max(1, status.disk.total);
    card("Disk free", bytes(status.disk.free), "Of " + bytes(status.disk.total), disk);
  }
  if (content && \#(Edition.usesSystemServices)) {
    card("Updates", content.updates === 0 ? "None" : String(content.updates),
         content.updates === 1 ? "A package can be upgraded in MacServ" : content.updates > 1 ? "Packages can be upgraded in MacServ" : "Everything is up to date");
  }

  // Services.
  const services = document.getElementById("services");
  services.replaceChildren();
  for (const service of content ? content.services : []) {
    const state = status && status.services[service.id] ? status.services[service.id] : "unknown";
    services.append(el("li", {}, el("span", { class: "dot " + state, "aria-hidden": "true" }),
      el("span", {}, service.name + " — " + (serviceStates[state] || state))));
  }

  // Alerts (as of when MacServ last looked).
  const alerts = document.getElementById("alerts");
  alerts.replaceChildren();
  const list = content ? content.alerts : [];
  document.getElementById("alerts-section").hidden = list.length === 0;
  for (const alert of list) {
    const label = { critical: "Problem", warning: "Warning", info: "Note" }[alert.level] || "Note";
    alerts.append(el("li", { class: alert.level }, el("div", { class: "title" }, label + ": " + alert.title), el("div", {}, alert.message)));
  }

  const updated = content && content.updated ? new Date(content.updated) : null;
  document.getElementById("subtitle").textContent = status ? "Checked " + new Date(status.time * 1000).toLocaleTimeString() : "";
  document.getElementById("footer").textContent = "Made by \#(Edition.productName). This page only shows the server; manage it in \#(Edition.productName)." +
    (updated ? " Apps, alerts and updates as of " + updated.toLocaleString() + "." : "");
}

async function refresh() {
  const [content, status] = await Promise.all([load("macserv.json"), load("live/status.json")]);
  render(content, status);
}

refresh();
setInterval(refresh, 30000);
"""#
#endif
