import { api, toast, formatLocal, relative, weightedLength, wallClock, LIMIT } from "/js/common.js";

const panel = document.getElementById("panel");
const tabs = [...document.querySelectorAll('[role="tab"]')];
let current = new URLSearchParams(location.search).get("tab") || "scheduled";

function selectTab(name, focus = false) {
  current = name;
  tabs.forEach((t) => {
    const on = t.dataset.tab === name;
    t.setAttribute("aria-selected", String(on));
    t.tabIndex = on ? 0 : -1;
    if (on && focus) t.focus();
  });
  panel.setAttribute("aria-labelledby", `tab-${name}`);
  history.replaceState(null, "", `?tab=${name}`);
  load();
}

tabs.forEach((t, i) => {
  t.addEventListener("click", () => selectTab(t.dataset.tab));
  t.addEventListener("keydown", (e) => {
    const dir = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
    if (dir) selectTab(tabs[(i + dir + tabs.length) % tabs.length].dataset.tab, true);
  });
});

async function load() {
  panel.setAttribute("aria-busy", "true");
  try {
    const { posts } = await api(`/api/posts?status=${current}`);
    render(posts);
  } catch (e) {
    panel.innerHTML = "";
    panel.append(el("p", { class: "error" }, e.message));
  } finally {
    panel.setAttribute("aria-busy", "false");
  }
}

const EMPTY = {
  scheduled: "Nothing scheduled. Write something on the Compose page.",
  posted: "Nothing posted yet.",
  failed: "No failed or missed posts.",
};

function render(posts) {
  panel.innerHTML = "";
  if (!posts.length) return panel.append(el("p", { class: "muted" }, EMPTY[current]));
  const list = el("ul", { class: "post-list" });
  posts.forEach((p) => list.append(item(p)));
  panel.append(list);
}

function item(p) {
  const li = el("li", { class: "card post" });
  const meta = el("div", { class: "post-meta small" });
  if (current === "scheduled") {
    meta.append(el("strong", {}, p.status === "publishing" ? "Publishing now" : relative(p.scheduled_at)),
      ` · ${formatLocal(p.scheduled_at)}`);
  } else if (current === "posted") {
    meta.append(el("strong", {}, `Posted ${formatLocal(p.posted_at)}`));
  } else {
    meta.append(el("strong", { class: "error" }, p.status === "missed" ? "Missed" : "Failed"),
      p.scheduled_at ? ` · was due ${formatLocal(p.scheduled_at)}` : "");
  }
  if (p.mood) meta.append(el("span", { class: "tag" }, p.mood));
  li.append(meta);

  const body = el("div", { class: "post-body" });
  if (p.media_url) body.append(el("img", { src: p.media_url, alt: "Attached image", class: "thumb", loading: "lazy" }));
  body.append(el("p", { class: "post-text" }, p.text));
  li.append(body);
  if (current === "failed" && p.error_message) li.append(el("p", { class: "error small" }, p.error_message));

  const actions = el("div", { class: "actions" });
  if (current === "scheduled" && p.status === "scheduled") {
    actions.append(
      button("Edit", () => editForm(li, p, "edit")),
      button("Post now", () => publishNow(p)),
      button("Cancel", () => cancel(p), "btn-danger"),
    );
  } else if (current === "posted" && p.x_url) {
    actions.append(el("a", { class: "btn btn-small", href: p.x_url, target: "_blank", rel: "noopener" }, "View on X"));
  } else if (current === "failed") {
    actions.append(
      button("Retry", () => publishNow(p, "Retry")),
      button("Reschedule", () => editForm(li, p, "reschedule")),
      button("Cancel", () => cancel(p), "btn-danger"),
    );
  }
  li.append(actions);
  return li;
}

function editForm(li, p, kind) {
  li.querySelector(".edit-form")?.remove();
  const f = el("form", { class: "edit-form stack" });
  const tid = `edit-${p.id}`;
  const did = `when-${p.id}`;
  const count = el("span", { class: "small muted", "aria-live": "polite" });
  const ta = el("textarea", { id: tid, rows: "3" });
  ta.value = p.text;
  const when = el("input", { id: did, type: "datetime-local", min: wallClock(new Date()) });
  const due = p.scheduled_at && new Date(p.scheduled_at) > new Date() ? new Date(p.scheduled_at) : new Date(Date.now() + 3600e3);
  when.value = wallClock(due);
  const save = el("button", { class: "btn btn-primary btn-small", type: "submit" }, kind === "edit" ? "Save" : "Schedule post");
  const recount = () => {
    const n = weightedLength(ta.value);
    count.textContent = `${n} / ${LIMIT}`;
    count.classList.toggle("error", n > LIMIT);
    save.disabled = n > LIMIT || !ta.value.trim();
  };
  ta.addEventListener("input", recount);
  recount();
  f.append(el("label", { for: tid }, "Text"), ta, count, el("label", { for: did }, "Date and time"), when,
    el("div", { class: "actions" }, save, button("Close", () => f.remove())));
  f.addEventListener("submit", async (e) => {
    e.preventDefault();
    try {
      const body = { scheduled_local: when.value };
      if (ta.value !== p.text) body.text = ta.value;
      const res = await api(`/api/posts/${p.id}`, { method: "PATCH", body });
      toast(res.note || res.message);
      load();
    } catch (err) { toast(err.message, "error"); }
  });
  li.append(f);
  ta.focus();
}

async function publishNow(p, label = "Post now") {
  try {
    await api(`/api/posts/${p.id}/publish-now`, { method: "POST" });
    toast("Posted");
  } catch (e) {
    toast(`${label} failed: ${e.message}`, "error");
  }
  load();
}

async function cancel(p) {
  if (!confirm("Cancel this post? It won't be published.")) return;
  try {
    await api(`/api/posts/${p.id}`, { method: "DELETE" });
    toast("Cancelled");
  } catch (e) { toast(e.message, "error"); }
  load();
}

function button(label, onClick, extra = "") {
  const b = el("button", { type: "button", class: `btn btn-small ${extra}` }, label);
  b.addEventListener("click", onClick);
  return b;
}

function el(tag, attrs = {}, ...children) {
  const n = document.createElement(tag);
  Object.entries(attrs).forEach(([k, v]) => n.setAttribute(k, v));
  children.forEach((c) => n.append(c));
  return n;
}

selectTab(["scheduled", "posted", "failed"].includes(current) ? current : "scheduled");
setInterval(() => current === "scheduled" && document.visibilityState === "visible" && load(), 60000);
