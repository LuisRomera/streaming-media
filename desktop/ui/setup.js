"use strict";
const { invoke } = window.__TAURI__.core;
const $ = (id) => document.getElementById(id);
const screens = ["choice", "client", "server"];

let folders = [];
/** What the running server uses, to know if there is something to apply. */
let applied = "";

const chosen = () => JSON.stringify([folders, Number($("port").value)]);

function go(name) {
  for (const s of screens) $(s).hidden = s !== name;
  if (name === "client") $("address").focus();
}

function complain(text) {
  $("problem").textContent = text || "";
  $("problem").hidden = !text;
  if (text) $("problem").scrollIntoView({ block: "nearest" });
}

/** Runs something that may take a while; meanwhile nothing else can be pressed. */
async function busy(button, label, work) {
  const before = button.textContent;
  complain();
  button.textContent = label;
  document.body.inert = true;
  try {
    return await work();
  } catch (e) {
    complain(String(e));
  } finally {
    button.textContent = before;
    document.body.inert = false;
    changed();
  }
}

function changed() {
  const live = !$("live").hidden;
  const same = applied === chosen();
  $("apply").textContent = live ? "Apply" : "Start";
  $("apply").hidden = live && same;
  $("apply").disabled = !folders.length;
  $("apply").className = live ? "" : "main";
  $("open").hidden = !live || !same;
}

function drawFolders(missing = []) {
  $("folders").replaceChildren(
    ...folders.map((path) => {
      const item = document.createElement("li");
      const name = document.createElement("span");
      name.textContent = path;
      name.title = path;
      item.append(name);
      if (missing.includes(path)) {
        const note = document.createElement("em");
        note.textContent = "Not available";
        item.append(note);
      }
      const remove = document.createElement("button");
      remove.type = "button";
      remove.className = "plain";
      remove.textContent = "Remove";
      remove.setAttribute("aria-label", `Remove ${path}. Its files stay where they are.`);
      remove.onclick = () => {
        folders = folders.filter((f) => f !== path);
        drawFolders(missing);
        changed();
      };
      item.append(remove);
      return item;
    }),
  );
}

async function refresh() {
  const s = await invoke("status");
  folders = s.folders;
  $("port").value = s.port;
  $("address").value = s.address ? s.address.replace(/\/$/, "") : "";
  $("autostart").checked = s.autostart;
  $("version").textContent = `Version ${s.version}`;
  $("live").hidden = !s.running;
  $("ffmpeg").hidden = s.ffmpeg;
  $("addresses").replaceChildren(
    ...s.addresses.map((a) => {
      const link = document.createElement("button");
      link.type = "button";
      link.className = "link";
      link.textContent = a;
      link.onclick = () => invoke("open_address");
      return link;
    }),
  );
  if (!s.addresses.length) $("addresses").textContent = "This computer isn't connected to any network";
  $("sharing").hidden = s.mode !== "client" || !s.address?.startsWith("http:");
  $("share").checked = s.shared.length > 0;
  $("shared").hidden = !s.shared.length;
  if (s.shared.length) $("shared").querySelector("b").textContent = s.shared[0];
  $("password").textContent = s.password ?? "The one you chose in Settings. ";
  if (s.running && !s.password) {
    const forgot = document.createElement("button");
    forgot.type = "button";
    forgot.className = "link";
    forgot.textContent = "I forgot it";
    forgot.onclick = () =>
      busy(forgot, "Making a new one…", async () => {
        await invoke("new_password");
        await refresh();
      });
    $("password").append(forgot);
  }
  applied = s.running ? chosen() : "";
  drawFolders(s.missing);
  changed();
  if (s.problem) complain(s.problem);
  return s;
}

for (const b of document.querySelectorAll("[data-go]"))
  b.onclick = () => {
    complain();
    go(b.dataset.go);
  };

$("client").onsubmit = (e) => {
  e.preventDefault();
  busy(e.submitter ?? $("client").querySelector(".main"), "Connecting…", () =>
    invoke("connect", { address: $("address").value }),
  );
};

$("server").onsubmit = (e) => {
  e.preventDefault();
  busy($("apply"), "Starting…", async () => {
    await invoke("serve", { folders, port: Number($("port").value) || 0 });
    await refresh();
  });
};

$("add").onclick = async () => {
  const path = await invoke("choose_folder");
  if (path && !folders.includes(path)) folders.push(path);
  drawFolders();
  changed();
};
$("port").oninput = changed;
$("open").onclick = () => busy($("open"), "Opening…", () => invoke("open_library"));
$("autostart").onchange = async (e) => {
  try {
    await invoke("set_autostart", { on: e.target.checked });
  } catch (error) {
    e.target.checked = !e.target.checked;
    complain(String(error));
  }
};

refresh().then(
  (s) => go(s.mode === "none" ? "choice" : s.mode),
  (e) => complain(String(e)),
);

$("share").onchange = async (e) => {
  complain();
  try {
    await invoke("share", { on: e.target.checked });
  } catch (error) {
    complain(String(error));
  }
  await refresh();
};

async function refreshVpn() {
  const v = await invoke("vpn_state");
  $("vpn").hidden = false;
  $("vpn-state").textContent = !v.installed ? "" : v.connected ? "Connected" : v.signed_in ? "Disconnected" : "Signed out";
  $("vpn-state").className = v.connected ? "on" : "";
  $("vpn-about").textContent = !v.installed
    ? "It puts your server and your devices in the same private network wherever they are. Sign in with Google, Apple, Microsoft or GitHub, with the same account in all of them."
    : !v.signed_in
      ? "Open Tailscale and sign in with Google, Apple, Microsoft or GitHub, with the same account as in your devices."
      : v.connected && !v.nodes.length
        ? "There are no exit nodes. Any computer can be one: turn it on in its Tailscale."
        : "With an exit node, everything goes out to the Internet through that computer.";
  const button = $("vpn-button");
  button.textContent = !v.installed ? "Get Tailscale" : v.connected ? "Disconnect" : "Connect";
  button.hidden = v.installed && !v.signed_in;
  button.onclick = () =>
    v.installed ? busy(button, v.connected ? "Disconnecting…" : "Connecting…", () => invoke("vpn_connect", { on: !v.connected })).then(refreshVpn) : invoke("get_tailscale");
  $("exit").hidden = !v.connected || !v.nodes.length;
  $("node").replaceChildren(
    new Option("None", ""),
    ...v.nodes.map((n) => Object.assign(new Option(n.online ? n.name : `${n.name} (off)`, n.name, false, n.in_use), { disabled: !n.online && !n.in_use })),
  );
}
$("node").onchange = async (e) => {
  complain();
  $("node").disabled = true;
  try {
    await invoke("vpn_exit_node", { name: e.target.value || null });
  } catch (error) {
    complain(String(error));
  }
  $("node").disabled = false;
  refreshVpn().catch(() => {});
};
refreshVpn().catch((e) => complain(String(e)));
// It can also be changed in Tailscale itself.
window.addEventListener("focus", () => document.body.inert || refreshVpn().catch(() => {}));
