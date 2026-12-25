// The server supplies a forest in creation order. Keep that sibling order even
// when a collection was moved under a parent created later.
function indexCollections(papers, folders) {
  const byFolder = new Map(), roots = [], loose = [], rank = new Map();
  for (const folder of folders.folders) {
    byFolder.set(folder.id, {folder, children: [], papers: [], count: 0, start: 0, end: 0, depth: 1});
  }
  for (const node of byFolder.values()) {
    const parent = byFolder.get(node.folder.parent);
    (parent ? parent.children : roots).push(node);
  }
  for (let i = 0; i < papers.length; i++) {
    const paper = papers[i];
    rank.set(paper.id, i);
    const node = byFolder.get(folders.of[paper.id]);
    (node ? node.papers : loose).push(paper);
  }

  // Each subtree occupies one contiguous interval in traversal order.
  const order = [], stack = roots.slice().reverse();
  while (stack.length) {
    const node = stack.pop();
    node.start = order.length;
    node.end = node.start + 1;
    node.count = node.papers.length;
    order.push(node);
    for (let i = node.children.length - 1; i >= 0; i--) {
      const child = node.children[i];
      child.depth = node.depth + 1;
      stack.push(child);
    }
  }
  for (let i = order.length - 1; i >= 0; i--) {
    const node = order[i], parent = byFolder.get(node.folder.parent);
    if (parent) {
      parent.count += node.count;
      parent.end = Math.max(parent.end, node.end);
    }
  }
  function contains(parentId, childId) {
    const parent = byFolder.get(parentId), child = byFolder.get(childId);
    return Boolean(parent && child && parent.start <= child.start && child.start < parent.end);
  }
  function papersIn(id) {
    const node = byFolder.get(id), result = [];
    if (node) {
      for (let i = node.start; i < node.end; i++) {
        for (const paper of order[i].papers) result.push(paper);
      }
    }
    return result;
  }
  return {roots, loose, rank, byFolder, order, contains, papersIn};
}
if (typeof module !== 'undefined' && module.exports) module.exports = indexCollections;
