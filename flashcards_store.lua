--[[--
Flashcards storage and scheduling: decks of cards, the daily queue, the study streak.

Files (in dir, normally koreader/settings/simpleflashcards/):
    decks/<deck>.lua   one deck: { name = "Bible verses", cards = { card, ... } }
    stats.lua          { days = { ["2026-12-29"] = { reviews, new } }, settings = { ... } }

A card:
    { id, deck, front, back,          -- what is asked, and the answer
      gaps = true,                    -- hide words of the back on the front, more as it is learned
      small_numbers = true,           -- show numbers alone in the back small (verse numbers)
      source = { plugin = "biblecompanion", ... }, key = "...",   -- who made it (optional);
                                      -- key: the same card from the same source is not added twice
      added, reviews, lapses,
      state, step, stability, difficulty, due, last_review }       -- FSRS

Plain Lua; files are read and written with io, the folder listing comes from opts.list.
--]]--

local FSRS = require("flashcards_fsrs")

local M = {}
M.__index = M

-- ---------------------------------------------------------------- helpers

local function ser(v, out)
    local t = type(v)
    if t == "string" then out[#out + 1] = string.format("%q", v)
    elseif t == "number" then
        out[#out + 1] = (v == math.floor(v) and math.abs(v) < 2^53) and string.format("%d", v) or string.format("%.17g", v)
    elseif t == "boolean" then out[#out + 1] = tostring(v)
    elseif t == "table" then
        out[#out + 1] = "{"
        local n = #v
        for i = 1, n do ser(v[i], out); out[#out + 1] = "," end
        local keys = {}
        for k in pairs(v) do
            if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then keys[#keys + 1] = k end
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, k in ipairs(keys) do
            if type(k) == "string" and k:match("^[%a_][%w_]*$") then out[#out + 1] = k .. "="
            else out[#out + 1] = "["; ser(k, out); out[#out + 1] = "]=" end
            ser(v[k], out); out[#out + 1] = ","
        end
        out[#out + 1] = "}"
    else out[#out + 1] = "nil" end
end

function M.serialize(v)
    local out = {}
    ser(v, out)
    return table.concat(out)
end

local function write(path, data)
    local tmp = path .. ".tmp"
    local f, err = io.open(tmp, "w")
    if not f then return nil, err end
    f:write("return ", M.serialize(data), "\n")
    f:close()
    return os.rename(tmp, path)
end

local function read(path)
    local ok, data = pcall(dofile, path)
    return ok and type(data) == "table" and data or nil
end

-- deck name -> file name: "Bible verses" -> "bible-verses"; other scripts -> "deck-<hash>"
function M.slug(name)
    local s = name:lower():gsub("[^%w]+", "-"):gsub("^-+", ""):gsub("-+$", "")
    if s == "" or #s < #name / 3 then
        local h = 5381
        for i = 1, #name do h = (h * 33 + name:byte(i)) % 2147483647 end
        s = "deck-" .. h
    end
    return s
end

function M.day_key(t) return os.date("%Y-%m-%d", t) end

-- "<1 min", "10 min", "3 h", "3 days", "2 mo", "1.5 yr"
function M.span(sec)
    if sec < 60 then return "<1 min" end
    if sec < 3600 then return math.floor(sec / 60 + 0.5) .. " min" end
    if sec < 86400 then return math.floor(sec / 3600 + 0.5) .. " h" end
    local d = math.floor(sec / 86400 + 0.5)
    if d < 31 then return d .. (d == 1 and " day" or " days") end
    if d < 365 then return math.floor(d / 30.4 + 0.5) .. " mo" end
    return string.format("%.1f yr", d / 365)
end

function M.is_new(card) return (card.reviews or 0) == 0 end

-- ---------------------------------------------------------------- loading and saving

--[[ opts: list = function(dir) -> file names (default: lfs or ls), clock (os.time),
     random (math.random) ]]
function M.open(dir, opts)
    opts = opts or {}
    local self = setmetatable({ dir = dir, decks = {}, clock = opts.clock or os.time, random = opts.random }, M)
    self.list = opts.list or function(d)
        local names = {}
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        if ok and lfs then
            if lfs.attributes(d, "mode") == "directory" then
                for f in lfs.dir(d) do names[#names + 1] = f end
            end
        else
            local p = io.popen('ls "' .. d .. '" 2>/dev/null')
            for f in p:lines() do names[#names + 1] = f end
            p:close()
        end
        return names
    end
    self.mkdir = opts.mkdir or function(d) os.execute('mkdir -p "' .. d .. '"') end
    for _, f in ipairs(self.list(dir .. "/decks")) do
        local slug = f:match("^(.+)%.lua$")
        local data = slug and read(dir .. "/decks/" .. f)
        if data and data.name then
            self.decks[slug] = { name = data.name, cards = data.cards or {} }
        end
    end
    local stats = read(dir .. "/stats.lua") or {}
    self.days = stats.days or {}
    self.settings = stats.settings or {}
    return self
end

function M:saveDeck(name)
    self.mkdir(self.dir .. "/decks")
    local slug = M.slug(name)
    local deck = self.decks[slug]
    if not deck or #deck.cards == 0 then
        self.decks[slug] = nil
        os.remove(self.dir .. "/decks/" .. slug .. ".lua")
        return true
    end
    return write(self.dir .. "/decks/" .. slug .. ".lua", { name = deck.name, cards = deck.cards })
end

function M:saveStats()
    self.mkdir(self.dir)
    return write(self.dir .. "/stats.lua", { days = self.days, settings = self.settings })
end

-- ---------------------------------------------------------------- cards

function M:deckNames()
    local names = {}
    for _, d in pairs(self.decks) do names[#names + 1] = d.name end
    table.sort(names)
    return names
end

-- every card (of one deck when `deck` is given)
function M:cards(deck)
    local out = {}
    for _, d in pairs(self.decks) do
        if not deck or d.name == deck then
            for _, c in ipairs(d.cards) do out[#out + 1] = c end
        end
    end
    return out
end

function M:get(id)
    for _, d in pairs(self.decks) do
        for i, c in ipairs(d.cards) do
            if c.id == id then return c, d, i end
        end
    end
end

function M:newId()
    local r = self.random and math.floor(self.random() * 65536) or math.random(0, 65535)
    local id
    repeat
        id = string.format("%x%04x", self.clock(), r)
        r = (r + 1) % 65536
    until not self:get(id)
    return id
end

--[[ Add a card: spec = { deck, front, back, gaps, small_numbers, source, key }.
     A card with the same key in the same deck is not added again.
     Returns card, is_new (and saves the deck). ]]
function M:add(spec)
    local name = spec.deck or "Cards"
    local slug = M.slug(name)
    local deck = self.decks[slug]
    if not deck then
        deck = { name = name, cards = {} }
        self.decks[slug] = deck
    end
    if spec.key then
        for _, c in ipairs(deck.cards) do
            if c.key == spec.key then return c, false end
        end
    end
    local now = self.clock()
    local card = FSRS.new_card(now)
    for _, k in ipairs({ "front", "back", "gaps", "small_numbers", "source", "key" }) do card[k] = spec[k] end
    if card.gaps == nil then card.gaps = true end
    card.id, card.deck, card.added, card.updated = self:newId(), name, now, now
    card.reviews, card.lapses = 0, 0
    deck.cards[#deck.cards + 1] = card
    self:saveDeck(name)
    return card, true
end

-- change a card's front, back, gaps or deck (and save)
function M:update(id, fields)
    local card, deck, i = self:get(id)
    if not card then return nil end
    for _, k in ipairs({ "front", "back", "gaps", "small_numbers" }) do
        if fields[k] ~= nil then card[k] = fields[k] end
    end
    card.updated = self.clock()
    if fields.deck and fields.deck ~= card.deck then
        table.remove(deck.cards, i)
        self:saveDeck(card.deck)
        local slug = M.slug(fields.deck)
        self.decks[slug] = self.decks[slug] or { name = fields.deck, cards = {} }
        table.insert(self.decks[slug].cards, card)
        card.deck = fields.deck
    end
    self:saveDeck(card.deck)
    return card
end

function M:remove(id)
    local card, deck, i = self:get(id)
    if not card then return false end
    table.remove(deck.cards, i)
    self:saveDeck(card.deck)
    return true
end

-- start a card over: its learning is forgotten, the card stays
function M:reset(id)
    local card, deck, i = self:get(id)
    if not card then return nil end
    local fresh = FSRS.new_card(self.clock())
    for _, k in ipairs({ "id", "deck", "front", "back", "gaps", "small_numbers", "source", "key", "added" }) do
        fresh[k] = card[k]
    end
    fresh.reviews, fresh.lapses, fresh.updated = 0, 0, self.clock()
    deck.cards[i] = fresh
    self:saveDeck(card.deck)
    return fresh
end

-- ---------------------------------------------------------------- sync

-- for flashcards_sync: every card by id, and the days studied
function M:syncData()
    local records = {}
    for _, c in ipairs(self:cards()) do
        c.updated = c.updated or math.max(c.added or 0, c.last_review or 0)
        records[c.id] = c
    end
    return { records = records, days = self.days }
end

-- a day studied on two devices: the larger counts of the two
function M.mergeDays(a, b)
    local out = {}
    for _, t in ipairs({ a or {}, b or {} }) do
        for key, d in pairs(t) do
            local o = out[key] or { reviews = 0, new = 0, again = 0 }
            o.reviews, o.new = math.max(o.reviews, d.reviews or 0), math.max(o.new, d.new or 0)
            o.again = math.max(o.again or 0, d.again or 0)
            for name, n in pairs(d.decks or {}) do
                o.decks = o.decks or {}
                o.decks[name] = math.max(o.decks[name] or 0, n)
            end
            out[key] = o
        end
    end
    return out
end

-- take synced data: the cards (in their decks, oldest first) and the days
function M:applySyncData(data)
    local decks = {}
    for _, c in pairs(data.records or {}) do
        local slug = M.slug(c.deck or "Cards")
        decks[slug] = decks[slug] or { name = c.deck or "Cards", cards = {} }
        table.insert(decks[slug].cards, c)
    end
    local old = self.decks
    self.decks = decks
    for slug, d in pairs(decks) do
        table.sort(d.cards, function(x, y) return (x.added or 0) < (y.added or 0) end)
        self:saveDeck(d.name)
    end
    for slug, d in pairs(old) do
        if not decks[slug] then os.remove(self.dir .. "/decks/" .. slug .. ".lua") end
    end
    if data.days then self.days = data.days end
    self:saveStats()
end

-- ---------------------------------------------------------------- studying

function M:newPerDay() return self.settings.new_per_day or 5 end

-- a deck's own number of new cards a day (nil: the overall one applies)
function M:deckNewPerDay(deck) return (self.settings.deck_new or {})[deck] end
function M:setDeckNewPerDay(deck, n)
    self.settings.deck_new = self.settings.deck_new or {}
    self.settings.deck_new[deck] = n
    self:saveStats()
end

-- the card with front and back swapped (a verse card: the words, then the reference),
-- in the same deck, without gaps. Returns card, is_new.
function M:addReverse(id)
    local c = self:get(id)
    if not c then return nil end
    return self:add{ deck = c.deck, front = c.back, back = c.front, gaps = false, source = c.source,
        key = (c.key or c.id) .. "~reverse" }
end

function M:hasReverse(card)
    local key = (card.key or card.id) .. "~reverse"
    for _, c in ipairs(self:cards(card.deck)) do if c.key == key then return true end end
    return false
end
function M.isReverse(card) return card.key ~= nil and card.key:match("~reverse$") ~= nil end

function M:scheduler()
    return FSRS.new{ desired_retention = self.settings.desired_retention or 0.9, random = self.random }
end

--[[ Cards to study now (of one deck when given): due learning cards, due reviews (most
     overdue first), then new cards up to the daily limit. ahead (seconds): learning
     cards due that much later count too (used when nothing else is left). ]]
function M:queue(deck, ahead)
    local now = self.clock()
    local cutoff = now + (ahead or 0)
    local today = self.days[M.day_key(now)] or {}
    local new_left = math.max(0, self:newPerDay() - (today.new or 0))
    local deck_left = {} -- a deck with its own limit: what is left of it today
    for name, n in pairs(self.settings.deck_new or {}) do
        deck_left[name] = math.max(0, n - ((today.decks or {})[name] or 0))
    end
    local learning, review, new = {}, {}, {}
    for _, c in ipairs(self:cards(deck)) do
        if M.is_new(c) then new[#new + 1] = c
        elseif c.state ~= FSRS.REVIEW and c.due <= cutoff then learning[#learning + 1] = c
        elseif c.due <= now then review[#review + 1] = c end
    end
    table.sort(learning, function(a, b) return a.due < b.due end)
    table.sort(review, function(a, b) return a.due < b.due end)
    table.sort(new, function(a, b) return a.added < b.added end)
    local q = {}
    for _, c in ipairs(learning) do q[#q + 1] = c end
    for _, c in ipairs(review) do q[#q + 1] = c end
    for _, c in ipairs(new) do
        if new_left == 0 then break end
        local left = deck_left[c.deck]
        if left == nil or left > 0 then
            q[#q + 1] = c
            new_left = new_left - 1
            if left then deck_left[c.deck] = left - 1 end
        end
    end
    return q
end

-- practice: every card (of one deck when given) in random order; nothing is saved
function M:practice(deck)
    local list = {}
    for _, c in ipairs(self:cards(deck)) do list[#list + 1] = c end
    for i = #list, 2, -1 do
        local j = self.random and math.floor(self.random() * i) + 1 or math.random(i)
        list[i], list[j] = list[j], list[i]
    end
    return list
end

-- when the next learning card comes back (within a day), or nil
function M:nextLearningDue(deck)
    local now, soonest = self.clock(), nil
    for _, c in ipairs(self:cards(deck)) do
        if not M.is_new(c) and c.state ~= FSRS.REVIEW and c.due > now and c.due < now + 86400 then
            if not soonest or c.due < soonest then soonest = c.due end
        end
    end
    return soonest
end

-- grade a card (1 Again … 4 Easy): the card is updated in place and saved
function M:grade(card, rating)
    local now = self.clock()
    local was_new, was_review = M.is_new(card), card.state == FSRS.REVIEW
    local updated = self:scheduler():review(card, rating, now)
    for _, k in ipairs({ "state", "step", "stability", "difficulty", "due", "last_review" }) do card[k] = updated[k] end
    card.reviews, card.updated = (card.reviews or 0) + 1, now
    if rating == FSRS.AGAIN and was_review then card.lapses = (card.lapses or 0) + 1 end
    local key = M.day_key(now)
    local d = self.days[key] or { reviews = 0, new = 0 }
    d.reviews = (d.reviews or 0) + 1
    if rating == FSRS.AGAIN then d.again = (d.again or 0) + 1 end
    if was_new then
        d.new = (d.new or 0) + 1
        d.decks = d.decks or {}
        d.decks[card.deck] = (d.decks[card.deck] or 0) + 1
    end
    self.days[key] = d
    self:saveDeck(card.deck)
    self:saveStats()
    return card
end

-- how long until the card would come back for each rating: { [1] = seconds, … }
function M:preview(card)
    local now, s, out = self.clock(), self:scheduler(), {}
    s.enable_fuzzing = false
    for r = 1, 4 do out[r] = s:review(card, r, now).due - now end
    return out
end

-- days in a row with at least one review, up to today (a streak is kept until a whole
-- day passes without study)
function M:streak()
    local t, n = self.clock(), 0
    if not self.days[M.day_key(t)] then t = t - 86400 end
    while self.days[M.day_key(t)] do
        n = n + 1
        t = t - 86400
    end
    return n
end

function M:stats(deck)
    local s = { total = 0, new = 0, learning = 0, review = 0, known = 0, due = #self:queue(deck) }
    for _, c in ipairs(self:cards(deck)) do
        s.total = s.total + 1
        if M.is_new(c) then s.new = s.new + 1
        elseif c.state == FSRS.REVIEW then
            s.review = s.review + 1
            if (c.stability or 0) >= 30 then s.known = s.known + 1 end
        else s.learning = s.learning + 1 end
    end
    s.streak = self:streak()
    s.today = (self.days[M.day_key(self.clock())] or {}).reviews or 0
    return s
end

--[[ More for the statistics page: reviews in the last 7 and 30 days, the share
     remembered in the last 30 (days that kept count), cards due within a day and in
     the next 7 days. ]]
function M:moreStats()
    local now = self.clock()
    local out = { week = 0, month = 0, again = 0, counted = 0, tomorrow = 0, next_week = 0 }
    for i = 0, 29 do
        local d = self.days[M.day_key(now - i * 86400)]
        if d then
            if i < 7 then out.week = out.week + (d.reviews or 0) end
            out.month = out.month + (d.reviews or 0)
            if d.again then out.again, out.counted = out.again + d.again, out.counted + (d.reviews or 0) end
        end
    end
    out.remembered = out.counted > 0 and math.floor(100 * (1 - out.again / out.counted) + 0.5) or nil
    for _, c in ipairs(self:cards()) do
        if not M.is_new(c) and c.due and c.due > now then
            if c.due <= now + 86400 then out.tomorrow = out.tomorrow + 1 end
            if c.due <= now + 7 * 86400 then out.next_week = out.next_week + 1 end
        end
    end
    return out
end

return M
