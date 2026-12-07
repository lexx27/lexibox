// The few browser calls Lustre, modem and rsvp don't cover.

import { toList } from "./gleam.mjs";

export function upload(method, path, file, done) {
  fetch(path, {
    method,
    headers: { "content-type": file.type },
    body: file,
  })
    .then((response) => response.text().then((body) => done(response.status, body)))
    .catch(() => done(0, ""));
}

export function focus(id) {
  document.getElementById(id)?.focus();
}

// After a page change, move focus to its heading so screen reader and
// keyboard users start at the top of the new page.
export function focusHeading() {
  document.querySelector("main h1")?.focus();
}

export function syncTitle() {
  const heading = document.querySelector("main h1")?.textContent;
  if (!heading) document.title = "lexibox";
  else if (heading.includes("lexibox")) document.title = heading;
  else document.title = `${heading} – lexibox`;
}

// Scrolls without moving focus, so keyboard users stay where they were.
export function showNotice() {
  document.querySelector(".notice")?.scrollIntoView({ block: "nearest" });
}

// The files picked in a file input (a FileList), in the order picked.
export function files(fileList) {
  return toList([...fileList]);
}

// A temporary URL for previewing a picked photo before it's uploaded.
export function objectUrl(file) {
  return URL.createObjectURL(file);
}

// Ctrl+K, or ⌘K on a Mac, focuses search from any page. It needs a modifier
// so it can't fire while typing (WCAG 2.1.4). The physical K key counts too,
// so it also works with a Greek keyboard layout.
export function searchShortcut() {
  const mac = /Mac|iPhone|iPad/.test(navigator.platform);
  document.addEventListener("keydown", (event) => {
    const k = event.key.toLowerCase() === "k" || event.code === "KeyK";
    if (k && (mac ? event.metaKey : event.ctrlKey) && !event.altKey && !event.shiftKey) {
      event.preventDefault();
      const search = document.getElementById("search");
      search?.focus();
      search?.select(); // typing replaces the last search
    }
  });
  return mac ? "⌘K" : "Ctrl K";
}

// Waits for the labels' QR codes to load, so none prints blank. A code
// that fails still lets the rest print.
export function print() {
  const codes = [...document.querySelectorAll(".sheet img")];
  Promise.all(codes.map((img) => img.decode().catch(() => {}))).then(() => window.print());
}

// A new history entry without telling modem, for a save that goes to
// another page: the app has already moved there, with its notice.
export function pushUrl(path) {
  window.history.pushState({}, "", path);
}
