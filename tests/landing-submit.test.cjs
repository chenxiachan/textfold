const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

const app = fs.readFileSync(path.join(__dirname, '..', 'textfold', 'web', 'app.js'), 'utf8');
const startCode = app.slice(app.indexOf('    async function start(ref,'),
  app.indexOf('    // a file that needs the engine:'));
const formCode = app.slice(app.indexOf('    form.onsubmit = async (e) => {'),
  app.indexOf('    // a file, from the drop zone'));

function landing({ model = true, submit = async () => ({ status: 'queued' }), api = async () => ({ paper: 'shared-0123456789ab' }) } = {}) {
  const input = { value: 'https://arxiv.org/abs/2601.12345' };
  const err = { hidden: false };
  const card = { hidden: true };
  const form = {};
  const location = { href: '/' };
  const context = vm.createContext({
    form, err, card, location, destination: () => null, sel: { value: 'en' }, modelName: model ? 'model' : '',
    document: { getElementById: id => id === 'ref' ? input : null },
    t: () => ({ bad_ref: 'Invalid URL', no_model: 'No model', shared_getting: 'Bringing it in' }),
    fail: text => { err.textContent = text; err.hidden = false; },
    errText: x => x, onCard: () => () => {}, submit, api, esc: x => String(x),
  });
  vm.runInContext(`let latest = null; ${startCode}\n${formCode}`, context);
  return { input, err, card, location, submit: () => form.onsubmit({ preventDefault() {} }) };
}

test('a queued paper frees the input for the next arXiv link', async () => {
  const seen = [];
  const h = landing({ submit: async ref => { seen.push(ref); return { status: 'queued' }; } });
  await h.submit();
  assert.deepEqual(seen, ['https://arxiv.org/abs/2601.12345']);
  assert.equal(h.input.value, '');
});

test('invalid input, no model, and failed submission leave the link for correction or retry', async () => {
  const invalid = landing();
  invalid.input.value = 'wrong URL';
  await invalid.submit();
  assert.equal(invalid.input.value, 'wrong URL');

  const withoutModel = landing({ model: false });
  await withoutModel.submit();
  assert.equal(withoutModel.input.value, 'https://arxiv.org/abs/2601.12345');

  const refused = landing({ submit: async () => { throw new Error('Server unavailable'); } });
  await refused.submit();
  assert.equal(refused.input.value, 'https://arxiv.org/abs/2601.12345');
  assert.equal(refused.err.textContent, 'Server unavailable');
});

test('a slow submission never erases the next URL the reader has started typing', async () => {
  let accept;
  const h = landing({ submit: () => new Promise(resolve => { accept = resolve; }) });
  const pending = h.submit();
  h.input.value = 'https://arxiv.org/abs/2602.54321';
  accept({ status: 'queued' });
  await pending;
  assert.equal(h.input.value, 'https://arxiv.org/abs/2602.54321');
});

test('a share link comes in as it was shared, with no model asked, and opens', async () => {
  const asked = [];
  const h = landing({ model: false, api: async (path, body) => { asked.push([path, body]); return { paper: 'shared-0123456789ab' }; } });
  h.input.value = 'https://textfold-share.openshelf-pub.workers.dev/s/dPhQhl7GnmfK3BaM';
  await h.submit();
  await new Promise((r) => setImmediate(r));
  assert.equal(JSON.stringify(asked), JSON.stringify([['/api/receive', { link: 'https://textfold-share.openshelf-pub.workers.dev/s/dPhQhl7GnmfK3BaM' }]]));   // (the page's objects are of its own realm)
  assert.equal(h.location.href, '/p/shared-0123456789ab');
  assert.equal(h.input.value, '');

  const gone = landing({ api: async () => { throw new Error('share-gone'); } });
  gone.input.value = 'https://textfold-share.openshelf-pub.workers.dev/s/dPhQhl7GnmfK3BaM';
  await gone.submit();
  await new Promise((r) => setImmediate(r));
  assert.equal(gone.err.textContent, 'share-gone');
  assert.equal(gone.input.value, 'https://textfold-share.openshelf-pub.workers.dev/s/dPhQhl7GnmfK3BaM');
  assert.equal(gone.location.href, '/');
});
