const sampleChat = {
  idle: { button: "Send sample message", reply: "", status: "" },
  reading: { button: "Reading sample note…", reply: "Reading #journal…", status: "Reading the sample channel." },
  ready: {
    button: "Approve sample edit",
    reply: "I found “Check the tide” in #journal. Ready to mark it done.",
    status: "ChatGPT found the unchecked task. Approve the sample edit to mark it done.",
  },
  writing: { button: "Updating sample note…", reply: "Updating #journal…", status: "Applying the approved edit." },
  saved: {
    button: "Replay demo",
    reply: "Done. “Check the tide” is now checked off in #journal.",
    status: "Fieldnote updated to revision 2. “Check the tide” is done.",
  },
};

export function startWalkthrough(walkthrough) {
  const demo = walkthrough.querySelector(".demo-window");
  const progressBar = demo.querySelector(".demo-progress");
  const steps = [...walkthrough.querySelectorAll("[data-step]")];
  const stacked = window.matchMedia("(max-width: 52rem)");
  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  let frame = 0;

  function update() {
    frame = 0;
    const viewport = window.innerHeight;
    const bounds = demo.getBoundingClientRect();
    const cue = stacked.matches
      ? Math.min(bounds.bottom + 44, viewport * 0.78)
      : Math.min(bounds.top + bounds.height / 2, viewport * 0.5);
    const positions = steps.map(step => step.getBoundingClientRect().top);
    const active = positions.findLastIndex(top => top <= cue);
    const scene = steps[Math.max(0, active)].dataset.step;
    if (demo.dataset.scene !== scene) demo.dataset.scene = scene;
    if (!reducedMotion.matches) {
      const span = positions.at(-1) - positions[0];
      const progress = Math.min(1, Math.max(0, (cue - positions[0]) / span));
      progressBar.style.transform = `scaleX(${progress})`;
    }
  }

  function queueUpdate() {
    if (!frame) frame = requestAnimationFrame(update);
  }

  window.addEventListener("scroll", queueUpdate, { passive: true });
  window.addEventListener("resize", queueUpdate);
  window.addEventListener("pageshow", queueUpdate);
  reducedMotion.addEventListener("change", queueUpdate);
  document.fonts.ready.then(queueUpdate);
  queueUpdate();

  const action = walkthrough.querySelector("[data-demo-action]");
  const status = walkthrough.querySelector("[data-demo-status]");
  const chat = demo.querySelector(".demo-mcp");
  const reply = chat.querySelector("[data-demo-reply]");
  const revision = chat.querySelector("[data-demo-revision]");
  const tasks = demo.querySelectorAll("[data-demo-task]");
  const markdownCheck = demo.querySelector("[data-demo-markdown-check]");
  let phase = "idle";

  function showPhase(next) {
    phase = next;
    const stage = sampleChat[phase];
    const busy = phase === "reading" || phase === "writing";
    const completed = phase === "saved";
    chat.dataset.chatState = phase;
    action.textContent = stage.button;
    action.setAttribute("aria-disabled", String(busy));
    reply.textContent = stage.reply;
    status.textContent = stage.status;
    revision.textContent = completed ? "Updated · Revision 2" : "Revision 1";
    for (const task of tasks) task.classList.toggle("checked", completed);
    markdownCheck.textContent = completed ? "x" : " ";
  }

  action.addEventListener("click", async () => {
    if (phase === "reading" || phase === "writing") return;
    demo.dataset.scene = "mcp";
    const sending = phase !== "ready";
    if (!reducedMotion.matches) {
      showPhase(sending ? "reading" : "writing");
      await new Promise(resolve => setTimeout(resolve, 420));
    }
    showPhase(sending ? "ready" : "saved");
  });
}
