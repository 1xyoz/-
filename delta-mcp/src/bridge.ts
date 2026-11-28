import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { randomUUID, timingSafeEqual } from "node:crypto";
import { readFileSync } from "node:fs";
import type { BridgeConfig } from "./config.js";

const MAX_BODY_BYTES = 8 * 1024 * 1024;
const MAX_LOGS_PER_POLL = 1_000;
const MAX_LOG_MESSAGE_CHARS = 8_000;
const REMOVE_AFTER_MS = 10 * 60_000;

export interface LogEntry {
  seq: number;
  time: string;
  type: string;
  message: string;
}

interface Command {
  id: string;
  op: string;
  args: Record<string, unknown>;
}

interface Pending {
  clientId: string;
  resolve: (value: CommandResult) => void;
  timer: NodeJS.Timeout;
}

export interface CommandResult {
  ok: boolean;
  result?: unknown;
  error?: unknown;
  traceback?: unknown;
  output?: unknown;
}

interface HeldPoll {
  res: ServerResponse;
  timer: NodeJS.Timeout;
}

interface Client {
  id: string;
  info: Record<string, unknown>;
  remoteAddress: string;
  firstSeen: number;
  lastSeen: number;
  queue: Command[];
  /** Commands written in the most recent /poll response; requeued if the next poll does not ack them. */
  lastDelivered: Command[];
  held?: HeldPoll;
  logs: LogEntry[];
  logSeq: number;
  disconnected: boolean;
}

export interface ClientSummary {
  id: string;
  connected: boolean;
  remoteAddress: string;
  firstSeen: string;
  lastSeen: string;
  secondsSinceSeen: number;
  queued: number;
  info: Record<string, unknown>;
}

export class BridgeError extends Error {}

export type McpHttpHandler = (req: IncomingMessage, res: ServerResponse, body: unknown) => Promise<void>;

const HOST_RE = /^[A-Za-z0-9.\-]+(:\d{1,5})?$|^\[[0-9A-Fa-f:.]+\](:\d{1,5})?$/;

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

export class Bridge {
  private readonly clients = new Map<string, Client>();
  private readonly pending = new Map<string, Pending>();
  private server?: Server;
  private sweepTimer?: NodeJS.Timeout;
  private readonly tokenBytes: Buffer;
  private mcpHandler?: McpHttpHandler;
  /** Base URL seen on the last authenticated MCP request (e.g. https://name.onrender.com). */
  private observedBase?: string;

  constructor(
    private readonly config: BridgeConfig,
    private readonly clientScriptPath: string,
    private readonly log: (msg: string) => void,
  ) {
    this.tokenBytes = Buffer.from(config.token, "utf8");
  }

  start(): Promise<void> {
    return new Promise((resolve, reject) => {
      const server = createServer((req, res) => {
        this.handle(req, res).catch((err) => {
          this.log(`request error: ${err instanceof Error ? err.message : String(err)}`);
          if (!res.headersSent) this.json(res, 500, { error: "internal error" });
        });
      });
      server.requestTimeout = 0; // long polls are held deliberately
      server.headersTimeout = 30_000;
      server.keepAliveTimeout = 5_000;
      server.once("error", reject);
      server.listen(this.config.port, this.config.host, () => {
        server.off("error", reject);
        this.server = server;
        this.sweepTimer = setInterval(() => this.sweep(), 2_000);
        this.sweepTimer.unref();
        resolve();
      });
    });
  }

  async stop(): Promise<void> {
    if (this.sweepTimer) clearInterval(this.sweepTimer);
    for (const client of this.clients.values()) this.releaseHeld(client);
    for (const [id, p] of this.pending) {
      clearTimeout(p.timer);
      p.resolve({ ok: false, error: "bridge shutting down" });
      this.pending.delete(id);
    }
    await new Promise<void>((resolve) => (this.server ? this.server.close(() => resolve()) : resolve()));
  }

  setMcpHandler(handler: McpHttpHandler): void {
    this.mcpHandler = handler;
  }

  /** Public base URL for loader lines: DELTA_MCP_PUBLIC_URL, else what MCP requests arrived on. */
  publicBase(): string | undefined {
    return this.config.publicUrl ?? this.observedBase;
  }

  // ---------- API used by MCP tools ----------

  listClients(): ClientSummary[] {
    const now = Date.now();
    return [...this.clients.values()]
      .sort((a, b) => b.lastSeen - a.lastSeen)
      .map((c) => ({
        id: c.id,
        connected: !c.disconnected,
        remoteAddress: c.remoteAddress,
        firstSeen: new Date(c.firstSeen).toISOString(),
        lastSeen: new Date(c.lastSeen).toISOString(),
        secondsSinceSeen: Math.round((now - c.lastSeen) / 100) / 10,
        queued: c.queue.length,
        info: c.info,
      }));
  }

  /** Explicit id, or the most recently active connected client. */
  resolveClient(clientId?: string): Client {
    if (clientId) {
      const c = this.clients.get(clientId);
      if (!c) throw new BridgeError(`unknown client "${clientId}" (see list_clients)`);
      if (c.disconnected) throw new BridgeError(`client "${clientId}" is disconnected`);
      return c;
    }
    let best: Client | undefined;
    for (const c of this.clients.values()) {
      if (!c.disconnected && (!best || c.lastSeen > best.lastSeen)) best = c;
    }
    if (!best) {
      throw new BridgeError(
        "no executor connected. Run the loader from bridge_info inside Delta, then retry.",
      );
    }
    return best;
  }

  getLogs(clientId: string | undefined, sinceSeq: number, limit: number, contains?: string, types?: string[]) {
    const client = this.resolveClientForLogs(clientId);
    const needle = contains?.toLowerCase();
    const typeSet = types && types.length ? new Set(types) : undefined;
    const matched = client.logs.filter(
      (e) =>
        e.seq > sinceSeq &&
        (!typeSet || typeSet.has(e.type)) &&
        (!needle || e.message.toLowerCase().includes(needle)),
    );
    return {
      clientId: client.id,
      latestSeq: client.logSeq,
      returned: Math.min(limit, matched.length),
      matched: matched.length,
      entries: matched.slice(-limit),
    };
  }

  sendCommand(clientId: string | undefined, op: string, args: Record<string, unknown>, timeoutMs: number) {
    const client = this.resolveClient(clientId);
    const command: Command = { id: randomUUID(), op, args };
    return new Promise<CommandResult & { clientId: string }>((resolve) => {
      const timer = setTimeout(() => {
        this.pending.delete(command.id);
        const idx = client.queue.findIndex((c) => c.id === command.id);
        if (idx >= 0) client.queue.splice(idx, 1);
        resolve({
          clientId: client.id,
          ok: false,
          error:
            idx >= 0
              ? `timed out after ${timeoutMs} ms: the executor never picked the command up`
              : `timed out after ${timeoutMs} ms waiting for the executor's result`,
        });
      }, timeoutMs);
      this.pending.set(command.id, {
        clientId: client.id,
        timer,
        resolve: (r) => resolve({ ...r, clientId: client.id }),
      });
      client.queue.push(command);
      this.flush(client);
    });
  }

  // ---------- HTTP side (executor) ----------

  private resolveClientForLogs(clientId?: string): Client {
    if (clientId) {
      const c = this.clients.get(clientId);
      if (!c) throw new BridgeError(`unknown client "${clientId}"`);
      return c;
    }
    let best: Client | undefined;
    for (const c of this.clients.values()) if (!best || c.lastSeen > best.lastSeen) best = c;
    if (!best) throw new BridgeError("no executor has connected yet");
    return best;
  }

  private tokenMatches(given: string): boolean {
    const buf = Buffer.from(given, "utf8");
    return buf.length === this.tokenBytes.length && timingSafeEqual(buf, this.tokenBytes);
  }

  private authorized(req: IncomingMessage, url: URL): boolean {
    const header = req.headers["x-mcp-token"];
    return this.tokenMatches((typeof header === "string" ? header : undefined) ?? url.searchParams.get("t") ?? "");
  }

  /** Base URL the request arrived on; https when a TLS-terminating proxy says so. */
  private requestBase(req: IncomingMessage): string | undefined {
    if (this.config.publicUrl) return this.config.publicUrl;
    const host = req.headers.host ?? "";
    if (!HOST_RE.test(host)) return undefined;
    const fwd = req.headers["x-forwarded-proto"];
    const proto = (Array.isArray(fwd) ? fwd[0] : fwd)?.split(",")[0]?.trim() === "https" ? "https" : "http";
    return `${proto}://${host}`;
  }

  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url ?? "/", "http://bridge.invalid");
    if (url.pathname === "/" && req.method === "GET") {
      res.writeHead(200, { "Content-Type": "text/plain" });
      res.end("delta-mcp");
      return;
    }
    if (url.pathname.startsWith("/.well-known/")) {
      // No OAuth: the secret is the token in the MCP path. 404 tells MCP clients there is no auth server.
      this.json(res, 404, { error: "not found" });
      return;
    }
    if (url.pathname.startsWith("/mcp/") && this.mcpHandler) {
      if (!this.tokenMatches(url.pathname.slice(5))) {
        this.json(res, 401, { error: "bad token" });
        return;
      }
      this.observedBase = this.requestBase(req) ?? this.observedBase;
      const body = req.method === "POST" ? await this.readBody(req) : undefined;
      await this.mcpHandler(req, res, body);
      return;
    }
    if (!this.authorized(req, url)) {
      this.json(res, 401, { error: "bad token" });
      return;
    }
    if (req.method === "GET" && url.pathname === "/client.lua") {
      this.serveClient(req, res);
      return;
    }
    if (req.method !== "POST") {
      this.json(res, 404, { error: "not found" });
      return;
    }
    const raw = await this.readBody(req);
    const body = isRecord(raw) ? raw : undefined;
    if (body === undefined) {
      this.json(res, 400, { error: "body must be a JSON object" });
      return;
    }
    switch (url.pathname) {
      case "/hello":
        return this.onHello(req, res, body);
      case "/poll":
        return this.onPoll(req, res, body);
      case "/result":
        return this.onResult(res, body);
      case "/bye":
        return this.onBye(res, body);
      default:
        this.json(res, 404, { error: "not found" });
    }
  }

  private serveClient(req: IncomingMessage, res: ServerResponse): void {
    // The base URL becomes a Lua string literal; requestBase only accepts host[:port] syntax.
    const baseUrl = this.requestBase(req);
    if (!baseUrl) {
      this.json(res, 400, { error: "unexpected Host header" });
      return;
    }
    const src = readFileSync(this.clientScriptPath, "utf8")
      .replace('"__MCP_URL__"', JSON.stringify(baseUrl))
      .replace('"__MCP_TOKEN__"', JSON.stringify(this.config.token));
    res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" });
    res.end(src);
  }

  private onHello(req: IncomingMessage, res: ServerResponse, body: Record<string, unknown>): void {
    const info = isRecord(body.info) ? body.info : {};
    const now = Date.now();
    const client: Client = {
      id: randomUUID().slice(0, 8),
      info,
      remoteAddress: req.socket.remoteAddress ?? "?",
      firstSeen: now,
      lastSeen: now,
      queue: [],
      lastDelivered: [],
      logs: [],
      logSeq: 0,
      disconnected: false,
    };
    this.clients.set(client.id, client);
    const player = isRecord(info.player) ? info.player.name : undefined;
    this.log(`executor connected: ${client.id} from ${client.remoteAddress} (player ${String(player ?? "?")}, place ${String(info.placeId ?? "?")})`);
    this.json(res, 200, { clientId: client.id, pollHoldMs: this.config.pollHoldMs });
  }

  private onPoll(req: IncomingMessage, res: ServerResponse, body: Record<string, unknown>): void {
    const client = typeof body.clientId === "string" ? this.clients.get(body.clientId) : undefined;
    if (!client || client.disconnected) {
      this.json(res, 410, { error: "unknown client, send /hello again" });
      return;
    }
    client.lastSeen = Date.now();
    this.appendLogs(client, body.logs);

    const acked = new Set(Array.isArray(body.ack) ? body.ack.filter((x): x is string => typeof x === "string") : []);
    const lost = client.lastDelivered.filter((c) => !acked.has(c.id) && this.pending.has(c.id));
    if (lost.length) client.queue.unshift(...lost);
    client.lastDelivered = [];

    this.releaseHeld(client);
    const timer = setTimeout(() => {
      if (client.held?.res === res) {
        client.held = undefined;
        this.json(res, 200, { commands: [] });
      }
    }, this.config.pollHoldMs);
    client.held = { res, timer };
    res.on("close", () => {
      if (client.held?.res === res) {
        clearTimeout(timer);
        client.held = undefined;
      }
    });
    this.flush(client);
  }

  private onResult(res: ServerResponse, body: Record<string, unknown>): void {
    const id = typeof body.id === "string" ? body.id : "";
    const client = typeof body.clientId === "string" ? this.clients.get(body.clientId) : undefined;
    if (client) {
      client.lastSeen = Date.now();
      this.appendLogs(client, body.logs);
    }
    const p = this.pending.get(id);
    if (p && client && p.clientId === client.id) {
      this.pending.delete(id);
      clearTimeout(p.timer);
      p.resolve({
        ok: body.ok === true,
        result: body.result,
        error: body.error,
        traceback: body.traceback,
        output: body.output,
      });
    }
    this.json(res, 200, { accepted: Boolean(p) });
  }

  private onBye(res: ServerResponse, body: Record<string, unknown>): void {
    const client = typeof body.clientId === "string" ? this.clients.get(body.clientId) : undefined;
    if (client) {
      this.appendLogs(client, body.logs);
      this.markDisconnected(client, "executor script stopped");
    }
    this.json(res, 200, {});
  }

  /** Answer a held poll with everything queued. */
  private flush(client: Client): void {
    const held = client.held;
    if (!held || client.queue.length === 0) return;
    if (held.res.destroyed || held.res.writableEnded) {
      client.held = undefined;
      clearTimeout(held.timer);
      return;
    }
    client.held = undefined;
    clearTimeout(held.timer);
    const commands = client.queue.splice(0, client.queue.length);
    client.lastDelivered = commands;
    this.json(held.res, 200, { commands });
  }

  private releaseHeld(client: Client): void {
    const held = client.held;
    if (!held) return;
    client.held = undefined;
    clearTimeout(held.timer);
    if (!held.res.destroyed && !held.res.writableEnded) this.json(held.res, 200, { commands: [] });
  }

  private appendLogs(client: Client, raw: unknown): void {
    if (!Array.isArray(raw)) return;
    const now = new Date().toISOString();
    for (const item of raw.slice(0, MAX_LOGS_PER_POLL)) {
      if (!isRecord(item) || typeof item.message !== "string") continue;
      client.logs.push({
        seq: ++client.logSeq,
        time: now,
        type: typeof item.type === "string" ? item.type : "?",
        message: item.message.slice(0, MAX_LOG_MESSAGE_CHARS),
      });
    }
    const excess = client.logs.length - this.config.maxLogEntries;
    if (excess > 0) client.logs.splice(0, excess);
  }

  private markDisconnected(client: Client, reason: string): void {
    if (client.disconnected) return;
    client.disconnected = true;
    this.releaseHeld(client);
    client.queue = [];
    for (const [id, p] of this.pending) {
      if (p.clientId !== client.id) continue;
      clearTimeout(p.timer);
      this.pending.delete(id);
      p.resolve({ ok: false, error: `executor disconnected (${reason}) before returning a result` });
    }
    this.log(`executor ${client.id} disconnected: ${reason}`);
  }

  private sweep(): void {
    const now = Date.now();
    for (const client of [...this.clients.values()]) {
      if (!client.disconnected && !client.held && now - client.lastSeen > this.config.clientStaleMs) {
        this.markDisconnected(client, `no poll for ${Math.round((now - client.lastSeen) / 1000)} s`);
      }
      if (client.disconnected && now - client.lastSeen > REMOVE_AFTER_MS) this.clients.delete(client.id);
    }
  }

  private readBody(req: IncomingMessage): Promise<unknown> {
    return new Promise((resolve, reject) => {
      const chunks: Buffer[] = [];
      let size = 0;
      req.on("data", (chunk: Buffer) => {
        size += chunk.length;
        if (size > MAX_BODY_BYTES) {
          req.destroy();
          reject(new Error("request body too large"));
          return;
        }
        chunks.push(chunk);
      });
      req.on("end", () => {
        try {
          resolve(JSON.parse(Buffer.concat(chunks).toString("utf8") || "{}"));
        } catch {
          resolve(undefined);
        }
      });
      req.on("error", reject);
    });
  }

  private json(res: ServerResponse, status: number, payload: unknown): void {
    const text = JSON.stringify(payload);
    res.writeHead(status, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(text) });
    res.end(text);
  }
}
