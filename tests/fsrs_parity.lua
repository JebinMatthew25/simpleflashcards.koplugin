-- Replays cases from tests/fsrs_parity.py through flashcards_fsrs.lua.
local here = arg[0]:match("^(.*)/tests/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local cjson = require("cjson")
local FSRS = require("flashcards_fsrs")
local path = assert(arg[1], "usage: luajit tests/fsrs_parity.lua cases.json")
local f = assert(io.open(path))
local cases = cjson.decode(f:read("*a")); f:close()
local function close(a, b)
    if a == cjson.null then a = nil end
    if b == cjson.null then b = nil end
    if a == nil or b == nil then return a == b end
    return math.abs(a - b) <= 1e-9 * math.max(1, math.abs(a), math.abs(b))
end
local failures, reviews = 0, 0
for ci, c in ipairs(cases) do
    local i = 0
    local s = FSRS.new{ desired_retention = c.retention, enable_fuzzing = c.fuzz,
        learning_steps = c.steps[1], relearning_steps = c.steps[2],
        random = function() i = i + 1; return c.randoms[i] end }
    local card = FSRS.new_card(c.start)
    for hi, h in ipairs(c.history) do
        reviews = reviews + 1
        card = s:review(card, h.rating, h.now)
        local ok = card.state == h.state and close(card.step, h.step) and close(card.stability, h.stability)
            and close(card.difficulty, h.difficulty) and close(card.due, h.due)
            and close(s:retrievability(card, h.now + 3 * 86400), h.r)
        if not ok then
            failures = failures + 1
            if failures <= 5 then
                print(string.format("FAIL case %d review %d rating %d: lua state=%s step=%s S=%s D=%s due=%s | py %s %s %s %s %s",
                    ci, hi, h.rating, card.state, tostring(card.step), card.stability, card.difficulty, card.due,
                    h.state, tostring(h.step), h.stability, h.difficulty, h.due))
            end
            break
        end
    end
end
print(string.format("%d histories, %d reviews: %s", #cases, reviews,
    failures == 0 and "all match py-fsrs" or (failures .. " differ")))
os.exit(failures == 0 and 0 or 1)
