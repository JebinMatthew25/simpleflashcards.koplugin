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
    card.id, card.deck, card.added = self:newId(), name, now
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
    fresh.reviews, fresh.lapses = 0, 0
    deck.cards[i] = fresh
    self:saveDeck(card.deck)
    return fresh
end

-- ---------------------------------------------------------------- studying

function M:newPerDay() return self.settings.new_per_day or 5 end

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
    for i = 1, math.min(new_left, #new) do q[#q + 1] = new[i] end
    return q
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
    card.reviews = (card.reviews or 0) + 1
    if rating == FSRS.AGAIN and was_review then card.lapses = (card.lapses or 0) + 1 end
    local key = M.day_key(now)
    local d = self.days[key] or { reviews = 0, new = 0 }
    d.reviews = (d.reviews or 0) + 1
    if was_new then d.new = (d.new or 0) + 1 end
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

-- ---------------------------------------------------------------- moving from Verse Cards

--[[ Cards and study days from Verse Cards' deck.lua (koreader/settings/versecards/), as
     the deck "Bible verses". Returns the number of cards moved and the old file's My
     Bibles (for Bible Companion), or nil when there is nothing to move. ]]
function M:importVerseCards(path)
    local old = read(path)
    if not old then return nil end
    local moved = 0
    local slug = M.slug("Bible verses")
    self.decks[slug] = self.decks[slug] or { name = "Bible verses", cards = {} }
    local deck = self.decks[slug]
    for _, c in ipairs(old.cards or {}) do
        local text = {}
        for _, v in ipairs(c.verses or {}) do text[#text + 1] = (#c.verses > 1 and (v.v .. " ") or "") .. v.text end
        local r = c.ref or {}
        local card = {}
        for k, v in pairs(c) do card[k] = v end
        card.front, card.back = c.label, table.concat(text, " ")
        card.gaps, card.small_numbers = true, #(c.verses or {}) > 1
        card.source = { plugin = "biblecompanion", bible = c.bible, ref = { book = r.book, chapter = r.chapter, from = r.from, to = r.to } }
        card.key = (c.bible or "") .. ":" .. tostring(r.book) .. "." .. tostring(r.chapter) .. "." .. tostring(r.from) .. "-" .. tostring(r.to or r.from)
        card.deck, card.label, card.verses, card.ref, card.bible = "Bible verses", nil, nil, nil, nil
        card.id = self:newId()
        deck.cards[#deck.cards + 1] = card
        moved = moved + 1
    end
    for day, d in pairs(old.days or {}) do self.days[day] = self.days[day] or d end
    if old.settings and old.settings.new_per_day then self.settings.new_per_day = old.settings.new_per_day end
    self:saveDeck("Bible verses")
    self:saveStats()
    return moved, old.settings and old.settings.bibles
end

return M
