#!/usr/bin/env node
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { existsSync } from "node:fs";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { loadConfig, type BridgeConfig } from "./config.js";
import { Bridge } from "./bridge.js";
import { loaderLines, registerTools } from "./tools.js";

// In stdio mode stdout carries the MCP protocol; everything human-readable goes to stderr.
const log = (msg: string) => process.stderr.write(`[delta-mcp] ${msg}\n`);

function createMcpServer(bridge: Bridge, config: BridgeConfig): McpServer {
  const server = new McpServer({ name: "delta-mcp", version: "0.2.0" });
  registerTools(server, bridge, config);
  return server;
}

async function main(): Promise<void> {
  const config = loadConfig();
  const clientScript = join(dirname(fileURLToPath(import.meta.url)), "..", "client", "delta_mcp_client.lua");
  if (!existsSync(clientScript)) throw new Error(`client script not found: ${clientScript}`);

  const bridge = new Bridge(config, clientScript, log);

  if (config.transport === "http") {
    // Stateless: every MCP request gets its own server/transport pair; all share the bridge.
    bridge.setMcpHandler(async (req, res, body) => {
      const server = createMcpServer(bridge, config);
      const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
      res.on("close", () => {
        void transport.close();
        void server.close();
      });
      await server.connect(transport);
      await transport.handleRequest(req, res, body);
    });
  }

  await bridge.start();
  log(`bridge listening on ${config.host}:${config.port} (MCP over ${config.transport})`);
  if (config.transport === "http") {
    const base = config.publicUrl ?? `http://<this-host>:${config.port}`;
    log(`MCP endpoint: ${base}/mcp/<DELTA_MCP_TOKEN>`);
  } else {
    for (const line of loaderLines(config, config.publicUrl)) log(`loader: ${line}`);
  }

  let closing = false;
  const shutdown = async () => {
    if (closing) return;
    closing = true;
    await bridge.stop().catch(() => undefined);
    process.exit(0);
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);

  if (config.transport === "stdio") {
    process.stdin.on("close", shutdown);
    await createMcpServer(bridge, config).connect(new StdioServerTransport());
  }
}

main().catch((err) => {
  log(`fatal: ${err instanceof Error ? err.stack ?? err.message : String(err)}`);
  process.exit(1);
});
