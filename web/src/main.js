import "./style.css";
import "./walkthrough.css";

const page = document.querySelector("#content");
const onAccount = /^\/account\/?$/.test(window.location.pathname);
const template = document.querySelector(onAccount ? "#account" : "#landing");
page.append(template.content.cloneNode(true));

if (onAccount) {
  document.title = "Your account — Fieldnote";
  document.querySelector(".account-link").setAttribute("aria-current", "page");
  startAccount();
} else {
  const walkthrough = document.querySelector("[data-walkthrough]");
  if (window.location.hash === "#features") walkthrough.scrollIntoView();
  startWalkthrough(walkthrough);
}

function startWalkthrough(walkthrough) {
  const demo = walkthrough.querySelector(".demo-window");
  const steps = [...walkthrough.querySelectorAll("[data-step]")];
  const stacked = window.matchMedia("(max-width: 52rem)");
  let frame = 0;

  function update() {
    frame = 0;
    const viewport = window.innerHeight;
    const bounds = demo.getBoundingClientRect();
    const cue = stacked.matches
      ? Math.min(bounds.bottom + 40, viewport * 0.8)
      : Math.min(bounds.top + bounds.height / 2, viewport * 0.48);
    const step = steps.findLast(item => item.getBoundingClientRect().top <= cue) ?? steps[0];
    if (demo.dataset.scene !== step.dataset.step) demo.dataset.scene = step.dataset.step;
  }

  function queueUpdate() {
    if (!frame) frame = requestAnimationFrame(update);
  }

  window.addEventListener("scroll", queueUpdate, { passive: true });
  window.addEventListener("resize", queueUpdate);
  window.addEventListener("pageshow", queueUpdate);
  queueUpdate();
}

function startAccount() {
  const status = document.querySelector("#account-status");
  const signedIn = document.querySelector("#signed-in");
  const signedOut = document.querySelector("#signed-out");
  const connectionList = document.querySelector("#connections");
  const signOut = document.querySelector("#sign-out");
  const endpoint = document.querySelector("#endpoint");
  const copy = document.querySelector("#copy-endpoint");

  function message(text) {
    status.textContent = text;
    status.hidden = !text;
  }

  async function mutate(action, data) {
    const response = await fetch(`/api/account/${action}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(data),
    });
    if (!response.ok) throw new Error("Account request failed");
  }

  function connectionRow(grant, channels) {
    const row = document.createElement("li");
    const details = document.createElement("div");
    const name = document.createElement("strong");
    const summary = document.createElement("p");
    const button = document.createElement("button");
    name.textContent = grant.clientName || "Connected app";
    const count = grant.channels?.length ?? 0;
    const scope = grant.channels?.includes("*") ? "All channels" : `${count} ${count === 1 ? "channel" : "channels"}`;
    const writeExpiry = new Date(grant.writeExpiresAt);
    const level = grant.mode === "edit" && Number.isFinite(writeExpiry.getTime())
      ? `${scope} · Edit until ${writeExpiry.toLocaleString()}`
      : `${scope} · Read only`;
    const expiry = new Date(grant.expiresAt);
    summary.textContent = Number.isFinite(expiry.getTime())
      ? `${level} · Connection ends ${expiry.toLocaleDateString()}`
      : level;
    button.className = "button secondary";
    button.type = "button";
    button.textContent = "Disconnect";
    button.setAttribute("aria-label", `Disconnect ${name.textContent}`);
    button.addEventListener("click", async () => {
      button.disabled = true;
      try {
        await mutate("revoke", { id: grant.id });
        await load(`${name.textContent} disconnected.`);
        document.querySelector("#connections-title").setAttribute("tabindex", "-1");
        document.querySelector("#connections-title").focus();
      } catch {
        message("Could not disconnect this app. Try again.");
        button.disabled = false;
      }
    });
    details.append(name, summary, accessEditor(grant, channels, name.textContent));
    row.append(details, button);
    return row;
  }

  function accessEditor(grant, channels, name) {
    const details = document.createElement("details");
    const toggle = document.createElement("summary");
    toggle.textContent = "Change access";
    toggle.setAttribute("aria-label", `Change access for ${name}`);
    const form = document.createElement("form");
    form.className = "grant-editor";
    function select(label, options) {
      const wrapper = document.createElement("label");
      wrapper.textContent = label;
      const field = document.createElement("select");
      for (const [value, text] of options) field.add(new Option(text, value));
      wrapper.append(field);
      form.append(wrapper);
      return field;
    }

    const access = select("Access", [["write", "Read and write"], ["read", "Read only"]]);
    access.value = grant.mode === "edit" ? "write" : "read";
    const duration = select("Write access expires", [
      ["connection", "When this connection ends"], ["day", "After 24 hours"], ["hour", "After one hour"],
    ]);
    const scope = select("Channels", [["all", "All channels, including future channels"], ["selected", "Specific channels"]]);
    scope.value = grant.channels.includes("*") ? "all" : "selected";
    const selection = document.createElement("fieldset");
    const legend = document.createElement("legend");
    legend.textContent = "Specific channels";
    selection.append(legend);
    for (const channel of channels) {
      const label = document.createElement("label");
      const choice = document.createElement("input");
      choice.type = "checkbox";
      choice.value = channel.id;
      choice.checked = grant.channels.includes(channel.id);
      label.append(choice, document.createTextNode(channel.title || "Untitled"));
      selection.append(label);
    }
    form.append(selection);
    function visibleFields() {
      duration.parentElement.hidden = access.value === "read";
      selection.hidden = scope.value === "all";
    }
    access.addEventListener("change", visibleFields);
    scope.addEventListener("change", visibleFields);
    visibleFields();

    const save = document.createElement("button");
    save.className = "button secondary";
    save.textContent = "Save access";
    form.append(save);
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const selected = scope.value === "all" ? [] : [...selection.querySelectorAll("input:checked")].map(choice => choice.value);
      if (scope.value === "selected" && (!selected.length || selected.length > 100)) {
        message("Choose between 1 and 100 channels, or select all channels.");
        return;
      }
      save.disabled = true;
      try {
        await mutate("access", { id: grant.id, mode: access.value, scope: scope.value, duration: duration.value, channels: selected });
        await load(`Access updated for ${name}.`);
      } catch {
        message("Could not update this connection. Try again.");
        save.disabled = false;
      }
    });
    details.append(toggle, form);
    return details;
  }

  async function load(success) {
    try {
      const response = await fetch("/api/account/session", { cache: "no-store" });
      if (response.status === 401) {
        signedIn.hidden = true;
        signedOut.hidden = false;
        const failedSignIn = new URLSearchParams(location.search).has("error");
        message(success || (failedSignIn ? "Sign-in could not be completed. Try again." : ""));
        return;
      }
      if (!response.ok) throw new Error("Account unavailable");
      const { account, grants, channels = [] } = await response.json();
      document.querySelector("#account-name").textContent = account.name || account.email || "Fieldnote account";
      const email = document.querySelector("#account-email");
      email.textContent = account.name ? account.email || "" : "";
      email.hidden = !email.textContent;
      connectionList.replaceChildren(...grants.map(grant => connectionRow(grant, channels)));
      document.querySelector("#no-connections").hidden = grants.length > 0;
      const url = response.headers.get("X-Fieldnote-MCP-URL");
      endpoint.hidden = !url;
      document.querySelector("#mcp-url").textContent = url || "";
      signedOut.hidden = true;
      signedIn.hidden = false;
      message(success || "");
    } catch {
      message("Fieldnote accounts are temporarily unavailable. Reload to try again.");
    }
  }

  signOut.addEventListener("click", async () => {
    signOut.disabled = true;
    try {
      await mutate("logout", {});
      await load("Signed out.");
      if (!signedOut.hidden) signedOut.querySelector("a").focus();
    } catch {
      message("Could not sign out. Try again.");
    } finally {
      signOut.disabled = false;
    }
  });

  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(document.querySelector("#mcp-url").textContent);
      message("MCP URL copied.");
    } catch {
      message("Could not copy the URL. Select and copy it directly.");
    }
  });

  void load();
}
