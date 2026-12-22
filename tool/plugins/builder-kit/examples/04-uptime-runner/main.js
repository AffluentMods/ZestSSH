// Example 04: a command on the server that is tapped. The person is asked before it runs.
async function show(output) {
  const hosts = (await zest.hosts.list()).filter((h) => h.protocol === 'ssh');
  const children = [
    {
      type: 'list',
      title: 'Tap a server',
      items: hosts.map((h) => ({ title: h.name, subtitle: h.address, actionId: 'uptime', hostId: h.id })),
    },
  ];
  if (output) children.push({ type: 'code', title: 'Answer', text: output });
  await zest.panels.render('main', { type: 'section', title: 'Uptime', children });
}

// A tap on an item sends the item itself as the payload.
zest.events.on('panel.action', async (action) => {
  if (action.actionId !== 'uptime') return;
  try {
    const result = await zest.commands.run(action.payload.hostId, 'uptime');
    await show(result.exitCode === 0 ? result.output : result.stderr);
  } catch (error) {
    await show(error.message);
  }
});

if (zest.run.event === null) await show();
