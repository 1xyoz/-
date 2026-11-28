-- Baseball Helper (Roblox client script, written for the Xeno executor)
-- Features: Ball ESP (predicted strike-zone crossing), teleport to ball, fly, walk speed,
-- infinite jump, jump power. Uses only standard Roblox APIs; getgenv/gethui/require are optional.
--
-- Game-specific values are NOT known for this experience and live in CONFIG.Ball / CONFIG.Plate.
-- Until they are filled in, the ball is found by a movement heuristic (see README.md).

local CONFIG = {
	Ball = {
		-- UNKNOWN for this game: full path of the ball part, e.g. "Workspace.Folder.Ball".
		-- "" = not used. Find it with the "공 스캔" button while a pitch is in the air.
		Path = "",
		-- Exact Name of the ball part (any parent). "" = auto-detect.
		-- "BaseballSize": name this script's auto-detect picked in-game (status label, 2026-11-28) and the
		-- user identified as the ball. Not yet confirmed to follow the whole pitch trajectory.
		Name = "BaseballSize",
		-- Auto-detect heuristic (uncalibrated): small, roughly round part that moves fast.
		MaxSize = 3,          -- studs, largest dimension
		MinRoundness = 0.6,   -- smallest / largest dimension
		MinSpeed = 20,        -- studs/s; slower movement is not treated as a thrown ball
		MaxSpeed = 2000,      -- studs/s; faster jumps are teleports/respawns, not flight
		ScanInterval = 0.1,   -- s between movement scans of candidate parts
		LoseAfter = 2.0,      -- s the current ball may stay still before another mover replaces it (auto mode)
		LockedLoseAfter = 0.3, -- same, when locked by Name (a new pitch must be picked up immediately)
		MaxCandidates = 20000,
	},
	Plate = {
		-- UNKNOWN for this game: full path of the home plate part. "" = use your own character
		-- as the anchor of the strike-zone plane (works when you are the batter).
		Path = "",
		Offset = 0,           -- studs along the pitch direction from the anchor to the plane (uncalibrated)
	},
	Predict = {
		Window = 0.5,         -- s of recent samples used for the fit (most of a pitch)
		MinSamples = 2,       -- first (straight-line + learned curve) prediction after 2 moving samples
		MinSpan = 0.015,      -- s
		QuadSamples = 4,      -- from this many samples the curve is fitted from this pitch alone
		MaxSamples = 60,
		StaleAfter = 0.4,     -- s without position change resets the track (tolerates replication stalls at high ping)
		MaxLookahead = 3.0,   -- s; crossings further ahead are ignored
		MaxAccel = 400,       -- studs/s^2; larger fitted acceleration is treated as noise (uncalibrated)
	},
	Esp = {
		Color = Color3.fromRGB(0, 230, 255),
		Transparency = 0.5,   -- 0 = opaque, 1 = invisible
		RadiusScale = 1.5,    -- marker radius relative to the ball's projected radius
		MinRadiusPx = 12,
		MaxRadiusPx = 90,
		SmoothTime = 0.03,    -- s; time constant of world-space smoothing of the predicted point
		HoldTime = 0.15,      -- s the last prediction stays on screen through a brief tracking gap
		HighlightColor = Color3.fromRGB(255, 220, 0),
		HighlightFillTransparency = 0.4,
	},
	PreEsp = {
		-- Pre-release pitch location. Which remote/argument carries it is NOT known for this game; it is
		-- learned at runtime by comparing data received before release with where the ball crossed.
		Window = 6,           -- s before release in which received data is considered
		MaxError = 1.5,       -- studs (in the plate plane) a candidate may be off from the actual crossing
		MinPitches = 3,       -- pitches a candidate must match before it is used
		MinMove = 0.2,        -- studs; a candidate must change between pitches (rejects fixed points)
		MaxVectors = 16,      -- vectors extracted per event
		MaxLog = 400,         -- events kept
		HoldTime = 8,         -- s a received target stays on screen without a pitch
		Color = Color3.fromRGB(255, 60, 220),
		SaveFile = "BaseballHelper_pitchkey.txt",
	},
	Teleport = {
		HeightOffset = 3,     -- studs above the ball
	},
	Movement = {
		WalkSpeed = 50,
		JumpPower = 100,      -- converted to JumpHeight when the humanoid uses JumpHeight
		FlySpeed = 60,
	},
	Keys = {
		ToggleGui = Enum.KeyCode.RightShift,
		FlyUp = Enum.KeyCode.Space,
		FlyDown = Enum.KeyCode.LeftControl,
	},
}

-- BEGIN PURE MATH (no Roblox API; checked outside the game)
local PMath = {}

-- Least-squares fit v(t) = c0 + c1*t + c2*t^2 over n samples.
-- ts are seconds relative to the newest sample (<= 0); span = -ts[1] > 0 normalizes t for conditioning.
function PMath.fitQuadratic(ts, vs, n, span)
	local s1, s2, s3, s4 = 0, 0, 0, 0
	local b0, b1, b2 = 0, 0, 0
	for i = 1, n do
		local u = ts[i] / span
		local u2 = u * u
		local v = vs[i]
		s1 = s1 + u
		s2 = s2 + u2
		s3 = s3 + u2 * u
		s4 = s4 + u2 * u2
		b0 = b0 + v
		b1 = b1 + v * u
		b2 = b2 + v * u2
	end
	local s0 = n
	local det = s0 * (s2 * s4 - s3 * s3) - s1 * (s1 * s4 - s3 * s2) + s2 * (s1 * s3 - s2 * s2)
	if math.abs(det) < 1e-9 * n * n * n then
		return nil
	end
	local d0 = b0 * (s2 * s4 - s3 * s3) - s1 * (b1 * s4 - s3 * b2) + s2 * (b1 * s3 - s2 * b2)
	local d1 = s0 * (b1 * s4 - s3 * b2) - b0 * (s1 * s4 - s3 * s2) + s2 * (s1 * b2 - b1 * s2)
	local d2 = s0 * (s2 * b2 - b1 * s3) - s1 * (s1 * b2 - b1 * s2) + b0 * (s1 * s3 - s2 * s2)
	return d0 / det, (d1 / det) / span, (d2 / det) / (span * span)
end

-- Least-squares line v(t) = c0 + c1*t; returns c0, c1 or nil.
function PMath.fitLinear(ts, vs, n)
	local st, sv, stt, stv = 0, 0, 0, 0
	for i = 1, n do
		local t = ts[i]
		st = st + t
		sv = sv + vs[i]
		stt = stt + t * t
		stv = stv + t * vs[i]
	end
	local det = n * stt - st * st
	if math.abs(det) < 1e-12 then return nil end
	return (sv * stt - st * stv) / det, (n * stv - st * sv) / det
end

-- Smallest root t of A*t^2 + B*t + C = 0 with 0 < t <= maxT, or nil.
function PMath.solveCrossing(A, B, C, maxT)
	local best = nil
	local function consider(t)
		if t > 0 and t <= maxT and (best == nil or t < best) then
			best = t
		end
	end
	if math.abs(A) < 1e-9 then
		if math.abs(B) < 1e-9 then
			return nil
		end
		consider(-C / B)
	else
		local disc = B * B - 4 * A * C
		if disc < 0 then
			return nil
		end
		local sq = math.sqrt(disc)
		local q = -0.5 * (B + (B >= 0 and sq or -sq))
		consider(q / A)
		if q ~= 0 then
			consider(C / q)
		end
	end
	return best
end

-- Fits the recent trajectory and returns where it crosses the plane through (ax, ay, az) with unit
-- normal (nx, ny, nz) pointing along the travel direction:
--   x, y, z, secondsAhead, usedQuadratic, accelX2, accelY2, accelZ2   (accel terms are the t^2 coefficients)
-- nil if it never crosses within maxT or has already crossed. ts are absolute times, oldest first.
-- With fewer than quadSamples samples (or an implausible fitted acceleration above maxAccel) the path is a
-- straight-line fit plus the prior t^2 coefficients (px2, py2, pz2; e.g. learned from the previous pitch).
-- quadSamples = nil always tries the quadratic fit.
function PMath.predictPlaneCrossing(ts, xs, ys, zs, n, ax, ay, az, nx, ny, nz, maxT, maxAccel, quadSamples, px2, py2, pz2)
	local tLast = ts[n]
	local rel = {}
	for i = 1, n do
		rel[i] = ts[i] - tLast
	end
	local span = -rel[1]
	if span <= 0 then
		return nil
	end
	local quad = quadSamples == nil or n >= quadSamples
	local x0, x1, x2, y0, y1, y2, z0, z1, z2
	if quad then
		x0, x1, x2 = PMath.fitQuadratic(rel, xs, n, span)
		y0, y1, y2 = PMath.fitQuadratic(rel, ys, n, span)
		z0, z1, z2 = PMath.fitQuadratic(rel, zs, n, span)
		if not (x0 and y0 and z0) then
			quad = false
		elseif maxAccel and 4 * (x2 * x2 + y2 * y2 + z2 * z2) > maxAccel * maxAccel then
			quad = false
		end
	end
	if not quad then
		x2, y2, z2 = px2 or 0, py2 or 0, pz2 or 0
		local rx, ry, rz = {}, {}, {}
		for i = 1, n do
			local t2 = rel[i] * rel[i]
			rx[i], ry[i], rz[i] = xs[i] - x2 * t2, ys[i] - y2 * t2, zs[i] - z2 * t2
		end
		x0, x1 = PMath.fitLinear(rel, rx, n)
		y0, y1 = PMath.fitLinear(rel, ry, n)
		z0, z1 = PMath.fitLinear(rel, rz, n)
		if not (x0 and y0 and z0) then
			return nil
		end
	end
	local C = nx * (x0 - ax) + ny * (y0 - ay) + nz * (z0 - az)
	if C >= 0 then
		return nil
	end
	local A = nx * x2 + ny * y2 + nz * z2
	local B = nx * x1 + ny * y1 + nz * z1
	local t = PMath.solveCrossing(A, B, C, maxT)
	if not t then
		return nil
	end
	local t2 = t * t
	return x0 + x1 * t + x2 * t2, y0 + y1 * t + y2 * t2, z0 + z1 * t + z2 * t2, t, quad, x2, y2, z2
end

-- Projected radius in pixels of a sphere of worldRadius at camera depth; fovDeg is vertical FOV.
function PMath.screenRadius(worldRadius, depth, viewportHeight, fovDeg)
	if depth <= 0 then
		return nil
	end
	return worldRadius * (viewportHeight * 0.5) / (depth * math.tan(math.rad(fovDeg) * 0.5))
end

-- Jump apex height for an initial jump velocity (JumpPower) under gravity g.
function PMath.jumpHeightFromPower(power, gravity)
	return power * power / (2 * gravity)
end

function PMath.clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end
-- END PURE MATH

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local StarterGui = game:GetService("StarterGui")

local LocalPlayer = Players.LocalPlayer
local genv = (type(getgenv) == "function" and getgenv()) or _G

if type(genv.BaseballHelperUnload) == "function" then
	pcall(genv.BaseballHelperUnload)
end

local connections = {}
local function track(conn)
	connections[#connections + 1] = conn
	return conn
end

local function notify(text)
	print("[BaseballHelper] " .. text)
	pcall(function()
		StarterGui:SetCore("SendNotification", { Title = "Baseball Helper", Text = text, Duration = 3 })
	end)
end

local State = {
	BallEsp = false,
	BallHighlight = true,
	PitchLearn = true,
	PreEsp = true,
	Fly = false,
	WalkSpeed = false,
	InfJump = false,
	JumpPower = false,
	Unloaded = false,
}

local function getCharacterParts()
	local char = LocalPlayer.Character
	if not char then return nil end
	local hum = char:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return nil end
	local root = char:FindFirstChild("HumanoidRootPart") or hum.RootPart
	if not root then return nil end
	return char, hum, root
end

local function resolvePath(path)
	if path == nil or path == "" then return nil end
	local node = game
	for segment in string.gmatch(path, "[^%.]+") do
		local nextNode
		if node == game then
			local ok, svc = pcall(game.GetService, game, segment)
			nextNode = (ok and svc) or game:FindFirstChild(segment)
		else
			nextNode = node:FindFirstChild(segment)
		end
		if not nextNode then return nil end
		node = nextNode
	end
	return node
end

local function toBallPart(inst)
	if inst == nil then return nil end
	if inst:IsA("BasePart") then return inst end
	if inst:IsA("Model") then
		return inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function isInCharacter(inst)
	local node = inst.Parent
	while node and node ~= workspace and node ~= game do
		if node:IsA("Model") and (Players:GetPlayerFromCharacter(node) or node:FindFirstChildOfClass("Humanoid")) then
			return true
		end
		node = node.Parent
	end
	return false
end

----------------------------------------------------------------------------------------------------
-- Ball detection
----------------------------------------------------------------------------------------------------

local Detector = {
	candidates = {},   -- [BasePart] = true
	count = 0,
	lastPos = {},      -- [BasePart] = Vector3 at the previous scan
	movers = {},       -- [BasePart] = { maxSpeed, lastSeen }
	current = nil,
	currentMovedAt = 0,
	time = 0,
	lastScan = 0,
	pathCache = nil,
	pathRetryAt = 0,
	statusAt = 0,
	capWarned = false,
}

local function isCandidate(inst)
	if not inst:IsA("BasePart") or inst:IsA("Terrain") then return false end
	if CONFIG.Ball.Name ~= "" then
		return inst.Name == CONFIG.Ball.Name
	end
	local s = inst.Size
	local mx = math.max(s.X, s.Y, s.Z)
	local mn = math.min(s.X, s.Y, s.Z)
	if mx <= 0 or mx > CONFIG.Ball.MaxSize or mn / mx < CONFIG.Ball.MinRoundness then return false end
	return not isInCharacter(inst)
end

local function addCandidate(inst)
	if Detector.candidates[inst] or not isCandidate(inst) then return end
	if Detector.count >= CONFIG.Ball.MaxCandidates then
		if not Detector.capWarned then
			Detector.capWarned = true
			notify("후보 파트가 너무 많아 자동 감지가 일부만 동작해. CONFIG.Ball.Name/Path를 설정해 줘.")
		end
		return
	end
	Detector.candidates[inst] = true
	Detector.count = Detector.count + 1
end

local function removeCandidate(inst)
	if Detector.candidates[inst] then
		Detector.candidates[inst] = nil
		Detector.count = Detector.count - 1
	end
	Detector.lastPos[inst] = nil
	Detector.movers[inst] = nil
	if Detector.current == inst then
		Detector.current = nil
	end
end

local function rebuildCandidates()
	Detector.candidates, Detector.count, Detector.lastPos, Detector.movers = {}, 0, {}, {}
	Detector.current, Detector.capWarned = nil, false
	for _, inst in ipairs(workspace:GetDescendants()) do
		addCandidate(inst)
	end
end

local function scanMovers(now)
	local dt = now - Detector.lastScan
	Detector.lastScan = now
	if dt <= 0 then return end
	local best, bestSpeed = nil, 0
	for part in pairs(Detector.candidates) do
		if part.Parent == nil then
			removeCandidate(part)
		else
			local pos = part.Position
			local last = Detector.lastPos[part]
			Detector.lastPos[part] = pos
			if last then
				local speed = (pos - last).Magnitude / dt
				if speed >= CONFIG.Ball.MinSpeed and speed <= CONFIG.Ball.MaxSpeed then
					local m = Detector.movers[part]
					if m then
						if speed > m.maxSpeed then m.maxSpeed = speed end
						m.lastSeen = now
					else
						Detector.movers[part] = { maxSpeed = speed, lastSeen = now }
					end
					if part == Detector.current then
						Detector.currentMovedAt = now
					elseif speed > bestSpeed then
						best, bestSpeed = part, speed
					end
				end
			end
		end
	end
	for part, m in pairs(Detector.movers) do
		if now - m.lastSeen > 10 then Detector.movers[part] = nil end
	end

	local cur = Detector.current
	local loseAfter = (CONFIG.Ball.Name ~= "") and CONFIG.Ball.LockedLoseAfter or CONFIG.Ball.LoseAfter
	local curStale = cur == nil or cur.Parent == nil or (now - Detector.currentMovedAt > loseAfter)
	if best and curStale and not isInCharacter(best) then
		Detector.current = best
		Detector.currentMovedAt = now
	elseif cur == nil and CONFIG.Ball.Name ~= "" then
		-- Name mode: a matching part is the ball even before it moves.
		for part in pairs(Detector.candidates) do
			Detector.current = part
			Detector.currentMovedAt = now
			break
		end
	end
end

local function getBall()
	if CONFIG.Ball.Path ~= "" then
		local cached = Detector.pathCache
		if cached and cached.Parent then return cached end
		if Detector.time >= Detector.pathRetryAt then
			Detector.pathRetryAt = Detector.time + 0.5
			Detector.pathCache = toBallPart(resolvePath(CONFIG.Ball.Path))
		end
		return Detector.pathCache
	end
	local cur = Detector.current
	if cur and cur.Parent then return cur end
	return nil
end

local function printScan()
	local list = {}
	for part, m in pairs(Detector.movers) do
		if part.Parent and Detector.time - m.lastSeen <= 5 then
			list[#list + 1] = { part = part, m = m }
		end
	end
	table.sort(list, function(a, b) return a.m.maxSpeed > b.m.maxSpeed end)
	print(string.format("[BaseballHelper] candidates: %d, recent movers: %d (last 5 s)", Detector.count, #list))
	for i = 1, math.min(#list, 15) do
		local e = list[i]
		local s = e.part.Size
		print(string.format("  #%d %s  class=%s  size=(%.2f, %.2f, %.2f)  maxSpeed=%.1f  %.1fs ago%s",
			i, e.part:GetFullName(), e.part.ClassName, s.X, s.Y, s.Z, e.m.maxSpeed,
			Detector.time - e.m.lastSeen, (e.part == Detector.current) and "  <- current" or ""))
	end
	local ball = getBall()
	print("[BaseballHelper] current ball: " .. (ball and ball:GetFullName() or "none"))
	local names, seen = {}, {}
	for _, e in ipairs(list) do
		local name = e.part.Name
		if not seen[name] then
			seen[name] = true
			names[#names + 1] = name
		end
	end
	notify(#names > 0 and ("움직인 파트 " .. #names .. "개를 '공 고정' 목록에 넣었어.") or "최근 5초 동안 움직인 공 후보가 없어. 투구 중에 다시 눌러 줘.")
	return names
end

----------------------------------------------------------------------------------------------------
-- Trajectory tracking and ESP
----------------------------------------------------------------------------------------------------

local Tracker = { part = nil, ts = {}, xs = {}, ys = {}, zs = {}, n = 0, startPos = nil, lastSample = nil, lastPos = nil, lastChange = 0, time = 0 }

local function clearSamples()
	Tracker.ts, Tracker.xs, Tracker.ys, Tracker.zs, Tracker.n = {}, {}, {}, {}, 0
	Tracker.startPos, Tracker.lastSample = nil, nil
end

local function trackerReset(part)
	Tracker.part = part
	Tracker.lastPos = nil
	clearSamples()
end

local function pushSample(pos, now)
	local n = Tracker.n + 1
	Tracker.n = n
	Tracker.ts[n], Tracker.xs[n], Tracker.ys[n], Tracker.zs[n] = now, pos.X, pos.Y, pos.Z
	Tracker.lastSample = pos
	if n == 1 then Tracker.startPos = pos end
	while Tracker.n > 0 and (now - Tracker.ts[1] > CONFIG.Predict.Window or Tracker.n > CONFIG.Predict.MaxSamples) do
		table.remove(Tracker.ts, 1)
		table.remove(Tracker.xs, 1)
		table.remove(Tracker.ys, 1)
		table.remove(Tracker.zs, 1)
		Tracker.n = Tracker.n - 1
	end
end

-- Only positions that changed become samples. A position seen while the ball sat still (e.g. in the
-- pitcher's hand) is remembered but never sampled: its timestamp says nothing about when the ball left.
local function trackerSample(part, now)
	if Tracker.part ~= part then
		trackerReset(part)
	end
	local pos = part.Position
	local lp = Tracker.lastPos
	if lp and pos == lp then
		if Tracker.n > 0 and now - Tracker.lastChange > CONFIG.Predict.StaleAfter then
			clearSamples()
		end
		return
	end
	Tracker.lastPos, Tracker.lastChange = pos, now
	if not lp then return end
	if Tracker.n > 0 then
		local dt = now - Tracker.ts[Tracker.n]
		local speed = (pos - Tracker.lastSample).Magnitude / math.max(dt, 1e-4)
		if dt > CONFIG.Predict.StaleAfter or speed < CONFIG.Ball.MinSpeed or speed > CONFIG.Ball.MaxSpeed then
			clearSamples()
		end
	end
	pushSample(pos, now)
end

local function getAnchorPosition()
	if CONFIG.Plate.Path ~= "" then
		local plate = toBallPart(resolvePath(CONFIG.Plate.Path))
		return plate and plate.Position
	end
	local _, _, root = getCharacterParts()
	return root and root.Position
end

-- t^2 coefficients of the last pitch that was fitted from enough samples; used for the early guess
-- of the next pitch (drop/break are similar between pitches). Zero until one pitch has been seen.
local Learned = { x2 = 0, y2 = 0, z2 = 0, valid = false }

-- Returns predicted world position of the plate-plane crossing for the tracked ball, or nil and a reason.
local function predictCrossing()
	if Tracker.n == 0 then return nil, "공이 멈춰 있음" end
	if Tracker.n < CONFIG.Predict.MinSamples or Tracker.ts[Tracker.n] - Tracker.ts[1] < CONFIG.Predict.MinSpan then
		return nil, "샘플 모으는 중"
	end
	local anchor = getAnchorPosition()
	if not anchor or not Tracker.startPos then return nil, "기준 위치(캐릭터/홈플레이트) 없음" end
	local d = anchor - Tracker.startPos
	local flat = Vector3.new(d.X, 0, d.Z)
	if flat.Magnitude < 1 then return nil, "공이 기준 위치에서 출발함" end
	local nrm = flat.Unit
	local p = anchor + nrm * CONFIG.Plate.Offset
	local x, y, z, _, quad, x2, y2, z2 = PMath.predictPlaneCrossing(Tracker.ts, Tracker.xs, Tracker.ys, Tracker.zs, Tracker.n,
		p.X, p.Y, p.Z, nrm.X, nrm.Y, nrm.Z, CONFIG.Predict.MaxLookahead, CONFIG.Predict.MaxAccel,
		CONFIG.Predict.QuadSamples, Learned.x2, Learned.y2, Learned.z2)
	if not x or x ~= x or y ~= y or z ~= z then return nil, "이쪽으로 오지 않음" end
	if quad then
		Learned.x2, Learned.y2, Learned.z2, Learned.valid = x2, y2, z2, true
		return Vector3.new(x, y, z), nil, "정밀", nrm
	end
	return Vector3.new(x, y, z), nil, Learned.valid and "초기(이전 투구 곡선)" or "초기(직선)", nrm
end

----------------------------------------------------------------------------------------------------
-- Pitch data learning (pre-release location)
----------------------------------------------------------------------------------------------------
-- The location can be shown before the throw only if the client receives it before the throw. Every
-- RemoteEvent / Vector3Value / CFrameValue / newly created part is recorded; after each pitch, the vectors
-- seen shortly before release are compared (in the plate plane) with where the ball actually crossed.
-- A source that matches MinPitches pitches and changes between pitches becomes the learned key.

local Spy = {
	conns = {}, hooked = {}, log = {},
	stats = {},          -- [key] = { n, sum, last = Vector3, moved = bool }
	pitches = 0,
	learnedKey = nil, learnedErr = nil,
	preTarget = nil, preAt = -math.huge,
	release = nil, refined = nil, refinedNormal = nil, lastReport = "",
	planeNormal = nil,   -- plate-plane normal of the last evaluated pitch (pitch direction)
}

local function collectVectors(value, path, out, depth)
	if #out >= CONFIG.PreEsp.MaxVectors then return end
	local kind = typeof(value)
	if kind == "Vector3" then
		out[#out + 1] = { path, value }
	elseif kind == "CFrame" then
		out[#out + 1] = { path, value.Position }
	elseif kind == "table" and depth < 3 then
		local count = 0
		for k, v in pairs(value) do
			count = count + 1
			if count > 64 then break end
			collectVectors(v, path .. "." .. tostring(k), out, depth + 1)
		end
	end
end

local function dumpValue(value, depth)
	local kind = typeof(value)
	if kind == "number" then return string.format("%.3g", value) end
	if kind == "string" then return string.format("%q", string.sub(value, 1, 24)) end
	if kind == "Vector3" then return string.format("V3(%.2f,%.2f,%.2f)", value.X, value.Y, value.Z) end
	if kind == "Vector2" then return string.format("V2(%.2f,%.2f)", value.X, value.Y) end
	if kind == "CFrame" then local p = value.Position return string.format("CF(%.2f,%.2f,%.2f)", p.X, p.Y, p.Z) end
	if kind == "Instance" then return value.ClassName .. ":" .. value.Name end
	if kind == "table" then
		if depth >= 2 then return "{...}" end
		local parts, count = {}, 0
		for k, v in pairs(value) do
			count = count + 1
			if count > 8 then parts[#parts + 1] = "..." break end
			parts[#parts + 1] = tostring(k) .. "=" .. dumpValue(v, depth + 1)
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return tostring(value)
end

local function spyRecord(source, vectors, args, argc)
	local now = Detector.time
	local log = Spy.log
	log[#log + 1] = { time = now, source = source, vectors = vectors, args = args, argc = argc }
	while #log > 0 and (#log > CONFIG.PreEsp.MaxLog or now - log[1].time > CONFIG.PreEsp.Window + 4) do
		table.remove(log, 1)
	end
	if Spy.learnedKey then
		for _, pv in ipairs(vectors) do
			if source .. "#" .. pv[1] == Spy.learnedKey then
				Spy.preTarget, Spy.preAt = pv[2], now
			end
		end
	end
end

local function spyHook(inst)
	if Spy.hooked[inst] then return end
	local ok, path = pcall(function() return inst:GetFullName() end)
	if not ok then return end
	if inst:IsA("RemoteEvent") or inst:IsA("UnreliableRemoteEvent") then
		Spy.hooked[inst] = true
		Spy.conns[#Spy.conns + 1] = inst.OnClientEvent:Connect(function(...)
			local argc = select("#", ...)
			local args, vectors = { ... }, {}
			for i = 1, math.min(argc, 8) do
				collectVectors(args[i], "arg" .. i, vectors, 0)
			end
			spyRecord("remote:" .. path, vectors, args, argc)
		end)
	elseif inst:IsA("Vector3Value") or inst:IsA("CFrameValue") then
		Spy.hooked[inst] = true
		Spy.conns[#Spy.conns + 1] = inst.Changed:Connect(function(v)
			local vectors = {}
			collectVectors(v, "value", vectors, 0)
			spyRecord("value:" .. path, vectors, { v }, 1)
		end)
	end
end

local function spyOnAdded(inst)
	spyHook(inst)
	if inst:IsA("BasePart") and inst:IsDescendantOf(workspace) then
		spyRecord("newpart:" .. inst.Name, { { "pos", inst.Position } }, { inst }, 1)
	end
end

local function spyStop()
	for _, c in ipairs(Spy.conns) do pcall(function() c:Disconnect() end) end
	Spy.conns, Spy.hooked = {}, {}
end

local function spyStart()
	spyStop()
	local ok, all = pcall(function() return game:GetDescendants() end)
	if ok then
		for _, inst in ipairs(all) do pcall(spyHook, inst) end
	end
	Spy.conns[#Spy.conns + 1] = game.DescendantAdded:Connect(function(inst) pcall(spyOnAdded, inst) end)
end

local function saveLearnedKey()
	if type(writefile) == "function" and Spy.learnedKey then
		pcall(writefile, CONFIG.PreEsp.SaveFile, Spy.learnedKey)
	end
end

local function loadLearnedKey()
	if type(isfile) == "function" and type(readfile) == "function" then
		local ok, exists = pcall(isfile, CONFIG.PreEsp.SaveFile)
		if ok and exists then
			local ok2, key = pcall(readfile, CONFIG.PreEsp.SaveFile)
			if ok2 and type(key) == "string" and key ~= "" then Spy.learnedKey = key end
		end
	end
end

-- Called when a tracked pitch ends; crossing is the refined plate-plane crossing, normal the plane normal.
local function spyEvaluatePitch(releaseTime, crossing, normal)
	local latest = {}
	for _, e in ipairs(Spy.log) do
		if e.time >= releaseTime - CONFIG.PreEsp.Window and e.time <= releaseTime + 0.1 then
			for _, pv in ipairs(e.vectors) do
				latest[e.source .. "#" .. pv[1]] = pv[2]
			end
		end
	end
	for key, v in pairs(latest) do
		local d = v - crossing
		local planar = (d - normal * d:Dot(normal)).Magnitude
		local st = Spy.stats[key]
		if not st then
			st = { n = 0, sum = 0, last = v, moved = false }
			Spy.stats[key] = st
		elseif (v - st.last).Magnitude > CONFIG.PreEsp.MinMove then
			st.moved = true
		end
		st.last = v
		if planar <= CONFIG.PreEsp.MaxError then
			st.n = st.n + 1
			st.sum = st.sum + planar
		else
			st.n, st.sum = 0, 0 -- must match consecutive pitches
		end
	end
	Spy.pitches = Spy.pitches + 1
	Spy.planeNormal = normal

	local bestKey, bestErr = nil, math.huge
	for key, st in pairs(Spy.stats) do
		if st.n >= CONFIG.PreEsp.MinPitches and st.moved and st.sum / st.n < bestErr then
			bestKey, bestErr = key, st.sum / st.n
		end
	end
	if bestKey and bestKey ~= Spy.learnedKey then
		Spy.learnedKey, Spy.learnedErr = bestKey, bestErr
		saveLearnedKey()
		notify("투구 위치 데이터를 찾았어: " .. bestKey)
	elseif bestKey then
		Spy.learnedErr = bestErr
	end

	-- report: candidate stats and everything received in the 3 s before this release
	local lines = { string.format("BaseballHelper pitch report · pitches %d · learned %s",
		Spy.pitches, tostring(Spy.learnedKey)) }
	lines[#lines + 1] = string.format("crossing %s", dumpValue(crossing, 0))
	local ranked = {}
	for key, st in pairs(Spy.stats) do ranked[#ranked + 1] = { key = key, st = st } end
	table.sort(ranked, function(a, b)
		if a.st.n ~= b.st.n then return a.st.n > b.st.n end
		return a.key < b.key
	end)
	for i = 1, math.min(#ranked, 8) do
		local r = ranked[i]
		lines[#lines + 1] = string.format("cand %s n=%d err=%.2f moved=%s last=%s", r.key, r.st.n,
			r.st.n > 0 and r.st.sum / r.st.n or -1, tostring(r.st.moved), dumpValue(r.st.last, 0))
	end
	-- everything received in the 3 s before release, one line per source (count + last arguments)
	local bySource, order = {}, {}
	for _, e in ipairs(Spy.log) do
		if e.time >= releaseTime - 3 and e.time <= releaseTime + 0.1 then
			local g = bySource[e.source]
			if not g then
				g = { count = 0 }
				bySource[e.source] = g
				order[#order + 1] = e.source
			end
			g.count, g.last = g.count + 1, e
		end
	end
	for i = 1, math.min(#order, 30) do
		local g = bySource[order[i]]
		local args = {}
		for k = 1, math.min(g.last.argc, 6) do args[#args + 1] = dumpValue(g.last.args[k], 0) end
		lines[#lines + 1] = string.format("%s x%d last %+.2fs (%s)", order[i], g.count,
			g.last.time - releaseTime, table.concat(args, ", "))
	end
	Spy.lastReport = table.concat(lines, "\n")
end

----------------------------------------------------------------------------------------------------
-- GUI
----------------------------------------------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "BaseballHelper"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 1000
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
do
	local parent
	if type(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and typeof(h) == "Instance" then parent = h end
	end
	if not parent then
		local ok = pcall(function() gui.Parent = game:GetService("CoreGui") end)
		if not ok then parent = LocalPlayer:WaitForChild("PlayerGui") end
	end
	if parent then gui.Parent = parent end
end

local marker = Instance.new("Frame")
marker.Name = "PredictedBall"
marker.AnchorPoint = Vector2.new(0.5, 0.5)
marker.BorderSizePixel = 0
marker.Visible = false
marker.Parent = gui
Instance.new("UICorner", marker).CornerRadius = UDim.new(1, 0)
local markerStroke = Instance.new("UIStroke")
markerStroke.Thickness = 2
markerStroke.Parent = marker

-- Engine-rendered outline on the ball: drawn by the renderer itself, so it never lags the ball or camera.
local ballHighlight = Instance.new("Highlight")
ballHighlight.Name = "BallHighlight"
ballHighlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
ballHighlight.OutlineTransparency = 0
ballHighlight.Enabled = false
ballHighlight.Parent = gui.Parent or gui

local preMarker = Instance.new("Frame")
preMarker.Name = "PreReleaseTarget"
preMarker.AnchorPoint = Vector2.new(0.5, 0.5)
preMarker.BorderSizePixel = 0
preMarker.Visible = false
preMarker.Parent = gui
Instance.new("UICorner", preMarker).CornerRadius = UDim.new(1, 0)

local function applyMarkerStyle()
	marker.BackgroundColor3 = CONFIG.Esp.Color
	marker.BackgroundTransparency = CONFIG.Esp.Transparency
	markerStroke.Color = CONFIG.Esp.Color
	markerStroke.Transparency = math.min(1, CONFIG.Esp.Transparency * 0.6)
	ballHighlight.FillColor = CONFIG.Esp.HighlightColor
	ballHighlight.OutlineColor = CONFIG.Esp.HighlightColor
	ballHighlight.FillTransparency = CONFIG.Esp.HighlightFillTransparency
	preMarker.BackgroundColor3 = CONFIG.PreEsp.Color
	preMarker.BackgroundTransparency = CONFIG.Esp.Transparency
end
applyMarkerStyle()

----------------------------------------------------------------------------------------------------
-- Movement features
----------------------------------------------------------------------------------------------------

local Saved = { hum = nil, walk = nil, jumpPower = nil, jumpHeight = nil }

local function captureOriginals(hum)
	if Saved.hum ~= hum then
		Saved.hum = hum
		Saved.walk = hum.WalkSpeed
		Saved.jumpPower = hum.JumpPower
		Saved.jumpHeight = hum.JumpHeight
	end
end

local function restoreWalk()
	local _, hum = getCharacterParts()
	if hum and Saved.hum == hum then hum.WalkSpeed = Saved.walk end
end

local function restoreJump()
	local _, hum = getCharacterParts()
	if hum and Saved.hum == hum then
		hum.JumpPower = Saved.jumpPower
		hum.JumpHeight = Saved.jumpHeight
	end
end

local Fly = { root = nil, hum = nil, att = nil, lv = nil, ao = nil, controls = nil }

local function destroyFlyObjects()
	for _, key in ipairs({ "ao", "lv", "att" }) do
		local obj = Fly[key]
		if obj then pcall(function() obj:Destroy() end) end
		Fly[key] = nil
	end
	if Fly.hum and Fly.hum.Parent then
		Fly.hum.PlatformStand = false
		pcall(function() Fly.hum:ChangeState(Enum.HumanoidStateType.GettingUp) end)
	end
	if Fly.root and Fly.root.Parent then
		Fly.root.AssemblyLinearVelocity = Vector3.zero
	end
	Fly.root, Fly.hum = nil, nil
end

local function createFlyObjects(root, hum)
	local att = Instance.new("Attachment")
	att.Name = "BH_FlyAttachment"
	att.Parent = root
	local lv = Instance.new("LinearVelocity")
	lv.Attachment0 = att
	lv.RelativeTo = Enum.ActuatorRelativeTo.World
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	lv.MaxForce = math.huge
	lv.VectorVelocity = Vector3.zero
	lv.Parent = root
	local ao = Instance.new("AlignOrientation")
	ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
	ao.Attachment0 = att
	ao.RigidityEnabled = true
	ao.CFrame = root.CFrame - root.CFrame.Position
	ao.Parent = root
	Fly.root, Fly.hum, Fly.att, Fly.lv, Fly.ao = root, hum, att, lv, ao
end

local function getControls()
	if Fly.controls == nil then
		local ok, controls = pcall(function()
			local playerScripts = LocalPlayer:FindFirstChild("PlayerScripts")
			local module = playerScripts and playerScripts:FindFirstChild("PlayerModule")
			return require(module):GetControls()
		end)
		Fly.controls = (ok and controls) or false
	end
	return Fly.controls or nil
end

-- Camera-relative move vector: x = right, z = backward (PlayerModule convention).
local function readMoveVector()
	local controls = getControls()
	if controls then
		local ok, mv = pcall(controls.GetMoveVector, controls)
		if ok and typeof(mv) == "Vector3" then return mv end
	end
	if UserInputService:GetFocusedTextBox() then return Vector3.zero end
	local x, z = 0, 0
	if UserInputService:IsKeyDown(Enum.KeyCode.D) then x = x + 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.A) then x = x - 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.S) then z = z + 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.W) then z = z - 1 end
	return Vector3.new(x, 0, z)
end

local function flyStep()
	local _, hum, root = getCharacterParts()
	if not hum then
		if Fly.root then destroyFlyObjects() end
		return
	end
	if Fly.root ~= root or not (Fly.lv and Fly.lv.Parent) then
		destroyFlyObjects()
		createFlyObjects(root, hum)
	end
	local cam = workspace.CurrentCamera
	local dir = cam.CFrame:VectorToWorldSpace(readMoveVector())
	if dir.Magnitude > 1 then dir = dir.Unit end
	local vertical = 0
	if not UserInputService:GetFocusedTextBox() then
		if UserInputService:IsKeyDown(CONFIG.Keys.FlyUp) then vertical = vertical + 1 end
		if UserInputService:IsKeyDown(CONFIG.Keys.FlyDown) then vertical = vertical - 1 end
	end
	local speed = CONFIG.Movement.FlySpeed
	Fly.lv.VectorVelocity = dir * speed + Vector3.new(0, vertical * speed, 0)
	local look = cam.CFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude > 1e-3 then
		Fly.ao.CFrame = CFrame.lookAt(Vector3.zero, flat.Unit)
	end
	hum.PlatformStand = true
end

local function teleportToBall()
	local ball = getBall()
	if not ball then
		notify("공을 찾지 못했어. 공이 움직인 뒤 다시 누르거나 CONFIG.Ball을 설정해 줘.")
		return
	end
	local char, _, root = getCharacterParts()
	if not char then
		notify("캐릭터가 없어.")
		return
	end
	local rotation = root.CFrame - root.CFrame.Position
	root.AssemblyLinearVelocity = Vector3.zero
	char:PivotTo(CFrame.new(ball.Position + Vector3.new(0, CONFIG.Teleport.HeightOffset, 0)) * rotation)
end

----------------------------------------------------------------------------------------------------
-- Build menu
----------------------------------------------------------------------------------------------------

local UI_URL = "https://raw.githubusercontent.com/1xyoz/1xyoz-ui/main/main.lua"
local UI_IDS = {
	"BH_BallEsp", "BH_BallHighlight", "BH_BallLock", "BH_PitchLearn", "BH_PreEsp", "BH_EspTransparency", "BH_EspColor", "BH_Fly", "BH_FlySpeed",
	"BH_WalkSpeed", "BH_WalkSpeedValue", "BH_InfJump", "BH_JumpPower", "BH_JumpPowerValue",
}

-- Returns library, ownsLibrary  or  nil, errorText.
local function loadUiLibrary()
	local existing = genv.OneXyozUILibrary
	if type(existing) == "table" and not existing._dead and existing.Window and existing.ScreenGui then
		return existing, false
	end
	print("[BaseballHelper] loading UI: " .. UI_URL)
	local okGet, src = pcall(function() return game:HttpGet(UI_URL) end)
	if not okGet or type(src) ~= "string" then
		return nil, "HttpGet 실패: " .. tostring(src)
	end
	if type(loadstring) ~= "function" then
		return nil, "이 실행기에 loadstring이 없음"
	end
	local chunk, err = loadstring(src)
	if not chunk then
		-- 1xyoz-ui main.lua currently has a duplicated tail after its first `return Library`
		-- (syntax error at line 876); the part up to that return is the complete library.
		local at = string.find(src, "\nreturn Library\n", 1, true)
		if at then
			print("[BaseballHelper] UI source has a syntax error (" .. tostring(err) .. "), loading its first part")
			chunk, err = loadstring(string.sub(src, 1, at + 14))
		end
	end
	if not chunk then
		return nil, "UI 컴파일 실패: " .. tostring(err)
	end
	local okRun, lib = pcall(chunk)
	if not okRun or type(lib) ~= "table" or type(lib.CreateWindow) ~= "function" then
		return nil, "UI 실행 실패: " .. tostring(lib)
	end
	return lib, true
end

print("[BaseballHelper] starting")
local Ui, uiOwned = loadUiLibrary()
if not Ui then
	notify("UI 로드 실패: " .. tostring(uiOwned))
	gui:Destroy()
	error("[BaseballHelper] UI load failed: " .. tostring(uiOwned))
end

print("[BaseballHelper] UI ready (" .. (uiOwned and "loaded" or "reused") .. ")")
local uiWindow = Ui:CreateWindow()
local tab = uiWindow:AddTab("main")
tab:ShowTab()

-- 1xyoz-ui pins its window to the screen centre (it resets Holder.Position on every change). To make it
-- movable without editing the library, the holder is placed in a zero-size anchor frame and the anchor
-- is dragged by the title bar instead.
local Drag = { anchor = nil, handle = nil, holder = nil, screen = nil, input = nil }
do
	local holder, screen = uiWindow.Holder, Ui.ScreenGui
	if typeof(holder) == "Instance" and typeof(screen) == "Instance" then
		local anchor = Instance.new("Frame")
		anchor.Name = "BH_DragAnchor"
		anchor.BackgroundTransparency = 1
		anchor.BorderSizePixel = 0
		anchor.Size = UDim2.fromOffset(0, 0)
		anchor.Position = UDim2.fromScale(0.5, 0.5)
		anchor.Parent = screen
		holder.Parent = anchor

		local handle = Instance.new("Frame")
		handle.Name = "BH_DragHandle"
		handle.BackgroundTransparency = 1
		handle.BorderSizePixel = 0
		handle.Active = true
		handle.Size = UDim2.new(1, -60, 0, 34) -- title bar, leaving the minimize/close buttons free
		handle.ZIndex = 50
		handle.Parent = holder
		Drag.anchor, Drag.handle, Drag.holder, Drag.screen = anchor, handle, holder, screen

		local startPos, startOffset
		track(handle.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				Drag.input = input
				startPos = input.Position
				startOffset = Vector2.new(anchor.Position.X.Offset, anchor.Position.Y.Offset)
			end
		end))
		track(UserInputService.InputChanged:Connect(function(input)
			local active = Drag.input
			if not active then return end
			local follows = input == active
				or (active.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
			if not follows then return end
			local view = screen.AbsoluteSize
			local halfX, halfY = math.max(view.X * 0.5 - 40, 0), math.max(view.Y * 0.5 - 20, 0)
			local x = PMath.clamp(startOffset.X + (input.Position.X - startPos.X), -halfX, halfX)
			local y = PMath.clamp(startOffset.Y + (input.Position.Y - startPos.Y), -halfY, halfY)
			anchor.Position = UDim2.new(0.5, x, 0.5, y)
		end))
		track(UserInputService.InputEnded:Connect(function(input)
			local active = Drag.input
			if active and (input == active or input.UserInputType == Enum.UserInputType.MouseButton1) then
				Drag.input = nil
			end
		end))
	end
end

local function unload() end -- replaced below; referenced by the Unload button

local ballBox = tab:AddLeftGroupbox("Ball")
ballBox:AddToggle("BH_BallEsp", {
	Text = "Ball ESP (예측 위치)",
	Callback = function(v)
		State.BallEsp = v
		if not v then
			marker.Visible = false
			ballHighlight.Enabled = false
		end
	end,
})
ballBox:AddToggle("BH_BallHighlight", {
	Text = "공 하이라이트", Default = State.BallHighlight,
	Callback = function(v)
		State.BallHighlight = v
		if not v then ballHighlight.Enabled = false end
	end,
})
ballBox:AddSlider("BH_EspTransparency", {
	Text = "ESP 투명도 (높을수록 투명)", Min = 0, Max = 0.9, Rounding = 2, Default = CONFIG.Esp.Transparency,
	Callback = function(v)
		CONFIG.Esp.Transparency = v
		applyMarkerStyle()
	end,
})
ballBox:AddColorPicker("BH_EspColor", {
	Text = "ESP 색", Default = CONFIG.Esp.Color,
	Callback = function(c)
		CONFIG.Esp.Color = c
		applyMarkerStyle()
	end,
})
ballBox:AddDivider()
ballBox:AddButton("공으로 텔레포트", teleportToBall)
local AUTO = "자동"
local ballLock = ballBox:AddDropdown("BH_BallLock", {
	Text = "공 고정", Values = (CONFIG.Ball.Name ~= "") and { AUTO, CONFIG.Ball.Name } or { AUTO },
	Default = (CONFIG.Ball.Name ~= "") and CONFIG.Ball.Name or AUTO,
	Callback = function(v)
		local name = (v == nil or v == AUTO) and "" or tostring(v)
		if name == CONFIG.Ball.Name then return end
		CONFIG.Ball.Name = name
		rebuildCandidates()
		trackerReset(nil)
		notify(name == "" and "공: 자동 감지" or ("공 고정: " .. name))
	end,
})
ballBox:AddButton("공 스캔 (목록 갱신)", function()
	local names = printScan()
	local values = { AUTO }
	local keep = AUTO
	for _, name in ipairs(names) do
		values[#values + 1] = name
		if name == CONFIG.Ball.Name then keep = name end
	end
	if CONFIG.Ball.Name ~= "" and keep == AUTO then
		values[#values + 1] = CONFIG.Ball.Name
		keep = CONFIG.Ball.Name
	end
	ballLock:SetValues(values)
	ballLock:SetValue(keep)
end)
local ballStatus = ballBox:AddLabel("공: 찾는 중")

local preBox = tab:AddLeftGroupbox("던지기 전 위치")
preBox:AddToggle("BH_PitchLearn", {
	Text = "투구 데이터 학습", Default = State.PitchLearn,
	Callback = function(v)
		State.PitchLearn = v
		if v then spyStart() else spyStop() end
	end,
})
preBox:AddToggle("BH_PreEsp", {
	Text = "던지기 전 위치 표시", Default = State.PreEsp,
	Callback = function(v)
		State.PreEsp = v
		if not v then preMarker.Visible = false end
	end,
})
local preStatus = preBox:AddLabel("학습: 대기 중 (Ball ESP를 켜고 투구를 받아 줘)")
preBox:AddButton("학습 결과 복사", function()
	local report = Spy.lastReport ~= "" and Spy.lastReport or "아직 끝난 투구가 없음"
	print(report)
	if type(setclipboard) == "function" and pcall(setclipboard, report) then
		notify("학습 결과를 클립보드에 복사했어. 그대로 붙여넣어 보내 줘.")
	else
		notify("클립보드를 못 써서 콘솔에 출력했어.")
	end
end)
preBox:AddButton("학습 초기화", function()
	Spy.stats, Spy.pitches, Spy.learnedKey, Spy.learnedErr, Spy.preTarget = {}, 0, nil, nil, nil
	if type(writefile) == "function" then pcall(writefile, CONFIG.PreEsp.SaveFile, "") end
	notify("투구 학습을 초기화했어.")
end)

local moveBox = tab:AddRightGroupbox("Movement")
moveBox:AddToggle("BH_Fly", {
	Text = "Fly (카메라 방향으로 이동)",
	Callback = function(v)
		State.Fly = v
		if not v then destroyFlyObjects() end
	end,
})
moveBox:AddSlider("BH_FlySpeed", {
	Text = "Fly 속도", Min = 10, Max = 300, Default = CONFIG.Movement.FlySpeed,
	Callback = function(v) CONFIG.Movement.FlySpeed = v end,
})
moveBox:AddDivider()
moveBox:AddToggle("BH_WalkSpeed", {
	Text = "워크 스피드",
	Callback = function(v)
		State.WalkSpeed = v
		if not v then restoreWalk() end
	end,
})
moveBox:AddSlider("BH_WalkSpeedValue", {
	Text = "워크 스피드 값", Min = 16, Max = 300, Default = CONFIG.Movement.WalkSpeed,
	Callback = function(v) CONFIG.Movement.WalkSpeed = v end,
})
moveBox:AddDivider()
moveBox:AddToggle("BH_InfJump", {
	Text = "무한 점프",
	Callback = function(v) State.InfJump = v end,
})
moveBox:AddToggle("BH_JumpPower", {
	Text = "점프력 증가",
	Callback = function(v)
		State.JumpPower = v
		if not v then restoreJump() end
	end,
})
moveBox:AddSlider("BH_JumpPowerValue", {
	Text = "점프력 값", Min = 50, Max = 500, Default = CONFIG.Movement.JumpPower,
	Callback = function(v) CONFIG.Movement.JumpPower = v end,
})

local scriptBox = tab:AddRightGroupbox("Script")
scriptBox:AddLabel("메뉴: 왼쪽 위 Toggle UI")
scriptBox:AddButton("스크립트 종료 (Unload)", function() unload() end)

local espReason = "ESP 꺼짐"
local function updateBallStatus()
	local ball = getBall()
	if not ball then
		ballStatus:SetText("공: 없음 (투구 중 다시 확인)")
		return
	end
	ballStatus:SetText(string.format("공: %s · 샘플 %d · %s", ball.Name, Tracker.n, espReason))
end

local function updatePreStatus()
	if not State.PitchLearn and not Spy.learnedKey then
		preStatus:SetText("학습: 꺼짐")
	elseif Spy.learnedKey then
		preStatus:SetText(string.format("찾음 · %s%s", Spy.learnedKey,
			Spy.learnedErr and string.format(" · 오차 %.2f", Spy.learnedErr) or " · 저장된 값"))
	else
		preStatus:SetText(string.format("학습 중 · 투구 %d개 확인 · 아직 못 찾음", Spy.pitches))
	end
end

----------------------------------------------------------------------------------------------------
-- Main loops
----------------------------------------------------------------------------------------------------

rebuildCandidates()
loadLearnedKey()
if State.PitchLearn then spyStart() end
track(workspace.DescendantAdded:Connect(addCandidate))
track(workspace.DescendantRemoving:Connect(removeCandidate))

track(RunService.Heartbeat:Connect(function(dt)
	Detector.time = Detector.time + dt
	local interval = (CONFIG.Ball.Name ~= "") and 0 or CONFIG.Ball.ScanInterval
	if CONFIG.Ball.Path == "" and Detector.time - Detector.lastScan >= interval then
		scanMovers(Detector.time)
	end
	if Detector.time >= Detector.statusAt then
		Detector.statusAt = Detector.time + 0.5
		updateBallStatus()
		updatePreStatus()
	end

	local _, hum = getCharacterParts()
	if hum then
		captureOriginals(hum)
		if State.WalkSpeed and hum.WalkSpeed ~= CONFIG.Movement.WalkSpeed then
			hum.WalkSpeed = CONFIG.Movement.WalkSpeed
		end
		if State.JumpPower then
			if hum.UseJumpPower then
				if hum.JumpPower ~= CONFIG.Movement.JumpPower then hum.JumpPower = CONFIG.Movement.JumpPower end
			else
				local h = PMath.jumpHeightFromPower(CONFIG.Movement.JumpPower, workspace.Gravity)
				if math.abs(hum.JumpHeight - h) > 1e-3 then hum.JumpHeight = h end
			end
		end
	end
	if State.Fly then
		flyStep()
	end
end))

local RENDER_STEP = "BaseballHelperEsp"
local smoothWorld, lastPredAt = nil, -math.huge

local function hideEsp()
	marker.Visible = false
	ballHighlight.Enabled = false
	ballHighlight.Adornee = nil
	smoothWorld = nil
end

-- A tracked pitch ended: learn from it and drop the pre-release target that belonged to it.
local function endPitchSegment()
	if Spy.release and Spy.refined then
		if State.PitchLearn then spyEvaluatePitch(Spy.release, Spy.refined, Spy.refinedNormal) end
		Spy.preTarget = nil
	end
	Spy.release, Spy.refined, Spy.refinedNormal = nil, nil, nil
end

local function drawPreTarget(cam)
	local target = Spy.preTarget
	if not (State.PreEsp and target and Detector.time - Spy.preAt <= CONFIG.PreEsp.HoldTime) or marker.Visible then
		preMarker.Visible = false
		return
	end
	-- The received point may sit at another depth (e.g. at the glove); draw it where it meets the plate plane.
	local anchor = getAnchorPosition()
	local n = Spy.planeNormal
	if anchor and n then
		local planePoint = anchor + n * CONFIG.Plate.Offset
		target = target - n * (target - planePoint):Dot(n)
	end
	local vp = cam:WorldToViewportPoint(target)
	if vp.Z <= 0 then
		preMarker.Visible = false
		return
	end
	local r = PMath.clamp(PMath.screenRadius(0.5, vp.Z, cam.ViewportSize.Y, cam.FieldOfView) * CONFIG.Esp.RadiusScale,
		CONFIG.Esp.MinRadiusPx, CONFIG.Esp.MaxRadiusPx)
	preMarker.Position = UDim2.fromOffset(vp.X, vp.Y)
	preMarker.Size = UDim2.fromOffset(r * 2, r * 2)
	preMarker.Visible = true
end

-- Bound right after the camera step so the 2D marker is projected with this frame's camera.
RunService:BindToRenderStep(RENDER_STEP, Enum.RenderPriority.Camera.Value + 1, function(dt)
	Tracker.time = Tracker.time + dt
	local cam = workspace.CurrentCamera
	if not State.BallEsp or not cam then
		espReason = "ESP 꺼짐"
		preMarker.Visible = false
		return
	end
	drawPreTarget(cam)
	local ball = getBall()
	if not ball then
		if Tracker.startPos then endPitchSegment() end
		trackerReset(nil)
		hideEsp()
		espReason = "공 없음"
		return
	end

	if State.BallHighlight then
		if ballHighlight.Adornee ~= ball then ballHighlight.Adornee = ball end
		ballHighlight.Enabled = true
	else
		ballHighlight.Enabled = false
	end

	local segmentBefore = Tracker.startPos
	trackerSample(ball, Tracker.time)
	if Tracker.startPos ~= segmentBefore then
		smoothWorld = nil
		if segmentBefore then endPitchSegment() end
		if Tracker.startPos then Spy.release = Detector.time end
	end

	local world, reason, stage, normal = predictCrossing()
	espReason = reason or ("예측 표시 중 · " .. stage)
	if world and stage == "정밀" then
		Spy.refined, Spy.refinedNormal = world, normal
	end
	if world then
		if smoothWorld then
			smoothWorld = smoothWorld:Lerp(world, 1 - math.exp(-dt / CONFIG.Esp.SmoothTime))
		else
			smoothWorld = world
		end
		lastPredAt = Tracker.time
	elseif smoothWorld and Tracker.time - lastPredAt > CONFIG.Esp.HoldTime then
		smoothWorld = nil
	end
	if not smoothWorld then
		marker.Visible = false
		return
	end

	local vp = cam:WorldToViewportPoint(smoothWorld)
	local ballRadius = math.max(ball.Size.X, ball.Size.Y, ball.Size.Z) * 0.5
	local radius = PMath.screenRadius(ballRadius, vp.Z, cam.ViewportSize.Y, cam.FieldOfView)
	if not radius then
		marker.Visible = false
		espReason = "예측 위치가 카메라 뒤"
		return
	end
	local r = PMath.clamp(radius * CONFIG.Esp.RadiusScale, CONFIG.Esp.MinRadiusPx, CONFIG.Esp.MaxRadiusPx)
	marker.Position = UDim2.fromOffset(vp.X, vp.Y)
	marker.Size = UDim2.fromOffset(r * 2, r * 2)
	marker.Visible = true
end)

track(UserInputService.JumpRequest:Connect(function()
	if not State.InfJump or State.Fly then return end
	local _, hum = getCharacterParts()
	if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
end))

track(UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == CONFIG.Keys.ToggleGui then
		uiWindow:Toggle()
	end
end))

unload = function()
	if State.Unloaded then return end
	State.Unloaded = true
	State.BallEsp, State.InfJump = false, false
	if State.Fly then
		State.Fly = false
		destroyFlyObjects()
	end
	if State.WalkSpeed then State.WalkSpeed = false; restoreWalk() end
	if State.JumpPower then State.JumpPower = false; restoreJump() end
	for _, c in ipairs(connections) do
		pcall(function() c:Disconnect() end)
	end
	pcall(function() RunService:UnbindFromRenderStep(RENDER_STEP) end)
	spyStop()
	ballHighlight:Destroy()
	gui:Destroy()
	if Drag.anchor then
		pcall(function()
			if Drag.holder.Parent == Drag.anchor then Drag.holder.Parent = Drag.screen end
			Drag.handle:Destroy()
			Drag.anchor:Destroy()
		end)
	end
	if uiOwned then
		pcall(function() Ui:Unload() end)
	else
		-- Shared library (e.g. loaded by the hub): remove only this script's groupboxes from main.
		pcall(function()
			for _, box in ipairs({ ballBox, moveBox, scriptBox }) do
				box.Instance:Destroy()
			end
			for _, id in ipairs(UI_IDS) do
				Ui.Toggles[id] = nil
				Ui.Options[id] = nil
			end
		end)
	end
	if genv.BaseballHelperUnload == unload then genv.BaseballHelperUnload = nil end
	print("[BaseballHelper] unloaded")
end
genv.BaseballHelperUnload = unload

-- If the UI library is unloaded or replaced from elsewhere, stop the features too.
track(Ui.ScreenGui.AncestryChanged:Connect(function(_, parent)
	if parent == nil then unload() end
end))

notify("로드 완료. main 탭 / 왼쪽 위 Toggle UI로 메뉴 숨기기·보이기.")
