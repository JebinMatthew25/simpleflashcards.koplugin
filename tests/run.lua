--[[ Flashcards tests:  luajit tests/run.lua
1. The store: adding (no duplicates by key), decks in their own files, editing, moving
   between decks, the daily queue, grading, the streak, saving and loading again.
3. Gaps: hidden share per level, Tamil letters, punctuation kept, hints.
FSRS itself: tests/fsrs_parity.py + tests/fsrs_parity.lua. ]]
local here = arg[0]:match("^(.*)/tests/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local Store = require("flashcards_store")
local Cloze = require("flashcards_cloze")
local FSRS = require("flashcards_fsrs")

local failures, checks = 0, 0
local function check(ok, ...)
    checks = checks + 1
    if not ok then failures = failures + 1; print("FAIL", ...) end
end

local dir = os.tmpname(); os.remove(dir); os.execute("mkdir -p '" .. dir .. "'")
local now = os.time{ year = 2026, month = 12, day = 29, hour = 9 }
local opts = { clock = function() return now end, random = function() return 0.5 end }

-- 1. store
local s = Store.open(dir, opts)
s.settings.new_per_day = 2
for v = 1, 3 do
    s:add{ deck = "Bible verses", front = "John 3:" .. v, back = "verse " .. v, key = "kjv:JHN.3." .. v }
    now = now + 1
end
local _, again = s:add{ deck = "Bible verses", front = "x", back = "y", key = "kjv:JHN.3.1" }
check(again == false and #s:cards() == 3, "same key not added twice")
local fr = s:add{ deck = "Français", front = "the house", back = "la maison", gaps = false }
check(#s:deckNames() == 2 and #s:cards("Français") == 1 and fr.gaps == false, "two decks")
check(io.open(dir .. "/decks/bible-verses.lua") and io.open(dir .. "/decks/" .. Store.slug("Français") .. ".lua"), "a file per deck")
local q = s:queue()
check(#q == 2, "new cards: daily limit across decks", #q)
s:grade(q[1], FSRS.GOOD)
check(#s:queue() == 1, "graded new card counts against the limit")
check(#s:queue("Français") == 1 and #s:queue("Bible verses") <= 1, "queue of one deck")
s:update(fr.id, { back = "la maison (f.)", gaps = true })
check(s:get(fr.id).back == "la maison (f.)" and s:get(fr.id).gaps == true, "edit")
s:update(fr.id, { deck = "French" })
check(#s:cards("French") == 1 and #s:cards("Français") == 0 and not io.open(dir .. "/decks/" .. Store.slug("Français") .. ".lua"), "move to another deck")
local r = s:reset(q[1].id)
check(Store.is_new(r) and r.front == "John 3:1" and r.key == "kjv:JHN.3.1", "start over keeps the card")
check(s:streak() == 1, "streak today")
-- loading again sees the same
local s2 = Store.open(dir, opts)
check(#s2:cards() == 4 and s2.settings.new_per_day == 2 and s2:streak() == 1, "load again", #s2:cards())
check(s2:remove(fr.id) and #s2:cards() == 3 and not io.open(dir .. "/decks/french.lua"), "remove (an empty deck's file goes)")
check(Store.slug("Bible verses") == "bible-verses" and Store.slug("வசனங்கள்"):match("^deck%-%d+$"), "deck file names")

-- 3. gaps
local verse = "தேவன், தம்முடைய ஒரேபேறான குமாரனை விசுவாசிக்கிறவன் எவனோ அவன் கெட்டுப்போகாமல் நித்தியஜீவனை அடையும்படிக்கு, அவரைத் தந்தருளி, இவ்வளவாய் உலகத்தில் அன்பு கூர்ந்தார்."
local i = 0
local rnd = function() i = i % 7 + 1; return i / 8 end
local counts = {}
for lvl = 1, 3 do counts[lvl] = Cloze.make(verse, Cloze.SHARE[lvl], rnd).hidden end
check(counts[1] == 4 and counts[2] == 8 and counts[3] == 16, "hidden per level", counts[1], counts[2], counts[3])
check(Cloze.make(verse, 0, rnd).hidden == 0, "a card without gaps hides nothing here (its front hides the back)")
check(table.concat(Cloze.letters("ஜீவனை"), "|") == "ஜீ|வ|னை", "Tamil letters keep vowel signs")
check(Store.span(600) == "10 min" and Store.span(3 * 86400) == "3 days", "spans")

-- practice: every card once, shuffled, nothing written
local before = io.open(dir .. "/stats.lua"):read("*a")
local round, seen = s2:practice(), {}
for _i, c in ipairs(round) do seen[c.id] = true end
local n = 0; for _k in pairs(seen) do n = n + 1 end
check(#round == #s2:cards() and n == #round, "practice: every card once", #round)
check(#s2:practice("Bible verses") == #s2:cards("Bible verses"), "practice: one deck")
check(io.open(dir .. "/stats.lua"):read("*a") == before, "practice saves nothing")

os.execute("rm -rf '" .. dir .. "'")
print(string.format("%d checks, %s", checks, failures == 0 and "all passed" or (failures .. " failed")))
os.exit(failures == 0 and 0 or 1)
