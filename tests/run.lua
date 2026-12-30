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

-- reverse cards, a deck's own new cards a day, statistics
do
    local d2 = os.tmpname(); os.remove(d2); os.execute("mkdir -p '" .. d2 .. "'")
    local st = Store.open(d2, opts)
    st.settings.new_per_day = 3
    local v = st:add{ deck = "Verses", front = "John 3:16", back = "For God so loved the world", key = "k:JHN.3.16" }
    for i = 1, 3 do st:add{ deck = "Words", front = "w" .. i, back = "m" .. i } end
    local r, is_new = st:addReverse(v.id)
    check(is_new and r.front == v.back and r.back == v.front and r.gaps == false and Store.isReverse(r)
        and st:hasReverse(v) and not select(2, st:addReverse(v.id)), "reverse card: once, sides swapped, no gaps")
    st:setDeckNewPerDay("Words", 1)
    local words = 0
    for _i, c in ipairs(st:queue()) do if c.deck == "Words" then words = words + 1 end end
    check(words == 1 and #st:queue() == 3, "a deck's own new cards a day", words, #st:queue())
    local w = st:queue("Words")[1]
    st:grade(w, FSRS.AGAIN)
    local q2 = 0; for _i, c in ipairs(st:queue()) do if c.deck == "Words" and Store.is_new(c) then q2 = q2 + 1 end end
    check(q2 == 0 and st.days[Store.day_key(now)].decks.Words == 1, "deck limit used up", q2)
    local more = st:moreStats()
    check(more.week >= 1 and more.remembered == 0 and more.counted == 1, "statistics: reviews and remembered", more.week, more.remembered)
    local merged = Store.mergeDays({ x = { reviews = 2, new = 1, again = 1, decks = { A = 1 } } }, { x = { reviews = 3, new = 0, decks = { A = 0, B = 2 } } })
    check(merged.x.reviews == 3 and merged.x.again == 1 and merged.x.decks.A == 1 and merged.x.decks.B == 2, "sync: deck counts merged")
    os.execute("rm -rf '" .. d2 .. "'")
end

-- sync: record merge against the last agreed copy
local Sync = require("flashcards_sync")
local function rec(t) return { updated = t } end
local m = Sync.merge(
    { a = rec(5), b = rec(1), c = rec(9), e = rec(2) },   -- mine
    { a = rec(7), b = rec(1), d = rec(3), f = rec(8) },   -- theirs
    { a = rec(1), b = rec(1), c = rec(1), e = rec(2), f = rec(4) }) -- base
check(m.a.updated == 7, "sync: the newer edit wins")
check(m.b and m.d, "sync: kept, and new there")
check(m.c, "sync: deleted there but edited here since: kept")
check(m.e == nil, "sync: deleted there: gone here")
check(m.f, "sync: deleted here but edited there since: kept")
check(Sync.merge({ x = rec(1) }, {}, { x = rec(1) }).x == nil, "sync: deleted there (server copy without it)")
check(Sync.merge({ x = rec(1) }, nil, { x = rec(1) }).x, "sync: nothing on the server: everything kept")
local days = Store.mergeDays({ ["2026-12-01"] = { reviews = 3, new = 1 } }, { ["2026-12-01"] = { reviews = 5, new = 0 }, ["2026-12-02"] = { reviews = 1, new = 1 } })
check(days["2026-12-01"].reviews == 5 and days["2026-12-01"].new == 1 and days["2026-12-02"], "sync: days merged")
-- a round trip through the store: another device's data replaces the decks
local data = s2:syncData()
local n0 = 0; for _k in pairs(data.records) do n0 = n0 + 1 end
check(n0 == #s2:cards() and next(data.records) and data.records[next(data.records)].updated, "sync: every card, stamped", n0)
local one = s2:cards()[1]
data.records[one.id] = nil
s2:applySyncData(data)
local s3 = Store.open(dir, opts)
check(#s3:cards() == n0 - 1 and not s3:get(one.id), "sync: applied and saved", #s3:cards())

os.execute("rm -rf '" .. dir .. "'")
print(string.format("%d checks, %s", checks, failures == 0 and "all passed" or (failures .. " failed")))
os.exit(failures == 0 and 0 or 1)
