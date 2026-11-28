#!/usr/bin/env node
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { existsSync } from "node:fs";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { loadConfig } from "./config.js";
import { Bridge } from "./bridge.js";
import { loaderLines, registerTools } from "./tools.js";

// stdout carries the MCP protocol; everything human-readable goes to stderr.
const log = (msg: string) => process.stderr.write(`[delta-mcp] ${msg}\n`);

async function main(): Promise<void> {
  const config = loadConfig();
  const clientScript = join(dirname(fileURLToPath(import.meta.url)), "..", "client", "delta_mcp_client.lua");
  if (!existsSync(clientScript)) throw new Error(`client script not found: ${clientScript}`);

  const bridge = new Bridge(config, clientScript, log);
  await bridge.start();
  log(`bridge listening on ${config.host}:${config.port}`);
  for (const line of loaderLines(config)) log(`loader: ${line}`);

  const server = new McpServer({ name: "delta-mcp", version: "0.1.0" });
  registerTools(server, bridge, config);

  let closing = false;
  const shutdown = async () => {
    if (closing) return;
    closing = true;
    await bridge.stop().catch(() => undefined);
    process.exit(0);
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
  process.stdin.on("close", shutdown);

  await server.connect(new StdioServerTransport());
}

main().catch((err) => {
  log(`fatal: ${err instanceof Error ? err.stack ?? err.message : String(err)}`);
  process.exit(1);
});
