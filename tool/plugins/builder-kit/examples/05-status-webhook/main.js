// Example 05: Domain-scoped HTTPS fetch (no host/terminal/key permissions).
async function render(summary) {
  await zest.panels.render("main", {
    type: "section",
    title: "Service Status",
    children: [
      {
        type: "list",
        title: "Endpoint",
        items: [{ title: "https://status.example.com/health.json", badge: summary || "Idle" }]
      },
      {
        type: "banner",
        tone: "info",
        message: summary || "Click Refresh to check endpoint status.",
        actionLabel: "Refresh Status",
        actionId: "refresh"
      }
    ]
  });
}

zest.events.on("action", async function (payload) {
  if (payload && payload.actionId === "refresh") {
    const res = await zest.network.fetch("https://status.example.com/health.json");
    await render("HTTP " + String((res && res.status) || 0));
  }
});

await render("");
"ok";
