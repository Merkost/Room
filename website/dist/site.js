(() => {
  "use strict";
  const config = window.ROOM_SITE_CONFIG || {};
  const email = typeof config.publicSupportEmail === "string" ? config.publicSupportEmail.trim() : "";
  const validEmail = /^[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i.test(email);
  if (validEmail) {
    document.querySelectorAll("[data-support-link]").forEach(link => {
      link.href = `mailto:${email}?subject=${encodeURIComponent(document.title.startsWith("Privacy") ? "Room privacy question" : "Room support")}`;
      link.hidden = false;
    });
    document.querySelectorAll("[data-support-pending]").forEach(item => { item.hidden = true; });
  }
  let appStoreURL;
  try {
    const candidate = new URL(config.appStoreURL || "");
    if (candidate.protocol === "https:" && candidate.hostname === "apps.apple.com") appStoreURL = candidate.href;
  } catch { /* A missing URL keeps the honest coming-soon state. */ }
  if (appStoreURL) {
    document.querySelectorAll("[data-store-cta]").forEach(link => {
      link.href = appStoreURL;
      link.textContent = "View on the Mac App Store";
    });
    document.querySelectorAll("[data-release-status]").forEach(item => { item.textContent = "Available on the Mac App Store."; });
  }
  if (typeof config.lastUpdated === "string" && config.lastUpdated.trim()) {
    document.querySelectorAll("[data-updated]").forEach(item => { item.textContent = config.lastUpdated.trim(); });
  }
})();

/* The sample Disk Map. Without script the still picture of the app stays. */
(() => {
  "use strict";
  const root = document.querySelector("[data-diskmap]");
  if (!root) return;
  const colour = { developer: "#8cc0cc", documents: "#b3bbf0", apps: "#e0c25a", media: "#9bc87c", archives: "#d2735f" };
  const room = (name, kind, parts) => ({ name, kind, size: parts.reduce((sum, part) => sum + part[1], 0),
    children: parts.map(([child, size]) => ({ name: child, kind, size, children: [] })) });
  // The same made-up home folder as the screenshots: 430 GB in eight folders.
  const home = { name: "Home", size: 430, children: [
    room("Developer", "developer", [["Other projects", 44], ["atlas", 38], ["sketchbook", 21], ["lantern", 17]]),
    room("Library", "apps", [["Application Support", 41], ["Caches", 22], ["Containers", 19], ["Preferences", 14]]),
    room("Movies", "media", [["Final Cut", 52], ["Screen recordings", 24], ["Clips", 12]]),
    room("Documents", "documents", [["Work", 40], ["Scans", 20], ["Letters", 14]]),
    room("Pictures", "documents", [["Photos Library", 26], ["Exports", 4]]),
    room("Downloads", "archives", [["Installers", 9], ["Archives", 5]]),
    // As the app does, the smallest folders share one room.
    room("Other", "documents", [["Desktop", 5], ["Music", 3]])
  ] };

  const make = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const view = make("div", "dm");
  const bar = make("div", "dm-bar");
  const total = make("p", "dm-total");
  const crumbs = make("div", "dm-crumbs");
  const map = make("div", "dm-map");
  const foot = make("div", "dm-foot");
  const note = make("p");
  const act = make("button", "dm-act");
  act.type = "button";
  note.setAttribute("aria-live", "polite");
  bar.append(total, crumbs);
  foot.append(note, act);
  view.append(bar, map, foot);

  let folder = home;
  let selected = home.children[0];

  /* Squarified treemap: fill the shorter side with a run of items while their shapes keep improving. */
  const layout = (items, width, height) => {
    const scale = (width * height) / items.reduce((sum, item) => sum + item.size, 0);
    const rest = items.map(item => ({ item, area: item.size * scale })).sort((a, b) => b.area - a.area);
    const out = [];
    let x = 0, y = 0, w = width, h = height;
    const worst = (run, side) => {
      const sum = run.reduce((all, entry) => all + entry.area, 0);
      return Math.max(...run.map(entry => {
        const long = (side * side * entry.area) / (sum * sum);
        return Math.max(long, 1 / long);
      }));
    };
    while (rest.length) {
      const side = Math.min(w, h);
      const run = [rest.shift()];
      while (rest.length && worst([...run, rest[0]], side) <= worst(run, side)) run.push(rest.shift());
      const sum = run.reduce((all, entry) => all + entry.area, 0);
      const thick = sum / side;
      let along = 0;
      run.forEach(entry => {
        const length = entry.area / thick;
        out.push(w >= h ? { item: entry.item, x, y: y + along, w: thick, h: length }
                        : { item: entry.item, x: x + along, y, w: length, h: thick });
        along += length;
      });
      if (w >= h) { x += thick; w -= thick; } else { y += thick; h -= thick; }
    }
    return out;
  };

  const describe = () => {
    note.replaceChildren(make("b", "", selected.name), make("span", "", `${selected.size} GB, ${Math.round(selected.size / folder.size * 100)}% of ${folder.name}`));
    const canEnter = selected.children.length > 0;
    act.hidden = !canEnter && folder === home;
    act.textContent = canEnter ? "Step inside" : "Back to Home";
    map.querySelectorAll(".dm-room").forEach(button => button.setAttribute("aria-pressed", String(button.dataset.name === selected.name)));
  };

  const place = () => {
    const width = map.clientWidth || 1000, height = map.clientHeight || 440;
    layout(folder.children, width, height).forEach(box => {
      const button = map.querySelector(`[data-name="${CSS.escape(box.item.name)}"]`);
      Object.assign(button.style, { left: `${box.x / width * 100}%`, top: `${box.y / height * 100}%`, width: `${box.w / width * 100}%`, height: `${box.h / height * 100}%` });
      button.classList.toggle("tiny", box.w < 130 || box.h < 60);
    });
  };

  const show = (next, focus) => {
    folder = next;
    selected = [...folder.children].sort((a, b) => b.size - a.size)[0];
    total.replaceChildren(`${folder.size} GB `, make("span", "", `in ${folder.name}`));
    crumbs.replaceChildren(...(folder === home ? [home] : [home, folder]).map(step => {
      const button = make("button", "", step.name);
      button.type = "button";
      if (step === folder) button.setAttribute("aria-current", "true");
      else button.addEventListener("click", () => show(step, true));
      return button;
    }));
    map.replaceChildren(...folder.children.map(item => {
      const button = make("button", "dm-room");
      button.type = "button";
      button.dataset.name = item.name;
      button.style.setProperty("--kind", colour[item.kind]);
      const title = make("strong");
      title.append(make("i"), make("em", "", item.name));
      button.append(title, make("span", "", `${item.size} GB`));
      button.setAttribute("aria-label", `${item.name}, ${item.size} gigabytes${item.children.length ? ". Press again to step inside" : ""}`);
      button.addEventListener("click", () => {
        if (selected === item && item.children.length) show(item, true);
        else { selected = item; describe(); }
      });
      return button;
    }));
    place();
    describe();
    if (focus) map.querySelector('[aria-pressed="true"]')?.focus({ preventScroll: true });
    if (!window.matchMedia("(prefers-reduced-motion: reduce)").matches && map.animate) {
      map.animate([{ opacity: 0.2, transform: "scale(.97)" }, { opacity: 1, transform: "scale(1)" }], { duration: 320, easing: "cubic-bezier(.23,1,.32,1)" });
    }
  };

  act.addEventListener("click", () => { if (selected.children.length) show(selected, true); else show(home, true); });
  view.addEventListener("keydown", event => { if (event.key === "Escape" && folder !== home) show(home, true); });
  root.replaceChildren(view);
  show(home, false);
  window.addEventListener("resize", place, { passive: true });
})();

/* Motion. Nothing is hidden while waiting for script: parts rise as they arrive, once. */
(() => {
  "use strict";
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)");
  const wide = window.matchMedia("(min-width: 901px)");
  const ease = "cubic-bezier(.23,1,.32,1)";
  const canMove = "IntersectionObserver" in window && Element.prototype.animate;

  if (canMove && !reduce.matches) {
    const observer = new IntersectionObserver(entries => {
      let order = 0;
      entries.forEach(entry => {
        if (!entry.isIntersecting) return;
        observer.unobserve(entry.target);
        const parts = entry.target.matches(".section-head,.split-words") ? Array.from(entry.target.children) : [entry.target];
        parts.forEach(part => {
          part.animate([{ opacity: 0.15, transform: "translateY(24px)" }, { opacity: 1, transform: "none" }],
            { duration: 640, easing: ease, delay: order++ * 70, fill: "backwards" });
        });
      });
    }, { rootMargin: "0px 0px -8% 0px", threshold: 0.05 });
    document.querySelectorAll("[data-rise],.faq-list details,.help-group,.contact-section,.policy-copy section").forEach(node => observer.observe(node));
    document.querySelectorAll(".hero-words>*,.document-heading>*").forEach((node, index) => {
      node.animate([{ opacity: 0, transform: "translateY(18px)" }, { opacity: 1, transform: "none" }], { duration: 600, easing: ease, delay: index * 90, fill: "backwards" });
    });
  }

  const story = document.querySelector("[data-story]");
  const steps = story ? Array.from(story.querySelectorAll("[data-step]")) : [];
  const states = story ? Array.from(story.querySelectorAll("[data-state]")) : [];
  const hero = document.querySelector(".hero-shot");
  let queued = false;
  const update = () => {
    queued = false;
    if (hero) {
      // The app settles into place as the page starts to move.
      const lift = reduce.matches ? 0 : Math.max(0, 1 - window.scrollY / (window.innerHeight * 0.7));
      hero.style.transform = `scale(${1 - lift * 0.035})`;
    }
    if (!story) return;
    if (wide.matches) story.dataset.live = ""; else delete story.dataset.live;
    const middle = window.innerHeight / 2;
    let current = 0, nearest = Infinity;
    steps.forEach((step, index) => {
      const box = step.getBoundingClientRect();
      const distance = Math.abs(box.top + box.height / 2 - middle);
      if (distance < nearest) { nearest = distance; current = index; }
    });
    steps.forEach((step, index) => step.toggleAttribute("data-current", index === current));
    states.forEach((image, index) => image.classList.toggle("on", index === current));
  };
  const schedule = () => { if (!queued) { queued = true; window.requestAnimationFrame(update); } };
  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", schedule, { passive: true });
  reduce.addEventListener("change", schedule);
  wide.addEventListener("change", schedule);
  update();
})();
