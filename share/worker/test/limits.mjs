// Durable Objects in memory, as many of them as the Worker uses (Limits): one object for each name, its storage a Map,
// and one request at a time, as Cloudflare runs an object.
import { Limits } from '../src/index.js';

export class LimitsNamespace {
  constructor() {
    this.objects = new Map();
  }

  idFromName(name) {
    return name;
  }

  get(id) {
    if (!this.objects.has(id)) {
      const data = new Map();
      const one = { data, alarm: null };
      const storage = {
        get: async (keys) => new Map(keys.filter((k) => data.has(k)).map((k) => [k, data.get(k)])),
        put: async (entries) => { for (const [k, v] of Object.entries(entries)) data.set(k, v); },
        setAlarm: async (t) => { one.alarm = t; },
        deleteAll: async () => { data.clear(); },
      };
      one.object = new Limits({ storage });
      let queue = Promise.resolve();
      one.stub = { fetch: (url, init) => {
        const run = queue.then(() => one.object.fetch(new Request(url, init)));
        queue = run.catch(() => {});
        return run;
      } };
      this.objects.set(id, one);
    }
    return this.objects.get(id).stub;
  }
}
