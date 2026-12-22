/**
 * ZonicMe shared site chrome: the top navigation (with the Apps menu and the
 * phone menu), the footer app links, the current-page highlight and the year.
 * Loaded on every page so there is one place that knows how these pieces work.
 */
(function (global) {
  function esc(s) {
    return String(s ?? "")
      .replace(/&/g, "&amp;")
      .replace(/"/g, "&quot;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;");
  }

  function isHomePage() {
    const last = location.pathname.split("/").pop();
    return last === "" || last === "index.html";
  }

  function appsHref() {
    return isHomePage() ? "#applications" : "./#applications";
  }

  function closeMenus() {
    const drop = document.getElementById("appsDrop");
    const btn = document.getElementById("appsBtn");
    const toggle = document.getElementById("gnToggle");
    if (drop) drop.classList.remove("open");
    if (btn) btn.setAttribute("aria-expanded", "false");
    document.documentElement.classList.remove("nav-open");
    if (toggle) {
      toggle.setAttribute("aria-expanded", "false");
      toggle.setAttribute("aria-label", "Open menu");
    }
  }

  function renderNavApps(apps) {
    const menu = document.getElementById("appsMenu");
    if (!menu) return;
    const present = global.ZonicMeAppsStore && global.ZonicMeAppsStore.present;
    menu.innerHTML =
      `<p class="dm-head">The ZonicMe apps</p>` +
      apps
        .map((a) => {
          const kind = present ? present(a).kind : "";
          return `<a role="menuitem" href="${appsHref()}" data-app="${esc(a.id)}"><span class="dm-name">${esc(a.name)}</span>${
            kind ? `<span class="dm-kind">${esc(kind)}</span>` : ""
          }</a>`;
        })
        .join("") +
      `<a role="menuitem" class="dm-all more" href="${appsHref()}">See all apps</a>`;

    menu.querySelectorAll("a").forEach((el) => {
      el.addEventListener("click", (e) => {
        const id = el.getAttribute("data-app");
        closeMenus();
        if (!isHomePage() || !id) return; // elsewhere, the plain link to the home page is right
        e.preventDefault();
        global.dispatchEvent(new CustomEvent("zonic:select-app", { detail: { id } }));
      });
    });
  }

  function renderFooterSiblings(apps) {
    const el = document.getElementById("footerSiblings");
    if (!el) return;
    el.innerHTML = apps
      .filter((a) => a.url)
      .map((a) => `<a href="${esc(a.url)}" target="_blank" rel="noopener noreferrer">${esc(a.name)}</a>`)
      .join("");
  }

  function markCurrentNav() {
    // Links may be written as "about.html" or as "/about": compare them by page name.
    const navKey = (h) => String(h || "").replace(/^\.?\//, "").replace(/\.html$/, "") || "index";
    const here = navKey(location.pathname.split("/").pop());
    document.querySelectorAll(".gn-links > a[href], .gf-col a[href]").forEach((a) => {
      const href = a.getAttribute("href") || "";
      if (/^[a-z]+:/i.test(href) || href.indexOf("#") >= 0) return;
      if (navKey(href) === here) {
        a.classList.add("is-current");
        a.setAttribute("aria-current", "page");
      }
    });
  }

  function bindMenus() {
    const btn = document.getElementById("appsBtn");
    const drop = document.getElementById("appsDrop");
    const toggle = document.getElementById("gnToggle");
    if (btn && drop) {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const open = drop.classList.toggle("open");
        btn.setAttribute("aria-expanded", open ? "true" : "false");
      });
      drop.addEventListener("click", (e) => e.stopPropagation());
    }
    if (toggle) {
      toggle.addEventListener("click", (e) => {
        e.stopPropagation();
        const open = !document.documentElement.classList.contains("nav-open");
        closeMenus();
        if (open) {
          document.documentElement.classList.add("nav-open");
          toggle.setAttribute("aria-expanded", "true");
          toggle.setAttribute("aria-label", "Close menu");
        }
      });
    }
    document.addEventListener("click", (e) => {
      if (e.target.closest && e.target.closest("#gnLinks")) {
        if (e.target.closest("a")) closeMenus();
        return;
      }
      closeMenus();
    });
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape") closeMenus();
    });
    // Leaving phone width with the menu open must not leave the page locked behind it.
    global.addEventListener("resize", () => {
      if (global.innerWidth > 833) document.documentElement.classList.remove("nav-open");
    });
  }

  // A small "Launching soon" tag on the right edge of the public pages (not the admin screens).
  function addLaunchTag() {
    try {
      if (/(analytics|outreach|creative-desk|rewards-admin|admin)\.html$/.test(global.location.pathname) || document.getElementById("launch-soon-tag")) return;
      const tag = document.createElement("div");
      tag.id = "launch-soon-tag"; tag.setAttribute("data-launch-soon", ""); tag.textContent = "Launching soon";
      tag.style.cssText = 'position:fixed;right:0;top:38%;z-index:60;pointer-events:none;-webkit-writing-mode:vertical-rl;writing-mode:vertical-rl;background:rgba(17,17,17,.8);color:#fff;font:600 10px/1 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;letter-spacing:.14em;text-transform:uppercase;padding:10px 5px;border:1px solid rgba(255,255,255,.35);border-right:0;border-radius:6px 0 0 6px;box-shadow:0 1px 6px rgba(0,0,0,.18)';
      const st = document.createElement("style"); st.textContent = "@media print{#launch-soon-tag{display:none!important}}";
      document.head.appendChild(st); document.body.appendChild(tag);
    } catch (e) { /* the tag is not essential */ }
  }

  async function bootChrome() {
    addLaunchTag();
    const yr = document.getElementById("yr");
    if (yr) yr.textContent = new Date().getFullYear();
    bindMenus();
    markCurrentNav();

    let apps = [];
    try {
      const config = await global.ZonicMeAppsStore.loadConfig("./config/apps.json");
      apps = config.apps || [];
      renderNavApps(apps);
      renderFooterSiblings(apps);
      return config;
    } catch (err) {
      console.error("[ZonicMe chrome] boot degraded, using fallback apps", err);
      apps = (global.ZonicMeAppsStore?.FALLBACK?.apps) || [];
      renderNavApps(apps);
      renderFooterSiblings(apps);
      return { apps };
    }
  }

  global.ZonicChrome = { bootChrome, esc, isHomePage, appsHref, closeMenus };
})(typeof window !== "undefined" ? window : globalThis);
