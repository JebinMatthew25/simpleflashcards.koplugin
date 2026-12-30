--[[--
Flashcards: learn anything with spaced repetition (FSRS), in KOReader.

Select text in any book → "Add to flashcards". Review on a gesture: a card with a front
and a back, gaps in the back that grow as you learn it, flip, swipe to grade.

For other plugins (Bible Companion uses this):
  * a plugin of the open book is asked first when "Add to flashcards" is tapped: if it
    has  plugin:flashcardFromSelection(pos0, pos1, add)  and returns true, it makes the
    cards itself and calls  add({ spec, ... })  (a spec is what Store:add takes);
  * a card made by a plugin (card.source.plugin) shows that plugin's
    plugin:flashcardActions(card, close)  buttons in its menu (e.g. "Open in Bible");
  * self.ui.flashcards:addCards(specs) adds cards from anywhere.

Data: koreader/settings/flashcards/ (decks/*.lua, stats.lua). See flashcards_store.lua.
--]]--

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local ReviewScreen = require("flashcards_review")
local Store = require("flashcards_store")

local Flashcards = WidgetContainer:extend{
    name = "flashcards",
    is_doc_only = false,
}

function Flashcards:init()
    self.dir = DataStorage:getSettingsDir() .. "/flashcards"
    Dispatcher:registerAction("flashcards_review", {
        category = "none", event = "FlashcardsReview", title = _("Flashcards: review"), general = true,
    })
    Dispatcher:registerAction("flashcards_browse", {
        category = "none", event = "FlashcardsBrowse", title = _("Flashcards: my cards"), general = true,
    })
    self.ui.menu:registerToMainMenu(self)
    UIManager:nextTick(function() self:registerQuickActions() end)
    if self.ui.highlight then
        self.ui.highlight:addToHighlightDialog("12_add_flashcard", function(this)
            return { text = _("Add to flashcards"), callback = function() self:addFromHighlight(this) end }
        end)
    end
end

-- Quick actions for SimpleUI (its public API): "Review" shows what is due and turns
-- into a check mark, dimmed, once today's review is done; "My cards".
function Flashcards:registerQuickActions()
    local ok, QA = pcall(require, "features/sui_quickactions")
    if not (ok and QA and QA.register) then return end
    local icons = "resources/icons/mdlight/"
    local function due() return #self:getStore():queue() end
    QA.register{
        id = "flashcards_review", label = _("Review"), icon = icons .. "book.opened.svg", kind = "dialog",
        get_label = function() local n = due(); return n > 0 and T(_("Review %1"), n) or _("Done ✓") end,
        get_icon = function() return icons .. (due() > 0 and "book.opened.svg" or "check.svg") end,
        is_active = function() return due() > 0 end,
        execute = function() self:review() end,
    }
    QA.register{
        id = "flashcards_cards", label = _("My cards"), icon = icons .. "bookmark.svg", kind = "dialog",
        execute = function() self:browse() end,
    }
end

function Flashcards:onFlashcardsReview() self:review(); return true end
function Flashcards:onFlashcardsBrowse() self:browse(); return true end

-- ---------------------------------------------------------------- storage

function Flashcards:getStore()
    if not self.store then
        util.makePath(self.dir .. "/decks")
        self.store = Store.open(self.dir, { mkdir = function(d) util.makePath(d) end })
        -- the cards of Verse Cards (the plugin this one grew out of), once
        local old = DataStorage:getSettingsDir() .. "/versecards/deck.lua"
        if not self.store.settings.imported_versecards and lfs.attributes(old, "mode") == "file" then
            self.store:importVerseCards(old)
            self.store.settings.imported_versecards = true
            self.store:saveStats()
        end
    end
    return self.store
end

-- Add cards (specs as Store:add takes them) and say so. Returns the number added.
function Flashcards:addCards(specs)
    local store = self:getStore()
    local added, names = 0, {}
    for _i, spec in ipairs(specs) do
        local _card, is_new = store:add(spec)
        if is_new then added = added + 1 end
        names[#names + 1] = spec.front
    end
    local what = #names == 1 and names[1] or T(_("%1 cards"), #names)
    UIManager:show(InfoMessage:new{
        text = added > 0 and T(_("Added %1 to your flashcards."), what) or T(_("%1 is already in your flashcards."), what),
        timeout = 2,
    })
    return added
end

-- SimpleUI (if installed) can show the cards you are learning as its Quote of the Day:
-- choose the file "flashcards.lua" in its quote settings.
function Flashcards:writeQuotes()
    local sui = DataStorage:getSettingsDir() .. "/simpleui"
    if lfs.attributes(sui, "mode") ~= "directory" then return end
    util.makePath(sui .. "/sui_quotes")
    local quotes = {}
    for _i, c in ipairs(self:getStore():cards()) do
        if not Store.is_new(c) and c.back and c.back ~= "" then quotes[#quotes + 1] = { q = c.back, a = c.front } end
    end
    local path = sui .. "/sui_quotes/flashcards.lua"
    if #quotes == 0 then os.remove(path) return end
    local f = io.open(path, "w")
    if f then
        f:write("-- Written by Flashcards: the cards you are learning.\nreturn ", Store.serialize(quotes), "\n")
        f:close()
    end
end

-- ---------------------------------------------------------------- adding

function Flashcards:addFromHighlight(hl)
    hl:highlightFromHoldPos()
    local sel = hl.selected_text
    if not (sel and sel.pos0 and sel.pos1) then return end
    local pos0, pos1, text = sel.pos0, sel.pos1, sel.text or ""
    if self.ui.rolling and self.ui.document:compareXPointers(pos0, pos1) < 0 then pos0, pos1 = pos1, pos0 end
    hl:onClose()
    if hl.clear then hl:clear() end
    -- a plugin that knows this book (a Bible) makes the card
    for _i, module in ipairs(self.ui) do
        if type(module) == "table" and module ~= self and module.flashcardFromSelection then
            if module:flashcardFromSelection(pos0, pos1, function(specs) self:addCards(specs) end) then return end
        end
    end
    self:newCardDialog(text)
end

-- a card of your own: front (the question) and back (the selected text)
function Flashcards:newCardDialog(back)
    local title = self.ui.doc_props and self.ui.doc_props.display_title
    local chapter = self.ui.toc and self.ui.document and self.ui.toc:getTocTitleByPage(self.ui:getCurrentPage())
    local dialog
    dialog = MultiInputDialog:new{
        title = _("New flashcard"),
        fields = {
            { description = _("Front (question or title)"), text = table.concat({ title, chapter ~= "" and chapter or nil }, " · ") },
            { description = _("Back (answer)"), text = back or "" },
        },
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Add"), is_enter_default = true, callback = function()
                local f = dialog:getFields()
                UIManager:close(dialog)
                if (f[1] or "") == "" or (f[2] or "") == "" then return end
                self:addCards({ { deck = _("Highlights"), front = f[1], back = f[2], gaps = true } })
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ---------------------------------------------------------------- a card's menu

local function preview(text, n)
    text = (text or ""):gsub("%s+", " ")
    if #text > n then text = text:sub(1, n):gsub("[\128-\191]+$", ""):gsub("[\192-\255]$", "") .. "…" end
    return text
end

-- edit, gaps, start over, delete, and the source plugin's actions. on_done(change) after
-- a change ("edited", "removed")
function Flashcards:cardMenu(card, on_done)
    local store = self:getStore()
    local dialog
    local function done(change)
        UIManager:close(dialog)
        if on_done then on_done(change) end
    end
    local function edit(field, label)
        local input
        input = InputDialog:new{
            title = label, input = card[field] or "", allow_newline = field == "back",
            buttons = { {
                { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
                { text = _("Save"), is_enter_default = true, callback = function()
                    local value = input:getInputText()
                    UIManager:close(input)
                    if value ~= "" then store:update(card.id, { [field] = value }) ; done("edited") end
                end },
            } },
        }
        UIManager:show(input)
        input:onShowKeyboard()
    end
    local info = Store.is_new(card) and _("Not studied yet.")
        or T(_("Reviewed %1 times, forgotten %2. Next: in %3."), card.reviews, card.lapses or 0,
            Store.span(math.max(0, (card.due or 0) - os.time())))
    local buttons = {
        { { text = _("Edit front"), callback = function() edit("front", _("Front")) end },
          { text = _("Edit back"), callback = function() edit("back", _("Back")) end } },
        { { text = card.gaps and _("Gaps: on") or _("Gaps: off"), callback = function()
                store:update(card.id, { gaps = not card.gaps }); done("edited") end },
          { text = _("Start over"), callback = function() store:reset(card.id); done("edited") end } },
    }
    local source = card.source and card.source.plugin and self.ui[card.source.plugin]
    if source and source.flashcardActions then
        -- leave(): close this menu and the screen it came from (the action opens something)
        local function leave() UIManager:close(dialog); if on_done then on_done("leave") end end
        for _i, b in ipairs(source:flashcardActions(card, leave) or {}) do
            buttons[#buttons + 1] = { b }
        end
    end
    buttons[#buttons + 1] = {
        { text = _("Delete"), callback = function()
            UIManager:show(ConfirmBox:new{
                text = T(_("Delete the card %1?"), card.front),
                ok_text = _("Delete"),
                ok_callback = function() store:remove(card.id); done("removed") end,
            })
        end },
        { text = _("Close"), callback = function() UIManager:close(dialog) end },
    }
    dialog = ButtonDialog:new{
        title = card.front .. "\n\n" .. preview(card.back, 300) .. "\n\n" .. card.deck .. " · " .. info,
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- ---------------------------------------------------------------- review and my cards

function Flashcards:review(deck)
    UIManager:show(ReviewScreen:new{ plugin = self, deck = deck })
end

-- My cards: the review on top, then every card (of a deck, matching a search), newest
-- first. The menu icon at the top left: Search, the deck, the view (List or Expanded).
function Flashcards:browse(deck, search)
    local store = self:getStore()
    local view = G_reader_settings:readSetting("flashcards_cards_view") or "list"
    local now = os.time()
    local s = store:scheduler()
    local cards = {}
    for _i, c in ipairs(store:cards(deck)) do
        local hay = ((c.front or "") .. " " .. (c.back or "")):lower()
        if not search or hay:find(search:lower(), 1, true) then cards[#cards + 1] = c end
    end
    table.sort(cards, function(a, b) return (a.added or 0) > (b.added or 0) end)
    local function reopen() self:refreshBrowse(deck, search) end
    -- the review, first
    local due = #store:queue(deck)
    local review
    if due > 0 then
        review = { text = T(_("▶  Review · %1 due"), due), bold = true }
    else
        local soon = store:nextLearningDue(deck)
        review = { text = soon and T(_("All reviewed ✓ · more in %1"), Store.span(soon - now)) or _("All reviewed ✓"), bold = true }
    end
    review.callback = function() UIManager:close(self.browse_menu); self:review(deck) end
    local items = { review }
    for _i, c in ipairs(cards) do
        local status
        if Store.is_new(c) then status = _("new")
        elseif c.due <= now then status = _("due")
        else status = T(_("in %1 · %2%"), Store.span(c.due - now), math.floor(s:retrievability(c, now) * 100 + 0.5)) end
        items[#items + 1] = {
            text = view == "expanded" and (c.front .. "\n" .. (c.back or "")) or (c.front .. "  ·  " .. preview(c.back, 60)),
            mandatory = status,
            callback = function() self:cardMenu(c, function(change)
                if change == "leave" then UIManager:close(self.browse_menu) else reopen() end
            end) end,
        }
    end
    local title = T(_("My cards (%1)"), #cards)
    if deck then title = deck .. " · " .. title end
    if search then title = "“" .. search .. "” · " .. title end
    local menu
    menu = Menu:new{
        title = title, item_table = items,
        is_borderless = true, is_popout = false, covers_fullscreen = true, title_bar_fm_style = true,
        title_bar_left_icon = "appbar.menu",
        single_line = view ~= "expanded",
        items_max_lines = view == "expanded" and 6 or nil,
        multilines_show_more_text = view == "expanded" or nil,
        width = Screen:getWidth(), height = Screen:getHeight(),
        close_callback = function() UIManager:close(menu); self.browse_menu = nil end,
    }
    function menu.onLeftButtonTap()
        local dialog
        local function close_then(fn) return function() UIManager:close(dialog); fn() end end
        local top = { { text = _("Search…"), callback = close_then(function()
            local input
            input = InputDialog:new{ title = _("Search cards"), input = search or "",
                buttons = { {
                    { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
                    { text = _("Search"), is_enter_default = true, callback = function()
                        local q = input:getInputText(); UIManager:close(input); self:refreshBrowse(deck, q ~= "" and q or nil)
                    end },
                } } }
            UIManager:show(input); input:onShowKeyboard()
        end) } }
        if search then top[#top + 1] = { text = _("Show all"), callback = close_then(function() self:refreshBrowse(deck, nil) end) } end
        local decks = { { text = (deck and "" or "✓ ") .. _("All decks"), callback = close_then(function() self:refreshBrowse(nil, search) end) } }
        for _i, name in ipairs(store:deckNames()) do
            decks[#decks + 1] = { text = (deck == name and "✓ " or "") .. name, callback = close_then(function() self:refreshBrowse(name, search) end) }
        end
        local views = {}
        for _i, v in ipairs({ { "list", _("List") }, { "expanded", _("Expanded") } }) do
            views[#views + 1] = { text = (view == v[1] and "✓ " or "") .. v[2], callback = close_then(function()
                G_reader_settings:saveSetting("flashcards_cards_view", v[1]); reopen()
            end) }
        end
        local rows = { top, views }
        for i = 1, #decks, 2 do rows[#rows + 1] = { decks[i], decks[i + 1] } end
        dialog = ButtonDialog:new{ buttons = rows }
        UIManager:show(dialog)
    end
    self.browse_menu = menu
    UIManager:show(menu)
end

function Flashcards:refreshBrowse(deck, search)
    if self.browse_menu then UIManager:close(self.browse_menu) end
    self:browse(deck, search)
end

-- ---------------------------------------------------------------- menu

function Flashcards:addToMainMenu(menu_items)
    menu_items.flashcards = {
        text = _("Flashcards"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local store = self:getStore()
            local st = store:stats()
            local items = {
                { text = T(_("Review all (%1 due)"), st.due), callback = function() self:review() end },
            }
            for _i, name in ipairs(store:deckNames()) do
                items[#items + 1] = { text = T(_("Review %1 (%2 due)"), name, #store:queue(name)),
                    callback = function() self:review(name) end }
            end
            items[#items].separator = true
            items[#items + 1] = { text = T(_("My cards (%1)"), st.total), callback = function() self:browse() end, separator = true }
            items[#items + 1] = {
                text_func = function() return T(_("New cards per day: %1"), self:getStore():newPerDay()) end,
                keep_menu_open = true,
                callback = function(touchmenu)
                    UIManager:show(SpinWidget:new{
                        title_text = _("New cards per day"), value = self:getStore():newPerDay(),
                        value_min = 1, value_max = 100, default_value = 5,
                        callback = function(spin)
                            local s = self:getStore()
                            s.settings.new_per_day = spin.value
                            s:saveStats()
                            touchmenu:updateItems()
                        end,
                    })
                end,
            }
            items[#items + 1] = {
                text = _("About"), keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{ text = T(_([[Flashcards %1

Select text in any book and choose “Add to flashcards”. Review on a gesture (Gesture manager → General → “Flashcards: review”).

A card shows its front and its back with some words hidden; more are hidden as you learn it. Tap a gap for a hint, tap the card to flip it, swipe to grade: ← Again · ↓ Hard · → Good · ↑ Easy. Hold a card to edit it. The FSRS algorithm (a port of py-fsrs, MIT) decides when it returns.

Today: %2 reviewed · streak %3 days · %4 cards (%5 well known).]]),
                        self.version or "?", st.today, st.streak, st.total, st.known) })
                end,
            }
            return items
        end,
    }
end


return Flashcards
