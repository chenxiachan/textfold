(() => {
  const panel = document.getElementById('lib-ai');
  const workspace = window.__tfLib;
  if (!panel || !workspace) return;

  const lib = document.getElementById('lib');
  const el = (id) => document.getElementById(id);
  const toggle = el('lib-ai-toggle');
  const sources = el('ai-sources');
  const feed = el('ai-feed');
  const status = el('ai-status');
  const input = el('ai-question');
  const send = el('ai-send');
  const stop = el('ai-stop');
  const excluded = new Set();
  let available = [];
  let selectionKey = '';
  let history = [];
  let running = null;

  function selected() {
    return workspace.openPapers().filter(({ id }) => !excluded.has(id));
  }

  function syncScope() {
    const papers = workspace.openPapers();
    for (const id of excluded) if (!papers.some((paper) => paper.id === id)) excluded.delete(id);
    if (JSON.stringify(papers) !== JSON.stringify(available)) {
      available = papers;
      if (papers.length) {
        sources.replaceChildren(...papers.map(({ id, title }) => {
          const label = document.createElement('label');
          const check = document.createElement('input');
          check.type = 'checkbox';
          check.value = id;
          check.checked = !excluded.has(id);
          const name = document.createElement('span');
          name.textContent = title;
          label.append(check, name);
          return label;
        }));
      } else sources.textContent = '从文库打开论文后即可提问。';
    }
    const count = selected().length;
    el('ai-scope-summary').textContent = `论文来源 · ${count} 篇`;
    send.disabled = Boolean(running) || !count || count > 12;
    if (!running && count > 12) status.textContent = '每轮最多选 12 篇论文。';
    else if (status.textContent === '每轮最多选 12 篇论文。') status.textContent = '';
  }

  function show(open, restoreFocus = true) {
    if (open) lib.dispatchEvent(new Event('tf:show-chat'));
    panel.hidden = !open;
    toggle.setAttribute('aria-expanded', String(open));
    if (open) { syncScope(); input.focus(); }
    else if (restoreFocus) toggle.focus();
  }

  toggle.addEventListener('click', () => show(panel.hidden));
  el('ai-close').addEventListener('click', () => show(false));
  lib.addEventListener('tf:workspace', syncScope);
  lib.addEventListener('tf:show-details', () => show(false, false));
  panel.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !event.isComposing) show(false);
  });
  sources.addEventListener('change', ({ target }) => {
    if (target.checked) excluded.delete(target.value); else excluded.add(target.value);
    syncScope();
  });
  stop.addEventListener('click', () => running?.abort());
  el('ai-new').addEventListener('click', () => {
    running?.abort();
    running = null;
    stop.hidden = true;
    history = [];
    selectionKey = '';
    status.textContent = '';
    feed.replaceChildren();
    input.value = '';
    syncScope();
    input.focus();
  });
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.isComposing) {
      event.preventDefault();
      if (!send.disabled) el('ai-form').requestSubmit();
    }
  });

  function message(text, kind) {
    const item = document.createElement('div');
    item.className = `ai-message ${kind}`;
    item.textContent = text;
    feed.append(item);
    feed.scrollTop = feed.scrollHeight;
    return item;
  }

  function renderAnswer(node, answer, evidence) {
    const parts = answer.split(/(\[P\d+\.\d+\])/g);
    node.replaceChildren(...parts.map((part) => {
      const hit = evidence[part.slice(1, -1)];
      if (!hit || !/^\[P\d+\.\d+\]$/.test(part)) return document.createTextNode(part);
      const link = document.createElement('a');
      link.href = `/p/${encodeURIComponent(hit.paper)}#u=${encodeURIComponent(hit.unit)}&level=full`;
      link.textContent = part;
      link.title = hit.title;
      link.target = '_blank';
      link.rel = 'noopener';
      return link;
    }));
  }

  function renderSources(node, items, omitted) {
    const footer = document.createElement('details');
    const summary = document.createElement('summary');
    summary.textContent = `本轮来源 · ${items.length} 篇`;
    const list = document.createElement('ul');
    for (const item of items) {
      const li = document.createElement('li');
      li.textContent = `${item.title} · ${item.full ? '全文' : `${item.count} 段摘录`}`;
      list.append(li);
    }
    if (omitted.length) {
      const li = document.createElement('li');
      li.textContent = `无法读取：${omitted.join('、')}`;
      list.append(li);
    }
    footer.append(summary, list);
    node.after(footer);
    footer.className = 'ai-used';
  }

  async function ask(question, paperIds) {
    const controller = new AbortController();
    running = controller;
    stop.hidden = false;
    syncScope();
    status.textContent = '正在读取论文…';
    const idsKey = [...paperIds].sort().join('|');
    if (selectionKey !== idsKey) history = [];
    selectionKey = idsKey;
    message(question, 'user');
    const reply = message('', 'answer');
    let answer = '';
    let evidence = {};
    let completed = false;
    let queued = false;

    function onEvent(event) {
      if (event.type === 'sources') {
        evidence = event.citations;
        renderSources(reply, event.papers, event.omitted);
        status.textContent = '等待 DeepSeek 回复…';
      }
      if (event.type === 'delta') {
        answer += event.text;
        status.textContent = '';
        if (!queued) {
          queued = true;
          requestAnimationFrame(() => {
            const following = feed.scrollHeight - feed.scrollTop - feed.clientHeight < 80;
            renderAnswer(reply, answer, evidence);
            if (following) feed.scrollTop = feed.scrollHeight;
            queued = false;
          });
        }
      }
      if (event.type === 'error') throw new Error(event.error);
      if (event.type === 'done') completed = true;
    }

    try {
      const response = await fetch('/api/paper-chat', {
        method: 'POST', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ papers: paperIds, question, history }),
      });
      if (!response.ok) throw new Error((await response.json()).error || `HTTP ${response.status}`);
      const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
      try {
        let buffer = '';
        for (;;) {
          const { value, done } = await reader.read();
          if (done) break;
          buffer += value;
          const lines = buffer.split('\n');
          buffer = lines.pop();
          lines.filter(Boolean).forEach((line) => onEvent(JSON.parse(line)));
        }
      } finally {
        await reader.cancel().catch(() => {});
      }
      if (!completed || !answer.trim()) throw new Error('回复中断或为空，可以重试。');
      history = [...history, { question, answer: answer.slice(0, 6000) }].slice(-4);
      status.textContent = '';
    } catch (error) {
      if (running !== controller) return;
      status.textContent = controller.signal.aborted ? '已停止生成。' : error.message;
      if (!answer) reply.remove();
      if (!input.value) input.value = question;
    } finally {
      if (running === controller) {
        running = null;
        stop.hidden = true;
        syncScope();
      }
    }
  }

  el('ai-form').addEventListener('submit', (event) => {
    event.preventDefault();
    const question = input.value.trim();
    const paperIds = selected().map(({ id }) => id);
    if (running || !question || !paperIds.length || paperIds.length > 12) return;
    input.value = '';
    ask(question, paperIds);
  });
  syncScope();
})();
