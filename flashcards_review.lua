--[[--
The review screen: one card at a time.

    front   the card's front, and its back with gaps (a card with gaps is shown whole
            the first time); tap a gap: its first letter, tap again: the word.
            A card without gaps shows only its front.
    back    the back, the words you had to recall in bold
            swipe ← Again · ↓ Hard · → Good · ↑ Easy, or tap a button below
    hold    the card's menu: edit it, and what the plugin that made it offers

practice = true: every card in random order, graded Again (it comes back at the end
of the round) or Got it; nothing is saved, the schedule and the streak stay as they are.

The back is laid out word by word (each word its own text widget), so a gap can be
tapped and recalled words can be bold. The text shrinks to fit long answers.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local ProgressWidget = require("ui/widget/progresswidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local Cloze = require("flashcards_cloze")
local Store = require("flashcards_store")
local Page = require("flashcards_page")
local FSRS = require("flashcards_fsrs")

local LEARN_AHEAD = 20 * 60
local GRAY = Blitbuffer.COLOR_DARK_GRAY
local SIZES = { 24, 22, 20, 18, 16, 14 } -- answer text, largest that fits

-- ---------------------------------------------------------------- word flow

-- a word that remembers where it was drawn, so a tap can find it
local WordBox = WidgetContainer:extend{}
function WordBox:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self[1]:paintTo(bb, x, y)
end

-- a calendar day: filled when studied, a thicker border for today
local DayCell = WidgetContainer:extend{ size = 0, studied = false, today = false }
function DayCell:getSize() return Geom:new{ w = self.size, h = self.size } end
function DayCell:paintTo(bb, x, y)
    local n = self.size
    if self.studied then
        bb:paintRect(x, y, n, n, Blitbuffer.COLOR_BLACK)
    else
        bb:paintBorder(x, y, n, n, Size.border.thin, Blitbuffer.COLOR_DARK_GRAY)
    end
    if self.today then
        local b = Size.border.thick
        bb:paintBorder(x - 2 * b, y - 2 * b, n + 4 * b, n + 4 * b, b, Blitbuffer.COLOR_BLACK)
    end
end

--[[ Words laid out in lines inside `width`. words: { text, bold, small, tag }.
     Returns the group and the list of word boxes (each with .dimen once painted
     and .tag). ]]
local function flow(words, width, size)
    local face = Font:getFace("cfont", size)
    local small = Font:getFace("cfont", math.floor(size * 0.6 + 0.5))
    local space = TextWidget:new{ text = " ", face = face }:getSize().w
    local line_gap = math.floor(size * 0.45)
    local lines, boxes = {}, {}
    local line, line_w = HorizontalGroup:new{ align = "center" }, 0
    for _i, w in ipairs(words) do
        local tw = TextWidget:new{
            text = w.text,
            face = w.small and small or face,
            bold = w.bold or false,
            fgcolor = w.small and GRAY or Blitbuffer.COLOR_BLACK,
        }
        local sz = tw:getSize()
        local box = WordBox:new{ dimen = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }, tw }
        box.tag = w.tag
        boxes[#boxes + 1] = box
        if line_w > 0 and line_w + space + sz.w > width then
            lines[#lines + 1] = line
            line, line_w = HorizontalGroup:new{ align = "center" }, 0
        end
        if line_w > 0 then
            table.insert(line, HorizontalSpan:new{ width = space })
            line_w = line_w + space
        end
        table.insert(line, box)
        line_w = line_w + sz.w
    end
    if #line > 0 then lines[#lines + 1] = line end
    local group = VerticalGroup:new{ align = "left" }
    for i, l in ipairs(lines) do
        if i > 1 then table.insert(group, VerticalSpan:new{ width = line_gap }) end
        table.insert(group, l)
    end
    return group, boxes
end

-- ---------------------------------------------------------------- screen

local ReviewScreen = InputContainer:extend{
    plugin = nil,
    covers_fullscreen = true,
}

function ReviewScreen:init()
    Page.passActions(self, self.plugin.ui) -- (a gesture or the Launcher during a review)
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    self.ges_events = {
        TapCard = { GestureRange:new{ ges = "tap", range = function() return self:cardDimen() end } },
        SwipeCard = { GestureRange:new{ ges = "swipe", range = function() return self:cardDimen() end } },
        HoldCard = { GestureRange:new{ ges = "hold", range = function() return self:cardDimen() end } },
    }
    self.store = self.plugin:getStore()
    self.done = 0
    if self.practice then self.round, self.missed = self.store:practice(self.deck), {} end
    self:nextCard()
end

function ReviewScreen:cardDimen()
    return (self.card_frame and self.card_frame.dimen) or Geom:new{ x = 0, y = 0, w = 0, h = 0 }
end

function ReviewScreen:pickCard()
    if self.practice then return self.round[1], #self.round end
    local q = self.store:queue(self.deck)
    if #q == 0 then q = self.store:queue(self.deck, LEARN_AHEAD) end
    if #q == 0 then return nil, 0 end
    if #q > 1 and self.card and q[1].id == self.card.id then
        table.insert(q, table.remove(q, 1))
    end
    return q[1], #q
end

function ReviewScreen:nextCard()
    local card, left = self:pickCard()
    self.card, self.left = card, left
    if not card then return self:showDone() end
    self:makeCloze()
    self.hints, self.hinted = {}, false
    -- a new card with gaps is read through once before the gaps appear
    self.side = (Store.is_new(card) and card.gaps) and "read" or "front"
    self:render()
end

-- the card's gaps for how well it is known (a card without gaps hides its whole answer)
function ReviewScreen:makeCloze()
    self.level = Cloze.level(self.card)
    self.cloze = Cloze.make(self.card.back or "", self.card.gaps and Cloze.SHARE[self.level] or 0)
end

-- the words to show for the current side
function ReviewScreen:words()
    local out = {}
    -- a card without gaps: nothing of the answer on the front
    if self.side == "front" and not self.card.gaps then return out end
    for i, w in ipairs(self.cloze.words) do
        local core, bold = w.core, false
        local is_number = core:match("^%d+$") ~= nil
        if self.side == "front" and w.hidden then
            local shown = Cloze.shown(w, self.hints[i])
            core, bold = shown or core, shown == nil
        elseif self.side == "back" and w.hidden and self.card.gaps then
            bold = true
        end
        out[#out + 1] = {
            text = w.pre .. core .. w.post,
            bold = bold,
            small = is_number and self.card.small_numbers,
            tag = (self.side == "front" and w.hidden) and i or nil,
        }
    end
    return out
end

function ReviewScreen:subtitle()
    local parts = {}
    if self.card then
        local total = self.done + self.left
        parts[#parts + 1] = T(_("%1 of %2"), self.done + 1, total)
    end
    if self.practice then return table.concat(parts, " · ") end
    local s = self.store:streak()
    if s > 0 then parts[#parts + 1] = T(_("%1-day streak"), s) end
    return table.concat(parts, " · ")
end

-- the card: a rounded frame with a soft shadow, `content` inside it (nil: empty)
local SHADOW = Screen:scaleBySize(5)
local CARD_PAD = Size.padding.large * 2

-- the space inside a card of the given outer size
local function inner(w, h)
    local edge = 2 * (CARD_PAD + Size.border.window)
    return w - SHADOW - edge, h - SHADOW - edge
end

function ReviewScreen:cardWidget(content, w, h, ratio)
    local card_w = ratio and math.max(Screen:scaleBySize(6), math.floor((w - SHADOW) * ratio)) or w - SHADOW
    local card_h = h - SHADOW
    local frame = FrameContainer:new{
        width = card_w, height = card_h,
        radius = Size.radius.window * 2,
        bordersize = Size.border.window,
        padding = CARD_PAD,
        background = Blitbuffer.COLOR_WHITE,
        content or VerticalSpan:new{ width = 0 },
    }
    self.card_frame = frame
    local back = FrameContainer:new{
        width = card_w, height = card_h,
        radius = Size.radius.window * 2,
        bordersize = 0, padding = 0,
        background = Blitbuffer.COLOR_LIGHT_GRAY,
        VerticalSpan:new{ width = 0 },
    }
    back.overlap_offset = { SHADOW, SHADOW }
    frame.overlap_offset = { 0, 0 }
    return CenterContainer:new{
        dimen = Geom:new{ w = w, h = h },
        OverlapGroup:new{ dimen = Geom:new{ w = card_w + SHADOW, h = h }, back, frame },
    }
end

-- what goes on the card for the current side, fitted to the space
function ReviewScreen:cardContent(inner_w, inner_h)
    -- the front: a title, or (a reverse card) a whole verse, in the text's size
    local long = #(self.card.front or "") > 80
    local ref = TextBoxWidget:new{
        text = self.card.front or "", face = long and Font:getFace("cfont", 22) or Font:getFace("tfont", 26), bold = not long,
        width = inner_w, alignment = "center",
    }
    local badge_text = ({ read = _("New card"), front = ({ _("Learning"), _("Known for a week"), _("Known for a month") })[self.level],
        back = _("Answer") })[self.side]
    local badge = TextWidget:new{ text = badge_text, face = Font:getFace("cfont", 15), fgcolor = GRAY }
    local foot_text = ({
        read = _("Read it through, then tap the card"),
        front = (not self.card.gaps) and _("Think of the answer · tap the card to flip")
            or self.level == 3 and _("Say it from memory · tap the card to flip")
            or _("Tap a gap for a hint · tap the card to flip"),
        back = self.practice and _("Swipe ← Again · → Got it") or _("Swipe ← Again · ↓ Hard · → Good · ↑ Easy"),
    })[self.side]
    local foot = TextBoxWidget:new{
        text = foot_text, face = Font:getFace("cfont", 15), fgcolor = GRAY, width = inner_w, alignment = "center",
    }
    local gap = Size.padding.large
    local fixed = badge:getSize().h + ref:getSize().h + foot:getSize().h + 5 * gap + Size.line.medium
    local words, verse, boxes = self:words(), nil, nil
    for _i, size in ipairs(SIZES) do
        verse, boxes = flow(words, inner_w, size)
        if verse:getSize().h <= inner_h - fixed or size == SIZES[#SIZES] then break end
    end
    self.word_boxes = boxes
    local spare = math.max(0, inner_h - fixed - verse:getSize().h)
    return VerticalGroup:new{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = inner_w, h = badge:getSize().h }, badge },
        VerticalSpan:new{ width = gap },
        ref,
        VerticalSpan:new{ width = gap },
        LineWidget:new{ dimen = Geom:new{ w = math.floor(inner_w * 0.3), h = Size.line.medium }, background = GRAY },
        VerticalSpan:new{ width = gap * 2 },
        verse,
        VerticalSpan:new{ width = spare + gap },
        foot,
    }
end

function ReviewScreen:buttons()
    if self.side == "back" and self.practice then
        return { { { id = "grade1", text = _("Again"), callback = function() self:grade(FSRS.AGAIN) end },
            { id = "grade3", text = _("Got it"), callback = function() self:grade(FSRS.GOOD) end } } }
    elseif self.side == "back" then
        local p = self.store:preview(self.card)
        local function b(label, r)
            return { id = "grade" .. r, text = label .. " · " .. Store.span(p[r]), callback = function() self:grade(r) end }
        end
        return {
            { b(_("Again"), FSRS.AGAIN), b(_("Hard"), FSRS.HARD) },
            { b(_("Good"), FSRS.GOOD), b(_("Easy"), FSRS.EASY) },
        }
    end
    return { { { id = "show", text = self.side == "read" and _("Hide some words") or _("Show answer"),
        callback = function() self:flip() end } } }
end

function ReviewScreen:layout(card_builder, buttons, ratio)
    local w, h = self.dimen.w, self.dimen.h
    local pad = Size.padding.large
    local titlebar = TitleBar:new{
        width = w, title = self.practice and T(_("Practice · %1"), self.deck or _("all decks")) or self.deck or _("Flashcards"),
        subtitle = self:subtitle(),
        with_bottom_line = false,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    local total = self.done + (self.left or 0)
    local progress = ProgressWidget:new{
        width = w - 4 * pad, height = Screen:scaleBySize(4),
        percentage = total > 0 and self.done / total or 1,
        margin_v = 0, margin_h = 0, radius = Screen:scaleBySize(2), bordersize = 0,
        bgcolor = Blitbuffer.COLOR_LIGHT_GRAY, fillcolor = Blitbuffer.COLOR_BLACK,
    }
    local bt = ButtonTable:new{ width = w - 4 * pad, buttons = buttons, zero_sep = true, show_parent = self }
    self.button_table = bt
    -- room for two rows of buttons always, so the card keeps its size on both sides
    if not self.button_room then
        local two = { { { text = "x" }, { text = "x" } }, { { text = "x" }, { text = "x" } } }
        self.button_room = ButtonTable:new{ width = w - 4 * pad, buttons = two, zero_sep = true, show_parent = self }:getSize().h
    end
    local card_w = w - 4 * pad
    local card_h = h - titlebar:getHeight() - progress:getSize().h - self.button_room - 6 * pad
    local iw, ih = inner(card_w, card_h)
    local card = self:cardWidget(card_builder and card_builder(iw, ih) or nil, card_w, card_h, ratio)
    self.card_size = { card_w, card_h }
    -- the card's area on screen, refreshed alone while it turns
    self.card_area = Geom:new{ x = 0, y = titlebar:getHeight() + progress:getSize().h + 2 * pad, w = w, h = card_h }
    self.column = VerticalGroup:new{
            align = "center",
            titlebar,
            CenterContainer:new{ dimen = Geom:new{ w = w, h = progress:getSize().h }, progress },
            VerticalSpan:new{ width = pad * 2 },
            card,
            VerticalSpan:new{ width = pad * 2 },
            bt,
            VerticalSpan:new{ width = math.max(0, self.button_room - bt:getSize().h) },
        }
    self[1] = FrameContainer:new{
        width = w, height = h, padding = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE, self.column }
end

-- a frame of the turn: only the card changes (an empty card, ratio of its width)
function ReviewScreen:turnFrame(ratio)
    self.column[4] = self:cardWidget(nil, self.card_size[1], self.card_size[2], ratio)
    self.column:resetLayout()
end

function ReviewScreen:render(refresh)
    self:layout(function(iw, ih) return self:cardContent(iw, ih) end, self:buttons())
    UIManager:setDirty(self, function() return refresh or "ui", self.dimen end)
end

-- the flip: the card narrows to its edge and opens out on the other side, in quick
-- e-ink frames of the card area alone (fast refresh: no flashing, no smearing)
local FLIP = { 0.72, 0.42, 0.1, 0.42, 0.72 }
local FLIP_FRAME = 0.05 -- seconds

function ReviewScreen:flip()
    if self.flipping then return end
    if self.side == "read" then
        self.side = "front"
        return self:render()
    end
    self.flipping = true
    local i = 0
    local function frame()
        i = i + 1
        if i > #FLIP then
            self.flipping = false
            self.side = "back"
            return self:render("ui")
        end
        self:turnFrame(FLIP[i])
        UIManager:setDirty(self, function() return "fast", self.card_area end)
        UIManager:scheduleIn(FLIP_FRAME, frame)
    end
    frame()
end

function ReviewScreen:onTapCard(_, ges)
    if self.flipping then return true end
    if self.side == "front" then
        for _i, box in ipairs(self.word_boxes or {}) do
            if box.tag and box.dimen and ges.pos:intersectWith(box.dimen) and (self.hints[box.tag] or 0) < 2 then
                self.hints[box.tag] = (self.hints[box.tag] or 0) + 1
                self.hinted = true
                self:render("fast")
                return true
            end
        end
        self:flip()
        return true
    elseif self.side == "read" then
        self:flip()
        return true
    end
    return true
end

function ReviewScreen:onSwipeCard(_, ges)
    if self.side ~= "back" or self.flipping then return true end
    local rating = self.practice and ({ west = FSRS.AGAIN, east = FSRS.GOOD })[ges.direction]
        or not self.practice and ({ west = FSRS.AGAIN, south = FSRS.HARD, east = FSRS.GOOD, north = FSRS.EASY })[ges.direction]
    if rating then self:grade(rating) end
    return true
end

function ReviewScreen:onHoldCard()
    if self.card and not self.flipping then
        self.plugin:cardMenu(self.card, function(changed)
            if changed == "leave" then return UIManager:close(self) end
            if changed == "removed" then
                if self.practice then table.remove(self.round, 1) end
                return self:nextCard()
            end
            self:makeCloze()
            self:render()
        end)
    end
    return true
end

function ReviewScreen:grade(rating)
    if self.practice then
        -- Again: the card waits at the end of the round (counted wrong once)
        table.remove(self.round, 1)
        if rating == FSRS.AGAIN then
            self.missed[self.card.id] = true
            self.round[#self.round + 1] = self.card
        else
            self.done = self.done + 1
        end
    else
        self.store:grade(self.card, rating)
        self.done = self.done + 1
    end
    self:nextCard()
end

-- ---------------------------------------------------------------- finish

-- the last 28 days, a square each: filled when you reviewed that day
local function calendar(store, cell)
    local now = os.time()
    local grid = VerticalGroup:new{ align = "center" }
    local days = store.days
    local gap = math.floor(cell / 4)
    for week = 3, 0, -1 do
        local row = HorizontalGroup:new{ align = "center" }
        for day = 6, 0, -1 do
            local t = now - (week * 7 + day) * 86400
            local studied = days[Store.day_key(t)] ~= nil
            local today = week == 0 and day == 0
            if #row > 0 then table.insert(row, HorizontalSpan:new{ width = gap }) end
            table.insert(row, DayCell:new{ size = cell, studied = studied, today = today })
        end
        if #grid > 0 then table.insert(grid, VerticalSpan:new{ width = gap }) end
        table.insert(grid, row)
    end
    return grid
end

-- the end of a practice round: how many were right the first time
function ReviewScreen:showPracticeDone()
    local missed = 0
    for _k in pairs(self.missed) do missed = missed + 1 end
    self.side = "done"
    self:layout(function(iw)
        return VerticalGroup:new{
            align = "center",
            TextWidget:new{ text = self.done == 0 and _("No cards yet") or _("Practice done"), face = Font:getFace("tfont", 30), bold = true },
            VerticalSpan:new{ width = Size.padding.large * 2 },
            TextBoxWidget:new{ text = self.done == 0 and _("In any book, select some text and choose “Add to flashcards” in the popup.")
                or T(_("%1 of %2 right the first time.\n\nPractice doesn't change when cards come back."), self.done - missed, self.done),
                face = Font:getFace("cfont", 20), width = iw, alignment = "center" },
        }
    end, { { { id = "close", text = _("Close"), callback = function() self:onClose() end },
        self.done > 0 and { id = "again", text = _("Practice again"), callback = function() self:restart(true) end } or nil } })
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

-- start over on this screen: a practice round (practice = true) or the review
function ReviewScreen:restart(practice)
    self.practice, self.done, self.card = practice, 0, nil
    self.round, self.missed = practice and self.store:practice(self.deck) or nil, {}
    self:nextCard()
end

function ReviewScreen:showDone()
    self.card, self.word_boxes = nil, nil
    if self.practice then return self:showPracticeDone() end
    local s = self.store:stats(self.deck)
    local lines = {}
    if s.total == 0 then
        lines[1] = _("No cards yet.\n\nIn any book, select some text and choose “Add to flashcards” in the popup.")
    else
        lines[#lines + 1] = self.done > 0 and T(_("%1 reviewed"), self.done) or _("Nothing to review right now.")
        local soon = self.store:nextLearningDue(self.deck)
        if soon then lines[#lines + 1] = T(_("Some cards come back in %1."), Store.span(soon - os.time())) end
        if s.new > 0 and #self.store:queue(self.deck) == 0 then lines[#lines + 1] = T(_("%1 new cards wait for the next days."), s.new) end
    end
    self.side = "done"
    self:layout(function(iw)
        local group = VerticalGroup:new{
            align = "center",
            TextWidget:new{ text = self.done > 0 and _("Well done!") or _("All caught up"), face = Font:getFace("tfont", 30), bold = true },
            VerticalSpan:new{ width = Size.padding.large * 2 },
            TextBoxWidget:new{ text = table.concat(lines, "\n"), face = Font:getFace("cfont", 20), width = iw, alignment = "center" },
        }
        if s.total > 0 then
            table.insert(group, VerticalSpan:new{ width = Size.padding.large * 4 })
            table.insert(group, TextWidget:new{ text = s.streak > 0 and T(_("Streak: %1 days"), s.streak) or _("Last 4 weeks"),
                face = Font:getFace("cfont", 18), fgcolor = GRAY })
            table.insert(group, VerticalSpan:new{ width = Size.padding.large })
            table.insert(group, calendar(self.store, Screen:scaleBySize(26)))
            table.insert(group, VerticalSpan:new{ width = Size.padding.large * 3 })
            table.insert(group, TextWidget:new{ text = T(_("%1 cards · %2 well known"), s.total, s.known),
                face = Font:getFace("cfont", 16), fgcolor = GRAY })
        end
        return group
    end, { { { id = "close", text = _("Close"), callback = function() self:onClose() end },
        s.total > 0 and { id = "practice", text = _("Practice"), callback = function() self:restart(true) end } or nil } })
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

-- however the review closes: the cards now being learned become SimpleUI's quotes
function ReviewScreen:onCloseWidget()
    self.plugin:writeQuotes()
    -- SimpleUI's home screen (its Review button, Today) shows what changed
    local Home = package.loaded["screens/sui_homescreen"]
    if Home and Home.refreshNow then UIManager:nextTick(function() pcall(Home.refreshNow) end) end
end

function ReviewScreen:onClose()
    -- a full repaint of what is underneath, also clearing e-ink ghosting from the session
    UIManager:close(self, "flashui")
    return true
end

function ReviewScreen:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

return ReviewScreen
