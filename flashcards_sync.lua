--[[--
Cloud sync of a plugin's data through KOReader's own cloud sync (the one Statistics
uses): a WebDAV or Dropbox folder from Cloud storage, one folder for all our plugins
(the same file is in Simple Flashcards, Bible Companion and Christian Songs).

A plugin's data: { records = { [id] = record with .updated (seconds) }, … }.
Merging with the server's copy goes record by record against the copy both agreed on
last time: the newer edit wins; a record gone on one side since then was deleted there
(unless it was edited again after). A plugin can merge its other fields with `more`.

"Sync" (a quick action for SimpleUI and a gesture) syncs every plugin that has this.
--]]--

local M = {}

local function stamp(r) return r.updated or 0 end

-- mine, theirs, base: { [id] = record } (theirs nil: nothing on the server yet)
function M.merge(mine, theirs, base)
    mine, base = mine or {}, theirs and base or {}
    theirs = theirs or {}
    local out = {}
    for id, a in pairs(mine) do
        local b, was = theirs[id], base[id]
        if b then out[id] = stamp(b) > stamp(a) and b or a
        elseif not was or stamp(a) > stamp(was) then out[id] = a end
    end
    for id, b in pairs(theirs) do
        local was = base[id]
        if not mine[id] and (not was or stamp(b) > stamp(was)) then out[id] = b end
    end
    return out
end

-- a data file: written as Lua, read back with no access to anything (it comes from the server)
function M.read(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    local chunk = loadstring(text, "sync")
    if not chunk then return nil end
    setfenv(chunk, {})
    local ok, data = pcall(chunk)
    return ok and type(data) == "table" and data or nil
end

function M.write(path, data)
    local f = io.open(path, "w")
    if not f then return false end
    f:write("return ", require("dump")(data), "\n")
    f:close()
    return true
end

-- ---------------------------------------------------------------- in KOReader

local SERVER = "my_data_sync_server" -- shared by our plugins
local BASES = "my_data_sync_bases" -- which server each file's last copy was agreed with

local function server() return G_reader_settings:readSetting(SERVER) end

local function serverName(ui, s)
    if not s then return nil end
    return ui.cloudstorage and ui.cloudstorage.getServerNameType and ui.cloudstorage:getServerNameType(s) or s.name
end

-- sync one plugin's data. opts: ui, file (local path, its name is the name on the
-- server), export() -> data, import(data), more(mine, theirs, out) (optional)
function M.sync(opts)
    local s = server()
    local _ = require("gettext")
    if not s then
        return require("ui/uimanager"):show(require("ui/widget/infomessage"):new{
            text = _("Choose a cloud folder first: Cloud sync in the plugin's menu.") })
    end
    require("util").makePath(opts.file:match("^(.*)/"))
    -- a different server or folder: the last agreed copy means nothing there
    local sig = table.concat({ s.type or "", s.address or "", s.url or "" }, "|")
    if (G_reader_settings:readSetting(BASES) or {})[opts.file] ~= sig then os.remove(opts.file .. ".sync") end
    M.write(opts.file, opts.export())
    local function merge(local_path, cached_path, income_path)
        local mine, theirs, base = M.read(local_path), M.read(income_path), M.read(cached_path)
        if not mine then return false end
        local out = { records = M.merge(mine.records, theirs and theirs.records, base and base.records) }
        if opts.more then opts.more(mine, theirs or {}, out) end
        M.write(local_path, out)
        opts.import(out)
        local bases = G_reader_settings:readSetting(BASES) or {} -- read now: the other plugins sync too
        bases[opts.file] = sig
        G_reader_settings:saveSetting(BASES, bases)
        return true
    end
    local cs = opts.ui.cloudstorage
    if cs and cs.sync then cs:sync(s, opts.file, merge)
    else require("apps/cloudstorage/syncservice").sync(s, opts.file, merge) end
end

-- the plugin's menu items: the cloud folder (shared) and Sync now
function M.menuItems(ui, sync_now)
    local _ = require("gettext")
    local T = require("ffi/util").template
    return {
        {
            text_func = function() return T(_("Cloud sync: %1"), serverName(ui, server()) or _("not set")) end,
            keep_menu_open = true,
            callback = function(touchmenu)
                local function chosen(s)
                    G_reader_settings:saveSetting(SERVER, s)
                    if touchmenu then touchmenu:updateItems() end
                end
                local cs = ui.cloudstorage
                if cs and cs.onShowCloudStorageList then cs:onShowCloudStorageList(chosen)
                else
                    local SyncService = require("apps/cloudstorage/syncservice")
                    require("ui/uimanager"):show(SyncService:new{ onConfirm = chosen })
                end
            end,
            help_text = _("A WebDAV or Dropbox folder (add one in Cloud storage). Choose the same folder on each device; it is used by Simple Flashcards, Bible Companion and Christian Songs."),
        },
        { text = _("Sync now"), enabled_func = function() return server() ~= nil end, callback = sync_now },
    }
end

-- "Sync" (a gesture and a quick action for SimpleUI): every plugin with this file syncs.
-- The plugin handles SyncMyDataNow with `return Sync.all()` (the first one starts it
-- and stops the event) and SyncMyData with its own sync (every one gets it).
function M.all()
    local UIManager = require("ui/uimanager")
    require("ui/network/manager"):runWhenConnected(function()
        UIManager:broadcastEvent(require("ui/event"):new("SyncMyData"))
    end)
    return true
end

function M.registerActions()
    local _ = require("gettext")
    require("dispatcher"):registerAction("sync_my_data", {
        category = "none", event = "SyncMyDataNow", title = _("Sync my data (cards, reflections, songs)"), general = true })
    require("ui/uimanager"):nextTick(function()
        local ok, QA = pcall(require, "features/sui_quickactions")
        if ok and QA and QA.register then
            QA.register{ id = "sync_my_data", label = _("Sync"), kind = "dialog",
                icon = "resources/icons/mdlight/cre.render.reload.svg", execute = M.all }
        end
    end)
end

return M
