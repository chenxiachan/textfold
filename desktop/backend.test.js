const assert = require('node:assert/strict');
const http = require('node:http');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const test = require('node:test');
const { Backend, libraryDirectory, runtimePaths, localAddress } = require('./backend');

test('library roots are shared with the CLI across platforms', () => {
  const home = path.resolve('test-user');
  assert.equal(libraryDirectory({}, 'linux', home), path.join(home, '.local', 'share', 'textfold'));
  assert.equal(libraryDirectory({}, 'darwin', home), path.join(home, 'Library', 'Application Support', 'TextFold'));
  assert.equal(libraryDirectory({ LOCALAPPDATA: home }, 'win32', home), path.join(home, 'TextFold'));
  assert.equal(libraryDirectory({ TEXTFOLD_DATA: 'override' }, 'linux', home), path.resolve('override'));
  assert.throws(() => runtimePaths('payload', 'source', 'linux', false, true), /bundled Python/);
  assert.equal(runtimePaths('payload', 'source', 'win32', true, true).python, path.join('payload', 'python', 'python.exe'));
});

test('server records accept literal loopback only', () => {
  const record = { format: 'textfold/server', version: 1, pid: 15, port: 3017, url: 'http://127.0.0.1:3017' };
  assert.equal(localAddress(record), record.url);
  assert.equal(localAddress({ ...record, url: 'http://localhost:3017' }), null);
  assert.equal(localAddress({ ...record, port: 65536 }), null);
});

test('a backend attached to a compatible server does not own or stop it', async (t) => {
  const data = await fs.mkdtemp(path.join(os.tmpdir(), 'textfold-connect-'));
  t.after(() => fs.rm(data, { recursive: true, force: true }));
  const version = '0.10.57';
  const server = http.createServer((req, res) => {
    if (req.url === '/api/health') res.end(JSON.stringify({ protocol: 1, pid: process.pid, version }));
    else res.end('running');
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const { port } = server.address();
  const url = `http://127.0.0.1:${port}`;
  await fs.writeFile(path.join(data, 'server.json'), JSON.stringify({
    format: 'textfold/server', version: 1, pid: process.pid, port, url, textfold: version,
  }));
  const options = { data, home: data, runtime: {}, version };
  const backend = new Backend(options);
  assert.deepEqual(await backend.start(), { address: url, owned: false });
  await backend.stop();
  assert.equal(await (await fetch(url)).text(), 'running');
  await assert.rejects(new Backend({ ...options, version: '0.0.1' }).start(), /Another TextFold server/);
});
