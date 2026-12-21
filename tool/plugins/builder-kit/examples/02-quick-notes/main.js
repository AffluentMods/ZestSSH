// Example 02: Private KV-backed scratchpad (local only, never synced).
async function render(saved) {
  await zest.panels.render("main", {
    type: "section",
    title: "Operator Scratchpad",
    children: [
      {
        type: "form",
        id: "scratchpad",
        submitLabel: "Save Note",
        fields: [
          { name: "notes", label: "Local Notes", type: "text", value: saved || "" }
        ]
      },
      { type: "code", title: "Current Saved Note", text: saved || "(empty)" }
    ]
  });
}

zest.events.on("action", async function (payload) {
  if (payload && payload.formId === "scratchpad") {
    await zest.storage.set("notes", String((payload.values && payload.values.notes) || ""));
  }
  const latest = (await zest.storage.get("notes")) || "";
  await render(latest);
});

const initial = (await zest.storage.get("notes")) || "";
await render(initial);
"ok";
