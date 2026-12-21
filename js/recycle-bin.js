/**
 * ZonicMe hub — Recycle bin panel.
 * Anything an admin removes is copied by the database first and kept for 30
 * days. This panel lists those copies and puts a record back with one tap.
 */
(function (global) {
  "use strict";

  function el(tag, text, style) {
    var node = document.createElement(tag);
    if (text) node.textContent = text;
    if (style) node.setAttribute("style", style);
    return node;
  }

  function kind(table) {
    var words = String(table || "").replace(/_/g, " ").trim();
    return words ? words.charAt(0).toUpperCase() + words.slice(1) : "Record";
  }

  function day(value) {
    var d = new Date(value);
    if (isNaN(d.getTime())) return "";
    return d.toLocaleDateString("en-GB", { day: "numeric", month: "short", year: "numeric" });
  }

  var busy = false;

  async function render(root, note) {
    if (!root) return;
    var client = global.ZonicSupabase;
    root.textContent = "";
    root.appendChild(el("h2", "Recycle bin", "margin:0 0 8px;font-size:1.1rem"));
    var intro = el("p", "", "margin:0 0 10px");
    intro.className = "hint";
    root.appendChild(intro);
    var status = el("p", note || "", "font-weight:600;margin:0 0 10px");
    status.setAttribute("role", "status");
    status.setAttribute("data-recycle-note", "");
    root.appendChild(status);

    if (!client) {
      intro.textContent = "The recycle bin could not be loaded.";
      return;
    }
    var res;
    try {
      res = await client.rpc("recycle_list");
    } catch (_) {
      res = { error: true };
    }
    if (res.error || !res.data) {
      intro.textContent = "The recycle bin could not be loaded. Please try again.";
      return;
    }
    var data = res.data;
    var days = data.retention_days || 30;
    var notice = data.notice_days || 3;
    intro.textContent =
      "Anything an admin removes is kept here for " + days + " days. Restore puts it back exactly as it was. " +
      "The super admin gets a note " + notice + " days before anything leaves for good.";
    if (!data.ok) {
      root.appendChild(el("p", "Only an administrator can open the recycle bin."));
      return;
    }
    var items = data.items || [];
    var due = items.filter(function (i) { return i.due; }).length;
    if (due > 0) {
      var warn = el(
        "div",
        (due === 1 ? "1 item leaves" : due + " items leave") + " the recycle bin for good within " + notice +
          " days. Restore or keep anything that is still needed.",
        "border:1px solid rgba(214,138,0,.6);background:rgba(214,138,0,.14);border-radius:10px;padding:10px 12px;margin:0 0 10px"
      );
      warn.setAttribute("role", "alert");
      root.appendChild(warn);
    }
    if (!items.length) {
      var empty = el("p", "Nothing has been removed in the last " + days + " days.");
      empty.setAttribute("data-recycle-empty", "");
      root.appendChild(empty);
      return;
    }
    items.forEach(function (item) {
      var box = el("div", "", "border:1px solid rgba(128,128,128,.35);border-radius:12px;padding:14px;margin-top:10px");
      box.setAttribute("data-recycle-item", String(item.id));
      box.appendChild(el("div", item.label || "Record", "font-weight:600;overflow-wrap:anywhere"));
      box.appendChild(el(
        "p",
        kind(item.source_table) + " · removed " + day(item.removed_at) + (item.removed_by_email ? " by " + item.removed_by_email : ""),
        "margin:4px 0 0;font-size:.9em;opacity:.8"
      ));
      box.appendChild(el(
        "p",
        (item.days_left > 0
          ? item.days_left + (item.days_left === 1 ? " day left" : " days left")
          : "Leaving soon, once the super admin has had the note") +
          (item.linked > 0 ? " · " + item.linked + (item.linked === 1 ? " linked record comes" : " linked records come") + " back with it" : ""),
        "margin:4px 0 0;font-size:.9em;opacity:.8"
      ));
      var row = el("div", "", "display:flex;flex-wrap:wrap;gap:8px;margin-top:10px");
      function button(label, cls, run) {
        var b = el("button", label, "min-height:42px");
        b.type = "button";
        if (cls) b.className = cls;
        b.addEventListener("click", async function () {
          if (busy) return;
          busy = true;
          b.disabled = true;
          var message;
          try {
            var out = await run();
            if (out.error || !out.data) message = "That did not work. Please try again.";
            else if (!out.data.ok) message = out.data.message || "That did not work. Please try again.";
            else message = out.data.days ? "Kept for " + out.data.days + " more days." : "Restored. " + (item.label || "The record") + " is back where it was.";
          } catch (_) {
            message = "That did not work. Please check your connection and try again.";
          }
          busy = false;
          render(root, message);
        });
        row.appendChild(b);
      }
      button("Restore", "", function () { return client.rpc("recycle_restore", { p_id: item.id, p_all: false }); });
      if (item.together > 0) {
        button("Restore all " + (item.together + 1) + " removed together", "secondary", function () {
          return client.rpc("recycle_restore", { p_id: item.id, p_all: true });
        });
      }
      button("Keep " + days + " more days", "secondary", function () { return client.rpc("recycle_keep", { p_id: item.id }); });
      box.appendChild(row);
      root.appendChild(box);
    });
  }

  global.ZonicRecycleBin = { render: render };
})(window);
