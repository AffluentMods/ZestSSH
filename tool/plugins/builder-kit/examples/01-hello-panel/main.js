// Example 01: Zero-permission declarative panel (API v2).
await zest.panels.render("main", {
  type: "section",
  title: "Welcome to ZestSSH Plugins",
  subtitle: "Zero permissions, offline-first declarative UI",
  children: [
    { type: "badge", text: "Zero Permissions", tone: "info" },
    {
      type: "stat_tiles",
      tiles: [
        { label: "Panel Blocks", value: "19" },
        { label: "API Version", value: "v2" }
      ]
    },
    {
      type: "banner",
      tone: "info",
      message: "Plugins never run arbitrary HTML or load remote images."
    }
  ]
});
"ok";
