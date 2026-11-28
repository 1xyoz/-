import { networkInterfaces } from "node:os";
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { Bridge, BridgeError } from "./bridge.js";
import type { BridgeConfig } from "./config.js";

const clientId = z
  .string()
  .optional()
  .describe("Executor client id from list_clients. Omit to use the most recently active connected client.");

const instancePath = z
  .union([z.string(), z.array(z.string())])
  .describe(
    'Instance path. Dot string like "Workspace.Map.Spawn" or "game.ReplicatedStorage.Remotes", or an array of names ' +
      '(use the array when a name contains a dot). First segment may be a service name, "game", "LocalPlayer", ' +
      '"Character" or "Camera".',
  );

const timeoutMs = z
  .number()
  .int()
  .min(1_000)
  .max(600_000)
  .optional()
  .describe("How long to wait for the executor, in milliseconds.");

type TextResult = { content: { type: "text"; text: string }[]; isError?: boolean };

export function localAddresses(): string[] {
  const out: string[] = [];
  for (const list of Object.values(networkInterfaces())) {
    for (const a of list ?? []) if (a.family === "IPv4" && !a.internal) out.push(a.address);
  }
  return out;
}

export function loaderLines(config: BridgeConfig, publicBase?: string): string[] {
  if (publicBase) return [`loadstring(game:HttpGet("${publicBase}/client.lua?t=${config.token}"))()`];
  const hosts =
    config.host === "0.0.0.0" || config.host === "::" ? [...localAddresses(), "127.0.0.1"] : [config.host];
  return hosts.map(
    (h) => `loadstring(game:HttpGet("http://${h}:${config.port}/client.lua?t=${config.token}"))()`,
  );
}

export function registerTools(server: McpServer, bridge: Bridge, config: BridgeConfig): void {
  const text = (value: unknown, isError = false): TextResult => {
    let s = typeof value === "string" ? value : JSON.stringify(value, null, 2);
    if (s.length > config.maxToolTextChars) {
      s = `${s.slice(0, config.maxToolTextChars)}\n... [truncated, ${s.length} chars total]`;
    }
    return isError ? { content: [{ type: "text", text: s }], isError: true } : { content: [{ type: "text", text: s }] };
  };

  const run = async (
    id: string | undefined,
    op: string,
    args: Record<string, unknown>,
    waitMs: number | undefined,
  ): Promise<TextResult> => {
    try {
      const r = await bridge.sendCommand(id, op, args, waitMs ?? config.defaultTimeoutMs);
      return text(r, !r.ok);
    } catch (err) {
      if (err instanceof BridgeError) return text(err.message, true);
      throw err;
    }
  };

  server.registerTool(
    "bridge_info",
    {
      title: "Bridge info",
      description:
        "Address of the executor bridge and the loader line to paste into Delta. Use this first when no client is connected.",
      inputSchema: {},
    },
    async () =>
      text({
        listening: `${config.host}:${config.port}`,
        tokenSource: config.tokenWasGenerated ? "generated at startup (set DELTA_MCP_TOKEN to keep it stable)" : "DELTA_MCP_TOKEN",
        loaders: loaderLines(config, bridge.publicBase()),
        note: bridge.publicBase()
          ? "Run the loader inside the executor."
          : "Run one loader inside the executor. A phone must use the PC's LAN address; 127.0.0.1 only works when Roblox runs on this PC.",
        clients: bridge.listClients().length,
      }),
  );

  server.registerTool(
    "list_clients",
    {
      title: "List executor clients",
      description:
        "Executors that connected to the bridge: player, PlaceId, JobId, executor name, and which executor functions exist (capabilities).",
      inputSchema: {},
    },
    async () => text(bridge.listClients()),
  );

  server.registerTool(
    "execute",
    {
      title: "Execute Luau",
      description:
        "Run Luau code in the executor (client side, executor identity). Top-level `return` values come back serialized " +
        "(Instances as paths, Vector3/CFrame/Color3 as components). print/warn output of the chunk is captured. " +
        "The chunk runs in its own thread; yielding (task.wait) is fine, but a loop that never yields freezes the game.",
      inputSchema: {
        code: z.string().min(1).describe("Luau source. Use `return x` to get values back."),
        client_id: clientId,
        timeout_ms: timeoutMs,
      },
    },
    async ({ code, client_id, timeout_ms }) => {
      const wait = timeout_ms ?? config.defaultTimeoutMs;
      // The client cancels the thread at the requested limit; the server waits a little longer for that report.
      return run(client_id, "exec", { code, timeout: wait / 1000 }, wait + 5_000);
    },
  );

  server.registerTool(
    "get_children",
    {
      title: "Explore instance tree",
      description: "Children of an instance (Name, ClassName, child count), optionally several levels deep.",
      inputSchema: {
        path: instancePath.optional(),
        depth: z.number().int().min(1).max(6).optional().describe("Levels to expand (default 1)."),
        max_nodes: z.number().int().min(1).max(20_000).optional().describe("Node budget (default 500)."),
        client_id: clientId,
      },
    },
    async ({ path, depth, max_nodes, client_id }) =>
      run(client_id, "children", { path: path ?? "game", depth: depth ?? 1, max: max_nodes ?? 500 }, undefined),
  );

  server.registerTool(
    "get_properties",
    {
      title: "Read instance properties",
      description:
        "Read properties of one instance. Without `properties`, reads a common set for its class (BasePart, Model, Humanoid, " +
        "Player, ValueBase, GuiObject, Camera, ...) plus attributes and CollectionService tags. Unreadable names are reported, not fatal.",
      inputSchema: {
        path: instancePath,
        properties: z.array(z.string()).max(200).optional().describe("Exact property names to read."),
        client_id: clientId,
      },
    },
    async ({ path, properties, client_id }) => run(client_id, "props", { path, properties }, undefined),
  );

  server.registerTool(
    "find_instances",
    {
      title: "Find instances",
      description:
        "Search descendants of a root by name substring (case-insensitive), exact ClassName and/or IsA class. At least one filter is required.",
      inputSchema: {
        root: instancePath.optional(),
        name_contains: z.string().optional(),
        class_name: z.string().optional(),
        is_a: z.string().optional(),
        max_results: z.number().int().min(1).max(5_000).optional().describe("Default 200."),
        client_id: clientId,
      },
    },
    async ({ root, name_contains, class_name, is_a, max_results, client_id }) => {
      if (!name_contains && !class_name && !is_a) return text("give name_contains, class_name or is_a", true);
      return run(
        client_id,
        "find",
        { path: root ?? "game", name: name_contains, class: class_name, isA: is_a, max: max_results ?? 200 },
        undefined,
      );
    },
  );

  server.registerTool(
    "list_remotes",
    {
      title: "List remotes",
      description:
        "RemoteEvent / UnreliableRemoteEvent / RemoteFunction instances under a root (default game), optionally Bindables too.",
      inputSchema: {
        root: instancePath.optional(),
        include_bindables: z.boolean().optional(),
        max_results: z.number().int().min(1).max(10_000).optional().describe("Default 1000."),
        client_id: clientId,
      },
    },
    async ({ root, include_bindables, max_results, client_id }) =>
      run(client_id, "remotes", { path: root ?? "game", bindables: include_bindables ?? false, max: max_results ?? 1_000 }, undefined),
  );

  server.registerTool(
    "decompile_script",
    {
      title: "Decompile script",
      description:
        "Decompile a LocalScript/ModuleScript with the executor's `decompile` function. Fails clearly when the executor has none " +
        "(check capabilities in list_clients).",
      inputSchema: { path: instancePath, client_id: clientId, timeout_ms: timeoutMs },
    },
    async ({ path, client_id, timeout_ms }) => run(client_id, "decompile", { path }, timeout_ms ?? 60_000),
  );

  server.registerTool(
    "get_logs",
    {
      title: "Get output log",
      description:
        "Roblox output (LogService.MessageOut: prints, warnings, errors from all scripts) collected by the bridge. " +
        "Pass since_seq = latestSeq from the previous call to get only new lines.",
      inputSchema: {
        client_id: clientId,
        since_seq: z.number().int().min(0).optional(),
        limit: z.number().int().min(1).max(5_000).optional().describe("Default 200 (newest)."),
        contains: z.string().optional().describe("Case-insensitive substring filter."),
        types: z
          .array(z.string())
          .optional()
          .describe("Filter by MessageType name: MessageOutput, MessageInfo, MessageWarning, MessageError."),
      },
    },
    async ({ client_id, since_seq, limit, contains, types }) => {
      try {
        return text(bridge.getLogs(client_id, since_seq ?? 0, limit ?? 200, contains, types));
      } catch (err) {
        if (err instanceof BridgeError) return text(err.message, true);
        throw err;
      }
    },
  );
}
