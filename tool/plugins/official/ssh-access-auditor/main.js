// Official ZestSSH 6.0 Plugin: SSH Access Auditor (plan item C1)
// Built strictly with the ZestSSH Plugin Builder Kit (API v2). Zero network egress.
// Preserves read errors (never uses || true), distinguishes complete/partial/unreadable hosts,
// and detects Include/Match blocks or uses effective sshd -T output when available.

function parseSshdFlags(text, isEffectiveDump) {
  const flags = {
    permitRootLogin: 'unknown',
    passwordAuthentication: 'unknown',
    hasIncludeOrMatch: false,
    policySource: isEffectiveDump ? 'baseline (sshd -T without Match context)' : 'raw sshd_config',
  };
  const lines = String(text || '').split(/\r?\n/);
  let inMatch = false;
  for (const raw of lines) {
    const line = raw.replace(/#.*$/, '').trim();
    if (!line) continue;
    const parts = line.split(/\s+/);
    if (parts.length < 2) continue;
    const k = parts[0].toLowerCase();
    const v = parts[1].toLowerCase();
    if (!isEffectiveDump && k === 'include') {
      flags.hasIncludeOrMatch = true;
      continue;
    }
    if (!isEffectiveDump && k === 'match') {
      flags.hasIncludeOrMatch = true;
      inMatch = true;
      continue;
    }
    if (!isEffectiveDump && inMatch) {
      continue;
    }
    if (k === 'permitrootlogin' && flags.permitRootLogin === 'unknown') {
      flags.permitRootLogin = v;
    }
    if (k === 'passwordauthentication' && flags.passwordAuthentication === 'unknown') {
      flags.passwordAuthentication = v;
    }
  }
  return flags;
}

function parseKeyLines(text) {
  const out = [];
  const lines = String(text || '').split(/\r?\n/);
  for (const raw of lines) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    const tokens = line.split(/\s+/);
    let idx = 0;
    while (idx < tokens.length && !/^(ssh-|ecdsa-|sk-)/.test(tokens[idx])) idx++;
    if (idx + 1 >= tokens.length) continue;
    const keyType = tokens[idx];
    const keyBlob = tokens[idx + 1];
    const comment = tokens.slice(idx + 2).join(' ') || '(unnamed)';
    out.push({ keyType, keyBlob, comment });
  }
  return out;
}

async function runAudit() {
  const hosts = await zest.hosts.list();
  if (!hosts || hosts.length === 0) {
    await zest.panels.render('main', {
      type: 'empty_state',
      title: 'No hosts in scope',
      message: 'Grant one or more SSH hosts to SSH Access Auditor in Plugins settings to start an audit.',
    });
    return { hostsAudited: 0, hostsComplete: 0, hostsPartial: 0, hostsUnreadable: 0, findings: [] };
  }

  const findings = [];
  const blobToHosts = {};
  const hostRows = [];
  let hostsComplete = 0;
  let hostsPartial = 0;
  let hostsUnreadable = 0;

  for (const h of hosts) {
    // Never suppress errors with || true: inspect exitCode explicitly!
    const keysRes = await zest.commands.run(h.id, 'cat ~/.ssh/authorized_keys');
    const keysOk = keysRes && keysRes.exitCode === 0;

    // Prefer effective policy via sshd -T when available; fall back to raw /etc/ssh/sshd_config.
    const effRes = await zest.commands.run(h.id, 'sshd -T');
    const effOk = effRes && effRes.exitCode === 0 && String(effRes.output || '').trim().length > 0;
    const cfgRes = effOk ? effRes : await zest.commands.run(h.id, 'cat /etc/ssh/sshd_config');
    const cfgOk = cfgRes && cfgRes.exitCode === 0;

    const scanState = (keysOk && cfgOk) ? 'complete' : ((keysOk || cfgOk) ? 'partial' : 'unreadable');
    if (scanState === 'complete') hostsComplete++;
    else if (scanState === 'partial') hostsPartial++;
    else hostsUnreadable++;

    if (!keysOk) {
      findings.push({
        host: h.name,
        hostId: h.id,
        severity: 'high',
        kind: 'unreadable_keys',
        detail: `Could not read authorized_keys (exit ${keysRes ? keysRes.exitCode : 'unknown'})`,
      });
    }
    if (!cfgOk) {
      findings.push({
        host: h.name,
        hostId: h.id,
        severity: 'medium',
        kind: 'unreadable_config',
        detail: `Could not read sshd_config (exit ${cfgRes ? cfgRes.exitCode : 'unknown'})`,
      });
    }

    const parsedKeys = keysOk ? parseKeyLines(keysRes.output) : [];
    const sshd = cfgOk
      ? parseSshdFlags(cfgRes.output, effOk)
      : { permitRootLogin: 'unreadable', passwordAuthentication: 'unreadable', hasIncludeOrMatch: false, policySource: 'unreadable' };

    if (cfgOk && sshd.hasIncludeOrMatch) {
      findings.push({
        host: h.name,
        hostId: h.id,
        severity: 'low',
        kind: 'config_include_or_match',
        detail: 'Raw sshd_config uses Include or Match blocks; run sshd -T with privileges to confirm effective policy.',
      });
    }
    if (sshd.permitRootLogin === 'yes') {
      findings.push({
        host: h.name,
        hostId: h.id,
        severity: 'high',
        kind: 'permit_root_login',
        detail: `PermitRootLogin yes (${sshd.policySource})`,
      });
    }
    if (sshd.passwordAuthentication === 'yes') {
      findings.push({
        host: h.name,
        hostId: h.id,
        severity: 'medium',
        kind: 'password_auth_enabled',
        detail: `PasswordAuthentication yes (${sshd.policySource})`,
      });
    }

    for (const k of parsedKeys) {
      if (!blobToHosts[k.keyBlob]) blobToHosts[k.keyBlob] = [];
      if (blobToHosts[k.keyBlob].indexOf(h.name) === -1) blobToHosts[k.keyBlob].push(h.name);
      if (k.keyType === 'ssh-dss') {
        findings.push({ host: h.name, hostId: h.id, severity: 'high', kind: 'weak_key', detail: `Weak DSA key (${k.comment})` });
      }
      if (k.comment === '(unnamed)') {
        findings.push({ host: h.name, hostId: h.id, severity: 'low', kind: 'unnamed_key', detail: `${k.keyType} key has no comment` });
      }
    }
    hostRows.push([
      h.name,
      scanState,
      keysOk ? String(parsedKeys.length) : 'unreadable',
      `${sshd.permitRootLogin} (${sshd.policySource})`,
      sshd.passwordAuthentication,
    ]);
  }

  for (const blob of Object.keys(blobToHosts)) {
    const list = blobToHosts[blob];
    if (list.length > 1) {
      findings.push({
        host: list.join(', '),
        hostId: '',
        severity: 'medium',
        kind: 'reused_key',
        detail: `Same public key present on ${list.length} hosts`,
      });
    }
  }

  await zest.storage.set('last_audit_count', String(findings.length));

  await zest.panels.render('main', {
    type: 'section',
    title: 'SSH Access Auditor',
    children: [
      {
        type: 'stat_tiles',
        tiles: [
          { label: 'Complete', value: String(hostsComplete) },
          { label: 'Partial / unreadable', value: String(hostsPartial + hostsUnreadable) },
          { label: 'Total findings', value: String(findings.length) },
          { label: 'High severity', value: String(findings.filter((f) => f.severity === 'high').length) },
        ],
      },
      findings.length > 0
        ? {
            type: 'banner',
            tone: 'warn',
            message: `${findings.length} SSH access findings require review.`,
            actionLabel: 'Re-run audit',
            actionId: 'rerun_audit',
          }
        : {
            type: 'badge',
            tone: 'ok',
            text: 'No SSH access issues found across complete host scans',
          },
      {
        type: 'table',
        title: 'Scanned hosts',
        columns: ['Host', 'Status', 'Keys', 'PermitRootLogin', 'PasswordAuthentication'],
        rows: hostRows,
      },
      {
        type: 'table',
        title: 'Findings',
        columns: ['Host', 'Severity', 'Type', 'Detail'],
        rows: findings.map((f) => [f.host, f.severity, f.kind, f.detail]),
      },
    ],
  });

  return {
    hostsAudited: hostsComplete,
    hostsComplete,
    hostsPartial,
    hostsUnreadable,
    findings,
  };
}

zest.events.on('panel.action', async (ev) => {
  if (!ev) return;
  if (ev.actionId === 'rerun_audit') {
    await runAudit();
  }
});

await runAudit();
