import { api, toast, weightedLength, paintRing, counterReady, wallClock, LIMIT } from "/js/common.js";

const $ = (s, root = document) => root.querySelector(s);
const form = $("#compose-form");
const context = $("#context");
const draftsBox = $("#drafts");
const tpl = $("#draft-template");
const sendPanel = $("#send-panel");
const sendBtn = $("#send");
const scheduleAt = $("#schedule-at");
const resolved = $("#schedule-resolved");
const errorBox = $("#compose-error");

let mediaId = null;
let link = null; // { url, title, description, site_name } once previewed
let selected = null; // the draft card chosen for sending
let controller = null;
let schedule = null; // { scheduled_at } or { scheduled_local }

// ---------- input side ----------

context.addEventListener("input", () => { $("#context-count").textContent = context.value.length.toLocaleString(); });

function mood() {
  const custom = $("#custom-mood").value.trim();
  return custom || form.querySelector('input[name="mood"]:checked')?.value || "Upbeat";
}

const dropzone = $("#dropzone");
const fileInput = $("#image");
dropzone.addEventListener("click", () => fileInput.click());
dropzone.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); fileInput.click(); } });
dropzone.addEventListener("dragover", (e) => { e.preventDefault(); dropzone.classList.add("over"); });
dropzone.addEventListener("dragleave", () => dropzone.classList.remove("over"));
dropzone.addEventListener("drop", (e) => {
  e.preventDefault();
  dropzone.classList.remove("over");
  if (e.dataTransfer.files[0]) upload(e.dataTransfer.files[0]);
});
fileInput.addEventListener("change", () => fileInput.files[0] && upload(fileInput.files[0]));

async function upload(file) {
  const okTypes = ["image/jpeg", "image/png", "image/webp", "image/gif"];
  if (!okTypes.includes(file.type)) return toast("That file type isn't supported. Use a JPEG, PNG, WebP, or GIF.", "error");
  if (file.size > 5 * 1024 * 1024) return toast(`That image is ${(file.size / 1048576).toFixed(1)} MB. Images must be 5 MB or smaller.`, "error");
  const body = new FormData();
  body.append("image", file);
  dropzone.setAttribute("aria-busy", "true");
  try {
    const res = await api("/api/media", { method: "POST", body });
    mediaId = res.media_id;
    const preview = $("#image-preview");
    $("img", preview).src = res.url;
    preview.hidden = false;
    dropzone.hidden = true;
    toast("Image attached");
  } catch (e) {
    toast(e.message, "error");
  } finally {
    dropzone.removeAttribute("aria-busy");
    fileInput.value = "";
  }
}

$("#image-remove").addEventListener("click", () => {
  mediaId = null;
  $("#image-preview").hidden = true;
  dropzone.hidden = false;
  dropzone.focus();
});

// ---------- link ----------

const linkInput = $("#link");
const linkStatus = $("#link-status");
const linkCard = $("#link-card");
let linkRequest = null;

function showLink(data) {
  link = data;
  linkCard.hidden = !data;
  if (!data) return;
  $(".link-site", linkCard).textContent = data.site_name || "";
  $(".link-title", linkCard).textContent = data.title || data.url;
  $(".link-desc", linkCard).textContent = data.description || "";
  linkStatus.textContent = data.unreadable
    ? "Couldn't read that page, so drafts will rely on your context. The link will still be posted."
    : "";
}

// Fetches the preview for whatever is in the Link field. Returns false if the link is unusable.
async function previewLink() {
  const url = linkInput.value.trim();
  if (!url) { showLink(null); linkStatus.textContent = ""; return true; }
  if (link && (link.url === url || link.input === url)) return true;
  linkStatus.textContent = "Reading the page…";
  linkInput.setAttribute("aria-busy", "true");
  const request = (linkRequest = api("/api/links/preview", { method: "POST", body: { url } }));
  try {
    const res = await request;
    if (request !== linkRequest) return true; // a newer link replaced this one
    showLink({ ...res.link, input: url });
    return true;
  } catch (e) {
    if (request !== linkRequest) return true;
    showLink(null);
    linkStatus.textContent = e.message;
    return false;
  } finally {
    linkInput.removeAttribute("aria-busy");
  }
}

linkInput.addEventListener("change", previewLink);
linkInput.addEventListener("paste", () => setTimeout(previewLink, 0));
$("#link-remove").addEventListener("click", () => {
  linkInput.value = "";
  showLink(null);
  linkStatus.textContent = "";
  linkInput.focus();
});

// ---------- drafts ----------

form.addEventListener("submit", async (e) => {
  e.preventDefault();
  errorBox.hidden = true;
  if (!(await previewLink())) { linkInput.focus(); return; }
  if (!context.value.trim() && !link) {
    errorBox.textContent = "Tell Cadence what's going on, or add a link.";
    errorBox.hidden = false;
    context.focus();
    return;
  }
  controller = new AbortController();
  setLoading(true);
  try {
    const res = await api("/api/drafts/generate", {
      method: "POST",
      signal: controller.signal,
      body: {
        context: context.value,
        mood: mood(),
        media_id: mediaId,
        link_url: link?.url,
        length: form.querySelector('input[name="length"]:checked').value,
        hashtags: form.querySelector('input[name="hashtags"]:checked').value,
        emoji: $("#emoji").checked,
      },
    });
    draftsBox.innerHTML = "";
    selected = null;
    res.drafts.forEach((d) => addDraft(d));
    sendPanel.hidden = false;
    draftsBox.querySelector("textarea")?.focus();
  } catch (err) {
    if (err.name === "AbortError") return toast("Stopped");
    errorBox.textContent = err.message;
    errorBox.hidden = false;
  } finally {
    setLoading(false);
  }
});

$("#stop").addEventListener("click", () => controller?.abort());

$("#write-own").addEventListener("click", () => {
  draftsBox.querySelector(".empty")?.remove();
  const card = addDraft({ angle: "Your own", text: link ? `\n\n${link.url}` : "" }, true);
  sendPanel.hidden = false;
  select(card);
  const ta = card.querySelector("textarea");
  ta.focus();
  ta.setSelectionRange(0, 0); // type above the link
});

function setLoading(on) {
  $("#generate").disabled = on;
  $("#generate").textContent = on ? "Writing…" : "Write drafts";
  $("#stop").hidden = !on;
  draftsBox.setAttribute("aria-busy", String(on));
  if (on && !draftsBox.querySelector(".draft")) {
    draftsBox.innerHTML = '<div class="card skeleton"></div><div class="card skeleton"></div><div class="card skeleton"></div>';
  } else if (!on) {
    draftsBox.querySelectorAll(".skeleton").forEach((s) => s.remove());
    if (!draftsBox.children.length) draftsBox.innerHTML = '<p class="empty muted">Your drafts will show up here.</p>';
  }
}

let draftSeq = 0;
function addDraft({ angle, text, too_long }, prepend = false) {
  const card = tpl.content.firstElementChild.cloneNode(true);
  const id = `draft-${++draftSeq}`;
  const ta = card.querySelector("textarea");
  ta.id = id;
  card.querySelector("label").htmlFor = id;
  card.querySelector(".angle").textContent = angle;
  ta.value = text;
  if (too_long) {
    const w = card.querySelector(".warn");
    w.textContent = "This draft is still over 280 characters. Shorten it before posting.";
    w.hidden = false;
  }
  ta.addEventListener("input", () => update(card));
  card.querySelector(".use").addEventListener("click", () => select(card));
  card.querySelectorAll("[data-refine]").forEach((b) => b.addEventListener("click", () => refine(card, b)));
  prepend ? draftsBox.prepend(card) : draftsBox.append(card);
  update(card);
  return card;
}

function update(card) {
  const len = weightedLength(card.querySelector("textarea").value);
  paintRing(card.querySelector(".ring"), len);
  card.dataset.length = len;
  if (card === selected) refreshSend();
}

function select(card) {
  draftsBox.querySelectorAll(".draft").forEach((c) => {
    c.classList.toggle("selected", c === card);
    c.querySelector(".use").textContent = c === card ? "Selected" : "Use this";
    c.querySelector(".use").setAttribute("aria-pressed", String(c === card));
  });
  selected = card;
  refreshSend();
}

async function refine(card, button) {
  const ta = card.querySelector("textarea");
  if (!ta.value.trim()) return toast("Write something first, then refine it.", "error");
  const buttons = card.querySelectorAll("[data-refine]");
  buttons.forEach((b) => (b.disabled = true));
  button.setAttribute("aria-busy", "true");
  try {
    const res = await api("/api/drafts/refine", { method: "POST", body: { text: ta.value, instruction: button.dataset.refine, mood: mood() } });
    ta.value = res.text;
    card.querySelector(".warn").hidden = true;
    update(card);
    ta.focus();
  } catch (e) {
    toast(e.message, "error");
  } finally {
    buttons.forEach((b) => (b.disabled = false));
    button.removeAttribute("aria-busy");
  }
}

// ---------- send panel ----------

const mode = () => sendPanel.querySelector('input[name="send-mode"]:checked').value;

sendPanel.querySelectorAll('input[name="send-mode"]').forEach((r) => r.addEventListener("change", () => {
  $("#schedule-fields").hidden = mode() !== "schedule";
  if (mode() === "schedule" && !scheduleAt.value) applyPreset("tomorrow");
  refreshSend();
}));

function refreshSend() {
  sendBtn.textContent = mode() === "now" ? "Post now" : "Schedule post";
  const len = Number(selected?.dataset.length || 0);
  const text = selected?.querySelector("textarea").value.trim();
  let reason = "";
  if (!selected) reason = "Pick a draft with “Use this”.";
  else if (!text) reason = "The selected draft is empty.";
  else if (len > LIMIT) reason = "The selected draft is over 280 characters.";
  else if (mode() === "schedule" && !schedule) reason = "Pick a date and time.";
  sendBtn.disabled = Boolean(reason);
  sendBtn.title = reason;
  scheduleAt.min = wallClock(new Date());
}

function applyPreset(name) {
  const now = new Date();
  if (name === "hour") {
    const at = new Date(now.getTime() + 3600e3);
    scheduleAt.value = wallClock(at);
    return setSchedule({ scheduled_at: at.toISOString() });
  }
  const today = wallClock(now).slice(0, 10);
  if (name === "tonight") {
    if (wallClock(now) >= `${today}T20:00`) return toast("It's already past 8 PM. Pick another time.", "error");
    scheduleAt.value = `${today}T20:00`;
  } else {
    const tomorrow = wallClock(new Date(now.getTime() + 86400e3)).slice(0, 10);
    scheduleAt.value = `${tomorrow}T09:00`;
  }
  setSchedule({ scheduled_local: scheduleAt.value });
}

document.querySelectorAll("[data-preset]").forEach((b) => b.addEventListener("click", () => applyPreset(b.dataset.preset)));
scheduleAt.addEventListener("change", () => setSchedule(scheduleAt.value ? { scheduled_local: scheduleAt.value } : null));

async function setSchedule(value) {
  schedule = null;
  resolved.textContent = "";
  refreshSend();
  if (!value) return;
  try {
    const q = new URLSearchParams(value.scheduled_local ? { local: value.scheduled_local } : { scheduled_at: value.scheduled_at });
    const res = await api(`/api/time/resolve?${q}`);
    schedule = value;
    resolved.textContent = res.note || `Posts ${res.local}`;
  } catch (e) {
    resolved.textContent = e.message;
  }
  refreshSend();
}

sendBtn.addEventListener("click", async () => {
  if (!selected || sendBtn.disabled) return;
  const ta = selected.querySelector("textarea");
  sendBtn.disabled = true;
  sendBtn.setAttribute("aria-busy", "true");
  const body = {
    text: ta.value, media_id: mediaId, mood: mood(), angle: selected.querySelector(".angle").textContent,
    mode: mode(), ...(mode() === "schedule" ? schedule : {}),
  };
  try {
    const res = await api("/api/posts", { method: "POST", body });
    toast(res.message);
    if (res.note) toast(res.note);
    if (res.post?.x_url) toast("View it on X from the Queue's Posted tab");
    resetComposer();
  } catch (e) {
    toast(e.data?.code === "x_not_connected" ? `${e.message}` : e.message, "error");
  } finally {
    sendBtn.removeAttribute("aria-busy");
    refreshSend();
  }
});

function resetComposer() {
  context.value = "";
  $("#context-count").textContent = "0";
  $("#custom-mood").value = "";
  $("#image-remove").click();
  $("#link-remove").click();
  draftsBox.innerHTML = '<p class="empty muted">Your drafts will show up here.</p>';
  selected = null;
  sendPanel.hidden = true;
  context.focus();
}

// Re-count with the official library once it has loaded.
counterReady.then(() => draftsBox.querySelectorAll(".draft").forEach(update));
refreshSend();
