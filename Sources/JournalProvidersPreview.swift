// Enhance only explicit provider links. Source text, cmark positions and
// ordinary Markdown remain untouched. All labels come from the note itself.
enum JournalProviderPreview {
    static let style = """
    .journal-link { text-decoration: none; font-weight: 520; color: var(--ink); }
    .journal-link::before { content: attr(data-provider); color: var(--accent);
      font-size: .84em; font-weight: 600; margin-inline-end: .65em; }
    .journal-link::after { content: " ↗"; color: var(--accent); font-size: .85em; }
    .journal-link:hover, .journal-group summary:hover { text-decoration: underline; }
    .journal-link small { font-weight: 400; color: var(--muted); }
    .journal-group { margin: .25em 0; }
    .journal-group summary { color: var(--accent); cursor: pointer; font-size: .9em; font-weight: 550; }
    .journal-group summary:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
    .journal-group .journal-link, .journal-group span { display: block; margin: .25em 0 .25em 1em; }
    .journal-group .journal-link::before { content: none; }
    .journal-group span { font-size: .9em; color: var(--muted); }
    @media print { .journal-group > * { display: block; } }
    """

    static let script = #"""
    globalThis.fieldnoteProviderLinks = () => {
      const hosts = {
        Spotify: ["open.spotify.com", "spotify.link"],
        Strava: ["strava.com", "www.strava.com", "strava.app.link"],
        Hevy: ["hevy.com", "www.hevy.com", "hevyapp.com"]
      };
      for (const a of document.querySelectorAll('a[title="Spotify"],a[title="Strava"],a[title="Hevy"]')) {
        if (a.protocol !== 'https:' || !hosts[a.title].includes(a.hostname) || a.children.length) continue;
        a.classList.add("journal-link");
        a.dataset.provider = a.title;
        const [name, ...details] = a.textContent.split(" · ");
        if (details.length) {
          const rest = document.createElement("small");
          rest.textContent = " · " + details.join(" · ");
          a.replaceChildren(name, rest);
        }
      }
      const group = label => {
        const container = document.createElement("details");
        container.className = "journal-group";
        const summary = document.createElement("summary");
        summary.textContent = label;
        container.append(summary);
        return container;
      };
      for (const p of document.querySelectorAll("p:has(> a.journal-link)")) {
        const nodes = Array.from(p.childNodes).filter(n => n.nodeName !== "BR" && n.textContent.trim());
        if (nodes.length < 2) continue;
        if (nodes.every(n => n.dataset?.provider === "Spotify")) {
          const songs = group("Spotify · " + nodes.length + " tracks");
          songs.append(...nodes);
          p.replaceChildren(songs);
        } else if (nodes[0].dataset?.provider === "Hevy" &&
                   nodes.slice(1).every(n => n.nodeType === Node.TEXT_NODE && n.textContent.trimStart().startsWith("• "))) {
          const exercises = group("Exercises");
          for (const line of nodes.slice(1)) {
            const row = document.createElement("span");
            row.textContent = line.textContent.trim().slice(2);
            exercises.append(row);
          }
          p.replaceChildren(nodes[0], exercises);
        }
      }
    };
    globalThis.fieldnoteProviderLinks();
    """#
}
