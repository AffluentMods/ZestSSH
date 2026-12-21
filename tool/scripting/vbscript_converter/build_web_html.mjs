import fs from 'node:fs';

const src = fs
  .readFileSync('tool/scripting/vbscript_converter/vbscript_converter.mjs', 'utf8')
  .replace(/\bexport\s+function\s+convertVbScript\b/, 'function convertVbScript')
  .replace(/<\/script>/gi, '<\\/script>');

const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none';">
  <title>ZestSSH VBScript converter (offline, client-side)</title>
  <style>
    body{font-family:system-ui,sans-serif;background:#111113;color:#f3f1ec;margin:0;padding:24px}
    main{max-width:1100px;margin:0 auto}
    h1{font-size:22px;margin:0 0 8px}
    p{color:#b6b2aa;margin:0 0 16px}
    .bar{display:flex;gap:10px;align-items:center;margin-bottom:12px;flex-wrap:wrap}
    select,button{background:#1f1f23;color:#f3f1ec;border:1px solid #2e2e34;border-radius:8px;padding:8px 14px;font-size:14px;cursor:pointer}
    button.primary{background:#ff7a1a;color:#111113;border-color:#ff7a1a;font-weight:600}
    .grid{display:grid;grid-template-columns:1fr 1fr;gap:14px}
    textarea{width:100%;min-height:420px;box-sizing:border-box;background:#18181b;color:#f3f1ec;border:1px solid #2e2e34;border-radius:10px;padding:12px;font-family:Consolas,monospace;font-size:13px;resize:vertical}
    .status{margin-top:12px;padding:10px 12px;border-radius:8px;font-size:13px;background:#18181b;border:1px solid #2e2e34}
    .err{border-color:#d9534f;color:#ffb4b2}
  </style>
</head>
<body>
<main>
  <h1>ZestSSH VBScript converter</h1>
  <p>Runs locally in your browser with zero network requests (CSP connect-src none). Converts supported SecureCRT VBScript into JavaScript, TypeScript, or Python 3 and refuses unsupported constructs with line numbers.</p>
  <div class="bar">
    <label for="target">Target language:</label>
    <select id="target">
      <option value="javascript">JavaScript</option>
      <option value="typescript">TypeScript</option>
      <option value="python">Python 3</option>
    </select>
    <button id="convert" class="primary">Convert</button>
    <button id="copy">Copy output</button>
  </div>
  <div class="grid">
    <div>
      <label for="input">VBScript input (.vbs)</label>
      <textarea id="input" spellcheck="false">Sub Main
  crt.Screen.Synchronous = True
  crt.Screen.WaitForString ">", 5
  crt.Screen.Send "show version" &amp; vbCr
End Sub</textarea>
    </div>
    <div>
      <label for="output">Converted output</label>
      <textarea id="output" readonly spellcheck="false"></textarea>
    </div>
  </div>
  <div id="status" class="status">Ready. Works offline directly from disk (file://).</div>
</main>
<script>
${src}
(function () {
  var inp = document.getElementById('input');
  var out = document.getElementById('output');
  var tgt = document.getElementById('target');
  var st = document.getElementById('status');
  function run() {
    var r = convertVbScript(inp.value, { target: tgt.value });
    if (r.ok) {
      out.value = r.code;
      st.className = 'status';
      st.textContent = 'Converted to ' + tgt.value + ' (' + r.code.split('\\n').length + ' lines).';
    } else {
      out.value = '';
      st.className = 'status err';
      st.textContent = r.errors.map(function (e) {
        return 'Line ' + e.line + ' [' + e.code + ']: ' + e.message + ' (' + e.hint + ')';
      }).join(' | ');
    }
  }
  document.getElementById('convert').addEventListener('click', run);
  document.getElementById('copy').addEventListener('click', function () {
    if (navigator.clipboard && out.value) navigator.clipboard.writeText(out.value);
  });
  run();
})();
</script>
</body>
</html>
`;

fs.writeFileSync('docs/scripting/vbscript-converter-web.html', html, 'utf8');
console.log('Generated self-contained docs/scripting/vbscript-converter-web.html:', html.length, 'bytes');
