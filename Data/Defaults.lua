-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Default tables. The shapes follow the saved-data schema in PLAN.md so the
-- same code can read saved grids from v0.4 on.
-- New installs get BuildStarterProfile (three empty grids). The druid test
-- grids below stay available through "/ga reset druid".

local ADDON, ns = ...

local Defaults = {}
ns.Defaults = Defaults

local function CopyTable(source)
    local copy = {}
    for key, value in pairs(source) do
        if type(value) == "table" then
            copy[key] = CopyTable(value)
        else
            copy[key] = value
        end
    end
    return copy
end
Defaults.CopyTable = CopyTable

-- Fonts offered per text. "default" is the game's STANDARD_TEXT_FONT; the
-- file paths are the ones Forever's own font XML uses.
Defaults.FONTS = {
    { key = "default", name = "Default", path = nil },
    { key = "friz", name = "Friz Quadrata", path = "Fonts\\FRIZQT__.TTF" },
    { key = "arialn", name = "Arial Narrow", path = "Fonts\\ARIALN.TTF" },
    { key = "2002", name = "2002", path = "Fonts\\2002.TTF" },
    { key = "morpheus", name = "Morpheus", path = "Fonts\\MORPHEUS.TTF" },
}

Defaults.TEXTS = {
    count = {
        show = true, font = "default", size = 12, point = "BOTTOMRIGHT", relPoint = "BOTTOMRIGHT",
        x = -1, y = 1, color = { r = 1, g = 1, b = 1, a = 1 },
    },
    time = {
        show = true, font = "default", size = 14, point = "CENTER", relPoint = "CENTER",
        x = 0, y = 0, color = { r = 1, g = 1, b = 1, a = 1 }, decimalsBelow = 0,
    },
}

function Defaults.NewEntry(uid, spellID)
    return {
        uid = uid,
        spellID = spellID,
        exactID = false,
        extraIDs = {},
        onlyMine = true,
        inactive = "hide",
        texts = CopyTable(Defaults.TEXTS),
        glow = ns.Glow.NewDefault(),
    }
end

function Defaults.NewGrid(uid, name, source)
    return {
        uid = uid,
        name = name,
        enabled = true,
        source = source,
        point = "CENTER", relPoint = "CENTER", x = 0, y = -180,
        scale = 1, alpha = 1,
        visibility = "always",
        iconSize = 36, spacing = 3, lineSpacing = 3,
        growth = "RIGHT", wrap = "DOWN",
        perLine = 8,
        align = "START",
        dimAlpha = 0.35,
        tooltips = true,
        iconStyle = "flat",
        dispelBorder = false,
        compactMissing = true,   -- v0.7.1: "Show when missing" icons slide together (one line)
        entries = {},
    }
end

-- Hard-coded druid test grids (v0.1 to v0.3). IDs checked in game through
-- /ga status; the rank scan adds the other ranks.
--
-- Cooldowns (v0.1):
--   22812 Barkskin (fixed)            5211 Bash (ranks 6798, 8983)
--   5215  Prowl (decimals below 5 s)  1850 Dash          29166 Innervate (fixed)
-- Buffs (v0.2):
--   1126  Mark of the Wild (fixed, any caster)   467 Thorns
--   774   Rejuvenation (decimals below 5 s)      16870 Clearcasting (Omen of Clarity)
-- Target debuffs (v0.3), always mine:
--   770   Faerie Fire (fixed)          8921 Moonfire (decimals below 5 s)
--   1235827 Lacerate (stack count; Forever ID)   1822 Rake   99 Demoralizing Roar
Defaults.TEST_GRIDS = {
    cooldown = {
        uid = 1, name = "Cooldowns", y = -180,
        list = {
            { spellID = 22812, inactive = "dim" },
            { spellID = 5211, inactive = "hide" },
            { spellID = 5215, inactive = "hide", decimalsBelow = 5 },
            { spellID = 1850, inactive = "hide" },
            { spellID = 29166, inactive = "dim" },
        },
    },
    buff = {
        uid = 2, name = "Buffs", y = -130,
        list = {
            { spellID = 1126, inactive = "dim", onlyMine = false },
            { spellID = 467, inactive = "hide" },
            { spellID = 774, inactive = "hide", decimalsBelow = 5 },
            { spellID = 16870, inactive = "hide" },
        },
        -- /ga test buff: compact, any caster
        override = { inactive = "hide", onlyMine = false },
    },
    debuff = {
        uid = 3, name = "Target debuffs", y = -80, visibility = "target",
        list = {
            { spellID = 770, inactive = "dim" },
            { spellID = 8921, inactive = "hide", decimalsBelow = 5 },
            { spellID = 1235827, inactive = "hide" },
            { spellID = 1822, inactive = "hide" },
            { spellID = 99, inactive = "hide" },
        },
    },
}

-- Builds the hard-coded test grid for `source` ("cooldown", "buff" or
-- "debuff"). `spellIDs` (optional) replaces the default list for the session.
function Defaults.BuildTestGrid(source, spellIDs)
    local L = ns.L
    local spec = assert(Defaults.TEST_GRIDS[source], "unknown source")
    local grid = Defaults.NewGrid(spec.uid, L[spec.name], source)
    grid.y = spec.y
    grid.visibility = spec.visibility or grid.visibility
    local list = spec.list
    if spellIDs then
        local override = spec.override or { inactive = "hide" }
        list = {}
        for i = 1, #spellIDs do
            list[i] = { spellID = spellIDs[i], inactive = override.inactive, onlyMine = override.onlyMine }
        end
    end
    for i = 1, #list do
        local item = list[i]
        local entry = Defaults.NewEntry(i, item.spellID)
        entry.inactive = item.inactive
        if item.onlyMine ~= nil then
            entry.onlyMine = item.onlyMine
        end
        if source == "debuff" then
            entry.onlyMine = true
        end
        if item.decimalsBelow then
            entry.texts.time.decimalsBelow = item.decimalsBelow
        end
        grid.entries[i] = entry
    end
    return grid
end

-- The three druid test grids, top to bottom ("/ga reset druid").
function Defaults.BuildDruidTestProfile()
    local grids = {
        Defaults.BuildTestGrid("debuff"),
        Defaults.BuildTestGrid("buff"),
        Defaults.BuildTestGrid("cooldown"),
    }
    local maxUID = 0
    for i = 1, #grids do
        local grid = grids[i]
        grid.nextEntryUID = #grid.entries + 1
        if grid.uid > maxUID then
            maxUID = grid.uid
        end
    end
    return { nextUID = maxUID + 1, grids = grids }
end

-- Profile for a new install: three empty grids, one per source, top to bottom.
function Defaults.BuildStarterProfile()
    local L = ns.L
    local debuffs = Defaults.NewGrid(1, L["Target debuffs"], "debuff")
    debuffs.y, debuffs.visibility = -80, "target"
    local buffs = Defaults.NewGrid(2, L["Buffs"], "buff")
    buffs.y = -130
    local cooldowns = Defaults.NewGrid(3, L["Cooldowns"], "cooldown")
    cooldowns.y = -180
    local grids = { debuffs, buffs, cooldowns }
    for i = 1, #grids do
        grids[i].nextEntryUID = 1
    end
    return { nextUID = 4, grids = grids }
end
