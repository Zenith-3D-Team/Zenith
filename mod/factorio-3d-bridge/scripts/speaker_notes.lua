-- What each programmable speaker plays, by instrument and note: the runtime API gives the notes' names, not
-- their sounds, so the data stage (data-final-fixes.lua) lists them in a `mod-data` prototype and speakers.lua
-- names the file as a speaker plays it. Only prototype data: the same on every peer.
--
-- `sp`: {speaker name = {r = audible_distance_modifier x 100, n = {{note, ...}, ...}}}, a note [file, volume x
-- 100] or 0 without a sound. The file is whole ("base/sound/programmable-speaker/kit-01.ogg"), not a prefix as
-- mining_sounds.lua keeps: here the number is the note, not a variation. Of a note with variations the first; a
-- mod's cyclic_sound (2.1; no note of Factorio's has one) by its middle_sound, which goes round while it sounds.

local mining_sounds = require("scripts.mining_sounds")

local M = {}

M.NAME = "zenith-speakers"

local function note_sound(note)
  local sound = note.sound
  if not sound and type(note.cyclic_sound) == "table" then
    sound = note.cyclic_sound.middle_sound or note.cyclic_sound.begin_sound
  end
  local mod, path = string.match(mining_sounds.first_file(sound, 0) or "", "^__([%w_%-]+)__/(.+)$")
  if not mod then
    return 0
  end
  return { mod .. "/" .. path, math.floor(math.max(0, mining_sounds.volume_of(sound, 0)) * 100 + 0.5) }
end

-- Data stage: the mod-data prototype.
function M.prototype(raw)
  local sp = {}
  for name, p in pairs(raw["programmable-speaker"] or {}) do
    local instruments = {}
    for i, inst in ipairs(type(p.instruments) == "table" and p.instruments or {}) do
      instruments[i] = {}
      for j, note in ipairs(type(inst.notes) == "table" and inst.notes or {}) do
        instruments[i][j] = note_sound(note)
      end
    end
    sp[name] = { r = math.floor((tonumber(p.audible_distance_modifier) or 1) * 100 + 0.5), n = instruments }
  end
  return { type = "mod-data", name = M.NAME, data_type = M.NAME, data = { sp = sp } }
end

local cache

-- Runtime: a speaker's {r, n}, or nil without a list.
function M.of(name)
  if cache == nil then
    local ok, l = pcall(function() return prototypes.mod_data[M.NAME].get("sp") end)
    cache = ok and type(l) == "table" and l or false
  end
  return cache and cache[name] or nil
end

return M
