// Example 04: Scoped command execution (per-action confirmation enforced by host).
async function render(output) {
  const hosts = (await zest.hosts.list()) || [];
  const options = hosts.map(function (h) { return h.id; });
  await zest.panels.render("main", {
    type: "section",
    title: "Host Uptime Check",
    children: [
      {
        type: "form",
        id: "uptime",
        submitLabel: "Check Uptime",
        fields: [
          { name: "hostId", label: "Target Host", type: "select", options: options }
        ]
      },
      { type: "code", title: "Output", text: output || "Select a host and click Check Uptime." }
    ]
  });
}

zest.events.on("action", async function (payload) {
  const hostId = payload && payload.values && payload.values.hostId;
  if (hostId) {
    const res = await zest.commands.run(hostId, "uptime");
    await render((res && res.output) || "(no output)");
  }
});

await render("");
"ok";
