const checkPrompt = "Check the tide";
const addPrompt = "Add Pack a rain jacket";

const chatFrames = [
  { at: 0, draft: checkPrompt, revision: 1 },
  { at: 0.14, prompt: checkPrompt, reply: "Checking #journal…", revision: 1 },
  { at: 0.27, prompt: checkPrompt, reply: "I found “Check the tide”. I’ll check it off.", revision: 1 },
  { at: 0.4, prompt: checkPrompt, reply: "“Check the tide” is checked off in #journal.", revision: 2 },
  {
    at: 0.54, draft: addPrompt, prompt: checkPrompt,
    reply: "“Check the tide” is checked off in #journal.", revision: 2,
  },
  { at: 0.67, prompt: addPrompt, reply: "I’ll add “Pack a rain jacket” as a new task.", revision: 2 },
  { at: 0.8, prompt: addPrompt, reply: "Added “Pack a rain jacket” to #journal.", revision: 3 },
];

export function startWalkthrough(walkthrough) {
  const demo = walkthrough.querySelector(".demo-window");
  const progressBar = demo.querySelector(".demo-progress");
  const steps = [...walkthrough.querySelectorAll("[data-step]")];
  const chatIndex = steps.findIndex(step => step.dataset.step === "mcp");
  const caption = steps[chatIndex].querySelector(".walkthrough-mcp-copy");
  const stacked = window.matchMedia("(max-width: 52rem)");
  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  const renderChat = checklistRenderer(demo);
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

    const pin = stacked.matches ? bounds.bottom : bounds.top;
    const end = positions[chatIndex + 1] - Math.max(cue - pin, caption.offsetHeight);
    const chatProgress = (pin - positions[chatIndex]) / Math.max(1, end - positions[chatIndex]);
    renderChat(chatFrames.findLast(state => state.at <= chatProgress) ?? chatFrames[0]);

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
  update();
}

function checklistRenderer(demo) {
  const draft = demo.querySelector("[data-demo-draft]");
  const thread = demo.querySelector("[data-demo-thread]");
  const prompt = demo.querySelector("[data-demo-prompt]");
  const answer = demo.querySelector("[data-demo-answer]");
  const reply = demo.querySelector("[data-demo-reply]");
  const revision = demo.querySelector("[data-demo-revision]");
  const lists = demo.querySelectorAll("[data-demo-checklist]");
  const markdown = demo.querySelector("[data-demo-markdown]");
  let previous;

  return state => {
    if (state === previous) return;
    draft.textContent = state.draft ?? "Message ChatGPT";
    draft.classList.toggle("is-placeholder", !state.draft);
    prompt.textContent = state.prompt ?? "";
    prompt.hidden = !state.prompt;
    reply.textContent = state.reply ?? "";
    answer.hidden = !state.reply;

    if (state.revision !== previous?.revision) {
      const tasks = [
        { label: "Pack the kit", checked: true },
        { label: checkPrompt, checked: state.revision >= 2 },
      ];
      if (state.revision === 3) tasks.push({ label: "Pack a rain jacket", checked: false });

      const changed = state.revision > previous?.revision ? state.revision - 1 : -1;
      for (const list of lists) {
        list.replaceChildren(...tasks.map(({ label, checked }, index) => {
          const item = document.createElement("li");
          const check = document.createElement("span");
          check.className = checked ? "demo-check checked" : "demo-check";
          if (index === changed) item.className = "demo-item-updated";
          item.append(check, label);
          return item;
        }));
        list.scrollTop = changed >= 0 ? list.scrollHeight : 0;
      }
      markdown.textContent = "# Coast walk\n\n" + tasks.map(({ label, checked }) => `- [${checked ? "x" : " "}] ${label}`).join("\n");
      revision.textContent = state.revision === 1 ? "Revision 1" : `Updated · Revision ${state.revision}`;
    }
    thread.scrollTop = thread.scrollHeight;
    previous = state;
  };
}
