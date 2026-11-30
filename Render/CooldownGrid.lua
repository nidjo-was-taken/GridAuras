-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Cooldown grids: one instance per saved grid with source "cooldown".
--
-- Icons are our own frames. "On a real cooldown" comes from
-- C_Spell.GetSpellCooldown: isActive and isOnGCD are never secret, so the
-- show / hide / dim decision and the layout are plain Lua, also in combat.
-- Timings stay inside duration objects, which go straight to the Cooldown
-- swipe and to a DurationTextBinding for the remaining-time text.

--
-- Glows (Render/Glow.lua): a gate frame of ours per button carries the
-- never-secret conditions and the remaining-time curve as its alpha. The
-- visual is ours too.

local ADDON, ns = ...
local Events, Compat, Layout, Ranks = ns.Events, ns.Compat, ns.Layout, ns.Ranks
local Glow, GlowRender = ns.Glow, ns.GlowRender

local CooldownGrid = ns:NewModule("CooldownGrid")
ns.CooldownGrid = CooldownGrid

local instances = {}       -- every instance ever created (inactive ones keep their frames)
local spellbookIDs = {}    -- shared by all instances

local providers = {
    getName = Compat.GetSpellName,
    getSubtext = Compat.GetSpellSubtext,
    isKnown = Compat.IsSpellKnown,
    spellbookIDs = spellbookIDs,
    cache = nil,
}

------------------------------------------------------------------------------
-- Shared button helpers

local requestUpdate    -- coalescer, set in OnInit

local function OnCooldownDone()
    requestUpdate.Request()
end

local function OnEnter(button)
    local owner = button.owner
    if not owner.grid or not owner.grid.tooltips or ns.Holder.unlocked or not button.queryID then
        return
    end
    -- Owning by UIParent at the cursor avoids SetOwner refusals seen in game.
    if pcall(GameTooltip.SetOwner, GameTooltip, UIParent, "ANCHOR_CURSOR") then
        if pcall(GameTooltip.SetSpellByID, GameTooltip, button.queryID) then
            GameTooltip:Show()
        end
    end
end

local function OnLeave()
    GameTooltip:Hide()
end

local function CreateCooldown(parent)
    local ok, cooldown = pcall(CreateFrame, "Cooldown", nil, parent, "CooldownFrameTemplate")
    if not ok or not cooldown then
        cooldown = CreateFrame("Cooldown", nil, parent)
    end
    cooldown:SetAllPoints()
    pcall(cooldown.SetHideCountdownNumbers, cooldown, true)
    pcall(cooldown.SetDrawEdge, cooldown, false)
    cooldown:SetScript("OnCooldownDone", OnCooldownDone)
    return cooldown
end

-- Never compares a secret value: the secret check comes first.
local function IsTrue(value)
    return not Compat.IsSecret(value) and value == true
end

local function SetCurveAlpha(button)
    button.glowGate:SetAlpha(button.glowDuration:EvaluateRemainingDuration(button.glowCurve))
end

-- Called by GlowRender's throttled OnUpdate while the button is tracked.
local function EvaluateGlowCurve(button)
    if not pcall(SetCurveAlpha, button) then
        button.glowGate:SetAlpha(0)
    end
end

local function SetBindingEnabled(button, enabled)
    local binding = button.binding
    if binding then
        pcall(binding.SetEnabled, binding, enabled)
    end
    if not enabled then
        button.timeText:SetText("")
    end
end

------------------------------------------------------------------------------
-- Instance

local Instance = {}
Instance.__index = Instance

function CooldownGrid.New()
    local self = setmetatable({}, Instance)
    self.buttons = {}        -- pool, index = entry position
    self.buttonCount = 0     -- buttons in use
    self.metrics = {}
    instances[#instances + 1] = self
    return self
end

function Instance:CreateButton()
    local button = CreateFrame("Frame", nil, self.holder)
    button.owner = self
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetAllPoints()


    button.cooldown = CreateCooldown(button)
    button.skin = { icon = button.icon, cooldown = button.cooldown }

    -- Texts sit above the swipe.
    local textFrame = CreateFrame("Frame", nil, button)
    textFrame:SetAllPoints()
    textFrame:SetFrameLevel(button.cooldown:GetFrameLevel() + 2)
    button.countText = textFrame:CreateFontString(nil, "OVERLAY")
    button.timeText = textFrame:CreateFontString(nil, "OVERLAY")

    if C_DurationUtil and C_DurationUtil.CreateDurationTextBinding then
        local ok, binding = pcall(C_DurationUtil.CreateDurationTextBinding)
        if ok and binding then
            pcall(binding.SetFontString, binding, button.timeText)
            pcall(binding.SetZeroDurationText, binding, "")
            pcall(binding.SetExpiredText, binding, "")
            button.binding = binding
        end
    end

    button:SetScript("OnEnter", OnEnter)
    button:SetScript("OnLeave", OnLeave)
    button.glowPlan = {}
    button.EvaluateGlowCurve = EvaluateGlowCurve
    button:Hide()
    return button
end

------------------------------------------------------------------------------
-- Glow

-- Builds the glow of a button from its plan (our own frames only).
function Instance:ConfigureGlow(button)
    local plan = button.glowPlan
    local entry = button.entry
    button.glowUsable = false
    if not plan.on then
        if button.glowGate then
            button.glowGate:SetAlpha(0)
            button.glowGate:Hide()
        end
        GlowRender.Track(button, false)
        return
    end
    if not button.glowGate then
        button.glowGate = GlowRender.NewGate(self.holder, self.holder:GetFrameLevel() + 20)
    end
    local gate = button.glowGate
    gate:Show()
    button.glowVisual = button.glowVisual or GlowRender.NewVisual(gate, false)
    button.glowVisual:Show()
    GlowRender.ApplyVisual(button.glowVisual, entry.glow, button, self.metrics.size, self.pixel, false)
    button.glowUsable = true

    if plan.timeBelow > 0 then
        button.glowCurve = button.glowCurve or GlowRender.NewCurve()
        GlowRender.SetCurveThreshold(button.glowCurve, plan.timeBelow)
    end
end

-- Applies the conditions (no allocation): gate alpha 0, 1 or the curve.
function Instance:UpdateGlow(button)
    local gate = button.glowGate
    if not gate then
        return
    end
    local plan = button.glowPlan
    local State = ns.State
    local open = plan.on and button.glowUsable and button.visible and self.active
        and Glow.StaticGate(plan, State.inCombat, State.hostileTarget, ns.Holder.unlocked)
    local state = open and Glow.CooldownState(plan, button.onCooldown) or Glow.OFF
    if state == Glow.CURVE and not (button.glowCurve and button.glowDuration) then
        state = Glow.OFF
    end
    if state == Glow.CURVE then
        GlowRender.Track(button, true)
        EvaluateGlowCurve(button)
    else
        GlowRender.Track(button, false)
        gate:SetAlpha(state == Glow.ON and 1 or 0)
    end
end

function Instance:UpdateGlows()
    for i = 1, self.buttonCount do
        self:UpdateGlow(self.buttons[i])
    end
end

function Instance:OnStateChanged()
    self:ApplyVisibility()
    self:UpdateGlows()
end

-- Mouse: motion only (tooltips) so clicks pass through; nothing while
-- unlocked (the holder's mover takes the drag).
function Instance:ApplyMouse(button)
    local wantMotion = self.grid.tooltips and not ns.Holder.unlocked
    if button.SetMouseMotionEnabled and button.SetMouseClickEnabled then
        button:SetMouseClickEnabled(false)
        button:SetMouseMotionEnabled(wantMotion)
    else
        button:EnableMouse(wantMotion)
    end
end

function Instance:ConfigureButton(button, entry)
    button.entry = entry
    button.family = Ranks.BuildFamily(entry, providers, button.family)
    button.queryID = Ranks.PickCooldownID(entry, button.family, providers)
    -- Known-spell rule: a cooldown the character cannot cast is not shown.
    button.valid = Compat.GetSpellName(entry.spellID) ~= nil
        and Ranks.IsFamilyKnown(button.family, providers.isKnown)

    local size = self.metrics.size
    button:SetSize(size, size)
    ns.IconStyle.ApplySkin(button, button.skin, self.grid.iconStyle, "cooldown", size, self.pixel)
    button.icon:SetTexture(Compat.GetSpellTexture(button.queryID) or 134400)

    ns.IconStyle.ApplyText(button.countText, entry.texts.count, button)
    ns.IconStyle.ApplyText(button.timeText, entry.texts.time, button)
    button.countText:SetText("")
    button.timeText:SetText("")

    local formatter = ns.IconStyle.NewTimeFormatter(entry.texts.time.decimalsBelow)
    if button.binding and formatter then
        pcall(button.binding.SetFormatter, button.binding, formatter)
    end
    SetBindingEnabled(button, false)
    button.hasDuration = false
    button.cooldown:Clear()

    local maxCharges = 0
    if C_Spell.GetSpellCharges then
        local ok, info = pcall(C_Spell.GetSpellCharges, button.queryID)
        if ok and info and type(info.maxCharges) == "number" and not Compat.IsSecret(info.maxCharges) then
            maxCharges = info.maxCharges
        end
    end
    button.hasCharges = maxCharges > 1
    button.countText:SetShown(button.hasCharges and entry.texts.count.show ~= false)

    button.visible = nil
    self:ApplyMouse(button)

    Glow.Resolve(entry.glow, "cooldown", ns.Schema.IsFixed(entry), button.glowPlan)
    self:ConfigureGlow(button)
end

-- Updates one button. Returns true when its visibility changed.
function Instance:UpdateButton(button)
    local entry = button.entry
    local id = button.queryID
    local onCooldown, charging = false, false

    if button.valid then
        local ok, info = pcall(C_Spell.GetSpellCooldown, id)
        if ok and info then
            onCooldown = IsTrue(info.isActive) and not IsTrue(info.isOnGCD)
        end
        if button.hasCharges then
            local okCharges, chargeInfo = pcall(C_Spell.GetSpellCharges, id)
            charging = okCharges and chargeInfo ~= nil and IsTrue(chargeInfo.isActive)
            -- The count string may be secret: pass it to the widget without
            -- testing it.
            local okCount, countText = pcall(C_Spell.GetSpellDisplayCount, id)
            if okCount then
                button.countText:SetText(countText)
            else
                button.countText:SetText("")
            end
        end
    end

    local duration
    if onCooldown then
        local ok, value = pcall(C_Spell.GetSpellCooldownDuration, id, true)
        if ok then
            duration = value
        end
    elseif charging and C_Spell.GetSpellChargeDuration then
        local ok, value = pcall(C_Spell.GetSpellChargeDuration, id)
        if ok then
            duration = value
        end
    end

    if duration then
        pcall(button.cooldown.SetCooldownFromDurationObject, button.cooldown, duration, true)
        if button.binding then
            pcall(button.binding.SetDuration, button.binding, duration)
        end
        SetBindingEnabled(button, entry.texts.time.show ~= false)
        button.hasDuration = true
    elseif button.hasDuration then
        -- Clear only once: Clear() may fire OnCooldownDone, which requests
        -- another update.
        button.hasDuration = false
        button.cooldown:Clear()
        SetBindingEnabled(button, false)
    end

    local ready = not onCooldown
    local dimmed = ready and entry.inactive == "dim"
    button.icon:SetDesaturated(dimmed)
    button:SetAlpha(dimmed and (self.grid.dimAlpha or 0.35) or 1)

    local visible = button.valid and (ns.Holder.unlocked or not ready or ns.Schema.IsFixed(entry))
    local changed = visible ~= button.visible
    button.visible = visible
    button.onCooldown = onCooldown
    button.glowDuration = onCooldown and duration or nil
    self:UpdateGlow(button)
    return changed
end

function Instance:ApplyLayout()
    local m, buttons = self.metrics, self.buttons
    local visibleCount = 0
    for i = 1, self.buttonCount do
        if buttons[i].visible then
            visibleCount = visibleCount + 1
        end
    end
    local index = 0
    for i = 1, self.buttonCount do
        local button = buttons[i]
        if button.visible then
            index = index + 1
            local x, y = Layout.CellOffset(m, index, visibleCount)
            button:ClearAllPoints()
            button:SetPoint(m.origin, self.holder, m.origin, x, y)
            button:Show()
        else
            button:Hide()
        end
    end
end

function Instance:UpdateAll()
    if not self.active then
        return
    end
    local layoutChanged = false
    for i = 1, self.buttonCount do
        if self:UpdateButton(self.buttons[i]) then
            layoutChanged = true
        end
    end
    if layoutChanged then
        self:ApplyLayout()
    end
end

function Instance:ApplyVisibility()
    if not self.holder then
        return
    end
    if not self.active then
        self.holder:Hide()
        return
    end
    local State = ns.State
    self.holder:SetShown(ns.Visibility.IsShown(self.grid.visibility, State.inCombat, State.hasTarget, ns.Holder.unlocked))
end

function Instance:OnLockChanged()
    if not self.holder then
        return
    end
    ns.Holder.ApplyLock(self.holder)
    if self.active then
        for i = 1, self.buttonCount do
            self:ApplyMouse(self.buttons[i])
        end
        self:UpdateAll()
        self:ApplyLayout()
    end
    self:ApplyVisibility()
end

local scratchFamily = {}

-- Entries that will be shown: the spell exists and the character knows it.
local function CountValidEntries(grid)
    local n = 0
    for i = 1, #grid.entries do
        local entry = grid.entries[i]
        if Compat.GetSpellName(entry.spellID) then
            Ranks.BuildFamily(entry, providers, scratchFamily)
            if Ranks.IsFamilyKnown(scratchFamily, providers.isKnown) then
                n = n + 1
            end
        end
    end
    return n
end

-- (Re)builds from `grid` (a saved grid table). Our frames are not
-- protected, so this is allowed in combat too.
function Instance:Build(grid)
    self.grid = grid
    self.active = grid.enabled ~= false
    if not self.holder then
        self.holder = ns.Holder.Create(grid)
    else
        self.holder.grid = grid
        ns.Holder.ApplySettings(self.holder)
    end

    ns.Spellbook.Scan(spellbookIDs)
    providers.cache = ns.RankCache.cache
    self.pixel = ns.IconStyle.PixelSize(self.holder)
    Layout.Compute(grid, CountValidEntries(grid), self.metrics)
    self.holder:SetSize(self.metrics.width, self.metrics.height)

    local entries, buttons = grid.entries, self.buttons
    for i = 1, #entries do
        local button = buttons[i]
        if not button then
            button = self:CreateButton()
            buttons[i] = button
        end
        self:ConfigureButton(button, entries[i])
    end
    for i = #entries + 1, self.buttonCount do
        buttons[i].entry = nil
        buttons[i]:Hide()
        buttons[i].glowPlan.on = false
        self:ConfigureGlow(buttons[i])
    end
    self.buttonCount = #entries

    self:UpdateAll()
    self:ApplyLayout()
    ns.Holder.ApplyLock(self.holder)
    self:ApplyVisibility()
end

-- Hides an instance whose grid is gone (frames are kept for reuse).
function Instance:Deactivate()
    self.active = false
    self:ApplyVisibility()
end

function Instance:IsShown()
    return self.holder ~= nil and self.holder:IsShown()
end

-- Status lines for /ga status (allocates, only called on demand).
function Instance:GetStatusLines()
    local L = ns.L
    local lines = {}
    for i = 1, self.buttonCount do
        local button = self.buttons[i]
        local entry = button.entry
        local name = Compat.GetSpellName(entry.spellID)
        if name then
            local used = string.format("%s (%d)", Compat.GetSpellName(button.queryID) or "?", button.queryID)
            local known = Compat.IsSpellKnown(button.queryID) and L["yes"] or L["no"]
            lines[#lines + 1] = string.format(L["  %d. %s (%d) -> using %s, known: %s, ranks: %s"],
                i, name, entry.spellID, used, known, Ranks.FormatList(button.family, 15))
            if entry.glow and entry.glow.enabled then
                lines[#lines + 1] = GlowRender.StatusLine(button.glowPlan, button.glowUsable == true, nil)
            end
        else
            lines[#lines + 1] = string.format(L["  %d. unknown spell ID %d"], i, entry.spellID)
        end
    end
    return lines
end

------------------------------------------------------------------------------
-- Module events (shared by every instance)

local function UpdateAllInstances()
    for i = 1, #instances do
        instances[i]:UpdateAll()
    end
end

local function ForEach(method)
    return function()
        for i = 1, #instances do
            instances[i][method](instances[i])
        end
    end
end

function CooldownGrid:OnInit()
    requestUpdate = Events:NewCoalescer(UpdateAllInstances)
end

function CooldownGrid:OnEnable()
    Events:On("SPELL_UPDATE_COOLDOWN", requestUpdate.Request)
    Events:On("SPELL_UPDATE_CHARGES", requestUpdate.Request)
    Events:On("PLAYER_ENTERING_WORLD", requestUpdate.Request)
    Events:On("GA_STATE_CHANGED", ForEach("OnStateChanged"))
    Events:On("GA_LOCK_CHANGED", ForEach("OnLockChanged"))
end
