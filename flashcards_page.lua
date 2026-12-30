--[[--
A full-screen page: a title, a search box always in view with action buttons beside
it, a row of chips (the view), and a list below (KOReader's Menu, with its page
arrows). The same file is in each of the plugins, so each works on its own.

    Page:new{
        title = "Reflections",
        search = "grace" or nil, on_search = function(text or nil) end,
        actions = { { text = "Export", callback = function() end }, … },
        chips = { { id = "list", text = "List", icon = "/path/list.svg" }, … }, chip = "list",
        on_chip = function(id) end,             -- a chip with an icon shows its text only when selected
        chips_right = { text = "A–Z", icon = nil, callback = function() end },  -- at the end of the row (optional)
        more_chips = { { chips = …, chip = …, on_chip = … }, … },   -- more rows (optional)
        -- a chip { …, always = true } answers a tap even when selected (a "‹ back" chip)
        on_back = function() end,  -- the Back key: this instead of closing the page (optional)
        ui = plugin.ui,            -- our actions sent while the page is on top go on to it
        items = { { text, mandatory, bold, dim, callback }, … },   -- as Menu items
        expanded = false,                                           -- several lines per item
    }

    Page.passActions(widget, ui): the same for any other window of ours.
    Page.passMenuActions(ui): the same for KOReader's menu (call once, at start).
    Page.registerQuickAction(desc): a quick action for SimpleUI, its icon editable there.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local IconWidget = require("ui/widget/iconwidget")
local InputDialog = require("ui/widget/inputdialog")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Menu = require("ui/widget/menu")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Device = require("device")
local Screen = Device.screen
local _ = require("gettext")

local function tappable(widget, w, h, callback)
    local t = InputContainer:new{ dimen = Geom:new{ w = w, h = h }, widget }
    t.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = function() return t.dimen end } } }
    function t:onTap() callback(); return true end
    return t
end

-- a rounded chip: filled when selected; with an icon, its text shows only when selected
local function chip(text, selected, callback, icon)
    if icon and not text then text = " " end
    local face = Font:getFace("cfont", 16)
    local label = TextWidget:new{ text = text, face = face, bold = selected,
        fgcolor = selected and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK }
    if icon then
        local size = label:getSize().h
        local glyph = IconWidget:new{ file = icon, width = size, height = size, invert = selected }
        label = selected and HorizontalGroup:new{ align = "center", glyph, HorizontalSpan:new{ width = Screen:scaleBySize(6) }, label }
            or glyph
    end
    local pad_h, pad_v = Screen:scaleBySize(11), Screen:scaleBySize(6)
    local frame = FrameContainer:new{
        bordersize = Screen:scaleBySize(1), radius = Screen:scaleBySize(16),
        padding = 0, padding_left = pad_h, padding_right = pad_h, padding_top = pad_v, padding_bottom = pad_v,
        background = selected and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE, label,
    }
    local size = frame:getSize()
    return tappable(frame, size.w, size.h, callback)
end

-- Actions (a gesture, SimpleUI's Launcher) go to the window on top. With one of ours
-- there, our plugins' actions go on to the reader or file browser below, where the
-- plugins are. (SyncMyData itself is broadcast: it reaches them anyway.)
local OUR_ACTIONS = { "^onChristianSongs", "^onSimpleFlashcards", "^onBibleCompanion", "^onSyncMyDataNow$" }
local function passActions(widget, ui, before)
    if widget._passes_our_actions then return end
    widget._passes_our_actions = true
    local handle = widget.handleEvent
    widget.handleEvent = function(self, event)
        if handle(self, event) then return true end
        if ui and type(event.handler) == "string" then
            for _i, p in ipairs(OUR_ACTIONS) do
                if event.handler:match(p) then
                    if before then before() end
                    return ui:handleEvent(event)
                end
            end
        end
    end
end

-- The same for KOReader's menu (the top drop-down, where SimpleUI's Launcher opens):
-- it closes, and the action goes on. Each plugin calls this; the menu is hooked once.
local function passMenuActions(ui)
    local menu = ui and ui.menu
    if not (menu and menu.onShowMenu) or menu._passes_our_actions then return end
    menu._passes_our_actions = true
    local show = menu.onShowMenu
    menu.onShowMenu = function(m, ...)
        local result = show(m, ...)
        if m.menu_container then
            passActions(m.menu_container, ui, function()
                if m.onCloseReaderMenu then m:onCloseReaderMenu() elseif m.onCloseFileManagerMenu then m:onCloseFileManagerMenu() end
            end)
        end
        return result
    end
end

local Page = InputContainer:extend{
    title = nil, search = nil, on_search = nil,
    actions = nil, chips = nil, chip = nil, on_chip = nil, chips_right = nil, more_chips = nil, on_back = nil,
    items = nil, expanded = false, ui = nil,
}
Page.passActions = passActions
Page.passMenuActions = passMenuActions

-- A quick action for SimpleUI (its public API), also listed in its Style → Quick Actions
-- Icons, so its icon can be changed (SimpleUI lists only its own and yours there, but
-- shows a changed icon for any). desc as QA.register takes it; a variant (a second
-- state, e.g. "Done ✓") gets its own icon. Does nothing without SimpleUI.
function Page.registerQuickAction(desc)
    local ok, QA = pcall(require, "features/sui_quickactions")
    if not (ok and QA and QA.register) then return end
    QA.register(desc)
    if type(QA.defaultIconSlots) ~= "function" then return end
    if not QA._plugin_icon_slots then -- (once, for all the plugins that do this)
        QA._plugin_icon_slots = {}
        local slots = QA.defaultIconSlots
        QA.defaultIconSlots = function()
            local out, seen = slots(), {}
            for _i, s in ipairs(out) do seen[s.id] = true end
            for _i, s in ipairs(QA._plugin_icon_slots) do if not seen[s.id] then out[#out + 1] = s end end
            return out
        end
    end
    local function add(id, title, icon)
        for _i, s in ipairs(QA._plugin_icon_slots) do if s.id == id then return end end
        table.insert(QA._plugin_icon_slots, { id = id, title = title, icon = icon })
    end
    add(desc.id, desc.label, desc.icon)
    if desc.variant then add(desc.variant.id, desc.variant.label, desc.variant.icon) end
end

function Page:init()
    passActions(self, self.ui)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.covers_fullscreen = true
    if Device:hasKeys() then self.key_events = { Back = { { Device.input.group.Back } } } end
    local pad, gap = Screen:scaleBySize(14), Screen:scaleBySize(8)
    local inner = sw - 2 * pad

    local title_bar = TitleBar:new{ width = sw, title = self.title, with_bottom_line = false,
        close_callback = function() self:onClose() end, show_parent = self }

    -- the search box and the action buttons, all exactly row_h tall (a Button adds its
    -- border and padding to the height it is given: measured once, then taken off)
    local row_h = Screen:scaleBySize(42)
    local buttons, buttons_w = {}, 0
    for _i, a in ipairs(self.actions or {}) do
        local function make(h)
            return Button:new{ text = a.text, callback = a.callback, bordersize = Screen:scaleBySize(1),
                radius = Screen:scaleBySize(10), height = h, text_font_size = 16, padding_h = Screen:scaleBySize(12),
                show_parent = self }
        end
        local b = make(row_h)
        local extra = b:getSize().h - row_h
        if extra ~= 0 then b:free(); b = make(row_h - extra) end
        buttons[#buttons + 1] = b
        buttons_w = buttons_w + b:getSize().w + gap
    end
    local box_w = inner - buttons_w
    -- KOReader's magnifier icon, as tall as the text, then the query or "Search"
    local box_text = self.search or _("Search")
    local icon_size = Screen:scaleBySize(20)
    local box = FrameContainer:new{
        width = box_w, height = row_h, bordersize = Screen:scaleBySize(1), radius = Screen:scaleBySize(10),
        padding = 0, padding_left = Screen:scaleBySize(12), background = Blitbuffer.COLOR_WHITE,
        color = Blitbuffer.COLOR_DARK_GRAY,
        LeftContainer:new{ dimen = Geom:new{ w = box_w - Screen:scaleBySize(14), h = row_h - 2 },
            HorizontalGroup:new{ align = "center",
                IconWidget:new{ icon = "appbar.search", width = icon_size, height = icon_size },
                HorizontalSpan:new{ width = Screen:scaleBySize(8) },
                TextWidget:new{ text = box_text, face = Font:getFace("cfont", 17),
                    max_width = box_w - icon_size - Screen:scaleBySize(36),
                    fgcolor = self.search and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY } } },
    }
    local top = HorizontalGroup:new{ align = "center", tappable(box, box_w, row_h, function() self:askSearch() end) }
    for _i, b in ipairs(buttons) do
        table.insert(top, HorizontalSpan:new{ width = gap })
        table.insert(top, b)
    end

    local head = VerticalGroup:new{ align = "left", title_bar,
        HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, top }, VerticalSpan:new{ width = gap } }
    -- rows of chips: the view (with "Clear search" while searching), then any more
    local rows = { { chips = self.chips, chip = self.chip, on_chip = self.on_chip, search = true, right = self.chips_right } }
    for _i, r in ipairs(self.more_chips or {}) do rows[#rows + 1] = r end
    for _i, r in ipairs(rows) do
        local group = HorizontalGroup:new{ align = "center" }
        for _i, c in ipairs(r.chips or {}) do
            if #group > 0 then table.insert(group, HorizontalSpan:new{ width = gap }) end
            table.insert(group, chip(c.text, c.id == r.chip, function()
                if r.on_chip and (c.id ~= r.chip or c.always) then r.on_chip(c.id) end
            end, c.icon))
        end
        if r.search and self.search then
            if #group > 0 then table.insert(group, HorizontalSpan:new{ width = gap }) end
            table.insert(group, chip("✕ " .. _("Clear search"), false, function() self.on_search(nil) end))
        end
        if r.right then -- pushed to the end of the row
            local right = chip(r.right.text, false, r.right.callback, r.right.icon)
            local space = inner - group:getSize().w - right:getSize().w
            table.insert(group, HorizontalSpan:new{ width = math.max(gap, space) })
            table.insert(group, right)
            group:resetLayout() -- (measured above)
        end
        if #group > 0 then
            table.insert(head, HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, group })
            table.insert(head, VerticalSpan:new{ width = gap })
        end
    end

    self.list = Menu:new{
        item_table = self.items or {}, no_title = true,
        is_borderless = true, is_popout = false,
        width = sw, height = sh - head:getSize().h,
        single_line = not self.expanded,
        items_max_lines = self.expanded and 6 or nil,
        multilines_show_more_text = self.expanded or nil,
        show_parent = self,
    }
    self[1] = FrameContainer:new{ width = sw, height = sh, padding = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{ align = "left", head, self.list } }
end

function Page:askSearch()
    local input
    input = InputDialog:new{ title = _("Search"), input = self.search or "",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local q = input:getInputText(); UIManager:close(input)
                self.on_search(q ~= "" and q or nil)
            end },
        } } }
    UIManager:show(input)
    input:onShowKeyboard()
end

function Page:onBack()
    if self.on_back then self.on_back() else self:onClose() end
    return true
end

function Page:onClose()
    UIManager:close(self)
    return true
end

function Page:onShow() UIManager:setDirty(self, "ui") end
function Page:onCloseWidget() UIManager:setDirty(nil, "ui") end

return Page
