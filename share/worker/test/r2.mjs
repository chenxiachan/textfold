// An R2 bucket in memory, as much of one as the Worker uses: put (a stream read as it comes), get, head, delete.
// It notes whether each put was given a stream, so a test can see the file was never held whole by the Worker.

export class R2 {
  constructor() {
    this.objects = new Map();
    this.puts = [];
  }

  async put(key, value, opts = {}) {
    const stream = value instanceof ReadableStream;
    let bytes;
    if (value == null) bytes = new Uint8Array();
    else if (typeof value === 'string') bytes = new TextEncoder().encode(value);
    else if (stream) bytes = new Uint8Array(await new Response(value).arrayBuffer());
    else if (value instanceof ArrayBuffer) bytes = new Uint8Array(value);
    else bytes = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    this.puts.push({ key, stream });
    const o = { key, bytes, httpMetadata: { ...(opts.httpMetadata || {}) }, customMetadata: { ...(opts.customMetadata || {}) }, uploaded: new Date() };
    this.objects.set(key, o);
    return this.#meta(o);
  }

  #meta(o) {
    return { key: o.key, size: o.bytes.length, httpMetadata: o.httpMetadata, customMetadata: o.customMetadata, uploaded: o.uploaded };
  }

  async head(key) {
    const o = this.objects.get(key);
    return o ? this.#meta(o) : null;
  }

  async get(key) {
    const o = this.objects.get(key);
    if (!o) return null;
    const bytes = o.bytes;
    return { ...this.#meta(o), body: new Response(bytes.slice()).body,
             text: async () => new TextDecoder().decode(bytes), json: async () => JSON.parse(new TextDecoder().decode(bytes)) };
  }

  async delete(key) {
    this.objects.delete(key);
  }
}
