// Signs in, seeds a small household, then screenshots each page at two
// widths in both themes and runs axe on it. Run through tools/shot.sh,
// which starts a throwaway server: this writes to that server's database.
//
//   node shot.mjs <base url> <sqlite file> <email> [page names...]

import { AxeBuilder } from "@axe-core/playwright";
import { createHash } from "node:crypto";
import { mkdirSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { chromium } from "playwright";

const [base, dbFile, email, ...only] = process.argv.slice(2);
const out = new URL("shots/", import.meta.url).pathname;
const widths = [320, 1024];
const themes = ["light", "dark"];

const browser = await chromium.launch();
// Reduced motion: no fade caught halfway in a picture.
const context = await browser.newContext({ reducedMotion: "reduce" });
// Non-GET requests need an Origin (wisp's CSRF check).
const api = async (method, path, data) => {
  const response = await context.request.fetch(base + path, {
    method,
    data,
    headers: { origin: base },
  });
  if (!response.ok()) throw new Error(`${method} ${path}: ${response.status()}`);
  return response.json();
};

mkdirSync(out, { recursive: true });
let problems = 0;

// Signed out: the sign-in page, both steps.
const guest = await browser.newContext({ reducedMotion: "reduce" });
await shoot("sign-in", "/", null, guest);
await shoot("sign-in-code", "/", async (page) => {
  await page.getByLabel("Email").fill(email);
  await page.getByRole("button", { name: "Email me a code" }).click();
  await page.getByLabel("Code").waitFor();
}, guest);
await guest.close();

await signIn();
// First run, then places but no things yet: shot while the database is
// still that empty.
await shoot("welcome", "/");
const pages = await seed(() => shoot("next-step", "/"));
for (const [name, path, act] of pages) await shoot(name, path, act);
await printLabels();
await putLabelOn(pages.find(([name]) => name === "place")[1] + "/label");
await browser.close();
console.log(problems ? `${problems} axe problems` : "axe: no problems");
process.exitCode = problems ? 1 : 0;

// One page at each width and theme, with axe. Skipped unless it's one of
// the names asked for (or none were).
async function shoot(name, path, act, ctx = context) {
  if (only.length && !only.includes(name)) return;
  for (const width of widths) {
    for (const theme of themes) {
      const page = await ctx.newPage();
      await page.setViewportSize({ width, height: 800 });
      await page.emulateMedia({ colorScheme: theme });
      await page.goto(base + path);
      await page.locator("h1").first().waitFor();
      if (act) await act(page);
      const file = `${out}${name}-${width}-${theme}.png`;
      await page.screenshot({ path: file, fullPage: true });
      // Axe checks the same thing in both themes except contrast, so
      // checking every combination catches theme-only contrast failures.
      const { violations } = await new AxeBuilder({ page })
        .withTags(["wcag2a", "wcag2aa", "wcag21aa", "wcag22aa"])
        .analyze();
      for (const v of violations) {
        problems++;
        console.log(`${name} ${width} ${theme}: ${v.id} (${v.impact}) ${v.help}`);
        for (const node of v.nodes.slice(0, 3)) console.log(`    ${node.target}`);
      }
      await page.close();
    }
  }
  console.log(`${name}: tools/shots/${name}-{${widths}}-{${themes}}.png`);
}

// The real sign-in, with a code we wrote ourselves: codes are stored as
// the upper-case hex SHA-256 of the code (server/src/tokens.gleam).
async function signIn() {
  const code = "123456";
  const db = new DatabaseSync(dbFile);
  const { id } = db.prepare("select id from users where email = ?").get(email);
  db.prepare(
    `insert into login_codes (id, user_id, code_hash, expires_at)
     values (?, ?, ?, unixepoch() + 600)`,
  ).run(
    crypto.randomUUID(),
    id,
    createHash("sha256").update(code).digest("hex").toUpperCase(),
  );
  db.close();
  await api("POST", "/api/auth/verify", { email, code });
}

// Long names, deep paths, Greek, emoji, with and without photos: where
// layouts break. Returns the pages to shoot: [name, path, action?].
async function seed(withOnePlace) {
  const place = (name, parent) =>
    api("POST", "/api/locations", { name, parent_id: parent?.id ?? null });
  // `colours`: one photo each, the first is the cover.
  const thing = async (name, location, colours = [], notes = "") => {
    const item = await api("POST", "/api/items", {
      name,
      notes,
      location_id: location.id,
    });
    for (const colour of [colours].flat()) {
      await context.request.post(`${base}/api/items/${item.id}/photos`, {
        data: await photo(colour),
        headers: { origin: base, "content-type": "image/jpeg" },
      });
    }
    return item;
  };

  const garage = await place("🔧 Garage");
  await withOnePlace();
  const shelf = await place("Shelf 2", garage);
  const toolbox = await place("Red toolbox", shelf);
  const drill = await thing("Drill", shelf, ["#c0392b", "#2c3e50", "#e67e22"]);
  const file = (item, name, data, type) =>
    context.request.post(
      `${base}/api/items/${item.id}/files?name=${encodeURIComponent(name)}`,
      { data, headers: { origin: base, "content-type": type } },
    );
  await file(drill, "Bosch warranty, 2 years.pdf", await pdf(), "application/pdf");
  await file(
    drill,
    "Receipt from the hardware shop on Ermou Street, March 2026.jpg",
    await photo("#ffffff"),
    "image/jpeg",
  );
  const kettle = await thing("Kettle", shelf);
  const torch = await thing("Torch", shelf, ["#8e44ad", "#16a085", "#2980b9", "#f1c40f"]);
  const bits = await thing("Spare drill bits", toolbox, "#7f8c8d");
  const ladder = await thing("Ladder", garage);
  const empty = await place("Shelf 3", garage);

  const kitchen = await place("🍳 Κουζίνα");
  const sink = await place("Ντουλάπι κάτω από τον νεροχύτη", kitchen);
  const basket = await place("Καλάθι με απορρυπαντικά", sink);
  const keys = await thing("Κλειδιά αποθήκης", basket, "#d4a017");

  const storage = await place("Storage room behind the boiler, top shelf on the left");
  const box = await place("Box of Christmas decorations from grandma", storage);
  await api("POST", "/api/people", {
    email: "someone.with.a.long.address@example.com",
    location_id: storage.id,
  });

  const lights = await thing(
    "Christmas lights (the warm white ones)",
    box,
    "#27ae60",
    "Under the tinsel, in the shoebox.\nTwo sets: 10 m and 5 m. The 5 m one has a dead bulb.\nSpare fuses: https://example.com/shop/replacement-fuses-for-christmas-lights-warm-white",
  );

  // Label 1 is on the Christmas box, 2 isn't on anything yet.
  await context.request.put(`${base}/api/labels/1`, {
    data: { location_id: box.id },
    headers: { origin: base },
  });

  return [
    ["home", "/"],
    ["place", `/locations/${toolbox.id}`],
    ["place-greek", `/locations/${basket.id}`],
    // Nothing right in it, everything in a box inside.
    ["place-outer", `/locations/${storage.id}`],
    ["item", `/items/${drill.id}`],
    ["item-deep", `/items/${bits.id}`],
    ["item-long", `/items/${lights.id}`],
    ["item-greek", `/items/${keys.id}`],
    ["search", "/", (page) => page.getByRole("searchbox", { name: "Find" }).fill("κλειδια")],
    // Places match too: the Christmas box, and what's in it.
    ["search-place", "/", (page) => page.getByRole("searchbox", { name: "Find" }).fill("box")],
    ["add", "/add"],
    ["add-photos", "/add", async (page) => {
      await page.getByLabel("Photos (optional)").setInputFiles(
        await Promise.all(["#c0392b", "#2c3e50", "#e67e22"].map(async (colour, i) => ({
          name: `photo-${i}.jpg`,
          mimeType: "image/jpeg",
          buffer: await photo(colour),
        }))),
      );
      await page.getByRole("img", { name: "Photo 3 you picked" }).waitFor();
    }],
    // The menu at the end of the title, open.
    ["place-more", `/locations/${shelf.id}`, (page) => page.getByRole("button", { name: "More" }).click()],
    ["item-more", `/items/${drill.id}`, (page) => page.getByRole("button", { name: "More" }).click()],
    ["place-empty", `/locations/${empty.id}/delete`],
    ["place-delete-full", `/locations/${shelf.id}/delete`],
    ["place-edit", `/locations/${shelf.id}/edit`],
    ["place-new", `/locations/${shelf.id}/new`],
    // A new place can get its label in the same form. Runs once per width
    // and theme, so each run uses a new number; then a taken one fails
    // and keeps what was typed.
    ["place-new-labelled", `/locations/${shelf.id}/new`, async (page) => {
      const number = String(100 + Math.floor(Math.random() * 900));
      await page.getByLabel("Name").fill("Blue box");
      await page.getByLabel("Label number (optional)").fill(number);
      await page.getByRole("button", { name: "Add place" }).click();
      await page.getByText(`Added Blue box with label ${number}.`).waitFor();
      await page.getByLabel("Name").fill("Green box");
      await page.getByLabel("Label number (optional)").fill(number);
      await page.getByRole("button", { name: "Add place" }).click();
      await page.getByText(/^That label is already on something/).waitFor();
      if ((await page.getByLabel("Name").inputValue()) !== "Green box") throw new Error("lost the name");
    }],
    // No photo: nothing in its place; More offers "Add photos".
    ["item-no-photo", `/items/${ladder.id}`, async (page) => {
      await page.getByRole("button", { name: "More" }).click();
      await page.getByRole("link", { name: "Add photos" }).waitFor();
    }],
    ["item-file-add", `/items/${kettle.id}/files`],
    ["item-delete", `/items/${kettle.id}/delete`],
    // Says its photos and files go with it.
    ["item-delete-full", `/items/${drill.id}/delete`, (page) => page.getByText(/^This also deletes its 3 photos and \d+ files?\./).waitFor()],
    // Escape folds the menu and puts focus back on its button.
    ["more-escape", `/items/${drill.id}`, async (page) => {
      const more = page.getByRole("button", { name: "More" });
      await more.click();
      await page.getByRole("link", { name: "Move or edit" }).focus();
      await page.keyboard.press("Escape");
      await page.getByRole("link", { name: "Move or edit" }).waitFor({ state: "hidden", timeout: 2000 });
      if (!(await more.evaluate((el) => el === document.activeElement))) throw new Error("Escape lost focus");
    }],
    // Runs once per width and theme, so it adds a file each time.
    ["item-file-added", `/items/${kettle.id}/files`, async (page) => {
      await page.getByLabel("Add a file").setInputFiles({
        name: "Kettle receipt.pdf",
        mimeType: "application/pdf",
        buffer: await pdf(),
      });
      await page.getByText("Added Kettle receipt.pdf to Kettle.").waitFor();
      // It opens as a PDF, saved under the name it was uploaded with.
      const href = await page.getByRole("link", { name: /^Kettle receipt\.pdf/ }).first().getAttribute("href");
      const response = await context.request.get(base + href);
      const disposition = response.headers()["content-disposition"];
      if (response.headers()["content-type"] !== "application/pdf" || !disposition.includes("Kettle%20receipt.pdf")) {
        throw new Error(`file served wrong: ${response.headers()["content-type"]}, ${disposition}`);
      }
    }],
    ["item-file-remove", `/items/${drill.id}/files`, async (page) => {
      await page.getByRole("button", { name: "Remove Bosch warranty, 2 years.pdf" }).click();
    }],
    ["item-edit", `/items/${drill.id}/edit`],
    ["item-photos", `/items/${drill.id}/photos`],
    // Removes a photo each run, and the cover goes last: the next one
    // takes its place.
    ["item-photo-removed", `/items/${torch.id}/photos`, async (page) => {
      const remove = page.getByRole("button", { name: /^Remove (cover photo|photo 2)$/ }).last();
      if (await remove.count() === 0) return;
      await remove.click();
      await page.locator(".confirm").getByRole("button", { name: /^Remove/ }).click();
      await page.getByText(/^Removed /).waitFor();
    }],
    ["labels", "/labels"],
    ["label-free", "/l/2"],
    ["place-label", `/locations/${toolbox.id}/label`],
    ["label-on", "/l/1"],
    ["place-labelled", `/locations/${box.id}/label`],
    ["people", "/people"],
    // Given the storage room: ticked there, and "through a place" in the box.
    ["place-people", `/locations/${storage.id}/people`],
    ["place-people-above", `/locations/${box.id}/people`],
    ["place-shared", `/locations/${empty.id}/people`, async (page) => {
      await page.getByRole("checkbox", { name: "someone.with.a.long.address@example.com" }).click();
      await page.getByRole("button", { name: "Save who can see it" }).click();
      await page.getByText("Saved who can see Shelf 3.").waitFor();
    }],
    // Narrow screens fold the links behind "Menu"; wide ones never show it.
    ["menu", "/labels", async (page) => {
      const menu = page.getByRole("button", { name: "Menu" });
      if (await menu.isVisible()) await menu.click();
    }],
    ["not-found", "/nowhere"],
    // Moves the drill, so it's after every other drill page.
    ["item-moved", `/items/${drill.id}/edit`, async (page) => {
      // Runs once per width and theme, so go back and forth.
      const where = page.getByRole("combobox", { name: "Where it is" });
      const to = (await where.inputValue()) === garage.id ? "🔧 Garage › Shelf 3" : "🔧 Garage";
      await where.selectOption({ label: to });
      await page.getByRole("button", { name: "Save changes" }).click();
      await page.getByText(`Moved Drill to ${to}.`).waitFor();
    }],
    // Moves Shelf 3 back and forth, so it's after the other Shelf 3 page.
    ["place-moved", `/locations/${empty.id}/edit`, async (page) => {
      const inside = page.getByRole("combobox", { name: "Inside" });
      const top = (await inside.inputValue()) !== "";
      await inside.selectOption(top ? "" : { label: "🔧 Garage" });
      await page.getByRole("button", { name: "Save changes" }).click();
      await page
        .getByText(top ? "Shelf 3 isn't inside another place now." : "Moved Shelf 3 to 🔧 Garage.")
        .waitFor();
    }],
    // Last: it adds a thing on every run.
    ["added", `/add?in=${shelf.id}`, async (page) => {
      await page.getByLabel("What is it?").fill("Hammer");
      await page.getByRole("button", { name: "Add it" }).click();
      await page.getByRole("link", { name: "View Hammer" }).waitFor();
    }],
  ];
}

// A sheet as it prints, to hold against a real one: tools/shots/labels.pdf.
// Headless Chromium skips the print dialog, so this prints the page itself.
async function printLabels() {
  if (only.length && !only.includes("labels")) return;
  const page = await context.newPage();
  await page.goto(`${base}/labels`);
  // Typed, not the suggestion: other runs put labels on places too.
  await page.getByLabel("From").fill("2");
  await page.getByLabel("To").fill("25");
  await page.getByRole("button", { name: "Print labels" }).click();
  await page.getByText("Labels 2–25 sent to print.").waitFor();
  await page.waitForLoadState("networkidle");
  await page.pdf({ path: `${out}labels.pdf`, preferCSSPageSize: true });
  // More than a sheet: 25 labels should come out as two pages.
  await page.getByLabel("From").fill("1");
  await page.getByLabel("To").fill("25");
  await page.getByRole("button", { name: "Print labels" }).click();
  await page.getByText("Labels 1–25 sent to print.").waitFor();
  await page.waitForLoadState("networkidle");
  await page.pdf({ path: `${out}labels-two-sheets.pdf`, preferCSSPageSize: true });
  await page.close();
  console.log("labels: tools/shots/labels.pdf, tools/shots/labels-two-sheets.pdf");
}

// Typing a label's number on a place's page puts the label on it.
async function putLabelOn(path) {
  if (only.length && !only.includes("place-label")) return;
  const page = await context.newPage();
  await page.goto(base + path);
  await page.getByLabel("Label number").fill("3");
  await page.getByRole("button", { name: "Put the label on" }).click();
  await page.getByText(/^Label 3 is on .* now\.$/).waitFor();
  // The page now shows the label, and prints it from there.
  await page.getByRole("button", { name: "Reprint label 3" }).click();
  await page.getByText("Label 3 sent to print.").waitFor();
  await page.waitForLoadState("networkidle");
  await page.pdf({ path: `${out}label-from-place.pdf`, preferCSSPageSize: true });
  await page.close();
  console.log("place-label: putting label 3 on a place works; tools/shots/label-from-place.pdf");
}

// A one-page PDF, for files.
async function pdf() {
  const page = await browser.newPage();
  await page.setContent("<p>Warranty: 2 years.</p>");
  const bytes = await page.pdf();
  await page.close();
  return bytes;
}

// A small solid-colour JPEG, made by the browser we already have.
async function photo(colour) {
  const page = await browser.newPage({ viewport: { width: 400, height: 300 } });
  await page.setContent(`<body style="margin:0;background:${colour}">`);
  const bytes = await page.screenshot({ type: "jpeg" });
  await page.close();
  return bytes;
}
