-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Slash commands: /gridauras and /ga.

local ADDON, ns = ...

local SOURCES = { cd = "cooldown", buff = "buff", debuff = "debuff" }

local function YesNo(value)
    local L = ns.L
    return value and L["yes"] or L["no"]
end

local function PrintHelp()
    local L = ns.L
    ns:Print(string.format(L["Version %s"], ns.VERSION))
    ns:Print(L["Commands:"])
    ns:Print(L["/ga unlock - unlock grids so they can be dragged"])
    ns:Print(L["/ga lock - lock grids"])
    ns:Print(L["/ga status - show state and tracked spells"])
    ns:Print(L["/ga test cd|buff|debuff <spellID> ... - replace the spells of the first grid of that kind (saved)"])
    ns:Print(L["/ga or /ga options - open the options window"])
    ns:Print(L["/ga reset - reset the current profile to three empty grids"])
    ns:Print(L["/ga reset druid - reset the current profile to the druid test grids"])
    ns:Print(L["/ga ranks - scan every spell ID again to find all ranks"])
    ns:Print(L["/ga scale reset - options window back to 100%"])
    ns:Print(L["/ga minimap - show or hide the minimap button"])
end

local function PrintLines(lines)
    for i = 1, #lines do
        ns:Print(lines[i])
    end
end

local function PrintRankResult()
    local L = ns.L
    local result = ns.RankCache.lastResult
    if result then
        ns:Print(string.format(L["Rank scan: %d names, %d spell IDs found, last spell ID %d, %.1f s (%s)."],
            result.names, result.ids, result.lastID, result.seconds,
            result.full and L["full range"] or L["known ranges"]))
    end
end

local function PrintStatus()
    local L = ns.L
    local State = ns.State
    local DB = ns.DB
    ns:Print(string.format(L["Version %s"], ns.VERSION))
    ns:Print(string.format(L["Profile: %s (character %s), saved data version %d."],
        tostring(DB.profileName), tostring(DB.charKey), DB.db and DB.db.dbVersion or 0))
    ns:Print(string.format(L["In combat: %s, target: %s, auras secret: %s, cooldowns secret: %s"],
        YesNo(State.inCombat), YesNo(State.hasTarget), YesNo(State.aurasSecret), YesNo(State.cooldownsSecret)))

    local progress, full = ns.RankCache.GetProgress()
    if progress then
        ns:Print(string.format(L["Rank scan in progress: spell ID %d (%s)."], progress,
            full and L["full range"] or L["known ranges"]))
    else
        PrintRankResult()
    end
    local build, runs, lastID = ns.RankCache.GetSavedInfo()
    if build then
        ns:Print(string.format(L["Saved rank data: build %s, %d ID ranges, last spell ID %d."], build, runs, lastID))
    end

    local active = ns.Grids.GetActive()
    for i = 1, #active do
        local instance = active[i]
        local grid = instance.pendingSettings or instance.grid
        if grid then
            ns:Print(string.format(L["Grid %d \"%s\" (%s): %d entries, shown: %s"],
                i, grid.name, grid.source, #grid.entries, YesNo(instance:IsShown())))
            PrintLines(instance:GetStatusLines())
        end
    end
end

local function ParseIDs(text)
    local ids = {}
    for word in string.gmatch(text, "%S+") do
        local id = tonumber(word)
        if id and id > 0 and id == math.floor(id) then
            ids[#ids + 1] = id
        end
    end
    return ids
end

local function RunTest(rest)
    local L = ns.L
    local kind, list = string.match(rest, "^(%S*)%s*(.-)$")
    local source = SOURCES[string.lower(kind or "")]
    if not source then
        ns:Print(L["Use /ga test cd|buff|debuff <spellID> ..."])
        return
    end
    local ids = ParseIDs(list or "")
    if #ids == 0 then
        ns:Print(L["No valid spell IDs given."])
        return
    end
    local grid = ns.DB.FindGrid(ns.DB.profile, source)
    if not grid then
        ns:Print(string.format(L["No grid of kind %s in this profile."], source))
        return
    end
    local spec = ns.Defaults.TEST_GRIDS[source]
    ns.DB.ReplaceEntries(grid, ids, spec.override or { inactive = "hide" })
    ns.Grids.Sync(false)
    ns:Print(string.format(L["Grid \"%s\" now tracks %d spells."], grid.name, #ids))
    ns.RankCache.Start(false)
end

local waitingForRanks = false
local function OnRanksUpdated()
    if waitingForRanks then
        waitingForRanks = false
        PrintRankResult()
    end
end
ns.Events:On("GA_RANKS_UPDATED", OnRanksUpdated)

local function HandleCommand(message)
    local L = ns.L
    message = message or ""
    local command, rest = string.match(message, "^%s*(%S*)%s*(.-)%s*$")
    command = string.lower(command or "")

    if command == "" or command == "options" or command == "config" then
        ns.Options.Toggle()
    elseif command == "help" then
        PrintHelp()
    elseif command == "unlock" then
        if ns.Holder.SetUnlocked(true) then
            ns:Print(L["Grids unlocked. Drag them with the left mouse button, or right-click one to type its position."])
        else
            ns:Print(L["Cannot unlock grids in combat."])
        end
    elseif command == "lock" then
        ns.Holder.SetUnlocked(false)
        ns:Print(L["Grids locked."])
    elseif command == "status" then
        PrintStatus()
    elseif command == "test" then
        RunTest(rest or "")
    elseif command == "reset" then
        local kind = string.lower(rest or "")
        ns.DB.ResetCurrentProfile(kind)
        ns.Grids.Sync(false)
        ns.RankCache.Start(false)
        if kind == "druid" then
            ns:Print(string.format(L["Profile \"%s\" reset to the druid test grids."], tostring(ns.DB.profileName)))
        else
            ns:Print(string.format(L["Profile \"%s\" reset to the default grids."], tostring(ns.DB.profileName)))
        end
        ns.Options.Refresh()
    elseif command == "scale" and string.lower(rest or "") == "reset" then
        ns.Options.SetScale(1)
        ns:Print(L["Options window scale reset to 100%."])
    elseif command == "minimap" then
        local shown = not ns.MinimapButton.IsShownSetting()
        ns.MinimapButton.SetShown(shown)
        if shown then
            ns:Print(L["Minimap button shown."])
        else
            ns:Print(L["Minimap button hidden. Type /ga minimap to show it again."])
        end
        ns.Options.Refresh()
    elseif command == "ranks" then
        if ns.RankCache.Start(true) then
            waitingForRanks = true
            ns:Print(L["Rank scan started; it pauses in combat."])
        end
    else
        ns:Print(string.format(L["Unknown command: %s"], command))
        PrintHelp()
    end
end

SLASH_GRIDAURAS1 = "/gridauras"
SLASH_GRIDAURAS2 = "/ga"
SlashCmdList.GRIDAURAS = HandleCommand
