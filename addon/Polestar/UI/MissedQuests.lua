-- The missed dungeon quests heads-up (fork: wouter83/polestar, Dungeons in my
-- route): the heads-up card (UI/ClassToast.lua) for a dungeon whose run lies
-- ahead in the route, when one of its quests the game gives this character
-- will not be picked up on the way: the route passed its giver before (a
-- character that was already further along when the dungeon steps came in, or
-- one that skipped a stop), or a quest before it in its chain is missing, so
-- the chain sticks (Murloc Gills still in the log keeps Alba Fairmoon's
-- Destruction in Deadmines back). Worked out from the character's own quests
-- (done, in the log) and the route's steps ahead, never from an export.
--
-- Ahead: the active leveling guide from its live step, then the guides the
-- route goes on with (Engine.NextGuide), up to AHEAD guides. A dungeon counts
-- when a step ahead runs it (`when dungeon`) and the player has not said no
-- to it (Engine.DungeonAnswer false, behavior.dungeons "skip"). Its quests:
-- Dungeons.PickupPlan(key), every quest the game gives now or by the
-- dungeon's lowest level. A quest is missed when no step ahead accepts it; a
-- chain sticks when its quest is taken ahead but one of its open
-- prerequisites (plan `pre`) is neither accepted ahead nor, when in the log,
-- handed in ahead.
--
-- Told once per quest (CharState().missedTold[questId] = true), as one card
-- per dungeon, the one whose run comes first: "Pick up the quests" opens the
-- dungeon's pick-up guide in a new tab (Dungeons.PickUp, which takes the
-- chain's missing steps too), "Got it" and the close button dismiss it. Only
-- with the Codex loaded (a level-up loads it for the dungeon heads-up), out
-- of combat, and never over another heads-up: it waits for that one.
--
--   UI.MissedQuests.Find() -> { { key, name, map, missed = { { id, title, giver, zone, stuckOn = { { id, title, inLog } } } } } }
--   UI.MissedQuests.Check(force)   show the first dungeon with quests not told yet (force: told ones too)
--   /polestar missed               show it again

local ADDON, ns = ...
local UI, Theme = ns.UI, ns.Theme
local L = ns.L
local format, ipairs, pairs, type = string.format, ipairs, pairs, type

local MQ = {}
UI.MissedQuests = MQ

local AHEAD = 40 -- guides looked at after the active one (the route to the level cap)
local DELAY = 3 -- after a level-up or a guide change, once the dungeon heads-up had its turn

local NONE = {}

local function told()
	local st = ns.CharState()
	st.missedTold = st.missedTold or {}
	return st.missedTold
end

local function codexLoaded()
	local X = ns.Codex
	return X and X.IsLoaded and X.IsLoaded() and true or false
end

local function on()
	local Dg, E = ns.Dungeons, ns.Engine
	if not (ns.dungeonRoute and Dg and E and Dg.PickupPlan and E.GetGuide) then return false end
	if ns.LiteMode and ns.LiteMode() then return false end
	if ns.Get("behavior.dungeons") == "skip" then return false end
	return ns.Get("dungeons.missed") ~= false
end

local function titleOf(id)
	local X = ns.Codex
	local q = X and X.Quest and X.Quest(id)
	return q and (q.name or q.title) or ("#" .. tostring(id))
end

-- The work of one guide's steps from `from` on, for this character, into
-- `ahead`: accepts[q], turnins[q] = true, runs[map] = order of first run.
local function collect(g, from, player, ahead)
	local Guides = ns.Guides
	for j = from or 1, #(g.steps or NONE) do
		local step = g.steps[j]
		if Guides.Matches(step.only, player) then
			for _, p in ipairs(step.when or NONE) do
				if p.k == "dungeon" and not p.neg and type(p.map) == "number" and not ahead.runs[p.map] then
					ahead.n = ahead.n + 1
					ahead.runs[p.map] = ahead.n
				end
			end
			for _, goal in ipairs(step.goals or NONE) do
				if goal.quest and Guides.Matches(goal.only, player) then
					if goal.t == "accept" then
						ahead.accepts[goal.quest] = true
					elseif goal.t == "turnin" then
						ahead.turnins[goal.quest] = true
					end
				end
			end
		end
	end
end

-- What the route does from the live step on: { accepts, turnins, runs, n }.
local function routeAhead()
	local E, Guides = ns.Engine, ns.Guides
	local g = E.GetGuide()
	if not (g and (g.category == nil or g.category == "Leveling")) then return nil end
	local player = ns.Compat.GetPlayerInfo()
	local ahead = { accepts = {}, turnins = {}, runs = {}, n = 0 }
	collect(g, E.GetStepIndex() or 1, player, ahead)
	local tabs = E.TabIds and E.TabIds() or NONE
	local id, seen = g.id, { [g.id] = true }
	for _ = 1, AHEAD do
		id = E.NextGuide and E.NextGuide(id)
		if not id or seen[id] then break end
		seen[id] = true
		local def = Guides.Get(id)
		if not def then break end
		local had = rawget(def, "steps") ~= nil
		collect(def, 1, player, ahead)
		if not had and not tabs[id] then Guides.Release(id) end
	end
	return ahead
end

-- Every quest some leveling guide for this character accepts: a quest none
-- of them takes is a gap in the route, not something the player missed.
-- Counted again only when the guides registered change.
local allCache
local function routeAll(player)
	local Guides = ns.Guides
	local list = Guides.List()
	if allCache and allCache.n == #list then return allCache.set end
	local set, tabs = {}, ns.Engine.TabIds and ns.Engine.TabIds() or NONE
	for _, h in ipairs(list) do
		local g = Guides.Get(h.id)
		if g and (g.category == nil or g.category == "Leveling") and Guides.GuideMatches(g, player) then
			local had = rawget(g, "steps") ~= nil
			for _, step in ipairs(g.steps or NONE) do
				if Guides.Matches(step.only, player) then
					for _, goal in ipairs(step.goals or NONE) do
						if goal.t == "accept" and goal.quest and Guides.Matches(goal.only, player) then set[goal.quest] = true end
					end
				end
			end
			if not had and not tabs[h.id] then Guides.Release(h.id) end
		end
	end
	allCache = { n = #list, set = set }
	return set
end

function MQ.Find()
	if not (on() and codexLoaded()) then return {} end
	local ahead = routeAhead()
	if not ahead then return {} end
	local Dg, E, C = ns.Dungeons, ns.Engine, ns.Compat
	local all = routeAll(C.GetPlayerInfo())
	if Dg.Load then Dg.Load() end
	local out = {}
	for map, order in pairs(ahead.runs) do
		local d = Dg.ForMap and Dg.ForMap(map)
		local key = d and (d.key or d)
		if type(key) == "table" then key = key.key end
		local dd = key and Dg.Get(key)
		if dd and not (E.DungeonAnswer and E.DungeonAnswer(map) == false) then
			local plan = Dg.PickupPlan(key)
			local missed, crumbs = {}, {}
			for _, b in ipairs(plan and plan.breadcrumbs or NONE) do crumbs[b.id] = true end
			for _, t in ipairs(plan and plan.take or NONE) do
				local q = t.quest and t.quest.id or t.quest
				if type(q) == "number" then
					local stuck = {}
					for _, p in ipairs(t.pre or NONE) do
						local pid = p.id
						if pid and not crumbs[pid] and not C.IsQuestCompleted(pid) then
							local inLog = C.IsOnQuest(pid) and true or false
							if (inLog and not ahead.turnins[pid]) or (not inLog and not ahead.accepts[pid]) then
								stuck[#stuck + 1] = { id = pid, title = titleOf(pid), inLog = inLog }
							end
						end
					end
					local passed = not ahead.accepts[q] and all[q]
					if (passed or (ahead.accepts[q] and #stuck > 0)) and not (E.IsQuestSkipped and E.IsQuestSkipped(q)) then
						local gv = t.giver or NONE
						missed[#missed + 1] = { id = q, title = titleOf(q), giver = gv.name, zone = gv.map and C.MapName and C.MapName(gv.map) or nil,
							stuckOn = not passed and #stuck > 0 and stuck or nil, passed = passed and true or false }
					end
				end
			end
			if #missed > 0 then
				out[#out + 1] = { key = key, name = dd.name, map = map, order = order, missed = missed }
			end
		end
	end
	table.sort(out, function(a, b) return a.order < b.order end)
	return out
end

-- One line per quest: "Gyrodrillmatic Excavationators: Shoni the Shilent, Stormwind City"
-- or "Destruction in Deadmines: needs Murloc Gills (in your log), State of the Mines first".
local function lineOf(m)
	if m.stuckOn then
		-- The first of the chain is the one to do now; the pick-up guide does the rest.
		local p = m.stuckOn[1]
		if p.inLog then return format(L["%s: hand in %s (in your log) first"], m.title, p.title) end
		return format(L["%s: needs %s first"], m.title, p.title)
	end
	local where = {}
	if m.giver then where[#where + 1] = m.giver end
	if m.zone then where[#where + 1] = m.zone end
	if #where == 0 then return m.title end
	return format("%s: %s", m.title, table.concat(where, ", "))
end

function MQ.Model(c)
	local Dg = ns.Dungeons
	local m = { missedQuests = c.key, art = Dg.Art and Dg.Art(c.key), icon = Theme.Media("icon-dungeon"), iconColor = "warning", titleColor = "text" }
	m.head = L["HEADS-UP · DUNGEON QUESTS"]
	m.facts = L["Heads-up · Dungeon quests"]
	m.title = #c.missed == 1 and format(L["%s: 1 quest needs a detour"], c.name)
		or format(L["%s: %d quests need a detour"], c.name, #c.missed)
	local lines = {}
	for i, q in ipairs(c.missed) do
		if i > 4 then
			lines[#lines + 1] = format(L["and %d more"], #c.missed - 4)
			break
		end
		lines[i] = lineOf(q)
	end
	m.giver = table.concat(lines, "\n")
	m.act = { label = L["Pick up the quests"], run = function() return ns.UI.DungeonToast and ns.UI.DungeonToast.PickUp(c.key) end }
	m.more = { label = L["Open in Dungeons"], run = function() return ns.UI.DungeonToast and ns.UI.DungeonToast.SeePage(c.key) end }
	m.later = { label = L["Got it"] }
	m.off = { label = L["Turn these off"], run = function()
		ns.Set("dungeons.missed", false)
		ns.Print(L["Missed dungeon quest heads-ups are off. /polestar missed shows them again."])
	end }
	m.quests = {}
	for i, q in ipairs(c.missed) do m.quests[i] = q.id end
	return m
end

-- A card dismissed (any button, the close button): its quests are told.
ns.On("HEADS_UP_HIDDEN", function(m)
	if type(m) == "table" and m.missedQuests and m.quests then
		local t = told()
		for _, q in ipairs(m.quests) do t[q] = true end
	end
end)

local waiting = false

function MQ.Check(force)
	if not on() then return false end
	local C, T = ns.Compat, UI.ClassToast
	if not (T and T.ShowCard) then return false end
	if (C.InCombat and C.InCombat()) or T.current then
		waiting = true
		return false
	end
	waiting = false
	local ok, list = pcall(MQ.Find)
	if not ok then
		if ns.Log then ns.Log("missed quests failed: " .. tostring(list):match("^[^\n]*")) end
		return false
	end
	local t = told()
	for _, c in ipairs(list) do
		local fresh = {}
		for _, q in ipairs(c.missed) do
			if force or not t[q.id] then fresh[#fresh + 1] = q end
		end
		if #fresh > 0 then
			c.missed = fresh
			return T.ShowCard(MQ.Model(c))
		end
	end
	return false
end

local seq = 0
local function soon()
	seq = seq + 1
	local mine = seq
	ns.After(DELAY, function()
		if mine == seq then MQ.Check() end
	end)
end

ns.RegisterEvent("PLAYER_LEVEL_UP", soon)
ns.On("CODEX_LOADED", soon)
ns.On("GUIDE_CHANGED", soon)
ns.On("GUIDE_PLACED", soon)
ns.On("HEADS_UP_HIDDEN", function(m)
	if waiting and not (type(m) == "table" and m.missedQuests) then soon() end
end)
ns.RegisterEvent("PLAYER_REGEN_ENABLED", function()
	if waiting then soon() end
end)

ns.RegisterCommand("missed", function()
	if not codexLoaded() and ns.Codex and ns.Codex.Load then ns.Codex.Load() end
	if not MQ.Check(true) then ns.Print(L["No missed dungeon quests: the route picks up every quest for the dungeons ahead."]) end
end, L["Show the dungeon quests the route won't pick up anymore"])
