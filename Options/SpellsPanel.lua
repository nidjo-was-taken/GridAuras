-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- "Spells" tab.
-- Left: add a spell by name or ID (numbers: preview; text: suggestions from
-- Data/SpellIndex.lua), the grid's spell list, up / down / remove.
-- Right ("Selected spell"): inactive behaviour, caster, exact ID, extra IDs,
-- matched IDs, and the stack count (charges) / remaining time texts.

local ADDON, ns = ...
local W, Edit, Ranks, Compat, Defaults = ns.Widgets, ns.Edit, ns.Ranks, ns.Compat, ns.Defaults
local SpellSearch = ns.SpellSearch

local SpellsPanel = {}
ns.OptionsSpellsPanel = SpellsPanel

local LEFT_WIDTH = 280
local RIGHT_X = 296
local INNER = 284            -- width of the controls in the right section
local HALF = 138
local SUGGESTION_ROWS = 8
local DEBOUNCE = 0.15

local POINTS = {
    "TOPLEFT", "TOP", "TOPRIGHT", "LEFT", "CENTER", "RIGHT", "BOTTOMLEFT", "BOTTOM", "BOTTOMRIGHT",
}

local familyProviders = {
    getName = Compat.GetSpellName,
    getSubtext = Compat.GetSpellSubtext,
    isKnown = Compat.IsSpellKnown,
    spellbookIDs = nil,
    cache = nil,
}

local searchProviders = {
    normalize = Ranks.NormalizeName,
    getName = Compat.GetSpellName,
    getIcon = Compat.GetSpellTexture,
    isKnown = Compat.IsSpellKnown,
    getSubtext = Compat.GetSpellSubtext,
}

local function PointOptions()
    local L = ns.L
    local options = {}
    for i = 1, #POINTS do
        options[i] = { value = POINTS[i], text = L[POINTS[i]] }
    end
    return options
end

local function FontOptions()
    local L = ns.L
    local options = {}
    for i = 1, #Defaults.FONTS do
        options[i] = { value = Defaults.FONTS[i].key, text = L[Defaults.FONTS[i].name] }
    end
    return options
end

local function IsKnownForGrid(grid, entry)
    if not Ranks.NeedsKnownSpell(grid.source) then
        return true
    end
    familyProviders.cache = ns.RankCache.cache
    return Ranks.IsFamilyKnown(Ranks.BuildFamily(entry, familyProviders), familyProviders.isKnown)
end

local function Trim(text)
    if type(text) ~= "string" then
        return ""
    end
    return (string.gsub(string.gsub(text, "^%s+", ""), "%s+$", ""))
end

function SpellsPanel.Create(parent)
    local L = ns.L
    local panel = CreateFrame("Frame", nil, parent)
    local grid, entry
    local selectedUID
    local textKey = "count"
    local c = {}

    local function Changed(structural)
        ns.Options.Changed(structural)
    end

    ----------------------------------------------------------------------
    -- Add box and preview

    local addLabel = W.LineLabel(panel, L["Add a spell by name or ID"], "GameFontNormalSmall")
    addLabel:SetPoint("TOPLEFT", 0, 0)
    addLabel:SetWidth(LEFT_WIDTH)
    c.addButton = W.Button(panel, L["Add"], 64, nil, "primary")
    c.box = W.EditBox(panel, LEFT_WIDTH - 64 - 6, nil)
    c.box:SetPoint("TOPLEFT", addLabel, "BOTTOMLEFT", 0, -4)
    c.addButton:SetPoint("LEFT", c.box, "RIGHT", 6, 0)
    if c.box.SetAltArrowKeyMode then
        pcall(c.box.SetAltArrowKeyMode, c.box, false)
    end

    c.preview = panel:CreateTexture(nil, "ARTWORK")
    c.preview:SetSize(22, 22)
    c.preview:SetPoint("TOPLEFT", c.box, "BOTTOMLEFT", 0, -6)
    c.preview:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    c.previewText = W.LineLabel(panel, "", "GameFontHighlightSmall")
    c.previewText:SetPoint("LEFT", c.preview, "RIGHT", 6, 0)
    c.previewText:SetWidth(LEFT_WIDTH - 30)

    local function ShowPreview(id)
        local name = id and Compat.GetSpellName(id)
        if name then
            c.preview:SetTexture(Compat.GetSpellTexture(id) or 134400)
            c.previewText:SetText(string.format("%s (%d)", name, id))
            c.previewText:SetTextColor(0.92, 0.92, 0.92)
        else
            c.preview:SetTexture(nil)
            c.previewText:SetText("")
        end
        return name
    end

    local function ShowMessage(text)
        c.preview:SetTexture(nil)
        c.previewText:SetText(text)
        c.previewText:SetTextColor(1, 0.35, 0.35)
    end

    ----------------------------------------------------------------------
    -- Suggestions

    local results, selected = {}, nil
    local suggest = CreateFrame("Frame", nil, panel)
    suggest:SetPoint("TOPLEFT", c.box, "BOTTOMLEFT", 0, -2)
    suggest:SetSize(LEFT_WIDTH, SUGGESTION_ROWS * 22 + 2 + 20)
    suggest:SetFrameLevel(panel:GetFrameLevel() + 40)
    W.Backdrop(suggest, { 0.07, 0.07, 0.09, 0.99 }, W.COLORS.accent)
    suggest:EnableMouse(true)
    suggest:Hide()
    c.suggest = suggest

    local function Choose(result)
        if not result then
            return
        end
        c.box:SetValue(tostring(result.id))
        c.box:SetCursorPosition(#tostring(result.id))
        ShowPreview(result.id)
        suggest:Hide()
    end

    c.suggestList = W.List(suggest, LEFT_WIDTH - 2, SUGGESTION_ROWS, 22, function(row, result, index)
        -- Icons are loaded only for the rows on screen.
        row.icon:SetTexture(result.icon ~= 0 and result.icon or 134400)
        row.text:SetText(result.name)
        if result.known then
            row.text:SetTextColor(0.45, 0.95, 0.45)
        else
            row.text:SetTextColor(0.92, 0.92, 0.92)
        end
        local detail
        if result.count > 1 then
            detail = string.format(L["%d IDs"], result.count)
        elseif result.rank then
            detail = string.format(L["Rank %d"], result.rank)
        else
            detail = ""
        end
        if result.known then
            detail = L["known"] .. (detail ~= "" and ", " .. detail or "")
        end
        row.right:SetText(string.format("%s  %d", detail, result.id))
    end, function(result)
        Choose(result)
        c.box:SetFocus()
    end)
    c.suggestList:SetPoint("TOPLEFT", 1, -1)
    c.suggestStatus = W.LineLabel(suggest, "", "GameFontDisableSmall")
    c.suggestStatus:SetPoint("BOTTOMLEFT", 8, 5)
    c.suggestStatus:SetPoint("BOTTOMRIGHT", -8, 5)

    local function HideSuggestions()
        suggest:Hide()
        selected = nil
    end
    c.HideSuggestions = HideSuggestions

    local function RunSearch()
        local text = Trim(c.box:GetText())
        if tonumber(text) or #text < SpellSearch.MIN_LENGTH then
            HideSuggestions()
            return
        end
        local total
        results, total = SpellSearch.Search(ns.SpellIndex.Get(), text, searchProviders, SpellSearch.LIMIT)
        selected = nil
        c.suggestList:SetItems(results, nil)
        if ns.SpellIndex.IsBuilding() then
            c.suggestStatus:SetText(string.format(L["Indexing spells... %d%%"],
                math.floor(ns.SpellIndex.GetProgress() * 100)))
        elseif #results == 0 then
            c.suggestStatus:SetText(L["No matching spell"])
        elseif total > #results then
            c.suggestStatus:SetText(string.format(L["%d of %d results"], #results, total))
        else
            c.suggestStatus:SetText(string.format(L["%d results"], #results))
        end
        suggest:Show()
    end

    -- Debounce: one search ~0.15 s after the last keystroke.
    local lastTyped = 0
    local function Debounced()
        if GetTime() - lastTyped >= DEBOUNCE - 0.01 then
            RunSearch()
        end
    end

    c.box.onFocus = function()
        ns.SpellIndex.Start()
    end
    c.box.onLiveChange = function(text)
        text = Trim(text)
        local id = tonumber(text)
        if id then
            HideSuggestions()
            if not ShowPreview(id) then
                ShowMessage(L["Unknown spell ID"])
            end
        elseif #text >= SpellSearch.MIN_LENGTH then
            ShowPreview(nil)
            lastTyped = GetTime()
            C_Timer.After(DEBOUNCE, Debounced)
        else
            ShowPreview(nil)
            HideSuggestions()
        end
    end
    -- Losing focus does not close the list before a click on a row is handled.
    local function HideIfUnfocused()
        if not c.box:HasFocus() then
            HideSuggestions()
        end
    end
    c.box.onBlur = function()
        C_Timer.After(0.2, HideIfUnfocused)
    end

    local function MoveSelection(delta)
        if not suggest:IsShown() or #results == 0 then
            return
        end
        selected = math.min(math.max((selected or 0) + delta, 1), #results)
        c.suggestList:SetItems(results, selected)
    end
    c.box:SetScript("OnArrowPressed", function(_, key)
        if key == "UP" then
            MoveSelection(-1)
        elseif key == "DOWN" then
            MoveSelection(1)
        end
    end)

    ----------------------------------------------------------------------
    -- Adding

    local function AddFromBox()
        if not grid then
            return
        end
        local text = Trim(c.box:GetText())
        local id = tonumber(text)
        if not id then
            if text == "" then
                return
            end
            RunSearch()
            if #results == 0 then
                ShowMessage(L["No matching spell"])
                return
            end
            id = results[selected or 1].id
        end
        if not Compat.GetSpellName(id) then
            ShowMessage(L["Unknown spell ID"])
            return
        end
        local added, reason = Edit.AddEntry(grid, id)
        if not added then
            if reason == "duplicate" then
                ShowMessage(L["This spell is already in the grid."])
            elseif reason == "full" then
                ShowMessage(L["This grid is full."])
            end
            return
        end
        selectedUID = added.uid
        c.box:SetValue("")
        ShowPreview(nil)
        HideSuggestions()
        Changed(true)
    end
    c.addButton:SetScript("OnClick", AddFromBox)

    -- Enter: with suggestions open, choose (the selected or first result);
    -- otherwise add. Escape closes the suggestions first.
    c.box:SetScript("OnEnterPressed", function()
        if suggest:IsShown() and #results > 0 then
            Choose(results[selected or 1])
        else
            AddFromBox()
        end
    end)
    c.box:SetScript("OnEscapePressed", function(self)
        if suggest:IsShown() then
            HideSuggestions()
        else
            self:ClearFocus()
        end
    end)

    ----------------------------------------------------------------------
    -- Spell list

    local listLabel = W.LineLabel(panel, L["Spells in this grid"], "GameFontNormalSmall")
    listLabel:SetPoint("TOPLEFT", c.preview, "BOTTOMLEFT", 0, -10)
    c.list = W.List(panel, LEFT_WIDTH, 11, 24, function(row, item)
        row.icon:SetTexture(Compat.GetSpellTexture(item.spellID) or 134400)
        local name = Compat.GetSpellName(item.spellID) or L["Unknown spell ID"]
        row.text:SetText(string.format("%s (%d)", name, item.spellID))
        if grid and not IsKnownForGrid(grid, item) then
            row.right:SetText(L["not known"])
        else
            row.right:SetText(ns.Schema.IsFixed(item) and L["fixed"] or L["compact"])
        end
    end, function(item)
        selectedUID = item.uid
        W.ClosePopup()
        panel:SetGrid(grid)
    end)
    c.list:SetPoint("TOPLEFT", listLabel, "BOTTOMLEFT", 0, -4)

    local function MoveSelected(delta)
        if grid and entry then
            Edit.MoveEntry(grid, entry.uid, delta)
            Changed(true)
        end
    end
    local up = W.Button(panel, L["Up"], 60, function() MoveSelected(-1) end)
    up:SetPoint("TOPLEFT", c.list, "BOTTOMLEFT", 0, -8)
    local down = W.Button(panel, L["Down"], 60, function() MoveSelected(1) end)
    down:SetPoint("LEFT", up, "RIGHT", 4, 0)
    local remove = W.ConfirmButton(panel, L["Remove"], 84, function()
        if grid and entry then
            Edit.RemoveEntry(grid, entry.uid)
            selectedUID = nil
            Changed(true)
        end
    end)
    remove:SetPoint("TOP", up, "TOP", 0, 0)
    remove:SetPoint("RIGHT", c.list, "RIGHT", 0, 0)
    local orderNote = W.Label(panel, L["Fixed entries always come first on buff and debuff grids."], "GameFontDisableSmall")
    orderNote:SetPoint("TOPLEFT", up, "BOTTOMLEFT", 0, -8)
    orderNote:SetWidth(LEFT_WIDTH)

    ----------------------------------------------------------------------
    -- Right: selected spell

    local right = W.Section(panel, L["Selected spell"])
    right:SetPoint("TOPLEFT", RIGHT_X, 0)
    right:SetPoint("BOTTOMRIGHT")
    c.right = right
    local body = CreateFrame("Frame", nil, right)
    body:SetPoint("TOPLEFT", 10, -28)
    body:SetPoint("BOTTOMRIGHT", -10, 8)

    c.title = W.LineLabel(body, "", "GameFontHighlight")
    c.title:SetPoint("TOPLEFT", 0, 0)
    c.title:SetWidth(INNER)

    c.inactive = W.Dropdown(body, L["When the spell is not active"], INNER, {}, function(value)
        if entry then
            entry.inactive = value
            Changed(true)
        end
    end)
    c.inactive:SetPoint("TOPLEFT", c.title, "BOTTOMLEFT", 0, -6)

    c.onlyMine = W.Checkbox(body, L["Only mine"], function(value)
        if entry then
            entry.onlyMine = value
            Changed(false)
        end
    end)
    c.onlyMine:SetPoint("TOPLEFT", c.inactive, "BOTTOMLEFT", 0, -6)
    c.exactID = W.Checkbox(body, L["This exact ID only"], function(value)
        if entry then
            entry.exactID = value
            Changed(true)
        end
    end)
    c.exactID:SetPoint("TOPLEFT", c.inactive, "BOTTOMLEFT", HALF + 8, -6)

    local extraLabel = W.LineLabel(body, L["Extra spell IDs (comma separated)"], "GameFontNormalSmall")
    extraLabel:SetPoint("TOPLEFT", c.onlyMine, "BOTTOMLEFT", 0, -6)
    extraLabel:SetWidth(INNER)
    c.extra = W.EditBox(body, INNER, function(text, box)
        if entry then
            entry.extraIDs = Edit.ParseIDList(text)
            box:SetValue(Edit.FormatIDList(entry.extraIDs))
            Changed(true)
        end
    end)
    c.extra:SetPoint("TOPLEFT", extraLabel, "BOTTOMLEFT", 0, -3)

    c.ranks = W.Label(body, "", "GameFontDisableSmall")
    c.ranks:SetPoint("TOPLEFT", c.extra, "BOTTOMLEFT", 0, -4)
    c.ranks:SetWidth(INNER)
    c.ranks:SetHeight(24)
    c.ranks:SetJustifyV("TOP")

    -- Text settings: segmented selector (a level below the tab bar).
    c.textSelector = W.Segmented(body, {
        { key = "count", text = L["Stack count"] },
        { key = "time", text = L["Remaining time"] },
    }, INNER, function(key)
        textKey = key
        W.ClosePopup()
        panel:SetGrid(grid)
    end)
    c.textSelector:SetPoint("TOPLEFT", c.ranks, "BOTTOMLEFT", 0, -6)

    local function Text()
        return entry and entry.texts[textKey]
    end
    local function SetText(field)
        return function(value)
            local text = Text()
            if text then
                text[field] = value
                Changed(false)
            end
        end
    end
    local function SetColor(field)
        return function(value)
            local text = Text()
            if text then
                text.color[field] = value
                c.swatch:SetColor(text.color.r, text.color.g, text.color.b, text.color.a)
                Changed(false)
            end
        end
    end

    c.show = W.Checkbox(body, L["Show"], SetText("show"))
    c.show:SetPoint("TOPLEFT", c.textSelector, "BOTTOMLEFT", 0, -8)
    c.swatch = W.Swatch(body, 18)
    c.swatch:SetPoint("TOPLEFT", c.textSelector, "BOTTOMLEFT", HALF + 8, -8)

    c.font = W.Dropdown(body, L["Font"], HALF, FontOptions(), SetText("font"))
    c.font:SetPoint("TOPLEFT", c.show, "BOTTOMLEFT", 0, -6)
    c.size = W.Slider(body, L["Size"], 6, 40, 1, HALF, SetText("size"))
    c.size:SetPoint("TOPLEFT", c.font, "TOPLEFT", HALF + 8, 0)

    c.point = W.Dropdown(body, L["Anchor"], HALF, PointOptions(), SetText("point"))
    c.point:SetPoint("TOPLEFT", c.font, "BOTTOMLEFT", 0, -6)
    c.relPoint = W.Dropdown(body, L["On the icon"], HALF, PointOptions(), SetText("relPoint"))
    c.relPoint:SetPoint("TOPLEFT", c.point, "TOPLEFT", HALF + 8, 0)

    c.x = W.Slider(body, L["X offset"], -40, 40, 1, HALF, SetText("x"))
    c.x:SetPoint("TOPLEFT", c.point, "BOTTOMLEFT", 0, -6)
    c.y = W.Slider(body, L["Y offset"], -40, 40, 1, HALF, SetText("y"))
    c.y:SetPoint("TOPLEFT", c.x, "TOPLEFT", HALF + 8, 0)

    c.r = W.Slider(body, L["Red"], 0, 1, 0.05, HALF, SetColor("r"))
    c.r:SetPoint("TOPLEFT", c.x, "BOTTOMLEFT", 0, -4)
    c.g = W.Slider(body, L["Green"], 0, 1, 0.05, HALF, SetColor("g"))
    c.g:SetPoint("TOPLEFT", c.r, "TOPLEFT", HALF + 8, 0)
    c.b = W.Slider(body, L["Blue"], 0, 1, 0.05, HALF, SetColor("b"))
    c.b:SetPoint("TOPLEFT", c.r, "BOTTOMLEFT", 0, -4)
    c.a = W.Slider(body, L["Opacity"], 0, 1, 0.05, HALF, SetColor("a"))
    c.a:SetPoint("TOPLEFT", c.b, "TOPLEFT", HALF + 8, 0)

    c.decimals = W.Slider(body, L["One decimal below (seconds, 0 = off)"], 0, 30, 1, INNER, SetText("decimalsBelow"))
    c.decimals:SetPoint("TOPLEFT", c.b, "BOTTOMLEFT", 0, -4)

    c.empty = W.Label(body, L["Select a spell in the list, or add one."], "GameFontDisable")
    c.empty:SetPoint("TOPLEFT", 0, 0)
    c.empty:SetWidth(INNER)

    local entryControls = {
        c.title, c.inactive, c.onlyMine, c.exactID, extraLabel, c.extra, c.ranks, c.textSelector,
        c.show, c.swatch, c.font, c.size, c.point, c.relPoint, c.x, c.y, c.r, c.g, c.b, c.a, c.decimals,
    }

    ----------------------------------------------------------------------

    local function InactiveOptions()
        if grid.source == "cooldown" then
            return {
                { value = "hide", text = L["Hide when ready (the grid compacts)"] },
                { value = "keep", text = L["Keep the slot when ready"] },
                { value = "dim", text = L["Keep the slot, dimmed when ready"] },
            }
        end
        return {
            { value = "hide", text = L["Hide (the grid compacts)"] },
            { value = "keep", text = L["Keep the slot"] },
            { value = "dim", text = L["Keep the slot, dimmed"] },
        }
    end

    local function RefreshEntry()
        for i = 1, #entryControls do
            entryControls[i]:SetShown(entry ~= nil)
        end
        c.empty:SetShown(entry == nil)
        if not entry then
            return
        end
        local name = Compat.GetSpellName(entry.spellID) or L["Unknown spell ID"]
        local title = string.format("%s (%d)", name, entry.spellID)
        if not IsKnownForGrid(grid, entry) then
            title = title .. "  " .. L["(not known by this character: hidden)"]
        end
        c.title:SetText(title)
        c.inactive:SetOptions(InactiveOptions())
        c.inactive:SetValue(entry.inactive)
        c.onlyMine:SetShown(grid.source == "buff")
        c.onlyMine:SetValue(entry.onlyMine)
        c.exactID:SetValue(entry.exactID)
        c.extra:SetValue(Edit.FormatIDList(entry.extraIDs))
        familyProviders.cache = ns.RankCache.cache
        local family = Ranks.BuildFamily(entry, familyProviders)
        c.ranks:SetText(string.format(L["Matched IDs: %s"], Ranks.FormatList(family, 24)))

        c.textSelector:SetSegmentText("count", grid.source == "cooldown" and L["Charges"] or L["Stack count"])
        c.textSelector:SetActive(textKey)
        local text = entry.texts[textKey]
        c.show:SetValue(text.show)
        c.font:SetValue(text.font)
        c.size:SetValue(text.size)
        c.point:SetValue(text.point)
        c.relPoint:SetValue(text.relPoint)
        c.x:SetValue(text.x)
        c.y:SetValue(text.y)
        c.r:SetValue(text.color.r)
        c.g:SetValue(text.color.g)
        c.b:SetValue(text.color.b)
        c.a:SetValue(text.color.a)
        c.swatch:SetColor(text.color.r, text.color.g, text.color.b, text.color.a)
        c.decimals:SetShown(textKey == "time")
        if textKey == "time" then
            c.decimals:SetValue(text.decimalsBelow or 0)
        end
    end

    function panel:SetGrid(newGrid)
        if newGrid ~= grid then
            selectedUID = nil
            HideSuggestions()
        end
        grid = newGrid
        local index = Edit.FindIndex(grid.entries, selectedUID)
        entry = index and grid.entries[index] or nil
        c.list:SetItems(grid.entries, index)
        RefreshEntry()
    end

    panel:SetScript("OnHide", HideSuggestions)

    -- Refresh open suggestions while the index grows.
    ns.Events:On("GA_SPELL_INDEX_UPDATED", function()
        if suggest:IsShown() then
            RunSearch()
        end
    end)

    panel:Hide()
    return panel
end
