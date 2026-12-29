--[[--
FSRS spaced-repetition scheduler: a Lua port of the scheduler in py-fsrs 6.3.5
(https://github.com/open-spaced-repetition/py-fsrs, MIT License,
Copyright (c) 2022 Open Spaced Repetition). Only the scheduler is ported, not the
optimizer. tests/fsrs_parity.py checks this file against py-fsrs.

Times are seconds since the epoch (UTC). A card is a plain table:

    { state = 1|2|3 (Learning, Review, Relearning), step = n or nil,
      stability = x or nil, difficulty = x or nil, due = t, last_review = t or nil }

    local FSRS = require("flashcards_fsrs")
    local s = FSRS.new()                       -- default parameters
    local card = FSRS.new_card(os.time())
    card = s:review(card, FSRS.GOOD, os.time())
--]]--

local M = {}

M.LEARNING, M.REVIEW, M.RELEARNING = 1, 2, 3
M.AGAIN, M.HARD, M.GOOD, M.EASY = 1, 2, 3, 4

local DAY = 86400
local FSRS_DEFAULT_DECAY = 0.1542
M.DEFAULT_PARAMETERS = {
    0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, 0.1666, 0.796,
    1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658, FSRS_DEFAULT_DECAY,
}
local STABILITY_MIN = 0.001
local MIN_DIFFICULTY, MAX_DIFFICULTY = 1.0, 10.0
local FUZZ_RANGES = {
    { start = 2.5, stop = 7.0, factor = 0.15 },
    { start = 7.0, stop = 20.0, factor = 0.1 },
    { start = 20.0, stop = math.huge, factor = 0.05 },
}

-- Python's round(): halves go to the even neighbour
local function py_round(x)
    local f = math.floor(x)
    local d = x - f
    if d > 0.5 then return f + 1 end
    if d < 0.5 then return f end
    return (f % 2 == 0) and f or f + 1
end
M.py_round = py_round

-- timedelta.days: whole days, rounded down
local function days_between(a, b) return math.floor((a - b) / DAY) end

local Scheduler = {}
Scheduler.__index = Scheduler

--[[ opts (all optional): parameters (21 numbers, 1-based), desired_retention (0.9),
     learning_steps ({60, 600} seconds), relearning_steps ({600}), maximum_interval
     (36500 days), enable_fuzzing (true), random (function() -> [0, 1)) ]]
function M.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Scheduler)
    self.w = opts.parameters or M.DEFAULT_PARAMETERS
    self.desired_retention = opts.desired_retention or 0.9
    self.learning_steps = opts.learning_steps or { 60, 600 }
    self.relearning_steps = opts.relearning_steps or { 600 }
    self.maximum_interval = opts.maximum_interval or 36500
    if opts.enable_fuzzing == nil then self.enable_fuzzing = true else self.enable_fuzzing = opts.enable_fuzzing end
    self.random = opts.random or math.random
    self.DECAY = -self.w[21]
    self.FACTOR = 0.9 ^ (1 / self.DECAY) - 1
    return self
end

function M.new_card(now)
    return { state = M.LEARNING, step = 0, due = now }
end

-- w is 1-based here; py-fsrs's parameters[i] is w[i + 1]
local function P(self, i) return self.w[i + 1] end

local function clamp_difficulty(d) return math.min(math.max(d, MIN_DIFFICULTY), MAX_DIFFICULTY) end
local function clamp_stability(s) return math.max(s, STABILITY_MIN) end

-- probability of recalling the card at time now
function Scheduler:retrievability(card, now)
    if not card.last_review or not card.stability then return 0 end
    local elapsed = math.max(0, days_between(now, card.last_review))
    return (1 + self.FACTOR * elapsed / card.stability) ^ self.DECAY
end

function Scheduler:initial_stability(rating)
    return clamp_stability(P(self, rating - 1))
end

function Scheduler:initial_difficulty(rating, clamp)
    local d = P(self, 4) - math.exp(P(self, 5) * (rating - 1)) + 1
    if clamp then d = clamp_difficulty(d) end
    return d
end

function Scheduler:next_interval(stability)
    local i = (stability / self.FACTOR) * ((self.desired_retention ^ (1 / self.DECAY)) - 1)
    i = py_round(i)
    i = math.max(i, 1)
    return math.min(i, self.maximum_interval)
end

function Scheduler:short_term_stability(stability, rating)
    local inc = math.exp(P(self, 17) * (rating - 3 + P(self, 18))) * (stability ^ -P(self, 19))
    if rating >= M.HARD then inc = math.max(inc, 1.0) end
    return clamp_stability(stability * inc)
end

function Scheduler:next_difficulty(difficulty, rating)
    local arg_1 = self:initial_difficulty(M.EASY, false)
    local delta = -(P(self, 6) * (rating - 3))
    local arg_2 = difficulty + (10.0 - difficulty) * delta / 9.0
    return clamp_difficulty(P(self, 7) * arg_1 + (1 - P(self, 7)) * arg_2)
end

function Scheduler:next_forget_stability(difficulty, stability, r)
    local long = P(self, 11) * (difficulty ^ -P(self, 12)) * (((stability + 1) ^ P(self, 13)) - 1)
        * math.exp((1 - r) * P(self, 14))
    local short = stability / math.exp(P(self, 17) * P(self, 18))
    return math.min(long, short)
end

function Scheduler:next_recall_stability(difficulty, stability, r, rating)
    local hard_penalty = rating == M.HARD and P(self, 15) or 1
    local easy_bonus = rating == M.EASY and P(self, 16) or 1
    return stability * (1 + math.exp(P(self, 8)) * (11 - difficulty) * (stability ^ -P(self, 9))
        * (math.exp((1 - r) * P(self, 10)) - 1) * hard_penalty * easy_bonus)
end

function Scheduler:next_stability(difficulty, stability, r, rating)
    local s
    if rating == M.AGAIN then
        s = self:next_forget_stability(difficulty, stability, r)
    else
        s = self:next_recall_stability(difficulty, stability, r, rating)
    end
    return clamp_stability(s)
end

function Scheduler:fuzzed_interval(interval)
    local days = math.floor(interval / DAY)
    if days < 2.5 then return interval end
    local delta = 1.0
    for _, f in ipairs(FUZZ_RANGES) do
        delta = delta + f.factor * math.max(math.min(days, f.stop) - f.start, 0.0)
    end
    local min_ivl, max_ivl = py_round(days - delta), py_round(days + delta)
    min_ivl = math.max(2, min_ivl)
    max_ivl = math.min(max_ivl, self.maximum_interval)
    min_ivl = math.min(min_ivl, max_ivl)
    local fuzzed = self.random() * (max_ivl - min_ivl + 1) + min_ivl
    return math.min(math.floor(fuzzed), self.maximum_interval) * DAY
end

-- steps: learning or relearning steps; shared by the Learning and Relearning states
local function step_interval(self, card, rating, steps)
    local function to_review()
        card.state = M.REVIEW; card.step = nil
        return self:next_interval(card.stability) * DAY
    end
    if #steps == 0 or (card.step >= #steps and rating >= M.HARD) then
        return to_review()
    end
    if rating == M.AGAIN then
        card.step = 0
        return steps[1]
    elseif rating == M.HARD then
        if card.step == 0 and #steps == 1 then return steps[1] * 1.5
        elseif card.step == 0 and #steps >= 2 then return (steps[1] + steps[2]) / 2.0
        else return steps[card.step + 1] end
    elseif rating == M.GOOD then
        if card.step + 1 == #steps then return to_review() end
        card.step = card.step + 1
        return steps[card.step + 1]
    else
        return to_review()
    end
end

-- Returns a new card table (the given one is not changed).
function Scheduler:review(card, rating, now)
    local c = {}
    for k, v in pairs(card) do c[k] = v end
    local since = c.last_review and days_between(now, c.last_review) or nil
    local interval
    if c.state == M.LEARNING then
        if c.stability == nil or c.difficulty == nil then
            c.stability = self:initial_stability(rating)
            c.difficulty = self:initial_difficulty(rating, true)
        elseif since ~= nil and since < 1 then
            c.stability = self:short_term_stability(c.stability, rating)
            c.difficulty = self:next_difficulty(c.difficulty, rating)
        else
            c.stability = self:next_stability(c.difficulty, c.stability, self:retrievability(c, now), rating)
            c.difficulty = self:next_difficulty(c.difficulty, rating)
        end
        interval = step_interval(self, c, rating, self.learning_steps)
    elseif c.state == M.REVIEW then
        if since ~= nil and since < 1 then
            c.stability = self:short_term_stability(c.stability, rating)
        else
            c.stability = self:next_stability(c.difficulty, c.stability, self:retrievability(c, now), rating)
        end
        c.difficulty = self:next_difficulty(c.difficulty, rating)
        if rating == M.AGAIN then
            if #self.relearning_steps == 0 then
                interval = self:next_interval(c.stability) * DAY
            else
                c.state = M.RELEARNING; c.step = 0
                interval = self.relearning_steps[1]
            end
        else
            interval = self:next_interval(c.stability) * DAY
        end
    elseif c.state == M.RELEARNING then
        if since ~= nil and since < 1 then
            c.stability = self:short_term_stability(c.stability, rating)
            c.difficulty = self:next_difficulty(c.difficulty, rating)
        else
            c.stability = self:next_stability(c.difficulty, c.stability, self:retrievability(c, now), rating)
            c.difficulty = self:next_difficulty(c.difficulty, rating)
        end
        interval = step_interval(self, c, rating, self.relearning_steps)
    else
        error("unknown card state: " .. tostring(c.state))
    end
    if self.enable_fuzzing and c.state == M.REVIEW then
        interval = self:fuzzed_interval(interval)
    end
    c.due = now + interval
    c.last_review = now
    return c
end

return M
