// Example 05: a request to the one address the manifest names. No host is involved.
async function show(message, tone) {
  await zest.panels.render('main', {
    type: 'section',
    title: 'Service status',
    children: [{ type: 'banner', tone, message, actionLabel: 'Check now', actionId: 'check' }],
  });
}

zest.events.on('panel.action', async (action) => {
  if (action.actionId !== 'check') return;
  try {
    const answer = await zest.network.fetch('https://status.example.com/health.json', {
      headers: { Accept: 'application/json' },
    });
    await show(`It answered with ${answer.status}.`, answer.status === 200 ? 'info' : 'warn');
  } catch (error) {
    await show(error.message, 'critical');
  }
});

if (zest.run.event === null) await show('Not checked yet.', 'info');
