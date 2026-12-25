'use strict';

const { execFile, spawn } = require('node:child_process');
const fs = require('node:fs/promises');
const path = require('node:path');
const { createWriteStream } = require('node:fs');
const readline = require('node:readline');

function libraryDirectory(env, platform, home) {
  const override = env.TEXTFOLD_DATA || env.PAPERFOLD_DATA;
  if (override) return path.resolve(override);
  if (platform === 'darwin') return path.join(home, 'Library', 'Application Support', 'TextFold');
  if (platform === 'win32') return path.join(env.LOCALAPPDATA || path.join(home, 'AppData', 'Local'), 'TextFold');
  return path.join(env.XDG_DATA_HOME || path.join(home, '.local', 'share'), 'textfold');
}

function runtimePaths(payload, source, platform, bundled, packaged) {
  if (!bundled && packaged) throw new Error('The bundled Python executable is missing.');
  if (!bundled) return { python: platform === 'win32' ? 'python' : 'python3', code: source };
  return {
    python: platform === 'win32' ? path.join(payload, 'python', 'python.exe') : path.join(payload, 'python', 'bin', 'python3'),
    code: path.join(payload, 'app'),
  };
}

function localAddress(record) {
  if (record?.format !== 'textfold/server' || record.version !== 1 ||
      !Number.isInteger(record.port) || record.port < 1 || record.port > 65535 ||
      !Number.isInteger(record.pid) || record.pid < 1) return null;
  const address = `http://127.0.0.1:${record.port}`;
  return record.url === address ? address : null;
}

async function readRecord(data) {
  try { return JSON.parse(await fs.readFile(path.join(data, 'server.json'), 'utf8')); }
  catch (error) {
    if (error.code === 'ENOENT' || error instanceof SyntaxError) return null;
    throw error;
  }
}

function processAlive(pid) {
  try { process.kill(pid, 0); return true; }
  catch (error) { return error.code === 'EPERM'; }
}

async function responds(record, address, existing) {
  try {
    const health = await fetch(`${address}/api/health`, { signal: AbortSignal.timeout(1200), redirect: 'error' });
    if (health.ok) {
      const data = await health.json();
      return data.pid === record.pid && data.protocol === 1 && data.version === record.textfold;
    }
    if (!existing || health.status !== 404) return false;
    const response = await fetch(`${address}/api/papers`, { signal: AbortSignal.timeout(2200), redirect: 'error' });
    return response.ok && Array.isArray(await response.json());
  } catch {
    return false;
  }
}

function childEnv(env, home, platform, data) {
  const win = platform === 'win32';
  const extra = win
    ? [path.join(env.APPDATA || path.join(home, 'AppData', 'Roaming'), 'npm'), path.join(env.ProgramFiles || 'C:\\Program Files', 'nodejs')]
    : [...(platform === 'darwin' ? ['/opt/homebrew/bin'] : []), '/usr/local/bin'];
  const key = Object.keys(env).find((item) => item.toUpperCase() === 'PATH') || 'PATH';
  return {
    ...env,
    [key]: [...extra, path.join(home, '.local', 'bin'), env[key] || (win ? '' : '/usr/bin:/bin')].filter(Boolean).join(path.delimiter),
    TEXTFOLD_DATA: data,
    TEXTFOLD_RUNTIME_ID: 'desktop',
    PYTHONNOUSERSITE: '1',
    PYTHONDONTWRITEBYTECODE: '1',
    PYTHONUTF8: '1',
  };
}

class Backend {
  constructor({ runtime, data, home, version, env = process.env, platform = process.platform, onCopy = () => {}, onExit = () => {} }) {
    Object.assign(this, { runtime, data, version, platform, env: childEnv(env, home, platform, data), onCopy, onExit });
    this.logPath = path.join(data, 'server.log');
    this.child = null;
    this.closing = false;
  }

  async start() {
    await fs.mkdir(this.data, { recursive: true });
    const record = await readRecord(this.data);
    const address = localAddress(record);
    if (address && processAlive(record.pid)) {
      if (record.textfold === this.version && await responds(record, address, true)) return { address, owned: false };
      throw new Error('Another TextFold server uses this library. Close it or choose another TEXTFOLD_DATA directory.');
    }
    if (this.closing) throw new Error('TextFold is closing.');
    const log = createWriteStream(this.logPath, { flags: 'a' });
    log.on('error', (error) => process.stderr.write(`TextFold log: ${error.message}\n`));
    const line = (text) => log.write(`${new Date().toISOString()} ${text}\n`);
    line(`TextFold ${this.version} starts (${this.platform} ${process.arch})`);
    let copying = false;
    let failure = null;
    const child = this.child = this.launch(['serve', '--port', '0']);
    for (const stream of [child.stdout, child.stderr]) {
      readline.createInterface({ input: stream }).on('line', (text) => {
        line(text);
        if (!copying && text.includes('copying the library')) {
          copying = true;
          this.onCopy();
        }
      });
    }
    child.once('error', (error) => { failure = error; });
    child.once('close', (code, signal) => {
      this.child = null;
      failure ||= new Error(`TextFold backend exited (${code ?? signal}).`);
      log.end();
      if (!this.closing) this.onExit(failure);
    });

    const began = Date.now();
    while (Date.now() - began < (copying ? 20 * 60_000 : 25_000)) {
      if (failure) throw failure;
      if (this.closing) throw new Error('TextFold is closing.');
      const current = await readRecord(this.data);
      const ownAddress = localAddress(current);
      if (ownAddress && current.pid === child.pid && await responds(current, ownAddress, false)) {
        return { address: ownAddress, owned: true };
      }
      await new Promise((resolve) => setTimeout(resolve, 125));
    }
    await this.stop();
    throw new Error('TextFold backend did not become ready.');
  }

  launch(args) {
    return spawn(this.runtime.python, ['-s', '-u', '-m', 'textfold', ...args], {
      cwd: this.runtime.code, env: this.env, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true,
    });
  }

  stop() {
    this.closing = true;
    const child = this.child;
    if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return Promise.resolve();
    return new Promise((resolve) => {
      const timeout = setTimeout(() => {
        child.kill('SIGKILL');
        resolve();
      }, 5000);
      child.once('close', () => { clearTimeout(timeout); resolve(); });
      if (this.platform === 'win32') execFile('taskkill', ['/PID', String(child.pid), '/T', '/F'], { windowsHide: true },
        (error) => { if (error) child.kill(); });
      else child.kill();
    });
  }
}

module.exports = { Backend, libraryDirectory, runtimePaths, localAddress };
