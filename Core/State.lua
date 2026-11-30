-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Tracks combat, target and restriction state, and fires "GA_STATE_CHANGED"
-- when any of it changes.
--
-- Combat comes from PLAYER_REGEN_DISABLED/ENABLED themselves, because
-- InCombatLockdown() is still false while PLAYER_REGEN_DISABLED is handled.
-- Restriction flags can lag their event by a frame, so they are read again
-- on the next frame.

local ADDON, ns = ...
local Events = ns.Events

local State = ns:NewModule("State")
ns.State = State

State.inCombat = false
State.hasTarget = false
State.aurasSecret = false
State.cooldownsSecret = false

local function ReadFlag(namespace, functionName)
    if namespace and namespace[functionName] then
        local ok, value = pcall(namespace[functionName])
        if ok and value == true then
            return true
        end
    end
    return false
end

local function ReadTarget()
    local ok, exists = pcall(UnitExists, "target")
    if not ok then
        return false
    end
    if ns.Compat.IsSecret(exists) then
        -- Cannot branch on it; assume a target so "with a target" grids show.
        return true
    end
    return exists == true or exists == 1
end

-- Re-reads every flag. Returns true when something changed.
local function ReadAll()
    local aurasSecret = ReadFlag(C_Secrets, "ShouldAurasBeSecret")
    local cooldownsSecret = ReadFlag(C_Secrets, "ShouldCooldownsBeSecret")
    local hasTarget = ReadTarget()
    local changed = aurasSecret ~= State.aurasSecret
        or cooldownsSecret ~= State.cooldownsSecret
        or hasTarget ~= State.hasTarget
    State.aurasSecret = aurasSecret
    State.cooldownsSecret = cooldownsSecret
    State.hasTarget = hasTarget
    return changed
end

local function Notify()
    Events:Fire("GA_STATE_CHANGED")
end

-- Next-frame re-check, created once.
local recheck = Events:NewCoalescer(function()
    if ReadAll() then
        Notify()
    end
end)

local function OnRestrictionEvent()
    ReadAll()
    Notify()
    recheck.Request()
end

local function OnRegenDisabled()
    State.inCombat = true
    OnRestrictionEvent()
end

local function OnRegenEnabled()
    State.inCombat = false
    OnRestrictionEvent()
end

local function OnTargetChanged()
    if ReadAll() then
        Notify()
    end
end

function State:OnEnable()
    -- At login or /reload in combat, PLAYER_REGEN_DISABLED has already fired.
    local ok, locked = pcall(InCombatLockdown)
    self.inCombat = ok and locked == true
    ReadAll()

    Events:On("PLAYER_REGEN_DISABLED", OnRegenDisabled)
    Events:On("PLAYER_REGEN_ENABLED", OnRegenEnabled)
    Events:On("PLAYER_TARGET_CHANGED", OnTargetChanged)
    Events:On("PLAYER_ENTERING_WORLD", OnRestrictionEvent)
    -- These may not exist on every client; Events:On refuses unknown events.
    Events:On("ADDON_RESTRICTION_STATE_CHANGED", OnRestrictionEvent)
    Events:On("PVP_MATCH_ACTIVE", OnRestrictionEvent)
    Events:On("PVP_MATCH_INACTIVE", OnRestrictionEvent)
    Events:On("PVP_MATCH_COMPLETE", OnRestrictionEvent)
    Events:On("PVP_MATCH_STATE_CHANGED", OnRestrictionEvent)

    Notify()
end
