// Example 03: Read-only host inventory using hosts.read.
const hosts = (await zest.hosts.list()) || [];
const rows = hosts.map(function (h) {
  return [h.name || h.address || "", h.protocol || "ssh", String(h.port || 22)];
});
await zest.panels.render("main", {
  type: "section",
  title: "Scoped Host Inventory",
  children: [
    {
      type: "stat_tiles",
      tiles: [{ label: "Visible Hosts", value: String(hosts.length) }]
    },
    {
      type: "table",
      title: "Hosts",
      columns: ["Name", "Protocol", "Port"],
      rows: rows
    }
  ]
});
hosts.length;
