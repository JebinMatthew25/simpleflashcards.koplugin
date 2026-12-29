--[[--
Progressive cloze: hides more of a verse as it becomes better known.

    level 1 (new, learning, or remembered for less than a week)  about 1 word in 4 hidden
    level 2 (remembered for a week or more)                       about half hidden
    level 3 (remembered for a month or more)                       everything: recite it

Longer words are hidden first (they carry the meaning); a different set each time.
--]]--

local M = {}

M.WEEK, M.MONTH = 7, 30
M.SHARE = { 0.25, 0.5, 1.0 }

function M.level(card)
    local s = card.stability or 0
    if card.state ~= 2 then return 1 end -- learning / relearning
    if s >= M.MONTH then return 3 end
    if s >= M.WEEK then return 2 end
    return 1
end

-- UTF-8 characters of s
local function chars(s)
    local t = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do t[#t + 1] = ch end
    return t
end

-- Tamil vowel signs and the virama join the letter before them
local function is_mark(ch)
    local b1, b2, b3 = ch:byte(1, 3)
    if b1 ~= 0xE0 then return false end
    local cp = (b1 % 16) * 4096 + (b2 % 64) * 64 + (b3 % 64)
    return (cp >= 0x0BBE and cp <= 0x0BCD) or cp == 0x0BD7
end

-- letters as written: a consonant with its vowel sign counts as one
function M.letters(s)
    local out = {}
    for _, ch in ipairs(chars(s)) do
        if #out > 0 and is_mark(ch) then
            out[#out] = out[#out] .. ch
        else
            out[#out + 1] = ch
        end
    end
    return out
end

-- a word split into leading punctuation, the word, trailing punctuation
local function split_word(w)
    -- ASCII punctuation only: a byte class with curly quotes would also match bytes
    -- inside Tamil letters (ஜ ends in the same byte as “)
    local pre, core, post = w:match("^(%p*)(.-)(%p*)$")
    return pre or "", core or w, post or ""
end

--[[ Make a cloze of text.
     share: part of the words to hide (0..1); rnd: function() -> [0, 1).
     Returns { words = { {pre, core, post, hidden = bool} }, hidden = count } --]]
function M.make(text, share, rnd)
    rnd = rnd or math.random
    local words = {}
    for w in text:gmatch("%S+") do
        local pre, core, post = split_word(w)
        words[#words + 1] = { pre = pre, core = core, post = post, n = #M.letters(core) }
    end
    local candidates = {}
    for i, w in ipairs(words) do
        if w.n >= 1 and not w.core:match("^%d+$") then candidates[#candidates + 1] = i end
    end
    local want = math.max(1, math.floor(#candidates * share + 0.5))
    if share >= 1 then want = #candidates end
    if share <= 0 then want = 0 end
    -- weight: longer words first, with randomness so the set changes
    local scored = {}
    for _, i in ipairs(candidates) do
        scored[#scored + 1] = { i = i, score = math.min(words[i].n, 8) + rnd() * 4 }
    end
    table.sort(scored, function(a, b) return a.score > b.score end)
    local hidden = 0
    for k = 1, math.min(want, #scored) do
        words[scored[k].i].hidden = true
        hidden = hidden + 1
    end
    return { words = words, hidden = hidden }
end

-- blank: a run of underscores about as long as the word
local function blank(w)
    return string.rep("_", math.max(3, math.min(w.n + 1, 9)))
end

--[[ Text to show. hints[i] = 1 shows the first letter of hidden word i,
     2 shows the whole word. --]]
function M.render(cz, hints)
    hints = hints or {}
    local out = {}
    for i, w in ipairs(cz.words) do
        local core = w.core
        if w.hidden then
            local h = hints[i] or 0
            if h >= 2 then
                core = "[" .. w.core .. "]"
            elseif h == 1 then
                core = M.letters(w.core)[1] .. string.rep("_", math.max(2, math.min(w.n, 8)))
            else
                core = blank(w)
            end
        end
        out[#out + 1] = w.pre .. core .. w.post
    end
    return table.concat(out, " ")
end

-- index of the next hidden word that is not fully revealed, or nil
function M.next_hint(cz, hints)
    for i, w in ipairs(cz.words) do
        if w.hidden and (hints[i] or 0) < 2 then return i end
    end
    return nil
end

return M
