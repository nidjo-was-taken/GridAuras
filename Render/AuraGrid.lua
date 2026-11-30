-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Aura grids on Blizzard's native AuraContainer: one instance per grid
-- (created by Render/Grids.lua from the saved profile).
--
-- The container reads auras in Blizzard's secure code, so display works in
-- combat with secret aura data. Our Lua never reads aura data here.
--   * compact entry ("hide, the grid compacts") = one aura group with
--     maxFrameCount 1; the flow layout skips empty groups.
--   * fixed entry ("keep the slot", dimmed or not) = one aura slot anchored
--     on a placeholder that we own (dimmed for "dim", in colour for "keep");
--     the live button covers it.
-- Fixed entries come first, then the compact area (see Layout.CompactAnchor).
--
-- Sources: "buff" = unit player, HELPFUL (or HELPFUL|PLAYER when onlyMine);
-- "debuff" = unit target, HARMFUL|PLAYER. Spell-ID filtering works only for
-- buffs on friendly units and debuffs on hostile units, so debuff grids only
-- work on hostile targets (friendly targets are not supported by design).
--
-- Aura buttons cannot be touched by our code while auras are secret, so every
-- (re)build runs out of combat with non-secret auras; requests made earlier
-- wait for that.

local ADDON, ns = ...
local Events, Compat, Layout, Ranks, IconStyle = ns.Events, ns.Compat, ns.Layout, ns.Ranks, ns.IconStyle
local Glow, GlowRender = ns.Glow, ns.GlowRender

local AuraGrid = ns:NewModule("AuraGrid")
ns.AuraGrid = AuraGrid

local TEMPLATE = "CustomAuraContainerTemplate"
local UNITS = { buff = "player", debuff = "target" }

local regions = setmetatable({}, { __mode = "k" })   -- button -> our regions (all grids)
local instances = {}                                 -- every instance ever created

local providers = {
    getName = Compat.GetSpellName,
    getSubtext = Compat.GetSpellSubtext,
    isKnown = Compat.IsSpellKnown,
    spellbookIDs = nil,   -- the rank scan covers every rank, known or not
    cache = nil,
}

local function CanModify()
    local State = ns.State
    return not State.inCombat and not State.aurasSecret
end

------------------------------------------------------------------------------
-- Instance

local Instance = {}
Instance.__index = Instance

-- One instance per saved grid of source "buff" or "debuff". The source of an
-- instance never changes (its container is bound to one unit).
function AuraGrid.New(source)
    assert(UNITS[source], "aura grids need source buff or debuff")
    local self = setmetatable({}, Instance)
    instances[#instances + 1] = self
    self.source = source
    self.unit = UNITS[source]
    self.metrics = {}
    self.fixedEntries, self.compactEntries = {}, {}
    self.families = {}      -- key -> family map (reused)
    self.styles = {}        -- key -> entry used to style that key's buttons
    self.inits = {}         -- key -> initializeFrame callback (created once per key)
    self.groupKeys = {}     -- key -> true once AddAuraGroup succeeded
    self.slotButtons = {}   -- key -> slot button
    self.usedKeys = {}      -- keys used by the current build
    self.placeholders = {}  -- position -> placeholder frame
    self.placeholderCount = 0
    self.reported = {}
    self.flow = {}          -- compact-area layout, shared with the glow mirrors
    self.glows = {}         -- entry uid -> glow record
    return self
end

function Instance:Report(err)
    local message = tostring(err)
    self.lastError = message
    if not self.reported[message] then
        self.reported[message] = true
        local name = (self.grid and self.grid.name) or self.source
        ns:Print(string.format(ns.L["%s grid error: %s"], name, message))
    end
end

-- Calls object:method(...) under pcall and reports a failure.
function Instance:Call(object, method, ...)
    local fn = object and object[method]
    if not fn then
        self:Report("missing method " .. tostring(method))
        return false
    end
    local ok, result = pcall(fn, object, ...)
    if not ok then
        self:Report(method .. ": " .. tostring(result))
        return false
    end
    return true, result
end

function Instance:FilterFor(entry)
    if self.source == "debuff" then
        return "HARMFUL|PLAYER"
    end
    return entry.onlyMine and "HELPFUL|PLAYER" or "HELPFUL"
end

------------------------------------------------------------------------------
-- Buttons

local function CreateCooldown(parent)
    local ok, cooldown = pcall(CreateFrame, "Cooldown", nil, parent, "CooldownFrameTemplate")
    if not ok or not cooldown then
        cooldown = CreateFrame("Cooldown", nil, parent)
    end
    cooldown:SetAllPoints()
    pcall(cooldown.SetHideCountdownNumbers, cooldown, true)
    pcall(cooldown.SetDrawEdge, cooldown, false)
    pcall(cooldown.SetReverse, cooldown, true)
    return cooldown
end

-- Icon skin of a container button. On debuff grids with the Blizzard style
-- the border is registered with the button (AddDispelTypeTexture, style
-- Border): the AuraContainer itself picks the game's border for the aura's
-- dispel type, so our Lua never reads the aura. Switching back to Flat
-- unregisters it.
-- Registers (want) or unregisters a texture as a native dispel-type texture
-- of the button; `flag` is the skin field that records it.
function Instance:SyncDispelTexture(button, skin, flag, texture, want, style)
    if want and not skin[flag] then
        local ok = style ~= nil and self:Call(button, "AddDispelTypeTexture", texture, {
            style = style,
            showWhenHarmful = true,
            showWithoutDispelType = true,
        })
        if ok then
            skin[flag] = true
        end
    elseif not want and skin[flag] then
        if self:Call(button, "RemoveDispelTypeTexture", texture) then
            skin[flag] = false
            pcall(texture.SetVertexColor, texture, 1, 1, 1, 1)
            pcall(texture.Hide, texture)
        end
    end
end

-- Icon skin of a container button. "Colored debuff border" (debuff grids,
-- grid.dispelBorder): the border is registered with the button
-- (AddDispelTypeTexture) so the AuraContainer itself colours it by the
-- aura's dispel type; our Lua never reads the aura. Blizzard style: the
-- game's debuff border atlas (style Border). Flat style: the 1 px border,
-- drawn white and tinted by the game (style PreserveAsset). Option off:
-- both unregistered (Flat stays black, Blizzard shows no border).
function Instance:ApplyButtonSkin(button, r, size)
    local style = self.grid.iconStyle
    local skin = r.skin
    local colored = self.source == "debuff" and self.grid.dispelBorder == true
    local styles = Enum and Enum.CustomAuraButtonDispelTypeTextureStyle
    skin.showDebuffBorder = colored
    IconStyle.ApplySkin(button, skin, style, self.source, size, self.pixel)
    self:SyncDispelTexture(button, skin, "nativeDispel", skin.debuffBorder,
        colored and style == "blizzard", styles and styles.Border)
    self:SyncDispelTexture(button, skin, "nativeFlat", skin.border,
        colored and style ~= "blizzard", styles and styles.PreserveAsset)
    IconStyle.ApplySkin(button, skin, style, self.source, size, self.pixel)
end

-- "Show tooltips" off: no mouse motion on the button (no tooltip), clicks
-- unchanged. SetMouseMotionEnabled is a protected function in Forever's
-- API; if the client refuses it on Blizzard's aura buttons, say so once
-- (AuraGrid.tooltipRefused, shown in the Layout tab) instead of ignoring it.
-- The native tooltip only comes from the button's OnEnter_Intrinsic (Forever
-- AuraButton.lua), which needs mouse motion: it is set explicitly both ways
-- (on = motion enabled, off = disabled); clicks are not touched.
function Instance:ApplyTooltipMouse(button)
    local r = regions[button]
    local wanted = self.grid.tooltips ~= false
    if not r or r.motionEnabled == wanted then
        return
    end
    local ok = button.SetMouseMotionEnabled ~= nil
        and pcall(button.SetMouseMotionEnabled, button, wanted)
    if ok then
        r.motionEnabled = wanted
    elseif not AuraGrid.tooltipRefused then
        AuraGrid.tooltipRefused = true
        ns:Print(ns.L["The game refused mouse hover on buff and debuff icons: their tooltips cannot be switched on or off."])
    end
end

-- Applies size and texts of `entry` to a container button (out of combat).
function Instance:StyleButton(button, entry)
    local r = regions[button]
    if not r or not entry then
        return
    end
    local size = self.metrics.size
    button:SetSize(size, size)
    self:ApplyButtonSkin(button, r, size)
    self:ApplyTooltipMouse(button)

    local count, time = entry.texts.count, entry.texts.time
    IconStyle.ApplyText(r.count, count, button)
    IconStyle.ApplyText(r.time, time, button)

    if count.show ~= false then
        self:Call(button, "SetApplicationCount", r.count)
    else
        self:Call(button, "ClearApplicationCount")
        r.count:SetText("")
    end

    if time.show ~= false then
        local formatter = IconStyle.NewTimeFormatter(time.decimalsBelow)
        if formatter then
            self:Call(button, "SetDurationText", r.time, { textFormatter = formatter })
        else
            self:Call(button, "SetDurationText", r.time)
        end
    else
        self:Call(button, "ClearDurationText")
        r.time:SetText("")
    end
end

function Instance:InitButton(button, key)
    local r = {}
    r.icon = button:CreateTexture(nil, "ARTWORK")
    r.icon:SetAllPoints()
    self:Call(button, "SetIcon", r.icon)

    r.cooldown = CreateCooldown(button)
    r.skin = { icon = r.icon, cooldown = r.cooldown }
    self:Call(button, "SetDurationCooldown", r.cooldown)

    local textFrame = CreateFrame("Frame", nil, button)
    textFrame:SetAllPoints()
    textFrame:SetFrameLevel(r.cooldown:GetFrameLevel() + 2)
    r.count = textFrame:CreateFontString(nil, "OVERLAY")
    r.time = textFrame:CreateFontString(nil, "OVERLAY")

    regions[button] = r
    self:StyleButton(button, self.styles[key])
end

-- One callback per key, created once; the container calls it for each new
-- button of that group or slot.
function Instance:GetInit(key)
    local init = self.inits[key]
    if not init then
        init = function(button)
            local ok, err = pcall(self.InitButton, self, button, key)
            if not ok then
                self:Report("initializeFrame: " .. tostring(err))
            end
        end
        self.inits[key] = init
    end
    return init
end

function Instance:RestyleGroup(key, entry)
    local ok, count = self:Call(self.container, "GetAuraGroupFrameCount", key)
    if not ok then
        return
    end
    for i = 1, count do
        local okFrame, button = self:Call(self.container, "GetAuraGroupFrame", key, i)
        if okFrame and button then
            pcall(self.StyleButton, self, button, entry)
        end
    end
end

------------------------------------------------------------------------------
-- Placeholders (our frames, under the live buttons)

function Instance:PlacePlaceholder(position, entry, x, y, isFixed)
    local frame = self.placeholders[position]
    if not frame then
        frame = CreateFrame("Frame", nil, self.holder)
        frame:SetFrameLevel(self.holder:GetFrameLevel() + 1)
        frame.icon = frame:CreateTexture(nil, "ARTWORK")
        frame.icon:SetAllPoints()
        frame.skin = { icon = frame.icon }
        self.placeholders[position] = frame
    end
    local m = self.metrics
    frame.isFixed = isFixed
    frame:SetSize(m.size, m.size)
    -- "keep": a plain icon in colour at full opacity, no debuff border.
    local keep = isFixed and entry.inactive == "keep"
    frame.skin.showDebuffBorder = not keep and self.source == "debuff" and self.grid.dispelBorder == true
    IconStyle.ApplySkin(frame, frame.skin, self.grid.iconStyle, self.source, m.size, self.pixel)
    frame.icon:SetTexture(Compat.GetSpellTexture(entry.spellID) or 134400)
    frame.icon:SetDesaturated(not keep)
    if keep then
        frame:SetAlpha(1)
    else
        frame:SetAlpha(isFixed and (self.grid.dimAlpha or 0.35) or 0.6)
    end
    frame:ClearAllPoints()
    frame:SetPoint(m.origin, self.holder, m.origin, x, y)
    return frame
end

-- Fixed placeholders are always shown; compact ones only as an unlocked preview.
function Instance:ApplyPlaceholderVisibility()
    local unlocked = ns.Holder.unlocked
    local placeholders = self.placeholders
    for i = 1, #placeholders do
        local frame = placeholders[i]
        frame:SetShown(i <= self.placeholderCount and (frame.isFixed or unlocked))
    end
end

------------------------------------------------------------------------------
-- Build

local function FlowAxis(axis)
    local enum = AnchorUtil and AnchorUtil.FlowLayoutAxis
    if axis == "HORIZONTAL" then
        return enum and enum.Horizontal or 0
    end
    return enum and enum.Vertical or 1
end

function Instance:EnsureContainer()
    if self.container then
        return true
    end
    if not Compat.HasTemplate(TEMPLATE) then
        self:Report(TEMPLATE .. " not found")
        return false
    end
    local ok, frame = pcall(CreateFrame, "AuraContainer", nil, self.holder, TEMPLATE)
    if not ok or not frame then
        self:Report("CreateFrame AuraContainer: " .. tostring(frame))
        return false
    end
    self.container = frame
    -- Above the inset glows (holder + 2 to + 6), below the other glows (+ 20).
    frame:SetFrameLevel(self.holder:GetFrameLevel() + 10)
    self:Call(frame, "SetUnit", self.unit)
    return true
end

local scratchFamily = {}

-- Known-spell rule: debuff entries need a spell the character knows; buff
-- entries always show.
function Instance:IsEntryShown(entry)
    if not Compat.GetSpellName(entry.spellID) then
        return false
    end
    if not Ranks.NeedsKnownSpell(self.source) then
        return true
    end
    Ranks.BuildFamily(entry, providers, scratchFamily)
    return Ranks.IsFamilyKnown(scratchFamily, providers.isKnown)
end

function Instance:SplitEntries()
    local fixed, compact = self.fixedEntries, self.compactEntries
    for i = #fixed, 1, -1 do fixed[i] = nil end
    for i = #compact, 1, -1 do compact[i] = nil end
    local entries = self.grid.entries
    for i = 1, #entries do
        local entry = entries[i]
        if self:IsEntryShown(entry) then
            if ns.Schema.IsFixed(entry) then
                fixed[#fixed + 1] = entry
            else
                compact[#compact + 1] = entry
            end
        end
    end
end

function Instance:KeyFor(entry)
    -- "keep" and "dim" share the slot key: switching between them only
    -- restyles the placeholder.
    local kind = ns.Schema.IsFixed(entry) and "s" or "e"
    return "g" .. self.grid.uid .. kind .. entry.uid
end

function Instance:SetupCompact(entry, index, spacing, lineSpacing)
    local key = self:KeyFor(entry)
    local container, m = self.container, self.metrics
    self.usedKeys[key] = true
    self.styles[key] = entry
    local family = Ranks.BuildFamily(entry, providers, self.families[key])
    self.families[key] = family
    local filters = { includeSpellIDs = family }
    local layout = {
        groupSpacing = spacing,
        lineSpacing = lineSpacing,
        groupLineSpacing = lineSpacing,
        elementWidth = m.size,
        elementHeight = m.size,
        layoutIndex = index,
    }
    if not self.groupKeys[key] then
        local ok = self:Call(container, "AddAuraGroup", key, self:FilterFor(entry), {
            maxFrameCount = 1,
            candidateFilters = filters,
            layout = layout,
            initializeFrame = self:GetInit(key),
        })
        if ok then
            self.groupKeys[key] = true
        end
    else
        self:Call(container, "SetAuraGroupFilterString", key, self:FilterFor(entry))
        self:Call(container, "SetAuraGroupCandidateFilters", key, filters)
        self:Call(container, "SetAuraGroupLayout", key, layout)
        self:Call(container, "SetAuraGroupEnabled", key, true)
        self:RestyleGroup(key, entry)
    end
end

function Instance:SetupFixed(entry, index)
    local key = self:KeyFor(entry)
    local container, m = self.container, self.metrics
    self.usedKeys[key] = true
    self.styles[key] = entry
    local family = Ranks.BuildFamily(entry, providers, self.families[key])
    self.families[key] = family
    local filters = { includeSpellIDs = family }

    local button = self.slotButtons[key]
    if not button then
        local ok, result = self:Call(container, "AddAuraSlot", key, self:FilterFor(entry), {
            candidateFilters = filters,
            initializeFrame = self:GetInit(key),
        })
        if ok and result then
            button = result
            self.slotButtons[key] = button
        end
    else
        self:Call(container, "SetAuraSlotFilterString", key, self:FilterFor(entry))
        self:Call(container, "SetAuraSlotCandidateFilters", key, filters)
        self:Call(container, "SetAuraSlotEnabled", key, true)
        pcall(self.StyleButton, self, button, entry)
    end

    local x, y = Layout.CellOffset(m, index, #self.fixedEntries, "START")
    local placeholder = self:PlacePlaceholder(index, entry, x, y, true)
    if button then
        self:Call(button, "SetSize", m.size, m.size)
        self:Call(button, "ClearAllPoints")
        self:Call(button, "SetPoint", "CENTER", placeholder, "CENTER", 0, 0)
    end
end

function Instance:DisableUnused()
    for key in pairs(self.groupKeys) do
        if not self.usedKeys[key] then
            self:Call(self.container, "SetAuraGroupEnabled", key, false)
        end
    end
    for key in pairs(self.slotButtons) do
        if not self.usedKeys[key] then
            self:Call(self.container, "SetAuraSlotEnabled", key, false)
        end
    end
end

function Instance:ApplyVisibility()
    if not self.holder or not self.grid then
        return
    end
    local State = ns.State
    local shown = self.active
        and ns.Visibility.IsShown(self.grid.visibility, State.inCombat, State.hasTarget, ns.Holder.unlocked)
    local ok, err = pcall(self.holder.SetShown, self.holder, shown)
    if not ok then
        self:Report("holder SetShown: " .. tostring(err))
    end
end

function Instance:BuildNow(settings)
    self.grid = settings
    self.active = settings.enabled ~= false
    if not self.holder then
        self.holder = ns.Holder.Create(settings)
    else
        self.holder.grid = settings
        ns.Holder.ApplySettings(self.holder)
    end
    if not self:EnsureContainer() then
        return
    end
    providers.cache = ns.RankCache.cache
    self.pixel = IconStyle.PixelSize(self.holder)
    local container, m = self.container, self.metrics

    self:SplitEntries()
    local nFixed, nCompact = #self.fixedEntries, #self.compactEntries
    Layout.Compute(settings, nFixed + nCompact, m)
    -- Alignment is a cooldown-grid option: aura grids always start at the
    -- origin, whatever value is saved.
    m.align = "START"
    self.holder:SetSize(Layout.AuraGridSize(m, nFixed, nCompact))

    local spacing = m.step - m.size
    local lineSpacing = m.lineStep - m.size
    local axis, hSign, vSign = Layout.FlowDirections(m)
    local point, x, y, cells = Layout.CompactAnchor(m, nFixed)
    local flow = self.flow
    flow.axis, flow.hSign, flow.vSign = FlowAxis(axis), hSign, vSign
    flow.maxLine = Layout.FlowMaxLineSize(cells, m.size, spacing)
    flow.point, flow.x, flow.y = point, x, y
    flow.spacing, flow.lineSpacing = spacing, lineSpacing
    self:ApplyFlow(container)

    for key in pairs(self.usedKeys) do
        self.usedKeys[key] = nil
    end
    for i = 1, nFixed do
        self:SetupFixed(self.fixedEntries[i], i)
    end
    for j = 1, nCompact do
        local entry = self.compactEntries[j]
        self:SetupCompact(entry, j, spacing, lineSpacing)
        local px, py = Layout.CompactCellOffset(m, nFixed, j)
        self:PlacePlaceholder(nFixed + j, entry, px, py, false)
    end
    self.placeholderCount = nFixed + nCompact
    self:DisableUnused()
    self:ApplyPlaceholderVisibility()
    ns.Holder.ApplyLock(self.holder)
    self:Call(container, "UpdateAllAuras")
    self:BuildGlows()
    self:ApplyVisibility()
end

-- Flow layout and anchor of the compact area, shared by the grid's container
-- and its glow mirrors (same layout = same compaction).
function Instance:ApplyFlow(container)
    local flow, m = self.flow, self.metrics
    self:Call(container, "SetFlowLayoutAxis", flow.axis)
    self:Call(container, "SetFlowLayoutAnchorPoint", m.origin)
    self:Call(container, "SetFlowLayoutGrowthDirection", flow.hSign, flow.vSign)
    self:Call(container, "SetFlowLayoutMaximumLineSize", flow.maxLine)
    self:Call(container, "ClearAllPoints")
    self:Call(container, "SetPoint", flow.point, self.holder, m.origin, flow.x, flow.y)
end

------------------------------------------------------------------------------
-- Glows (out of combat only, like every build of this grid)
--
--   mode "mirror": a second AuraContainer (the mirror) with the same groups
--     as the grid up to this entry, so its button for this entry shows and
--     moves exactly like the real icon; only that button carries a visual.
--   mode "inactive": a visual inside the fixed slot, under the live button
--     (which covers it while the aura is there).
--   mode "slot": a visual around the fixed slot.
--   "Stacks threshold X" (mirror): the mirror button's visual sits in its
--     application bar, shown by the button from X applications on.
-- Each glow has two gates of ours (under the grid's container for
-- "inactive", above it otherwise); their alpha carries the never-secret
-- conditions, also in combat.

local function NewGlowRecord()
    return { plan = {} }
end

function Instance:GateFor(record, low)
    local key = low and "gateLow" or "gateHigh"
    local gate = record[key]
    if not gate then
        local level = self.holder:GetFrameLevel() + (low and 2 or 20)
        gate = GlowRender.NewGate(self.holder, level)
        record[key] = gate
    end
    return gate
end

function Instance:NewMirror(gate)
    local ok, container = pcall(CreateFrame, "AuraContainer", nil, gate, TEMPLATE)
    if not ok or not container then
        self:Report("CreateFrame AuraContainer (glow): " .. tostring(container))
        return nil
    end
    pcall(container.EnableMouse, container, false)
    self:Call(container, "SetUnit", self.unit)
    return {
        container = container,
        groupKeys = {}, slotButtons = {}, usedKeys = {}, inits = {},
        visuals = {},        -- { button, visual, key }
    }
end

-- Visual of a mirror button: native (the container shows it), animations
-- handed to the button. Out of combat only.
function Instance:SyncMirrorVisual(mirror, item)
    local button, visual = item.button, item.visual
    local mine = item.key == mirror.glowKey and mirror.entry ~= nil
    -- Without an application bar, a stacks condition cannot be honoured.
    local stacksOK = GlowRender.SetStacksMin(button, item.bar, mine and mirror.stacksMin or 0)
        or (mine and mirror.stacksMin == 0)
    visual:SetShown(mine and stacksOK)
    if not mine then
        return
    end
    local size = self.metrics.size
    self:Call(button, "SetSize", size, size)
    GlowRender.ApplyVisual(visual, mirror.entry.glow, button, size, self.pixel, false)
end

function Instance:GetMirrorInit(mirror, key)
    local init = mirror.inits[key]
    if not init then
        init = function(button)
            GlowRender.DisableMouse(button)
            if key ~= mirror.glowKey then
                return
            end
            local bar = GlowRender.NewStacksBar(button)
            local visual = GlowRender.NewVisual(bar or button, true)
            GlowRender.RegisterNativeAnimations(button, visual)
            local item = { button = button, visual = visual, key = key, bar = bar }
            mirror.visuals[#mirror.visuals + 1] = item
            local ok, err = pcall(self.SyncMirrorVisual, self, mirror, item)
            if not ok then
                self:Report("glow: " .. tostring(err))
            end
        end
        mirror.inits[key] = init
    end
    return init
end

-- Groups (compact) or slot (fixed) of a mirror, like the real container.
function Instance:SetupMirror(mirror, entry, isFixed, index, plan)
    local container, m = mirror.container, self.metrics
    mirror.entry = entry
    mirror.glowKey = self:KeyFor(entry)
    mirror.stacksMin = plan.stacksMin
    for key in pairs(mirror.usedKeys) do
        mirror.usedKeys[key] = nil
    end
    for i = 1, #mirror.visuals do
        self:SyncMirrorVisual(mirror, mirror.visuals[i])
    end

    if isFixed then
        local key = mirror.glowKey
        mirror.usedKeys[key] = true
        local filters = { includeSpellIDs = self.families[key] }
        local button = mirror.slotButtons[key]
        if not button then
            local ok, result = self:Call(container, "AddAuraSlot", key, self:FilterFor(entry), {
                candidateFilters = filters,
                initializeFrame = self:GetMirrorInit(mirror, key),
            })
            if ok and result then
                button = result
                mirror.slotButtons[key] = button
            end
        else
            self:Call(container, "SetAuraSlotFilterString", key, self:FilterFor(entry))
            self:Call(container, "SetAuraSlotCandidateFilters", key, filters)
            self:Call(container, "SetAuraSlotEnabled", key, true)
        end
        local placeholder = self.placeholders[index]
        if button and placeholder then
            self:Call(button, "SetSize", m.size, m.size)
            self:Call(button, "ClearAllPoints")
            self:Call(button, "SetPoint", "CENTER", placeholder, "CENTER", 0, 0)
        end
    else
        self:ApplyFlow(container)
        local flow = self.flow
        for j = 1, index do
            local other = self.compactEntries[j]
            local key = self:KeyFor(other)
            mirror.usedKeys[key] = true
            local filters = { includeSpellIDs = self.families[key] }
            local layout = {
                groupSpacing = flow.spacing,
                lineSpacing = flow.lineSpacing,
                groupLineSpacing = flow.lineSpacing,
                elementWidth = m.size,
                elementHeight = m.size,
                layoutIndex = j,
            }
            if not mirror.groupKeys[key] then
                local ok = self:Call(container, "AddAuraGroup", key, self:FilterFor(other), {
                    maxFrameCount = 1,
                    candidateFilters = filters,
                    layout = layout,
                    initializeFrame = self:GetMirrorInit(mirror, key),
                })
                if ok then
                    mirror.groupKeys[key] = true
                end
            else
                self:Call(container, "SetAuraGroupFilterString", key, self:FilterFor(other))
                self:Call(container, "SetAuraGroupCandidateFilters", key, filters)
                self:Call(container, "SetAuraGroupLayout", key, layout)
                self:Call(container, "SetAuraGroupEnabled", key, true)
            end
        end
    end
    self:DisableMirrorKeys(mirror)
    self:Call(container, "UpdateAllAuras")
end

function Instance:DisableMirrorKeys(mirror)
    for key in pairs(mirror.groupKeys) do
        if not mirror.usedKeys[key] then
            self:Call(mirror.container, "SetAuraGroupEnabled", key, false)
        end
    end
    for key in pairs(mirror.slotButtons) do
        if not mirror.usedKeys[key] then
            self:Call(mirror.container, "SetAuraSlotEnabled", key, false)
        end
    end
end

function Instance:DisableMirror(mirror)
    if not mirror or not mirror.entry then
        return
    end
    mirror.entry = nil
    for key in pairs(mirror.usedKeys) do
        mirror.usedKeys[key] = nil
    end
    for i = 1, #mirror.visuals do
        self:SyncMirrorVisual(mirror, mirror.visuals[i])
    end
    self:DisableMirrorKeys(mirror)
end

local PARTS = { "visualLow", "visualHigh" }

-- Turns off every part of a glow record except the mirror (`keepMirror`)
-- and the part named `keep` (one of PARTS, or nil).
function Instance:ReleaseGlowParts(record, keepMirror, keep)
    if not keepMirror then
        self:DisableMirror(record.mirror)
    end
    for i = 1, #PARTS do
        local name = PARTS[i]
        local part = record[name]
        if part and name ~= keep then
            part:Hide()
        end
    end
    local low = keep ~= nil and string.sub(keep, -3) == "Low"
    local high = keepMirror or (keep ~= nil and not low)
    if record.gateLow then
        record.gateLow:SetShown(low)
        record.gateLow:SetAlpha(0)
    end
    if record.gateHigh then
        record.gateHigh:SetShown(high)
        record.gateHigh:SetAlpha(0)
    end
    record.gate = (low and record.gateLow) or (high and record.gateHigh) or nil
end

function Instance:BuildGlow(entry, isFixed, index)
    local record = self.glows[entry.uid]
    if not record then
        record = NewGlowRecord()
        self.glows[entry.uid] = record
    end
    record.used = true
    record.usable = false
    local plan = Glow.Resolve(entry.glow, self.source, isFixed, record.plan)
    if not plan.on then
        self:ReleaseGlowParts(record)
        return
    end

    local size = self.metrics.size
    if plan.mode == "mirror" then
        local gate = self:GateFor(record, false)
        record.mirror = record.mirror or self:NewMirror(gate)
        if record.mirror then
            self:SetupMirror(record.mirror, entry, isFixed, index, plan)
        end
        self:ReleaseGlowParts(record, true)
        return
    end

    local low = plan.mode == "inactive"
    local suffix = low and "Low" or "High"
    local gate = self:GateFor(record, low)
    local placeholder = self.placeholders[index]
    if not placeholder then
        self:ReleaseGlowParts(record)
        return
    end
    local key = "visual" .. suffix
    record[key] = record[key] or GlowRender.NewVisual(gate, false)
    record[key]:Show()
    GlowRender.ApplyVisual(record[key], entry.glow, placeholder, size, self.pixel, low)
    record.usable = true
    self:ReleaseGlowParts(record, false, key)
end

function Instance:BuildGlows()
    for _, record in pairs(self.glows) do
        record.used = false
    end
    for i = 1, #self.fixedEntries do
        self:BuildGlow(self.fixedEntries[i], true, i)
    end
    for j = 1, #self.compactEntries do
        self:BuildGlow(self.compactEntries[j], false, j)
    end
    for _, record in pairs(self.glows) do
        if not record.used then
            record.plan.on = false
            self:ReleaseGlowParts(record)
        end
    end
    self:UpdateGlowGates()
end

-- Never-secret conditions: alpha of our gates (allowed in combat).
function Instance:UpdateGlowGates()
    local State = ns.State
    for _, record in pairs(self.glows) do
        local gate = record.gate
        if gate then
            local open = self.active and record.used
                and Glow.StaticGate(record.plan, State.inCombat, State.hostileTarget, ns.Holder.unlocked)
            gate:SetAlpha(open and 1 or 0)
        end
    end
end

function Instance:RefreshMirrors()
    for _, record in pairs(self.glows) do
        local mirror = record.mirror
        if mirror and mirror.entry then
            self:Call(mirror.container, "UpdateAllAuras")
        end
    end
end

-- Builds now when safe, otherwise when combat / secret auras end. `quiet`
-- skips the chat message (automatic rebuilds).
function Instance:Build(settings, quiet)
    self.deactivatePending = nil
    if CanModify() then
        self.pendingSettings = nil
        self:BuildNow(settings)
    else
        self.pendingSettings = settings
        if not quiet then
            ns:Print(string.format(ns.L["%s: changes will apply after combat."], settings.name or self.source))
        end
    end
end

-- Hides an instance whose grid is gone. Hiding the holder works in combat;
-- its groups and slots are disabled when it is safe.
function Instance:Deactivate()
    self.active = false
    self.pendingSettings = nil
    self:ApplyVisibility()
    if CanModify() then
        self:DisableAll()
    else
        self.deactivatePending = true
    end
end

function Instance:DisableAll()
    self.deactivatePending = nil
    for key in pairs(self.usedKeys) do
        self.usedKeys[key] = nil
    end
    if self.container then
        self:DisableUnused()
        for _, record in pairs(self.glows) do
            record.used = false
            record.plan.on = false
            self:ReleaseGlowParts(record)
        end
    end
end

function Instance:IsShown()
    return self.holder ~= nil and self.holder:IsShown()
end

-- Status lines for /ga status (allocates, on demand only).
function Instance:GetStatusLines()
    local L = ns.L
    local lines = {}
    lines[#lines + 1] = string.format(L["  unit: %s, container: %s, template: %s, pending rebuild: %s"],
        self.unit,
        self.container and L["yes"] or L["no"],
        Compat.HasTemplate(TEMPLATE) and L["yes"] or L["no"],
        self.pendingSettings and L["yes"] or L["no"])
    local grid = self.grid
    if not grid then
        return lines
    end
    for i = 1, #grid.entries do
        local entry = grid.entries[i]
        local name = Compat.GetSpellName(entry.spellID)
        if name and not self:IsEntryShown(entry) then
            lines[#lines + 1] = string.format(L["  %d. %s (%d): hidden, spell not known"], i, name, entry.spellID)
        elseif name then
            local family = self.families[self:KeyFor(entry)]
            lines[#lines + 1] = string.format(L["  %d. %s (%d), %s, %s, ranks: %s"],
                i, name, entry.spellID,
                ns.Schema.IsFixed(entry) and L["fixed"] or L["compact"],
                self:FilterFor(entry),
                family and Ranks.FormatList(family, 15) or "-")
            local record = self.glows[entry.uid]
            if record and entry.glow and entry.glow.enabled then
                local mirror = record.mirror
                local ready = record.plan.on and (record.plan.mode ~= "mirror" and record.usable == true
                    or (mirror ~= nil and mirror.entry ~= nil and #mirror.visuals > 0))
                lines[#lines + 1] = GlowRender.StatusLine(record.plan, ready, nil)
            end
        else
            lines[#lines + 1] = string.format(L["  %d. unknown spell ID %d"], i, entry.spellID)
        end
    end
    if self.lastError then
        lines[#lines + 1] = string.format(L["  last error: %s"], self.lastError)
    end
    return lines
end

------------------------------------------------------------------------------
-- Module events (shared by every instance)

local function OnStateChanged()
    local canModify = CanModify()
    for i = 1, #instances do
        local instance = instances[i]
        if canModify then
            if instance.pendingSettings then
                local settings = instance.pendingSettings
                instance.pendingSettings = nil
                instance:BuildNow(settings)
            elseif instance.deactivatePending then
                instance:DisableAll()
            end
        end
        instance:ApplyVisibility()
        instance:UpdateGlowGates()
    end
end

local function OnLockChanged()
    for i = 1, #instances do
        local instance = instances[i]
        if instance.holder then
            ns.Holder.ApplyLock(instance.holder)
            instance:ApplyPlaceholderVisibility()
            instance:ApplyVisibility()
            instance:UpdateGlowGates()
        end
    end
end

local function RefreshContainers()
    for i = 1, #instances do
        local instance = instances[i]
        if instance.container and instance.active then
            instance:Call(instance.container, "UpdateAllAuras")
            instance:RefreshMirrors()
        end
    end
end

-- The container does not listen to target changes itself.
local function OnTargetChanged()
    for i = 1, #instances do
        local instance = instances[i]
        if instance.unit == "target" and instance.container and instance.active then
            instance:Call(instance.container, "UpdateAllAuras")
            instance:RefreshMirrors()
        end
    end
end

function AuraGrid:OnEnable()
    Events:On("GA_STATE_CHANGED", OnStateChanged)
    Events:On("GA_LOCK_CHANGED", OnLockChanged)
    Events:On("PLAYER_ENTERING_WORLD", RefreshContainers)
    Events:On("PLAYER_TARGET_CHANGED", OnTargetChanged)
end
