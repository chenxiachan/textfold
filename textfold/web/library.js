(function () {
  const lib = document.getElementById('lib');
  if (!lib) return;
  const $ = (s, r = document) => r.querySelector(s);
  const detailPanel = $('.lib-rp', lib);
  const addDialog = $('#lib-add-dialog');
  const actions = $('#lib-actions', lib);
  const share = $('#lib-share', lib);
  let detailTrigger = null, exporting = false, importing = false;
  const esc = (s) => String(s == null ? '' : s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

  function saved(key, fallback) {
    try { return JSON.parse(localStorage.getItem(key)) ?? fallback; }
    catch { return fallback; }
  }

  // ── the data ─────────────────────────────────────────────────────────────
  let papers = [];
  let folders = { folders: [], of: {} };
  try {
    const boot = JSON.parse(document.getElementById('boot').textContent);
    papers = boot.papers || [];
    folders = boot.folders || folders;
  } catch { /* the server's API fills it in below */ }

  let collections = indexCollections(papers, folders);
  const byId = pid => papers[collections.rank.get(pid)];

  const state = { node: { kind: 'all', id: '' }, q: '', sort: 'added', sel: new Set(), anchor: null,
    closed: saved('tf.lib.closed', []) };
  const previous = saved('tf.lib.workspace', saved('tf.lib.tabs', {}));
  const tabs = Array.isArray(previous.tabs) ? previous.tabs.filter((t, i, all) =>
    t && typeof t.pid === 'string' && collections.rank.has(t.pid)
      && all.findIndex((other) => other?.pid === t.pid) === i) : [];
  let active = tabs.some((t) => t.pid === previous.active) ? previous.active : 'library';
  const saveClosed = () => localStorage.setItem('tf.lib.closed', JSON.stringify(state.closed));

  let reloadVersion = 0;
  async function reload() {
    const version = ++reloadVersion;
    try {
      const [p, f] = await Promise.all([fetch('/api/papers').then(readJSON), fetch('/api/folders').then(readJSON)]);
      if (version !== reloadVersion) return;
      applyLibraryData(p, f);
    } catch { if (version === reloadVersion) paint(); }
  }

  async function readJSON(response) {
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    return response.json();
  }

  const nameOf = (p) => p.name || (p.titles && p.titles.zh) || p.title || p.id;
  const subOf = (p) => (p.name && (p.titles && p.titles.zh) ? p.titles.zh : '') || p.title || '';
  const yearOf = (p) => {
    const m = /^(\d{2})(\d{2})\./.exec(p.id || '');
    return m ? '20' + m[1] : '';
  };
  const dateOf = (t) => (t ? new Date(t * 1000).toISOString().slice(0, 10) : '');
  const folderOf = (pid) => folders.of[pid] || '';
  // ── what the middle shows: the node's papers, searched and sorted ─────────
  function visible() {
    let list;
    if (state.node.kind === 'folder') list = collections.papersIn(state.node.id);
    else if (state.node.kind === 'none') list = collections.loose.slice();
    else if (state.node.kind === 'recent') {
      const since = Date.now() / 1000 - 7 * 86400;
      list = papers.filter(p => (p.opened || 0) >= since);
    } else list = papers.slice();
    const q = state.q.trim().toLowerCase();
    if (q) {
      list = list.filter((p) => [p.id, p.title, nameOf(p), subOf(p), (p.authors || []).join(' '), (p.titles && p.titles.zh) || '']
        .join(' ').toLowerCase().includes(q));
    }
    const key = { added: (p) => -(p.added || 0), title: (p) => nameOf(p).toLowerCase(), opened: (p) => -(p.opened || 0), notes: (p) => -(p.notes || 0) }[state.sort] || (() => 0);
    return list.sort((a, b) => {
      const left = key(a), right = key(b);
      if (left !== right) return left < right ? -1 : 1;
      return collections.rank.get(a.id) - collections.rank.get(b.id);
    });
  }

  // ── the icons ────────────────────────────────────────────────────────────
  const ICO = {
    all: '<svg class="ln-ico" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h7"/></svg>',
    folder: '<svg class="ln-ico" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><path d="M2 4.4c0-.5.4-.9.9-.9h3l1.3 1.5h5.9c.5 0 .9.4.9.9v6.2c0 .5-.4.9-.9.9H2.9a.9.9 0 0 1-.9-.9z"/></svg>',
    car: '<svg class="ln-car" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6l4 4 4-4"/></svg>',
    none: '<svg class="ln-ico" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><circle cx="8" cy="8" r="5.6" stroke-dasharray="2 2"/></svg>',
    recent: '<svg class="ln-ico" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><circle cx="8" cy="8" r="5.6"/><path d="M8 4.6V8l2.2 1.6"/></svg>',
  };

  // ── the left: the collections ────────────────────────────────────────────
  function treeNode(kind, id, label, count, depth, kids = false, closed = false) {
    const on = state.node.kind === kind && state.node.id === id;
    return `<button class="lib-node${on ? ' on' : ''}${closed ? ' closed' : ''}" data-kind="${kind}" data-id="${esc(id)}"
        style="padding-left:${7 + depth * 13}px" title="${esc(label)}">
      ${kids ? ICO.car : '<span class="ln-car"></span>'}${ICO[kind === 'folder' ? 'folder' : kind === 'none' ? 'none' : kind === 'recent' ? 'recent' : 'all']}
      <span class="ln-t">${esc(label)}</span><span class="ln-n">${count}</span>
      ${kind === 'folder' ? `<span class="ln-more" data-more="${esc(id)}" title="集合">⋯</span>` : ''}
    </button>`;
  }

  let treeMarkup;
  function paintTree() {
    const el = $('#lib .lib-tree');
    const folded = new Set(state.closed);
    let out = treeNode('all', '', '全部论文', papers.length, 0);
    out += treeNode('recent', '', '最近打开', papers.filter((p) => (p.opened || 0) >= Date.now() / 1000 - 7 * 86400).length, 0);
    out += treeNode('none', '', '未分类', collections.loose.length, 0);
    for (let i = 0; i < collections.order.length;) {
      const node = collections.order[i], f = node.folder;
      const kids = node.children.length > 0, closed = kids && folded.has(f.id);
      out += treeNode('folder', f.id, f.name, node.count, node.depth, kids, closed);
      i = closed ? node.end : i + 1;
    }
    if (treeMarkup === out) return;
    treeMarkup = out;
    const focused = el.contains(document.activeElement) ? document.activeElement : null;
    el.innerHTML = out;
    if (focused) {
      const node = el.querySelector(`[data-kind="${focused.dataset.kind}"][data-id="${CSS.escape(focused.dataset.id)}"]`);
      (node || el.querySelector('.on'))?.focus({preventScroll: true});
    }
  }

  // ── the middle: the items ────────────────────────────────────────────────
  const rowContent = new WeakMap();
  function paintRows() {
    const rows = $('.lib-rows', lib), list = visible();
    const shown = new Set(list.map(p => p.id));
    for (const id of state.sel) if (!shown.has(id)) state.sel.delete(id);
    if (!shown.has(state.anchor)) state.anchor = null;
    $('.lib-foot-n', lib).textContent = `${list.length} 条${state.sel.size > 1 ? ` · 选中 ${state.sel.size}` : ''}`;
    const focused = rows.contains(document.activeElement) ? document.activeElement : null;
    if (!list.length) {
      rows.innerHTML = `<div class="lib-empty">${state.q ? '没有匹配的论文' : '这里还没有论文'}</div>`;
      if (focused) $('#lib-q').focus({preventScroll: true});
      return;
    }
    const existing = new Map();
    for (const row of [...rows.children]) {
      if (shown.has(row.dataset.pid)) existing.set(row.dataset.pid, row);
      else row.remove();
    }
    let next = rows.firstElementChild;
    for (const p of list) {
      const row = existing.get(p.id) || document.createElement('div');
      row.className = state.sel.has(p.id) ? 'lib-row on' : 'lib-row';
      row.dataset.pid = p.id;
      row.tabIndex = 0;
      row.title = p.title || p.id;
      const langs = (p.langs || []).map(l => `<span class="${l === 'zh' ? 'on' : ''}">${esc(l)}</span>`).join('');
      const html = `<div class="lr-t">${esc(nameOf(p))}${p.notes ? `<span class="lr-note">✎${p.notes}</span>` : ''}</div>
        <div class="lr-a">${esc((p.authors || []).slice(0, 1).join('') + ((p.authors || []).length > 1 ? ' 等' : ''))}</div>
        <div class="lr-y">${yearOf(p)}</div><div class="lr-d">${dateOf(p.added)}</div><div class="lr-l">${langs}</div>`;
      if (rowContent.get(row) !== html) {
        row.innerHTML = html;
        rowContent.set(row, html);
      }
      if (row !== next) rows.insertBefore(row, next);
      next = row.nextElementSibling;
    }
    if (focused && focused !== document.activeElement) {
      (focused.isConnected ? focused : $('#lib-q')).focus({preventScroll: true});
    }
  }

  // Keep the live input in place while metadata arrives, including during IME composition.
  const nameInput = $('#lib-dt-name'), moveSelect = $('#lib-dt-move');
  let detailPaper = null, folderOptions;
  function paintDetail() {
    if (detailPanel.hidden) return;
    const ids = [...state.sel];
    if (!ids.length) { closeDetail(); return; }
    const multi = $('.lib-rp-empty', detailPanel), single = $('.lib-dt', detailPanel);
    multi.hidden = ids.length === 1;
    single.hidden = !multi.hidden;
    if (!multi.hidden) {
      $('b', multi).textContent = String(ids.length);
      detailPaper = null;
      return;
    }
    const p = byId(ids[0]);
    if (!p) { closeDetail(); return; }
    const f = folderOf(p.id), title = nameOf(p), subtitle = subOf(p);
    $('.dt-title', single).textContent = title;
    const sub = $('.dt-sub', single);
    sub.textContent = subtitle;
    sub.hidden = !subtitle || title === subtitle;
    const fields = {id: p.id, authors: (p.authors || []).join('，') || '—', langs: (p.langs || []).join(' / ') || '—',
      folder: folders.folders.find(x => x.id === f)?.name || '未分类', added: dateOf(p.added),
      opened: p.opened ? dateOf(p.opened) : '—', notes: p.notes || 0};
    for (const node of single.querySelectorAll('[data-field]')) node.textContent = fields[node.dataset.field];
    const savedName = p.name || '';
    if (detailPaper !== p.id || nameInput.value === nameInput.defaultValue) {
      if (nameInput.value !== savedName) nameInput.value = savedName;
    }
    if (nameInput.defaultValue !== savedName) nameInput.defaultValue = savedName;
    detailPaper = p.id;
    const options = '<option value="">（不放入集合）</option>' + folders.folders.map(x =>
      `<option value="${esc(x.id)}">${esc(x.name)}</option>`).join('');
    if (folderOptions !== options) {
      moveSelect.innerHTML = options;
      folderOptions = options;
    }
    if (moveSelect.value !== f) moveSelect.value = f;
  }

  function closeDetail(restore = false) {
    restore = restore || detailPanel.contains(document.activeElement);
    detailPanel.hidden = true;
    detailPaper = null;
    if (restore) (detailTrigger?.isConnected ? detailTrigger : $('#lib-q')).focus();
    detailTrigger = null;
  }

  function syncSelection() {
    lib.querySelectorAll('.lib-row').forEach((row) => row.classList.toggle('on', state.sel.has(row.dataset.pid)));
    lib.querySelectorAll('.lib-tab-group').forEach((group) => {
      const pid = $('.lib-tab', group).dataset.tab;
      group.classList.toggle('on', active === pid);
      group.classList.toggle('selected', !detailPanel.hidden && state.sel.has(pid));
    });
    share.disabled = exporting || !state.sel.size;
    $('.lib-foot-n', lib).textContent = `${lib.querySelectorAll('.lib-row').length} 条${state.sel.size > 1 ? ` · 选中 ${state.sel.size}` : ''}`;
  }

  function inspectPaper(trigger) {
    lib.dispatchEvent(new Event('tf:show-details'));
    detailTrigger = trigger;
    detailPanel.hidden = false;
    paintDetail();
    syncSelection();
  }

  // ── the top: the tabs of the papers open ─────────────────────────────────
  function tabTitle(pid) {
    const p = byId(pid);
    const t = p ? nameOf(p) : pid;
    return t.length > 22 ? t.slice(0, 21) + '…' : t;
  }
  function paintTabs() {
    const el = $('.lib-tabs', lib);
    const prevFocus = el.contains(document.activeElement) ? document.activeElement.closest('button') : null;
    const scroll = el.scrollLeft;
    el.innerHTML = `<button type="button" class="lib-tab home${active === 'library' ? ' on' : ''}" data-tab="library">文库</button>` +
      tabs.map(({ pid }) => {
        const title = esc(nameOf(byId(pid) || { id: pid }));
        const i = panes.indexOf(pid);
        return `<div class="lib-tab-group${active === pid ? ' on' : ''}${!detailPanel.hidden && state.sel.has(pid) ? ' selected' : ''}">
          <button type="button" class="lib-tab" data-tab="${esc(pid)}" title="${title}">
            ${i >= 0 && panes.length > 1 ? `<span class="lt-slot" aria-label="第 ${i + 1} 栏">${i + 1}</span>` : ''}
            <span class="lt-t">${esc(tabTitle(pid))}</span>
          </button>
          <button type="button" class="lt-x" data-close="${esc(pid)}" title="关闭标签" aria-label="关闭 ${title}">×</button>
        </div>`;
      }).join('');
    el.scrollLeft = scroll;
    if (prevFocus) {
      const selector = prevFocus.dataset.tab !== undefined ? 'data-tab' : 'data-close';
      el.querySelector(`[${selector}="${CSS.escape(prevFocus.getAttribute(selector))}"]`)?.focus({ preventScroll: true });
    }
    if (active !== 'library') el.querySelector('.lib-tab-group.on')?.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }

  const layouts = [1, 2, 3, 4];
  const layoutSelect = $('#lib-split', lib);
  const stage = $('.lib-stage', lib);
  const validTab = (pid) => tabs.some((tab) => tab.pid === pid);
  const savedPanes = previous.panes ?? saved('tf.lib.panes', []);
  const priorPanes = Array.isArray(savedPanes) ? savedPanes : [];
  const priorLayout = previous.panes?.length || Number(localStorage.getItem('tf.lib.layout'));
  let panes = Array.from({ length: layouts.includes(priorLayout) ? priorLayout : 1 }, (_, i) => {
    const pid = priorPanes[i];
    return validTab(pid) && priorPanes.indexOf(pid) === i ? pid : null;
  });
  let focus = Math.min(panes.length - 1, Math.max(0, previous.focus ?? saved('tf.lib.focus', 0))) || 0;
  const frames = new Map();
  const placeholders = [];
  const area = (i) => `slot${i + 1}`;
  const renderOptions = (pid) => tabs.map((tab) => {
    const title = byId(tab.pid);
    return `<option value="${esc(tab.pid)}"${pid === tab.pid ? ' selected' : ''}>${esc(title ? nameOf(title) : tab.pid)}</option>`;
  }).join('');

  function frameFor(pid) {
    if (frames.has(pid)) return frames.get(pid);
    const tab = tabs.find((entry) => entry.pid === pid);
    const pane = document.createElement('section');
    pane.className = 'lib-pane';
    pane.innerHTML = '<header class="pane-bar"><select class="pane-pick"></select>'
      + '<button type="button" class="pane-x" title="移出分栏" aria-label="移出分栏">×</button></header>'
      + '<div class="pane-body"><iframe></iframe><span class="pane-loading" role="status">正在打开论文…</span></div>';
    const frame = $('iframe', pane);
    frame.title = nameOf(byId(pid));
    const loading = $('.pane-loading', pane);
    let boundDocument;
    function ready() {
      try {
        const d = frame.contentDocument;
        if (d?.URL === 'about:blank') return;
        loading.remove();
        if (!d || d === boundDocument) return;
        boundDocument = d;
        d.addEventListener('pointerdown', () => activatePane(pid), true);
        d.addEventListener('focusin', () => activatePane(pid), true);
      } catch { loading.remove(); }
    }
    frame.addEventListener('tf:reader-ready', ready);
    frame.addEventListener('load', ready);
    frame.src = `/p/${encodeURIComponent(pid)}?lang=${encodeURIComponent(tab.lang || 'zh')}&embed=1`;
    frames.set(pid, pane);
    stage.append(pane);
    return pane;
  }

  function paintStage() {
    const inLibrary = active === 'library';
    $('.lib-work', lib).hidden = !inLibrary;
    stage.hidden = inLibrary;
    layoutSelect.disabled = !tabs.length;
    layoutSelect.value = String(panes.length);
    stage.dataset.layout = String(panes.length);
    for (const [pid, pane] of frames) pane.hidden = !panes.includes(pid);
    for (let i = 0; i < panes.length; i++) {
      const pid = panes[i];
      if (!placeholders[i]) {
        const empty = document.createElement('div');
        empty.className = 'pane-empty';
        empty.dataset.slot = i;
        empty.style.gridArea = area(i);
        empty.innerHTML = '<select class="pane-pick"></select>';
        stage.append(empty);
        placeholders[i] = empty;
      }
      const empty = placeholders[i];
      empty.hidden = Boolean(pid);
      if (!pid) {
        const pick = $('select', empty);
        pick.setAttribute('aria-label', `为第 ${i + 1} 栏选择论文`);
        pick.innerHTML = '<option value="">选择已打开的论文</option>' + renderOptions(null);
        pick.disabled = !tabs.length;
        continue;
      }
      if (inLibrary && !frames.has(pid)) continue;
      const pane = frameFor(pid);
      pane.hidden = false;
      pane.dataset.slot = i;
      pane.style.gridArea = area(i);
      pane.classList.toggle('focus', i === focus);
      $('select', pane).setAttribute('aria-label', `第 ${i + 1} 栏的论文`);
      $('select', pane).innerHTML = renderOptions(pid);
    }
    for (const empty of placeholders.slice(panes.length)) empty.hidden = true;
  }

  function renderWorkspace() {
    paintStage();
    paintTabs();
    persistWorkspace();
  }

  function persistWorkspace() {
    localStorage.setItem('tf.lib.workspace', JSON.stringify({ tabs, active, panes, focus }));
    lib.dispatchEvent(new Event('tf:workspace'));
  }

  function showLibrary() {
    active = 'library';
    renderWorkspace();
  }

  function activatePane(pid) {
    const i = panes.indexOf(pid);
    if (active === 'library' || i < 0 || active === pid) return;
    focus = i;
    active = pid;
    for (const [id, pane] of frames) pane.classList.toggle('focus', id === pid);
    syncSelection();
    persistWorkspace();
  }

  function placePaper(pid, slot) {
    closeDetail();
    const old = panes.indexOf(pid);
    if (old >= 0 && old !== slot) panes[old] = panes[slot];
    panes[slot] = pid;
    focus = slot;
    active = pid;
    renderWorkspace();
  }

  function showPaper(pid) {
    if (!validTab(pid)) return;
    const shown = panes.indexOf(pid);
    const free = panes.indexOf(null);
    placePaper(pid, shown >= 0 ? shown : free >= 0 ? free : focus);
  }

  function setLayout(n) {
    if (!layouts.includes(n) || n === panes.length) return;
    const chosen = active === 'library' ? panes[focus] || tabs[0]?.pid : active;
    const kept = panes.slice(0, n);
    if (chosen && !kept.includes(chosen)) kept[kept.length === n ? n - 1 : kept.length] = chosen;
    if (n > panes.length) {
      for (const { pid } of tabs) {
        if (kept.includes(pid)) continue;
        const empty = kept.indexOf(null);
        if (empty >= 0) kept[empty] = pid;
        else if (kept.length < n) kept.push(pid);
        else break;
      }
    }
    panes = Array.from({ length: n }, (_, i) => kept[i] || null);
    if (chosen) {
      closeDetail();
      active = chosen;
      focus = panes.indexOf(chosen);
    } else focus = 0;
    renderWorkspace();
  }

  function openPaper(pid, lang) {
    const p = byId(pid);
    if (!p) return;
    const available = p.langs || [];
    if (!validTab(pid)) tabs.push({ pid, lang: lang || (available.includes('zh') ? 'zh' : available[0]) || 'zh' });
    showPaper(pid);
  }

  function closePane(i) {
    const wasActive = active === panes[i];
    panes[i] = null;
    if (!wasActive) return;
    const next = panes.findIndex(Boolean);
    focus = next < 0 ? i : next;
    active = next < 0 ? 'library' : panes[next];
  }

  function closeTab(pid) {
    const at = tabs.findIndex((t) => t.pid === pid);
    if (at < 0) return;
    tabs.splice(at, 1);
    frames.get(pid)?.remove();
    frames.delete(pid);
    const slot = panes.indexOf(pid);
    const wasActive = active === pid;
    if (slot >= 0) closePane(slot);
    if (wasActive && active === 'library' && tabs.length && panes.length === 1) {
      showPaper(tabs[Math.min(at, tabs.length - 1)].pid);
    } else renderWorkspace();
  }

  layoutSelect.addEventListener('change', () => setLayout(Number(layoutSelect.value)));
  stage.addEventListener('change', (event) => {
    const slot = event.target.closest('[data-slot]');
    if (slot && event.target.matches('.pane-pick') && validTab(event.target.value)) {
      placePaper(event.target.value, Number(slot.dataset.slot));
    }
  });

  // ── the changes ──────────────────────────────────────────────────────────
  async function post(url, body) {
    const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    const d = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(d.error || `HTTP ${r.status}`);
    return d;
  }

  async function newFolder(parent) {
    const name = prompt('集合名称');
    if (!name || !name.trim()) return;
    try {
      await post('/api/folders', { op: 'new', name: name.trim(), parent: parent || null, papers: [...state.sel] });
      state.sel.clear();
      await reload();
    } catch (e) { alert('新建集合失败：' + e.message); }
  }

  async function folderMenu(id) {
    const f = folders.folders.find((x) => x.id === id);
    if (!f) return;
    const how = prompt(`集合「${f.name}」：输入新名称重命名；留空则删除它（里面的论文回到未分类）`, '');
    if (how === null) return;
    try {
      if (how.trim()) await post('/api/folders', { op: 'rename', id, name: how.trim() });
      else if (confirm(`删除集合「${f.name}」？里面的论文会回到未分类。`)) await post('/api/folders', { op: 'delete', id });
      if (state.node.kind === 'folder' && state.node.id === id && !how.trim()) state.node = { kind: 'all', id: '' };
      await reload();
    } catch (e) { alert('操作失败：' + e.message); }
  }

  async function moveSelected(folder) {
    if (!state.sel.size) return;
    try {
      await post('/api/folders', { op: 'move', papers: [...state.sel], folder: folder || null });
      await reload();
    } catch (e) { alert('移动失败：' + e.message); }
  }

  $('#lib-rename-form').onsubmit = async event => {
    event.preventDefault();
    const pid = detailPaper, value = nameInput.value;
    if (!pid) return;
    const button = $('.lib-rename', detailPanel);
    if (button.getAttribute('aria-disabled') === 'true') return;
    button.setAttribute('aria-disabled', 'true');
    try {
      const updated = await post('/api/papers/name', {paper: pid, name: value});
      const savedName = updated.find(p => p.id === pid)?.name || '';
      if (detailPaper === pid) {
        if (nameInput.value === value && savedName !== value) nameInput.value = savedName;
        nameInput.defaultValue = savedName;
      }
      // Only apply this paper's name: other papers may have changed during the request.
      const paper = byId(pid);
      if (paper) paper.name = savedName;
      paint();
      paintStage();
      persistWorkspace();
    } catch (e) { alert('改名失败：' + e.message); }
    finally { button.removeAttribute('aria-disabled'); }
  };

  async function deleteSelected() {
    const ids = [...state.sel];
    if (!ids.length) return;
    if (!confirm(ids.length === 1 ? `删除「${nameOf(byId(ids[0]))}」？文件会进回收站，30 天内可恢复。`
      : `删除选中的 ${ids.length} 篇？`)) return;
    try {
      for (const pid of ids) await post('/api/papers/delete', { paper: pid });
      ids.forEach((pid) => closeTab(pid));
      state.sel.clear();
      await reload();
    } catch (e) { alert('删除失败：' + e.message); }
  }

  function currentFolder() { return state.node.kind === 'folder' ? state.node.id : null; }
  function destinationLabel() {
    return folders.folders.find(f => f.id === currentFolder())?.name || '文库顶层';
  }
  function showAdd() {
    $('#lib-add-to').textContent = '· ' + (currentFolder() ? destinationLabel() : '未分类');
    if (!addDialog.open) addDialog.showModal();
  }

  const batchDialog = $('#lib-batch-dialog'), batchForm = $('#lib-batch-form');
  const createFolder = $('#batch-create'), batchName = $('#batch-name');
  const batchReport = $('#batch-report');
  const historySelect = $('#batch-history'), retry = $('#batch-retry');
  let batchId = saved('tf.lib.lastBatch', ''), reportTimer, batchParent, reportVersion = 0;
  let retryRequest = null;
  function clearReport() {
    retry.hidden = true;
    retryRequest = null;
    $('p', batchReport).textContent = '正在读取进度…';
    $('ul', batchReport).replaceChildren();
  }
  function showBatch() {
    batchParent = currentFolder();
    $('#batch-parent').textContent = '导入位置 · ' + destinationLabel();
    createFolder.checked = true;
    createFolder.onchange();
    const now = new Date();
    const pad = n => String(n).padStart(2, '0');
    batchName.value = `批量导入 ${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())} ${pad(now.getHours())}-${pad(now.getMinutes())}`;
    $('#batch-error').textContent = '';
    batchDialog.showModal();
    $('#batch-text').focus();
    batchReport.hidden = true;
    clearReport();
    refreshReport(true);
  }
  createFolder.onchange = () => {
    batchName.disabled = !createFolder.checked;
    $('#batch-name-row').hidden = !createFolder.checked;
  };
  historySelect.onchange = () => {
    batchId = historySelect.value;
    localStorage.setItem('tf.lib.lastBatch', JSON.stringify(batchId));
    clearReport();
    refreshReport();
  };
  async function refreshReport(loadHistory = false) {
    clearTimeout(reportTimer);
    const version = ++reportVersion;
    if (!batchDialog.open) return;
    try {
      if (loadHistory) {
        const history = await fetch('/api/import-identifiers').then(readJSON);
        if (version !== reportVersion) return;
        historySelect.replaceChildren(...history.map(job => {
          const when = new Date(job.created * 1000).toLocaleString([], {month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit'});
          const folder = folders.folders.find(f => f.id === job.folder);
          const title = job.title === '批量导入' && folder ? folder.name : job.title;
          return new Option(`${title} · ${job.total} 篇 · ${when}`, job.id);
        }));
        if (!history.some(job => job.id === batchId)) batchId = history[0]?.id || '';
        historySelect.value = batchId;
        batchReport.hidden = !batchId;
        if (!batchId) return;
      }
      const response = await fetch('/api/import-identifiers/' + batchId);
      if (version !== reportVersion) return;
      if (response.status === 404) { refreshReport(true); return; }
      const r = await readJSON(response);
      if (version !== reportVersion) return;
      const states = { existing: '文库已有或重复', done: '已导入', queued: '排队中', running: '处理中', stopped: '已停止' };
      const reasons = { 'no-fulltext': '来源没有可读取的开放全文', 'no-model': '尚未配置生成模型', 'needs-engine': '文件等待转换引擎' };
      const lines = [], counts = new Map();
      let busy = ['running', 'queued'].includes(r.status);
      for (const item of r.entries) {
        const label = item.state === 'interrupted' ? (item.readable ? '原文已入库，生成中断' : '导入中断')
          : states[item.state] || (item.readable ? '原文已入库，生成失败' : '失败');
        counts.set(label, (counts.get(label) || 0) + 1);
        lines.push(item.ref + ' · ' + label + (item.error ? ' · ' + (reasons[item.error] || item.error) : ''));
        if (['queued', 'running'].includes(item.state)) busy = true;
      }
      for (const line of r.unmatched) lines.push('未识别 · ' + line);
      const parts = [`已识别 ${r.total} 篇`, ...[...counts].map(([label, n]) => label + ' ' + n)];
      if (r.entries.length < r.total && busy) parts.push('待解析 ' + (r.total - r.entries.length));
      if (r.duplicates) parts.push('已合并重复编号 ' + r.duplicates);
      if (r.unmatched.length) parts.push('未识别行 ' + r.unmatched.length);
      $('p', batchReport).textContent = parts.join(' · ');
      if (r.status === 'stopped') $('p', batchReport).textContent += ' · 批次已停止';
      $('ul', batchReport).replaceChildren(...lines.map(line => {
        const li = document.createElement('li'); li.textContent = line; return li;
      }));
      batchReport.hidden = false;
      const failed = r.entries.filter(item => ['error', 'interrupted'].includes(item.state) && !item.readable && item.error !== 'needs-engine');
      retryRequest = !busy && failed.length ? {text: failed.map(item => item.ref).join('\n'), lang: r.lang, folder: r.folder, name: null} : null;
      retry.hidden = !retryRequest;
      if (retryRequest) {
        retry.textContent = failed.some(item => item.state === 'interrupted')
          ? `继续导入 ${failed.length} 篇` : `重新导入失败的 ${failed.length} 篇`;
      }
      if (busy) reportTimer = setTimeout(refreshReport, 1500);
    } catch {
      if (batchDialog.open && version === reportVersion) {
        batchReport.hidden = false;
        $('p', batchReport).textContent = '暂时无法读取进度，正在重连…';
        retry.hidden = true;
        reportTimer = setTimeout(() => refreshReport(loadHistory), 3000);
      }
    }
  }
  batchDialog.addEventListener('close', () => { ++reportVersion; clearTimeout(reportTimer); });
  const batchSubmit = batchForm.querySelector('[type="submit"]');
  batchForm.onsubmit = event => {
    event.preventDefault();
    submitBatch({text: $('#batch-text').value, lang: $('#lang').value, folder: batchParent,
      name: createFolder.checked ? batchName.value.trim() : null}, false);
  };
  retry.onclick = () => { if (retryRequest) submitBatch(retryRequest, true); };
  async function submitBatch(request, isRetry) {
    if (batchSubmit.disabled) return;
    batchSubmit.disabled = retry.disabled = true;
    $('#batch-error').textContent = '';
    try {
      const result = await post('/api/import-identifiers', request);
      ++reportVersion;
      batchId = result.id;
      localStorage.setItem('tf.lib.lastBatch', JSON.stringify(batchId));
      clearReport();
      if (!isRetry) $('#batch-text').value = '';
      if (!isRetry && batchDialog.open && result.folder) {
        state.node = { kind: 'folder', id: result.folder };
        state.closed = state.closed.filter(id => !collections.contains(id, batchParent) && id !== result.folder);
        saveClosed();
        state.sel.clear(); state.anchor = null;
        state.q = $('#lib-q').value = '';
        closeDetail();
      }
      document.dispatchEvent(new Event('tf-jobs'));
      await reload();
      refreshReport(true);
    } catch (error) { $('#batch-error').textContent = error.message; }
    finally { batchSubmit.disabled = retry.disabled = false; }
  }

  // ── sharing: a generated paper packed, and a pack taken in ───────────────
  async function shareSelected() {
    const ids = [...state.sel];
    if (exporting) return;
    if (!ids.length) { alert('先在列表里选择要分享的论文。'); return; }
    if (!confirm(`将选中的 ${ids.length} 篇论文打成一个分享包？包中包含原文、译文、笔记和图片。`)) return;
    exporting = share.disabled = true;
    const label = share.textContent;
    share.textContent = '正在打包…';
    try {
      const result = await post('/api/share/prepare', { papers: ids });
      const link = document.createElement('a');
      link.href = result.download;
      link.download = '';
      document.body.append(link);
      link.click();
      link.remove();
    } catch (error) { alert('导出失败：' + error.message); }
    finally { exporting = false; share.textContent = label; share.disabled = !state.sel.size; }
  }

  async function uploadPack(file, folder) {
    const panel = $('.lib-transfer', lib), progress = $('progress', panel);
    const status = $('span', panel), cancel = $('button', panel);
    const request = new XMLHttpRequest();
    request.open('POST', '/api/share/import');
    request.responseType = 'json';
    if (folder) request.setRequestHeader('X-Folder', folder);
    status.textContent = `正在上传 · ${file.name}`;
    progress.max = file.size || 1;
    progress.value = 0;
    cancel.hidden = false;
    cancel.onclick = () => request.abort();
    panel.hidden = false;
    try {
      return await new Promise((resolve, reject) => {
        request.upload.onprogress = event => { progress.value = event.loaded; };
        request.upload.onload = () => {
          cancel.hidden = true;
          progress.removeAttribute('value');
          status.textContent = `等待文库确认 · ${file.name}`;
        };
        request.onload = () => {
          if (request.status === 200 && request.response) resolve(request.response);
          else reject(new Error(request.response?.error || `HTTP ${request.status}`));
        };
        request.onabort = () => resolve(null);
        request.onerror = () => reject(new Error('连接中断，请检查目标集合后重试。'));
        request.send(file);
      });
    } finally {
      cancel.onclick = null;
      panel.hidden = true;
    }
  }

  async function importPack(file) {
    if (!/\.zip$/i.test(file.name)) { alert('请选择 .textfold.zip 打包文件。'); return; }
    if (importing) return;
    const button = $('#lib-import'), label = button.textContent;
    importing = button.disabled = true;
    button.textContent = '正在导入…';
    try {
      const d = await uploadPack(file, currentFolder());
      if (!d) return;
      await reload();
      const imported = d.papers || (d.paper ? [d.paper] : []);
      if (imported.length) {
        const first = imported[0];
        state.sel = new Set(imported);
        state.anchor = first;
        state.node = folderOf(first) ? { kind: 'folder', id: folderOf(first) } : { kind: 'all', id: '' };
        state.q = $('#lib-q').value = '';
        paint();
        showLibrary();
        const row = lib.querySelector(`.lib-row[data-pid="${CSS.escape(first)}"]`);
        if (row) {
          inspectPaper(row);
          row.focus();
          row.scrollIntoView({ block: 'center' });
        }
      }
    } catch (e) { alert('导入失败：' + e.message); }
    finally { importing = button.disabled = false; button.textContent = label; }
  }

  // ── the painting ─────────────────────────────────────────────────────────
  function applyLibraryData(updatedPapers, updatedFolders) {
    if (!Array.isArray(updatedPapers)) return;
    papers = updatedPapers;
    if (updatedFolders?.folders) folders = updatedFolders;
    collections = indexCollections(papers, folders);
    if (state.node.kind === 'folder' && !collections.byFolder.has(state.node.id)) {
      state.node = {kind: 'all', id: ''};
    }
    for (const tab of [...tabs]) if (!byId(tab.pid)) closeTab(tab.pid);
    paint();
    paintStage();
    persistWorkspace();
  }

  function paint() {
    paintTree(); paintRows(); paintDetail(); paintTabs();
    share.disabled = exporting || !state.sel.size;
  }

  // ── the events ───────────────────────────────────────────────────────────
  lib.addEventListener('click', (e) => {
    const more = e.target.closest('[data-more]');
    if (more) { e.stopPropagation(); folderMenu(more.dataset.more); return; }
    const node = e.target.closest('.lib-node');
    if (node) {
      const kind = node.dataset.kind, id = node.dataset.id;
      if (kind === 'folder' && state.closed.includes(id) && e.target.closest('.ln-car')) {
        state.closed = state.closed.filter((x) => x !== id);
        saveClosed();
      } else if (kind === 'folder' && !state.closed.includes(id) && e.target.closest('.ln-car')) {
        state.closed.push(id); saveClosed();
      }
      state.node = { kind, id };
      state.sel.clear();
      state.anchor = null;
      paint();
      return;
    }
    const pane = e.target.closest('.lib-pane');
    if (pane && e.target.closest('.pane-x')) {
      closePane(Number(pane.dataset.slot));
      renderWorkspace();
      return;
    }
    const close = e.target.closest('[data-close]');
    if (close) { closeTab(close.dataset.close); return; }
    const tab = e.target.closest('.lib-tab');
    if (tab) {
      const pid = tab.dataset.tab;
      if (pid === 'library') showLibrary();
      else showPaper(pid);
      return;
    }
    const row = e.target.closest('.lib-row');
    if (row) {
      const pid = row.dataset.pid;
      if (e.shiftKey && state.anchor) {
        const list = visible().map((p) => p.id);
        const a = list.indexOf(state.anchor), b = list.indexOf(pid);
        if (a >= 0 && b >= 0) { state.sel.clear(); list.slice(Math.min(a, b), Math.max(a, b) + 1).forEach((x) => state.sel.add(x)); }
      } else if (e.ctrlKey || e.metaKey) {
        if (state.sel.has(pid)) state.sel.delete(pid); else state.sel.add(pid);
        state.anchor = pid;
      } else {
        state.sel.clear(); state.sel.add(pid); state.anchor = pid;
      }
      inspectPaper(row);
      return;
    }
    if (e.target.closest('#lib-detail-close')) { closeDetail(true); syncSelection(); return; }
    if (e.target.closest('.lib-open')) { openPaper([...state.sel][0]); return; }
    if (e.target.closest('.lib-del')) { deleteSelected(); return; }
    if (e.target.closest('.dt-move-all')) {
      const names = ['（不放入集合）'].concat(folders.folders.map((f) => f.name));
      const pick = prompt('移动到哪个集合？输入名称：\n' + names.join('\n'));
      if (pick == null) return;
      const f = folders.folders.find((x) => x.name === pick.trim());
      moveSelected(f ? f.id : null); return;
    }
    if (e.target.closest('#lib-add')) { showAdd(); return; }
    if (e.target.closest('#lib-batch')) { showBatch(); return; }
    if (e.target.closest('#lib-settings')) { $('#open-settings').click(); return; }
    if (e.target.closest('#lib-share')) { shareSelected(); return; }
    if (e.target.closest('#lib-import')) { $('#lib-import-file').click(); }
  });

  document.addEventListener('click', (e) => {
    if (actions.open && (!actions.contains(e.target) || e.target.closest('.lib-action-list a, .lib-action-list button'))) actions.open = false;
  });
  actions.addEventListener('keydown', (e) => {
    if (e.key !== 'Escape' || !actions.open) return;
    e.stopPropagation();
    actions.open = false;
    $('summary', actions).focus();
  });
  lib.addEventListener('tf:show-chat', () => {
    closeDetail();
    syncSelection();
  });

  lib.addEventListener('dblclick', (e) => {
    if (e.shiftKey || e.ctrlKey || e.metaKey || e.altKey) return;
    const row = e.target.closest('.lib-row');
    if (row) openPaper(row.dataset.pid);
  });

  lib.addEventListener('click', (e) => {
    if (e.target.closest('#lib-new-folder')) { newFolder(null); }
  });

  lib.addEventListener('change', async (e) => {
    if (e.target.id === 'lib-import-file' && e.target.files && e.target.files[0]) {
      await importPack(e.target.files[0]);
      e.target.value = '';
      return;
    }
    if (e.target.id === 'lib-dt-move') moveSelected(e.target.value || null);
    if (e.target.id === 'lib-sort') { state.sort = e.target.value; paintRows(); }
  });

  lib.addEventListener('input', (e) => {
    if (e.target.id !== 'lib-q') return;
    state.q = e.target.value;
    paintRows();
    if (!detailPanel.hidden) paintDetail();
    syncSelection();
  });

  lib.addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    if (e.key === 'Escape' && !detailPanel.hidden) {
      closeDetail(true);
      syncSelection();
      return;
    }
    const tab = e.target.closest('.lib-tab[data-tab]:not(.home)');
    const row = e.target.closest('.lib-row');
    if (e.key === 'Enter' && (tab || row)) {
      e.preventDefault();
      openPaper(tab?.dataset.tab || row.dataset.pid);
      return;
    }
    if (row && e.key === ' ') {
      e.preventDefault();
      row.click();
      return;
    }
    if (e.target.id !== 'lib-q' && !row) return;
    if (e.target.id === 'lib-q' && e.key === 'Enter') {
      const id = state.sel.size === 1 ? [...state.sel][0] : visible()[0]?.id;
      if (id) { e.preventDefault(); openPaper(id); }
    }
    if (row && e.key === 'Delete' && state.sel.size) { e.preventDefault(); deleteSelected(); }
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      const list = visible().map((p) => p.id);
      const at = list.indexOf(row?.dataset.pid || [...state.sel][0]);
      const next = list[Math.min(list.length - 1, Math.max(0, at + (e.key === 'ArrowDown' ? 1 : -1)))];
      if (!next) return;
      e.preventDefault();
      state.sel = new Set([next]); state.anchor = next;
      const target = lib.querySelector(`.lib-row[data-pid="${CSS.escape(next)}"]`);
      inspectPaper(target);
      target?.focus();
    }
  });

  // ── the start ────────────────────────────────────────────────────────────
  window.__tfLib = {
    showLibrary, openPaper, setLayout, currentFolder, showAdd,
    importFiles(files) {
      document.dispatchEvent(new CustomEvent('tf:import-files', { detail: files }));
    },
    async openFromLanding(pid, lang) {
      if (!byId(pid)) await reload();
      if (!byId(pid)) return false;
      addDialog.close();
      openPaper(pid, lang);
      return true;
    },
    refreshPapers: applyLibraryData,
    listPapers: () => papers,
    openPapers: () => [...tabs].sort((a, b) => Number(b.pid === active) - Number(a.pid === active))
      .map(({ pid }) => ({ id: pid, title: byId(pid) ? nameOf(byId(pid)) : pid })),
  };
  document.documentElement.classList.add('has-lib');
  lib.hidden = false;
  paint();
  if (active !== 'library') showPaper(active); else showLibrary();
})();
