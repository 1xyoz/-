-- Weak Legacy 2 (약한 유산 2) level-based auto farm, menu on 1xyoz-ui v2.
-- Measured on PlaceId 18337464872, placeVersion 1688 (Delta, 2026-12-04):
--   quest givers: Workspace.TalkNPC.<name>.Info.Type == "QuestGiver"; their quest data comes from
--     require(ReplicatedStorage.Modules.Items).GetItemInfo(npcName, key) with keys NeedLVL / Target /
--     TargetName / NeedKill / Reward / QuestName / QuestNameServer (read at runtime, not hardcoded).
--   take quest: ReplicatedStorage.Events.QuestTake:FireServer(npcName, NeedKill, Reward, TargetName, QuestName)
--     (same argument order as Modules.DialogueController); quit: Events.QuestQuit:FireServer().
--   attack: ReplicatedStorage.Remotes.Attack:FireServer("M1", toolName, false) (Character.<tool>.M1s);
--     damage on a Weak Demon confirmed in-game (50 -> 13 HP in 6 s).
--   mobs: Workspace.CharactersAndNPCs.<model> with Humanoid and StringValue NPCName ("Weak Demon_{guid}").
--   player state: Player.Data.Levels / Exp / ExpNeed, Player.Quest.QuestName / Kills / Max.
-- NOT verified: whether QuestTake needs you near the NPC (the script goes there first), which value
-- Quest.QuestName takes for a taken quest (matched against both QuestName and QuestNameServer), and how
-- the server credits kills. Movement speed and attack interval are uncalibrated.

local CONFIG = {
	MoveMode = "TP",        -- "TP": instant CFrame set; "비행": fly at MoveSpeed (user saw rubber-banding with flying)
	MoveSpeed = 140,        -- studs/s in 비행 mode (uncalibrated against server checks)
	AttackInterval = 0.25,  -- s between M1 requests (the 6 s test used 0.25)
	BehindDistance = 3,     -- studs behind the mob's HumanoidRootPart
	Height = 0,             -- studs above the mob's HumanoidRootPart
	QuestTakeTimeout = 4,   -- s to wait for Quest.QuestName to change after QuestTake
	QuestTakeRetries = 3,
	StreamWait = 4,         -- s to wait for a mob's parts after RequestStreamAroundAsync
	ArriveDistance = 2,
	NoWeaponRespawn = 3,    -- s without any M1 tool before respawning (the server re-gives Combat on spawn)
}

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local LocalPlayer = Players.LocalPlayer
local genv = (type(getgenv) == "function" and getgenv()) or _G

if type(genv.WL2AutoFarmUnload) == "function" then
	pcall(genv.WL2AutoFarmUnload)
end

local function notify(text)
	print("[WL2AutoFarm] " .. text)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", { Title = "WL2 Auto Farm", Text = text, Duration = 5 })
	end)
end

----------------------------------------------------------------------------------------------------
-- Game references (validated before use)
----------------------------------------------------------------------------------------------------

local EXPECTED_PLACE = 18337464872
if game.PlaceId ~= EXPECTED_PLACE then
	notify("다른 플레이스(" .. game.PlaceId .. ")에서 실행됨. 18337464872 기준으로 만든 스크립트라 동작 보장 안 됨.")
end

local Remotes = ReplicatedStorage:WaitForChild("Remotes", 10)
local Events = ReplicatedStorage:WaitForChild("Events", 10)
local AttackRemote = Remotes and Remotes:FindFirstChild("Attack")
local QuestTakeRemote = Events and Events:FindFirstChild("QuestTake")
local QuestQuitRemote = Events and Events:FindFirstChild("QuestQuit")
local ItemsModule = ReplicatedStorage:FindFirstChild("Modules") and ReplicatedStorage.Modules:FindFirstChild("Items")
local TalkNPC = workspace:FindFirstChild("TalkNPC")
local MobFolder = workspace:FindFirstChild("CharactersAndNPCs")
local QuestMarkers = workspace:FindFirstChild("QuestTarget")

local missing = {}
if not (AttackRemote and AttackRemote:IsA("RemoteEvent")) then missing[#missing + 1] = "Remotes.Attack" end
if not (QuestTakeRemote and QuestTakeRemote:IsA("RemoteEvent")) then missing[#missing + 1] = "Events.QuestTake" end
if not ItemsModule then missing[#missing + 1] = "Modules.Items" end
if not TalkNPC then missing[#missing + 1] = "Workspace.TalkNPC" end
if not MobFolder then missing[#missing + 1] = "Workspace.CharactersAndNPCs" end
if #missing > 0 then
	notify("게임 구조가 바뀜, 없음: " .. table.concat(missing, ", "))
	error("[WL2AutoFarm] missing: " .. table.concat(missing, ", "))
end

local okItems, Items = pcall(require, ItemsModule)
if not okItems or type(Items) ~= "table" or type(Items.GetItemInfo) ~= "function" then
	error("[WL2AutoFarm] Modules.Items has no GetItemInfo: " .. tostring(Items))
end

local function playerValue(folderName, valueName)
	local folder = LocalPlayer:FindFirstChild(folderName)
	local v = folder and folder:FindFirstChild(valueName)
	if v and v:IsA("ValueBase") then return v.Value end
	return nil
end

----------------------------------------------------------------------------------------------------
-- Quest table (built from the game's own data)
----------------------------------------------------------------------------------------------------

local Quests = {}      -- sorted by NeedLVL ascending
local QuestByName = {} -- QuestName / QuestNameServer -> quest

local function info(npcName, key)
	local ok, v = pcall(Items.GetItemInfo, npcName, key)
	if ok then return v end
	return nil
end

local function buildQuests()
	table.clear(Quests)
	table.clear(QuestByName)
	for _, npc in ipairs(TalkNPC:GetChildren()) do
		local infoFolder = npc:FindFirstChild("Info")
		local kind = infoFolder and infoFolder:FindFirstChild("Type")
		if kind and kind:IsA("StringValue") and kind.Value == "QuestGiver" then
			local need = tonumber(info(npc.Name, "NeedLVL"))
			local target = info(npc.Name, "Target")
			if need and type(target) == "string" and target ~= "" then
				local q = {
					Npc = npc.Name,
					NeedLVL = need,
					Target = target,
					TargetName = info(npc.Name, "TargetName"),
					NeedKill = info(npc.Name, "NeedKill"),
					Reward = info(npc.Name, "Reward"),
					QuestName = info(npc.Name, "QuestName"),
					QuestNameServer = info(npc.Name, "QuestNameServer"),
				}
				q.Boss = tonumber(q.NeedKill) == 1
				q.Label = string.format("Lv %d  %s", need, target)
				Quests[#Quests + 1] = q
				if type(q.QuestName) == "string" then QuestByName[q.QuestName] = q end
				if type(q.QuestNameServer) == "string" then QuestByName[q.QuestNameServer] = q end
			end
		end
	end
	table.sort(Quests, function(a, b) return a.NeedLVL < b.NeedLVL end)
end
buildQuests()
if #Quests == 0 then
	error("[WL2AutoFarm] no quest givers found in Workspace.TalkNPC")
end

-- Mob model names a quest target may use. "Weak Demons" -> "Weak Demon"; a boss target like "Tanjiro"
-- whose model is "Tanjiro (Water)" falls back to "<target> (" models that are not another quest's target.
local function isOtherQuestTarget(name)
	for _, q in ipairs(Quests) do
		if q.Target == name then return true end
	end
	return false
end

local function mobBaseName(model)
	local tag = model:FindFirstChild("NPCName")
	if tag and tag:IsA("StringValue") then
		return (string.match(tag.Value, "^(.-)_{") or tag.Value)
	end
	return nil
end

local function matchesTarget(model, target)
	local base = mobBaseName(model)
	if not base then return false end
	if base == target or model.Name == target then return true end
	local singular = string.gsub(target, "Demons", "Demon")
	if base == singular or model.Name == singular then return true end
	if string.sub(base, 1, #target + 2) == target .. " (" and not isOtherQuestTarget(base) then return true end
	return false
end

local function markerFor(target)
	if not QuestMarkers then return nil end
	local key = string.gsub(string.gsub(target, "Demons", "Demon"), "%s", "")
	local part = QuestMarkers:FindFirstChild(key)
	if part and part:IsA("BasePart") then return part.Position end
	return nil
end

----------------------------------------------------------------------------------------------------
-- State
----------------------------------------------------------------------------------------------------

local State = {
	Enabled = false,
	Mode = "전체 (보스 포함)",
	Manual = "자동 (레벨)",
	QuitOther = false,
	AntiAfk = true,
	Tool = nil,
	Goal = nil,          -- CFrame the character flies to / holds
	Status = "대기",
	Target = "-",
	Unloaded = false,
	Connections = {},
	TakeFailures = 0,
	SavedCollide = {},
	RespawnNoWeapon = true,
	NoWeaponSince = nil,
}

local function track(c) State.Connections[#State.Connections + 1] = c return c end

local function getCharacter()
	local char = LocalPlayer.Character
	if not char or not char.Parent then return nil end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 then return nil end
	return char, hum, root
end

local function pickQuest()
	if State.Manual ~= "자동 (레벨)" then
		for _, q in ipairs(Quests) do
			if q.Label == State.Manual then return q end
		end
	end
	local level = tonumber(playerValue("Data", "Levels")) or 0
	local best
	for _, q in ipairs(Quests) do
		if q.NeedLVL <= level and not (State.Mode == "일반 몹만" and q.Boss) then
			best = q
		end
	end
	return best
end

----------------------------------------------------------------------------------------------------
-- Movement: one Heartbeat controller flies the root toward State.Goal with noclip
----------------------------------------------------------------------------------------------------

local function setNoclip(char, on)
	for _, p in ipairs(char:GetDescendants()) do
		if p:IsA("BasePart") then
			if on then
				if State.SavedCollide[p] == nil then State.SavedCollide[p] = p.CanCollide end
				p.CanCollide = false
			elseif State.SavedCollide[p] ~= nil then
				p.CanCollide = State.SavedCollide[p]
			end
		end
	end
	if not on then table.clear(State.SavedCollide) end
end

track(RunService.Heartbeat:Connect(function(dt)
	if not State.Enabled or not State.Goal then return end
	local char, _, root = getCharacter()
	if not char then return end
	setNoclip(char, true)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	local goal = State.Goal
	if CONFIG.MoveMode == "TP" then
		root.CFrame = goal
		return
	end
	local delta = goal.Position - root.Position
	local step = CONFIG.MoveSpeed * math.min(dt, 0.1)
	if delta.Magnitude <= step then
		root.CFrame = goal
	else
		local pos = root.Position + delta.Unit * step
		root.CFrame = CFrame.new(pos) * goal.Rotation
	end
end))

local function flyTo(position, timeout)
	State.Goal = CFrame.new(position)
	local deadline = os.clock() + (timeout or 60)
	while State.Enabled and os.clock() < deadline do
		local char, _, root = getCharacter()
		if not char then return false end
		if (root.Position - position).Magnitude <= CONFIG.ArriveDistance then return true end
		task.wait(0.1)
	end
	return false
end

----------------------------------------------------------------------------------------------------
-- Combat
----------------------------------------------------------------------------------------------------

local function listWeapons()
	local names, seen = {}, {}
	local function scan(container)
		if not container then return end
		for _, t in ipairs(container:GetChildren()) do
			if t:IsA("Tool") and t:FindFirstChild("M1s") and not seen[t.Name] then
				seen[t.Name] = true
				names[#names + 1] = t.Name
			end
		end
	end
	scan(LocalPlayer.Character)
	scan(LocalPlayer:FindFirstChildOfClass("Backpack"))
	table.sort(names)
	return names
end

local function ensureTool(char, hum)
	local equipped = char:FindFirstChildOfClass("Tool")
	local wanted = State.Tool
	if equipped and (not wanted or equipped.Name == wanted) and equipped:FindFirstChild("M1s") then
		return equipped
	end
	local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
	local tool = backpack and wanted and backpack:FindFirstChild(wanted)
	if not tool and backpack then
		for _, t in ipairs(backpack:GetChildren()) do
			if t:IsA("Tool") and t:FindFirstChild("M1s") then tool = t break end
		end
	end
	if tool then
		hum:EquipTool(tool)
		task.wait(0.3)
		local now = char:FindFirstChildOfClass("Tool")
		if now and now:FindFirstChild("M1s") then return now end
	end
	return equipped
end

local function aliveMob(model)
	local hum = model:FindFirstChildOfClass("Humanoid")
	return hum and hum.Health > 0 and not Players:GetPlayerFromCharacter(model)
end

local function findMobs(target)
	local list = {}
	for _, m in ipairs(MobFolder:GetChildren()) do
		if m:IsA("Model") and matchesTarget(m, target) and aliveMob(m) then
			list[#list + 1] = m
		end
	end
	return list
end

local function nearest(list, from)
	local best, bestDist
	for _, m in ipairs(list) do
		local ok, pivot = pcall(m.GetPivot, m)
		if ok then
			local d = (pivot.Position - from).Magnitude
			if d < 20000 and (not bestDist or d < bestDist) then best, bestDist = m, d end
		end
	end
	return best
end

local function fightMob(mob)
	local lastAttack = 0
	while State.Enabled do
		local char, hum, root = getCharacter()
		if not char then return end
		if not mob.Parent or not aliveMob(mob) then return end
		local mobRoot = mob:FindFirstChild("HumanoidRootPart")
		if not mobRoot then
			local pivot = mob:GetPivot().Position
			flyTo(pivot + Vector3.new(0, 5, 0), 30)
			pcall(function() LocalPlayer:RequestStreamAroundAsync(pivot, CONFIG.StreamWait) end)
			mobRoot = mob:WaitForChild("HumanoidRootPart", CONFIG.StreamWait)
			if not mobRoot then return end
		end
		local p = mobRoot.Position
		if p.Y < -500 or p.Magnitude > 1e5 then return end
		local stand = p - mobRoot.CFrame.LookVector * CONFIG.BehindDistance + Vector3.new(0, CONFIG.Height, 0)
		State.Goal = CFrame.lookAt(stand, Vector3.new(p.X, stand.Y, p.Z))
		if (root.Position - stand).Magnitude < 8 and os.clock() - lastAttack >= CONFIG.AttackInterval then
			local tool = ensureTool(char, hum)
			if tool then
				State.NoWeaponSince = nil
				lastAttack = os.clock()
				AttackRemote:FireServer("M1", tool.Name, false)
			else
				-- measured 2026-12-04: the Combat tool vanished from Backpack after a level-up and came
				-- back only on respawn
				State.NoWeaponSince = State.NoWeaponSince or os.clock()
				State.Status = "M1 무기 없음"
				if State.RespawnNoWeapon and os.clock() - State.NoWeaponSince >= CONFIG.NoWeaponRespawn then
					State.Status = "무기 없음 → 리스폰"
					State.NoWeaponSince = nil
					State.Goal = nil
					hum.Health = 0
					task.wait(1)
					return
				end
			end
		end
		task.wait()
	end
end

----------------------------------------------------------------------------------------------------
-- Quest flow
----------------------------------------------------------------------------------------------------

local function currentQuestName()
	local v = playerValue("Quest", "QuestName")
	return type(v) == "string" and v or "None"
end

local function takeQuest(q)
	local npc = TalkNPC:FindFirstChild(q.Npc)
	if not npc then return false end
	local pivot = npc:GetPivot()
	State.Status = "퀘스트 받으러 이동: " .. q.Npc
	flyTo(pivot.Position + pivot.LookVector * 4, 90)
	if not State.Enabled then return false end
	pcall(function() LocalPlayer:RequestStreamAroundAsync(pivot.Position, 2) end)
	task.wait(0.4)
	QuestTakeRemote:FireServer(q.Npc, q.NeedKill, q.Reward, q.TargetName, q.QuestName)
	local deadline = os.clock() + CONFIG.QuestTakeTimeout
	while os.clock() < deadline do
		if currentQuestName() ~= "None" then return true end
		task.wait(0.1)
	end
	return false
end

local function farmTarget(target)
	State.Target = target
	local char, _, root = getCharacter()
	if not char then return end
	local mob = nearest(findMobs(target), root.Position)
	if mob then
		State.Status = "공격 중: " .. mob.Name
		fightMob(mob)
		return
	end
	-- nothing alive in the replicated list: go to the quest marker and let the area stream in
	local marker = markerFor(target)
	if marker then
		State.Status = "몹 대기 (스폰 위치): " .. target
		flyTo(marker, 60)
		pcall(function() LocalPlayer:RequestStreamAroundAsync(marker, CONFIG.StreamWait) end)
	else
		State.Status = "몹 리스폰 대기: " .. target
	end
	task.wait(1)
end

----------------------------------------------------------------------------------------------------
-- Onboarding steps (measured 2026-12-04; QuestTake/QuestQuit are ignored by the server until done)
--   Block:  Remotes.Attack:FireServer("Block", tool) while a mob hits you, then "Unblock"
--   Dash:   Character.Movement.DashEvent:FireServer(char, "Forward", "EvasiveDash")
--   Buy Katana: Events.TeacherEvents.S1:FireServer() near the TalkNPC whose Info.Type == "BuyKatana" (100 yen)
--   Meet Quest Dummy 1: Remotes.OnboardingProgress:FireServer("QuestDummy1Interact") near Quest Dummy 1
--   Practice Breathing: Events.Breathing:FireServer("BeginHamonBreathing") / ("StopHamonBreathing")
--     (NHUD BreathingContainer script; the step itself was skipped on the test account)
--   Basic Attacks: M1 hits on any mob.
----------------------------------------------------------------------------------------------------

local function findTalkNpcByType(kind)
	for _, d in ipairs(TalkNPC:GetDescendants()) do
		if d.Name == "Type" and d:IsA("StringValue") and d.Value == kind and d.Parent and d.Parent.Name == "Info" then
			return d.Parent.Parent
		end
	end
	return nil
end

local function goNear(model)
	local pivot = model:GetPivot()
	flyTo(pivot.Position + pivot.LookVector * 4, 60)
	pcall(function() LocalPlayer:RequestStreamAroundAsync(pivot.Position, 2) end)
	task.wait(0.5)
end

local function waitQuestChange(name, timeout)
	local deadline = os.clock() + timeout
	while State.Enabled and os.clock() < deadline do
		if currentQuestName() ~= name then return true end
		task.wait(0.2)
	end
	return false
end

local Onboarding = {}

Onboarding["Onboarding: Block"] = function(name)
	local q = pickQuest()
	local char, hum, root = getCharacter()
	if not (q and char) then task.wait(1) return end
	local mob = nearest(findMobs(q.Target), root.Position)
	if not mob then farmTarget(q.Target) return end
	State.Status = "온보딩: 블록 (" .. mob.Name .. ")"
	local tool = ensureTool(char, hum)
	if not tool then task.wait(1) return end
	local deadline = os.clock() + 30
	while State.Enabled and os.clock() < deadline and currentQuestName() == name and mob.Parent and aliveMob(mob) do
		local mr = mob:FindFirstChild("HumanoidRootPart")
		if mr then
			local stand = mr.Position + mr.CFrame.LookVector * 3
			State.Goal = CFrame.lookAt(stand, mr.Position)
		end
		AttackRemote:FireServer("Block", tool.Name)
		task.wait(0.4)
	end
	AttackRemote:FireServer("Unblock", tool.Name)
end

Onboarding["Onboarding: Dash"] = function(name)
	local char = getCharacter()
	local movement = char and char:FindFirstChild("Movement")
	local dash = movement and movement:FindFirstChild("DashEvent")
	State.Status = "온보딩: 대시"
	if dash and dash:IsA("RemoteEvent") then
		dash:FireServer(char, "Forward", "EvasiveDash")
	end
	if not waitQuestChange(name, 3) then task.wait(2) end
end

Onboarding["Onboarding: Practice Breathing"] = function(name)
	-- remote instead of a simulated G key: VirtualInputManager key events turn on
	-- UserInputService.KeyboardEnabled on touch devices, which shrank the menu
	local breathing = Events:FindFirstChild("Breathing")
	if not (breathing and breathing:IsA("RemoteEvent")) then task.wait(2) return end
	State.Status = "온보딩: 호흡"
	breathing:FireServer("BeginHamonBreathing")
	waitQuestChange(name, 8)
	breathing:FireServer("StopHamonBreathing")
end

Onboarding["Onboarding: Buy Katana"] = function(name)
	local beli = tonumber(playerValue("Data", "Beli")) or 0
	if beli < 100 then
		local q = pickQuest()
		State.Status = "온보딩: 카타나 살 돈 모으는 중 (" .. beli .. "/100)"
		if q then farmTarget(q.Target) else task.wait(1) end
		return
	end
	local seller = findTalkNpcByType("BuyKatana")
	local buy = Events:FindFirstChild("TeacherEvents") and Events.TeacherEvents:FindFirstChild("S1")
	if not (seller and buy) then State.Status = "온보딩: 카타나 상인/리모트 없음" task.wait(2) return end
	State.Status = "온보딩: 카타나 구매"
	goNear(seller)
	buy:FireServer()
	waitQuestChange(name, 4)
end

Onboarding["Onboarding: Meet Quest Dummy 1"] = function(name)
	local npc = TalkNPC:FindFirstChild("Quest Dummy 1")
	local remote = Remotes:FindFirstChild("OnboardingProgress")
	if not (npc and remote) then task.wait(2) return end
	State.Status = "온보딩: Quest Dummy 1 만나기"
	goNear(npc)
	remote:FireServer("QuestDummy1Interact")
	waitQuestChange(name, 4)
end

local function farmStep()
	local char = getCharacter()
	if not char then
		State.Status = "캐릭터 대기 (사망/리스폰)"
		State.Goal = nil
		task.wait(1)
		return
	end
	local questName = currentQuestName()
	if questName == "None" then
		local q = pickQuest()
		if not q then
			State.Status = "받을 수 있는 퀘스트 없음"
			task.wait(1)
			return
		end
		if State.TakeFailures >= CONFIG.QuestTakeRetries then
			-- QuestTake keeps failing: still farm the level mob for kill XP
			farmTarget(q.Target)
			return
		end
		if takeQuest(q) then
			State.TakeFailures = 0
		else
			State.TakeFailures += 1
			State.Status = string.format("퀘스트 수락 실패 (%d/%d)", State.TakeFailures, CONFIG.QuestTakeRetries)
		end
		return
	end
	local active = QuestByName[questName]
	if active then
		farmTarget(active.Target)
		return
	end
	local step = Onboarding[questName]
	if step then
		step(questName)
		return
	end
	-- some other quest (Basic Attacks onboarding, events): M1 on the level mob counts for Basic Attacks
	if State.QuitOther and QuestQuitRemote then
		State.Status = "다른 퀘스트 포기: " .. questName
		QuestQuitRemote:FireServer()
		task.wait(1.5)
		return
	end
	local q = pickQuest()
	if q then farmTarget(q.Target) else task.wait(1) end
end

local function stopFarm()
	State.Enabled = false
	State.Goal = nil
	State.Status = "정지"
	local char = LocalPlayer.Character
	if char then setNoclip(char, false) end
end

local farmThread
local function startFarm()
	if farmThread then return end
	State.TakeFailures = 0
	farmThread = task.spawn(function()
		while State.Enabled and not State.Unloaded do
			local ok, err = pcall(farmStep)
			if not ok then
				State.Status = "오류: " .. tostring(err)
				warn("[WL2AutoFarm] " .. tostring(err))
				task.wait(1)
			end
		end
		farmThread = nil
	end)
end

-- anti-AFK kick
track(LocalPlayer.Idled:Connect(function()
	if not State.AntiAfk then return end
	pcall(function()
		local vu = game:GetService("VirtualUser")
		vu:CaptureController()
		vu:ClickButton2(Vector2.new())
	end)
end))

----------------------------------------------------------------------------------------------------
-- Menu (1xyoz-ui v2)
----------------------------------------------------------------------------------------------------

local UI_URL = "https://raw.githubusercontent.com/1xyoz/1xyoz-ui/main/main.lua"

local function loadUiLibrary()
	-- 1xyoz-ui caps the scale at 1.0 unless TouchEnabled and not KeyboardEnabled; on Delta/Android
	-- KeyboardEnabled can turn true (simulated key events, hardware keyboard), which shrank the window
	-- from 1.234 to 1.0 on the user's 1316x823 tablet (measured). Allow the touch maximum on any
	-- touch device.
	if UserInputService.TouchEnabled then
		local opts = type(genv.OneXyozUIOptions) == "table" and genv.OneXyozUIOptions or {}
		opts.Scale = type(opts.Scale) == "table" and opts.Scale or {}
		opts.Scale.DesktopMax = 1.30
		genv.OneXyozUIOptions = opts
	end
	local existing = genv.OneXyozUILibrary
	if type(existing) == "table" and not existing._dead and existing.Window and existing.ScreenGui then
		return existing, false
	end
	local okGet, src = pcall(function() return game:HttpGet(UI_URL) end)
	if not okGet or type(src) ~= "string" then return nil, "HttpGet 실패: " .. tostring(src) end
	local chunk, err = loadstring(src)
	if not chunk then
		local at = string.find(src, "\nreturn Library\n", 1, true)
		if at then chunk, err = loadstring(string.sub(src, 1, at + 14)) end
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
	notify("UI 로드 실패: " .. tostring(uiOwned))
	for _, c in ipairs(State.Connections) do c:Disconnect() end
	error("[WL2AutoFarm] UI load failed: " .. tostring(uiOwned))
end

local Window = Ui:CreateWindow()
if uiOwned then
	pcall(function() Window:SetWindowTitle("1xyoz | Weak Legacy 2") end)
end
local Tab = Window:AddTab("main") -- the library creates 'main' on load; AddTab returns the existing one
Tab:ShowTab()

local farmBox = Tab:AddLeftGroupbox("Auto Farm")
farmBox:AddToggle("WL2_Farm", {
	Text = "레벨 오토팜",
	Default = false,
	Callback = function(v)
		if v then
			State.Enabled = true
			startFarm()
		else
			stopFarm()
		end
	end,
})

local modeDrop = farmBox:AddDropdown("WL2_Mode", {
	Text = "퀘스트 범위",
	Values = { "전체 (보스 포함)", "일반 몹만" },
	Default = "전체 (보스 포함)",
	Callback = function(v) State.Mode = v or State.Mode end,
})
State.Mode = modeDrop.Value or State.Mode

local manualValues = { "자동 (레벨)" }
for _, q in ipairs(Quests) do manualValues[#manualValues + 1] = q.Label end
local manualDrop = farmBox:AddDropdown("WL2_Manual", {
	Text = "퀘스트 선택",
	Values = manualValues,
	Default = "자동 (레벨)",
	Callback = function(v) State.Manual = v or "자동 (레벨)" end,
})
State.Manual = manualDrop.Value or State.Manual

local weaponList = listWeapons()
local weaponDrop = farmBox:AddDropdown("WL2_Weapon", {
	Text = "무기 (M1)",
	Values = weaponList,
	Default = weaponList[1],
	Callback = function(v) State.Tool = v end,
})
State.Tool = weaponDrop.Value
farmBox:AddButton("무기 목록 새로고침", function()
	weaponDrop:SetValues(listWeapons())
	State.Tool = weaponDrop.Value
end)

farmBox:AddToggle("WL2_QuitOther", {
	Text = "모르는 퀘스트 자동 포기 (온보딩 제외)",
	Default = false,
	Risk = true,
	Callback = function(v) State.QuitOther = v end,
})
farmBox:AddToggle("WL2_RespawnNoWeapon", {
	Text = "무기 사라지면 리스폰",
	Default = true,
	Callback = function(v) State.RespawnNoWeapon = v end,
})
farmBox:AddToggle("WL2_AntiAfk", {
	Text = "Anti-AFK",
	Default = true,
	Callback = function(v) State.AntiAfk = v end,
})

local tuneBox = Tab:AddRightGroupbox("Settings")
local moveDrop = tuneBox:AddDropdown("WL2_MoveMode", {
	Text = "이동 방식",
	Values = { "TP", "비행" },
	Default = CONFIG.MoveMode,
	Callback = function(v) CONFIG.MoveMode = v or CONFIG.MoveMode end,
})
CONFIG.MoveMode = moveDrop.Value or CONFIG.MoveMode
tuneBox:AddSlider("WL2_Speed", { Text = "비행 속도", Min = 40, Max = 400, Default = CONFIG.MoveSpeed, Rounding = 0,
	Callback = function(v) CONFIG.MoveSpeed = v end })
tuneBox:AddSlider("WL2_Behind", { Text = "뒤 거리", Min = 0, Max = 10, Default = CONFIG.BehindDistance, Rounding = 1,
	Callback = function(v) CONFIG.BehindDistance = v end })
tuneBox:AddSlider("WL2_Height", { Text = "높이", Min = -5, Max = 15, Default = CONFIG.Height, Rounding = 1,
	Callback = function(v) CONFIG.Height = v end })
tuneBox:AddSlider("WL2_Interval", { Text = "공격 간격 (ms)", Min = 50, Max = 1000, Default = CONFIG.AttackInterval * 1000, Rounding = 0,
	Callback = function(v) CONFIG.AttackInterval = v / 1000 end })

local infoBox = Tab:AddRightGroupbox("Status")
local lblLevel = infoBox:AddLabel("레벨: -")
local lblQuest = infoBox:AddLabel("퀘스트: -")
local lblKills = infoBox:AddLabel("킬: -")
local lblTarget = infoBox:AddLabel("타깃: -")
local lblStatus = infoBox:AddLabel("상태: 대기", true)

local function unload()
	if State.Unloaded then return end
	stopFarm()
	State.Unloaded = true
	for _, c in ipairs(State.Connections) do pcall(function() c:Disconnect() end) end
	table.clear(State.Connections)
	if uiOwned then
		pcall(function() Ui:Unload() end)
	else
		-- the window belongs to another script: remove only this script's groups from 'main'
		for _, box in ipairs({ farmBox, tuneBox, infoBox }) do
			pcall(function() box.Instance:Destroy() end)
		end
	end
	if genv.WL2AutoFarmUnload == unload then genv.WL2AutoFarmUnload = nil end
end
infoBox:AddButton("스크립트 종료 (Unload)", unload)
genv.WL2AutoFarmUnload = unload

task.spawn(function()
	while not State.Unloaded do
		local q = pickQuest()
		lblLevel:SetText(string.format("레벨: %s  (%s/%s)", tostring(playerValue("Data", "Levels")),
			tostring(playerValue("Data", "Exp")), tostring(playerValue("Data", "ExpNeed"))))
		lblQuest:SetText("퀘스트: " .. currentQuestName() .. (q and ("  →  " .. q.Npc) or ""))
		lblKills:SetText(string.format("킬: %s/%s", tostring(playerValue("Quest", "Kills")), tostring(playerValue("Quest", "Max"))))
		lblTarget:SetText("타깃: " .. tostring(State.Target))
		lblStatus:SetText("상태: " .. tostring(State.Status))
		task.wait(0.5)
	end
end)

notify(string.format("로드 완료: 퀘스트 %d개, main 탭", #Quests))
