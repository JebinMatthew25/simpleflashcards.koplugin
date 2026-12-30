--[[--
Simple Flashcards: cards from any highlight, learned with spaced repetition (FSRS), in KOReader.

Select text in any book → "Add to flashcards". Review on a gesture: a card with a front
and a back, gaps in the back that grow as you learn it, flip, swipe to grade.

For other plugins (Bible Companion uses this):
  * a plugin of the open book is asked first when "Add to flashcards" is tapped: if it
    has  plugin:flashcardFromSelection(pos0, pos1, add)  and returns true, it makes the
    cards itself and calls  add({ spec, ... })  (a spec is what Store:add takes);
  * a card made by a plugin (card.source.plugin) shows that plugin's
    plugin:flashcardActions(card, close)  buttons in its menu (e.g. "Open in Bible");
  * self.ui.simpleflashcards:addCards(specs) adds cards from anywhere.

Data: koreader/settings/simpleflashcards/ (decks/*.lua, stats.lua). See flashcards_store.lua.
Cloud sync (KOReader's own, see flashcards_sync.lua): simpleflashcards.lua in the cloud folder.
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

local Page = require("flashcards_page")
local ReviewScreen = require("flashcards_review")
local Store = require("flashcards_store")
local Sync = require("flashcards_sync")

local Flashcards = WidgetContainer:extend{
    name = "simpleflashcards",
    is_doc_only = false,
}

function Flashcards:init()
    self.dir = DataStorage:getSettingsDir() .. "/simpleflashcards"
    Dispatcher:registerAction("simpleflashcards_review", {
        category = "none", event = "SimpleFlashcardsReview", title = _("Simple Flashcards: review"), general = true,
    })
    Dispatcher:registerAction("simpleflashcards_practice", {
        category = "none", event = "SimpleFlashcardsPractice", title = _("Simple Flashcards: practice"), general = true,
    })
    Dispatcher:registerAction("simpleflashcards_browse", {
        category = "none", event = "SimpleFlashcardsBrowse", title = _("Simple Flashcards: my cards"), general = true,
    })
    Sync.registerActions(Page.registerQuickAction)
    Page.passMenuActions(self.ui) -- (our actions from SimpleUI's Launcher in the drop-down)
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
    local icons = "resources/icons/mdlight/"
    local function due() return #self:getStore():queue() end
    -- "Done ✓" is its own state (a variant), with its own icon in SimpleUI's settings
    Page.registerQuickAction{
        id = "simpleflashcards_review", label = _("Review"), icon = icons .. "book.opened.svg", kind = "dialog",
        get_label = function() return T(_("Review %1"), due()) end,
        variant = { id = "simpleflashcards_review_done", label = _("Done ✓"), icon = icons .. "check.svg",
            is_shown = function() return due() == 0 end },
        is_active = function() return due() > 0 end,
        execute = function() self:review() end,
    }
    Page.registerQuickAction{
        id = "simpleflashcards_cards", label = _("My cards"), icon = icons .. "bookmark.svg", kind = "dialog",
        execute = function() self:browse() end,
    }
end

function Flashcards:onSimpleFlashcardsReview() self:review(); return true end
function Flashcards:onSimpleFlashcardsBrowse() self:browse(); return true end
function Flashcards:onSimpleFlashcardsPractice() self:practice(); return true end
function Flashcards:onSyncMyDataNow() return Sync.all() end
function Flashcards:onSyncMyData() self:sync() end

-- the cards and the days studied, merged with the cloud folder's copy
function Flashcards:sync()
    local store = self:getStore()
    Sync.sync{
        ui = self.ui, file = self.dir .. "/cloud/simpleflashcards.lua",
        export = function() return store:syncData() end,
        more = function(mine, theirs, out) out.days = Store.mergeDays(mine.days, theirs.days) end,
        import = function(data) store:applySyncData(data) end,
    }
end

-- ---------------------------------------------------------------- storage

function Flashcards:getStore()
    if not self.store then
        util.makePath(self.dir .. "/decks")
        self.store = Store.open(self.dir, { mkdir = function(d) util.makePath(d) end })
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
-- choose the file "simpleflashcards.lua" in its quote settings.
function Flashcards:writeQuotes()
    local sui = DataStorage:getSettingsDir() .. "/simpleui"
    if lfs.attributes(sui, "mode") ~= "directory" then return end
    util.makePath(sui .. "/sui_quotes")
    local quotes = {}
    for _i, c in ipairs(self:getStore():cards()) do
        if not Store.is_new(c) and c.back and c.back ~= "" then quotes[#quotes + 1] = { q = c.back, a = c.front } end
    end
    local path = sui .. "/sui_quotes/simpleflashcards.lua"
    if #quotes == 0 then os.remove(path) return end
    local f = io.open(path, "w")
    if f then
        f:write("-- Written by Simple Flashcards: the cards you are learning.\nreturn ", Store.serialize(quotes), "\n")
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
    -- the other way round: a second card (a verse card: the words, then the reference)
    if not Store.isReverse(card) then
        local has = store:hasReverse(card)
        buttons[#buttons + 1] = { { text = has and _("Reverse card: added ✓") or _("Add reverse card"), enabled = not has,
            callback = function()
                store:addReverse(card.id)
                UIManager:show(InfoMessage:new{ text = _("Reverse card added: the back is now asked first."), timeout = 2 })
                done("edited")
            end } }
    end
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

-- every card in random order, nothing saved
function Flashcards:practice(deck)
    UIManager:show(ReviewScreen:new{ plugin = self, deck = deck, practice = true })
end

-- My cards, a page of its own: search and the review at the top, the view (List,
-- Expanded) and the deck as chips, then every card, newest first.
function Flashcards:browse(deck, search)
    local store = self:getStore()
    local view = G_reader_settings:readSetting("simpleflashcards_cards_view") or "list"
    local now = os.time()
    local s = store:scheduler()
    local cards = {}
    for _i, c in ipairs(store:cards(deck)) do
        local hay = ((c.front or "") .. " " .. (c.back or "")):lower()
        if not search or hay:find(search:lower(), 1, true) then cards[#cards + 1] = c end
    end
    table.sort(cards, function(a, b) return (a.added or 0) > (b.added or 0) end)
    local function reopen() self:refreshBrowse(deck, search) end
    local items = {}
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
    if #cards == 0 then
        items[1] = { text = search and _("Nothing found.") or _("No cards yet: select text in a book and choose “Add to flashcards”."), dim = true }
    end
    local due = #store:queue(deck)
    local decks = { { id = "", text = _("All decks") } }
    for _i, name in ipairs(store:deckNames()) do decks[#decks + 1] = { id = name, text = name } end
    if self.browse_menu then UIManager:close(self.browse_menu) end
    self.browse_menu = Page:new{
        ui = self.ui,
        title = _("My cards") .. "  ·  " .. #cards,
        search = search, on_search = function(q) self:refreshBrowse(deck, q) end,
        actions = { { text = due > 0 and T(_("Review %1"), due) or _("Practice"), callback = function()
            UIManager:close(self.browse_menu); self.browse_menu = nil
            if due > 0 then self:review(deck) else self:practice(deck) end
        end } },
        chips = { { id = "list", text = _("List"), icon = self.path .. "/icons/list.svg" },
            { id = "expanded", text = _("Expanded"), icon = self.path .. "/icons/expanded.svg" } }, chip = view,
        on_chip = function(id) G_reader_settings:saveSetting("simpleflashcards_cards_view", id); reopen() end,
        more_chips = #decks > 2 and { { chips = decks, chip = deck or "",
            on_chip = function(id) self:refreshBrowse(id ~= "" and id or nil, search) end } } or nil,
        items = items, expanded = view == "expanded",
    }
    UIManager:show(self.browse_menu)
end

function Flashcards:refreshBrowse(deck, search)
    if self.browse_menu then UIManager:close(self.browse_menu) end
    self:browse(deck, search)
end

-- ---------------------------------------------------------------- settings and statistics

-- New cards per day: for all decks, and a deck's own (else it follows all decks)
function Flashcards:newPerDayItems()
    local store = self:getStore()
    local function spin(title, value, on_set, extra)
        UIManager:show(SpinWidget:new{
            title_text = title, value = value, value_min = 1, value_max = 100, default_value = 5,
            callback = function(w) on_set(w.value) end,
            extra_text = extra, extra_callback = extra and function() on_set(nil) end,
        })
    end
    local items = { {
        text_func = function() return T(_("All decks: %1"), store:newPerDay()) end, keep_menu_open = true,
        callback = function(touchmenu)
            spin(_("New cards per day"), store:newPerDay(), function(n)
                store.settings.new_per_day = n; store:saveStats(); touchmenu:updateItems()
            end)
        end,
        separator = true,
    } }
    for _i, name in ipairs(store:deckNames()) do
        items[#items + 1] = {
            text_func = function()
                local own = store:deckNewPerDay(name)
                return T(_("%1: %2"), name, own and tostring(own) or _("as all decks"))
            end,
            keep_menu_open = true,
            callback = function(touchmenu)
                spin(T(_("New cards per day: %1"), name), store:deckNewPerDay(name) or store:newPerDay(), function(n)
                    store:setDeckNewPerDay(name, n); touchmenu:updateItems()
                end, _("As all decks"))
            end,
        }
    end
    return items
end

function Flashcards:showStats()
    local store = self:getStore()
    local s, m = store:stats(), store:moreStats()
    local kv = {
        { _("Cards"), s.total },
        { _("  not studied yet"), s.new },
        { _("  learning"), s.learning },
        { _("  reviewing"), s.review - s.known },
        { _("  known well (a month or more)"), s.known },
        "----",
        { _("Due now"), s.due },
        { _("Due within a day"), m.tomorrow },
        { _("Due in the next 7 days"), m.next_week },
        "----",
        { _("Reviews today"), s.today },
        { _("Reviews in the last 7 days"), m.week },
        { _("Reviews in the last 30 days"), m.month },
        { _("Remembered (last 30 days)"), m.remembered and (m.remembered .. "%") or _("not counted yet") },
        { _("Days in a row"), s.streak },
    }
    local decks = store:deckNames()
    if #decks > 1 then
        kv[#kv + 1] = "----"
        for _i, name in ipairs(decks) do
            local d = store:stats(name)
            kv[#kv + 1] = { name, T(_("%1 cards · %2 due"), d.total, d.due) }
        end
    end
    UIManager:show(require("ui/widget/keyvaluepage"):new{ title = _("Flashcards: statistics"), kv_pairs = kv })
end

-- ---------------------------------------------------------------- menu

function Flashcards:addToMainMenu(menu_items)
    menu_items.simpleflashcards = {
        text = _("Simple Flashcards"),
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
            local practice = { { text = _("All decks"), callback = function() self:practice() end } }
            for _i, name in ipairs(store:deckNames()) do
                practice[#practice + 1] = { text = name, callback = function() self:practice(name) end }
            end
            items[#items + 1] = { text = _("Practice (nothing saved)"), sub_item_table = practice }
            items[#items + 1] = { text = T(_("My cards (%1)"), st.total), callback = function() self:browse() end }
            items[#items + 1] = { text = _("Statistics"), callback = function() self:showStats() end, separator = true }
            items[#items + 1] = {
                text_func = function() return T(_("New cards per day: %1"), self:getStore():newPerDay()) end,
                sub_item_table_func = function() return self:newPerDayItems() end,
            }
            for _i, item in ipairs(Sync.menuItems(self.ui, function() self:sync() end)) do items[#items + 1] = item end
            items[#items].separator = true
            items[#items + 1] = {
                text = _("About"), keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{ text = T(_([[Simple Flashcards %1

Select text in any book and choose “Add to flashcards”. Review on a gesture (Gesture manager → General → “Simple Flashcards: review”).

A card shows its front and its back with some words hidden; more are hidden as you learn it. Tap a gap for a hint, tap the card to flip it, swipe to grade: ← Again · ↓ Hard · → Good · ↑ Easy. Hold a card to edit it. Practice goes through all the cards without changing when they come back. The FSRS algorithm (a port of py-fsrs, MIT) decides when it returns.

Today: %2 reviewed · streak %3 days · %4 cards (%5 well known).]]),
                        self.version or "?", st.today, st.streak, st.total, st.known) })
                end,
            }
            return items
        end,
    }
end


return Flashcards
