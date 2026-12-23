--[[ BRAINROT JOINER 2.1 pro Steal a Brainrot (Delta Executor)

     Spuštění:  loadstring(game:HttpGet("RAW ODKAZ NA TENHLE SOUBOR"))()
     Aby pokračoval sám i po přepnutí serveru, dej ten samý řádek jako soubor do složky
     Delta/Autoexecute a v nastavení Delty (ozubené kolo) zapni Auto Execute.

     Funkce:    Server Hop, Auto Joiner (hledá brainrot od zvolené hodnoty, server za serverem),
                FullSteal (dojde pro něj, počká na odemčení, vezme ho, odnese domů a jede dál).

     Brainroty jen čte z dat, která hra poslala do telefonu. Na jiný server se připojuje běžnou
     žádostí Robloxu. FullSteal ovládá postavu stejně jako joystick a tlačítko drží celou dobu.

     Celý program je schválně v jednom textu SOURCE. Skript si ho uloží do pracovní složky
     Delty (BrainrotJoiner/main.lua), aby ho šlo po teleportu spustit znovu. ]]
local SOURCE = [====[
local env = type(getgenv) == "function" and getgenv() or _G
local hub = env.BrainrotJoiner

-- Pojistka proti dvojímu spuštění: druhá kopie do 5 s skončí, pozdější starou nahradí.
local previous = hub.instance
if previous and previous.alive then
	if os.clock() - previous.started < 5 then
		return
	end
	previous.alive = false
	if previous.destroy then
		pcall(previous.destroy)
	end
end
local me = { alive = true, started = os.clock() }
hub.instance = me

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local RunService = game:GetService("RunService")
-- hned po připojení ještě nemusí být známý hráč, hra ani číslo serveru
while not Players.LocalPlayer or (game.GameId == 0 or game.JobId == "") and os.clock() - me.started < 20 do
	task.wait(0.1)
end
if not me.alive then
	return
end
local LocalPlayer = Players.LocalPlayer

local VERSION = "2.1"
-- Údaje o hře. Když ji autoři předělají, mění se jen tahle tabulka.
local GAME = {
	-- změřeno 23. 12. 2026 přes apis.roblox.com a develop.roblox.com
	Universe = 7709344486,
	RootPlace = 109983668079237,
	-- názvy z veřejných skriptů (říjen 2026); čtení brainrotů potvrdil hráč 23. 12. 2026, zbytek ne
	Plots = "Plots",
	Cache = "CacheTable",
	Lists = { "AnimalList", "Animals" },
	Owner = "Owner",
	SleepyTrait = "Sleepy",
	Carrying = { "Stealing", "StealingIndex" }, -- atributy hráče, který nese ukradený brainrot
	Podiums = "AnimalPodiums",
	Lasers = "LaserHitbox", -- dveře pater: Main, SecondFloor...
	LockEnd = "BlockEndTime", -- + FirstFloor, SecondFloor...: kdy se patro odemkne
	-- předměty na rychlou cestu od nejrychlejšího, stačí část názvu
	Rides = { "rider", "sleigh", "wings", "broom", "carpet", "speed coil" },
}
local LIST_PAUSE = 21 -- Roblox dovolí 3 seznamy serverů za minutu, změřeno 23. 12. 2026
local VISITED_FOR = 1200 -- jak dlouho se nevracet na zkontrolovaný server
local SWITCH_TIME = 10 -- za jak dlouho se hra při přepnutí serveru musí začít zavírat, jinak to nevyšlo
local RESUME_WITHIN = 600 -- do kdy po odpojení naváže zapnutý Auto Joiner
local LOCK_WAIT = 300 -- jak dlouho nejvýš čekat před zamčenou základnou (zámek trvá až 250 s)
local TARGETS = { 1e8, 5e8, 1e9, 2.5e9, 5e9, 1e10, 2.5e10, 5e10, 1e11, 5e11 }

---------------------------------------------------------------- pomocné funkce

local connections = {}
local function track(connection)
	connections[#connections + 1] = connection
	return connection
end

local UNITS = { "", "K", "M", "B", "T", "Qa", "Qi" }
local function money(n)
	local i = 1
	while n >= 1000 and i < #UNITS do
		n /= 1000
		i += 1
	end
	-- zaokrouhluje dolů, aby 4,99B nevypadalo jako splněných 5B
	local step = n >= 100 and 1 or n >= 10 and 10 or 100
	local s = string.format("%.2f", math.floor(n * step + 1e-6) / step)
	return (string.gsub(string.gsub(s, "0+$", ""), "%.$", "")) .. UNITS[i]
end

local function plain(text)
	return (string.gsub(string.gsub(tostring(text), "<[^>]->", ""), "^%s*(.-)%s*$", "%1"))
end

local function count(n, one, few, many)
	return n .. " " .. (n == 1 and one or n >= 2 and n <= 4 and few or many)
end

-- Spustí funkci s časovým limitem, aby zaseknutý požadavek nezastavil skript.
local function limited(seconds, fn, ...)
	local arguments, result = table.pack(...), nil
	local thread = task.spawn(function()
		result = table.pack(pcall(fn, table.unpack(arguments, 1, arguments.n)))
	end)
	local begin = os.clock()
	while not result and me.alive and os.clock() - begin < seconds do
		task.wait(0.1)
	end
	if not result then
		pcall(task.cancel, thread)
		return false, "timeout"
	end
	return table.unpack(result, 1, result.n)
end

---------------------------------------------------------------- uložený stav (přežije přepnutí serveru)

local FOLDER = "BrainrotJoiner"
local STATE_FILE = FOLDER .. "/state_" .. LocalPlayer.UserId .. ".json"
local MAIN_FILE = FOLDER .. "/main.lua"
local hasFiles = type(writefile) == "function" and type(readfile) == "function" and type(isfile) == "function"
if hasFiles and type(makefolder) == "function" then
	pcall(makefolder, FOLDER)
end

local S = {
	auto = false,
	full = false,
	target = 5e9,
	metric = "gen",
	way = 1,
	repeats = 0,
	visited = {},
	checked = 0,
	hops = 0,
	stolen = 0,
	refused = 0,
	unknown = 0,
	ui = { tab = 1, min = false },
}

local function save()
	S.seen = os.time()
	local ok, text = pcall(function()
		return HttpService:JSONEncode(S)
	end)
	if not ok then
		return
	end
	if not (hasFiles and pcall(writefile, STATE_FILE, text)) then
		pcall(function()
			TeleportService:SetTeleportSetting(FOLDER, text)
		end)
	end
end

local late = false -- na novém serveru se skript nespustil sám, pustil ho až hráč
do
	local raw
	pcall(function()
		raw = hasFiles and isfile(STATE_FILE) and readfile(STATE_FILE) or TeleportService:GetTeleportSetting(FOLDER)
	end)
	local ok, stored = pcall(function()
		return HttpService:JSONDecode(raw)
	end)
	if ok and type(stored) == "table" then
		for key, value in pairs(stored) do
			if S[key] == nil or type(S[key]) == type(value) then
				S[key] = value
			end
		end
	end
	if S.target <= 0 then
		S.target = 5e9
	end

	-- Zapnutý Auto Joiner pokračuje na novém serveru i po návratu do hry do 10 minut.
	local fromQueue = hub.fromQueue
	hub.fromQueue = nil
	if fromQueue and S.closed then
		me.alive = false
		return
	end
	for id, at in pairs(S.visited) do
		if os.time() - (tonumber(at) or 0) > VISITED_FOR then
			S.visited[id] = nil
		end
	end
	local resume = S.resume
	if os.time() - (tonumber(S.seen) or 0) > RESUME_WITHIN or game.GameId ~= GAME.Universe then
		S.auto, resume = false, nil
	end
	S.closed, S.skip, S.resume, S.list = nil, nil, nil, nil
	S.good = S.good or (S.way == 2 or S.way == 3) and S.way or nil -- poznámka z verze 1.1
	if type(resume) == "table" then
		-- server, kde už jsem byl, se znovu nekontroluje; po třetím za sebou se vybere ze seznamu
		local known = S.visited[game.JobId] ~= nil and resume.to ~= game.JobId
		S.repeats = known and S.repeats + 1 or 0
		S.skip = known or nil
		if resume.from == game.JobId or S.repeats >= 3 then
			S.list, S.repeats = true, 0
		end
		if resume.from ~= game.JobId then
			S.hops += 1
			S.good = S.way < 4 and S.way or nil -- tohle přepnutí funguje, příště se začne rovnou jím
		end
		if S.way == 3 and os.time() - (tonumber(resume.at) or 0) > 90 then
			S.way, S.good = 4, nil -- hra se zavřela, ale nový server si musel hráč otevřít sám
		end
		late = not fromQueue and time() > 30
	elseif game.GameId ~= GAME.Universe and not game:IsLoaded() then
		me.alive = false -- z Autoexecute se v jiných hrách nic neukazuje
		return
	end
	save()
end

-- Zařadí skript do fronty pro další server. Jen jednou na server.
local queueFn = type(queue_on_teleport) == "function" and queue_on_teleport
	or type(queueonteleport) == "function" and queueonteleport
	or nil
local function arm()
	if not queueFn or type(hub.source) ~= "string" then
		return false
	end
	if hasFiles and hub.stored ~= hub.source and pcall(writefile, MAIN_FILE, hub.source) then
		hub.stored = hub.source
	end
	if hub.queuedFor == game.JobId then
		return true
	end
	local load
	if hub.stored == hub.source then
		load = "local s=readfile(" .. string.format("%q", MAIN_FILE) .. ")"
	else
		load = "local s=" .. string.format("%q", hub.source)
	end
	local ok = pcall(
		queueFn,
		load
			.. " local e=type(getgenv)=='function' and getgenv() or _G"
			.. " e.BrainrotJoiner=e.BrainrotJoiner or {}"
			.. " e.BrainrotJoiner.source=s e.BrainrotJoiner.fromQueue=true"
			.. " loadstring(s,'=BrainrotJoiner')()"
	)
	if ok then
		hub.queuedFor = game.JobId
	end
	return ok
end

---------------------------------------------------------------- GUI: stavebnice

local C = {
	ink = Color3.fromRGB(12, 15, 21),
	card = Color3.fromRGB(21, 26, 35),
	lift = Color3.fromRGB(33, 41, 54),
	line = Color3.fromRGB(47, 57, 73),
	text = Color3.fromRGB(240, 243, 248),
	mute = Color3.fromRGB(146, 157, 175),
	mint = Color3.fromRGB(58, 227, 166),
	blue = Color3.fromRGB(106, 170, 255),
	orange = Color3.fromRGB(255, 161, 97),
	gold = Color3.fromRGB(255, 209, 102),
	red = Color3.fromRGB(255, 106, 106),
}
local KIND = { idle = C.mute, work = C.blue, retry = C.orange, found = C.gold, bad = C.red }
-- ikony Lucide nahrané na Robloxu (seznam z knihovny Fluent, dostupnost ověřena 23. 12. 2026)
local ICON = {
	bot = 10709782230,
	search = 10734943674,
	shuffle = 10734953451,
	gem = 10723396000,
	sliders = 10734963400,
	minus = 10734896206,
	plus = 10734924532,
	close = 10747384394,
	target = 10734977012,
	gauge = 10723395708,
	copy = 10709798574,
}
local BOLD, MEDIUM = Enum.Font.GothamBold, Enum.Font.GothamMedium
local WIDTH, HEIGHT, INNER = 268, 294, 248

local function make(class, parent, properties)
	local object = Instance.new(class)
	for key, value in pairs(properties) do
		object[key] = value
	end
	object.Parent = parent
	return object
end

local function tween(object, seconds, goal, style, direction)
	local animation = TweenService:Create(
		object,
		TweenInfo.new(seconds, style or Enum.EasingStyle.Quint, direction or Enum.EasingDirection.Out),
		goal
	)
	animation:Play()
	return animation
end

local function box(class, parent, x, y, w, h, color, radius, more)
	local properties = more or {}
	properties.Position = properties.Position or UDim2.fromOffset(x, y)
	properties.Size = properties.Size or UDim2.fromOffset(w, h)
	properties.BorderSizePixel = 0
	if color then
		properties.BackgroundColor3 = color
	else
		properties.BackgroundTransparency = 1
	end
	if class == "TextButton" then
		properties.Text = ""
		properties.AutoButtonColor = false
	end
	local object = make(class, parent, properties)
	if radius then
		make("UICorner", object, { CornerRadius = UDim.new(0, radius) })
	end
	return object
end

local function outline(parent, color, thickness, transparency)
	return make("UIStroke", parent, {
		Color = color,
		Thickness = thickness,
		Transparency = transparency,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

local function label(parent, content, size, font, color, x, y, w, h, align)
	return make("TextLabel", parent, {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Font = font,
		Text = content,
		TextSize = size,
		TextColor3 = color,
		TextXAlignment = align or Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
	})
end

local function icon(parent, id, size, color)
	return make("ImageLabel", parent, {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(size, size),
		Image = "rbxassetid://" .. id,
		ImageColor3 = color,
	})
end

-- Nativní stín Robloxu, na starším klientovi se jen přeskočí.
local function glow(parent, color, blur, transparency)
	local ok, shadow = pcall(Instance.new, "UIShadow")
	if ok then
		pcall(function()
			shadow.Color = color
			shadow.BlurRadius = UDim.new(0, blur)
			shadow.Transparency = transparency
			shadow.Parent = parent
		end)
	end
	return ok and shadow or nil
end

-- Reakce na myš i prst: zesvětlení a lehké zmáčknutí.
local function feel(button, normal, hover)
	local scale = make("UIScale", button, {})
	local function set(color, size)
		tween(button, 0.16, { BackgroundColor3 = color })
		tween(scale, 0.16, { Scale = size })
	end
	track(button.MouseEnter:Connect(function()
		if UserInputService.MouseEnabled then
			set(hover, 1)
		end
	end))
	track(button.MouseLeave:Connect(function()
		set(normal, 1)
	end))
	track(button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			set(hover, 0.97)
		end
	end))
	track(button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			set(normal, 1)
		end
	end))
end

---------------------------------------------------------------- GUI: okno

local on = {} -- akce tlačítek, doplní se níž
local gui = Instance.new("ScreenGui")
gui.Name = FOLDER
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.AutoLocalize = false
gui.DisplayOrder = 9999
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function()
	gui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
end)
for _, parentOf in ipairs({
	function()
		return gethui()
	end,
	function()
		return game:GetService("CoreGui")
	end,
	function()
		return LocalPlayer:WaitForChild("PlayerGui", 10)
	end,
}) do
	local ok = pcall(function()
		local parent = parentOf()
		for _, child in ipairs(parent:GetChildren()) do
			if child.Name == FOLDER and child:IsA("ScreenGui") then
				child:Destroy()
			end
		end
		gui.Parent = parent
	end)
	if ok and gui.Parent then
		break
	end
end

local window = box("Frame", gui, 0, 0, WIDTH, HEIGHT, C.ink, 16, { Active = true, Visible = false })
local windowScale = make("UIScale", window, {})
local windowEdge = outline(window, C.line, 1, 0.25)
glow(window, Color3.new(0, 0, 0), 26, 0.35)

local bubble = box("TextButton", gui, 0, 0, 50, 50, C.ink, 25, { Visible = false })
local bubbleScale = make("UIScale", bubble, {})
local bubbleEdge = outline(bubble, C.mute, 2, 0)
local bubbleIcon = icon(bubble, ICON.bot, 24, C.text)
glow(bubble, Color3.new(0, 0, 0), 16, 0.45)
local badge = box("TextLabel", bubble, 0, 0, 0, 18, C.lift, 9, {
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0.5, 0, 1, 0),
	AutomaticSize = Enum.AutomaticSize.X,
	Font = BOLD,
	TextSize = 12,
	TextColor3 = C.text,
	Text = "",
	Visible = false,
})
make("UIPadding", badge, { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) })

-- hlavička (za ni se okno přesouvá)
local header = box("Frame", window, 0, 0, WIDTH, 48, nil, nil, { Active = true })
local logo = box("Frame", header, 10, 10, 28, 28, Color3.new(1, 1, 1), 9)
make("UIGradient", logo, { Color = ColorSequence.new(C.mint, C.blue), Rotation = 45 })
icon(logo, ICON.bot, 18, C.ink)
label(header, "Brainrot Joiner", 15, BOLD, C.text, 47, 8, 144, 18)
local headDot = box("Frame", header, 48, 30, 6, 6, C.mute, 3)
local headText = label(header, "Startuju", 12, MEDIUM, C.mute, 58, 25, 134, 16)

local function headButton(x, id)
	local button = box("TextButton", header, x, 11, 26, 26, C.card, 8)
	feel(button, C.card, C.lift)
	return button, icon(button, id, 13, C.mute)
end
local minimizeButton = headButton(WIDTH - 66, ICON.minus)
local closeButton, closeIcon = headButton(WIDTH - 36, ICON.close)

-- záložky
local tabs = box("Frame", window, 10, 50, INNER, 30, C.card, 10)
local tabWidth = (INNER - 4) / 3
local tabMark = box("Frame", tabs, 2, 2, tabWidth, 26, C.lift, 8)
-- o 2 px větší než karty, aby se neořízly jejich obrysy
local pages = box("Frame", window, 8, 86, INNER + 4, 200, nil, nil, { ClipsDescendants = true })
local PAGE_AT = UDim2.fromOffset(2, 2)
local tabParts = {}
for i, tab in ipairs({ { "Hledání", ICON.search }, { "Brainroty", ICON.gem }, { "Nastavení", ICON.sliders } }) do
	local button = box("TextButton", tabs, 2 + (i - 1) * tabWidth, 2, tabWidth, 26)
	make("UIListLayout", button, {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 4),
	})
	local image = icon(button, tab[2], 13, C.mute)
	local caption = label(button, tab[1], 12, BOLD, C.mute, 0, 0, 0, 26)
	caption.AutomaticSize = Enum.AutomaticSize.X
	caption.TextTruncate = Enum.TextTruncate.None
	caption.LayoutOrder = 1
	local page = box("Frame", pages, 2, 2, INNER, 196, nil, nil, { Visible = false })
	tabParts[i] = { image = image, caption = caption, page = page }
	track(button.Activated:Connect(function()
		on.tab(i)
	end))
end

-- stránka 1: stav, Auto Joiner, FullSteal, Server Hop
local searchPage = tabParts[1].page
local statusCard = box("Frame", searchPage, 0, 0, INNER, 56, C.card, 12)
local statusEdge = outline(statusCard, C.line, 1, 0.5)
local statusDot = box("Frame", statusCard, 12, 14, 8, 8, C.mute, 4)
local statusTitle = label(statusCard, "Startuju", 14, BOLD, C.text, 28, 8, INNER - 38, 18)
local statusDetail = label(statusCard, "", 12, MEDIUM, C.mute, 28, 26, INNER - 38, 15)
local barTrack = box("Frame", statusCard, 12, 46, INNER - 24, 3, C.lift, 2, { ClipsDescendants = true })
local barFill = box("Frame", barTrack, 0, 0, 0, 3, C.blue, 2)

local function actionRow(y, id, title)
	local button = box("TextButton", searchPage, 0, 0, 0, 0, C.card, 12, {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(INNER / 2, y + 21),
		Size = UDim2.fromOffset(INNER, 42),
	})
	feel(button, C.card, C.lift)
	local tile = box("Frame", button, 8, 7, 28, 28, C.lift, 9)
	return {
		button = button,
		edge = outline(button, C.line, 1, 0.5),
		icon = icon(tile, id, 16, C.mute),
		title = label(button, title, 14, BOLD, C.text, 46, 4, 146, 18),
		detail = label(button, "", 12, MEDIUM, C.mute, 46, 22, 146, 15),
	}
end
local function switchRow(y, id, title)
	local row = actionRow(y, id, title)
	row.toggle = box("Frame", row.button, INNER - 54, 9, 44, 24, C.lift, 12)
	row.knob = box("Frame", row.toggle, 3, 3, 18, 18, C.mute, 9)
	row.glow = glow(row.toggle, C.mint, 12, 1)
	return row
end
local autoRow = switchRow(62, ICON.bot, "AUTO JOINER")
local fullRow = switchRow(108, ICON.gem, "FULLSTEAL")
local hopRow = actionRow(154, ICON.shuffle, "SERVER HOP")
local hopPill = box("Frame", hopRow.button, INNER - 54, 9, 44, 24, C.lift, 8)
local hopText = label(hopPill, "HOP", 12, BOLD, C.text, 0, 0, 44, 24, Enum.TextXAlignment.Center)

-- stránka 2: nejlepší brainrot a žebříček
local bestPage = tabParts[2].page
local bestCard = box("Frame", bestPage, 0, 0, INNER, 72, C.card, 12)
local bestEdge = outline(bestCard, C.line, 1, 0.5)
label(bestCard, "NEJLEPŠÍ NA SERVERU", 10, BOLD, C.mute, 12, 7, 150, 13)
local bestName = label(bestCard, "Zatím nic", 15, BOLD, C.text, 12, 21, 144, 19)
local bestDetail = label(bestCard, "Čekám na data ze hry", 12, MEDIUM, C.mute, 12, 41, INNER - 24, 15)
local bestValue = label(bestCard, "–", 17, BOLD, C.gold, 156, 20, INNER - 168, 21, Enum.TextXAlignment.Right)
local goalText = label(bestCard, "", 10, BOLD, C.mute, 160, 7, INNER - 172, 13, Enum.TextXAlignment.Right)
local goalTrack = box("Frame", bestCard, 12, 61, INNER - 24, 3, C.lift, 2, { ClipsDescendants = true })
local goalFill = box("Frame", goalTrack, 0, 0, 0, 3, C.blue, 2)
local rank = box("ScrollingFrame", bestPage, 0, 78, INNER, 118, nil, nil, {
	CanvasSize = UDim2.fromOffset(0, 9 * 24 - 2),
	ScrollBarThickness = 2,
	ScrollBarImageColor3 = C.line,
	ScrollingDirection = Enum.ScrollingDirection.Y,
})
local rankRows = {}
for i = 1, 9 do
	local line = box("Frame", rank, 0, (i - 1) * 24, INNER, 22, C.card, 7, { Visible = false })
	label(line, tostring(i + 1), 11, BOLD, C.mute, 9, 0, 16, 22)
	rankRows[i] = {
		line = line,
		name = label(line, "", 12, MEDIUM, C.text, 25, 0, 148, 22),
		value = label(line, "", 12, BOLD, C.text, 174, 0, INNER - 184, 22, Enum.TextXAlignment.Right),
	}
end

-- stránka 3: nastavení
local setupPage = tabParts[3].page
local function setupRow(y, id, title)
	local line = box("Frame", setupPage, 0, y, INNER, 38, C.card, 11)
	outline(line, C.line, 1, 0.6)
	local image = icon(line, id, 14, C.mute)
	image.Position = UDim2.new(0, 19, 0.5, 0)
	label(line, title, 13, BOLD, C.text, 36, 0, 74, 38)
	return line
end
local targetLine = setupRow(0, ICON.target, "Cíl")
local targetText = label(targetLine, "", 14, BOLD, C.gold, 136, 0, 78, 38, Enum.TextXAlignment.Center)
for _, step in ipairs({ { 108, ICON.minus, -1 }, { INNER - 34, ICON.plus, 1 } }) do
	local button = box("TextButton", targetLine, step[1], 6, 26, 26, C.lift, 8)
	feel(button, C.lift, C.line)
	icon(button, step[2], 12, C.text)
	track(button.Activated:Connect(function()
		on.target(step[3])
	end))
end

local function choice(y, id, title, key, options)
	local line = setupRow(y, id, title)
	local field = box("Frame", line, 108, 6, INNER - 116, 26, C.lift, 8)
	local width = (INNER - 120) / 2
	local mark = box("Frame", field, 2, 2, width, 22, C.mint, 6)
	local captions = {}
	local function paint(instant)
		local index = S[key] == options[2][1] and 2 or 1
		tween(mark, instant and 0 or 0.22, { Position = UDim2.fromOffset(2 + (index - 1) * width, 2) })
		for i, caption in ipairs(captions) do
			caption.TextColor3 = i == index and C.ink or C.mute
		end
	end
	for i, option in ipairs(options) do
		local button = box("TextButton", field, 2 + (i - 1) * width, 0, width, 26)
		captions[i] = label(button, option[2], 12, BOLD, C.mute, 0, 0, width, 26, Enum.TextXAlignment.Center)
		track(button.Activated:Connect(function()
			if S[key] ~= option[1] then
				S[key] = option[1]
				paint()
				on.setting(key)
			end
		end))
	end
	paint(true)
end
choice(44, ICON.gauge, "Hodnota", "metric", { { "gen", "$ za s" }, { "price", "Cena" } })
local statsText = label(setupPage, "", 12, MEDIUM, C.mute, 4, 87, INNER - 8, 15)
local stolenText = label(setupPage, "", 12, MEDIUM, C.mute, 4, 104, INNER - 8, 15)
local recordText = label(setupPage, "", 12, MEDIUM, C.mute, 4, 121, INNER - 8, 15)
local mapText = label(setupPage, "Mapa: změřím ji, až půjdu krást", 12, MEDIUM, C.mute, 4, 138, INNER - 8, 15)
local diaryLine = setupRow(158, ICON.copy, "Záznam")
local diaryButton = box("TextButton", diaryLine, INNER - 108, 6, 100, 26, C.lift, 8)
feel(diaryButton, C.lift, C.line)
local diaryText = label(diaryButton, "KOPÍROVAT", 12, BOLD, C.text, 0, 0, 100, 26, Enum.TextXAlignment.Center)

---------------------------------------------------------------- GUI: chování
local opened, place, layout, shown, status, perSecond, autoMode, paintAuto
local paintHop, paintSetup, valueOf, shownBest, showBest, setOpen
do

opened = false
local baseScale = 1
place = { x = tonumber(S.ui.x) or 0.62, y = tonumber(S.ui.y) or 0.12 } -- poloha jako podíl obrazovky

local function screenSize()
	local size = gui.AbsoluteSize
	return math.max(size.X, 320), math.max(size.Y, 200)
end

local function moveTo(object, x, y)
	local w, h = screenSize()
	local size = object == window and Vector2.new(WIDTH, HEIGHT) or Vector2.new(50, 60)
	object.Position = UDim2.fromOffset(
		math.floor(math.clamp(x, 6, math.max(6, w - size.X * baseScale - 6))),
		math.floor(math.clamp(y, 6, math.max(6, h - size.Y * baseScale - 6)))
	)
end

function layout()
	local w, h = screenSize()
	baseScale = math.clamp(math.min(h * 0.74 / HEIGHT, w * 0.72 / WIDTH), 0.7, 1.35)
	-- přes tween, aby nová velikost přebila i právě běžící animaci otevírání
	tween(windowScale, 0.2, { Scale = baseScale })
	tween(bubbleScale, 0.2, { Scale = baseScale })
	moveTo(window, place.x * w, place.y * h)
	moveTo(bubble, place.x * w, place.y * h)
end

shown = { kind = "idle" } -- co je právě napsané, ať se nepřepisuje to samé
local pulse, slide -- jediné dvě opakované animace
local barMode
local function animateBar()
	if slide then
		slide:Cancel()
		slide = nil
	end
	if barMode == nil then
		barFill.Position = UDim2.new()
		barFill.Size = UDim2.fromScale((shown.kind == "found" or shown.kind == "bad") and 1 or 0, 1)
	elseif barMode == true then
		barFill.Size = UDim2.new(0.35, 0, 1, 0)
		barFill.Position = UDim2.fromScale(-0.35, 0)
		if opened then
			slide = TweenService:Create(
				barFill,
				TweenInfo.new(1.1, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1),
				{ Position = UDim2.fromScale(1, 0) }
			)
			slide:Play()
		end
	else
		barFill.Position = UDim2.new()
		barFill.Size = UDim2.new(0, 0, 1, 0)
		slide = tween(barFill, barMode, { Size = UDim2.fromScale(1, 1) }, Enum.EasingStyle.Linear)
	end
end

local function animateDot(kind)
	if pulse then
		pulse:Cancel()
		pulse = nil
	end
	statusDot.BackgroundTransparency = 0
	bubbleEdge.Transparency = 0
	if kind == "work" or kind == "found" then
		pulse = TweenService:Create(
			opened and statusDot or bubbleEdge,
			TweenInfo.new(0.7, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
			opened and { BackgroundTransparency = 0.75 } or { Transparency = 0.75 }
		)
		pulse:Play()
	end
end

-- progress: true = neznámá délka, číslo = odpočet v sekundách, nic = bez pruhu
function status(kind, title, detail, progress)
	if not me.alive then
		return
	end
	if shown.title ~= title then
		statusTitle.Text = title
		headText.Text = kind == "found" and "Nalezeno!" or title
		statusTitle.TextTransparency = 0.6
		tween(statusTitle, 0.25, { TextTransparency = 0 })
	end
	if shown.detail ~= detail then
		statusDetail.Text = detail or ""
	end
	if shown.kind ~= kind or not shown.title then
		local color = KIND[kind]
		for _, object in ipairs({ statusDot, headDot, barFill }) do
			tween(object, 0.25, { BackgroundColor3 = color })
		end
		tween(bubbleEdge, 0.25, { Color = color })
		tween(statusEdge, 0.25, { Color = kind == "idle" and C.line or color })
		tween(windowEdge, 0.25, { Color = kind == "found" and C.gold or C.line })
		tween(bubbleIcon, 0.25, { ImageColor3 = kind == "idle" and C.text or color })
		animateDot(kind)
	end
	local restart = barMode ~= progress or shown.title ~= title
	shown = { kind = kind, title = title, detail = detail }
	if restart then
		barMode = progress
		animateBar()
	end
end

function perSecond()
	return S.metric == "gen" and "/s" or ""
end

local function paintSwitch(row, color)
	tween(row.toggle, 0.22, { BackgroundColor3 = color or C.lift })
	tween(row.knob, 0.3, {
		Position = UDim2.fromOffset(color and 23 or 3, 3),
		BackgroundColor3 = color and C.ink or C.mute,
	}, Enum.EasingStyle.Back)
	tween(row.icon, 0.22, { ImageColor3 = color or C.mute })
	tween(row.edge, 0.22, { Color = color or C.line })
	if row.glow then
		tween(row.glow, 0.3, { Color = color or C.mint, Transparency = color and 0.55 or 1 })
	end
end

autoMode = "off"
function paintAuto(mode)
	autoMode = mode
	paintSwitch(autoRow, mode == "on" and C.mint or mode == "found" and C.gold or nil)
	paintSwitch(fullRow, S.full and C.gold or nil)
	autoRow.detail.Text = mode ~= "off" and late and "dej ho do Autoexecute"
		or mode == "found" and (S.full and "Nalezeno, jdu krást" or "Nalezeno, hlídám hráče")
		or mode == "on" and "Zkontrolováno: " .. S.checked
		or "Hledá " .. money(S.target) .. perSecond() .. " a víc"
	fullRow.detail.Text = S.full and "Ukradeno: " .. S.stolen or "Najde, ukradne, jde dál"
	hopRow.detail.Text = mode ~= "off" and "Přeskočí tenhle server" or "Skočí na jiný server"
end

function paintHop(busy)
	hopText.Text = busy and "STOP" or "HOP"
	tween(hopPill, 0.2, { BackgroundColor3 = busy and C.blue or C.lift })
	tween(hopText, 0.2, { TextColor3 = busy and C.ink or C.text })
	tween(hopRow.icon, 0.2, { ImageColor3 = busy and C.blue or C.mute })
end

function paintSetup()
	targetText.Text = money(S.target) .. perSecond()
	statsText.Text = "Zkontrolováno " .. count(S.checked, "server", "servery", "serverů")
		.. " · " .. count(S.hops, "přesun", "přesuny", "přesunů")
	stolenText.Text = "FullSteal ukradl " .. count(S.stolen, "brainrot", "brainroty", "brainrotů")
	recordText.Text = S.record and "Nejlepší cestou: " .. S.record.name .. " " .. money(S.record.value) .. perSecond() or ""
end

function valueOf(item)
	return item[S.metric == "price" and "price" or "income"] or 0
end

function showBest(list)
	local best = list[1]
	local mark = best and table.concat({ #list, best.name, valueOf(best), best.owner, S.target, S.metric }, "|") or "none"
	if mark == shownBest then
		return
	end
	shownBest = mark
	goalText.Text = "CÍL " .. money(S.target) .. perSecond()
	if best then
		local value = valueOf(best)
		local detail = {}
		if best.mutation then
			detail[1] = best.mutation
		end
		if best.traits > 0 then
			detail[#detail + 1] = count(best.traits, "trait", "traity", "traitů")
		end
		detail[#detail + 1] = "má ho " .. best.owner
		bestName.Text = best.name
		bestValue.Text = "$" .. money(value) .. perSecond()
		bestDetail.Text = table.concat(detail, " · ")
		local reached = value >= S.target
		tween(goalFill, 0.5, {
			Size = UDim2.fromScale(math.clamp(value / S.target, 0.02, 1), 1),
			BackgroundColor3 = reached and C.gold or C.blue,
		})
		tween(bestEdge, 0.3, { Color = reached and C.gold or C.line })
	else
		bestName.Text = "Žádný brainrot"
		bestValue.Text = "–"
		bestDetail.Text = "V cizích základnách teď nic není"
		goalFill.Size = UDim2.fromScale(0, 1)
		bestEdge.Color = C.line
	end
	for i, row in ipairs(rankRows) do
		local item = list[i + 1]
		row.line.Visible = item ~= nil
		if item then
			row.name.Text = (item.mutation and item.mutation .. " " or "") .. item.name
			row.value.Text = "$" .. money(valueOf(item)) .. perSecond()
		end
	end
end

function on.tab(index, instant)
	S.ui.tab = index
	tween(tabMark, instant and 0 or 0.25, { Position = UDim2.fromOffset(2 + (index - 1) * tabWidth, 2) })
	for i, part in ipairs(tabParts) do
		local active = i == index
		part.image.ImageColor3 = active and C.mint or C.mute
		part.caption.TextColor3 = active and C.text or C.mute
		if active and not part.page.Visible and not instant then
			part.page.Position = UDim2.fromOffset(18, 2)
			tween(part.page, 0.25, { Position = PAGE_AT })
		end
		part.page.Visible = active
	end
	if index == 3 then
		paintSetup()
	end
end

local change = 0
function setOpen(open, instant)
	change += 1
	local current = change
	opened = open
	S.ui.min = not open
	local from, to = open and bubble or window, open and window or bubble
	local fromScale, toScale = open and bubbleScale or windowScale, open and windowScale or bubbleScale
	if instant then
		from.Visible = false
		toScale.Scale = baseScale
	else
		tween(fromScale, 0.16, { Scale = baseScale * 0.3 }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		task.delay(0.16, function()
			if change == current and me.alive then
				from.Visible = false
			end
		end)
		toScale.Scale = baseScale * 0.4
		tween(toScale, 0.32, { Scale = baseScale }, Enum.EasingStyle.Back)
	end
	to.Visible = true
	animateBar()
	animateDot(shown.kind)
end

-- Tažení prstem i myší. Krátké klepnutí bez pohybu zavolá onTap.
local function draggable(handle, object, onTap)
	local held, start, origin, moved
	track(handle.InputBegan:Connect(function(input)
		local kind = input.UserInputType
		if not held and (kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.MouseButton1) then
			held, start, origin, moved = input, input.Position, object.Position, false
		end
	end))
	track(UserInputService.InputChanged:Connect(function(input)
		if not held then
			return
		end
		local mouse = held.UserInputType == Enum.UserInputType.MouseButton1
			and input.UserInputType == Enum.UserInputType.MouseMovement
		if input == held or mouse then
			local delta = input.Position - start
			if moved or delta.Magnitude > 7 then
				moved = true
				moveTo(object, origin.X.Offset + delta.X, origin.Y.Offset + delta.Y)
			end
		end
	end))
	track(UserInputService.InputEnded:Connect(function(input)
		if not held or input ~= held and input.UserInputType ~= held.UserInputType then
			return
		end
		held = nil
		if moved then
			local w, h = screenSize()
			place.x, place.y = object.Position.X.Offset / w, object.Position.Y.Offset / h
			S.ui.x, S.ui.y = place.x, place.y
			moveTo(object == window and bubble or window, place.x * w, place.y * h)
			save()
		elseif onTap then
			onTap()
		end
	end))
end
draggable(header, window)
draggable(bubble, bubble, function()
	setOpen(true)
	save()
end)
track(minimizeButton.Activated:Connect(function()
	setOpen(false)
	save()
end))
track(gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout))
end

---------------------------------------------------------------- čtení brainrotů (jen paměť klienta)
local data, report, diagnose, shareReport, scan
do

--[[ Hra posílá obsah základen klientovi a drží ho v tabulkách v paměti. Odtud se jen čte:
     nevolají se funkce hry a nic se nepřepisuje. ]]

-- Najde v paměti tabulku s daným klíčem, která má v testu nejvíc bodů.
local function findTable(key, test)
	local best, top = nil, 0
	local function consider(candidate)
		if type(candidate) == "table" and rawget(candidate, key) ~= nil then
			local ok, points = pcall(test, candidate)
			if ok and points and points > top then
				best, top = candidate, points
			end
		end
	end
	if type(filtergc) == "function" then
		local ok, found = pcall(filtergc, "table", { Keys = { key } }, false)
		for _, candidate in pairs(ok and type(found) == "table" and found or {}) do
			consider(candidate)
		end
	end
	if not best and type(getgc) == "function" then
		local ok, all = pcall(getgc, true)
		local clock = os.clock()
		for i = 1, ok and type(all) == "table" and #all or 0 do
			consider(all[i])
			if i % 2000 == 0 and os.clock() - clock > 0.004 then
				task.wait() -- po kouskách, ať hra neseká
				clock = os.clock()
			end
		end
	end
	return best
end

-- Obsah základny drží její kanál pod CacheTable.
local function plotData(channel)
	local cache = type(channel) == "table" and rawget(channel, GAME.Cache)
	return type(cache) == "table" and cache or nil
end

local function listOf(content)
	for _, key in ipairs(GAME.Lists) do
		local list = rawget(content, key)
		if type(list) == "table" then
			return list
		end
	end
	return {}
end

local function quality(channel)
	local content = plotData(channel)
	return content and (next(listOf(content)) ~= nil and 2 or 1) or 0
end

-- Hlavní cesta: živou tabulku každé základny drží posluchač jejího RemoteEventu v Synchronizeru.
local function fromListeners(plots, channels)
	local packages = ReplicatedStorage:FindFirstChild("Packages")
	local synchronizer = packages and packages:FindFirstChild("Synchronizer")
	if not synchronizer or type(getconnections) ~= "function" or type(debug.getupvalues) ~= "function" then
		return
	end
	for _, remote in ipairs(synchronizer:GetDescendants()) do
		local name = remote.Name
		if remote:IsA("RemoteEvent") and table.find(plots, name) then
			local ok, listeners = pcall(getconnections, remote.OnClientEvent)
			local best = 0
			for _, connection in pairs(ok and type(listeners) == "table" and listeners or {}) do
				pcall(function()
					for _, value in pairs(debug.getupvalues(connection.Function)) do
						for _, channel in ipairs(type(value) == "table" and { value, rawget(value, name) } or {}) do
							local score = quality(channel)
							if score > best then
								channels[name], best = channel, score
							end
						end
					end
				end)
			end
		end
	end
end

local registry, searching, searchedAt, pause = nil, false, -10, 1.5
local function findChannels(plots)
	local channels = {}
	pcall(fromListeners, plots, channels)
	local complete = true
	for _, name in ipairs(plots) do
		complete = complete and channels[name] ~= nil
	end
	if complete then
		return channels
	end

	-- co chybí, dohledá se v paměti: tabulka, která má jako klíče názvy základen
	local function points(candidate)
		local n = 0
		for _, name in ipairs(plots) do
			n += quality(rawget(candidate, name))
		end
		return n
	end
	if registry and points(registry) == 0 then
		registry = nil
	end
	if not registry and not searching and os.clock() - searchedAt >= pause then
		searching = true
		for i = 1, math.min(3, #plots) do
			registry = findTable(plots[i], points)
			if registry then
				break
			end
		end
		searching, searchedAt = false, os.clock()
		pause = registry and 1.5 or math.min(pause * 2, 60) -- marné hledání se opakuje čím dál řidčeji
	end
	for _, name in ipairs(plots) do
		if channels[name] == nil and registry then
			channels[name] = rawget(registry, name)
		end
	end
	return next(channels) ~= nil and channels or nil
end

-- Ceník hry: Datas.Animals (Generation, Price), Datas.Mutations (Modifier), Datas.Traits (MultiplierModifier).
local PRICE_FIELDS = { Animals = "Generation", Mutations = "Modifier", Traits = "MultiplierModifier" }
local dataAt
data, dataAt = {}, -10
local function loadData(samples)
	if data.Animals and data.Mutations and data.Traits or os.clock() - dataAt < 1 then
		return
	end
	dataAt = os.clock()
	local folder = ReplicatedStorage:FindFirstChild("Datas")
	for name, field in pairs(PRICE_FIELDS) do
		local module = folder and folder:FindFirstChild(name)
		if module and not data[name] then
			local ok, content = pcall(require, module)
			if not (ok and type(content) == "table") and type(setthreadidentity) == "function" then
				local identity = type(getthreadidentity) == "function" and getthreadidentity() or 8
				pcall(setthreadidentity, 2)
				ok, content = pcall(require, module)
				pcall(setthreadidentity, identity)
			end
			data[name] = ok and type(content) == "table" and content or nil
		end
		local sample = samples[name]
		if not data[name] and sample then
			data[name] = findTable(sample, function(candidate)
				local entry = rawget(candidate, sample)
				return type(entry) == "table" and tonumber(rawget(entry, field)) and 1 or 0
			end)
		end
	end
end

local function traitNames(traits)
	local names = {}
	if type(traits) == "table" then
		for key, value in pairs(traits) do
			names[#names + 1] = type(value) == "string" and value or tostring(key)
		end
	elseif type(traits) == "string" then
		for name in string.gmatch(string.gsub(traits, "[%[%]{}\"]", ""), "[^,;|]+") do
			names[#names + 1] = plain(name)
		end
	end
	return names
end

-- Výdělek = základ x (1 + mutace + traity), trait Sleepy ho půlí.
local function appraise(record, owner, plot, slot, content)
	local entry = data.Animals[record.Index]
	if type(entry) ~= "table" then
		return nil
	end
	local factor, sleepy = 1, 1
	local mutation = record.Mutation
	if type(mutation) ~= "string" or mutation == "" or mutation == "None" then
		mutation = nil
	else
		local bonus = data.Mutations and (data.Mutations[mutation] or data.Mutations[(string.gsub(mutation, " ", ""))])
		factor += type(bonus) == "table" and tonumber(bonus.Modifier) or 0
	end
	local traits = traitNames(record.Traits)
	for _, name in ipairs(traits) do
		local bonus = data.Traits and data.Traits[name]
		if name == GAME.SleepyTrait then
			sleepy = 0.5
		else
			factor += type(bonus) == "table" and tonumber(bonus.MultiplierModifier) or 0
		end
	end
	local base = tonumber(entry.Generation)
	return {
		index = tostring(record.Index),
		name = plain(entry.DisplayName or record.Index),
		income = base and base * factor * sleepy,
		price = tonumber(entry.Price),
		mutation = mutation,
		traits = #traits,
		owner = owner.name,
		ownerId = owner.id,
		plot = plot,
		slot = slot,
		content = content,
		thief = record.Steal, -- kdo ho zrovna odnáší
	}
end

local function ownerOf(value)
	if typeof(value) == "Instance" then
		return { name = value.Name, id = value:IsA("Player") and value.UserId or nil }
	elseif type(value) == "table" then
		return { name = tostring(value.Name or value.UserId or "?"), id = tonumber(value.UserId) }
	elseif type(value) == "number" then
		local player = Players:GetPlayerByUserId(value)
		return { name = player and player.Name or tostring(value), id = value }
	elseif type(value) == "string" and value ~= "" and value ~= "..." then
		local player = Players:FindFirstChild(value)
		return { name = value, id = player and player:IsA("Player") and player.UserId or nil }
	end
	return nil
end

-- Když data nejdou přečíst, uloží jejich strukturu (jen názvy polí), aby šel skript rychle opravit.
function diagnose(info)
	local lines = {
		"[Brainrot Joiner] diagnostika " .. VERSION .. ", verze hry " .. tostring(game.PlaceVersion),
		"základny " .. info.plots .. ", s majitelem " .. info.owned .. ", s brainroty " .. info.loaded,
		"filtergc " .. type(filtergc) .. ", getgc " .. type(getgc) .. ", getconnections " .. type(getconnections),
		"Animals " .. type(data.Animals) .. ", Mutations " .. type(data.Mutations) .. ", Traits " .. type(data.Traits),
	}
	local function add(title, value)
		local names = {}
		for key, inner in next, type(value) == "table" and value or {} do
			names[#names + 1] = tostring(key) .. ":" .. typeof(inner)
		end
		lines[#lines + 1] = title .. " " .. typeof(value) .. " { " .. table.concat(names, ", ", 1, math.min(#names, 15)) .. " }"
	end
	local folder = workspace:FindFirstChild(GAME.Plots)
	local plot = folder and folder:GetChildren()[1]
	if plot then
		pcall(function()
			for _, connection in ipairs(getconnections(ReplicatedStorage:FindFirstChild(plot.Name, true).OnClientEvent)) do
				for _, value in pairs(debug.getupvalues(connection.Function)) do
					add("posluchač", value)
				end
			end
		end)
		findTable(plot.Name, function(candidate)
			add("paměť", rawget(candidate, plot.Name))
			return 1
		end)
	end
	report = table.concat(lines, "\n")
	warn(report)
	if hasFiles then
		pcall(writefile, FOLDER .. "/diagnostika.txt", report)
	end
end

-- Zkopíruje diagnostiku, aby šla rovnou vložit do zprávy, a vrátí, kde ji hráč najde.
function shareReport()
	if report and type(setclipboard) == "function" and pcall(setclipboard, report) then
		return "popis chyby máš ve schránce"
	end
	return report and hasFiles and "popis chyby je v diagnostika.txt" or "popis chyby je v konzoli"
end

-- Vrátí seznam brainrotů cizích hráčů od nejlepšího a souhrn o tom, co se povedlo přečíst.
function scan()
	local info = { plots = 0, owned = 0, loaded = 0 }
	local folder = workspace:FindFirstChild(GAME.Plots)
	local plots = {}
	for _, plot in ipairs(folder and folder:GetChildren() or {}) do
		plots[#plots + 1] = plot.Name
	end
	info.plots = #plots
	local channels = #plots > 0 and findChannels(plots)
	if not channels then
		return nil, info
	end
	local found, samples = {}, {}
	for _, name in ipairs(plots) do
		local content = plotData(channels[name])
		local owner = content and ownerOf(rawget(content, GAME.Owner))
		-- základny lidí, kteří už odešli, se nepočítají
		if owner and (owner.id and Players:GetPlayerByUserId(owner.id) or Players:FindFirstChild(owner.name)) then
			local amount = 0
			for slot, record in next, listOf(content) do
				if type(record) == "table" and record.Index ~= nil then
					amount += 1
					samples.Animals = samples.Animals or record.Index
					if type(record.Mutation) == "string" and record.Mutation ~= "" and record.Mutation ~= "None" then
						samples.Mutations = record.Mutation
					end
					samples.Traits = samples.Traits or traitNames(record.Traits)[1]
					local machine = record.Machine
					if not (type(machine) == "table" and machine.Active) then
						found[#found + 1] = { record, owner, name, slot, content }
					end
				end
			end
			if owner.id == LocalPlayer.UserId then
				info.home = name
			else
				info.owned += 1
				info.loaded += amount > 0 and 1 or 0
			end
		end
	end
	loadData(samples)
	info.priced = data.Mutations ~= nil and data.Traits ~= nil
	if not data.Animals then
		return nil, info
	end
	local list = {}
	for _, entry in ipairs(found) do
		local item = appraise(table.unpack(entry))
		if item and item.plot == info.home then
			if not info.mine or valueOf(item) > valueOf(info.mine) then
				info.mine = item
			end
		elseif item then
			list[#list + 1] = item
		end
	end
	table.sort(list, function(a, b)
		return valueOf(a) > valueOf(b)
	end)
	return list, info
end
end

---------------------------------------------------------------- úlohy (vždy běží nejvýš jedna)

local jobId = 0
local current -- název běžící úlohy
local function running(id)
	return me.alive and jobId == id
end

local function sleep(id, seconds)
	local begin = os.clock()
	while running(id) and os.clock() - begin < seconds do
		task.wait(math.min(0.2, seconds))
	end
	return running(id)
end

-- Zastaví všechno a nechá na obrazovce důvod.
local function halt(kind, title, detail)
	jobId += 1
	current = nil
	S.auto, S.full = false, false
	paintAuto("off")
	paintHop(false)
	status(kind, title, detail)
	save()
end

---------------------------------------------------------------- přepnutí serveru

local requestFn = type(request) == "function" and request or type(http_request) == "function" and http_request or nil

-- Seznam serverů je jen záloha, běžně jiný server vybírá Roblox.
local function nextServer(id, placeId)
	while running(id) do
		local free, age = {}, os.time() - (tonumber(S.listed) or 0)
		for _, server in ipairs(age < 90 and S.servers or {}) do
			if server[1] ~= game.JobId and not S.visited[server[1]] then
				free[#free + 1] = server
			end
		end
		if #free > 0 then
			return free[math.random(#free)]
		elseif age < 90 and #(S.servers or {}) > 1 then
			S.visited = { [game.JobId] = os.time() } -- celý seznam je zkontrolovaný, začíná se znovu
		elseif age < LIST_PAUSE then
			status("retry", "Čekám na seznam serverů", LIST_PAUSE - age .. " s · limit Robloxu", LIST_PAUSE)
			task.wait(0.25)
		else
			S.listed = os.time()
			save() -- limit musí platit i na dalším serveru nebo po novém spuštění
			status("work", "Hledám volný server", "stahuju seznam serverů", true)
			local _, body = limited(12, function()
				local url = string.format(
					"https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Desc&excludeFullGames=true&limit=100",
					placeId
				)
				return requestFn and not S.viaGame and requestFn({ Url = url, Method = "GET" }).Body or game:HttpGet(url)
			end)
			local ok, answer = pcall(function()
				return HttpService:JSONDecode(body).data
			end)
			S.servers = {}
			for _, server in ipairs(ok and type(answer) == "table" and answer or {}) do
				S.servers[#S.servers + 1] = { server.id, server.playing, server.maxPlayers }
			end
			if #S.servers == 0 then
				S.viaGame = not S.viaGame -- příště druhým způsobem
			end
		end
	end
	return nil
end

--[[ Hra vyhodí každého, koho na server přivede teleport ze skriptu („This teleport couldn't be
     verified“), a chce, aby se lidé připojovali normálně. Proto se tu neteleportuje. Roblox dostane
     obyčejnou žádost o připojení, jakou posílají jeho vlastní tlačítka. S.way říká jak:
       1 = žádost aplikaci Roblox (jako Switch Server v menu)
       2 = odkaz na server
       3 = žádost a potom zavření hry, kdyby ji aplikace vyřídila až po odchodu
       4 = nic z toho nejde, server přepne hráč v menu Robloxu ]]
hub.flight = hub.flight or 0 -- do kdy se nesmí poslat další žádost, platí i pro znovu spuštěný skript
local function join(placeId, server)
	return limited(5, function()
		if type(setthreadidentity) == "function" then
			setthreadidentity(8) -- tyhle funkce smí volat jen vlákno s právy Robloxu
		end
		if S.way == 2 then
			game:GetService("LinkingService"):OpenUrl(
				string.format("roblox://experiences/start?placeId=%d&gameInstanceId=%s", placeId, server[1])
			)
			return
		end
		game:GetService("ExperienceService"):LaunchExperience({
			placeId = placeId,
			gameInstanceId = server and server[1],
			gameIdToExclude = not server and game.JobId or nil,
		})
		if S.way == 3 then
			task.wait(0.5)
			game:Shutdown()
		end
	end)
end

local function firstWay()
	S.way, S.repeats, S.blocked, S.list = S.good or 1, 0, nil, nil
end

local function hop(id)
	S.visited[game.JobId] = os.time()
	-- ve Steal a Brainrot se vždy jde do hlavní hry, i z Trade Plazy a dalších vedlejších míst
	local placeId = game.GameId == GAME.Universe and GAME.RootPlace or game.PlaceId
	while running(id) and os.clock() < hub.flight do
		status("work", "Přepínám server", "čekám na předchozí pokus", true)
		task.wait(0.1)
	end
	while running(id) and S.way < 4 do
		local server
		if S.list or S.way == 2 then
			server = nextServer(id, placeId)
			if not server or not running(id) then
				return -- mezitím se spustilo něco jiného
			end
			S.visited[server[1]] = os.time()
		end
		S.resume = { at = os.time(), from = game.JobId, to = server and server[1] }
		arm()
		save()
		hub.flight = os.clock() + SWITCH_TIME
		status("work", "Přepínám server", server and "server " .. server[2] .. "/" .. server[3] or "Roblox vybírá jiný", true)
		local ok, problem = join(placeId, server)
		if not running(id) then
			return
		elseif ok or problem == "timeout" then
			if not sleep(id, SWITCH_TIME) then
				return
			end
			-- hra pořád běží, takže to nevyšlo; když to vyjde, zavře se a skript skončí u čekání
		else
			hub.flight = 0
			warn("[Brainrot Joiner] přepnutí serveru " .. S.way .. ": " .. tostring(problem))
			S.blocked = S.blocked or S.way == 1 or nil
		end
		S.resume = nil
		if server then
			S.visited[server[1]] = nil -- nedostal jsem se tam, takže zkontrolovaný není
		end
		if S.good and S.way > 1 then
			S.good, S.way = nil, 1 -- co fungovalo minule, už nefunguje: znovu od začátku
		else
			S.good, S.way = nil, S.way == 2 and S.blocked and 4 or S.way + 1
		end
	end
	if running(id) then
		S.resume = { from = game.JobId }
		save()
		status("retry", "Přepni server sám", "menu Robloxu > Switch Server")
	end
end

---------------------------------------------------------------- kontrola serveru a hlídání hráče

-- found = splňuje cíl, no = nesplňuje, unknown = data nejdou přečíst, noplots = místo bez základen
local function inspect(id)
	local begin, seen, last, stable = os.clock(), nil, -1, 0
	while running(id) do
		local list, info = scan()
		local now, people = os.clock(), #Players:GetPlayers()
		if not game:IsLoaded() and now - me.started < 90 then
			begin = now -- hra se ještě načítá, čas na čtení neběží
		end
		if list then
			seen = seen or now
			showBest(list)
			local best = list[1]
			if best and valueOf(best) > (S.record and S.record.value or 0) then
				S.record = { name = best.name, value = valueOf(best) }
			end
			if best and valueOf(best) >= S.target then
				return "found", best
			end
			stable = #list == last and stable + 1 or 0
			last = #list
			-- hotovo je hned, jak dorazí základny všech ostatních; na prázdnou se počká jen chvilku
			local complete = info.priced and info.owned >= people - 1 and (info.loaded >= info.owned or now - seen > 1.5)
			if stable >= 3 and (complete or now - seen > 5) and (last > 0 or info.mine or people < 4) then
				return "no", best
			end
		elseif info.plots == 0 and now - begin > 8 and game.PlaceId ~= GAME.RootPlace then
			return "noplots"
		end
		if now - begin > 25 then
			pcall(diagnose, info) -- plný server bez jediného brainrotu znamená změněná data
			return "unknown"
		end
		status("work", "Kontroluju brainroty", list and "nalezeno " .. #list .. " · základny " .. info.loaded .. "/" .. info.owned
			or info.plots == 0 and "čekám, až se načtou základny"
			or "čtu data základen", true)
		task.wait(0.1)
	end
	return nil
end

-- Nese hráč (jinak já) ukradený brainrot? Hra to píše do atributů hráče.
local function carrying(player)
	for _, name in ipairs(GAME.Carrying) do
		if (player or LocalPlayer):GetAttribute(name) then
			return true
		end
	end
	return false
end

-- Hlídá nález. Vrátí true, když je pryč a má se hledat dál.
local function guard(id, best)
	paintAuto("found")
	badge.Text = money(valueOf(best)) .. perSecond()
	badge.TextColor3 = C.gold
	badge.Visible = true
	save()
	local gone
	while running(id) do
		local list, info = scan()
		local top = list and list[1]
		if top and valueOf(top) >= S.target then
			best, gone = top, nil
			showBest(list)
			badge.Text = money(valueOf(best)) .. perSecond()
			status("found", best.name .. " " .. money(valueOf(best)) .. perSecond(), "hlídám hráče " .. best.owner)
		elseif info.mine and info.mine.index == best.index and valueOf(info.mine) >= S.target then
			halt("found", "Máš ho! " .. best.name, "Je ve tvé základně, hledání skončilo")
			return false
		elseif list and not carrying() then
			gone = gone or os.clock()
			local present = best.ownerId and Players:GetPlayerByUserId(best.ownerId) or Players:FindFirstChild(best.owner)
			local left = math.ceil((present and 15 or 3) - (os.clock() - gone))
			if left <= 0 then
				badge.Visible = false
				return true
			end
			status("retry", present and "Brainrot už tu není" or best.owner .. " odešel", "za " .. left .. " s hledám dál")
		end
		sleep(id, 1)
	end
	return false
end

---------------------------------------------------------------- záznam krádeže (kdyby se něco zaseklo, je v něm proč)

local DIARY_FILE = FOLDER .. "/zaznam.txt"
local diary = {}
local function note(...)
	diary[#diary + 1] = string.format("%.1f ", os.clock() - me.started) .. string.format(...)
	if #diary > 300 then
		table.remove(diary, 1)
	end
end

local function at(vector)
	return string.format("(%.0f %.0f %.0f)", vector.X, vector.Y, vector.Z)
end

local function diaryHead()
	return "Brainrot Joiner " .. VERSION .. ", verze hry " .. tostring(game.PlaceVersion) .. "\n"
end

local function saveDiary()
	if hasFiles and #diary > 0 then
		pcall(writefile, DIARY_FILE, diaryHead() .. table.concat(diary, "\n"))
	end
end

---------------------------------------------------------------- mapa: základny, patra, dveře, žebříky

local FLOOR_NAMES = { "First", "Second", "Third", "Fourth", "Fifth" }

local function flat(vector)
	return Vector2.new(vector.X, vector.Z).Magnitude
end

local function plotOf(name)
	local folder = workspace:FindFirstChild(GAME.Plots)
	return folder and folder:FindFirstChild(name or "")
end

-- Patro podle výšky: poslední, jehož stojany nejsou výš.
local function floorOf(base, y)
	local floor = 1
	for i, height in ipairs(base.floors) do
		if y > height - 3 then
			floor = i
		end
	end
	return floor
end

--[[ Změří základnu ve hře: kde stojí stojany, kolik má pater, kde má které patro dveře a kde je žebřík.
     Nic není napsané napevno, takže to sedí na základnu s jedním, dvěma i více patry. ]]
local function survey(name)
	local plot = plotOf(name)
	local podiums = plot and plot:FindFirstChild(GAME.Podiums)
	local heights, places = {}, {}
	for _, podium in ipairs(podiums and podiums:GetChildren() or {}) do
		if podium:IsA("PVInstance") then
			places[#places + 1] = podium:GetPivot().Position
			heights[#heights + 1] = places[#places].Y
		end
	end
	if #places == 0 then
		return nil
	end
	local base = { plot = plot, slots = #places, floors = {}, doors = {}, ladders = {} }
	table.sort(heights)
	for _, y in ipairs(heights) do
		if #base.floors == 0 or y - base.floors[#base.floors] > 8 then
			base.floors[#base.floors + 1] = y
		end
	end
	local sum, n = Vector3.zero, 0
	for _, place in ipairs(places) do
		if floorOf(base, place.Y) == 1 then
			sum += place
			n += 1
		end
	end
	base.middle = sum / n + Vector3.new(0, 3, 0) -- prostředek přízemí

	local lasers = plot:FindFirstChild(GAME.Lasers)
	for _, part in ipairs(lasers and lasers:GetDescendants() or {}) do
		if part:IsA("BasePart") then
			local floor = part.Name == "Main" and 1 or tonumber(part:GetAttribute("Floor"))
			for i, word in ipairs(FLOOR_NAMES) do
				floor = floor or (string.find(part.Name, word, 1, true) or string.find(part.Parent.Name, word, 1, true)) and i or nil
			end
			base.doors[#base.doors + 1] = { part = part, floor = floor or floorOf(base, part.Position.Y) }
		end
	end

	for _, object in ipairs(plot:GetDescendants()) do
		local ladder = object:IsA("TrussPart") or string.find(string.lower(object.Name), "ladder", 1, true)
		if ladder and (object:IsA("BasePart") or object:IsA("Model")) then
			local frame, size
			if object:IsA("Model") then
				frame, size = object:GetBoundingBox()
			else
				frame, size = object.CFrame, object.Size
			end
			local right, up, look = frame.RightVector, frame.UpVector, frame.LookVector
			local x = (math.abs(right.X) * size.X + math.abs(up.X) * size.Y + math.abs(look.X) * size.Z) / 2
			local y = (math.abs(right.Y) * size.X + math.abs(up.Y) * size.Y + math.abs(look.Y) * size.Z) / 2
			local z = (math.abs(right.Z) * size.X + math.abs(up.Z) * size.Y + math.abs(look.Z) * size.Z) / 2
			if y > 4 then
				local center = frame.Position
				base.ladders[#base.ladders + 1] = { x = center.X, z = center.Z, rx = x, rz = z, low = center.Y - y, high = center.Y + y }
			end
		end
	end
	return base
end

-- Dveře, kterými se na patro chodí. Do vyšších pater vedou schody zvenku, přízemí se jich netýká.
local function doorsTo(base, floor)
	local list = {}
	for _, door in ipairs(base.doors) do
		if door.floor == floor or door.floor > 1 and door.floor < floor then
			list[#list + 1] = door
		end
	end
	return list
end

-- Kolik sekund zbývá do odemčení patra. 0 = otevřeno.
local function lockOf(base, content, floor)
	local left, now = 0, workspace:GetServerTimeNow()
	for i = math.min(floor, 2), floor do
		local ends = rawget(content, GAME.LockEnd .. FLOOR_NAMES[i] .. "Floor")
		left = math.max(left, (tonumber(ends) or 0) - now)
	end
	for _, door in ipairs(doorsTo(base, floor)) do
		if door.part.CanCollide then
			left = math.max(left, 1)
		end
	end
	return left
end

-- Místo na ulici přede dveřmi přízemí.
local function gateOf(base)
	for _, door in ipairs(base.doors) do
		if door.floor == 1 then
			local out = door.part.Position - base.middle
			return base.middle + Vector3.new(out.X, 0, out.Z) + Vector3.new(out.X, 0, out.Z).Unit * 7
		end
	end
	return base.middle
end

-- Je místo uvnitř základny, na jejích schodech nebo na patře?
local function insideOf(base, position)
	local gate = gateOf(base) - base.middle
	local way = position - base.middle
	local out = Vector3.new(gate.X, 0, gate.Z)
	local depth = out.Magnitude > 1 and out.Unit:Dot(way) or 0
	return flat(way) < 60 and (depth < out.Magnitude - 4 or way.Y > 8)
end

-- Volné místo v uličce vedle stojanu.
local function asideOf(base, spot)
	local out = gateOf(base) - base.middle
	out = Vector3.new(out.X, 0, out.Z)
	out = out.Magnitude > 1 and out.Unit or Vector3.new(1, 0, 0)
	local side = base.middle + out * out:Dot(spot - base.middle) - spot
	side = Vector3.new(side.X, 0, side.Z)
	return spot + (side.Magnitude > 1 and side.Unit or out) * 6
end

---------------------------------------------------------------- mapa: vlastní hledání cesty
local CELL, measured, avoid, keyOf, senses, explore, beforeDoor
do

--[[ Cestu běžně spočítá navigace Robloxu. Když ji nenajde (třeba přes zamčené dveře) nebo se na ní postava
     zasekne, najde se vlastní: paprsek dolů změří podlahu, koule o velikosti postavy ověří, že se mezi dvěma
     místy dá projít, a nad tím se hledá nejkratší cesta (A*) i po schodech, žebříku a přes nízké překážky.
     Dveře se berou jako průchozí, čeká se u nich zvlášť. Co se jednou změří, platí na celý server. ]]

local SHIFT
CELL, SHIFT = 2, 0.3 -- hustota měření; posun, aby paprsky nemířily přesně do spár mezi díly
local STEP, JUMP, FALL = 2, 5.5, 45 -- co postava vyjde, vyskočí a odkud smí seskočit
local HEART = Vector3.new(0, 3.1, 0) -- střed postavy nad podlahou
local SIDES = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
measured, avoid = {}, {}

function keyOf(x, y, z)
	return ((math.round(x / CELL) + 2048) * 4096 + math.round(z / CELL) + 2048) * 4096 + math.round(y / 4) + 2048
end

-- Měří se jen to, co postavě opravdu překáží: hráči a dveře ne.
function senses()
	local params = RaycastParams.new()
	params.RespectCanCollide = true
	local ignored = {}
	for _, player in ipairs(Players:GetPlayers()) do
		ignored[#ignored + 1] = player.Character
	end
	local folder = workspace:FindFirstChild(GAME.Plots)
	for _, plot in ipairs(folder and folder:GetChildren() or {}) do
		ignored[#ignored + 1] = plot:FindFirstChild(GAME.Lasers)
	end
	params.FilterDescendantsInstances = ignored
	pcall(function()
		params.CollisionGroup = LocalPlayer.Character.HumanoidRootPart.CollisionGroup
	end)
	return params
end

local function floorBelow(params, x, y, z, depth)
	local hit = workspace:Raycast(Vector3.new(x, y, z), Vector3.new(0, -depth, 0), params)
	return hit and hit.Normal.Y > 0.5 and hit.Position.Y or nil
end

-- Projde tudy postava? Koule nehlásí stěnu, které se dotýká už na začátku, proto se hlídá i paprskem.
local function clear(params, from, way, size, careful)
	return way.Magnitude < 0.01
		or not workspace:Spherecast(from, size, way, params) and not (careful and workspace:Raycast(from, way, params))
end

-- Kam se dá z místa udělat krok, seskočit nebo vyskočit.
local function probe(params, node)
	local from = Vector3.new(node.x, node.y, node.z) + HEART
	local list = {}
	local careful = node.cost < 8 -- u začátku cesty může postava stát těsně u zdi
	local function free(start, way)
		return clear(params, start, way, 1.4, careful)
	end
	local function add(x, y, z, jump)
		local cost = (Vector3.new(x, y, z) + HEART - from).Magnitude + (jump and 8 or 0)
		list[#list + 1] = { x = x, y = y, z = z, jump = jump, cost = cost }
	end
	for dx = -1, 1 do
		for dz = -1, 1 do
			local x, z = node.x + dx * CELL, node.z + dz * CELL
			local y = (dx ~= 0 or dz ~= 0) and floorBelow(params, x, node.y + STEP, z, STEP + FALL)
			local passed = false
			if y then
				local drop = node.y - y
				local to = Vector3.new(x, drop > STEP and node.y or y, z) + HEART
				passed = free(from, to - from) and (drop <= STEP or free(to, Vector3.new(0, -drop, 0)))
				if passed then
					add(x, y, z)
				end
			end
			if not passed and (dx == 0) ~= (dz == 0) then
				-- výskok na vyšší místo, nebo přeskok nízké překážky
				local top = floorBelow(params, x, node.y + JUMP, z, JUMP - STEP)
				local rise = Vector3.new(0, top and top - node.y or 2.5, 0) -- přeskočí nejvýš 4 study
				if free(from, rise) then
					if top and free(from + rise, Vector3.new(x - node.x, 0, z - node.z)) then
						add(x, top, z, true)
					elseif not top then
						for far = 2, 4 do
							local fx, fz = node.x + dx * CELL * far, node.z + dz * CELL * far
							local landing = floorBelow(params, fx, node.y + STEP, fz, STEP * 2)
							local over = Vector3.new(fx - node.x, 0, fz - node.z)
							if landing and free(from + rise, over) and free(from + rise + over, -rise) then
								add(fx, landing, fz, true)
								break
							end
						end
					end
				end
			end
		end
	end
	for _, step in ipairs(list) do
		step.cost *= 1 + math.max(8 - #list, 0) * 0.08 -- kraj je dražší, cesta se drží dál od zdí
	end
	return list
end

-- Halda: nejslibnější místo je vždy první.
local function push(heap, node)
	local i = #heap + 1
	while i > 1 and heap[math.floor(i / 2)].f > node.f do
		heap[i] = heap[math.floor(i / 2)]
		i = math.floor(i / 2)
	end
	heap[i] = node
end

local function pop(heap)
	local top, last = heap[1], table.remove(heap)
	local size, i = #heap, 1
	while size > 0 do
		local child = i * 2
		if child < size and heap[child + 1].f < heap[child].f then
			child += 1
		end
		if child > size or heap[child].f >= last.f then
			heap[i] = last
			break
		end
		heap[i] = heap[child]
		i = child
	end
	return top
end

-- Narovná cestu: kde je mezi dvěma body rovně a volno, body mezi nimi vynechá.
local function straighten(params, points)
	local function level(i, j)
		local a, b = points[i].Position, points[j].Position
		for k = i + 1, j do
			if math.abs(points[k].Position.Y - a.Y) > 0.7 or points[k].Action == Enum.PathWaypointAction.Jump or points[k].climb then
				return false
			end
		end
		local way = b - a
		if way.Magnitude > 90 or not clear(params, a + HEART, way, 1.3, true) or not clear(params, a + HEART, way, 1.8) then
			return false
		end
		for k = 1, math.floor(way.Magnitude / 4) do
			local p = a + way.Unit * (k * 4)
			local y = floorBelow(params, p.X, p.Y + STEP, p.Z, STEP * 2)
			if not y or math.abs(y - p.Y) > 1 then
				return false
			end
		end
		return true
	end
	local result, i = { points[1] }, 1
	while i < #points do
		local ahead = math.min(48, #points - i)
		while ahead > 1 and not level(i, i + ahead) do
			ahead = math.floor(ahead / 2)
		end
		i += ahead
		result[#result + 1] = points[i]
	end
	return result
end

-- Nejkratší cesta z from tam, kde reach(místo) řekne ano. Vrací body stejné, jako dává navigace Robloxu.
function explore(id, from, target, reach, ladders)
	local params = senses()
	local heap, best = {}, {}
	local function offer(x, y, z, cost, previous, jump, via)
		local key = keyOf(x, y, z)
		local known = best[key]
		cost += avoid[key] or 0
		for _, ladder in ipairs(ladders or {}) do -- kolem žebříku se neotírat, postava by se ho chytila
			if not via and math.abs(x - ladder.x) < ladder.rx + 2.5 and math.abs(z - ladder.z) < ladder.rz + 2.5 then
				cost += 4
			end
		end
		if known and known.cost <= cost then
			return
		end
		local node = { x = x, y = y, z = z, key = key, cost = cost, previous = previous, jump = jump, via = via }
		node.f = cost + (Vector3.new(x, y, z) + HEART - target).Magnitude * 1.3
		best[key] = node
		push(heap, node)
	end
	local gx, gz = math.round(from.X / CELL), math.round(from.Z / CELL)
	for dx = -1, 1 do
		for dz = -1, 1 do
			local x, z = (gx + dx) * CELL + SHIFT, (gz + dz) * CELL + SHIFT
			local y = floorBelow(params, x, from.Y, z, 60)
			local way = Vector3.new(x - from.X, 0, z - from.Z)
			if y and clear(params, from, way, 1.2, true) then
				offer(x, y, z, way.Magnitude, nil)
			end
		end
	end
	local begin, clock, count = os.clock(), os.clock(), 0
	local most = (target - from).Magnitude * 2.5 + 150 -- dál už se nehledá
	while #heap > 0 and heap[1].f < most and count < 15000 do
		local node = pop(heap)
		if best[node.key] == node then
			count += 1
			if reach(node) then
				local points = {}
				while node do
					points[#points + 1] = { Position = Vector3.new(node.x, node.y, node.z), Action = node.jump and Enum.PathWaypointAction.Jump or Enum.PathWaypointAction.Walk, climb = node.via ~= nil }
					for i = node.via and #node.via or 0, 1, -1 do
						points[#points + 1] = { Position = node.via[i], Action = Enum.PathWaypointAction.Walk, climb = true }
					end
					node = node.previous
				end
				for i = 1, math.floor(#points / 2) do
					points[i], points[#points + 1 - i] = points[#points + 1 - i], points[i]
				end
				points = straighten(params, points)
				note("vlastní cesta: %d bodů, prošel %d míst za %.2f s", #points, count, os.clock() - begin)
				return points
			end
			local steps = measured[node.key]
			if not steps then
				steps = probe(params, node)
				measured[node.key] = steps
			end
			for _, step in ipairs(steps) do
				offer(step.x, step.y, step.z, node.cost + step.cost, node, step.jump)
			end
			for _, ladder in ipairs(ladders or {}) do
				local here = Vector3.new(node.x, node.y, node.z)
				local top = Vector3.new(ladder.x, ladder.high, ladder.z)
				for _, side in ipairs(math.abs(node.y - ladder.low) < 4 and SIDES or {}) do
					-- leze se jen ze strany, kde je nad hlavou volno až nahoru
					local foot = Vector3.new(ladder.x + side[1] * (ladder.rx + 1.6), node.y, ladder.z + side[2] * (ladder.rz + 1.6))
					if (foot - here).Magnitude < 3.2 and clear(params, here + HEART, foot - here, 1.2, true) and clear(params, foot + HEART, Vector3.new(0, ladder.high - node.y, 0), 1.4) then
						for _, exit in ipairs(SIDES) do
							local x = math.round((ladder.x + exit[1] * (ladder.rx + 3)) / CELL) * CELL + SHIFT
							local z = math.round((ladder.z + exit[2] * (ladder.rz + 3)) / CELL) * CELL + SHIFT
							local y = floorBelow(params, x, ladder.high + STEP, z, STEP + 4)
							if y and clear(params, top + HEART, Vector3.new(x, y, z) - top, 1.2, true) then
								offer(x, y, z, node.cost + ladder.high - node.y + 8, node, nil, { foot, top })
							end
						end
					end
				end
			end
			if os.clock() - clock > 0.006 then
				task.wait() -- po kouskách, ať hra neseká
				clock = os.clock()
				if not running(id) then
					return nil
				end
			end
		end
	end
	note("vlastní cesta: žádná, prošel %d míst za %.2f s", count, os.clock() - begin)
	return nil
end

-- Kudy cesta vede do dveří: vrátí místo kousek před nimi, kde se dá počkat, a zbytek cesty od nich dál.
function beforeDoor(points, doors)
	local trail = {}
	for i = 2, #points do
		local a, b = points[i - 1].Position + HEART, points[i].Position + HEART
		local steps = math.max(1, math.ceil((b - a).Magnitude))
		for k = 0, steps do
			local p = a + (b - a) * (k / steps)
			for _, door in ipairs(doors) do
				local q = door.part.CFrame:PointToObjectSpace(p)
				local size = door.part.Size / 2
				if math.abs(q.X) < size.X + 1 and math.abs(q.Y) < size.Y + 1 and math.abs(q.Z) < size.Z + 1 then
					return trail[math.max(1, #trail - 3)] or p, { table.unpack(points, i) }
				end
			end
			trail[#trail + 1] = p
		end
	end
	return nil, nil
end
end

---------------------------------------------------------------- FullSteal: dojít, vzít, odnést
local steal
do

--[[ Postava dělá jen to, co může hráč sám: chodí, skáče, leze, vezme si vlastní létací předmět a drží tlačítko
     tak dlouho, jak hra chce. Nic se neposouvá skrz zdi a držení se nezkracuje. ]]

local course -- kudy postava právě jde; nil = ovládá ji hráč
local heading = Vector3.zero

local function body()
	local character = LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if root and humanoid and humanoid.Health > 0 then
		return root, humanoid, character
	end
	return nil
end

-- Vede postavu po bodech cesty. Volá totéž co joystick, těsně před krokem fyziky, takže ho joystick nepřebije.
track(RunService.PreSimulation:Connect(function()
	local root, humanoid = body()
	if not course or not root then
		return
	elseif not running(course.id) then
		course = nil
		humanoid:Move(Vector3.zero)
		return
	end
	local point, before = course[course.at], course[course.at - 1]
	local way = (point and point.Position or course.goal) - root.Position
	local far = flat(way)
	if point then
		-- bod je hotový, když jsem u něj, nebo když jsem ho ve směru cesty minul
		local along = before and point.Position - before.Position or Vector3.zero
		local passed = far < 4 and way.X * along.X + way.Z * along.Z < 0
		if (passed or far < 0.8 + flat(root.AssemblyLinearVelocity) * 0.03) and (course.riding or math.abs(way.Y + 3) < (point.climb and 2.5 or 4.5)) then
			course.at += 1
			course.nearest = nil
		else
			-- vzdaluje se: někdo mě odhodil nebo jsem spadl, chce to novou cestu
			course.nearest = math.min(course.nearest or math.huge, way.Magnitude)
			course.lost = way.Magnitude > course.nearest + 10
		end
	end
	if far > 0.7 then
		heading = Vector3.new(way.X, 0, way.Z).Unit
	elseif way.Y < -5 then
		heading = Vector3.zero -- padá dolů na cíl; když je cíl nahoře (žebřík), drží se předchozí směr
	end
	humanoid:Move((point or far > course.stop) and heading or Vector3.zero)
	if course.jump or point and point.Action == Enum.PathWaypointAction.Jump then
		humanoid.Jump = true
		course.jump = nil
	end
end))

-- Vezme do ruky nejrychlejší předmět na cestu, pokud nějaký mám.
local function ride(humanoid, character)
	local backpack = LocalPlayer:FindFirstChild("Backpack")
	for _, word in ipairs(GAME.Rides) do
		for _, holder in ipairs({ character, backpack }) do
			for _, tool in ipairs(holder:GetChildren()) do
				if tool:IsA("Tool") and string.find(string.lower(tool.Name), word, 1, true) then
					if holder ~= character then
						humanoid:EquipTool(tool)
						note("beru předmět %s", tool.Name)
					end
					return true
				end
			end
		end
	end
	return false
end

-- Zeptá se na cestu navigace Robloxu. Ta neví, že vlastním zámkem projdu, proto to zkusí i od mých dveří.
local gate, gateDoor -- místo před mými dveřmi a jejich laser
local function ask(from, places)
	local params = senses()
	local starts = { from, gate and flat(gate - from) < 60 and gate or nil }
	if starts[2] and gateDoor and gateDoor.CanCollide then
		starts = { gate, from }
	end
	for _, start in ipairs(starts) do
		for _, place in ipairs(places) do
			local floor = workspace:Raycast(place, Vector3.new(0, -40, 0), params)
			local goal = floor and floor.Position or place
			local path = PathfindingService:CreatePath({ AgentCanClimb = true })
			local ok = pcall(path.ComputeAsync, path, start, goal)
			if ok and path.Status == Enum.PathStatus.Success then
				local points = { at = start == from and 2 or 1 }
				for i, point in ipairs(path:GetWaypoints()) do
					points[i] = { Position = point.Position, Action = point.Action, climb = point.Label == "Climb" }
				end
				note("navigace: %s do %s, %d bodů", at(start), at(goal), #points)
				return points
			end
		end
	end
	note("navigace: z %s do %s cesta není", at(from), at(places[1]))
	return nil
end

-- Cíl cesty, u kterého stačí stát na místě.
local function standing(goal)
	return function(node)
		return math.abs(goal.Y - node.y) < 8 and Vector2.new(goal.X - node.x, goal.Z - node.z).Magnitude < 2.5
	end
end

--[[ Najde cestu na trip.goal. Nejdřív celou navigací Robloxu. Když na ni nestačí a vede přes ulici do cizí
     základny nebo z ní (trip.base), jde se zatím před ni a vnitřek se cestou změří. Zbytek si skript najde sám.
     Když se na cestě od navigace postava zasekla (own), hledá se rovnou vlastní. ]]
local function route(id, trip, from, own)
	local points = not own and ask(from, trip.places)
	if points then
		return points
	end
	local base = trip.base
	local street = base and gateOf(base)
	if base and insideOf(base, from) ~= insideOf(base, trip.goal) and flat(street - from) > 8 and running(id) then
		points = not own and ask(from, { street }) or explore(id, from, street, standing(street), trip.ladders)
		if points then
			points.goal = street
			if insideOf(base, trip.goal) then
				task.spawn(function()
					trip.next = explore(id, street, trip.goal, trip.reach, trip.ladders)
				end)
			else
				local rest = running(id) and ask(street, trip.places)
				if rest then
					table.move(rest, 1, #rest, #points + 1, points)
					points.goal = nil
				end
			end
			return points
		end
	end
	if running(id) and (trip.failed or 0) < 3 then
		points = explore(id, from, trip.goal, trip.reach, trip.ladders)
		trip.failed = (trip.failed or 0) + (points and 0 or 1)
	end
	return points or own and running(id) and ask(from, trip.places) or {}
end

--[[ Jde na trip.goal, dokud trip.enough neřekne true (stačí) nebo false (už není proč). Kdo se zasekne, skočí.
     Když to nepomůže, označí si to místo jako neprůchozí, odloží předmět a jde jinudy. ]]
local function walk(id, trip)
	local begin, planned, plans, limit, stuck, result = os.clock(), -10, 0, 30, 0, nil
	local riding, was, since = nil, Vector3.zero, os.clock() -- riding: nil = nezkoušeno, false = nemám nebo nefunguje
	while running(id) and stuck < 12 and os.clock() - begin < limit do
		local root, humanoid, character = body()
		if root then
			result = trip.enough(root.Position)
			if result ~= nil then
				break
			end
			local age, ended = os.clock() - planned, not course or not course[course.at]
			local halfway = course and course.goal ~= trip.goal and not course.lost -- konec první části cesty, hned dál
			if age > 0.5 and course and course.lost or ended and (age > 1 or halfway) then
				if riding ~= false and not carrying() and flat(trip.goal - root.Position) > 40 then
					riding = ride(humanoid, character)
				end
				-- cesta spočítaná dopředu se použije hned
				local points = trip.ready or trip.next
				local first = points and points[points.at or 1]
				if first and (first.Position - root.Position).Magnitude < 12 then
					trip.ready, trip.next = nil, nil
				else
					trip.ready = nil
					points = route(id, trip, root.Position, stuck > 1)
				end
				if not running(id) then
					break
				end
				points.id, points.goal, points.stop, points.at = id, points.goal or trip.goal, trip.stop, points.at or 1
				points.riding = riding == true and not carrying()
				course, planned, since = points, os.clock(), os.clock()
				-- času je dost na celou cestu, ale ne na věčné přešlapování
				local length, last = 0, root.Position
				for _, point in ipairs(points) do
					length += (point.Position - last).Magnitude
					last = point.Position
				end
				plans += 1
				if plans <= 8 then
					limit = math.max(limit, os.clock() - begin + 12 + 4 * length / math.max(humanoid.WalkSpeed, 16))
				end
			end
			-- na schody, žebřík a posledních pár metrů pěšky
			if course.riding then
				local level = course[math.max(course.at - 1, 1)]
				local rising = flat(trip.goal - root.Position) < 25
				for i = course.at, math.min(course.at + 4, #course) do
					rising = rising or course[i].climb or course[i].Position.Y - level.Position.Y > 3
				end
				if rising then
					course.riding, riding = false, false
					humanoid:UnequipTools()
				end
			end
			local state = humanoid:GetState()
			if (root.Position - was).Magnitude > 2 or state == Enum.HumanoidStateType.Physics or state == Enum.HumanoidStateType.Ragdoll or state == Enum.HumanoidStateType.FallingDown then
				was, since = root.Position, os.clock() -- jde to, nebo mě někdo srazil a počkám, až vstanu
			elseif os.clock() - since > 0.6 then
				since = os.clock()
				stuck += 1
				note("zasekl jsem se u %s, pokus %d", at(root.Position), stuck)
				course.jump = true
				if stuck % 2 == 0 or state == Enum.HumanoidStateType.Climbing then
					stuck += stuck % 2
					local ahead = root.Position + heading * 2.5
					for dx = -1, 1 do
						for dz = -1, 1 do
							local key = keyOf(ahead.X + dx * CELL, ahead.Y - 3, ahead.Z + dz * CELL)
							avoid[key] = (avoid[key] or 0) + 40
							measured[key] = nil
						end
					end
					-- kousek couvnout a potom novou cestou
					course = { id = id, at = 1, goal = root.Position - heading * 5, stop = 0.5, jump = true, lost = true }
					planned, riding = os.clock(), false
					humanoid:UnequipTools()
				end
			end
		end
		task.wait(0.05)
	end
	local _, humanoid = body()
	if humanoid and running(id) then
		course = nil
		humanoid:Move(Vector3.zero)
		humanoid:UnequipTools()
	end
	return result
end

-- Místo brainrotu a tlačítko, kterým se krade.
local function spotOf(item)
	local plot = plotOf(item.plot)
	local podium = plot and plot:FindFirstChild(GAME.Podiums)
	podium = podium and podium:FindFirstChild(tostring(item.slot))
	for _, object in ipairs(podium and podium:GetDescendants() or {}) do
		if object:IsA("ProximityPrompt") and object.Enabled and string.find(object.ActionText, "Steal", 1, true) then
			local holder = object.Parent
			return holder:IsA("Attachment") and holder.WorldPosition or holder.Position, object
		end
	end
	return podium and podium:GetPivot().Position, nil
end

-- Celá mapa do záznamu a do nastavení: kdo má kolik pater, kde jsou dveře, kde stojím a co mám s sebou.
local described = false
local function describe()
	if described then
		return
	end
	described = true
	local folder = workspace:FindFirstChild(GAME.Plots)
	local levels = {}
	for _, plot in ipairs(folder and folder:GetChildren() or {}) do
		local base = survey(plot.Name)
		if base then
			levels[#base.floors] = (levels[#base.floors] or 0) + 1
			local doors = {}
			for _, door in ipairs(base.doors) do
				doors[#doors + 1] = door.part.Name .. "=" .. door.floor .. at(door.part.Position) .. (door.part.CanCollide and " zamčeno" or "")
			end
			note(
				"základna %s: %d stojanů, %d pater, střed %s, dveře %s, žebříků %d",
				string.sub(plot.Name, 1, 6), base.slots, #base.floors, at(base.middle), table.concat(doors, ", "), #base.ladders
			)
		else
			note("základna %s: bez stojanů", string.sub(plot.Name, 1, 6))
		end
		task.wait()
	end
	local parts = {}
	for floors = 1, #FLOOR_NAMES do
		if levels[floors] then
			parts[#parts + 1] = levels[floors] .. "× " .. count(floors, "patro", "patra", "pater")
		end
	end
	mapText.Text = "Mapa: " .. (#parts > 0 and table.concat(parts, ", ") or "základny jsem nenašel")
	local root, humanoid = body()
	local tools = {}
	local backpack = LocalPlayer:FindFirstChild("Backpack")
	for _, tool in ipairs(backpack and backpack:GetChildren() or {}) do
		tools[#tools + 1] = tool.Name
	end
	note("stojím %s, rychlost %s, předměty: %s", root and at(root.Position) or "?", humanoid and tostring(humanoid.WalkSpeed) or "?", table.concat(tools, ", "))
end

-- Cesta s ukradeným brainrotem doprostřed mojí základny.
local function homeward(title, home, base)
	local trip = {
		goal = home.middle,
		places = { home.middle, gate },
		base = base,
		ladders = base and base.ladders,
		stop = 1,
		reach = standing(home.middle),
		far = 99,
	}
	function trip.enough(position)
		if not carrying() then
			return true
		end
		trip.far = flat(home.middle - position)
		status("found", title, "nesu ho domů, " .. math.floor(trip.far) .. " m")
		return nil
	end
	return trip
end

-- 0 = doručeno, 1 = cestou o něj přišel.
local function deliver(id, trip)
	local begin = os.clock()
	walk(id, trip)
	local done = not carrying() and trip.far < 45
	note(done and "doručeno za %.1f s, %d m od středu" or "nedoručeno po %.1f s, %d m od středu", os.clock() - begin, trip.far)
	return done and 0 or 1
end

-- Jeden pokus. nil = není co brát, 0 = brainrot je doma, jinak jak moc se to nepovedlo.
local function attempt(id)
	local list, info = scan()
	local home = info.home and survey(info.home)
	if not list or not home or not body() then
		sleep(id, 0.5)
		return 0.1 -- mapa, postava nebo moje základna ještě není načtená
	end
	task.spawn(pcall, describe)
	gate, gateDoor = gateOf(home), nil
	for _, door in ipairs(home.doors) do
		gateDoor = door.floor == 1 and door.part or gateDoor
	end
	if carrying() then
		local around
		for _, plot in ipairs(workspace[GAME.Plots]:GetChildren()) do
			local base = plot.Name ~= info.home and survey(plot.Name)
			around = base and insideOf(base, body().Position) and base or around
		end
		return deliver(id, homeward("Ukradený brainrot", home, around))
	elseif not list[1] or valueOf(list[1]) < S.target then
		return nil
	end
	showBest(list)

	-- ze všech, co splňují cíl, nejdřív ten, ke kterému se dostanu hned; potom ten, co se odemkne nejdřív
	local item, base, spot, prompt, floor, soonest
	local bases = {}
	for _, other in ipairs(list) do
		local thief = type(other.thief) == "number" and Players:GetPlayerByUserId(other.thief)
		if valueOf(other) < S.target then
			break
		elseif not (thief and thief ~= LocalPlayer and carrying(thief)) then
			local place, button = spotOf(other)
			bases[other.plot] = bases[other.plot] or place and survey(other.plot)
			local its = bases[other.plot]
			if its then
				local level = floorOf(its, place.Y)
				local left = lockOf(its, other.content, level)
				left = left > 3 and left or button and 0 or 3
				if not soonest or left < soonest then
					item, base, spot, prompt, floor, soonest = other, its, place, button, level, left
				end
			end
		end
	end
	if not item then
		sleep(id, 1)
		return 0.2 -- zrovna ho nese někdo jiný nebo ještě není načtený
	end
	local title = item.name .. " " .. money(valueOf(item)) .. perSecond()
	local place = #base.floors > 1 and floor .. ". patro · " or ""
	note("cíl %s, základna %s, místo %s %s, patro %d z %d", item.name, string.sub(item.plot, 1, 6), tostring(item.slot), at(spot), floor, #base.floors)
	if prompt then
		note("tlačítko: %s, drží se %.1f s, dosah %.0f", prompt.ActionText, prompt.HoldDuration, prompt.MaxActivationDistance)
	end
	local seen = os.clock()
	local function wanted() -- pořád tam stojí?
		if os.clock() - seen > 0.5 then
			seen, spot = os.clock(), nil
			for _, other in ipairs(scan() or {}) do
				if other.plot == item.plot and other.slot == item.slot and other.index == item.index then
					item = other
					spot, prompt = spotOf(item)
				end
			end
		end
		return spot ~= nil
	end
	task.spawn(pcall, LocalPlayer.RequestStreamAroundAsync, LocalPlayer, spot, 5)

	-- z místa musí být na brainrota vidět, jinak by hra tlačítko neukázala
	local params, target = senses(), spot
	local function reach(node)
		local eye = Vector3.new(node.x, node.y + 4, node.z)
		if (target - eye).Magnitude > 7 then
			return false
		end
		local hit = workspace:Raycast(eye, target - eye, params)
		return not hit or (hit.Position - target).Magnitude < 3.5
	end

	-- 1) zamčená základna: ke dveřím a počkat. Kde přesně, se změří cestou.
	local ready
	local left = lockOf(base, item.content, floor)
	if left > 0 then
		note("zamčeno ještě %.0f s", left)
		local begin, outside = os.clock(), nil
		local street = gateOf(base)
		task.spawn(function()
			local points = explore(id, street, target, reach, base.ladders)
			local before, rest
			if points then
				before, rest = beforeDoor(points, doorsTo(base, floor))
			end
			outside, ready = before or street, rest
			note("čekat budu u %s", at(outside))
		end)
		local function locked()
			if not wanted() then
				return false
			end
			left = lockOf(base, item.content, floor)
			status("found", title, place .. "odemkne se za " .. math.ceil(left) .. " s")
			return left > 0 and os.clock() - begin < LOCK_WAIT
		end
		local function waitAt(goal, measuring)
			walk(id, {
				goal = goal,
				places = { goal },
				base = base,
				ladders = base.ladders,
				stop = 1,
				reach = standing(goal),
				enough = function(position)
					if not locked() then
						return false
					end
					return measuring and outside ~= nil or (goal - position).Magnitude < 5 and flat(goal - position) < 2.5 or nil
				end,
			})
			while running(id) and locked() and not (measuring and outside) do
				task.wait(0.05)
			end
		end
		waitAt(street, true)
		if running(id) and left > 0 and outside then
			waitAt(outside, false)
		end
		if left > 0 then
			return 1
		end
		local root = body()
		if not root or not outside or (outside - root.Position).Magnitude > 6 then
			ready = nil -- nestojím u dveří, cesta se hledá znovu
		end
	end

	-- 2) nejkratší cestou k brainrotu
	local arrived = walk(id, {
		goal = target,
		places = { asideOf(base, target), target },
		base = base,
		ladders = base.ladders,
		stop = 4,
		reach = reach,
		ready = ready,
		enough = function(position)
			if not wanted() then
				return false
			end
			local way = spot - position
			status("found", title, place .. "jdu pro něj, " .. math.floor(way.Magnitude) .. " m")
			if way.Magnitude < 25 then -- tlačítko se ukáže, jen když je vidět
				workspace.CurrentCamera.CFrame = CFrame.lookAt(position - way.Unit * 12 + Vector3.new(0, 5, 0), spot)
			end
			return prompt and way.Magnitude < math.min(prompt.MaxActivationDistance - 1, 9) or nil
		end,
	})
	if not arrived then
		note(spot and "nedošel jsem k němu" or "brainrot mezitím zmizel")
		return 1
	end

	-- 3) držet začne hned, jak hra tlačítko ukáže, a celou dobu, kterou hra chce. Cesta domů se zatím spočítá.
	status("found", title, "beru ho", prompt.HoldDuration)
	course = { id = id, at = 1, goal = spot, stop = 4 } -- během držení se ještě přiblíží
	local back, root = homeward(title, home, base), body()
	task.spawn(function()
		local points = root and route(id, back, root.Position, false)
		back.ready = points and #points > 0 and points or nil
	end)
	local held, begin = nil, os.clock()
	local signal = prompt.PromptButtonHoldBegan:Connect(function()
		held = held or os.clock()
	end)
	while running(id) and not carrying() and os.clock() - (held or begin) < prompt.HoldDuration + 1.5 do
		if not held then
			prompt:InputHoldEnd()
			prompt:InputHoldBegin()
		end
		task.wait(0.05)
	end
	signal:Disconnect()
	prompt:InputHoldEnd()
	note("držení: %s, brainrot %s, po %.1f s", held and "hra ho přijala" or "hra tlačítko neukázala", carrying() and "mám" or "nemám", os.clock() - begin)
	if carrying() then
		return deliver(id, back) -- 4) stejnou cestou domů
	end
	local names = {}
	for name, value in pairs(LocalPlayer:GetAttributes()) do
		names[#names + 1] = name .. "=" .. tostring(value)
	end
	note("moje atributy: %s", table.concat(names, ", "))
	seen = -10
	S.refused += held and wanted() and 1 or 0
	return 1
end

-- Bere brainroty, dokud tu nějaký splňuje cíl. Po třech nezdarech jde dál.
function steal(id)
	paintAuto("found")
	local fails = 0
	while running(id) and fails < 3 do
		local ok, result = pcall(attempt, id)
		if not ok then
			note("chyba: %s", tostring(result))
			warn("[Brainrot Joiner] FullSteal: " .. tostring(result))
			result = 1
		end
		saveDiary()
		if not result then
			return
		end
		fails += result
		if result == 0 then
			S.stolen += 1
			S.refused = 0
			save()
			paintAuto("found")
		elseif S.refused >= 4 and running(id) then
			return halt("bad", "Brainrot nejde vzít", "nemáš plnou základnu?")
		end
		sleep(id, 0.2)
	end
end
end

local jobs = {}

function jobs.auto(id)
	late = late or not arm() -- bez fronty se na dalším serveru nespustí sám
	paintAuto("on")
	if S.skip == "dropped" then
		status("retry", "Spojení spadlo", "za chvíli hledám dál", true)
		if not sleep(id, 2) then
			return
		end
	end
	if not S.skip then
		local verdict, best = inspect(id)
		if verdict == "found" then
			S.unknown = 0
			if S.full then
				steal(id)
			elseif not guard(id, best) then
				return
			end
		elseif verdict == "unknown" then
			S.unknown += 1
			if S.unknown >= 3 then
				S.unknown = 0
				return halt("bad", "Hodnoty nejdou přečíst", shareReport())
			end
		elseif verdict == "no" then
			S.unknown = 0
		end
		if not running(id) then
			return
		end
		if verdict ~= "noplots" then
			S.checked += 1
		end
	end
	S.skip = nil
	paintAuto("on")
	paintSetup()
	badge.Text = tostring(S.checked)
	badge.TextColor3 = C.text
	badge.Visible = true
	hop(id)
end

function jobs.hop(id)
	paintHop(true)
	hop(id)
	if running(id) then
		paintHop(false)
	end
end

function jobs.look(id)
	local verdict, best = inspect(id)
	if verdict == "unknown" then
		status("bad", "Hodnoty nejdou přečíst", shareReport())
	elseif running(id) then
		status("idle", "Připraveno", best and "tady max " .. money(valueOf(best)) .. perSecond() .. " · " .. best.name
			or verdict == "noplots" and "tady nejsou základny hráčů"
			or "zapni Auto Joiner")
	end
end

-- Nová úloha vždy ukončí tu předchozí, víc smyček najednou tak nikdy neběží.
local function start(kind)
	jobId += 1
	local id = jobId
	current = kind
	paintHop(false)
	badge.Visible = false
	task.spawn(function()
		local ok, problem = xpcall(jobs[kind], debug.traceback, id)
		if not ok and running(id) then
			warn("[Brainrot Joiner] " .. tostring(problem))
			halt("bad", "Chyba skriptu", "podrobnosti jsou v konzoli")
		end
		if jobId == id then
			current = nil
		end
	end)
end

-- Po výpadku spojení Auto Joiner pokračuje. Když hráče vyhodí hra, zastaví se a ukáže důvod.
pcall(function()
	track(GuiService.ErrorMessageChanged:Connect(function()
		local name = GuiService:GetErrorCode().Name
		if not S.auto or GuiService:GetErrorType() ~= Enum.ConnectionError.DisconnectErrors then
			return
		elseif string.find(name, "Lost") or string.find(name, "Timeout") or string.find(name, "Packet") or string.find(name, "Raknet") or string.find(name, "Shutdown") then
			S.skip = "dropped"
			start("auto")
		else
			halt("bad", "Hra tě odpojila", plain(GuiService:GetErrorMessage()))
		end
	end))
end)

---------------------------------------------------------------- tlačítka

local function enable()
	S.auto, S.unknown, S.skip, S.checked, S.hops, S.stolen, S.refused, S.record = true, 0, nil, 0, 0, 0, 0, nil
	firstWay()
	save()
	start("auto")
end

track(autoRow.button.Activated:Connect(function()
	if S.auto then
		halt("idle", "Auto Joiner vypnutý", "zůstáváš na tomhle serveru")
		badge.Visible = false
	elseif game.GameId ~= GAME.Universe then
		halt("bad", "Tohle není Steal a Brainrot", "Auto Joiner tu nemá co kontrolovat")
	else
		enable()
	end
end))

-- FullSteal zapne i Auto Joiner. Vypnutí nechá Auto Joiner hledat, jen už nic nebere.
track(fullRow.button.Activated:Connect(function()
	if game.GameId ~= GAME.Universe then
		halt("bad", "Tohle není Steal a Brainrot", "FullSteal tu nemá co brát")
		return
	end
	S.full = not S.full
	if not S.auto then
		enable()
	else
		save()
		paintAuto(autoMode)
		if autoMode == "found" then
			start("auto")
		end
	end
end))

track(hopRow.button.Activated:Connect(function()
	if current == "hop" then
		halt("idle", "Server Hop zrušený", "zůstáváš na tomhle serveru")
		return
	end
	firstWay()
	if S.auto then
		S.skip = true
		start("auto")
	else
		start("hop")
	end
end))

function on.target(step)
	local index = 1
	for i, value in ipairs(TARGETS) do
		if value <= S.target then
			index = i
		end
	end
	S.target = TARGETS[math.clamp(index + step, 1, #TARGETS)]
	on.setting("target")
end

function on.setting(key)
	if key == "metric" then
		S.record = nil
	end
	shownBest = nil
	paintSetup()
	paintAuto(autoMode)
	save()
	if autoMode == "found" then
		start("auto") -- nový cíl, server se posoudí znovu
	end
end

-- Záznam poslední krádeže do schránky, aby šel rovnou vložit do zprávy.
track(diaryButton.Activated:Connect(function()
	local ok, saved = pcall(readfile, DIARY_FILE)
	local text = #diary > 0 and diaryHead() .. table.concat(diary, "\n") or ok and saved or report
	local copied = text and type(setclipboard) == "function" and pcall(setclipboard, text)
	diaryText.Text = copied and "HOTOVO" or text and "V SOUBORU" or "ZATÍM NIC"
	task.delay(2, function()
		if me.alive then
			diaryText.Text = "KOPÍROVAT"
		end
	end)
end))

local closeAsked = -10
track(closeButton.Activated:Connect(function()
	if os.clock() - closeAsked < 2.5 then
		S.closed, S.auto = true, false
		save()
		me.destroy()
		return
	end
	closeAsked = os.clock()
	closeIcon.ImageColor3 = C.red
	headText.Text = "Klepni znovu = konec"
	task.delay(2.5, function()
		if me.alive then
			closeIcon.ImageColor3 = C.mute
			headText.Text = shown.kind == "found" and "Nalezeno!" or shown.title or ""
		end
	end)
end))

function me.destroy()
	me.alive = false
	jobId += 1
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
	gui:Destroy()
	if hub.instance == me then
		hub.instance = nil
	end
end

---------------------------------------------------------------- start

layout()
on.tab(math.clamp(tonumber(S.ui.tab) or 1, 1, 3), true)
paintAuto(S.auto and "on" or "off")
paintSetup()
status("work", "Startuju", "načítám hru", true)
setOpen(not S.ui.min)

-- Otevřená záložka s brainroty se obnovuje, zavřená nestojí nic.
task.spawn(function()
	while me.alive do
		task.wait(3)
		if me.alive and S.auto and os.time() - S.seen > 60 then
			save()
		end
		if me.alive and opened and S.ui.tab == 2 and current ~= "look" and autoMode ~= "found" then
			local list = scan()
			if list then
				showBest(list)
			end
		end
	end
end)

start(S.auto and "auto" or "look")
]====]

-- Když se něco nepovede, je to vidět na obrazovce a ve schránce, ne jen v konzoli.
local function tell(text)
	warn("[Brainrot Joiner] " .. text)
	pcall(function()
		setclipboard(text)
	end)
	for _ = 1, 20 do -- těsně po připojení oznámení ještě nejdou
		local shown = pcall(function()
			game:GetService("StarterGui"):SetCore("SendNotification", { Title = "Brainrot Joiner", Text = text, Duration = 30 })
		end)
		if shown then
			return
		end
		task.wait(0.5)
	end
end

local env = type(getgenv) == "function" and getgenv() or _G
env.BrainrotJoiner = env.BrainrotJoiner or {}
env.BrainrotJoiner.source = SOURCE
env.BrainrotJoiner.fromQueue = nil
local program, problem = loadstring(SOURCE, "=BrainrotJoiner")
if program then
	local ok, crash = pcall(program)
	if not ok then
		tell("Chyba při startu: " .. tostring(crash))
	end
else
	tell("Skript nejde spustit: " .. tostring(problem))
end
