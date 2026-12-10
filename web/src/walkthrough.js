const demoStages = [
  {
    action: "Read sample note",
    tool: "Sample request",
    result: "Waiting to read #journal",
    detail: "Run the demo to see what the connection can do.",
    status: "",
  },
  {
    action: "Approve sample edit",
    tool: "fieldnote_read_channel",
    result: "Read #journal · revision 1",
    detail: "“Check the tide” is still open.",
    status: "Read #journal. “Check the tide” is still open.",
  },
  {
    action: "Replay demo",
    tool: "fieldnote_update_channel",
    result: "Updated #journal · revision 2",
    detail: "“Check the tide” is marked done.",
    status: "Sample saved. “Check the tide” is done.",
  },
];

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
  const toolName = demo.querySelector("[data-demo-tool-name]");
  const toolResult = demo.querySelector("[data-demo-tool-result]");
  const toolDetail = demo.querySelector("[data-demo-tool-detail]");
  const tasks = demo.querySelectorAll("[data-demo-task]");
  const markdownCheck = demo.querySelector("[data-demo-markdown-check]");
  let phase = 0;

  action.addEventListener("click", () => {
    demo.dataset.scene = "mcp";
    phase = (phase + 1) % demoStages.length;
    const stage = demoStages[phase];
    action.textContent = stage.action;
    status.textContent = stage.status;
    toolName.textContent = stage.tool;
    toolResult.textContent = stage.result;
    toolDetail.textContent = stage.detail;
    const completed = phase === 2;
    for (const task of tasks) task.classList.toggle("checked", completed);
    markdownCheck.textContent = completed ? "x" : " ";
  });
}
