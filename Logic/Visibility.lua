-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Pure visibility rules for grids. No WoW API is used here.

local ADDON, ns = ...

local Visibility = {}
ns.Visibility = Visibility

Visibility.MODES = { "always", "combat", "target", "combatOrTarget" }

local valid = {}
for i = 1, #Visibility.MODES do
    valid[Visibility.MODES[i]] = true
end

function Visibility.IsValidMode(mode)
    return valid[mode] == true
end

-- Returns true when a grid with this visibility mode should be shown.
-- An unlocked grid is always shown so it can be moved.
function Visibility.IsShown(mode, inCombat, hasTarget, unlocked)
    if unlocked then
        return true
    end
    if mode == "combat" then
        return inCombat == true
    elseif mode == "target" then
        return hasTarget == true
    elseif mode == "combatOrTarget" then
        return inCombat == true or hasTarget == true
    end
    -- "always" and unknown modes.
    return true
end
