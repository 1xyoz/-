import { randomBytes } from "node:crypto";

export interface BridgeConfig {
  /** stdio: the AI client starts this process. http: MCP is served at /mcp/<token> on the bridge port. */
  transport: "stdio" | "http";
  host: string;
  port: number;
  /** Base URL injected into client.lua instead of http://<Host header>, e.g. an https tunnel. */
  publicUrl?: string;
  token: string;
  tokenWasGenerated: boolean;
  /** How long the server holds an idle /poll before answering with no commands. */
  pollHoldMs: number;
  /** A client that has not polled for this long is treated as disconnected. */
  clientStaleMs: number;
  defaultTimeoutMs: number;
  maxLogEntries: number;
  maxToolTextChars: number;
}

function intFromEnv(name: string, fallback: number, min: number, max: number): number {
  const raw = process.env[name];
  if (raw === undefined || raw === "") return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new Error(`${name} must be an integer in [${min}, ${max}], got "${raw}"`);
  }
  return value;
}

export function loadConfig(): BridgeConfig {
  const envToken = process.env.DELTA_MCP_TOKEN;
  if (envToken !== undefined && envToken !== "" && !/^[A-Za-z0-9_-]{8,128}$/.test(envToken)) {
    throw new Error("DELTA_MCP_TOKEN must be 8-128 characters of [A-Za-z0-9_-]");
  }
  const token = envToken && envToken !== "" ? envToken : randomBytes(18).toString("base64url");
  const publicUrl = process.env.DELTA_MCP_PUBLIC_URL?.replace(/\/+$/, "") || undefined;
  if (publicUrl !== undefined && !/^https?:\/\/[A-Za-z0-9.\-]+(:\d{1,5})?(\/[A-Za-z0-9._~\-\/]*)?$/.test(publicUrl)) {
    throw new Error("DELTA_MCP_PUBLIC_URL must look like http(s)://host[:port][/path]");
  }
  const transport = process.env.DELTA_MCP_TRANSPORT || "stdio";
  if (transport !== "stdio" && transport !== "http") throw new Error('DELTA_MCP_TRANSPORT must be "stdio" or "http"');
  // Hosting platforms pass the port to bind in PORT.
  const defaultPort = process.env.PORT ? intFromEnv("PORT", 28650, 1, 65535) : 28650;
  const pollHoldMs = intFromEnv("DELTA_MCP_POLL_HOLD_MS", 10_000, 0, 120_000);
  return {
    transport,
    host: process.env.DELTA_MCP_HOST || "0.0.0.0",
    port: intFromEnv("DELTA_MCP_PORT", defaultPort, 1, 65535),
    publicUrl,
    token,
    tokenWasGenerated: !(envToken && envToken !== ""),
    pollHoldMs,
    clientStaleMs: pollHoldMs + intFromEnv("DELTA_MCP_STALE_GRACE_MS", 20_000, 1_000, 600_000),
    defaultTimeoutMs: intFromEnv("DELTA_MCP_TIMEOUT_MS", 30_000, 1_000, 600_000),
    maxLogEntries: intFromEnv("DELTA_MCP_MAX_LOGS", 2_000, 10, 100_000),
    maxToolTextChars: intFromEnv("DELTA_MCP_MAX_TEXT", 100_000, 1_000, 5_000_000),
  };
}
