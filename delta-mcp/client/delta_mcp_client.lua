-- Delta MCP bridge client (runs inside the executor).
-- Connects to the delta-mcp server over HTTP long-polling and runs the commands it sends:
-- Luau execution, instance tree / property reads, searches, remote listing, decompile, output log.
--
-- Load it from the server (URL and token are filled in automatically):
--   loadstring(game:HttpGet("http://<PC-IP>:28650/client.lua?t=<TOKEN>"))()
-- or paste this file and set CONFIG.Url / CONFIG.Token by hand.
--
-- Executor functions used: request/http_request (required), loadstring (required for execute),
-- getgenv, identifyexecutor, decompile (optional; detected at runtime and reported to the server).
-- Written in the Lua 5.1 syntax subset of Luau so the logic can be tested outside Roblox.

local CONFIG = {
	Url = "__MCP_URL__",
	Token = "__MCP_TOKEN__",
	RetryDelay = 2,           -- s between failed requests
	MaxLogBuffer = 500,       -- output lines kept while the server is unreachable
	MaxOutputLines = 500,     -- captured print/warn lines per execute
	MaxStringLength = 20000,  -- longer strings are cut in results
	MaxDepth = 6,             -- table nesting serialized
	MaxTableEntries = 500,    -- entries per table serialized
	MaxNodes = 20000,         -- total values serialized per result
	DefaultExecTimeout = 30,  -- s
	Verbose = true,           -- print connect/disconnect messages to the console
}

local CLIENT_VERSION = "0.2.0"

if string.find(CONFIG.Url, "__MCP_", 1, true) or string.find(CONFIG.Token, "__MCP_", 1, true) then
	error("[DeltaMCP] CONFIG.Url / CONFIG.Token are not set. Load via /client.lua or edit them.", 0)
end

local genv = (type(getgenv) == "function" and getgenv()) or _G
if type(genv.__DeltaMCP) == "table" and type(genv.__DeltaMCP.Stop) == "function" then
	pcall(genv.__DeltaMCP.Stop)
end

local HttpService = game:GetService("HttpService")
local LogService = game:GetService("LogService")
local Players = game:GetService("Players")

local httpRequest = (type(request) == "function" and request)
	or (type(http_request) == "function" and http_request)
	or (type(syn) == "table" and type(syn.request) == "function" and syn.request)
	or (type(http) == "table" and type(http.request) == "function" and http.request)
if not httpRequest then
	error("[DeltaMCP] this executor has no request/http_request function", 0)
end

local typeOf = (type(typeof) == "function" and typeof) or type
local rawLength = (type(rawlen) == "function" and rawlen) or function(t) return #t end
local packArgs = (type(table.pack) == "function" and table.pack)
	or function(...) return { n = select("#", ...), ... } end
local realPrint, realWarn = print, (type(warn) == "function" and warn) or print

local state = {
	running = true,
	clientId = nil,
	logBuffer = {},
	ack = {},
	logConn = nil,
}

local BRIDGE_PREFIX = "[DeltaMCP]"

local function say(...)
	if CONFIG.Verbose then
		realPrint(BRIDGE_PREFIX, ...)
	end
end

---------------------------------------------------------------------------------------------------
-- Serialization (Luau values -> JSON-safe tables)
---------------------------------------------------------------------------------------------------

local function safeFullName(inst)
	if inst == game then return "game" end
	local ok, name = pcall(function() return inst:GetFullName() end)
	if ok and type(name) == "string" then return name end
	return tostring(inst)
end

-- Roblox JSONEncode rejects invalid UTF-8; escape such strings byte-wise.
local function utf8Safe(s)
	if type(utf8) ~= "table" or type(utf8.len) ~= "function" or utf8.len(s) then return s end
	return (string.gsub(s, "[\128-\255]", function(c) return string.format("\\x%02X", string.byte(c)) end))
end

local function num(n)
	if n ~= n then return "nan" end
	if n == math.huge then return "inf" end
	if n == -math.huge then return "-inf" end
	return n
end

local datatypeEncoders = {
	Instance = function(v) return { ["$type"] = "Instance", class = v.ClassName, path = safeFullName(v) } end,
	Vector3 = function(v) return { ["$type"] = "Vector3", x = num(v.X), y = num(v.Y), z = num(v.Z) } end,
	Vector2 = function(v) return { ["$type"] = "Vector2", x = num(v.X), y = num(v.Y) } end,
	CFrame = function(v)
		local c = { v:GetComponents() }
		for i = 1, #c do c[i] = num(c[i]) end
		return { ["$type"] = "CFrame", position = { c[1], c[2], c[3] }, components = c }
	end,
	Color3 = function(v)
		return { ["$type"] = "Color3", r = num(v.R), g = num(v.G), b = num(v.B),
			rgb = { math.floor(v.R * 255 + 0.5), math.floor(v.G * 255 + 0.5), math.floor(v.B * 255 + 0.5) } }
	end,
	BrickColor = function(v) return { ["$type"] = "BrickColor", name = v.Name, number = v.Number } end,
	UDim = function(v) return { ["$type"] = "UDim", scale = num(v.Scale), offset = v.Offset } end,
	UDim2 = function(v)
		return { ["$type"] = "UDim2", x = { num(v.X.Scale), v.X.Offset }, y = { num(v.Y.Scale), v.Y.Offset } }
	end,
	EnumItem = function(v) return { ["$type"] = "EnumItem", value = tostring(v) } end,
	Ray = function(v)
		return { ["$type"] = "Ray", origin = { num(v.Origin.X), num(v.Origin.Y), num(v.Origin.Z) },
			direction = { num(v.Direction.X), num(v.Direction.Y), num(v.Direction.Z) } }
	end,
	NumberRange = function(v) return { ["$type"] = "NumberRange", min = num(v.Min), max = num(v.Max) } end,
	Rect = function(v)
		return { ["$type"] = "Rect", min = { num(v.Min.X), num(v.Min.Y) }, max = { num(v.Max.X), num(v.Max.Y) } }
	end,
}

local serialize

local function serializeTable(t, depth, seen, budget)
	if seen[t] then return { ["$type"] = "cycle", value = tostring(t) } end
	if depth >= CONFIG.MaxDepth then return { ["$type"] = "table", truncated = true, value = tostring(t) } end
	seen[t] = true

	local okLen, n = pcall(rawLength, t)
	if not okLen or type(n) ~= "number" then n = 0 end
	local count, isArray = 0, true
	for k in next, t do
		count = count + 1
		if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then isArray = false end
	end
	if count ~= n then isArray = false end

	local out = {}
	if isArray and n > 0 then
		local limit = math.min(n, CONFIG.MaxTableEntries)
		for i = 1, limit do out[i] = serialize(rawget(t, i), depth + 1, seen, budget) end
		if n > limit then out[limit + 1] = "...(" .. (n - limit) .. " more)" end
	elseif count > 0 then
		local written = 0
		for k, v in next, t do
			if written >= CONFIG.MaxTableEntries then
				out["$truncated"] = count - written
				break
			end
			local key = type(k) == "string" and k or ("[" .. tostring(k) .. "]")
			out[key] = serialize(v, depth + 1, seen, budget)
			written = written + 1
		end
	else
		out = { ["$type"] = "table", empty = true }
	end
	seen[t] = nil
	return out
end

serialize = function(v, depth, seen, budget)
	depth = depth or 0
	seen = seen or {}
	budget = budget or { n = CONFIG.MaxNodes }
	budget.n = budget.n - 1
	if budget.n < 0 then return "...(node budget exhausted)" end

	if v == nil then return { ["$type"] = "nil" } end
	local t = typeOf(v)
	if t == "boolean" then return v end
	if t == "number" then return num(v) end
	if t == "string" then
		if #v > CONFIG.MaxStringLength then
			return utf8Safe(string.sub(v, 1, CONFIG.MaxStringLength)) .. "...(" .. #v .. " bytes total)"
		end
		return utf8Safe(v)
	end
	if t == "table" then return serializeTable(v, depth, seen, budget) end
	local encoder = datatypeEncoders[t]
	if encoder then
		local ok, res = pcall(encoder, v)
		if ok then return res end
	end
	local okStr, s = pcall(tostring, v)
	return { ["$type"] = t, value = okStr and s or "?" }
end

---------------------------------------------------------------------------------------------------
-- HTTP
---------------------------------------------------------------------------------------------------

local function post(path, payload)
	local okEnc, body = pcall(function() return HttpService:JSONEncode(payload) end)
	if not okEnc then return nil, nil, "JSONEncode failed: " .. tostring(body) end
	local ok, res = pcall(httpRequest, {
		Url = CONFIG.Url .. path,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json", ["X-MCP-Token"] = CONFIG.Token },
		Body = body,
	})
	if not ok then return nil, nil, tostring(res) end
	if type(res) ~= "table" then return nil, nil, "request returned " .. type(res) end
	local status = tonumber(res.StatusCode) or 0
	local data
	if type(res.Body) == "string" and #res.Body > 0 then
		local okDec, decoded = pcall(function() return HttpService:JSONDecode(res.Body) end)
		if okDec then data = decoded end
	end
	return status, data, nil
end

local function takeLogs()
	local logs = state.logBuffer
	state.logBuffer = {}
	return logs
end

local function restoreLogs(logs)
	local merged = logs
	for _, e in ipairs(state.logBuffer) do merged[#merged + 1] = e end
	local excess = #merged - CONFIG.MaxLogBuffer
	if excess > 0 then
		local trimmed = {}
		for i = excess + 1, #merged do trimmed[#trimmed + 1] = merged[i] end
		merged = trimmed
	end
	state.logBuffer = merged
end

---------------------------------------------------------------------------------------------------
-- Instance helpers
---------------------------------------------------------------------------------------------------

local function splitPath(path)
	local parts = {}
	for part in string.gmatch(path, "[^%.]+") do parts[#parts + 1] = part end
	return parts
end

local function resolvePath(path)
	if path == nil or path == "" or path == "game" then return game end
	local parts
	if type(path) == "table" then parts = path
	elseif type(path) == "string" then parts = splitPath(path)
	else return nil, "path must be a string or an array of names" end
	if #parts == 0 then return game end

	local cur, first, i = game, parts[1], 2
	if first == "game" or first == "Game" then
		cur = game
	elseif first == "LocalPlayer" then
		cur = Players.LocalPlayer
	elseif first == "Character" then
		cur = Players.LocalPlayer and Players.LocalPlayer.Character
	elseif first == "Camera" then
		cur = workspace.CurrentCamera
	else
		i = 1
	end
	if cur == nil then return nil, first .. " is nil right now" end

	for j = i, #parts do
		local name = tostring(parts[j])
		local child = cur:FindFirstChild(name)
		if child == nil and cur == game then
			local ok, svc = pcall(function() return game:GetService(name) end)
			if ok and svc then child = svc end
		end
		if child == nil then return nil, "no child '" .. name .. "' under " .. safeFullName(cur) end
		cur = child
	end
	return cur
end

local function mustResolve(path)
	local inst, err = resolvePath(path)
	if not inst then error(err, 0) end
	return inst
end

local function childCount(inst)
	local ok, children = pcall(function() return inst:GetChildren() end)
	return ok and #children or 0
end

local function buildTree(inst, depth, budget)
	local node = { name = inst.Name, class = inst.ClassName, childCount = childCount(inst) }
	if depth <= 0 then return node end
	local ok, children = pcall(function() return inst:GetChildren() end)
	if not ok then return node end
	local list = {}
	for _, child in ipairs(children) do
		if budget.n <= 0 then
			node.truncated = true
			break
		end
		budget.n = budget.n - 1
		list[#list + 1] = buildTree(child, depth - 1, budget)
	end
	if #list > 0 then node.children = list end
	return node
end

local PROPERTY_SETS = {
	{ "Instance", { "Name", "ClassName", "Parent", "Archivable" } },
	{ "BasePart", { "Position", "Orientation", "Size", "CFrame", "Anchored", "CanCollide", "CanQuery", "CanTouch",
		"Transparency", "Material", "Color", "AssemblyLinearVelocity", "Massless" } },
	{ "MeshPart", { "MeshId", "TextureID" } },
	{ "Model", { "PrimaryPart", "WorldPivot" } },
	{ "Humanoid", { "Health", "MaxHealth", "WalkSpeed", "JumpPower", "JumpHeight", "UseJumpPower", "HipHeight",
		"RigType", "DisplayName", "MoveDirection", "FloorMaterial", "Sit", "PlatformStand" } },
	{ "Player", { "UserId", "DisplayName", "Team", "TeamColor", "Character", "AccountAge", "MembershipType" } },
	{ "Team", { "TeamColor", "AutoAssignable" } },
	{ "ValueBase", { "Value" } },
	{ "GuiObject", { "Visible", "Position", "Size", "AbsolutePosition", "AbsoluteSize", "BackgroundColor3",
		"BackgroundTransparency", "ZIndex" } },
	{ "GuiBase2d", { "AbsolutePosition", "AbsoluteSize" } },
	{ "LayerCollector", { "Enabled", "ResetOnSpawn" } },
	{ "TextLabel", { "Text", "TextColor3" } },
	{ "TextButton", { "Text", "TextColor3" } },
	{ "TextBox", { "Text", "PlaceholderText" } },
	{ "ImageLabel", { "Image" } },
	{ "ImageButton", { "Image" } },
	{ "LuaSourceContainer", {} },
	{ "BaseScript", { "Enabled", "RunContext" } },
	{ "Camera", { "CFrame", "Focus", "FieldOfView", "ViewportSize", "CameraType", "CameraSubject" } },
	{ "Sound", { "SoundId", "Volume", "Playing", "Looped", "TimePosition" } },
	{ "Tool", { "ToolTip", "RequiresHandle", "CanBeDropped", "Enabled" } },
	{ "Attachment", { "Position", "WorldPosition", "CFrame" } },
	{ "Light", { "Enabled", "Brightness", "Color" } },
	{ "ProximityPrompt", { "ActionText", "ObjectText", "HoldDuration", "MaxActivationDistance", "KeyboardKeyCode", "Enabled" } },
	{ "ClickDetector", { "MaxActivationDistance" } },
	{ "Animator", {} },
	{ "AnimationTrack", { "Animation", "IsPlaying", "Speed", "TimePosition" } },
	{ "Animation", { "AnimationId" } },
}

local function readProperty(inst, name)
	local ok, value = pcall(function() return inst[name] end)
	if ok then return true, value end
	if type(gethiddenproperty) == "function" then
		local okHidden, hidden = pcall(gethiddenproperty, inst, name)
		if okHidden then return true, hidden end
	end
	return false, value
end

---------------------------------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------------------------------

local ops = {}

ops.children = function(args)
	local inst = mustResolve(args.path)
	local depth = math.max(1, math.min(tonumber(args.depth) or 1, 6))
	local budget = { n = math.max(1, math.min(tonumber(args.max) or 500, 20000)) }
	local tree = buildTree(inst, depth, budget)
	tree.path = safeFullName(inst)
	return tree
end

ops.props = function(args)
	local inst = mustResolve(args.path)
	local names, seenName = {}, {}
	local function add(n)
		if type(n) == "string" and not seenName[n] then
			seenName[n] = true
			names[#names + 1] = n
		end
	end
	if type(args.properties) == "table" and #args.properties > 0 then
		for _, n in ipairs(args.properties) do add(n) end
	else
		for _, set in ipairs(PROPERTY_SETS) do
			local okIsA, isA = pcall(function() return inst:IsA(set[1]) end)
			if okIsA and isA then
				for _, n in ipairs(set[2]) do add(n) end
			end
		end
	end

	local props, failed = {}, {}
	for _, n in ipairs(names) do
		local ok, value = readProperty(inst, n)
		if ok then props[n] = serialize(value) else failed[n] = tostring(value) end
	end
	if inst:IsA("Model") then
		local ok, pivot = pcall(function() return inst:GetPivot() end)
		if ok then props["GetPivot()"] = serialize(pivot) end
	end

	local result = { path = safeFullName(inst), class = inst.ClassName, properties = props }
	if next(failed) then result.unreadable = failed end
	local okAttr, attrs = pcall(function() return inst:GetAttributes() end)
	if okAttr and type(attrs) == "table" and next(attrs) then result.attributes = serialize(attrs) end
	local okTags, tags = pcall(function() return game:GetService("CollectionService"):GetTags(inst) end)
	if okTags and type(tags) == "table" and #tags > 0 then result.tags = tags end
	return result
end

ops.find = function(args)
	local root = mustResolve(args.path)
	local needle = type(args.name) == "string" and args.name ~= "" and string.lower(args.name) or nil
	local className = type(args.class) == "string" and args.class ~= "" and args.class or nil
	local isA = type(args.isA) == "string" and args.isA ~= "" and args.isA or nil
	local max = math.max(1, math.min(tonumber(args.max) or 200, 5000))
	local results, scanned, matched = {}, 0, 0
	for _, inst in ipairs(root:GetDescendants()) do
		scanned = scanned + 1
		local okMatch, ok = pcall(function()
			if className and inst.ClassName ~= className then return false end
			if needle and not string.find(string.lower(inst.Name), needle, 1, true) then return false end
			if isA and not inst:IsA(isA) then return false end
			return true
		end)
		if okMatch and ok then
			matched = matched + 1
			if #results < max then
				results[#results + 1] = { path = safeFullName(inst), class = inst.ClassName }
			end
		end
	end
	return { root = safeFullName(root), scanned = scanned, matched = matched, results = results }
end

ops.remotes = function(args)
	local root = mustResolve(args.path)
	local max = math.max(1, math.min(tonumber(args.max) or 1000, 10000))
	local classes = { RemoteEvent = true, UnreliableRemoteEvent = true, RemoteFunction = true }
	if args.bindables then
		classes.BindableEvent = true
		classes.BindableFunction = true
	end
	local results, total = {}, 0
	for _, inst in ipairs(root:GetDescendants()) do
		local okClass, className = pcall(function() return inst.ClassName end)
		if okClass and classes[className] then
			total = total + 1
			if #results < max then results[#results + 1] = { path = safeFullName(inst), class = className } end
		end
	end
	return { root = safeFullName(root), total = total, remotes = results }
end

ops.decompile = function(args)
	if type(decompile) ~= "function" then
		error("this executor has no decompile function", 0)
	end
	local inst = mustResolve(args.path)
	local ok, src = pcall(decompile, inst)
	if not ok then error("decompile failed: " .. tostring(src), 0) end
	if type(src) ~= "string" then error("decompile returned " .. typeOf(src), 0) end
	local limit = 2000000
	return { path = safeFullName(inst), class = inst.ClassName, bytes = #src,
		source = utf8Safe(#src > limit and (string.sub(src, 1, limit) .. "\n-- ...(truncated)") or src) }
end

ops.ping = function()
	return { pong = true, clock = os.clock() }
end

local function sendResult(id, payload)
	payload.id = id
	payload.clientId = state.clientId
	for attempt = 1, 3 do
		local status, _, err = post("/result", payload)
		if status == 200 then return end
		if status == nil and type(err) == "string" and string.sub(err, 1, 10) == "JSONEncode" then
			payload = { id = id, clientId = state.clientId, ok = false, error = "result could not be sent: " .. err }
		end
		if status == 410 or not state.running then return end
		task.wait(CONFIG.RetryDelay * attempt)
	end
end

local function runExec(id, args)
	if type(loadstring) ~= "function" then
		sendResult(id, { ok = false, error = "this executor has no loadstring" })
		return
	end
	local code = args.code
	if type(code) ~= "string" then
		sendResult(id, { ok = false, error = "code must be a string" })
		return
	end

	local output = {}
	local function capture(kind, real)
		return function(...)
			local n = select("#", ...)
			local parts = {}
			for i = 1, n do parts[i] = tostring((select(i, ...))) end
			if #output < CONFIG.MaxOutputLines then
				output[#output + 1] = kind .. ": " .. table.concat(parts, " ")
			elseif #output == CONFIG.MaxOutputLines then
				output[#output + 1] = "...(output truncated)"
			end
			return real(...)
		end
	end
	local capPrint, capWarn = capture("print", realPrint), capture("warn", realWarn)

	-- Prefix on the same line so error line numbers match the submitted code.
	local fn, compileErr = loadstring("local print, warn = ...; " .. code, "=mcp")
	if not fn then
		sendResult(id, { ok = false, error = "compile error: " .. tostring(compileErr) })
		return
	end

	local done = false
	local function finish(payload)
		if done then return end
		done = true
		payload.output = output
		sendResult(id, payload)
	end

	local thread = task.spawn(function()
		local res = packArgs(xpcall(function() return fn(capPrint, capWarn) end, function(e)
			return { message = e, traceback = debug.traceback() }
		end))
		if res[1] then
			local values = {}
			for i = 2, res.n do values[i - 1] = serialize(res[i]) end
			finish({ ok = true, result = values })
		else
			local e = res[2]
			finish({ ok = false, error = serialize(type(e) == "table" and e.message or e),
				traceback = type(e) == "table" and e.traceback or nil })
		end
	end)

	local timeout = tonumber(args.timeout) or CONFIG.DefaultExecTimeout
	task.delay(timeout, function()
		if done then return end
		pcall(task.cancel, thread)
		finish({ ok = false, error = "timed out after " .. timeout .. " s; the chunk's thread was cancelled" })
	end)
end

local function handleCommand(cmd)
	if type(cmd) ~= "table" or type(cmd.id) ~= "string" then return end
	local args = type(cmd.args) == "table" and cmd.args or {}
	if cmd.op == "exec" then
		runExec(cmd.id, args)
		return
	end
	local handler = ops[cmd.op]
	if not handler then
		sendResult(cmd.id, { ok = false, error = "unknown op " .. tostring(cmd.op) })
		return
	end
	local ok, res = pcall(handler, args)
	if ok then
		sendResult(cmd.id, { ok = true, result = res })
	else
		sendResult(cmd.id, { ok = false, error = tostring(res) })
	end
end

---------------------------------------------------------------------------------------------------
-- Session
---------------------------------------------------------------------------------------------------

local CAPABILITY_NAMES = {
	"request", "http_request", "WebSocket", "loadstring", "getgenv", "getrenv", "getsenv", "getgc", "getreg",
	"hookfunction", "hookmetamethod", "getrawmetatable", "setreadonly", "newcclosure", "checkcaller",
	"getnamecallmethod", "decompile", "getscriptbytecode", "getscriptclosure", "getconnections", "firesignal",
	"fireclickdetector", "fireproximityprompt", "firetouchinterest", "gethiddenproperty", "sethiddenproperty",
	"getnilinstances", "getinstances", "getcallingscript", "setclipboard", "writefile", "readfile", "listfiles",
	"isfile", "gethui", "cloneref", "Drawing", "identifyexecutor", "setfpscap", "queue_on_teleport",
}

local function collectInfo()
	local caps = {}
	for _, name in ipairs(CAPABILITY_NAMES) do
		local okGet, v = pcall(function() return genv[name] end)
		if not okGet or v == nil then
			local okEnv, ev = pcall(function() return getfenv(0)[name] end)
			if okEnv then v = ev end
		end
		if v ~= nil then caps[name] = typeOf(v) end
	end
	local executor, executorVersion
	if type(identifyexecutor) == "function" then
		local ok, n, ver = pcall(identifyexecutor)
		if ok then executor, executorVersion = n, ver end
	end
	local lp = Players.LocalPlayer
	return {
		clientVersion = CLIENT_VERSION,
		executor = executor and tostring(executor) or "unknown",
		executorVersion = executorVersion and tostring(executorVersion) or nil,
		placeId = game.PlaceId,
		gameId = game.GameId,
		jobId = game.JobId,
		placeVersion = game.PlaceVersion,
		player = lp and { name = lp.Name, displayName = lp.DisplayName, userId = lp.UserId } or nil,
		capabilities = caps,
	}
end

local function stop()
	if not state.running then return end
	state.running = false
	if state.logConn then pcall(function() state.logConn:Disconnect() end) end
	if state.clientId then
		local id, logs = state.clientId, takeLogs()
		task.spawn(function() post("/bye", { clientId = id, logs = logs }) end)
	end
	say("stopped")
end

state.logConn = LogService.MessageOut:Connect(function(message, messageType)
	message = tostring(message)
	if string.sub(message, 1, #BRIDGE_PREFIX) == BRIDGE_PREFIX then return end
	local buf = state.logBuffer
	if #buf >= CONFIG.MaxLogBuffer then table.remove(buf, 1) end
	buf[#buf + 1] = { message = message, type = messageType and messageType.Name or "?" }
end)

genv.__DeltaMCP = { Stop = stop, State = state, Config = CONFIG }

local function mainLoop()
	local failures = 0
	while state.running do
		if not state.clientId then
			local status, data, err = post("/hello", { info = collectInfo() })
			if status == 200 and type(data) == "table" and type(data.clientId) == "string" then
				state.clientId = data.clientId
				state.ack = {}
				failures = 0
				say("connected to " .. CONFIG.Url .. " as " .. data.clientId)
			else
				failures = failures + 1
				if status == 401 then
					say("token rejected by server; stopping")
					stop()
					return
				end
				if failures == 1 or failures % 15 == 0 then
					say("cannot reach " .. CONFIG.Url .. " (" .. tostring(err or status) .. "), retrying")
				end
				task.wait(CONFIG.RetryDelay)
			end
		else
			local logs = takeLogs()
			local status, data, err = post("/poll", { clientId = state.clientId, logs = logs, ack = state.ack })
			if status == 200 and type(data) == "table" then
				failures = 0
				local commands = type(data.commands) == "table" and data.commands or {}
				local ack = {}
				for _, cmd in ipairs(commands) do
					if type(cmd) == "table" and type(cmd.id) == "string" then ack[#ack + 1] = cmd.id end
				end
				state.ack = ack
				for _, cmd in ipairs(commands) do task.spawn(handleCommand, cmd) end
			elseif status == 410 then
				say("server forgot this session; reconnecting")
				state.clientId = nil
			else
				restoreLogs(logs)
				failures = failures + 1
				if status == 401 then
					say("token rejected by server; stopping")
					stop()
					return
				end
				if failures == 1 or failures % 15 == 0 then
					say("poll failed (" .. tostring(err or status) .. "), retrying")
				end
				task.wait(CONFIG.RetryDelay)
			end
		end
	end
end

task.spawn(mainLoop)
return genv.__DeltaMCP
