export function startWalkthrough(walkthrough) {
  const demo = walkthrough.querySelector(".demo-window");
  const chat = demo.querySelector(".demo-mcp");
  const progressBar = demo.querySelector(".demo-progress");
  const steps = [...walkthrough.querySelectorAll("[data-step]")];
  const chatStep = walkthrough.querySelector('[data-step="mcp"]');
  const stacked = window.matchMedia("(max-width: 52rem)");
  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  let frame = 0;

  function setScene(scene) {
    if (demo.dataset.scene === scene) return;
    demo.dataset.scene = scene;
    chat.inert = scene !== "mcp";
  }

  function update() {
    frame = 0;
    const viewport = window.innerHeight;
    const bounds = demo.getBoundingClientRect();
    const cue = stacked.matches
      ? Math.min(bounds.bottom + 44, viewport * 0.78)
      : Math.min(bounds.top + bounds.height / 2, viewport * 0.5);
    const positions = steps.map(step => step.getBoundingClientRect().top);
    const active = positions.findLastIndex(top => top <= cue);
    let scene = steps[Math.max(0, active)].dataset.step;
    if (chat.contains(document.activeElement)) {
      const chapter = chatStep.getBoundingClientRect();
      if (chapter.top < viewport && chapter.bottom > 0) scene = "mcp";
    }
    setScene(scene);
    if (!reducedMotion.matches) {
      const span = positions.at(-1) - positions[0];
      const progress = Math.min(1, Math.max(0, (cue - positions[0]) / span));
      progressBar.style.transform = `scaleX(${progress})`;
    }
  }

  function queueUpdate() {
    if (!frame) frame = requestAnimationFrame(update);
  }

  chat.addEventListener("focusout", queueUpdate);
  window.addEventListener("scroll", queueUpdate, { passive: true });
  window.addEventListener("resize", queueUpdate);
  window.addEventListener("pageshow", queueUpdate);
  reducedMotion.addEventListener("change", queueUpdate);
  document.fonts.ready.then(queueUpdate);
  queueUpdate();

  startChecklistDemo(walkthrough, demo, chat, () => setScene("mcp"), reducedMotion);
}

function startChecklistDemo(walkthrough, demo, chat, showChat, reducedMotion) {
  const composer = chat.querySelector("[data-demo-composer]");
  const input = composer.querySelector("textarea");
  const submit = composer.querySelector("button");
  const sendIcon = submit.querySelector("[data-send-icon]");
  const approveLabel = submit.querySelector("[data-approve-label]");
  const thread = chat.querySelector("[data-demo-thread]");
  const prompt = thread.querySelector("[data-demo-prompt]");
  const answer = thread.querySelector("[data-demo-answer]");
  const reply = answer.querySelector("[data-demo-reply]");
  const revision = chat.querySelector("[data-demo-revision]");
  const liveList = chat.querySelector("[data-demo-checklist]");
  const lists = demo.querySelectorAll("[data-demo-checklist]");
  const markdown = demo.querySelector("[data-demo-markdown]");
  const status = walkthrough.querySelector("[data-demo-status]");
  let tasks = initialTasks();
  let pending = null;
  let timer = 0;
  let version = 1;

  function initialTasks() {
    return [{ label: "Pack the kit", checked: true }, { label: "Check the tide", checked: false }];
  }

  function renderChecklist(changed = -1) {
    for (const list of lists) {
      list.replaceChildren(...tasks.map((task, index) => {
        const item = document.createElement("li");
        const check = document.createElement("span");
        const label = document.createElement("span");
        check.className = task.checked ? "demo-check checked" : "demo-check";
        check.setAttribute("aria-hidden", "true");
        label.textContent = task.label;
        item.setAttribute("aria-label", `${task.label}, ${task.checked ? "done" : "to do"}`);
        if (index === changed) item.className = "demo-item-updated";
        item.append(check, label);
        return item;
      }));
    }
    markdown.textContent = "# Coast walk\n\n" + tasks.map(task => `- [${task.checked ? "x" : " "}] ${task.label}`).join("\n");
    revision.textContent = version === 1 ? "Revision 1" : `Updated · Revision ${version}`;
    if (changed >= 0) {
      const item = liveList.children[changed];
      const listBounds = liveList.getBoundingClientRect();
      const itemBounds = item.getBoundingClientRect();
      if (itemBounds.bottom > listBounds.bottom) liveList.scrollTop += itemBounds.bottom - listBounds.bottom;
      if (itemBounds.top < listBounds.top) liveList.scrollTop += itemBounds.top - listBounds.top;
    }
  }

  function setBusy(busy) {
    submit.setAttribute("aria-disabled", String(busy));
    input.readOnly = busy || pending !== null;
  }

  function setApproval(needed) {
    sendIcon.toggleAttribute("hidden", needed);
    approveLabel.hidden = !needed;
    submit.setAttribute("aria-label", needed ? "Approve sample edit" : "Send sample message");
  }

  function respond(message) {
    reply.textContent = message;
    answer.hidden = false;
    status.textContent = message;
    thread.scrollTop = thread.scrollHeight;
  }

  function moveToReply(next) {
    if (reducedMotion.matches) {
      next();
      setBusy(false);
      return;
    }
    setBusy(true);
    timer = window.setTimeout(() => {
      timer = 0;
      next();
      setBusy(false);
    }, 420);
  }

  function requestedChange(message) {
    const adding = /^add\s+(.+)$/i.exec(message);
    if (adding) {
      const label = adding[1].trim();
      if (tasks.some(task => task.label.toLowerCase() === label.toLowerCase())) {
        return { message: `“${label}” is already on the checklist.` };
      }
      return { label, index: tasks.length, add: true };
    }
    const checked = /^(?:check(?: off)?|tick(?: off)?)\s+(.+)$/i.exec(message)?.[1];
    const index = tasks.findIndex(task => task.label.toLowerCase() === message.toLowerCase()
      || task.label.toLowerCase() === checked?.toLowerCase());
    if (index === -1) return { message: "Try “Check the tide” or “Add Pack a rain jacket”." };
    const task = tasks[index];
    if (task.checked) return { message: `“${task.label}” is already checked off.` };
    return { label: task.label, index, add: false };
  }

  input.addEventListener("keydown", event => {
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;
    event.preventDefault();
    composer.requestSubmit();
  });

  composer.addEventListener("submit", event => {
    event.preventDefault();
    if (timer) return;
    if (pending) {
      const { label, index, add } = pending;
      respond("Updating #journal…");
      moveToReply(() => {
        if (add) tasks.push({ label, checked: false });
        else tasks[index].checked = true;
        version++;
        pending = null;
        setApproval(false);
        renderChecklist(index);
        respond(add ? `Added “${label}” to #journal.` : `Checked off “${label}” in #journal.`);
      });
      return;
    }

    const message = input.value.trim().replace(/\s+/g, " ");
    if (!message) {
      input.focus();
      return;
    }
    const change = requestedChange(message);
    prompt.textContent = message;
    prompt.hidden = false;
    input.value = "";
    respond("Reading #journal…");
    moveToReply(() => {
      if (change.message) {
        respond(change.message);
        return;
      }
      pending = change;
      setApproval(true);
      respond(change.add
        ? `Ready to add “${change.label}” to the checklist. Approve the edit to save it.`
        : `Found “${change.label}”. Approve the edit to check it off.`);
    });
  });

  for (const example of walkthrough.querySelectorAll("[data-demo-example]")) {
    example.addEventListener("click", () => {
      if (timer || pending) {
        status.textContent = "Approve the current edit or reset the demo before choosing another message.";
        return;
      }
      showChat();
      input.value = example.dataset.demoExample;
      submit.focus({ preventScroll: true });
    });
  }

  walkthrough.querySelector("[data-demo-reset]").addEventListener("click", () => {
    window.clearTimeout(timer);
    timer = 0;
    tasks = initialTasks();
    pending = null;
    version = 1;
    input.value = "Check the tide";
    prompt.hidden = true;
    answer.hidden = true;
    setApproval(false);
    setBusy(false);
    renderChecklist();
    status.textContent = "Sample checklist reset.";
  });

  renderChecklist();
}
