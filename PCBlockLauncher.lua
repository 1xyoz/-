--[[
	PC Block Launcher Helper
	Client script for the Roblox experience "PC 블록을 던지세요!" (YEIN STUDIOS).
	Tested build: PlaceId 77641286901334, placeVersion 180. Run with an executor.
	UI: the 1xyoz-ui library (Linoria-style), loaded over HttpGet.

	License: MIT. See LICENSE in the repository.

	Provenance (measured on placeVersion 180, nothing guessed):
	  Remotes live in ReplicatedStorage.Remotes and are driven with :FireServer.
	  Confirmed signatures / behaviour:
	    Fire(pitch, 0, power, premiumIdOrNil)  pitch = GameConfig.Cannon.pitch (-24),
	                                           power in [0,1], 1 = max distance.
	    Mount()  -- server-validated against cannon proximity (teleport to StandSpot first)
	    PlayPC() -- only counts while seated on your OcSeat; raises overclock XP
	    Sell(id, count)  SellDuplicates()  Equip(id)  Unequip(id)  EquipBest()
	    BuyBlock(id, count)  BuyCrate(id, n)
	    ClaimDaily()  ClaimAfk()  ClaimGroupReward()  ClaimLikeReward()  CheckGroup()
	    ClaimAchievement(id)  ClaimBubble(id)  RedeemCode(code)
	  Verified live: a launch raises stats.launches/totalDistance/opened and 'loaded'
	  persists (no reload needed); sitting on OcSeat + PlayPC raises ocXp.
	  Not resolved, so left out: UnlockZone / LoadBlock / Pen* (client send-site unknown);
	  upgrades have no purchase remote (shown read-only).
]]

--========================================================================================
-- Config
--========================================================================================

local EXPECTED_PLACE_ID = 77641286901334
local MEASURED_PLACE_VERSION = 180

local CONFIG = {
	UI_URL = "https://raw.githubusercontent.com/1xyoz/1xyoz-ui/main/main.lua",
	ToggleKey = Enum.KeyCode.RightShift,

	Launch = {
		Power = 1.0,          -- [0,1]; 1 = full charge = max distance
		MinGap = 0.3,         -- minimum seconds between fires
		RetryTimeout = 2.0,   -- re-fire if no launch registers within this
		MountTeleport = true, -- teleport to the cannon StandSpot before Mount
		Premium = nil,        -- owned premium block id, or nil for the loaded block
		PitchFallback = -24,  -- used only if GameConfig.Cannon.pitch is unreadable
	},
	Exercise = {
		PlayInterval = 0.09,  -- seconds between PlayPC sends while seated (~11/s)
	},
	Economy = {
		SellInterval = 5,
		AfkInterval = 60,
		EquipInterval = 10,
		ClaimInterval = 30,
	},
	Movement = {
		WalkSpeed = 60,
		JumpPower = 90,
		FlySpeed = 70,
		FlyUp = Enum.KeyCode.Space,
		FlyDown = Enum.KeyCode.LeftControl,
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

local function log(msg)
	print("[PCLauncher] " .. tostring(msg))
end

if game.PlaceId ~= EXPECTED_PLACE_ID then
	log(("Warning: values were measured on PlaceId %d (v%d); current PlaceId is %d, remotes may differ.")
		:format(EXPECTED_PLACE_ID, MEASURED_PLACE_VERSION, game.PlaceId))
end

if type(genv.PCBlockLauncher) == "table" and type(genv.PCBlockLauncher.Unload) == "function" then
	pcall(genv.PCBlockLauncher.Unload)
end

--========================================================================================
-- Resource tracking
--========================================================================================

local App = { connections = {}, drawings = {}, flyParts = {}, alive = true }
genv.PCBlockLauncher = App

local function track(conn)
	if conn then App.connections[#App.connections + 1] = conn end
	return conn
end

--========================================================================================
-- Game modules
--========================================================================================

local Remotes = ReplicatedStorage:FindFirstChild("Remotes")

local function requireChild(parent, name)
	local mod = parent and parent:FindFirstChild(name)
	if mod and mod:IsA("ModuleScript") then
		local ok, result = pcall(require, mod)
		if ok and type(result) == "table" then return result end
	end
	return nil
end

local GameConfig = requireChild(ReplicatedStorage:FindFirstChild("Game"), "GameConfig")

local StateController
do
	local ok, obj = pcall(function()
		return LocalPlayer.PlayerScripts.Client.controllers.StateController
	end)
	if ok then StateController = requireChild(obj.Parent, "StateController") end
end

local function getState()
	if StateController and type(StateController.state) == "table" then
		return StateController.state
	end
	return nil
end

local CANNON_PITCH = CONFIG.Launch.PitchFallback
if GameConfig and type(GameConfig.Cannon) == "table" and tonumber(GameConfig.Cannon.pitch) then
	CANNON_PITCH = tonumber(GameConfig.Cannon.pitch)
end

local function fire(name, ...)
	if not Remotes then return false, "no Remotes folder" end
	local remote = Remotes:FindFirstChild(name)
	if not (remote and remote:IsA("RemoteEvent")) then return false, "missing remote: " .. name end
	local ok, err = pcall(function(...) remote:FireServer(...) end, ...)
	return ok, (not ok) and tostring(err) or nil
end

--========================================================================================
-- Feature flags
--========================================================================================

local Flags = {
	AutoLaunch = false, AutoMount = false, AutoExercise = false,
	AutoSellDupes = false, AutoAfk = false, AutoEquipBest = false,
	AutoClaim = false, AutoClaimAchievements = false,
	WalkSpeed = false, JumpPower = false, Fly = false, InfiniteJump = false,
	FlightEsp = false, AntiAfk = false,
}

local restore = { walk = nil, jumpP = nil, jumpH = nil }

--========================================================================================
-- Character helpers
--========================================================================================

local function getCharacter()
	local char = LocalPlayer.Character
	return (char and char.Parent) and char or nil
end

local function getHumanoid()
	local char = getCharacter()
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	return (hum and hum.Health > 0) and hum or nil
end

local function getRoot()
	local char = getCharacter()
	return char and char:FindFirstChild("HumanoidRootPart") or nil
end

local function finite(v)
	return v == v and math.abs(v.X) < 1e9 and math.abs(v.Y) < 1e9 and math.abs(v.Z) < 1e9
end

--========================================================================================
-- Launch / mount
--========================================================================================

local function doMount() return fire("Mount") end

local function doLaunch()
	local st = getState()
	if st then
		if not st.mounted then return false, "not mounted" end
		if (st.loaded or "") == "" then return false, "no block loaded" end
	end
	local power = math.clamp(tonumber(CONFIG.Launch.Power) or 1, 0, 1)
	return fire("Fire", CANNON_PITCH, 0, power, CONFIG.Launch.Premium)
end

local launch = { clock = 0, awaiting = false, atFire = 0, nextDelay = 0 }

--========================================================================================
-- Teleports (direct CFrame)
--========================================================================================

local function cannonStandCFrame()
	local stations = Workspace:FindFirstChild("CannonStations")
	if not stations then return nil end
	local st = getState()
	local station = stations:FindFirstChild("Station" .. tostring((st and st.station) or 1))
		or stations:FindFirstChildWhichIsA("Model")
	if not station then return nil end
	local spot = station:FindFirstChild("StandSpot", true)
	if spot and spot:IsA("BasePart") then return spot.CFrame + Vector3.new(0, 3, 0) end
	local ok, pivot = pcall(function() return station:GetPivot() end)
	return ok and (pivot + Vector3.new(0, 4, 0)) or nil
end

local function teleportTo(cf)
	if not cf or not finite(cf.Position) then return false, "bad target" end
	local root = getRoot()
	if not root then return false, "no character" end
	root.CFrame = cf
	return true
end

local function teleportToCannon() return teleportTo(cannonStandCFrame()) end

local function teleportToLandedBlock()
	local folder = Workspace:FindFirstChild("LandedBlocks")
	if not folder then return false, "no LandedBlocks" end
	local newest, newestT
	for _, child in ipairs(folder:GetChildren()) do
		local t = tonumber(child:GetAttribute("Landed") or child:GetAttribute("Time")) or 0
		if not newest or t >= newestT then newest, newestT = child, t end
	end
	if not newest then return false, "no landed block" end
	local ok, pivot = pcall(function() return newest:GetPivot() end)
	return ok and teleportTo(pivot + Vector3.new(0, 4, 0)) or false, "no pivot"
end

--========================================================================================
-- Auto-exercise (sit on OcSeat + PlayPC; auto-claim muscle bubbles)
--========================================================================================

local ocSeatCache
local function findOcSeat()
	if ocSeatCache and ocSeatCache.Parent and ocSeatCache:GetAttribute("OwnerId") == LocalPlayer.UserId then
		return ocSeatCache
	end
	ocSeatCache = nil
	local plots = Workspace:FindFirstChild("Plots")
	local root = plots or Workspace
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("Seat") and d.Name == "OcSeat" and d:GetAttribute("OwnerId") == LocalPlayer.UserId then
			ocSeatCache = d
			return d
		end
	end
	return nil
end

local function sitOnOcSeat()
	local hum = getHumanoid()
	local seat = findOcSeat()
	if not (hum and seat) then return false end
	if hum.SeatPart == seat then return true end
	pcall(function() seat:Sit(hum) end)
	return hum.SeatPart == seat
end

local function standUp()
	local hum = getHumanoid()
	if hum then pcall(function() hum.Sit = false end) end
end

-- auto-claim muscle bubbles whenever the server sends one (payload carries .id)
do
	local mb = Remotes and Remotes:FindFirstChild("MuscleBubble")
	if mb and mb:IsA("RemoteEvent") then
		track(mb.OnClientEvent:Connect(function(data)
			if Flags.AutoExercise and type(data) == "table" and data.id then
				fire("ClaimBubble", data.id)
			end
		end))
	end
end

--========================================================================================
-- Economy / rewards
--========================================================================================

local function claimFreeRewards()
	fire("ClaimDaily"); fire("ClaimAfk"); fire("ClaimGroupReward"); fire("ClaimLikeReward")
end

local function claimReadyAchievements()
	if not (GameConfig and type(GameConfig.Achievements) == "table") then return 0 end
	local st = getState()
	local stats = st and st.stats
	local claimed = (st and type(st.achievements) == "table") and st.achievements or {}
	local n = 0
	for _, a in ipairs(GameConfig.Achievements) do
		if a.id and not claimed[a.id] then
			local have = stats and a.stat and tonumber(stats[a.stat])
			if have and a.goal and have >= a.goal then
				fire("ClaimAchievement", a.id)
				n += 1
			end
		end
	end
	return n
end

--========================================================================================
-- Movement
--========================================================================================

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
	if hum.UseJumpPower then
		if restore.jumpP == nil then restore.jumpP = hum.JumpPower end
		hum.JumpPower = CONFIG.Movement.JumpPower
	else
		if restore.jumpH == nil then restore.jumpH = hum.JumpHeight end
		local g = Workspace.Gravity
		if g and g > 0 then hum.JumpHeight = (CONFIG.Movement.JumpPower ^ 2) / (2 * g) end
	end
end

local function restoreJumpPower()
	local hum = getHumanoid()
	if hum then
		if restore.jumpP ~= nil then hum.JumpPower = restore.jumpP end
		if restore.jumpH ~= nil then hum.JumpHeight = restore.jumpH end
	end
	restore.jumpP, restore.jumpH = nil, nil
end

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
	bv.Name = "PCL_FlyVel"; bv.MaxForce = Vector3.one * 1e6; bv.P = 2000; bv.Velocity = Vector3.zero
	bv.Parent = root
	local bg = Instance.new("BodyGyro")
	bg.Name = "PCL_FlyGyro"; bg.MaxTorque = Vector3.one * 1e6; bg.P = 8000; bg.CFrame = root.CFrame
	bg.Parent = root
	App.flyParts = { bv, bg }
end

local function updateFly()
	local root = getRoot()
	if not root then destroyFly(); return end
	local bv, bg = App.flyParts[1], App.flyParts[2]
	if not (bv and bg and bv.Parent == root) then startFly(); return end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local look, right = cam.CFrame.LookVector, cam.CFrame.RightVector
	local dir = Vector3.zero
	local K = UserInputService
	if K:IsKeyDown(Enum.KeyCode.W) then dir += look end
	if K:IsKeyDown(Enum.KeyCode.S) then dir -= look end
	if K:IsKeyDown(Enum.KeyCode.D) then dir += right end
	if K:IsKeyDown(Enum.KeyCode.A) then dir -= right end
	if K:IsKeyDown(CONFIG.Movement.FlyUp) then dir += Vector3.yAxis end
	if K:IsKeyDown(CONFIG.Movement.FlyDown) then dir -= Vector3.yAxis end
	if dir.Magnitude > 0 then dir = dir.Unit * CONFIG.Movement.FlySpeed end
	if finite(dir) then bv.Velocity = dir; bg.CFrame = cam.CFrame end
end

--========================================================================================
-- Flight ESP
--========================================================================================

local espText
local function destroyEsp()
	if espText then pcall(function() espText:Remove() end); espText = nil end
end

local function ensureEsp()
	if espText then return espText end
	if type(Drawing) ~= "table" then return nil end
	local ok, d = pcall(function() return Drawing.new("Text") end)
	if not ok or not d then return nil end
	d.Size = CONFIG.Esp.TextSize; d.Center = true; d.Outline = true
	d.Color = CONFIG.Esp.Color; d.Visible = false
	espText = d
	App.drawings[#App.drawings + 1] = d
	return d
end

local function findFlyingBlock()
	local lf = Workspace:FindFirstChild("LocalFlight")
	if lf and lf:IsA("BasePart") then return lf end
	local proj = Workspace:FindFirstChild("Projectiles")
	if not proj then return nil end
	local best, bestY
	for _, c in ipairs(proj:GetDescendants()) do
		if c:IsA("BasePart") and (not best or c.Position.Y > bestY) then best, bestY = c, c.Position.Y end
	end
	return best
end

local function updateEsp()
	local d = ensureEsp()
	local cam = Workspace.CurrentCamera
	local block = d and cam and findFlyingBlock()
	if not block then if d then d.Visible = false end return end
	local pos = block.Position
	local cannon = cannonStandCFrame()
	local screen, onScreen = cam:WorldToViewportPoint(pos)
	if not onScreen or screen.Z <= 0 then d.Visible = false; return end
	d.Position = Vector2.new(screen.X, screen.Y)
	d.Text = string.format("%d studs", math.floor((cannon and (pos - cannon.Position).Magnitude or 0) + 0.5))
	d.Color = CONFIG.Esp.Color
	d.Visible = true
end

--========================================================================================
-- Anti-AFK
--========================================================================================

do
	local ok, vu = pcall(function() return game:GetService("VirtualUser") end)
	if ok and vu then
		track(LocalPlayer.Idled:Connect(function()
			if not Flags.AntiAfk then return end
			pcall(function() vu:CaptureController(); vu:ClickButton2(Vector2.new()) end)
		end))
	end
end

--========================================================================================
-- Main loop
--========================================================================================

local timers = { mount = 0, pc = 0, sit = 0, sell = 0, afk = 0, equip = 0, claim = 0 }

track(RunService.Heartbeat:Connect(function(dt)
	if not App.alive then return end

	if Flags.WalkSpeed then applyWalkSpeed() end
	if Flags.JumpPower then applyJumpPower() end
	if Flags.Fly then updateFly() end
	if Flags.FlightEsp then updateEsp() elseif espText and espText.Visible then espText.Visible = false end

	if Flags.AutoMount then
		local st = getState()
		if st and st.mounted == false then
			timers.mount += dt
			if timers.mount >= 0.75 then
				timers.mount = 0
				if CONFIG.Launch.MountTeleport then pcall(teleportToCannon) end
				doMount()
			end
		else
			timers.mount = 0
		end
	end

	if Flags.AutoLaunch then
		local st = getState()
		if st and st.mounted == false then
			launch.awaiting = false
			timers.mount += dt
			if timers.mount >= 0.75 then
				timers.mount = 0
				if CONFIG.Launch.MountTeleport then pcall(teleportToCannon) end
				doMount()
			end
		else
			local cur = (st and st.stats and tonumber(st.stats.launches)) or 0
			launch.clock += dt
			if launch.awaiting then
				if cur > launch.atFire then
					launch.awaiting = false; launch.clock = 0; launch.nextDelay = CONFIG.Launch.MinGap
				elseif launch.clock >= (tonumber(CONFIG.Launch.RetryTimeout) or 2.0) then
					launch.awaiting = false; launch.clock = 0; launch.nextDelay = 0
				end
			elseif launch.clock >= math.max(CONFIG.Launch.MinGap, launch.nextDelay or 0) then
				local ok = doLaunch()
				launch.clock = 0
				if ok then launch.awaiting = true; launch.atFire = cur; launch.nextDelay = 0
				else launch.nextDelay = 0.4 end
			end
		end
	else
		launch.awaiting = false
	end

	if Flags.AutoExercise then
		timers.sit += dt
		if timers.sit >= 1 then timers.sit = 0; sitOnOcSeat() end
		local hum = getHumanoid()
		if hum and hum.Sit then
			timers.pc += dt
			if timers.pc >= CONFIG.Exercise.PlayInterval then timers.pc = 0; fire("PlayPC") end
		end
	end

	if Flags.AutoSellDupes then
		timers.sell += dt
		if timers.sell >= CONFIG.Economy.SellInterval then timers.sell = 0; fire("SellDuplicates") end
	end
	if Flags.AutoAfk then
		timers.afk += dt
		if timers.afk >= CONFIG.Economy.AfkInterval then timers.afk = 0; fire("ClaimAfk") end
	end
	if Flags.AutoEquipBest then
		timers.equip += dt
		if timers.equip >= CONFIG.Economy.EquipInterval then timers.equip = 0; fire("EquipBest") end
	end
	if Flags.AutoClaim or Flags.AutoClaimAchievements then
		timers.claim += dt
		if timers.claim >= CONFIG.Economy.ClaimInterval then
			timers.claim = 0
			if Flags.AutoClaim then claimFreeRewards() end
			if Flags.AutoClaimAchievements then claimReadyAchievements() end
		end
	end
end))

track(UserInputService.JumpRequest:Connect(function()
	if not Flags.InfiniteJump then return end
	local hum = getHumanoid()
	if hum then pcall(function() hum:ChangeState(Enum.HumanoidStateType.Jumping) end) end
end))

track(LocalPlayer.CharacterAdded:Connect(function()
	task.wait(0.4)
	restore.walk, restore.jumpP, restore.jumpH = nil, nil, nil
	if Flags.Fly then startFly() end
end))

--========================================================================================
-- UI library
--========================================================================================

local function loadUiLibrary()
	local existing = genv.OneXyozUILibrary
	if type(existing) == "table" and not existing._dead and existing.CreateWindow and existing.Window then
		return existing, false
	end
	log("loading UI: " .. CONFIG.UI_URL)
	local okGet, src = pcall(function() return game:HttpGet(CONFIG.UI_URL) end)
	if not okGet or type(src) ~= "string" then return nil, "HttpGet failed: " .. tostring(src) end
	if type(loadstring) ~= "function" then return nil, "no loadstring" end
	local chunk, err = loadstring(src)
	if not chunk then
		local at = string.find(src, "\nreturn Library", 1, true)
		if at then chunk = loadstring(string.sub(src, 1, at + 14)) end
	end
	if not chunk then return nil, "compile failed: " .. tostring(err) end
	local okRun, lib = pcall(chunk)
	if not okRun or type(lib) ~= "table" or type(lib.CreateWindow) ~= "function" then
		return nil, "run failed: " .. tostring(lib)
	end
	return lib, true
end

local Ui, uiOwned = loadUiLibrary()
if not Ui then
	App.alive = false
	error("[PCLauncher] UI load failed: " .. tostring(uiOwned))
end
pcall(function() Ui.ToggleKeybind = CONFIG.ToggleKey end)

local window = Ui:CreateWindow()
pcall(function() window:SetWindowTitle("PC Block Launcher") end)

--========================================================================================
-- Menu
--========================================================================================

local myTabs = {}
local function addTab(name)
	local tab = window:AddTab(name)
	myTabs[#myTabs + 1] = tab
	return tab
end

local statusLabels = {}

-- mutual exclusion: launching needs the cannon, exercising needs the seat
local toggleLaunch, toggleMount, toggleExercise

-- Launch tab -----------------------------------------------------------------------------
local tabLaunch = addTab("Launch")
tabLaunch:ShowTab()

do
	local tabs = window.Tabs
	if tabs then
		for i = #tabs, 1, -1 do
			if tabs[i].Name == "main" then
				local t = tabs[i]
				pcall(function()
					if t.Button then t.Button:Destroy() end
					if t.Page then t.Page:Destroy() end
				end)
				table.remove(tabs, i)
			end
		end
	end
end

local gbAuto = tabLaunch:AddLeftGroupbox("Auto Launch")
toggleMount = gbAuto:AddToggle("PCL_AutoMount", {
	Text = "Auto mount (stay on the cannon)", Default = Flags.AutoMount,
	Callback = function(v)
		Flags.AutoMount = v
		if v then
			Flags.AutoExercise = false
			if toggleExercise then toggleExercise:SetValue(false) end
			if CONFIG.Launch.MountTeleport then pcall(teleportToCannon) end
			doMount()
		end
	end,
})
toggleLaunch = gbAuto:AddToggle("PCL_AutoLaunch", {
	Text = "Auto launch", Default = Flags.AutoLaunch,
	Callback = function(v)
		Flags.AutoLaunch = v
		launch.clock = 0
		if v then
			Flags.AutoExercise = false
			if toggleExercise then toggleExercise:SetValue(false) end
		end
	end,
})
gbAuto:AddSlider("PCL_Power", {
	Text = "Launch power", Min = 0.1, Max = 1, Rounding = 2, Default = CONFIG.Launch.Power,
	Callback = function(v) CONFIG.Launch.Power = v end,
})
gbAuto:AddSlider("PCL_MinGap", {
	Text = "Min fire gap", Min = 0.2, Max = 2, Rounding = 2, Suffix = "s", Default = CONFIG.Launch.MinGap,
	Callback = function(v) CONFIG.Launch.MinGap = v end,
})
gbAuto:AddSlider("PCL_Retry", {
	Text = "Retry timeout (no launch)", Min = 0.5, Max = 5, Rounding = 1, Suffix = "s", Default = CONFIG.Launch.RetryTimeout,
	Callback = function(v) CONFIG.Launch.RetryTimeout = v end,
})
gbAuto:AddToggle("PCL_MountTp", {
	Text = "Teleport to cannon on mount", Default = CONFIG.Launch.MountTeleport,
	Callback = function(v) CONFIG.Launch.MountTeleport = v end,
})
gbAuto:AddDivider()
gbAuto:AddButton("Launch once", function()
	local ok, err = doLaunch()
	if not ok then log("launch: " .. tostring(err)) end
end)
gbAuto:AddButton("Mount", function() doMount() end)

local gbExercise = tabLaunch:AddLeftGroupbox("Auto Exercise")
toggleExercise = gbExercise:AddToggle("PCL_AutoExercise", {
	Text = "Sit & auto-exercise (PlayPC + muscle)", Default = Flags.AutoExercise,
	Callback = function(v)
		Flags.AutoExercise = v
		timers.sit = 1
		if v then
			Flags.AutoLaunch, Flags.AutoMount = false, false
			if toggleLaunch then toggleLaunch:SetValue(false) end
			if toggleMount then toggleMount:SetValue(false) end
			sitOnOcSeat()
		else
			standUp()
		end
	end,
})
gbExercise:AddButton("Stand up", function() Flags.AutoExercise = false; standUp() end)

local gbPremium = tabLaunch:AddRightGroupbox("Premium block")
local PREMIUM_NONE = "(normal block)"
local premiumDrop
local function premiumValues()
	local vals = { PREMIUM_NONE }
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
	Text = "Block to launch", Values = premiumValues(), Default = PREMIUM_NONE,
	Callback = function(v)
		CONFIG.Launch.Premium = (not v or v == PREMIUM_NONE) and nil or tostring(v):match("%[([%w_]+)%]$")
	end,
})
gbPremium:AddButton("Refresh owned list", function()
	premiumDrop:SetValues(premiumValues())
	premiumDrop:SetValue(PREMIUM_NONE)
	CONFIG.Launch.Premium = nil
end)

local gbLStat = tabLaunch:AddRightGroupbox("Status")
statusLabels.launch = gbLStat:AddLabel("launch: -")
statusLabels.dist = gbLStat:AddLabel("distance: -")

-- Economy tab ----------------------------------------------------------------------------
local tabEco = addTab("Economy")

local gbEco = tabEco:AddLeftGroupbox("Auto economy")
gbEco:AddToggle("PCL_AutoSell", {
	Text = "Auto sell duplicates", Default = Flags.AutoSellDupes,
	Callback = function(v) Flags.AutoSellDupes = v end,
})
gbEco:AddToggle("PCL_AutoAfk", {
	Text = "Auto claim AFK", Default = Flags.AutoAfk,
	Callback = function(v) Flags.AutoAfk = v end,
})
gbEco:AddToggle("PCL_AutoEquip", {
	Text = "Auto equip best parts", Default = Flags.AutoEquipBest,
	Callback = function(v) Flags.AutoEquipBest = v end,
})
gbEco:AddDivider()
gbEco:AddButton("Sell duplicates", function() fire("SellDuplicates") end)
gbEco:AddButton("Equip best", function() fire("EquipBest") end)

local gbRew = tabEco:AddRightGroupbox("Rewards")
gbRew:AddToggle("PCL_AutoClaim", {
	Text = "Auto free rewards (daily/afk/group/like)", Default = Flags.AutoClaim,
	Callback = function(v) Flags.AutoClaim = v end,
})
gbRew:AddToggle("PCL_AutoAch", {
	Text = "Auto claim achievements", Default = Flags.AutoClaimAchievements,
	Callback = function(v) Flags.AutoClaimAchievements = v end,
})
gbRew:AddDivider()
gbRew:AddButton("Claim free rewards", function() claimFreeRewards() end)
gbRew:AddButton("Claim ready achievements", function() log("achievements claimed: " .. claimReadyAchievements()) end)
gbRew:AddButton("Check group", function() fire("CheckGroup") end)

local gbCode = tabEco:AddRightGroupbox("Code")
local codeBox = gbCode:AddInput("PCL_Code", { Text = "Redeem code", Placeholder = "code" })
gbCode:AddButton("Redeem", function()
	local code = (codeBox.Value or ""):gsub("%s", "")
	if #code == 0 then log("empty code"); return end
	local ok, err = fire("RedeemCode", code)
	log(ok and ("redeem: " .. code) or ("redeem failed: " .. tostring(err)))
end)

-- Shop tab -------------------------------------------------------------------------------
local tabShop = addTab("Shop")

local gbBlock = tabShop:AddLeftGroupbox("Buy block (credits)")
local blockValues, blockIndex = {}, {}
if GameConfig and type(GameConfig.Blocks) == "table" then
	for _, b in ipairs(GameConfig.Blocks) do
		if b.id then
			local lbl = (b.name or b.id) .. "  (" .. tostring(b.price or "?") .. ")  [" .. b.id .. "]"
			blockValues[#blockValues + 1] = lbl
			blockIndex[lbl] = b.id
		end
	end
end
local blockDrop = gbBlock:AddDropdown("PCL_BlockBuy", {
	Text = "Block", Values = (#blockValues > 0 and blockValues or { "(none)" }), Default = blockValues[1],
})
local function buyBlock(n)
	local id = blockIndex[blockDrop.Value]
	if not id then log("no block selected"); return end
	local ok, err = fire("BuyBlock", id, n)
	log(ok and ("BuyBlock " .. id .. " x" .. n) or ("buy failed: " .. tostring(err)))
end
gbBlock:AddButton("Buy x1", function() buyBlock(1) end)
gbBlock:AddButton("Buy x10", function() buyBlock(10) end)

local gbCrate = tabShop:AddRightGroupbox("Crate")
local crateValues, crateIndex = {}, {}
if GameConfig and type(GameConfig.Crates) == "table" then
	for _, c in ipairs(GameConfig.Crates) do
		if c.id then
			local lbl = (c.name or c.id) .. "  [" .. c.id .. "]"
			crateValues[#crateValues + 1] = lbl
			crateIndex[lbl] = c.id
		end
	end
end
local crateDrop = gbCrate:AddDropdown("PCL_Crate", {
	Text = "Crate", Values = (#crateValues > 0 and crateValues or { "(none)" }), Default = crateValues[1],
})
gbCrate:AddButton("Buy crate", function()
	local id = crateIndex[crateDrop.Value]
	if not id then log("no crate selected"); return end
	local ok, err = fire("BuyCrate", id, 1)
	log(ok and ("BuyCrate " .. id) or ("failed: " .. tostring(err)))
end)

local gbUpg = tabShop:AddRightGroupbox("Upgrades (read-only)")
local upgLabel = gbUpg:AddLabel("...", true)

-- Movement tab ---------------------------------------------------------------------------
local tabMove = addTab("Movement")

local gbMove = tabMove:AddLeftGroupbox("Speed / jump")
gbMove:AddToggle("PCL_Walk", {
	Text = "Walk speed", Default = Flags.WalkSpeed,
	Callback = function(v) Flags.WalkSpeed = v; if not v then restoreWalkSpeed() end end,
})
gbMove:AddSlider("PCL_WalkVal", {
	Text = "Walk speed value", Min = 16, Max = 400, Rounding = 0, Default = CONFIG.Movement.WalkSpeed,
	Callback = function(v) CONFIG.Movement.WalkSpeed = v end,
})
gbMove:AddDivider()
gbMove:AddToggle("PCL_Jump", {
	Text = "Jump power", Default = Flags.JumpPower,
	Callback = function(v) Flags.JumpPower = v; if not v then restoreJumpPower() end end,
})
gbMove:AddSlider("PCL_JumpVal", {
	Text = "Jump power value", Min = 50, Max = 500, Rounding = 0, Default = CONFIG.Movement.JumpPower,
	Callback = function(v) CONFIG.Movement.JumpPower = v end,
})
gbMove:AddToggle("PCL_InfJump", {
	Text = "Infinite jump", Default = Flags.InfiniteJump,
	Callback = function(v) Flags.InfiniteJump = v end,
})

local gbFly = tabMove:AddRightGroupbox("Fly / teleport")
gbFly:AddToggle("PCL_Fly", {
	Text = "Fly (camera dir, Space/Ctrl up/down)", Default = Flags.Fly,
	Callback = function(v) Flags.Fly = v; if v then startFly() else destroyFly() end end,
})
gbFly:AddSlider("PCL_FlyVal", {
	Text = "Fly speed", Min = 10, Max = 300, Rounding = 0, Default = CONFIG.Movement.FlySpeed,
	Callback = function(v) CONFIG.Movement.FlySpeed = v end,
})
gbFly:AddDivider()
gbFly:AddButton("Teleport to cannon", function()
	local ok, err = teleportToCannon(); if not ok then log("tp: " .. tostring(err)) end
end)
gbFly:AddButton("Teleport to landed block", function()
	local ok, err = teleportToLandedBlock(); if not ok then log("tp: " .. tostring(err)) end
end)

-- Info tab -------------------------------------------------------------------------------
local tabInfo = addTab("Info")

local gbStats = tabInfo:AddLeftGroupbox("Live stats")
statusLabels.credits = gbStats:AddLabel("Credits: -")
statusLabels.income = gbStats:AddLabel("Income: -")
statusLabels.mult = gbStats:AddLabel("Multiplier: -")
statusLabels.best = gbStats:AddLabel("Best distance: -")
statusLabels.total = gbStats:AddLabel("Total distance: -")
statusLabels.launchesS = gbStats:AddLabel("Launches: -")
statusLabels.opened = gbStats:AddLabel("Opened: -")
statusLabels.catalog = gbStats:AddLabel("Catalog: -")
statusLabels.ocxp = gbStats:AddLabel("Overclock XP: -")
statusLabels.zone = gbStats:AddLabel("Zone: -")

local gbEsp = tabInfo:AddRightGroupbox("ESP")
gbEsp:AddToggle("PCL_FlightEsp", {
	Text = "Flight distance ESP", Default = Flags.FlightEsp,
	Callback = function(v)
		Flags.FlightEsp = v
		if not v then destroyEsp() end
		if v and type(Drawing) ~= "table" then log("executor has no Drawing; ESP unavailable") end
	end,
})
gbEsp:AddColorPicker("PCL_EspColor", {
	Text = "ESP color", Default = CONFIG.Esp.Color,
	Callback = function(c) CONFIG.Esp.Color = c end,
})

-- Settings tab ---------------------------------------------------------------------------
local tabSet = addTab("Settings")
local gbSet = tabSet:AddLeftGroupbox("Settings")
gbSet:AddToggle("PCL_AntiAfk", {
	Text = "Anti-AFK", Default = Flags.AntiAfk,
	Callback = function(v) Flags.AntiAfk = v end,
})
gbSet:AddDivider()
local unload
gbSet:AddButton("Unload script", function() unload() end)

--========================================================================================
-- Status refresh
--========================================================================================

local function comma(n)
	n = tonumber(n)
	if not n then return "-" end
	local neg = n < 0
	local s = string.format("%d", math.floor(math.abs(n) + 0.5))
	s = s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return (neg and "-" or "") .. s
end

local function refreshStatus()
	local st = getState()
	if not st then
		if statusLabels.credits then statusLabels.credits:SetText("Credits: (loading)") end
		return
	end
	local stats = st.stats or {}
	statusLabels.credits:SetText("Credits: " .. comma(st.credits))
	statusLabels.income:SetText("Income: " .. comma(st.income) .. " /s")
	statusLabels.mult:SetText(("Multiplier: x%s"):format(tostring(st.creditMult or 1)))
	statusLabels.best:SetText("Best distance: " .. comma(stats.bestDistance))
	statusLabels.total:SetText("Total distance: " .. comma(stats.totalDistance))
	statusLabels.launchesS:SetText("Launches: " .. comma(stats.launches))
	statusLabels.opened:SetText("Opened: " .. comma(stats.opened))
	statusLabels.catalog:SetText(("Catalog: %s / %s"):format(comma(stats.discovered), tostring((GameConfig and GameConfig.CatalogCount) or "?")))
	statusLabels.ocxp:SetText(("Overclock XP: %s  (x%s muscle)"):format(comma(st.ocXp), tostring(st.muscleMult or 1)))
	statusLabels.zone:SetText(("Zone: %s  (station %s)"):format(tostring(st.unlockedZone), tostring(st.station)))
	statusLabels.launch:SetText(("launch: %s  mount %s  loaded %s")
		:format(tostring(stats.launches), st.mounted and "O" or "X", tostring(st.loaded ~= "" and st.loaded or "none")))
	statusLabels.dist:SetText(("best %s  run %s"):format(comma(stats.bestDistance), comma(stats.runBest)))
	if upgLabel and GameConfig and type(GameConfig.Upgrades) == "table" then
		local parts, levels = {}, st.upgrades or {}
		for _, u in ipairs(GameConfig.Upgrades) do
			if u.id then
				local lvl = tonumber(levels[u.id]) or 0
				local cost = "?"
				if type(GameConfig.UpgradeCost) == "function" then
					local ok, c = pcall(GameConfig.UpgradeCost, u.id, lvl)
					if ok then cost = comma(c) end
				end
				parts[#parts + 1] = ("%s Lv.%d (next %s)"):format(u.name or u.id, lvl, cost)
			end
		end
		upgLabel:SetText(table.concat(parts, "\n"))
	end
end

task.spawn(function()
	while App.alive do
		pcall(refreshStatus)
		task.wait(0.5)
	end
end)

--========================================================================================
-- Unload
--========================================================================================

function unload()
	if not App.alive then return end
	App.alive = false
	for k in pairs(Flags) do Flags[k] = false end
	pcall(restoreWalkSpeed)
	pcall(restoreJumpPower)
	pcall(destroyFly)
	pcall(destroyEsp)
	pcall(standUp)
	for _, conn in ipairs(App.connections) do pcall(function() conn:Disconnect() end) end
	App.connections = {}
	for _, d in ipairs(App.drawings) do pcall(function() d:Remove() end) end
	App.drawings = {}
	if uiOwned and Ui and type(Ui.Unload) == "function" then
		pcall(function() Ui:Unload() end)
	else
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
		if window.Tabs and window.Tabs[1] then pcall(function() window:ShowTab(window.Tabs[1]) end) end
	end
	if genv.PCBlockLauncher == App then genv.PCBlockLauncher = nil end
	log("unloaded")
end
App.Unload = unload

log(("ready · v%d · pitch %s"):format(game.PlaceVersion, tostring(CANNON_PITCH)))
