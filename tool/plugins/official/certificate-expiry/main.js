// Certificate Expiry: when the TLS certificates each server answers with run out.
// Asked on the server itself, port by port, so a firewall in between does not matter.
// One command on each server. It reads only, and needs no root.

const PORTS = [443, 465, 636, 853, 990, 993, 995, 5986, 6443, 8006, 8443, 9443];
const COMMAND =
  'command -v openssl >/dev/null || { echo "#none"; exit 0; }; ' +
  `for p in ${PORTS.join(' ')}; do echo "#$p"; ` +
  'c=$(echo | timeout 2 openssl s_client -connect 127.0.0.1:$p 2>/dev/null); case $? in 124|143) echo "#slow";; esac; ' +
  'printf "%s\\n" "$c" | openssl x509 -noout -enddate -subject -issuer 2>/dev/null; ' +
  'done; echo "#end"';

const SOON = 21;
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// openssl's own way of writing it: "Jan  5 12:00:00 2027 GMT".
function when(text) {
  const m = /^(\w{3})\s+(\d{1,2}) (\d{2}):(\d{2}):(\d{2}) (\d{4}) GMT$/.exec(text.trim());
  if (!m || MONTHS.indexOf(m[1]) < 0) return null;
  return Date.UTC(Number(m[6]), MONTHS.indexOf(m[1]), Number(m[2]), Number(m[3]), Number(m[4]), Number(m[5]));
}

function nameIn(subject) {
  const m = /(?:^|[,/]\s*)CN\s*=\s*([^,/]+)/.exec(subject || '');
  return m ? m[1].trim() : (subject || '').trim() || 'No name';
}

/// The certificates in an answer, and the ports that answered with one that could not be read.
function certificates(text) {
  const out = [];
  const unread = [];
  let port = null;
  let one = {};
  const keep = () => {
    if (port && one.end) out.push({ port, ...one });
    else if (port && (one.slow || one.subject !== undefined || one.end === null)) unread.push(port);
    one = {};
  };
  for (const line of String(text || '').split(/\r?\n/)) {
    const m = /^#(\w+)$/.exec(line);
    if (m && m[1] === 'slow') {
      one.slow = true;
    } else if (m) {
      keep();
      port = Number(m[1]) || null;
    } else if (line.startsWith('notAfter=')) {
      one.end = when(line.slice(9));
    } else if (line.startsWith('subject=')) {
      one.name = nameIn(line.slice(8));
      one.subject = line.slice(8).trim();
    } else if (line.startsWith('issuer=')) {
      one.issuer = nameIn(line.slice(7));
      one.selfSigned = line.slice(7).trim() === one.subject;
    }
  }
  keep();
  return { found: out, unread };
}

function left(end) {
  const days = Math.floor((end - Date.now()) / 86400000);
  if (end <= Date.now()) return { days: -1, text: 'Expired' };
  if (days === 0) return { days, text: 'Today' };
  return { days, text: days === 1 ? '1 day' : `${days} days` };
}

async function check(host) {
  try {
    const res = await zest.commands.run(host.id, COMMAND);
    const text = String((res && res.output) || '');
    if (/^#none$/m.test(text)) return { host: host.name, partial: true, note: 'openssl is not installed on it' };
    const { found, unread } = certificates(text);
    if (!/^#end$/m.test(text)) return { host: host.name, found, partial: true, note: 'It took too long, so some ports were not checked' };
    if (unread.length) return { host: host.name, found, partial: true, note: `No certificate could be read on port ${unread.join(', ')}` };
    return { host: host.name, found, note: found.length ? null : 'No certificate on the usual ports' };
  } catch (e) {
    return { host: host.name, partial: true, note: String((e && e.message) || e) };
  }
}

async function run() {
  const hosts = ((await zest.hosts.list()) || []).filter((h) => h.protocol === 'ssh');
  if (hosts.length === 0) {
    await zest.panels.render('main', {
      type: 'empty_state',
      title: 'No servers chosen',
      message: 'Under Host access, choose the SSH servers Certificate Expiry may look at, then run it again.',
    });
    return;
  }
  const results = [];
  for (const h of hosts) results.push(await check(h));

  const rows = [];
  for (const r of results) for (const c of r.found || []) rows.push({ host: r.host, ...c, left: left(c.end) });
  rows.sort((a, b) => a.end - b.end);
  const expired = rows.filter((r) => r.left.days < 0).length;
  const soon = rows.filter((r) => r.left.days >= 0 && r.left.days <= SOON).length;
  const notes = results.filter((r) => r.note);

  const children = [
    {
      type: 'stat_tiles',
      tiles: [
        { label: 'Certificates', value: String(rows.length) },
        { label: 'Expired', value: String(expired) },
        { label: `Within ${SOON} days`, value: String(soon) },
      ],
    },
  ];
  if (results.some((r) => r.partial)) children.push({ type: 'badge', tone: 'warn', text: 'Not every server could be checked in full' });
  else if (rows.length && !expired && !soon) children.push({ type: 'badge', tone: 'ok', text: `Nothing runs out in the next ${SOON} days` });
  if (rows.length) {
    children.push({
      type: 'table',
      title: 'Soonest first',
      columns: ['Left', 'Name', 'Server', 'Port', 'Ends', 'Issued by'],
      rows: rows.map((r) => [
        r.left.text,
        r.name || 'No name',
        r.host,
        String(r.port),
        new Date(r.end).toISOString().slice(0, 10),
        r.selfSigned ? 'Itself (self-signed)' : r.issuer || 'Unknown',
      ]),
    });
  }
  if (notes.length) {
    children.push({ type: 'table', title: 'Not checked in full', columns: ['Server', 'Why'], rows: notes.map((n) => [n.host, n.note]) });
  }
  children.push({ type: 'badge', tone: 'info', text: 'A server with several sites on one port shows the first one it answers with' });
  await zest.panels.render('main', { type: 'section', title: 'Certificate Expiry', children });
}

await run();
