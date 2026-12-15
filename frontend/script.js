// Small, dependency-free behaviour: appearance switch, tab sets, copy button.

(() => {
  const root = document.documentElement;

  // Appearance: system (default) / light / dark, like Settings › General › Appearance.
  const themeButtons = document.querySelectorAll("[data-theme-choice]");
  const applyTheme = (choice) => {
    if (choice === "light" || choice === "dark") root.dataset.theme = choice;
    else delete root.dataset.theme;
    themeButtons.forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.themeChoice === choice)));
    try {
      if (choice === "system") localStorage.removeItem("sh-theme");
      else localStorage.setItem("sh-theme", choice);
    } catch (e) { /* storage may be blocked; the switch still works for this visit */ }
  };
  applyTheme(root.dataset.theme || "system");
  themeButtons.forEach((b) => b.addEventListener("click", () => applyTheme(b.dataset.themeChoice)));

  // Accessible tab sets: the popover tabs and the main window rail.
  const wireTabs = (tablist, vertical) => {
    const tabs = [...tablist.querySelectorAll('[role="tab"]')];
    const select = (tab, focus) => {
      tabs.forEach((t) => {
        const on = t === tab;
        t.setAttribute("aria-selected", String(on));
        t.tabIndex = on ? 0 : -1;
        const panel = document.getElementById(t.getAttribute("aria-controls"));
        if (panel) panel.hidden = !on;
      });
      if (focus) tab.focus();
    };
    tabs.forEach((tab, i) => {
      tab.addEventListener("click", () => select(tab, false));
      tab.addEventListener("keydown", (e) => {
        const next = vertical ? ["ArrowDown", "ArrowRight"] : ["ArrowRight"];
        const prev = vertical ? ["ArrowUp", "ArrowLeft"] : ["ArrowLeft"];
        let j = null;
        if (next.includes(e.key)) j = (i + 1) % tabs.length;
        else if (prev.includes(e.key)) j = (i - 1 + tabs.length) % tabs.length;
        else if (e.key === "Home") j = 0;
        else if (e.key === "End") j = tabs.length - 1;
        if (j !== null) { e.preventDefault(); select(tabs[j], true); }
      });
    });
  };
  document.querySelectorAll('.tabs[role="tablist"]').forEach((t) => wireTabs(t, false));
  document.querySelectorAll('.rail[role="tablist"]').forEach((t) => wireTabs(t, true));

  // Menu bar clock: the visitor's own local time, like the real macOS menu bar.
  // Ticks on the minute boundary, so it never shows a stale minute.
  const clock = document.getElementById("menubar-clock");
  if (clock) {
    const fmt = new Intl.DateTimeFormat(undefined, { weekday: "short", hour: "numeric", minute: "2-digit" });
    const tick = () => {
      const now = new Date();
      clock.textContent = fmt.format(now).replace(",", "");
      clock.dateTime = now.toISOString();
      setTimeout(tick, 60000 - (now.getSeconds() * 1000 + now.getMilliseconds()) + 50);
    };
    tick();
    // Background tabs throttle timers; catch up as soon as the page is visible again.
    document.addEventListener("visibilitychange", () => { if (!document.hidden) clock.textContent = fmt.format(new Date()).replace(",", ""); });
  }

  // Copy a command to the clipboard; the label confirms in words, not colour.
  document.querySelectorAll("[data-copy]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const text = document.getElementById(btn.dataset.copy)?.textContent ?? "";
      try {
        await navigator.clipboard.writeText(text);
        btn.textContent = "Copied";
      } catch (e) {
        btn.textContent = "Select + copy";
      }
      setTimeout(() => { btn.textContent = "Copy"; }, 1600);
    });
  });
})();
