// TextFold's share links. The app sends the file its Download makes (one self-contained HTML page); it is kept 14
// days in R2 and shown inside a page of ours, with a header that lets only TextFold's own scripts run in it: the
// hashes of the scripts each release puts in such a file (share-hashes.json, published with the release). The file
// is never parsed, hashed or held here (10 ms of CPU a request): it streams in and out, as the app sent it (gzipped,
// so kept at about half its size; a browser unpacks it). How many links a day, from one address and from everyone,
// and how many bytes in all, a Durable Object counts (Limits, one a day). See DEPLOY.md.

const DAYS = 14;   // how long every link lasts
const ID = /^[A-Za-z0-9]{16}$/;
const VERSION = /^\d{1,3}\.\d{1,3}\.\d{1,4}$/;
const HASH = /^sha256-[A-Za-z0-9+/]{43}=$/;
const ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
const DAY_MS = 86400000;
const SITE = 'https://chenxiachan.github.io/textfold/';
// GLOBAL_BYTES_DAY: 500 MiB a day, kept 14 days, is at most 7 GiB in the bucket, within R2's free 10 GB
const DEFAULTS = { MAX_BYTES: 26214400, PER_IP_DAY: 20, GLOBAL_DAY: 200, GLOBAL_BYTES_DAY: 524288000,
                   HASHES_BASE: 'https://github.com/chenxiachan/textfold/releases/download/v' };

const PAGE_CSP = "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'";
const COMMON = { 'X-Content-Type-Options': 'nosniff', 'X-Robots-Tag': 'noindex, nofollow', 'Referrer-Policy': 'no-referrer' };
// the app's icon (textfold/web/template.html), in the page itself: a browser that finds none asks for /favicon.ico,
// one more request a look
const ICON = "data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 44 44%27%3E%3Crect width=%2744%27 height=%2744%27 rx=%2710%27 fill=%27%23FAF9F7%27/%3E%3Crect x=%278%27 y=%2711%27 width=%2728%27 height=%275%27 rx=%272.5%27 fill=%27%236B5CE7%27/%3E%3Crect x=%278%27 y=%2720%27 width=%2719%27 height=%275%27 rx=%272.5%27 fill=%27%236B5CE7%27 opacity=%270.4%27/%3E%3Crect x=%278%27 y=%2729%27 width=%2710%27 height=%275%27 rx=%272.5%27 fill=%27%23E08A3C%27/%3E%3C/svg%3E";

// the bar's few words, in the 12 languages TextFold's interface speaks (English for the rest)
export const WORDS = {
  en: { download: 'Download HTML', add: 'Add to my TextFold', get_q: 'TextFold did not open?', get_a: 'Get it free on GitHub',
        get_b: 'It needs version {v} or later. With it, click again, or paste this link into New in TextFold.', expires: 'Link expires on {date}', frame: 'The shared text', report: 'Report',
        gone_t: 'This link has expired', gone_b: 'A link shared from TextFold lasts 14 days. Ask the person who shared it for a new one.',
        none_t: 'No such link', none_b: 'This link does not exist, or the person who shared it has taken it down.',
        down_t: 'This text cannot be shown right now', down_b: 'Please try again in a while.' },
  zh: { download: '下载 HTML', add: '导入我的 TextFold', get_q: 'TextFold 没有打开？', get_a: '到 GitHub 免费下载',
        get_b: '需要 {v} 或更新的版本。装好后再点一次，或者把这个链接粘贴到 TextFold 的“新建”里。', expires: '链接 {date} 失效', frame: '分享的文本', report: '举报',
        gone_t: '链接已过期', gone_b: 'TextFold 分享的链接有效 14 天。请向分享的人要一个新链接。',
        none_t: '没有这个链接', none_b: '链接不存在，或者分享的人已经撤回。',
        down_t: '现在无法显示', down_b: '请稍后再试。' },
  'zh-TW': { download: '下載 HTML', add: '匯入我的 TextFold', get_q: 'TextFold 沒有開啟？', get_a: '到 GitHub 免費下載',
        get_b: '需要 {v} 或更新的版本。裝好後再點一次，或把這個連結貼到 TextFold 的「新增」裡。', expires: '連結 {date} 失效', frame: '分享的文字', report: '檢舉',
        gone_t: '連結已過期', gone_b: 'TextFold 分享的連結有效 14 天。請向分享的人要一個新連結。',
        none_t: '沒有這個連結', none_b: '連結不存在，或分享的人已經撤回。',
        down_t: '目前無法顯示', down_b: '請稍後再試。' },
  ja: { download: 'HTML をダウンロード', add: '自分の TextFold に取り込む', get_q: 'TextFold が開きませんでしたか？', get_a: 'GitHub から無料で入手',
        get_b: 'バージョン {v} 以降が必要です。入れたらもう一度クリックするか、このリンクを TextFold の「新規」に貼り付けてください。', expires: 'リンクの有効期限：{date}', frame: '共有されたテキスト', report: '報告',
        gone_t: 'このリンクは期限切れです', gone_b: 'TextFold で共有したリンクの有効期間は 14 日です。共有した人に新しいリンクを頼んでください。',
        none_t: 'このリンクはありません', none_b: 'リンクが存在しないか、共有した人が取り下げました。',
        down_t: 'いまは表示できません', down_b: 'しばらくしてからもう一度お試しください。' },
  ko: { download: 'HTML 다운로드', add: '내 TextFold로 가져오기', get_q: 'TextFold가 열리지 않았나요?', get_a: 'GitHub에서 무료로 받기',
        get_b: '{v} 이상 버전이 필요합니다. 설치한 뒤 다시 누르거나, 이 링크를 TextFold의 "새로 만들기"에 붙여 넣으세요.', expires: '링크 만료일: {date}', frame: '공유된 텍스트', report: '신고',
        gone_t: '만료된 링크입니다', gone_b: 'TextFold로 공유한 링크는 14일 동안 유효합니다. 공유한 사람에게 새 링크를 요청하세요.',
        none_t: '없는 링크입니다', none_b: '링크가 없거나 공유한 사람이 내렸습니다.',
        down_t: '지금은 표시할 수 없습니다', down_b: '잠시 후 다시 시도해 주세요.' },
  es: { download: 'Descargar HTML', add: 'Añadir a mi TextFold', get_q: '¿No se abrió TextFold?', get_a: 'Descárgalo gratis en GitHub',
        get_b: 'Hace falta la versión {v} o posterior. Con ella, vuelve a hacer clic, o pega este enlace en «Nuevo» de TextFold.', expires: 'El enlace caduca el {date}', frame: 'El texto compartido', report: 'Denunciar',
        gone_t: 'Este enlace ha caducado', gone_b: 'Un enlace compartido desde TextFold dura 14 días. Pide uno nuevo a quien lo compartió.',
        none_t: 'Este enlace no existe', none_b: 'El enlace no existe, o quien lo compartió lo ha retirado.',
        down_t: 'Ahora no se puede mostrar', down_b: 'Vuelve a intentarlo dentro de un rato.' },
  fr: { download: 'Télécharger le HTML', add: 'Ajouter à mon TextFold', get_q: 'TextFold ne s’est pas ouvert ?', get_a: 'Téléchargez-le gratuitement sur GitHub',
        get_b: 'Il faut la version {v} ou plus récente. Ensuite, cliquez à nouveau, ou collez ce lien dans « Nouveau » de TextFold.', expires: 'Le lien expire le {date}', frame: 'Le texte partagé', report: 'Signaler',
        gone_t: 'Ce lien a expiré', gone_b: 'Un lien partagé depuis TextFold dure 14 jours. Demandez-en un nouveau à la personne qui l’a partagé.',
        none_t: 'Ce lien n’existe pas', none_b: 'Ce lien n’existe pas, ou la personne qui l’a partagé l’a retiré.',
        down_t: 'Impossible d’afficher ce texte pour l’instant', down_b: 'Réessayez dans un moment.' },
  de: { download: 'HTML herunterladen', add: 'Zu meinem TextFold hinzufügen', get_q: 'TextFold hat sich nicht geöffnet?', get_a: 'Kostenlos auf GitHub laden',
        get_b: 'Nötig ist Version {v} oder neuer. Danach erneut klicken oder diesen Link in TextFold unter „Neu“ einfügen.', expires: 'Der Link läuft am {date} ab', frame: 'Der geteilte Text', report: 'Melden',
        gone_t: 'Dieser Link ist abgelaufen', gone_b: 'Ein aus TextFold geteilter Link gilt 14 Tage. Bitte die Person, die ihn geteilt hat, um einen neuen.',
        none_t: 'Diesen Link gibt es nicht', none_b: 'Dieser Link existiert nicht, oder die Person, die ihn geteilt hat, hat ihn zurückgezogen.',
        down_t: 'Der Text kann gerade nicht angezeigt werden', down_b: 'Bitte versuche es später noch einmal.' },
  pt: { download: 'Baixar HTML', add: 'Adicionar ao meu TextFold', get_q: 'O TextFold não abriu?', get_a: 'Baixe grátis no GitHub',
        get_b: 'É preciso a versão {v} ou mais recente. Com ela, clique de novo, ou cole este link em “Novo” no TextFold.', expires: 'O link expira em {date}', frame: 'O texto compartilhado', report: 'Denunciar',
        gone_t: 'Este link expirou', gone_b: 'Um link compartilhado pelo TextFold dura 14 dias. Peça um novo a quem o compartilhou.',
        none_t: 'Este link não existe', none_b: 'O link não existe, ou quem o compartilhou o retirou.',
        down_t: 'Não é possível mostrar agora', down_b: 'Tente de novo daqui a pouco.' },
  it: { download: 'Scarica l’HTML', add: 'Aggiungi al mio TextFold', get_q: 'TextFold non si è aperto?', get_a: 'Scaricalo gratis da GitHub',
        get_b: 'Serve la versione {v} o successiva. Poi fai di nuovo clic, oppure incolla questo link in «Nuovo» di TextFold.', expires: 'Il link scade il {date}', frame: 'Il testo condiviso', report: 'Segnala',
        gone_t: 'Questo link è scaduto', gone_b: 'Un link condiviso da TextFold dura 14 giorni. Chiedine uno nuovo a chi l’ha condiviso.',
        none_t: 'Questo link non esiste', none_b: 'Il link non esiste, oppure chi l’ha condiviso l’ha ritirato.',
        down_t: 'Impossibile mostrarlo ora', down_b: 'Riprova tra poco.' },
  ru: { download: 'Скачать HTML', add: 'Добавить в мой TextFold', get_q: 'TextFold не открылся?', get_a: 'Скачайте его бесплатно на GitHub',
        get_b: 'Нужна версия {v} или новее. Установив её, нажмите ещё раз или вставьте эту ссылку в «Новый» в TextFold.', expires: 'Ссылка действует до {date}', frame: 'Присланный текст', report: 'Пожаловаться',
        gone_t: 'Срок действия ссылки истёк', gone_b: 'Ссылка из TextFold действует 14 дней. Попросите того, кто ею поделился, прислать новую.',
        none_t: 'Такой ссылки нет', none_b: 'Ссылки не существует, или тот, кто ею поделился, её удалил.',
        down_t: 'Сейчас показать не получается', down_b: 'Попробуйте ещё раз чуть позже.' },
  hi: { download: 'HTML डाउनलोड करें', add: 'मेरे TextFold में जोड़ें', get_q: 'TextFold नहीं खुला?', get_a: 'GitHub से मुफ़्त पाएँ',
        get_b: 'इसके लिए संस्करण {v} या नया चाहिए। उसके बाद फिर से क्लिक करें, या यह लिंक TextFold में "नया" में चिपकाएँ।', expires: 'लिंक {date} को समाप्त होगा', frame: 'साझा किया गया पाठ', report: 'रिपोर्ट करें',
        gone_t: 'इस लिंक की अवधि समाप्त हो गई है', gone_b: 'TextFold से साझा किया गया लिंक 14 दिन चलता है। साझा करने वाले से नया लिंक माँगें।',
        none_t: 'ऐसा कोई लिंक नहीं है', none_b: 'यह लिंक मौजूद नहीं है, या साझा करने वाले ने इसे हटा दिया है।',
        down_t: 'अभी दिखाया नहीं जा सकता', down_b: 'कृपया थोड़ी देर बाद फिर कोशिश करें।' },
};
const DATE_LOCALE = { zh: 'zh-CN', 'zh-TW': 'zh-TW' };

/** The reader's language from Accept-Language: the first of TextFold's 12 by the weights given, else English. */
export function pickLang(header) {
  const asked = String(header || '').split(',').map((part, i) => {
    const [tag, ...params] = part.trim().split(';');
    const q = params.map((p) => p.trim()).find((p) => p.startsWith('q='));
    return { tag: tag.trim().toLowerCase(), q: q ? Number(q.slice(2)) : 1, i };
  }).filter((x) => x.tag && x.q > 0 && !Number.isNaN(x.q)).sort((a, b) => b.q - a.q || a.i - b.i);
  for (const { tag } of asked) {
    if (tag.startsWith('zh')) return /-(tw|hk|mo|hant)\b/.test(tag) ? 'zh-TW' : 'zh';
    const base = tag.split('-')[0];
    if (WORDS[base]) return base;
  }
  return 'en';
}

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const hex = (buf) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');
const sha256hex = async (s) => hex(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)));
const num = (v, d) => (/^\d+$/.test(String(v ?? '')) ? Number(v) : d);
const dec = (s) => { try { return decodeURIComponent(s || ''); } catch { return ''; } };
const keyOf = (id) => `s/${id}`;

function randomChars(n) {   // without the bias of a plain modulo: 248 = 4 × 62
  let out = '';
  while (out.length < n) {
    for (const b of crypto.getRandomValues(new Uint8Array(n * 2))) if (b < 248 && out.length < n) out += ALPHABET[b % 62];
  }
  return out;
}

/** A title or a name for R2's custom metadata (2 KB in all): its characters percent-encoded, cut whole to max. */
export function clip(s, max) {
  let out = '';
  for (const ch of String(s || '').replace(/[\u0000-\u001f\u007f]/g, ' ').trim()) {
    let e;
    try { e = encodeURIComponent(ch); } catch { continue; }   // (a lone surrogate)
    if (out.length + e.length > max) break;
    out += e;
  }
  return out;
}

/** A name a file can have on any system, without its extension. */
export function fileName(name) {
  const bare = (x) => x.replace(/^[.\s]+|[.\s]+$/g, '');   // (no leading dots, nor a trailing dot or space: Windows)
  const s = bare([...bare(String(name || '').replace(/[\\/:*?"<>|\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' '))].slice(0, 150).join(''));
  return s || 'TextFold';
}

function disposition(name) {   // RFC 6266: an ASCII name for old clients, the whole one in UTF-8 (RFC 5987)
  const ascii = name.replace(/[^\x20-\x7e]/g, '_').replace(/["\\%]/g, '_');
  const star = encodeURIComponent(name).replace(/['()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  return `attachment; filename="${ascii}.html"; filename*=UTF-8''${star}.html`;
}

/** The part of an address one subscriber holds: an IPv4 address whole, an IPv6 one's /64. */
export function ipKey(ip) {
  ip = String(ip || '').trim().toLowerCase();
  if (!ip) return 'unknown';
  if (!ip.includes(':')) return ip;
  const v4 = /(\d{1,3}(?:\.\d{1,3}){3})$/.exec(ip);   // ::ffff:1.2.3.4
  if (v4) return v4[1];
  const [head, tail] = ip.split('::');
  const h = head ? head.split(':') : [];
  const t = tail === undefined ? [] : (tail ? tail.split(':') : []);
  const full = tail === undefined ? h : [...h, ...Array(Math.max(0, 8 - h.length - t.length)).fill('0'), ...t];
  return `${full.slice(0, 4).map((x) => (parseInt(x, 16) || 0).toString(16)).join(':')}::/64`;
}

function older(version, min) {
  if (!min || !VERSION.test(min)) return false;
  const a = version.split('.').map(Number), b = min.split('.').map(Number);
  for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] < b[i];
  return false;
}

function json(status, body) {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', ...COMMON } });
}

function safeJSON(text) { try { return JSON.parse(text); } catch { return null; } }

function validHashes(data, version) {
  if (!data || typeof data !== 'object' || data.version !== version || !Array.isArray(data.scripts)) return null;
  const s = data.scripts;
  return s.length >= 1 && s.length <= 32 && s.every((x) => typeof x === 'string' && HASH.test(x)) ? s : null;
}

/** The hashes of the scripts a release puts in its files: {scripts} or {error: 'missing' | 'unavailable'}. Kept in R2
 * once read from the release; never anything looser. */
async function hashesFor(env, version, fetcher) {
  const key = `hashes/${version}.json`;
  const kept = await env.SHARES.get(key);
  if (kept) {
    const s = validHashes(safeJSON(await kept.text()), version);
    if (s) return { scripts: s };
  }
  let r;
  try {
    r = await fetcher(`${env.HASHES_BASE || DEFAULTS.HASHES_BASE}${version}/share-hashes.json`,
                      { redirect: 'follow', headers: { 'User-Agent': 'textfold-share' } });
  } catch {
    return { error: 'unavailable' };
  }
  if (r.status === 404) return { error: 'missing' };
  if (!r.ok || num(r.headers.get('content-length'), 0) > 16384) return { error: 'unavailable' };
  const text = await r.text();
  const s = text.length <= 16384 && validHashes(safeJSON(text), version);
  if (!s) return { error: 'unavailable' };
  await env.SHARES.put(key, JSON.stringify({ version, scripts: s }), { httpMetadata: { contentType: 'application/json' } });
  return { scripts: s };
}

/** One day's counts: links from each address (by a hash of it), links and bytes from everyone. Cloudflare runs an object
 * one event at a time and holds new ones while its storage is read or written, so a count is read and raised with no
 * other request in between (two uploads at once cannot both see the last free place). Its counts are deleted two days
 * after its first link (an alarm). */
export class Limits {
  constructor(ctx) {
    this.ctx = ctx;
  }

  async fetch(request) {
    const a = await request.json();
    const s = this.ctx.storage, me = `ip:${a.who}`;
    const got = await s.get([me, 'links', 'bytes']);
    const mine = got.get(me) || 0, links = got.get('links') || 0, bytes = got.get('bytes') || 0;
    if (mine >= a.perIp || links >= a.links || bytes + a.bytes > a.total) return Response.json({ ok: false });
    if (!links) await s.setAlarm(Date.now() + 2 * DAY_MS);
    await s.put({ [me]: mine + 1, links: links + 1, bytes: bytes + a.bytes });
    return Response.json({ ok: true });
  }

  async alarm() {
    await this.ctx.storage.deleteAll();
  }
}

/** A place in the day's counts for an upload of so many bytes: true when there is one (and it is taken), false when the
 * day is full for this address or for everyone; null when the counts cannot be reached. */
async function take(env, day, ask) {
  try {
    const r = await env.LIMITS.get(env.LIMITS.idFromName(day)).fetch('https://limits/take', { method: 'POST', body: JSON.stringify(ask) });
    return r.ok ? (await r.json()).ok === true : null;
  } catch {
    return null;
  }
}

const STYLE = `:root{--bg:#fbfaf7;--fg:#1f2328;--muted:#6b6f76;--line:#e4e1da;--btn:#1f2328;--btnfg:#fbfaf7;color-scheme:light}
@media (prefers-color-scheme:dark){:root{--bg:#17181a;--fg:#e8e6e3;--muted:#9a9ca1;--line:#2c2e31;--btn:#e8e6e3;--btnfg:#17181a;color-scheme:dark}}
*{box-sizing:border-box}html,body{margin:0;height:100%}
body{background:var(--bg);color:var(--fg);font:14px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,"Noto Sans",sans-serif}`;

function page(status, lang, title, body, { framed = false, cache = false, script = null } = {}) {
  const html = `<!doctype html><html lang="${esc(lang)}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">` +
    `<meta name="robots" content="noindex, nofollow"><meta name="referrer" content="no-referrer"><link rel="icon" href="${ICON}"><title>${esc(title)}</title><style>${STYLE}${body.style || ''}</style></head>` +
    `<body>${body.html}${script ? `<script>${script.text}</script>` : ''}</body></html>`;
  return new Response(html, { status, headers: {
    'Content-Type': 'text/html; charset=utf-8', ...COMMON,
    'Content-Security-Policy': `${PAGE_CSP}${script ? `; script-src '${script.hash}'` : ''}; frame-ancestors ${framed ? "'self'" : "'none'"}`,
    'Cache-Control': cache ? 'private, max-age=300' : 'no-store' } });
}

// "Add to my TextFold": the link handed to the app (textfold://, which TextFold registers from IMPORT_FROM on), and
// when the page is still in front two seconds later, so that no app took it, a line saying where TextFold is had. A
// page cannot ask whether an app is there; a browser's own question (Open TextFold?) may keep the page in front, so
// the line only offers, and goes nowhere by itself.
export const IMPORT_FROM = '0.10.60';
const GET = { en: 'https://github.com/chenxiachan/textfold#get-started',
              zh: 'https://github.com/chenxiachan/textfold/blob/main/README.zh-CN.md#%E5%BC%80%E5%A7%8B%E4%BD%BF%E7%94%A8' };
export const ADD_SCRIPT = "document.getElementById('add').addEventListener('click',function(){var g=document.getElementById('get')," +
  "left=false;function away(){left=true}window.addEventListener('blur',away,{once:true});" +
  "document.addEventListener('visibilitychange',away,{once:true});setTimeout(function(){if(!left)g.hidden=false},2000)})";
let addHash = null;   // (its hash, once: crypto is not to be used before a request comes)
async function addScript() {
  if (!addHash) addHash = `sha256-${btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(ADD_SCRIPT)))))}`;
  return { text: ADD_SCRIPT, hash: addHash };
}

function notice(status, lang, which, framed) {   // 404, 410, 503: a line, and what to do
  const w = WORDS[lang];
  return page(status, lang, `${w[`${which}_t`]} · TextFold`, {
    style: `main{max-width:34rem;margin:0 auto;padding:18vh 16px 0}h1{font-size:20px;font-weight:600;margin:0 0 8px}p{margin:0;color:var(--muted)}
a{color:var(--muted)}footer{margin-top:28px;font-size:13px}`,
    html: `<main><h1>${esc(w[`${which}_t`])}</h1><p>${esc(w[`${which}_b`])}</p><footer><a href="${SITE}" target="_top">TextFold</a></footer></main>` }, { framed });
}

async function wrapper(lang, id, meta, env, origin) {
  const w = WORDS[lang];
  const add = `textfold://import?link=${encodeURIComponent(`${origin}/s/${id}`)}`;
  const get = GET[lang === 'zh-TW' ? 'zh' : lang] || GET.en;
  const cjk = ['zh', 'zh-TW', 'ja'].includes(lang);   // (their stops are full width, with no space around them)
  const title = dec(meta.title) || 'TextFold';
  let date = meta.expires.slice(0, 10);
  try { date = new Intl.DateTimeFormat(DATE_LOCALE[lang] || lang, { dateStyle: 'long', timeZone: 'UTC' }).format(new Date(meta.expires)); } catch { /* the ISO day */ }
  const to = (env.REPORT_URL || '').replace('{link}', encodeURIComponent(`${origin}/s/${id}`));   // (the link reported, to find it by)
  const report = /^(https:|mailto:)/.test(to) ? `<a class="rep" href="${esc(to)}" target="_blank" rel="noopener noreferrer">${esc(w.report)}</a>` : '';
  return page(200, lang, `${title} · TextFold`, {
    style: `body{display:flex;flex-direction:column;height:100vh;height:100dvh}
.bar{display:flex;flex-wrap:wrap;align-items:center;gap:6px 14px;padding:8px 16px;border-bottom:1px solid var(--line);font-size:13px}
.brand{font-weight:600;color:var(--fg);text-decoration:none}
.title{flex:1 1 12em;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.exp,.rep{color:var(--muted)}
.dl,.add{padding:4px 12px;border-radius:6px;text-decoration:none;font-weight:500;white-space:nowrap}
.dl{background:var(--btn);color:var(--btnfg)}
.add{border:1px solid var(--btn);color:var(--fg);padding:3px 11px}
.get{margin:0;padding:8px 16px;border-bottom:1px solid var(--line);font-size:13px;color:var(--muted)}
.get a{color:var(--fg);font-weight:500}
iframe{flex:1;width:100%;border:0;display:block;background:#fff}`,
    html: `<header class="bar"><a class="brand" href="${SITE}" target="_blank" rel="noopener noreferrer">TextFold</a>` +
      `<span class="title" title="${esc(title)}">${esc(title)}</span><span class="exp">${esc(w.expires.replace('{date}', date))}</span>${report}` +
      `<a class="add" id="add" href="${esc(add)}">${esc(w.add)}</a>` +
      `<a class="dl" href="/s/${id}/file" download>${esc(w.download)}</a></header>` +
      `<p class="get" id="get" hidden>${esc(w.get_q)}${cjk ? '' : ' '}<a href="${esc(get)}" target="_blank" rel="noopener noreferrer">${esc(w.get_a)}</a>` +
      `${cjk ? '。' : lang === 'hi' ? '। ' : '. '}${esc(w.get_b.replace('{v}', IMPORT_FROM))}</p>` +
      `<iframe src="/s/${id}/view" title="${esc(w.frame)}" allow="clipboard-write; fullscreen"></iframe>` }, { cache: true, script: await addScript() });
}

async function upload(request, env, url, now, fetcher) {
  const q = url.searchParams, version = q.get('version') || '';
  const len = request.headers.get('content-length') || '';
  if (!VERSION.test(version) || !/^\d+$/.test(len) || Number(len) === 0 || !request.body) return json(400, { error: 'bad-request' });
  if (Number(len) > num(env.MAX_BYTES, DEFAULTS.MAX_BYTES)) return json(413, { error: 'too-big' });
  if (!env.SALT || !env.LIMITS) return json(503, { error: 'not-configured' });   // (an address is never kept without the salt)
  if (older(version, env.MIN_VERSION)) return json(400, { error: 'old-version' });
  const h = await hashesFor(env, version, fetcher);   // a link that could never be shown is not made
  if (h.error === 'missing') return json(400, { error: 'unknown-version' });
  if (h.error) return json(503, { error: 'unavailable' });
  // the scripts the app's pages run, as it names them: each one the release's, or its pages would open with nothing
  // running (a build from source whose reader changed since the release it is numbered as)
  const named = (request.headers.get('x-textfold-scripts') || '').split(/\s+/).filter(Boolean);
  if (!named.length || named.length > 32 || named.some((s) => !h.scripts.includes(s))) return json(409, { error: 'not-release' });
  const day = new Date(now).toISOString().slice(0, 10);   // (a request refused above takes no place in the day's counts)
  const placed = await take(env, day, {
    who: await sha256hex(env.SALT + day + ipKey(request.headers.get('cf-connecting-ip'))), bytes: Number(len),
    perIp: num(env.PER_IP_DAY, DEFAULTS.PER_IP_DAY), links: num(env.GLOBAL_DAY, DEFAULTS.GLOBAL_DAY),
    total: num(env.GLOBAL_BYTES_DAY, DEFAULTS.GLOBAL_BYTES_DAY) });
  if (placed === null) return json(503, { error: 'unavailable' });
  if (!placed) return json(429, { error: 'limit' });
  const id = randomChars(16);
  const token = hex(crypto.getRandomValues(new Uint8Array(32)));
  const expires = new Date(now + DAYS * DAY_MS).toISOString();
  const gz = /^application\/gzip\s*(;|$)/i.test(request.headers.get('content-type') || '');   // (the app's way)
  await env.SHARES.put(keyOf(id), request.body, {   // streamed as it comes
    httpMetadata: { contentType: 'text/html; charset=utf-8' },
    customMetadata: { expires, version, name: clip(fileName(q.get('name')), 240), title: clip(q.get('title'), 900),
                      size: len, token: await sha256hex(token), ...(gz ? { enc: 'gzip' } : {}) } });
  return json(201, { id, url: `${url.origin}/s/${id}`, expires, token });
}

async function remove(request, env, id) {
  const o = ID.test(id) ? await env.SHARES.head(keyOf(id)) : null;
  if (!o) return json(404, { error: 'not-found' });
  const m = /^Bearer\s+([0-9a-fA-F]{64})$/.exec(request.headers.get('authorization') || '');
  const want = o.customMetadata?.token || '';
  const got = m ? await sha256hex(m[1].toLowerCase()) : '';
  let diff = got.length === want.length && want.length ? 0 : 1;   // (a comparison that takes as long either way)
  for (let i = 0; i < want.length && i < got.length; i++) diff |= got.charCodeAt(i) ^ want.charCodeAt(i);
  if (diff) return json(403, { error: 'forbidden' });
  await env.SHARES.delete(keyOf(id));
  return new Response(null, { status: 204, headers: { 'Cache-Control': 'no-store', ...COMMON } });
}

async function shared(request, env, id, part, now, fetcher) {
  const lang = pickLang(request.headers.get('accept-language'));
  const head = request.method === 'HEAD';
  const strip = (r) => (head ? new Response(null, { status: r.status, headers: r.headers }) : r);
  const framed = part === '/view';
  if (!ID.test(id)) return strip(notice(404, lang, 'none', framed));
  if (framed) {   // the file itself only inside our page (a browser says where a request goes)
    const dest = request.headers.get('sec-fetch-dest');
    if (dest && dest !== 'iframe') return new Response(null, { status: 302, headers: { Location: `/s/${id}`, 'Cache-Control': 'no-store', ...COMMON } });
  }
  const withBody = !head && part;   // the bar's page needs only the metadata
  const o = withBody ? await env.SHARES.get(keyOf(id)) : await env.SHARES.head(keyOf(id));
  const drop = () => { if (o && o.body) o.body.cancel().catch(() => {}); };
  if (!o) return strip(notice(404, lang, 'none', framed));
  const meta = o.customMetadata || {};
  if (!(Date.parse(meta.expires) > now)) { drop(); return strip(notice(410, lang, 'gone', framed)); }
  if (!part) return strip(await wrapper(lang, id, meta, env, new URL(request.url).origin));
  if (part === '/file') {
    return file(o, head, { 'Content-Type': 'application/octet-stream', 'Content-Disposition': disposition(fileName(dec(meta.name))),
                           'Cache-Control': 'private, max-age=300', ...COMMON });
  }
  const h = VERSION.test(meta.version || '') && !older(meta.version, env.MIN_VERSION) ? await hashesFor(env, meta.version, fetcher) : { error: 'old' };
  if (h.error) { drop(); return strip(notice(503, lang, 'down', true)); }
  const csp = `default-src 'none'; script-src ${h.scripts.map((s) => `'${s}'`).join(' ')} blob: 'wasm-unsafe-eval'; worker-src blob:; ` +
    "style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src data: blob:; " +
    "form-action 'none'; base-uri 'none'; frame-ancestors 'self'";
  return file(o, head, { 'Content-Type': 'text/html; charset=utf-8', 'Content-Security-Policy': csp, 'Cache-Control': 'private, max-age=300', ...COMMON });
}

/** The file as it is kept: one the app sent gzipped goes out gzipped, for the browser to unpack ('manual': the runtime
 * would otherwise pack it again). */
function file(o, head, headers) {
  const gz = (o.customMetadata || {}).enc === 'gzip';
  if (gz) headers['Content-Encoding'] = 'gzip';
  if (head) headers['Content-Length'] = String(o.size);
  return new Response(head ? null : o.body, { status: 200, headers, ...(gz ? { encodeBody: 'manual' } : {}) });
}

/** The Worker; now and fetch can be given (the tests). */
export function makeWorker({ now = () => Date.now(), fetcher = (...a) => fetch(...a) } = {}) {
  return {
    async fetch(request, env) {
      const url = new URL(request.url), p = url.pathname, method = request.method;
      if (p === '/api/shares') return method === 'POST' ? upload(request, env, url, now(), fetcher) : json(404, { error: 'not-found' });
      let m = /^\/api\/shares\/([^/]+)$/.exec(p);
      if (m) return method === 'DELETE' ? remove(request, env, m[1]) : json(404, { error: 'not-found' });
      m = /^\/s\/([^/]+)(\/view|\/file)?$/.exec(p);
      if (m && (method === 'GET' || method === 'HEAD')) return shared(request, env, m[1], m[2] || '', now(), fetcher);
      const r = notice(404, pickLang(request.headers.get('accept-language')), 'none', false);
      return method === 'HEAD' ? new Response(null, { status: 404, headers: r.headers }) : r;
    },
  };
}

export default makeWorker();
