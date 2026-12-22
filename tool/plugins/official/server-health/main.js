// Server Health: disk, memory, load, waiting updates and whether a restart is needed.
// One command on each server. It reads only, and needs no root.

const COMMAND = [
  'echo "#disk"; df -Pk',
  'echo "#memory"; cat /proc/meminfo',
  'echo "#load"; cat /proc/loadavg; nproc',
  'echo "#uptime"; cat /proc/uptime',
  'echo "#updates"',
  'if command -v apt-get >/dev/null; then echo apt; LC_ALL=C apt-get -s -o Debug::NoLocking=true upgrade 2>/dev/null | grep -e "^Inst" -e "pgrad"' +
    '; elif command -v dnf >/dev/null; then echo dnf; dnf -Cq check-update 2>/dev/null; echo "exit $?"' +
    '; elif command -v pacman >/dev/null; then echo pacman; pacman -Qu' +
    '; elif command -v apk >/dev/null; then echo apk; apk version -l "<" 2>/dev/null; fi',
  'echo "#restart"; if [ -e /var/run/reboot-required ]; then echo needed; fi',
  'echo "#end"',
].join('; ');

// Not disks a person fills: made in memory, or read only by design.
const NOT_DISKS = /^(tmpfs|devtmpfs|udev|overlay|shm|none|efivarfs|squashfs|\/dev\/loop)/;

function parts(text) {
  const out = {};
  let name = null;
  for (const line of String(text || '').split(/\r?\n/)) {
    const m = /^#(\w+)$/.exec(line);
    if (m) {
      name = m[1];
      out[name] = [];
    } else if (name) {
      out[name].push(line);
    }
  }
  return out;
}

function size(kib) {
  const units = ['KB', 'MB', 'GB', 'TB', 'PB'];
  let v = kib;
  let u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return `${v >= 10 || u === 0 ? Math.round(v) : v.toFixed(1)} ${units[u]}`;
}

function disks(lines) {
  const out = [];
  for (const line of (lines || []).slice(1)) {
    const m = /^(.+?)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%\s+(\/.*)$/.exec(line);
    if (!m || NOT_DISKS.test(m[1]) || Number(m[2]) === 0) continue;
    out.push({ mount: m[6], total: Number(m[2]), free: Number(m[4]), used: Number(m[5]) });
  }
  return out.sort((a, b) => b.used - a.used);
}

function memory(lines) {
  const v = {};
  for (const line of lines || []) {
    const m = /^(\w+):\s+(\d+) kB/.exec(line);
    if (m) v[m[1]] = Number(m[2]);
  }
  if (!v.MemTotal || v.MemAvailable === undefined) return null;
  return { total: v.MemTotal, used: Math.round(((v.MemTotal - v.MemAvailable) / v.MemTotal) * 100) };
}

function updates(lines) {
  const all = (lines || []).filter((l) => l.trim());
  const tool = all.shift();
  if (tool === 'apt') {
    // Its summary ("2 upgraded, ...") is there whenever it could work them out.
    if (!all.some((l) => !l.startsWith('Inst') && /pgrad/.test(l))) return { failed: true };
    const inst = all.filter((l) => l.startsWith('Inst'));
    return { count: inst.length, security: inst.filter((l) => /security/i.test(l)).length };
  }
  if (tool === 'dnf') {
    // 0: none, 100: some, anything else: it could not tell.
    if (!all.some((l) => /^exit (0|100)$/.test(l))) return { failed: true };
    // Names with an architecture; the block of replaced packages after it is not updates.
    const end = all.findIndex((l) => /^Obsoleting/i.test(l));
    return { count: (end < 0 ? all : all.slice(0, end)).filter((l) => /^\S+\.\S+\s+\S+\s+\S+/.test(l)).length };
  }
  if (tool === 'pacman') return { count: all.length };
  if (tool === 'apk') return { count: all.filter((l) => l.includes('<')).length };
  return null;
}

async function check(host) {
  let res;
  try {
    res = await zest.commands.run(host.id, COMMAND);
  } catch (e) {
    return { host: host.name, error: String((e && e.message) || e) };
  }
  const p = parts(res && res.output);
  if (!p.disk || !p.memory) return { host: host.name, error: 'It did not answer as a Linux server.' };
  const up = parseFloat((p.uptime || [])[0]);
  const load = /^(\S+) (\S+) (\S+)/.exec((p.load || [])[0] || '');
  return {
    host: host.name,
    disks: disks(p.disk),
    memory: memory(p.memory),
    load: load ? Number(load[2]) : null,
    cpus: Number((p.load || [])[1]) || null,
    days: up >= 0 ? Math.floor(up / 86400) : null,
    disksRead: p.disk.some((l) => /\d%\s+\//.test(l)),
    updates: updates(p.updates),
    restart: (p.restart || []).some((l) => l.trim() === 'needed'),
    cut: !p.end,
  };
}

function problems(r) {
  const out = [];
  if (r.error) return [{ rank: 3, text: r.error }];
  for (const d of r.disks) {
    if (d.used >= 90) out.push({ rank: 3, text: `${d.mount} is ${d.used}% full, ${size(d.free)} left` });
    else if (d.used >= 80) out.push({ rank: 2, text: `${d.mount} is ${d.used}% full, ${size(d.free)} left` });
  }
  if (r.memory && r.memory.used >= 90) out.push({ rank: 2, text: `Memory is ${r.memory.used}% used` });
  if (r.load !== null && r.cpus && r.load > r.cpus * 1.5) out.push({ rank: 2, text: `Busy: load ${r.load} on ${r.cpus} CPUs` });
  if (r.updates && r.updates.security) out.push({ rank: 2, text: `${r.updates.security} security updates waiting` });
  if (r.restart) out.push({ rank: 1, text: 'Needs a restart to finish an update' });
  const unread = [
    !r.disksRead && 'disks',
    !r.memory && 'memory',
    r.load === null && 'load',
    r.updates && r.updates.failed && 'waiting updates',
  ].filter(Boolean);
  if (unread.length) out.push({ rank: 1, text: `Could not be read: ${unread.join(', ')}` });
  if (r.cut) out.push({ rank: 1, text: 'The answer was cut short, so some of this may be missing' });
  return out;
}

async function run() {
  const hosts = ((await zest.hosts.list()) || []).filter((h) => h.protocol === 'ssh');
  if (hosts.length === 0) {
    await zest.panels.render('main', {
      type: 'empty_state',
      title: 'No servers chosen',
      message: 'Under Host access, choose the SSH servers Server Health may look at, then run it again.',
    });
    return;
  }
  const results = [];
  for (const h of hosts) results.push(await check(h));

  const found = [];
  for (const r of results) for (const p of problems(r)) found.push({ host: r.host, ...p });
  found.sort((a, b) => b.rank - a.rank);
  const answered = results.filter((r) => !r.error);
  const waiting = answered.filter((r) => r.updates && r.updates.count > 0).length;

  await zest.panels.render('main', {
    type: 'section',
    title: 'Server Health',
    children: [
      {
        type: 'stat_tiles',
        tiles: [
          { label: 'Servers checked', value: `${answered.length} of ${results.length}` },
          { label: 'Needs attention', value: String(new Set(found.map((f) => f.host)).size) },
          { label: 'With updates', value: String(waiting) },
        ],
      },
      found.length
        ? { type: 'table', title: 'Needs attention', columns: ['Server', 'What'], rows: found.map((f) => [f.host, f.text]) }
        : { type: 'badge', tone: 'ok', text: 'Nothing needs attention' },
      {
        type: 'table',
        title: 'All servers',
        columns: ['Server', 'Fullest disk', 'Memory', 'Load', 'Updates', 'Up for'],
        rows: results.map((r) =>
          r.error
            ? [r.host, 'Not checked', '', '', '', '']
            : [
                r.host,
                r.disks.length ? `${r.disks[0].mount} ${r.disks[0].used}%` : r.disksRead ? 'None of its own' : 'Unknown',
                r.memory ? `${r.memory.used}% of ${size(r.memory.total)}` : 'Unknown',
                r.load === null ? 'Unknown' : `${r.load}${r.cpus ? ` on ${r.cpus} CPUs` : ''}`,
                r.updates && !r.updates.failed ? (r.updates.count ? String(r.updates.count) : 'None') : 'Unknown',
                r.days === null ? 'Unknown' : r.days === 1 ? '1 day' : `${r.days} days`,
              ],
        ),
      },
      { type: 'badge', tone: 'info', text: 'Updates are the ones each server already knows about' },
    ],
  });
}

await run();
