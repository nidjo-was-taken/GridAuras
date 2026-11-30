-- GridAuras
-- Copyright (C) 2026 Nidjo
-- SPDX-License-Identifier: GPL-2.0-only
-- This program is free software; you can redistribute it and/or modify it
-- under the terms of the GNU General Public License version 2. See LICENSE.

-- Saved data (SavedVariables GridAurasDB):
--   {
--       dbVersion = DB.VERSION,
--       profiles = { [name] = { nextUID, grids = { <grid>, ... } } },
--       charProfile = { ["First Surname"] = profileName },   -- no realms on Forever
--       global = { rankCache = { ... } },
--   }
-- The functions in the first part are pure (tested in tests/test_db.lua);
-- the module part at the bottom binds them to the SavedVariables global.

local ADDON, ns = ...
local Schema = ns.Schema

local DB = ns:NewModule("DB")
ns.DB = DB

DB.VERSION = 1
DB.DEFAULT_PROFILE = "Default"

-- migrations[n] converts data from version n - 1 to version n. Data saved
-- before versioning existed counts as version 0.
DB.migrations = {
    [1] = function(_db)
        -- v0 -> v1: nothing to convert (no data was saved before v0.4).
    end,
}

-- Runs the migrations from db.dbVersion + 1 up to `target`. Returns the
-- number of migrations run. Data from a newer version is left as it is.
function DB.Migrate(db, migrations, target)
    local from = db.dbVersion
    if type(from) ~= "number" or from < 0 or from ~= math.floor(from) then
        from = 0
    end
    if from >= target then
        return 0
    end
    local count = 0
    for version = from + 1, target do
        local migrate = migrations[version]
        if migrate then
            migrate(db)
            count = count + 1
        end
        db.dbVersion = version
    end
    return count
end

-- Returns the saved table, created, migrated and sanitized. `seed` returns a
-- profile for new installs.
function DB.Prepare(saved, seed)
    if type(saved) ~= "table" then
        saved = {}
    end
    if next(saved) == nil then
        saved.dbVersion = DB.VERSION    -- fresh install: nothing to migrate
    end
    DB.Migrate(saved, DB.migrations, DB.VERSION)

    local profiles = {}
    if type(saved.profiles) == "table" then
        for name, profile in pairs(saved.profiles) do
            if type(name) == "string" and name ~= "" then
                profiles[name] = Schema.SanitizeProfile(profile)
            end
        end
    end
    if next(profiles) == nil then
        profiles[DB.DEFAULT_PROFILE] = Schema.SanitizeProfile(seed())
    end
    saved.profiles = profiles

    local charProfile = {}
    if type(saved.charProfile) == "table" then
        for key, name in pairs(saved.charProfile) do
            if type(key) == "string" and type(name) == "string" and profiles[name] then
                charProfile[key] = name
            end
        end
    end
    saved.charProfile = charProfile

    if type(saved.global) ~= "table" then
        saved.global = {}
    end
    return saved
end

-- Returns name, profile for the character `charKey`, creating the default
-- profile if needed.
function DB.ResolveProfile(db, charKey, seed)
    local name = db.charProfile[charKey]
    if not name or not db.profiles[name] then
        name = DB.DEFAULT_PROFILE
        if not db.profiles[name] then
            db.profiles[name] = Schema.SanitizeProfile(seed())
        end
        db.charProfile[charKey] = name
    end
    return name, db.profiles[name]
end

-- Replaces profile `name` by a fresh seed and returns it.
function DB.ResetProfile(db, name, seed)
    local profile = Schema.SanitizeProfile(seed())
    db.profiles[name] = profile
    return profile
end

-- Returns the first grid of `source` in a profile, or nil.
function DB.FindGrid(profile, source)
    for i = 1, #profile.grids do
        if profile.grids[i].source == source then
            return profile.grids[i]
        end
    end
    return nil
end

-- Replaces the entries of `grid` with new entries for `spellIDs`, using the
-- `template` fields (inactive, onlyMine). Entry uids keep increasing.
function DB.ReplaceEntries(grid, spellIDs, template)
    local entries = {}
    for i = 1, #spellIDs do
        local entry = ns.Defaults.NewEntry(grid.nextEntryUID, spellIDs[i])
        grid.nextEntryUID = grid.nextEntryUID + 1
        entry.inactive = template.inactive or "hide"
        if template.onlyMine ~= nil then
            entry.onlyMine = template.onlyMine
        end
        if grid.source == "debuff" then
            entry.onlyMine = true
        end
        entries[i] = entry
    end
    grid.entries = entries
end

------------------------------------------------------------------------------
-- Module: binds to the SavedVariables global.

DB.charKey = nil
DB.profileName = nil
DB.profile = nil

function DB:OnInit()
    GridAurasDB = DB.Prepare(GridAurasDB, ns.Defaults.BuildStarterProfile)
    DB.db = GridAurasDB
end

-- Forever has no realms: a character has a first name and a surname. Its
-- UnitName / UnitNameUnmodified return (firstName, surname), and Blizzard's
-- NameUtil joins them with CHARACTERNAME_SURNAME_SEPARATOR. With regional
-- unique names the first value may already hold the full name.

local function SurnameSeparator()
    local consts = Constants and Constants.CharacterNameSeparatorConsts
    local separator = consts and consts.CHARACTERNAME_SURNAME_SEPARATOR
    if type(separator) == "string" and separator ~= "" then
        return separator
    end
    return " "
end

-- Pure: "First<sep>Surname", or the first name alone without a surname.
function DB.MakeCharKey(firstName, surname, separator)
    firstName = (type(firstName) == "string" and firstName ~= "") and firstName or "?"
    if type(surname) == "string" and surname ~= "" then
        return firstName .. (separator or " ") .. surname
    end
    return firstName
end

local function ReadCharKey()
    local read = UnitNameUnmodified or UnitName
    if read then
        local ok, firstName, surname = pcall(read, "player")
        if ok then
            return DB.MakeCharKey(firstName, surname, SurnameSeparator())
        end
    end
    return DB.MakeCharKey(nil, nil)
end

function DB:OnEnable()
    DB.charKey = ReadCharKey()
    DB.profileName, DB.profile = DB.ResolveProfile(DB.db, DB.charKey, ns.Defaults.BuildStarterProfile)
end

-- Resets the current profile and returns it. `kind` "druid" loads the druid
-- test grids; anything else the three empty starter grids.
function DB.ResetCurrentProfile(kind)
    local seed = (kind == "druid") and ns.Defaults.BuildDruidTestProfile or ns.Defaults.BuildStarterProfile
    DB.profile = DB.ResetProfile(DB.db, DB.profileName, seed)
    return DB.profile
end
