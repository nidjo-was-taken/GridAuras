-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Entry in the game's Settings > AddOns list, with a button that opens our
-- own window. Uses Settings.RegisterCanvasLayoutCategory and
-- Settings.RegisterAddOnCategory (present in Forever's Blizzard_Settings_Shared);
-- skipped quietly when they are missing.

local ADDON, ns = ...
local W = ns.Widgets

local SettingsEntry = ns:NewModule("SettingsEntry")

function SettingsEntry:OnEnable()
    local L = ns.L
    if not (Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory) then
        return
    end
    local panel = CreateFrame("Frame")
    local title = W.Label(panel, string.format(L["GridAuras %s"], ns.VERSION), "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    local text = W.Label(panel, L["GridAuras has its own options window."], "GameFontHighlight")
    text:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    -- Blizzard's panel is not closed from here (that could taint it); our
    -- window opens above it (strata FULLSCREEN).
    local open = W.Button(panel, L["Open GridAuras options"], 200, function()
        ns.Options.Open()
    end)
    open:SetPoint("TOPLEFT", text, "BOTTOMLEFT", 0, -12)
    local slash = W.Label(panel, L["You can also type /gridauras or /ga."], "GameFontDisable")
    slash:SetPoint("TOPLEFT", open, "BOTTOMLEFT", 0, -10)

    local ok, category = pcall(Settings.RegisterCanvasLayoutCategory, panel, "GridAuras")
    if ok and category then
        pcall(Settings.RegisterAddOnCategory, category)
    end
end
