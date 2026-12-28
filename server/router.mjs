// Single-model llama.cpp router contract for pi-comfy-handoff.
import http from 'node:http';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';

const id = 'muse-glimmer-1.5-30b';
const host = '127.0.0.1';
const port = Number(process.env.PORT ?? 18653);
if (!Number.isInteger(port) || port < 1024 || port > 65535) throw Error('Invalid PORT');
let child, backend, active = 0, closing = false;
let status = { value: 'unloaded' };

function stop() {
  if (!child || status.value === 'unloading') return;
  status = { value: 'unloading' };
  const proc = child;
  proc.kill('SIGTERM');
  const timer = setTimeout(() => proc.kill('SIGKILL'), 6000);
  proc.once('close', () => clearTimeout(timer));
}

function load() {
  if (child) return;
  status = { value: 'loading' };
  const proc = child = spawn('bash', [fileURLToPath(new URL('../serve.sh', import.meta.url)), ...process.argv.slice(2)], {
    env: { ...process.env, CITRI_MANAGED: '1' },
    stdio: ['ignore', 'inherit', 'inherit', 'pipe'],
  });
  proc.on('error', console.error);
  // WEBrick binds a free loopback port after initialization, then reports it on fd 3.
  let timedOut = false;
  const timer = setTimeout(() => { timedOut = true; stop(); }, 270000);
  proc.once('close', (code, signal) => {
    clearTimeout(timer);
    child = backend = undefined;
    status = !timedOut && status.value === 'unloading' ? { value: 'unloaded' } :
      { value: 'unloaded', failed: true, exit_code: code, error: timedOut ? 'Citri startup timed out' : 'Citri exited: ' + (signal ?? code) };
  });
  createInterface({ input: proc.stdio[3] }).once('line', line => {
    if (child !== proc || status.value !== 'loading') return;
    clearTimeout(timer);
    backend = Number(line);
    status = { value: 'loaded' };
  });
}

function proxy(req, res) {
  active++;
  const headers = { ...req.headers, host: host + ':' + backend, connection: 'close' };
  const upstream = http.request({ host, port: backend, method: req.method, path: req.url,
    headers, agent: false }, reply => {
    res.writeHead(reply.statusCode, reply.headers);
    reply.on('error', () => res.destroy());
    reply.pipe(res);
  });
  upstream.on('error', () => {
    if (res.headersSent) res.destroy();
    else if (!res.destroyed) res.writeHead(502).end();
  });
  res.once('close', () => {
    active--;
    upstream.destroy();
  });
  req.pipe(upstream);
}

const server = http.createServer(async (req, res) => {
  function send(code, data) {
    res.writeHead(code, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(data));
  }
  const path = req.url.split('?')[0];
  if (closing) return send(503, { error: 'Shutting down' });
  if (req.method === 'GET') {
    if (path === '/props') return send(200, { role: 'router', models_autoload: false });
    if (path === '/health') return send(200, { status: 'ok' });
    if (path === '/models' || path === '/v1/models')
      return send(200, { object: 'list', data: [{ id, name: id, object: 'model', owned_by: 'citri', status }] });
  }
  if (path === '/models/load' || path === '/models/unload') {
    if (req.method !== 'POST') return send(405, { error: 'Use POST' });
    if (!/^application\/json\b/i.test(req.headers['content-type'] ?? ''))
      return send(415, { error: 'Expected JSON' });
    try {
      let body = '';
      for await (const chunk of req) {
        body += chunk;
        if (body.length > 4096) return send(413, { error: 'Request too large' });
      }
      if (JSON.parse(body)?.model !== id) return send(404, { error: 'Unknown model' });
    } catch {
      return send(400, { error: 'Invalid JSON' });
    }
    if (closing || (path === '/models/load' ? status.value === 'unloading' : active > 0))
      return send(409, { error: 'Citri busy' });
    if (path === '/models/load') load();
    else stop();
    return send(200, { success: true });
  }
  if (status.value !== 'loaded') return send(503, { error: { message: 'Load the model via /models/load first' } });
  proxy(req, res);
});
server.listen(port, host, () => console.log('Citri router listening on', host, port));
function shutdown() {
  closing = true;
  server.close();
  server.closeAllConnections();
  stop();
}
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
