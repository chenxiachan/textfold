const {test} = require('node:test');
const assert = require('node:assert/strict');
const indexCollections = require('../textfold/web/collection-index.js');

test('nested totals, sibling order and tied paper order survive a later-created parent', () => {
  const folders = {folders: [
    {id:'leaf', parent:'child'}, {id:'child', parent:'parent'}, {id:'side'},
    {id:'parent'}, {id:'sibling', parent:'parent'}, {id:'empty', parent:'side'},
  ], of: {a:'leaf', b:'parent', c:'child', d:'sibling', stale:'side'}};
  const papers = ['a', 'b', 'c', 'd', 'loose'].map(id => ({id}));
  const index = indexCollections(papers, folders);
  assert.deepEqual(index.order.map(n => [n.folder.id, n.depth, n.count]), [
    ['side',1,0], ['empty',2,0], ['parent',1,4], ['child',2,2], ['leaf',3,1], ['sibling',2,1],
  ]);
  assert.deepEqual(index.loose, papers.slice(-1));
  assert.equal(index.contains('parent','leaf'), true);
  assert.equal(index.contains('child','sibling'), false);
  assert.equal(index.contains('leaf','leaf'), true);
  assert.equal(index.contains('unknown','side'), false);
  const group = index.papersIn('parent').sort((a,b) => index.rank.get(a.id) - index.rank.get(b.id));
  assert.deepEqual(group, papers.slice(0,4));
  assert.deepEqual(index.papersIn('side'), []);
});

test('moving a collection or a paper recomputes counts without copying papers into their ancestors', () => {
  const folders = {folders: [{id:'a'}, {id:'b'}, {id:'c', parent:'a'}], of:{p:'c',q:'a'}};
  const papers = [{id:'q'}, {id:'p'}];
  const first = indexCollections(papers, folders);
  assert.equal(first.byFolder.get('a').count, 2);
  folders.folders[2].parent = 'b';
  delete folders.of.q;
  const next = indexCollections(papers, folders);
  assert.deepEqual(next.papersIn('a'), []);
  assert.deepEqual(next.papersIn('b'), [papers[1]]);
  assert.deepEqual(next.loose, [papers[0]]);
  assert.equal(next.byFolder.get('b').papers.length, 0);
  assert.equal(next.byFolder.get('b').count, 1);
});
