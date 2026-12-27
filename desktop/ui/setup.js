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
  // With Tailscale its address is already among the others.
  $("away").hidden = $("tailscale").hidden = s.addresses.some((a) => /^http:\/\/100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./.test(a));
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
$("get-tailscale").onclick = () => invoke("get_tailscale");
