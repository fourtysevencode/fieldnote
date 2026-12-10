import "./style.css";
import "./walkthrough.css";
import { startWalkthrough } from "./walkthrough.js";

const page = document.querySelector("#content");
const onAccount = /^\/account\/?$/.test(window.location.pathname);
const template = document.querySelector(onAccount ? "#account" : "#landing");
page.append(template.content.cloneNode(true));

if (onAccount) {
  document.title = "Your account — Fieldnote";
  document.querySelector(".account-link").setAttribute("aria-current", "page");
  startAccount();
} else {
  document.body.classList.add("landing-page");
  const walkthrough = document.querySelector("[data-walkthrough]");
  const landingAnchor = ["#features", "#chatgpt-demo"].includes(window.location.hash);
  if (landingAnchor) document.getElementById(window.location.hash.slice(1)).scrollIntoView();
  startWalkthrough(walkthrough);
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
    if (!response.ok) throw new Error("Account request failed", { cause: response.status });
  }

  async function fetchSession() {
    const response = await fetch("/api/account/session", { cache: "no-store" });
    if (response.status === 401) return null;
    if (!response.ok) throw new Error("Account unavailable");
    return { ...await response.json(), mcpURL: response.headers.get("X-Fieldnote-MCP-URL") };
  }

  function connectionRow(grant, channels, saved = false) {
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
      ? `${scope} · Read and write until ${writeExpiry.toLocaleString()}`
      : `${scope} · Read only`;
    const management = grant.mode === "edit" && grant.manageLibrary ? " · Can manage library" : "";
    const expiry = new Date(grant.expiresAt);
    summary.textContent = Number.isFinite(expiry.getTime())
      ? `${level}${management} · Connection ends ${expiry.toLocaleDateString()}`
      : level + management;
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
    const editor = accessEditor(grant, channels, name.textContent, async () => {
      const session = await fetchSession();
      const updated = session?.grants.find(item => item.id === grant.id);
      if (!updated) throw new Error("Connection unavailable");
      if (!row.isConnected) return;
      const restoreFocus = document.activeElement === document.body || row.contains(document.activeElement);
      const replacement = connectionRow(updated, session.channels ?? [], true);
      row.replaceWith(replacement);
      if (restoreFocus) replacement.querySelector("summary").focus();
    });
    details.append(name, summary);
    if (saved) {
      const confirmation = document.createElement("p");
      confirmation.className = "grant-confirmation";
      confirmation.id = `grant-confirmation-${grant.id}`;
      confirmation.textContent = "Access saved.";
      editor.open = true;
      const toggle = editor.querySelector("summary");
      toggle.setAttribute("aria-describedby", confirmation.id);
      function clearConfirmation() {
        confirmation.hidden = true;
        toggle.removeAttribute("aria-describedby");
      }
      editor.addEventListener("change", clearConfirmation);
      editor.addEventListener("submit", clearConfirmation);
      details.append(confirmation);
    }
    details.append(editor);
    row.append(details, button);
    return row;
  }

  function accessEditor(grant, channels, name, refreshGrant) {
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
      ...(grant.mode === "edit" ? [["keep", "Keep current expiry"]] : []),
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
    const manageLabel = document.createElement("label");
    const manage = document.createElement("input");
    manage.type = "checkbox";
    manage.checked = grant.manageLibrary === true && grant.mode === "edit";
    manageLabel.append(manage, " Allow this app to create and manage servers and channels, including Trash.");
    form.append(manageLabel);
    function visibleFields() {
      duration.parentElement.hidden = access.value === "read";
      selection.hidden = scope.value === "all";
      manageLabel.hidden = access.value !== "write" || scope.value !== "all";
      if (manageLabel.hidden) manage.checked = false;
    }
    access.addEventListener("change", visibleFields);
    scope.addEventListener("change", visibleFields);
    visibleFields();

    const save = document.createElement("button");
    save.className = "button secondary";
    save.textContent = "Save access";
    const feedback = document.createElement("p");
    feedback.className = "grant-feedback";
    feedback.setAttribute("role", "status");
    feedback.id = `grant-feedback-${grant.id}`;
    duration.setAttribute("aria-describedby", feedback.id);
    const actions = document.createElement("div");
    actions.className = "grant-actions";
    actions.append(save, feedback);
    form.append(actions);
    form.addEventListener("submit", async event => {
      event.preventDefault();
      if (save.disabled) return;
      const selected = scope.value === "all" ? [] : [...selection.querySelectorAll("input:checked")].map(choice => choice.value);
      if (scope.value === "selected" && (!selected.length || selected.length > 100)) {
        feedback.textContent = "Choose between 1 and 100 channels, or select all channels.";
        return;
      }
      save.disabled = true;
      feedback.textContent = "Saving access…";
      try {
        await mutate("access", {
          id: grant.id, mode: access.value, scope: scope.value, duration: duration.value,
          channels: selected, manageLibrary: manage.checked,
        });
      } catch (error) {
        const needsExpiry = error.cause === 409 && access.value === "write" && duration.value === "keep";
        feedback.textContent = needsExpiry
          ? "The previous write permission is no longer active. Choose a new expiry and save again."
          : "Could not update this connection. Try again.";
        save.disabled = false;
        if (document.activeElement === document.body) (needsExpiry ? duration : save).focus();
        return;
      }
      try {
        await refreshGrant();
      } catch {
        feedback.textContent = "Access saved. Reload this page to see the current permissions.";
        save.disabled = false;
        if (document.activeElement === document.body) save.focus();
      }
    });
    details.append(toggle, form);
    return details;
  }

  async function load(success) {
    try {
      const session = await fetchSession();
      if (!session) {
        signedIn.hidden = true;
        signedOut.hidden = false;
        const failedSignIn = new URLSearchParams(location.search).has("error");
        message(success || (failedSignIn ? "Sign-in could not be completed. Try again." : ""));
        return;
      }
      const { account, grants, channels = [], mcpURL } = session;
      document.querySelector("#account-name").textContent = account.name || account.email || "Fieldnote account";
      const email = document.querySelector("#account-email");
      email.textContent = account.name ? account.email || "" : "";
      email.hidden = !email.textContent;
      connectionList.replaceChildren(...grants.map(grant => connectionRow(grant, channels)));
      document.querySelector("#no-connections").hidden = grants.length > 0;
      endpoint.hidden = !mcpURL;
      document.querySelector("#mcp-url").textContent = mcpURL || "";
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
