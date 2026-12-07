-- PC Block Launcher Helper
-- Client script (Roblox) for the experience "[🎁 선물] PC 블록을 던지세요!" (YEIN STUDIOS).
-- Tested connected build: PlaceId 77641286901334, placeVersion 180. Run it with an executor (Delta, etc.).
--
-- UI: the 1xyoz-ui library (Linoria-style) loaded over HttpGet.
--
-- PROVENANCE OF GAME VALUES  (measured on placeVersion 180, not invented):
--   * Remotes live in ReplicatedStorage.Remotes and are fired with :FireServer (the game's own
--     ReplicatedStorage.Shared.Net.send(name, ...) is just remote:FireServer(...)).
--   * CONFIRMED signatures (read from the decompiled client call sites and/or verified live):
--       Fire(pitch, 0, power, premiumIdOrNil)   pitch = GameConfig.Cannon.pitch (= -24 on b180),
--                                                 power in [0,1] (1 = full charge = max distance),
--                                                 premiumIdOrNil = an owned premium block id or nil.
--       Mount()                 -- no args; also fired by the cannon console ProximityPrompt
--       Sell(blockId, count)    SellDuplicates()      EquipBest()      Equip(id)      Unequip(id)
--       BuyBlock(id, count)     BuyCrate(crateId, n)
--       ClaimDaily()  ClaimAfk()  ClaimGroupReward()  ClaimLikeReward()  CheckGroup()
--       ClaimAchievement(id)  RedeemCode(codeString)  UpdateSetting(key, value)
--     Launch firing was verified live: one Fire(-24,0,1,nil) raised stats.launches and
--     stats.totalDistance and opened a block (discovered a new component). 'loaded' stays set after
--     a launch, so the loop does NOT need to reload the block.
--   * NOT RESOLVED (left gated, never guessed):
--       UnlockZone(?)  -- client send-site not found; FireServer(zoneId) and FireServer() both
--                         tested live and did NOT unlock (credits unchanged). Exposed only as a
--                         clearly-labelled experimental button. See README for how to resolve it.
--       LoadBlock / TeleportToBlock / ReturnToCannon / GoToPen / Pen*  -- client send-sites not
--                         found among the controllers or scanned scripts. Teleports here are done
--                         with a direct CFrame set instead of these remotes.
--       Upgrade purchase -- no Buy-upgrade remote exists in the Remotes folder; upgrades are read
--                         only here (level + next cost from GameConfig.UpgradeCost).

--==================================================================================================
-- 0. ENVIRONMENT / CONFIG
--==================================================================================================

local EXPECTED_PLACE_ID = 77641286901334      -- the build these values were measured on
local MEASURED_PLACE_VERSION = 180

local CONFIG = {
	UI_URL = "https://raw.githubusercontent.com/1xyoz/1xyoz-ui/main/main.lua",
	ToggleKey = Enum.KeyCode.RightShift,       -- opens/closes the menu (also a ToggleUI button)

	Cannon = {
		-- resolved from GameConfig.Cannon.pitch at runtime; this is the measured fallback (b180).
		PitchFallback = -24,
	},
	Launch = {
		Power = 1.0,          -- [0,1]; 1 = full charge. Larger = farther.
		-- Auto-launch is success-driven: it fires, waits for stats.launches to rise (a confirmed
		-- launch), then fires again after MinGap. The real limiter is the SERVER cooldown
		-- (GameConfig.Cannon.baseCooldown = 3s on b180, reduced by the 'efficiency' upgrade); it is
		-- not exposed in client state (cooldownUntil stayed 0 in tests), so we detect success
		-- instead of guessing a fixed rate. RetryTimeout re-fires if a launch never registers.
		MinGap = 0.3,         -- never fire faster than this (stays under the Fire 2/s rate limit)
		RetryTimeout = 2.0,   -- if no launch registers within this, re-fire (covers dropped sends)
		Premium = nil,        -- an owned premium block id, or nil for the loaded (normal) block.
		-- VERIFIED: Mount is server-validated against proximity to the cannon console; sending Mount
		-- while the character is away does nothing (mounted stays false, and Fire is then ignored).
		-- So auto-mount teleports to the cannon StandSpot first. Turn this off to position manually.
		MountTeleport = true,
	},
	Economy = {
		SellInterval = 5,     -- seconds between SellDuplicates when Auto Sell is on
		AfkInterval = 60,     -- seconds between ClaimAfk when Auto AFK is on
		EquipInterval = 10,   -- seconds between EquipBest when Auto Equip Best is on
		ClaimInterval = 30,   -- seconds between the free no-arg reward sweep when Auto Claim is on
	},
	Movement = {
		WalkSpeed = 60,
		JumpPower = 90,       -- used as JumpPower or converted to JumpHeight, per the humanoid
		FlySpeed = 70,
		FlyKeyUp = Enum.KeyCode.Space,
		FlyKeyDown = Enum.KeyCode.LeftControl,
	},
	Esp = {
		Color = Color3.fromRGB(0, 230, 255),
		TextSize = 16,
	},
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local genv = (type(getgenv) == "function" and getgenv()) or _G

local function notifyOut(msg)
	print("[PCLauncher] " .. tostring(msg))
end

-- Fail soft on a different build: the remote signatures were measured on EXPECTED_PLACE_ID.
if game.PlaceId ~= EXPECTED_PLACE_ID then
	notifyOut(("경고: 이 스크립트의 값은 PlaceId %d (placeVersion %d)에서 측정했어. 현재 PlaceId는 %d라 리모트/오프셋이 다를 수 있어.")
		:format(EXPECTED_PLACE_ID, MEASURED_PLACE_VERSION, game.PlaceId))
end

-- If a previous instance is running, unload it first.
if type(genv.PCBlockLauncher) == "table" and type(genv.PCBlockLauncher.Unload) == "function" then
	pcall(genv.PCBlockLauncher.Unload)
end

--==================================================================================================
-- 1. CONNECTION / RESOURCE TRACKING (RAII-style cleanup)
--==================================================================================================

local App = {
	connections = {},
	drawings = {},
	alive = true,
	flyParts = {},
}
genv.PCBlockLauncher = App

local function track(conn)
	if conn then App.connections[#App.connections + 1] = conn end
	return conn
end

--==================================================================================================
-- 2. GAME MODULES (require with identity checks; no invented fallbacks)
--==================================================================================================

local Remotes = ReplicatedStorage:FindFirstChild("Remotes")

local GameConfig
do
	local gameFolder = ReplicatedStorage:FindFirstChild("Game")
	local mod = gameFolder and gameFolder:FindFirstChild("GameConfig")
	if mod and mod:IsA("ModuleScript") then
		local ok, result = pcall(require, mod)
		if ok and type(result) == "table" then GameConfig = result end
	end
end

-- StateController holds the live player state (populated from the StateFull / StatePatch remotes).
-- Its .state reference is REPLACED on each StateFull, so always read controller.state fresh.
local StateController
do
	local ok, scripts = pcall(function()
		return LocalPlayer.PlayerScripts.Client.controllers.StateController
	end)
	if ok and scripts and scripts:IsA("ModuleScript") then
		local ok2, result = pcall(require, scripts)
		if ok2 and type(result) == "table" then StateController = result end
	end
end

-- Fallback state mirror: if StateController is unavailable, mirror the remotes ourselves.
local stateMirror = {}
local stateMirrorLoaded = false
do
	local net
	local sharedFolder = ReplicatedStorage:FindFirstChild("Shared")
	local netMod = sharedFolder and sharedFolder:FindFirstChild("Net")
	if netMod and netMod:IsA("ModuleScript") then
		local ok, result = pcall(require, netMod)
		if ok and type(result) == "table" then net = result end
	end
	if not StateController and net and type(net.listen) == "function" then
		pcall(function()
			track(net.listen("StateFull", function(full)
				if type(full) == "table" then stateMirror = full; stateMirrorLoaded = true end
			end))
			track(net.listen("StatePatch", function(patch)
				if type(patch) == "table" then
					for k, v in pairs(patch) do stateMirror[k] = v end
				end
			end))
		end)
	end
end

-- Single accessor for live state (never caches the inner table).
local function getState()
	if StateController and type(StateController.state) == "table" then
		return StateController.state
	end
	if stateMirrorLoaded then return stateMirror end
	return nil
end

-- Resolve the cannon pitch from config, falling back to the measured value.
local CANNON_PITCH = CONFIG.Cannon.PitchFallback
if GameConfig and type(GameConfig.Cannon) == "table" and tonumber(GameConfig.Cannon.pitch) then
	CANNON_PITCH = tonumber(GameConfig.Cannon.pitch)
end

--==================================================================================================
-- 3. REMOTE HELPER (validated; a remote is only fired if it actually exists)
--==================================================================================================

local function fire(name, ...)
	if not Remotes then return false, "Remotes 폴더 없음" end
	local remote = Remotes:FindFirstChild(name)
	if not (remote and remote:IsA("RemoteEvent")) then
		return false, "리모트 없음: " .. tostring(name)
	end
	local ok, err = pcall(function(...) remote:FireServer(...) end, ...)
	if not ok then return false, tostring(err) end
	return true
end

--==================================================================================================
-- 4. FEATURE STATE
--==================================================================================================

local Flags = {
	AutoLaunch = false,
	AutoMount = true,
	AutoSellDupes = false,
	AutoAfk = false,
	AutoEquipBest = false,
	AutoClaim = false,
	AutoClaimAchievements = false,

	WalkSpeed = false,
	JumpPower = false,
	Fly = false,
	InfiniteJump = false,

	FlightEsp = false,
	AntiAfk = false,
}

-- restore points for humanoid edits
local restore = { walk = nil, jumpP = nil, jumpH = nil, usesJumpHeight = nil }

--==================================================================================================
-- 5. CHARACTER HELPERS (guard against mid-loop respawn / nil)
--==================================================================================================

local function getCharacter()
	local char = LocalPlayer.Character
	if not char or not char.Parent then return nil end
	return char
end

local function getHumanoid()
	local char = getCharacter()
	if not char then return nil end
	local hum = char:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return nil end
	return hum
end

local function getRoot()
	local char = getCharacter()
	if not char then return nil end
	return char:FindFirstChild("HumanoidRootPart")
end

local function isFiniteVec(v)
	return v == v and math.abs(v.X) < 1e9 and math.abs(v.Y) < 1e9 and math.abs(v.Z) < 1e9
end

--==================================================================================================
-- 6. LAUNCH / MOUNT
--==================================================================================================

local function doMount()
	return fire("Mount")
end

-- success-driven auto-launch control
local launch = { clock = 0, awaiting = false, atFire = 0, nextDelay = 0 }

local function doLaunch()
	local st = getState()
	-- Validate we can launch: mounted and a block is loaded.
	if st then
		if not st.mounted then
			if Flags.AutoMount then doMount() end
			return false, "마운트 대기"
		end
		if (st.loaded or "") == "" then
			return false, "장전된 블록 없음 (LoadBlock 리모트 미확인)"
		end
	end
	local power = math.clamp(tonumber(CONFIG.Launch.Power) or 1, 0, 1)
	return fire("Fire", CANNON_PITCH, 0, power, CONFIG.Launch.Premium)
end

--==================================================================================================
-- 7. ECONOMY / REWARDS
--==================================================================================================

local function sellDuplicates() return fire("SellDuplicates") end
local function equipBest() return fire("EquipBest") end
local function claimAfk() return fire("ClaimAfk") end

-- Sweep the free, no-argument reward claims. Server ignores claims that are not ready.
local function claimFreeRewards()
	fire("ClaimDaily")
	fire("ClaimAfk")
	fire("ClaimGroupReward")
	fire("ClaimLikeReward")
end

-- Fire ClaimAchievement for every achievement whose tracked stat already meets its goal and that
-- is not already recorded as claimed. Achievement ids and goals come from GameConfig (measured).
local function claimReadyAchievements()
	if not (GameConfig and type(GameConfig.Achievements) == "table") then
		return false, "GameConfig.Achievements 없음"
	end
	local st = getState()
	local stats = st and st.stats
	local claimed = (st and type(st.achievements) == "table") and st.achievements or {}
	local n = 0
	for _, ach in ipairs(GameConfig.Achievements) do
		if type(ach) == "table" and ach.id and not claimed[ach.id] then
			local have = stats and ach.stat and tonumber(stats[ach.stat])
			if have and ach.goal and have >= ach.goal then
				fire("ClaimAchievement", ach.id)
				n = n + 1
			end
		end
	end
	return true, n
end

--==================================================================================================
-- 8. MOVEMENT (standard Humanoid manipulation; fully client-side)
--==================================================================================================

local function applyWalkSpeed()
	local hum = getHumanoid()
	if not hum then return end
	if restore.walk == nil then restore.walk = hum.WalkSpeed end
	hum.WalkSpeed = CONFIG.Movement.WalkSpeed
end

local function restoreWalkSpeed()
	local hum = getHumanoid()
	if hum and restore.walk ~= nil then hum.WalkSpeed = restore.walk end
	restore.walk = nil
end

local function applyJumpPower()
	local hum = getHumanoid()
	if not hum then return end
	if restore.usesJumpHeight == nil then
		restore.usesJumpHeight = hum.UseJumpPower == false
	end
	if hum.UseJumpPower then
		if restore.jumpP == nil then restore.jumpP = hum.JumpPower end
		hum.JumpPower = CONFIG.Movement.JumpPower
	else
		-- Convert a JumpPower-like value to a JumpHeight (v^2 / (2*g)).
		if restore.jumpH == nil then restore.jumpH = hum.JumpHeight end
		local g = Workspace.Gravity
		if g and g > 0 then
			hum.JumpHeight = (CONFIG.Movement.JumpPower ^ 2) / (2 * g)
		end
	end
end

local function restoreJumpPower()
	local hum = getHumanoid()
	if hum then
		if restore.jumpP ~= nil then hum.JumpPower = restore.jumpP end
		if restore.jumpH ~= nil then hum.JumpHeight = restore.jumpH end
	end
	restore.jumpP, restore.jumpH, restore.usesJumpHeight = nil, nil, nil
end

-- Fly: a BodyVelocity + BodyGyro driven by camera direction and WASD + up/down keys.
local function destroyFly()
	for _, obj in ipairs(App.flyParts) do
		if typeof(obj) == "Instance" then pcall(function() obj:Destroy() end) end
	end
	App.flyParts = {}
end

local function startFly()
	destroyFly()
	local root = getRoot()
	if not root then return end
	local bv = Instance.new("BodyVelocity")
	bv.Name = "PCLauncherFlyVel"
	bv.MaxForce = Vector3.new(1, 1, 1) * 1e6
	bv.P = 2000
	bv.Velocity = Vector3.zero
	bv.Parent = root
	local bg = Instance.new("BodyGyro")
	bg.Name = "PCLauncherFlyGyro"
	bg.MaxTorque = Vector3.new(1, 1, 1) * 1e6
	bg.P = 8000
	bg.CFrame = root.CFrame
	bg.Parent = root
	App.flyParts = { bv, bg }
end

local function isKeyDown(key)
	return UserInputService:IsKeyDown(key)
end

local function updateFly()
	if not Flags.Fly then return end
	local root = getRoot()
	if not root then destroyFly(); return end
	local bv, bg = App.flyParts[1], App.flyParts[2]
	if not (bv and bg and bv.Parent == root) then startFly(); return end
	local camera = Workspace.CurrentCamera
	if not camera then return end
	local look = camera.CFrame.LookVector
	local right = camera.CFrame.RightVector
	local dir = Vector3.zero
	if isKeyDown(Enum.KeyCode.W) then dir += look end
	if isKeyDown(Enum.KeyCode.S) then dir -= look end
	if isKeyDown(Enum.KeyCode.D) then dir += right end
	if isKeyDown(Enum.KeyCode.A) then dir -= right end
	if isKeyDown(CONFIG.Movement.FlyKeyUp) then dir += Vector3.new(0, 1, 0) end
	if isKeyDown(CONFIG.Movement.FlyKeyDown) then dir -= Vector3.new(0, 1, 0) end
	if dir.Magnitude > 0 then
		dir = dir.Unit * CONFIG.Movement.FlySpeed
	end
	if isFiniteVec(dir) then
		bv.Velocity = dir
		bg.CFrame = camera.CFrame
	end
end

--==================================================================================================
-- 9. TELEPORTS (direct CFrame; no server remote needed)
--==================================================================================================

local function cannonStandCFrame()
	local stations = Workspace:FindFirstChild("CannonStations")
	if not stations then return nil end
	local station = stations:FindFirstChild("Station" .. tostring((getState() and getState().station) or 1))
		or stations:FindFirstChildWhichIsA("Model")
	if not station then return nil end
	local spot = station:FindFirstChild("StandSpot", true)
	if spot and spot:IsA("BasePart") then
		return spot.CFrame + Vector3.new(0, 3, 0)
	end
	local ok, pivot = pcall(function() return station:GetPivot() end)
	if ok then return pivot + Vector3.new(0, 4, 0) end
	return nil
end

local function teleportTo(cf)
	if not cf then return false, "목표 위치 없음" end
	local root = getRoot()
	if not root then return false, "캐릭터 없음" end
	if not isFiniteVec(cf.Position) then return false, "비정상 좌표" end
	root.CFrame = cf
	return true
end

local function teleportToCannon()
	return teleportTo(cannonStandCFrame())
end

local function teleportToLandedBlock()
	local folder = Workspace:FindFirstChild("LandedBlocks")
	if not folder then return false, "LandedBlocks 폴더 없음" end
	local newest, newestTick
	for _, child in ipairs(folder:GetChildren()) do
		local t = child:GetAttribute("Landed") or child:GetAttribute("Time")
		if type(t) ~= "number" then t = 0 end
		if not newest or t >= (newestTick or 0) then newest, newestTick = child, t end
	end
	if not newest then return false, "착지한 블록 없음" end
	local ok, pivot = pcall(function() return newest:GetPivot() end)
	if not ok then return false, "블록 좌표 없음" end
	return teleportTo(pivot + Vector3.new(0, 4, 0))
end

--==================================================================================================
-- 10. FLIGHT ESP (optional Drawing overlay of the in-flight block's distance)
--==================================================================================================

local espText
local function ensureEsp()
	if espText then return espText end
	if type(Drawing) ~= "table" then return nil end
	local ok, d = pcall(function() return Drawing.new("Text") end)
	if not ok or not d then return nil end
	d.Size = CONFIG.Esp.TextSize
	d.Center = true
	d.Outline = true
	d.Color = CONFIG.Esp.Color
	d.Visible = false
	espText = d
	App.drawings[#App.drawings + 1] = d
	return d
end

local function destroyEsp()
	if espText then pcall(function() espText:Remove() end); espText = nil end
end

local function findFlyingBlock()
	-- the client-side flight preview part is named "LocalFlight"; real projectiles sit in Projectiles
	local best, bestY
	local function consider(inst)
		if inst:IsA("BasePart") and inst.Name == "LocalFlight" then return inst end
		return nil
	end
	local lf = Workspace:FindFirstChild("LocalFlight")
	if lf and lf:IsA("BasePart") then return lf end
	local proj = Workspace:FindFirstChild("Projectiles")
	if proj then
		for _, child in ipairs(proj:GetDescendants()) do
			if child:IsA("BasePart") then
				if not best or child.Position.Y > (bestY or -1e9) then best, bestY = child, child.Position.Y end
			end
		end
	end
	return best
end

local function updateEsp()
	if not Flags.FlightEsp then return end
	local d = ensureEsp()
	if not d then return end
	local camera = Workspace.CurrentCamera
	local block = findFlyingBlock()
	if not (camera and block) then d.Visible = false; return end
	local pos = block.Position
	local cannon = cannonStandCFrame()
	local dist = cannon and (pos - cannon.Position).Magnitude or 0
	local screen, onScreen = camera:WorldToViewportPoint(pos)
	if not onScreen or screen.Z <= 0 then d.Visible = false; return end
	d.Position = Vector2.new(screen.X, screen.Y)
	d.Text = string.format("%d studs", math.floor(dist + 0.5))
	d.Color = CONFIG.Esp.Color
	d.Visible = true
end

--==================================================================================================
-- 11. ANTI-AFK
--==================================================================================================

do
	local ok, vu = pcall(function() return game:GetService("VirtualUser") end)
	if ok and vu then
		track(LocalPlayer.Idled:Connect(function()
			if not Flags.AntiAfk then return end
			pcall(function()
				vu:CaptureController()
				vu:ClickButton2(Vector2.new())
			end)
		end))
	end
end

--==================================================================================================
-- 12. MAIN LOOPS (Heartbeat with independent timers)
--==================================================================================================

local timers = { mount = 0, sell = 0, afk = 0, equip = 0, claim = 0 }

track(RunService.Heartbeat:Connect(function(dt)
	if not App.alive then return end

	-- movement applied continuously so respawns are re-covered
	if Flags.WalkSpeed then applyWalkSpeed() end
	if Flags.JumpPower then applyJumpPower() end
	if Flags.Fly then updateFly() end
	if Flags.FlightEsp then updateEsp() elseif espText and espText.Visible then espText.Visible = false end

	-- auto mount (kept mounted even when not launching)
	if Flags.AutoMount then
		local st = getState()
		if st and st.mounted == false then
			timers.mount = timers.mount + dt
			if timers.mount >= 0.75 then
				timers.mount = 0
				if CONFIG.Launch.MountTeleport then pcall(teleportToCannon) end
				doMount()
			end
		else
			timers.mount = 0
		end
	end

	-- auto launch (success-driven: fire, wait for launches to rise, fire again)
	if Flags.AutoLaunch then
		local st = getState()
		local cur = (st and st.stats and tonumber(st.stats.launches)) or 0
		launch.clock = launch.clock + dt
		if launch.awaiting then
			if cur > launch.atFire then
				-- confirmed launch; queue the next one after a short gap
				launch.awaiting = false
				launch.clock = 0
				launch.nextDelay = CONFIG.Launch.MinGap
			elseif launch.clock >= (tonumber(CONFIG.Launch.RetryTimeout) or 2.0) then
				-- send was dropped or rejected; retry
				launch.awaiting = false
				launch.clock = 0
				launch.nextDelay = 0
			end
		else
			if launch.clock >= math.max(CONFIG.Launch.MinGap, launch.nextDelay or 0) then
				local ok = doLaunch()
				launch.clock = 0
				if ok then
					launch.awaiting = true
					launch.atFire = cur
					launch.nextDelay = 0
				else
					-- not mounted / not loaded yet; back off a little
					launch.nextDelay = 0.4
				end
			end
		end
	else
		launch.awaiting = false
	end

	-- economy timers
	if Flags.AutoSellDupes then
		timers.sell = timers.sell + dt
		if timers.sell >= CONFIG.Economy.SellInterval then timers.sell = 0; sellDuplicates() end
	end
	if Flags.AutoAfk then
		timers.afk = timers.afk + dt
		if timers.afk >= CONFIG.Economy.AfkInterval then timers.afk = 0; claimAfk() end
	end
	if Flags.AutoEquipBest then
		timers.equip = timers.equip + dt
		if timers.equip >= CONFIG.Economy.EquipInterval then timers.equip = 0; equipBest() end
	end
	if Flags.AutoClaim or Flags.AutoClaimAchievements then
		timers.claim = timers.claim + dt
		if timers.claim >= CONFIG.Economy.ClaimInterval then
			timers.claim = 0
			if Flags.AutoClaim then claimFreeRewards() end
			if Flags.AutoClaimAchievements then claimReadyAchievements() end
		end
	end
end))

-- Infinite jump
track(UserInputService.JumpRequest:Connect(function()
	if not Flags.InfiniteJump then return end
	local hum = getHumanoid()
	if hum then pcall(function() hum:ChangeState(Enum.HumanoidStateType.Jumping) end) end
end))

-- re-apply movement edits on respawn
track(LocalPlayer.CharacterAdded:Connect(function()
	task.wait(0.4)
	restore.walk, restore.jumpP, restore.jumpH, restore.usesJumpHeight = nil, nil, nil, nil
	if Flags.Fly then startFly() end
end))

--==================================================================================================
-- 13. UI LIBRARY LOADER (reuse a live 1xyoz-ui window; truncate-at-first-return fallback)
--==================================================================================================

local function loadUiLibrary()
	local existing = genv.OneXyozUILibrary
	if type(existing) == "table" and not existing._dead and existing.CreateWindow and existing.Window then
		return existing, false
	end
	notifyOut("UI 로드: " .. CONFIG.UI_URL)
	local okGet, src = pcall(function() return game:HttpGet(CONFIG.UI_URL) end)
	if not okGet or type(src) ~= "string" then
		return nil, "HttpGet 실패: " .. tostring(src)
	end
	if type(loadstring) ~= "function" then
		return nil, "이 실행기에 loadstring이 없음"
	end
	local chunk, err = loadstring(src)
	if not chunk then
		local at = string.find(src, "\nreturn Library", 1, true)
		if at then chunk = loadstring(string.sub(src, 1, at + 14)) end
	end
	if not chunk then return nil, "UI 컴파일 실패: " .. tostring(err) end
	local okRun, lib = pcall(chunk)
	if not okRun or type(lib) ~= "table" or type(lib.CreateWindow) ~= "function" then
		return nil, "UI 실행 실패: " .. tostring(lib)
	end
	return lib, true
end

local Ui, uiOwned = loadUiLibrary()
if not Ui then
	notifyOut("UI 로드 실패: " .. tostring(uiOwned))
	App.alive = false
	error("[PCLauncher] UI load failed: " .. tostring(uiOwned))
end
pcall(function() Ui.ToggleKeybind = CONFIG.ToggleKey end)

local window = Ui:CreateWindow()
pcall(function() window:SetWindowTitle("PC Block Launcher") end)

--==================================================================================================
-- 14. MENU
--==================================================================================================

local myTabs = {}
local function addTab(name)
	local tab = window:AddTab(name)
	myTabs[#myTabs + 1] = tab
	return tab
end

local fmtComma -- forward
local statusLabels = {}

-- ----- Launch tab -----------------------------------------------------------------------------
local tabLaunch = addTab("발사")
tabLaunch:ShowTab()

local gbAuto = tabLaunch:AddLeftGroupbox("자동 발사")
gbAuto:AddToggle("PCL_AutoMount", {
	Text = "자동 마운트 (대포 탑승 유지)", Default = Flags.AutoMount,
	Callback = function(v) Flags.AutoMount = v; if v then if CONFIG.Launch.MountTeleport then pcall(teleportToCannon) end; doMount() end end,
})
gbAuto:AddToggle("PCL_MountTp", {
	Text = "마운트 시 대포로 이동 (필수)", Default = CONFIG.Launch.MountTeleport,
	Callback = function(v) CONFIG.Launch.MountTeleport = v end,
})
gbAuto:AddToggle("PCL_AutoLaunch", {
	Text = "자동 발사", Default = Flags.AutoLaunch,
	Callback = function(v) Flags.AutoLaunch = v; timers.launch = 0 end,
})
gbAuto:AddSlider("PCL_Power", {
	Text = "발사 파워", Min = 0.1, Max = 1, Rounding = 2, Default = CONFIG.Launch.Power,
	Callback = function(v) CONFIG.Launch.Power = v end,
})
gbAuto:AddSlider("PCL_MinGap", {
	Text = "최소 발사 간격", Min = 0.2, Max = 2, Rounding = 2, Suffix = "s", Default = CONFIG.Launch.MinGap,
	Callback = function(v) CONFIG.Launch.MinGap = v end,
})
gbAuto:AddSlider("PCL_Retry", {
	Text = "재시도 간격 (발사 미등록 시)", Min = 0.5, Max = 5, Rounding = 1, Suffix = "s", Default = CONFIG.Launch.RetryTimeout,
	Callback = function(v) CONFIG.Launch.RetryTimeout = v end,
})
gbAuto:AddDivider()
gbAuto:AddButton("지금 1회 발사", function()
	local ok, err = doLaunch()
	if not ok then notifyOut("발사 실패: " .. tostring(err)) end
end)
gbAuto:AddButton("대포 탑승 (Mount)", function() doMount() end)

local gbPremium = tabLaunch:AddRightGroupbox("프리미엄 블록 (보유 시)")
local premiumNone = "(일반 블록)"
local premiumDrop
local function premiumValues()
	local vals = { premiumNone }
	local st = getState()
	local owned = st and st.premium
	if type(owned) == "table" and GameConfig and type(GameConfig.PremiumBlocks) == "table" then
		for _, pb in ipairs(GameConfig.PremiumBlocks) do
			if pb.id and type(owned[pb.id]) == "number" and owned[pb.id] > 0 then
				vals[#vals + 1] = (pb.name or pb.id) .. "  [" .. pb.id .. "]"
			end
		end
	end
	return vals
end
premiumDrop = gbPremium:AddDropdown("PCL_Premium", {
	Text = "발사에 사용할 블록", Values = premiumValues(), Default = premiumNone,
	Callback = function(v)
		if not v or v == premiumNone then CONFIG.Launch.Premium = nil; return end
		local id = tostring(v):match("%[([%w_]+)%]$")
		CONFIG.Launch.Premium = id
	end,
})
gbPremium:AddButton("보유 목록 새로고침", function()
	premiumDrop:SetValues(premiumValues())
	premiumDrop:SetValue(premiumNone)
	CONFIG.Launch.Premium = nil
end)
gbPremium:AddLabel("보유한 프리미엄/럭키 블록만 목록에 떠. 없으면 일반 블록으로 발사해.", true)

local gbLStat = tabLaunch:AddRightGroupbox("상태")
statusLabels.launch = gbLStat:AddLabel("발사: -")
statusLabels.dist = gbLStat:AddLabel("거리: -")

-- ----- Economy tab ----------------------------------------------------------------------------
local tabEco = addTab("수익 / 보상")

local gbEco = tabEco:AddLeftGroupbox("자동 수익")
gbEco:AddToggle("PCL_AutoSell", {
	Text = "자동 중복 판매 (SellDuplicates)", Default = Flags.AutoSellDupes,
	Callback = function(v) Flags.AutoSellDupes = v end,
})
gbEco:AddToggle("PCL_AutoAfk", {
	Text = "자동 AFK 보상 수령", Default = Flags.AutoAfk,
	Callback = function(v) Flags.AutoAfk = v end,
})
gbEco:AddToggle("PCL_AutoEquip", {
	Text = "자동 최고 부품 장착 (EquipBest)", Default = Flags.AutoEquipBest,
	Callback = function(v) Flags.AutoEquipBest = v end,
})
gbEco:AddDivider()
gbEco:AddButton("지금 중복 판매", function() sellDuplicates() end)
gbEco:AddButton("지금 최고 부품 장착", function() equipBest() end)

local gbRew = tabEco:AddRightGroupbox("보상")
gbRew:AddToggle("PCL_AutoClaim", {
	Text = "자동 무료 보상 (일일/AFK/그룹/좋아요)", Default = Flags.AutoClaim,
	Callback = function(v) Flags.AutoClaim = v end,
})
gbRew:AddToggle("PCL_AutoAch", {
	Text = "자동 업적 수령 (조건 충족분)", Default = Flags.AutoClaimAchievements,
	Callback = function(v) Flags.AutoClaimAchievements = v end,
})
gbRew:AddDivider()
gbRew:AddButton("무료 보상 전부 수령", function() claimFreeRewards() end)
gbRew:AddButton("조건 충족 업적 수령", function()
	local ok, n = claimReadyAchievements()
	notifyOut(ok and ("업적 수령 시도: " .. tostring(n) .. "개") or ("업적 실패: " .. tostring(n)))
end)
gbRew:AddButton("그룹 가입 확인 (CheckGroup)", function() fire("CheckGroup") end)

local gbCode = tabEco:AddRightGroupbox("코드")
local codeBox = gbCode:AddInput("PCL_Code", {
	Text = "코드 입력 후 Enter 또는 버튼", Placeholder = "code", Finished = false,
})
gbCode:AddButton("코드 사용 (Redeem)", function()
	local code = (codeBox.Value or ""):gsub("%s", "")
	if #code == 0 then notifyOut("코드가 비었어"); return end
	local ok, err = fire("RedeemCode", code)
	notifyOut(ok and ("코드 전송: " .. code) or ("코드 실패: " .. tostring(err)))
end)

-- ----- Shop tab -------------------------------------------------------------------------------
local tabShop = addTab("상점")

local gbBlock = tabShop:AddLeftGroupbox("블록 구매 (credits)")
local blockValues, blockIndex = {}, {}
if GameConfig and type(GameConfig.Blocks) == "table" then
	for _, b in ipairs(GameConfig.Blocks) do
		if b.id then
			local label = (b.name or b.id) .. "  (" .. tostring(b.price or "?") .. ")  [" .. b.id .. "]"
			blockValues[#blockValues + 1] = label
			blockIndex[label] = b.id
		end
	end
end
local blockDrop = gbBlock:AddDropdown("PCL_BlockBuy", {
	Text = "블록", Values = (#blockValues > 0 and blockValues or { "(목록 없음)" }),
	Default = blockValues[1],
})
local function buyBlock(n)
	local id = blockIndex[blockDrop.Value]
	if not id then notifyOut("블록 선택 안 됨"); return end
	local ok, err = fire("BuyBlock", id, n)
	notifyOut(ok and ("BuyBlock " .. id .. " x" .. n) or ("구매 실패: " .. tostring(err)))
end
gbBlock:AddButton("x1 구매", function() buyBlock(1) end)
gbBlock:AddButton("x10 구매", function() buyBlock(10) end)
gbBlock:AddLabel("가격은 GameConfig 기준. 보유 credits가 모자라면 서버가 무시해.", true)

local gbCrate = tabShop:AddRightGroupbox("크레이트")
local crateValues, crateIndex = {}, {}
if GameConfig and type(GameConfig.Crates) == "table" then
	for _, c in ipairs(GameConfig.Crates) do
		if c.id then
			local label = (c.name or c.id) .. "  [" .. c.id .. "]"
			crateValues[#crateValues + 1] = label
			crateIndex[label] = c.id
		end
	end
end
local crateDrop = gbCrate:AddDropdown("PCL_Crate", {
	Text = "크레이트", Values = (#crateValues > 0 and crateValues or { "(목록 없음)" }),
	Default = crateValues[1],
})
gbCrate:AddButton("크레이트 1개 구매", function()
	local id = crateIndex[crateDrop.Value]
	if not id then notifyOut("크레이트 선택 안 됨"); return end
	local ok, err = fire("BuyCrate", id, 1)
	notifyOut(ok and ("BuyCrate " .. id) or ("실패: " .. tostring(err)))
end)
gbCrate:AddLabel("주의: 일부 크레이트는 Robux(기프트 상품)일 수 있어. 확인 후 눌러.", true)

local gbUpg = tabShop:AddRightGroupbox("업그레이드 (읽기 전용)")
local upgLabel = gbUpg:AddLabel("...", true)
gbUpg:AddLabel("구매 리모트가 Remotes에 없어서(월드 상점 프롬프트 방식) 여기선 레벨/비용만 표시해.", true)

-- ----- Movement tab ---------------------------------------------------------------------------
local tabMove = addTab("이동")

local gbMove = tabMove:AddLeftGroupbox("속도 / 점프")
gbMove:AddToggle("PCL_Walk", {
	Text = "워크 스피드", Default = Flags.WalkSpeed,
	Callback = function(v) Flags.WalkSpeed = v; if not v then restoreWalkSpeed() end end,
})
gbMove:AddSlider("PCL_WalkVal", {
	Text = "워크 스피드 값", Min = 16, Max = 400, Rounding = 0, Default = CONFIG.Movement.WalkSpeed,
	Callback = function(v) CONFIG.Movement.WalkSpeed = v end,
})
gbMove:AddDivider()
gbMove:AddToggle("PCL_Jump", {
	Text = "점프력 증가", Default = Flags.JumpPower,
	Callback = function(v) Flags.JumpPower = v; if not v then restoreJumpPower() end end,
})
gbMove:AddSlider("PCL_JumpVal", {
	Text = "점프력 값", Min = 50, Max = 500, Rounding = 0, Default = CONFIG.Movement.JumpPower,
	Callback = function(v) CONFIG.Movement.JumpPower = v end,
})
gbMove:AddToggle("PCL_InfJump", {
	Text = "무한 점프", Default = Flags.InfiniteJump,
	Callback = function(v) Flags.InfiniteJump = v end,
})

local gbFly = tabMove:AddRightGroupbox("플라이 / 텔레포트")
gbFly:AddToggle("PCL_Fly", {
	Text = "Fly (카메라 방향 · Space/Ctrl 상하)", Default = Flags.Fly,
	Callback = function(v) Flags.Fly = v; if v then startFly() else destroyFly() end end,
})
gbFly:AddSlider("PCL_FlyVal", {
	Text = "Fly 속도", Min = 10, Max = 300, Rounding = 0, Default = CONFIG.Movement.FlySpeed,
	Callback = function(v) CONFIG.Movement.FlySpeed = v end,
})
gbFly:AddDivider()
gbFly:AddButton("대포로 텔레포트", function()
	local ok, err = teleportToCannon()
	if not ok then notifyOut("텔레포트 실패: " .. tostring(err)) end
end)
gbFly:AddButton("착지 블록으로 텔레포트", function()
	local ok, err = teleportToLandedBlock()
	if not ok then notifyOut("텔레포트 실패: " .. tostring(err)) end
end)

-- ----- Info tab -------------------------------------------------------------------------------
local tabInfo = addTab("정보 / ESP")

local gbStats = tabInfo:AddLeftGroupbox("통계 (실시간)")
statusLabels.credits = gbStats:AddLabel("Credits: -")
statusLabels.income = gbStats:AddLabel("Income: -")
statusLabels.mult = gbStats:AddLabel("배율: -")
statusLabels.best = gbStats:AddLabel("최고 거리: -")
statusLabels.total = gbStats:AddLabel("총 거리: -")
statusLabels.launchesS = gbStats:AddLabel("발사 횟수: -")
statusLabels.opened = gbStats:AddLabel("개봉: -")
statusLabels.catalog = gbStats:AddLabel("도감: -")
statusLabels.zone = gbStats:AddLabel("존: -")

local gbEsp = tabInfo:AddRightGroupbox("ESP")
gbEsp:AddToggle("PCL_FlightEsp", {
	Text = "비행 블록 거리 표시", Default = Flags.FlightEsp,
	Callback = function(v)
		Flags.FlightEsp = v
		if not v then destroyEsp() end
		if v and type(Drawing) ~= "table" then notifyOut("이 실행기에 Drawing 없음 — ESP 사용 불가") end
	end,
})
gbEsp:AddColorPicker("PCL_EspColor", {
	Text = "ESP 색", Default = CONFIG.Esp.Color,
	Callback = function(c) CONFIG.Esp.Color = c end,
})

local gbExp = tabInfo:AddRightGroupbox("실험적 (미검증)")
gbExp:AddLabel("아래는 시그니처 미확인. 눌러서 효과를 직접 확인해 줘.", true)
gbExp:AddButton("존 해금 시도 (UnlockZone)", function()
	local st = getState()
	local next = ((st and st.unlockedZone) or 1) + 1
	local before = st and st.unlockedZone
	fire("UnlockZone", next)
	notifyOut(("UnlockZone(%d) 전송 — 해금 전 존=%s. 바뀌는지 확인해 줘(이 인자는 미검증)."):format(next, tostring(before)))
end)

-- ----- Settings tab ---------------------------------------------------------------------------
local tabSet = addTab("설정")
local gbSet = tabSet:AddLeftGroupbox("설정")
gbSet:AddToggle("PCL_AntiAfk", {
	Text = "Anti-AFK (방치 강퇴 방지)", Default = Flags.AntiAfk,
	Callback = function(v) Flags.AntiAfk = v end,
})
gbSet:AddLabel(("메뉴 열기/닫기: %s (또는 화면의 ToggleUI 버튼)"):format(CONFIG.ToggleKey.Name), true)
gbSet:AddDivider()
local unload -- forward
gbSet:AddButton("스크립트 종료 (Unload)", function() unload() end)

local gbAbout = tabSet:AddRightGroupbox("정보")
gbAbout:AddLabel("게임: [🎁 선물] PC 블록을 던지세요! (YEIN STUDIOS)", true)
gbAbout:AddLabel(("리모트 측정 기준 placeVersion %d · 현재 %d"):format(MEASURED_PLACE_VERSION, game.PlaceVersion), true)
gbAbout:AddLabel(("Cannon.pitch = %s"):format(tostring(CANNON_PITCH)), true)

--==================================================================================================
-- 15. STATUS REFRESH
--==================================================================================================

function fmtComma(n)
	n = tonumber(n)
	if not n then return "-" end
	local neg = n < 0
	local s = string.format("%d", math.floor(math.abs(n) + 0.5))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return (neg and "-" or "") .. out
end

local function refreshStatus()
	local st = getState()
	if not st then
		if statusLabels.credits then statusLabels.credits:SetText("Credits: (상태 로딩 중)") end
		return
	end
	local stats = st.stats or {}
	if statusLabels.credits then statusLabels.credits:SetText("Credits: " .. fmtComma(st.credits)) end
	if statusLabels.income then statusLabels.income:SetText("Income: " .. fmtComma(st.income) .. " /s") end
	if statusLabels.mult then statusLabels.mult:SetText(("배율: x%s"):format(tostring(st.creditMult or 1))) end
	if statusLabels.best then statusLabels.best:SetText("최고 거리: " .. fmtComma(stats.bestDistance)) end
	if statusLabels.total then statusLabels.total:SetText("총 거리: " .. fmtComma(stats.totalDistance)) end
	if statusLabels.launchesS then statusLabels.launchesS:SetText("발사 횟수: " .. fmtComma(stats.launches)) end
	if statusLabels.opened then statusLabels.opened:SetText("개봉: " .. fmtComma(stats.opened)) end
	if statusLabels.catalog then
		local total = (GameConfig and GameConfig.CatalogCount) or "?"
		statusLabels.catalog:SetText(("도감: %s / %s"):format(fmtComma(stats.discovered), tostring(total)))
	end
	if statusLabels.zone then
		statusLabels.zone:SetText(("존: %s (스테이션 %s)"):format(tostring(st.unlockedZone), tostring(st.station)))
	end
	-- launch tab status
	if statusLabels.launch then
		statusLabels.launch:SetText(("발사: %s · 마운트 %s · 장전 %s")
			:format(tostring(stats.launches), st.mounted and "O" or "X", tostring(st.loaded ~= "" and st.loaded or "없음")))
	end
	if statusLabels.dist then
		statusLabels.dist:SetText(("최근 최고: %s · 이번 판 최고: %s")
			:format(fmtComma(stats.bestDistance), fmtComma(stats.runBest)))
	end
	-- upgrades read-only
	if upgLabel and GameConfig and type(GameConfig.Upgrades) == "table" then
		local parts = {}
		local levels = st.upgrades or {}
		for _, u in ipairs(GameConfig.Upgrades) do
			if u.id then
				local lvl = tonumber(levels[u.id]) or 0
				local cost = "?"
				if type(GameConfig.UpgradeCost) == "function" then
					local ok, c = pcall(GameConfig.UpgradeCost, u.id, lvl)
					if ok then cost = fmtComma(c) end
				end
				parts[#parts + 1] = ("%s Lv.%d (다음 %s)"):format(u.name or u.id, lvl, cost)
			end
		end
		upgLabel:SetText(table.concat(parts, "\n"))
	end
end

track(task.spawn and task.spawn(function()
	while App.alive do
		pcall(refreshStatus)
		task.wait(0.5)
	end
end))

--==================================================================================================
-- 16. UNLOAD
--==================================================================================================

function unload()
	if not App.alive then return end
	App.alive = false
	-- stop feature flags
	for k in pairs(Flags) do Flags[k] = false end
	-- restore humanoid + fly
	pcall(restoreWalkSpeed)
	pcall(restoreJumpPower)
	pcall(destroyFly)
	pcall(destroyEsp)
	-- disconnect everything
	for _, conn in ipairs(App.connections) do pcall(function() conn:Disconnect() end) end
	App.connections = {}
	-- remove drawings
	for _, d in ipairs(App.drawings) do pcall(function() d:Remove() end) end
	App.drawings = {}
	-- UI teardown
	if uiOwned and Ui and type(Ui.Unload) == "function" then
		pcall(function() Ui:Unload() end)
	else
		-- reused a shared window: remove only our own tabs
		for _, tab in ipairs(myTabs) do
			pcall(function()
				if tab.Button then tab.Button:Destroy() end
				if tab.Page then tab.Page:Destroy() end
				if window.Tabs then
					for i = #window.Tabs, 1, -1 do
						if window.Tabs[i] == tab then table.remove(window.Tabs, i) end
					end
				end
			end)
		end
		if window.Tabs and window.Tabs[1] and window.ShowTab then
			pcall(function() window:ShowTab(window.Tabs[1]) end)
		end
	end
	if genv.PCBlockLauncher == App then genv.PCBlockLauncher = nil end
	notifyOut("종료됨")
end
App.Unload = unload

notifyOut(("준비 완료 · placeVersion %d · Cannon.pitch %s"):format(game.PlaceVersion, tostring(CANNON_PITCH)))
