// Example 02: a note kept on this device. Shows a form, and storage between runs.
async function show() {
  const note = (await zest.storage.get('note')) || '';
  await zest.panels.render('main', {
    type: 'section',
    title: 'Quick notes',
    children: [
      {
        type: 'form',
        id: 'note',
        submitLabel: 'Save note',
        fields: [{ name: 'text', label: 'Note', defaultValue: note }],
      },
      { type: 'code', title: 'Saved', text: note || 'Nothing saved yet' },
    ],
  });
}

// A form sends "form:" and its id, with what was typed under each field's name.
zest.events.on('panel.action', async (action) => {
  if (action.actionId === 'form:note') await zest.storage.set('note', action.payload.text);
  await show();
});

if (zest.run.event === null) await show();
