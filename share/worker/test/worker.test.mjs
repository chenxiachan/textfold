// The share Worker against an R2 bucket in memory and a release that publishes its scripts' hashes.
// node --test share/worker/test/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { gzipSync, gunzipSync } from 'node:zlib';
import { createHash } from 'node:crypto';
import { makeWorker, pickLang, ipKey, fileName, clip, ADD_SCRIPT, WORDS } from '../src/index.js';
import { R2 } from './r2.mjs';
import { LimitsNamespace } from './limits.mjs';

const DAY = 86400000;
const T0 = Date.parse('2026-12-07T10:00:00Z');
const H1 = `sha256-${Buffer.alloc(32, 1).toString('base64')}`;
const H2 = `sha256-${Buffer.alloc(32, 2).toString('base64')}`;
const FILE = '<!doctype html><html><body><script type="application/json" id="paper-data">{"meta":{}}</script></body></html>';

function setup({ hashes = { '0.10.59': { version: '0.10.59', scripts: [H1, H2] } }, env = {}, fail = null } = {}) {
  const clock = { t: T0 };
  const calls = [];
  const fetcher = async (u) => {
    calls.push(u);
    if (fail === 'throw') throw new Error('offline');
    if (fail === 'server') return new Response('oops', { status: 500 });
    const v = /\/v([\d.]+)\/share-hashes\.json$/.exec(u);
    const h = v && hashes[v[1]];
    if (h === undefined) return new Response('Not Found', { status: 404 });
    return new Response(typeof h === 'string' ? h : JSON.stringify(h), { status: 200 });
  };
  const worker = makeWorker({ now: () => clock.t, fetcher });
  const e = { SHARES: new R2(), LIMITS: new LimitsNamespace(), SALT: 'pepper', HASHES_BASE: 'https://hashes.test/v', ...env };
  const call = (path, init = {}) => worker.fetch(new Request(`https://share.test${path}`, init), e);
  const upload = ({ version = '0.10.59', body = FILE, ip = '203.0.113.7', name = 'A paper', title = 'A paper', len, scripts = `${H1} ${H2}`,
                    type = 'text/html' } = {}) => {
    const q = new URLSearchParams({ version, name, title });
    const headers = { 'Content-Type': type, 'CF-Connecting-IP': ip };
    if (scripts !== null) headers['X-TextFold-Scripts'] = scripts;
    const size = len === undefined ? String(Buffer.byteLength(body)) : len;
    if (size !== null) headers['Content-Length'] = size;
    return call(`/api/shares?${q}`, { method: 'POST', body, headers });
  };
  return { clock, calls, env: e, call, upload };
}

test('a file is kept, streamed in, with what its link needs to know', async () => {
  const s = setup();
  const r = await s.upload({ name: 'Attention / is: all?', title: '注意力 <b>' });
  assert.equal(r.status, 201);
  const j = await r.json();
  assert.match(j.id, /^[A-Za-z0-9]{16}$/);
  assert.equal(j.url, `https://share.test/s/${j.id}`);
  assert.equal(j.expires, new Date(T0 + 14 * DAY).toISOString());
  assert.match(j.token, /^[0-9a-f]{64}$/);
  const o = s.env.SHARES.objects.get(`s/${j.id}`);
  assert.ok(o);
  assert.equal(new TextDecoder().decode(o.bytes), FILE);
  assert.equal(o.httpMetadata.contentType, 'text/html; charset=utf-8');
  const m = o.customMetadata;
  assert.equal(m.expires, j.expires);
  assert.equal(m.version, '0.10.59');
  assert.equal(m.size, String(Buffer.byteLength(FILE)));
  assert.equal(decodeURIComponent(m.name), 'Attention is all');
  assert.equal(decodeURIComponent(m.title), '注意力 <b>');
  assert.notEqual(m.token, j.token);
  assert.match(m.token, /^[0-9a-f]{64}$/);
  assert.ok(s.env.SHARES.puts.find((p) => p.key === `s/${j.id}`).stream, 'the file went to R2 as a stream');
  const today = s.env.LIMITS.objects.get('2026-12-07');
  assert.deepEqual([...today.data.keys()].filter((k) => !k.startsWith('ip:')), ['links', 'bytes']);
  assert.equal(today.data.get('bytes'), Buffer.byteLength(FILE));
  assert.ok([...today.data.keys()].every((k) => !k.includes('203.0.113.7')), 'no address is kept');
  assert.equal([...s.env.SHARES.objects.keys()].filter((k) => k.startsWith('limits/')).length, 0, 'no count in the bucket');
  assert.equal((await s.upload()).status, 201);
  assert.equal([...s.env.SHARES.objects.keys()].filter((k) => k.startsWith('s/')).length, 2);
});

test('too big, a wrong request, no salt, an old or unknown version', async () => {
  const s = setup({ env: { MAX_BYTES: '50', MIN_VERSION: '0.10.50' } });
  assert.deepEqual([(await s.upload({ body: 'x'.repeat(51) })).status, await (await s.upload({ body: 'x'.repeat(51) })).json()], [413, { error: 'too-big' }]);
  for (const bad of [{ version: '1.2' }, { version: '1.2.3.4' }, { version: 'v1.2.3' }]) {
    const r = await s.upload({ ...bad, body: 'x' });
    assert.equal(r.status, 400, JSON.stringify(bad));
    assert.deepEqual(await r.json(), { error: 'bad-request' });
  }
  assert.equal((await s.upload({ body: 'x', len: null })).status, 400);
  assert.equal((await s.upload({ body: '', len: '0' })).status, 400);
  assert.deepEqual(await (await s.upload({ body: 'x', version: '0.10.49' })).json(), { error: 'old-version' });
  assert.deepEqual(await (await s.upload({ body: 'x', version: '0.10.60' })).json(), { error: 'unknown-version' });
  const n = setup({ env: { SALT: '' } });
  assert.deepEqual([(await n.upload()).status, await (await n.upload()).json()], [503, { error: 'not-configured' }]);
  const off = setup({ fail: 'server' });
  assert.deepEqual([(await off.upload()).status, await (await off.upload()).json()], [503, { error: 'unavailable' }]);
  const none = setup({ env: { LIMITS: null } });
  assert.deepEqual(await (await none.upload()).json(), { error: 'not-configured' });
  assert.equal([...s.env.SHARES.objects.keys()].filter((k) => k.startsWith('s/')).length, 0, 'nothing kept');
});

test('a number of links a day for each address, and for all', async () => {
  const s = setup({ env: { PER_IP_DAY: '2', GLOBAL_DAY: '4' } });
  assert.equal((await s.upload()).status, 201);
  assert.equal((await s.upload()).status, 201);
  const r = await s.upload();
  assert.equal(r.status, 429);
  assert.deepEqual(await r.json(), { error: 'limit' });
  assert.equal((await s.upload({ ip: '2001:db8:1:2:aaaa::1' })).status, 201);
  assert.equal((await s.upload({ ip: '2001:db8:1:2:bbbb::9' })).status, 201, 'a second address of the same /64 is the same subscriber');
  assert.equal((await s.upload({ ip: '2001:db8:1:2:cccc::3' })).status, 429);
  assert.equal((await s.upload({ ip: '198.51.100.1' })).status, 429, 'all of a day');
  s.clock.t += DAY;
  assert.equal((await s.upload()).status, 201, 'a new day');
});

test('bytes a day from everyone: 500 MiB unless set, so that the bucket stays within the free 10 GB', async () => {
  const s = setup({ env: { GLOBAL_BYTES_DAY: String(2 * Buffer.byteLength(FILE) + 10) } });
  assert.equal((await s.upload()).status, 201);
  assert.equal((await s.upload({ ip: '198.51.100.2' })).status, 201);
  const r = await s.upload({ ip: '198.51.100.3' });
  assert.deepEqual([r.status, await r.json()], [429, { error: 'limit' }]);
  assert.equal((await s.upload({ ip: '198.51.100.4', body: 'x'.repeat(10) })).status, 201, 'a small one still fits');
  assert.equal((await setup().upload()).status, 201);
  assert.equal(524288000 * 14 < 10e9, true, 'what the default keeps at most');
});

test('uploads at once from one address: the day still lets 20 through, not more', async () => {
  const s = setup();
  const slow = s.env.SHARES, wait = () => new Promise((ok) => setTimeout(ok, 5));
  s.env.SHARES = { get: async (...a) => { await wait(); return slow.get(...a); }, head: async (...a) => { await wait(); return slow.head(...a); },
                   put: async (...a) => { await wait(); return slow.put(...a); }, delete: async (...a) => { await wait(); return slow.delete(...a); } };
  const got = await Promise.all(Array.from({ length: 40 }, () => s.upload()));
  assert.equal(got.filter((r) => r.status === 201).length, 20);
  assert.equal(got.filter((r) => r.status === 429).length, 20);
  assert.equal(s.env.LIMITS.objects.get('2026-12-07').data.get('links'), 20);
});

test('a day\'s counts go two days after its first link', async () => {
  const s = setup();
  const before = Date.now();
  assert.equal((await s.upload()).status, 201);
  const today = s.env.LIMITS.objects.get('2026-12-07');
  assert.ok(today.alarm >= before + 2 * DAY && today.alarm <= Date.now() + 2 * DAY);
  await today.object.alarm();
  assert.equal(today.data.size, 0);
});

test('the page of a link: the bar, its words, the file below it', async () => {
  const s = setup();
  const { id } = await (await s.upload({ title: 'Folding <script>x</script>' })).json();
  const r = await s.call(`/s/${id}`, { headers: { 'Accept-Language': 'en-US,en;q=0.9' } });
  assert.equal(r.status, 200);
  const html = await r.text();
  assert.match(html, /<html lang="en">/);
  assert.match(html, new RegExp(`<iframe src="/s/${id}/view"`));
  assert.match(html, new RegExp(`href="/s/${id}/file" download>Download HTML<`));
  // Add to my TextFold: the link for the app, and the line on where TextFold is had, hidden until no app took it
  assert.match(html, new RegExp(`<a class="add" id="add" href="textfold://import\\?link=https%3A%2F%2F[^"]*%2Fs%2F${id}">Add to my TextFold</a>`));
  assert.match(html, /<p class="get" id="get" hidden>TextFold did not open\? <a href="https:\/\/github\.com\/chenxiachan\/textfold#get-started" target="_blank" rel="noopener noreferrer">Get it free on GitHub<\/a>\. It needs version 0\.10\.60 or later\./);
  assert.match(html, /Link expires on December 21, 2026/);
  assert.ok(html.includes('Folding &lt;script&gt;x&lt;/script&gt;') && !html.includes('<script>x'), 'the title is escaped');
  const scripts = [...html.matchAll(/<script>(.*?)<\/script>/gs)].map((m) => m[1]);
  assert.deepEqual(scripts, [ADD_SCRIPT], 'our page runs one script, its own');
  const added = `sha256-${createHash('sha256').update(ADD_SCRIPT).digest('base64')}`;
  assert.equal(r.headers.get('Content-Security-Policy'),
    "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; " +
    `script-src '${added}'; frame-ancestors 'none'`);
  assert.equal(r.headers.get('X-Robots-Tag'), 'noindex, nofollow');
  assert.equal(r.headers.get('Referrer-Policy'), 'no-referrer');
  assert.equal(r.headers.get('X-Content-Type-Options'), 'nosniff');
  assert.equal(r.headers.get('Cache-Control'), 'private, max-age=300');
  const zh = await (await s.call(`/s/${id}`, { headers: { 'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8' } })).text();
  assert.match(zh, /<html lang="zh">/);
  assert.match(zh, />下载 HTML</);
  assert.match(zh, />导入我的 TextFold</);
  assert.match(zh, /TextFold 没有打开？<a href="https:\/\/github\.com\/chenxiachan\/textfold\/blob\/main\/README\.zh-CN\.md#%E5%BC%80%E5%A7%8B%E4%BD%BF%E7%94%A8"[^>]*>到 GitHub 免费下载<\/a>。需要 0\.10\.60 或更新的版本。/);
  assert.match(zh, /链接 2026年12月21日 失效/);
  const tw = await (await s.call(`/s/${id}`, { headers: { 'Accept-Language': 'zh-TW' } })).text();
  assert.match(tw, />下載 HTML</);
  assert.match(tw, /README\.zh-CN\.md/);
  assert.match(await (await s.call(`/s/${id}`, { headers: { 'Accept-Language': 'de-DE' } })).text(), />HTML herunterladen</);
  assert.match(await (await s.call(`/s/${id}`, { headers: { 'Accept-Language': 'nl, sv' } })).text(), />Download HTML</);
  for (const lang of Object.keys(WORDS)) {   // every language has the words the bar and its line use
    for (const k of ['download', 'add', 'get_q', 'get_a', 'get_b']) assert.ok(WORDS[lang][k], `${lang}.${k}`);
    assert.ok(WORDS[lang].get_b.includes('{v}'), `${lang}: the version it needs`);
  }
  const head = await s.call(`/s/${id}`, { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), '');
  const rep = setup({ env: { REPORT_URL: 'mailto:share@example.org' } });
  const { id: id2 } = await (await rep.upload()).json();
  assert.match(await (await rep.call(`/s/${id2}`)).text(), /href="mailto:share@example.org" target="_blank" rel="noopener noreferrer">Report</);
  const gh = setup({ env: { REPORT_URL: 'https://github.com/o/r/issues/new?title=Report&body=Link%3A%20{link}' } });
  const { id: id3 } = await (await gh.upload()).json();
  assert.ok((await (await gh.call(`/s/${id3}`)).text()).includes(
    `href="https://github.com/o/r/issues/new?title=Report&amp;body=Link%3A%20${encodeURIComponent(`https://share.test/s/${id3}`)}"`), 'the link reported is in the issue');
});

test('a file sent gzipped: kept so, counted so, and sent on so for the browser to unpack', async () => {
  const s = setup();
  const gz = gzipSync(Buffer.from(FILE));
  const { id } = await (await s.upload({ body: gz, type: 'application/gzip' })).json();
  const o = s.env.SHARES.objects.get(`s/${id}`);
  assert.deepEqual(Buffer.from(o.bytes), gz);
  assert.equal(o.customMetadata.enc, 'gzip');
  assert.equal(o.customMetadata.size, String(gz.length));
  assert.equal(s.env.LIMITS.objects.get('2026-12-07').data.get('bytes'), gz.length);
  for (const [path, headers] of [[`/s/${id}/view`, { 'Sec-Fetch-Dest': 'iframe' }], [`/s/${id}/file`, {}]]) {
    const r = await s.call(path, { headers });
    assert.equal(r.status, 200);
    assert.equal(r.headers.get('Content-Encoding'), 'gzip', path);
    assert.equal(gunzipSync(Buffer.from(await r.arrayBuffer())).toString(), FILE, path);
    const head = await s.call(path, { method: 'HEAD', headers });
    assert.equal(head.headers.get('Content-Length'), String(gz.length), `${path}: the bytes that go`);
    assert.equal(head.headers.get('Content-Encoding'), 'gzip');
  }
  const { id: plain } = await (await s.upload()).json();
  const r = await s.call(`/s/${plain}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } });
  assert.equal(r.headers.get('Content-Encoding'), null, 'one sent as it is goes out as it is');
  assert.equal(await r.text(), FILE);
  assert.ok(!('enc' in s.env.SHARES.objects.get(`s/${plain}`).customMetadata));
});

test('our pages carry the icon: no request for /favicon.ico', async () => {
  const s = setup();
  const { id } = await (await s.upload()).json();
  for (const path of [`/s/${id}`, '/s/nothing', '/']) {
    assert.match(await (await s.call(path)).text(), /<link rel="icon" href="data:image\/svg\+xml,%3Csvg [^"]*%3C\/svg%3E">/, path);
  }
});

test('languages: the weights, the forms of Chinese', () => {
  assert.equal(pickLang('fr;q=0.5, ja;q=0.9'), 'ja');
  assert.equal(pickLang('zh-Hant-HK'), 'zh-TW');
  assert.equal(pickLang('zh-hk'), 'zh-TW');
  assert.equal(pickLang('zh-SG'), 'zh');
  assert.equal(pickLang('pt-BR'), 'pt');
  assert.equal(pickLang('ko;q=0, it'), 'it');
  assert.equal(pickLang(''), 'en');
  assert.equal(pickLang('*'), 'en');
  for (const l of ['en', 'zh', 'zh-TW', 'ja', 'ko', 'es', 'fr', 'de', 'pt', 'it', 'ru', 'hi']) {
    assert.equal(pickLang(l === 'zh-TW' ? 'zh-TW' : l), l);
  }
});

test('the file in our page: only the release’s scripts run, the hashes read once', async () => {
  const s = setup();
  const { id } = await (await s.upload()).json();
  assert.equal(s.calls.length, 1, 'read when the link was made');
  const r = await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } });
  assert.equal(r.status, 200);
  assert.equal(await r.text(), FILE);
  assert.equal(r.headers.get('Content-Type'), 'text/html; charset=utf-8');
  assert.equal(r.headers.get('Content-Security-Policy'),
    `default-src 'none'; script-src '${H1}' '${H2}' blob: 'wasm-unsafe-eval'; worker-src blob:; style-src 'unsafe-inline'; img-src data: blob:; ` +
    "font-src data:; media-src data: blob:; connect-src data: blob:; form-action 'none'; base-uri 'none'; frame-ancestors 'self'");
  assert.equal(r.headers.get('X-Content-Type-Options'), 'nosniff');
  assert.equal(r.headers.get('X-Robots-Tag'), 'noindex, nofollow');
  assert.equal(r.headers.get('Referrer-Policy'), 'no-referrer');
  assert.equal((await s.call(`/s/${id}/view`)).status, 200, 'a browser that does not say where it goes');
  assert.equal(s.calls.length, 1, 'kept in R2, not read again');
  s.env.SHARES.objects.delete('hashes/0.10.59.json');
  assert.equal((await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } })).status, 200);
  assert.equal(s.calls.length, 2, 'read again when the copy is gone');
  const top = await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'document' } });
  assert.equal(top.status, 302);
  assert.equal(top.headers.get('Location'), `/s/${id}`);
  const head = await s.call(`/s/${id}/view`, { method: 'HEAD', headers: { 'Sec-Fetch-Dest': 'iframe' } });
  assert.equal(head.status, 200);
  assert.equal(head.headers.get('Content-Length'), String(Buffer.byteLength(FILE)));
});

test('no hashes to be had: the file is not shown at all', async () => {
  for (const [why, opts] of [
    ['offline', { fail: 'throw' }], ['a server error', { fail: 'server' }],
    ['not published', { hashes: {} }],
    ['another version', { hashes: { '0.10.59': { version: '0.10.58', scripts: [H1] } } }],
    ['a loose entry', { hashes: { '0.10.59': { version: '0.10.59', scripts: [H1, "'unsafe-inline'"] } } }],
    ['none', { hashes: { '0.10.59': { version: '0.10.59', scripts: [] } } }],
    ['too many', { hashes: { '0.10.59': { version: '0.10.59', scripts: Array(33).fill(H1) } } }],
    ['not JSON', { hashes: { '0.10.59': '<html>' } }],
  ]) {
    const s = setup(opts);
    const id = 'Q'.repeat(16);   // put there by hand: an upload would have been refused
    await s.env.SHARES.put(`s/${id}`, FILE, { customMetadata: { expires: new Date(T0 + 14 * DAY).toISOString(), version: '0.10.59', name: 'x', title: 'x', size: '1', token: 'f'.repeat(64) } });
    const r = await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } });
    assert.equal(r.status, 503, why);
    const html = await r.text();
    assert.ok(!html.includes('paper-data'), `${why}: the file is not in it`);
    assert.match(r.headers.get('Content-Security-Policy'), /script-src|default-src 'none'/);
    assert.ok(!/script-src/.test(r.headers.get('Content-Security-Policy')), `${why}: our page, with no scripts`);
    assert.ok(![...s.env.SHARES.objects.keys()].includes('hashes/0.10.59.json'), `${why}: nothing kept`);
  }
  const s = setup({ env: { MIN_VERSION: '0.10.60' } });
  const id = 'R'.repeat(16);
  await s.env.SHARES.put(`s/${id}`, FILE, { customMetadata: { expires: new Date(T0 + DAY).toISOString(), version: '0.10.59', token: 'f'.repeat(64) } });
  assert.equal((await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } })).status, 503, 'a file from an app older than the oldest still shown');
});

test('downloading the file', async () => {
  const s = setup();
  const { id } = await (await s.upload({ name: '注意力 "quoted" (v2)*' })).json();
  const r = await s.call(`/s/${id}/file`);
  assert.equal(r.status, 200);
  assert.equal(await r.text(), FILE);
  assert.equal(r.headers.get('Content-Type'), 'application/octet-stream');
  assert.equal(r.headers.get('Content-Disposition'),
    `attachment; filename="___ quoted (v2).html"; filename*=UTF-8''${encodeURIComponent('注意力 quoted (v2)').replace(/[()]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`)}.html`);
  assert.equal(r.headers.get('X-Content-Type-Options'), 'nosniff');
  assert.equal(r.headers.get('X-Robots-Tag'), 'noindex, nofollow');
  const head = await s.call(`/s/${id}/file`, { method: 'HEAD' });
  assert.equal(head.headers.get('Content-Length'), String(Buffer.byteLength(FILE)));
});

test('taking a link down', async () => {
  const s = setup();
  const { id, token } = await (await s.upload()).json();
  const del = (t) => s.call(`/api/shares/${id}`, { method: 'DELETE', headers: t === undefined ? {} : { Authorization: `Bearer ${t}` } });
  assert.equal((await del()).status, 403);
  assert.equal((await del('0'.repeat(64))).status, 403);
  assert.equal((await del('abc')).status, 403);
  assert.equal((await s.call(`/s/${id}`)).status, 200, 'still there');
  assert.equal((await del(token)).status, 204);
  assert.equal((await s.call(`/s/${id}`)).status, 404);
  assert.equal((await del(token)).status, 404);
  assert.equal((await s.call(`/api/shares/${'a'.repeat(16)}`, { method: 'DELETE' })).status, 404);
});

test('after its days: gone', async () => {
  const s = setup();
  const { id } = await (await s.upload()).json();
  s.clock.t = T0 + 14 * DAY - 1000;
  assert.equal((await s.call(`/s/${id}`)).status, 200, 'the last second');
  s.clock.t = T0 + 14 * DAY;
  const r = await s.call(`/s/${id}`, { headers: { 'Accept-Language': 'zh' } });
  assert.equal(r.status, 410);
  assert.match(await r.text(), /链接已过期/);
  assert.equal(r.headers.get('Cache-Control'), 'no-store');
  assert.equal((await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } })).status, 410);
  assert.match((await s.call(`/s/${id}/view`, { headers: { 'Sec-Fetch-Dest': 'iframe' } })).headers.get('Content-Security-Policy'), /frame-ancestors 'self'/);
  assert.equal((await s.call(`/s/${id}/file`)).status, 410);
});

test('every other path, a missing link', async () => {
  const s = setup();
  for (const p of ['/', '/robots.txt', '/s/', '/s/short', '/s/aAAAAAAAAAAAAAAA/other', '/api/shares/x/y', '/hashes/0.10.59.json']) {
    assert.equal((await s.call(p)).status, 404, p);
  }
  assert.equal((await s.call('/api/shares')).status, 404, 'GET of the upload');
  assert.equal((await s.call(`/s/a${'Z'.repeat(15)}`)).status, 404);
  assert.equal((await s.call('/s/c123456789012345')).status, 404, 'no such length of time');
  assert.equal((await s.call(`/s/a${'Z'.repeat(15)}`, { method: 'POST' })).status, 404);
});

test('helpers: addresses, names, metadata', () => {
  assert.equal(ipKey('203.0.113.7'), '203.0.113.7');
  assert.equal(ipKey('::ffff:203.0.113.7'), '203.0.113.7');
  assert.equal(ipKey('2001:DB8:1:2:3:4:5:6'), '2001:db8:1:2::/64');
  assert.equal(ipKey('2001:db8::1'), '2001:db8:0:0::/64');
  assert.equal(ipKey(''), 'unknown');
  assert.equal(fileName('../../etc/passwd'), 'etc passwd');
  assert.equal(fileName('...'), 'TextFold');
  assert.equal(fileName(' notes. '), 'notes');
  assert.equal([...fileName('字'.repeat(400))].length, 150);
  assert.equal(clip('字'.repeat(400), 240).length, 234, 'whole characters only');
  assert.equal(decodeURIComponent(clip('a\u0000b\nc', 100)), 'a b c');
  assert.equal(clip('\uD800x', 10), 'x');
});

test('scripts no release has: no link, and nothing counted', async () => {
  const s = setup();
  const H3 = `sha256-${Buffer.alloc(32, 3).toString('base64')}`;
  for (const scripts of [null, '', H3, `${H1} ${H3}`]) {
    const r = await s.upload({ scripts });
    assert.equal(r.status, 409, String(scripts));
    assert.deepEqual(await r.json(), { error: 'not-release' });
  }
  assert.equal([...s.env.SHARES.objects.keys()].filter((k) => k.startsWith('s/')).length, 0);
  assert.equal(s.env.LIMITS.objects.size, 0, 'no place taken in the day\'s counts');
  assert.equal((await s.upload({ scripts: H2 })).status, 201, 'a page that runs fewer of them');
});
