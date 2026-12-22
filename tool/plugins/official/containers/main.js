// Containers: what Docker or Podman runs on each server, what is not well first.
// One command on each server. It reads only.

const COMMAND =
  'for t in docker podman; do command -v $t >/dev/null || continue; echo "#$t"; ' +
  "$t ps -a --format '{{.Names}}\\t{{.Image}}\\t{{.Status}}\\t{{.Ports}}' 2>&1; echo \"#exit $?\"; done; echo \"#end\"";

/// How a container is, from the words of its status: "Up 3 days (healthy)", "Exited (137) 2 hours ago".
function state(status) {
  if (/^Restarting/i.test(status)) return { rank: 3, text: 'Keeps restarting' };
  if (/\(unhealthy\)/i.test(status)) return { rank: 3, text: 'Unhealthy' };
  if (/^Dead/i.test(status)) return { rank: 3, text: 'Dead' };
  const exit = /^Exited \((\d+)\)/i.exec(status);
  if (exit && exit[1] !== '0') return { rank: 2, text: `Stopped with error ${exit[1]}` };
  if (exit) return { rank: 1, text: 'Stopped' };
  if (/\(Paused\)/i.test(status)) return { rank: 1, text: 'Paused' };
  if (/^Created/i.test(status)) return { rank: 1, text: 'Never started' };
  if (/health: starting/i.test(status)) return { rank: 0, text: 'Starting' };
  if (/^Up/i.test(status)) return { rank: 0, text: 'Running' };
  return { rank: 1, text: status || 'Unknown' };
}

function read(host, text) {
  const containers = [];
  let tool = null;
  let said = [];
  const notes = [];
  let ended = false;
  for (const line of String(text || '').split(/\r?\n/)) {
    const m = /^#(docker|podman|exit|end)(?: (\d+))?$/.exec(line);
    if (!m) {
      if (tool && line.trim()) said.push(line);
      continue;
    }
    if (m[1] === 'exit') {
      if (m[2] === '0') {
        for (const l of said) {
          const [name, image, status, ports] = l.split('\t');
          if (status === undefined) continue;
          containers.push({ host, name, image, status, ports: ports || '', state: state(status) });
        }
      } else {
        const why = said.join(' ');
        notes.push(/permission denied/i.test(why)
          ? `The user you sign in as may not use ${tool} there`
          : /cannot connect|is the docker daemon running/i.test(why)
            ? `${tool} is installed but not running`
            : why.slice(0, 200) || `${tool} ended with error ${m[2]}`);
      }
      tool = null;
    } else if (m[1] === 'end') {
      ended = true;
    } else {
      tool = m[1];
      said = [];
    }
  }
  // Podman's own docker command would list everything twice.
  const seen = new Set();
  const once = containers.filter((c) => {
    const k = `${c.name}\t${c.image}\t${c.status}`;
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
  const none = !/^#(docker|podman)$/m.test(String(text || ''));
  if (!ended) notes.push('The answer was cut short, so some containers may be missing');
  // What could not be read is said beside what could.
  const partial = notes.length > 0;
  if (!partial && !once.length) notes.push(none ? 'Neither Docker nor Podman is on it' : 'No containers');
  return { host, containers: once, partial, note: notes.length ? notes.join('. ') : null };
}

async function run() {
  const hosts = ((await zest.hosts.list()) || []).filter((h) => h.protocol === 'ssh');
  if (hosts.length === 0) {
    await zest.panels.render('main', {
      type: 'empty_state',
      title: 'No servers chosen',
      message: 'Under Host access, choose the SSH servers Containers may look at, then run it again.',
    });
    return;
  }
  const results = [];
  for (const h of hosts) {
    try {
      const res = await zest.commands.run(h.id, COMMAND);
      results.push(read(h.name, res && res.output));
    } catch (e) {
      results.push({ host: h.name, containers: [], partial: true, note: String((e && e.message) || e) });
    }
  }
  const all = [];
  for (const r of results) all.push(...r.containers);
  all.sort((a, b) => b.state.rank - a.state.rank);
  const bad = all.filter((c) => c.state.rank >= 2);
  const notes = results.filter((r) => r.note);

  const children = [
    {
      type: 'stat_tiles',
      tiles: [
        { label: 'Containers', value: String(all.length) },
        { label: 'Running', value: String(all.filter((c) => c.state.text === 'Running' || c.state.text === 'Starting').length) },
        { label: 'Need attention', value: String(bad.length) },
      ],
    },
  ];
  if (results.some((r) => r.partial)) children.push({ type: 'badge', tone: 'warn', text: 'Not every server could be read in full' });
  else if (all.length && !bad.length) children.push({ type: 'badge', tone: 'ok', text: 'None is failing' });
  if (all.length) {
    children.push({
      type: 'table',
      title: 'What needs attention first',
      columns: ['Container', 'Server', 'State', 'Since', 'Image', 'Ports'],
      rows: all.map((c) => [c.name, c.host, c.state.text, c.status, c.image, c.ports]),
    });
  }
  if (notes.length) children.push({ type: 'table', title: 'Not shown, and why', columns: ['Server', 'Why'], rows: notes.map((n) => [n.host, n.note]) });
  await zest.panels.render('main', { type: 'section', title: 'Containers', children });
}

await run();
