-- AKForeverBags core: namespace, safe calls, event dispatch, message bus, saved variables,
-- session log and slash commands.
--
-- The mission of this addon family, built for the WoW: Forever game mode: minimalistic UI additions that bring out the utility Blizzard's UI does
-- not give - minimal in nature, no Lua errors, always smooth. So: nothing runs on a timer, every entry
-- point goes through ns.SafeCall, and every error or blocked action is kept for /fbags diag.
--
-- House rules for this addon - the bag code is where "blocked action" taint traditionally starts:
--   * Blizzard's bag functions (OpenBag, ToggleAllBags, frame:Update ...) are NEVER called from here:
--     run by an addon they would write tainted values into Blizzard's bag frames.
--   * on Blizzard's frames only widget methods are called (SetPoint, SetHeight, Raise ...);
--     no field is ever written on them. What we need to remember lives in our own tables.
--   * whatever a getter on one of Blizzard's frames returns may be a secret value: it is checked with
--     ns.IsSecret before it is looked at, and "unreadable" always means "hands off".
local ADDON_NAME, ns = ...

ns.name = ADDON_NAME

local getMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
ns.version = (getMetadata and getMetadata(ADDON_NAME, "Version")) or "dev"
if string.find(ns.version, "@", 1, true) then
    ns.version = "dev" -- a working copy: the packager has not replaced the @project-version@ token
end
ns.version = (string.gsub(ns.version, "^v", "")) -- release tags are "v0.2.0"; we print the "v" ourselves

local PRINT_PREFIX = "|cff5fd38dAKForeverBags|r: "

function ns:Print(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring((select(i, ...)))
    end
    print(PRINT_PREFIX .. table.concat(parts, " "))
end

------------------------------------------------------------------------
-- Secret values. WoW: Forever runs the Midnight-era API, where some
-- values handed to addons may be held but not inspected.
------------------------------------------------------------------------
local issecret = type(issecretvalue) == "function" and issecretvalue or nil

function ns.IsSecret(value)
    if issecret then
        return issecret(value) and true or false
    end
    return false
end

function ns.AnySecret(...)
    for i = 1, select("#", ...) do
        if ns.IsSecret((select(i, ...))) then
            return true
        end
    end
    return false
end

-- The results of a getter as a list - or nil when the call failed or any result is secret.
function ns.Readable(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, a, b, c, d, e = pcall(fn, ...)
    if not ok or ns.AnySecret(a, b, c, d, e) then
        return nil
    end
    return { a, b, c, d, e }
end

------------------------------------------------------------------------
-- Safe calls: every distinct error is kept for /fbags diag.
------------------------------------------------------------------------
ns.errors = {}

local function onError(err)
    err = tostring(err)
    local seen = ns.errors[err]
    ns.errors[err] = (seen or 0) + 1
    if not seen then
        local handler = geterrorhandler and geterrorhandler()
        if handler then
            handler(err)
        end
    end
    return err
end

function ns.SafeCall(fn, ...)
    return xpcall(fn, onError, ...)
end

------------------------------------------------------------------------
-- Session log (ring buffer), saved with /fbags diag and on logout
------------------------------------------------------------------------
local LOG_MAX = 60
ns.sessionLog = {}

function ns:Log(kind, data)
    local log = ns.sessionLog
    log[#log + 1] = {
        t = math.floor(GetTime() * 1000) / 1000,
        k = kind,
        c = InCombatLockdown() and 1 or nil,
        d = data,
    }
    if #log > LOG_MAX then
        table.remove(log, 1)
    end
end

------------------------------------------------------------------------
-- Internal message bus
------------------------------------------------------------------------
local listeners = {}

function ns:Listen(message, fn)
    listeners[message] = listeners[message] or {}
    table.insert(listeners[message], fn)
end

function ns:Fire(message, ...)
    local list = listeners[message]
    if not list then
        return
    end
    for i = 1, #list do
        ns.SafeCall(list[i], message, ...)
    end
end

------------------------------------------------------------------------
-- Game events. Registration is pcall'd so an event that a future client
-- drops shows up in /fbags diag instead of breaking the addon at load.
------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local eventHandlers = {}
ns.unknownEvents = {}

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local list = eventHandlers[event]
    if not list then
        return
    end
    for i = 1, #list do
        ns.SafeCall(list[i], event, ...)
    end
end)

function ns:On(event, fn)
    if not eventHandlers[event] then
        eventHandlers[event] = {}
        if not pcall(eventFrame.RegisterEvent, eventFrame, event) then
            ns.unknownEvents[event] = true
        end
    end
    table.insert(eventHandlers[event], fn)
end

------------------------------------------------------------------------
-- Blocked actions: the client stops the call without a Lua error and shows the "has been blocked"
-- dialog. These events name the function; kept so /fbags diag can say exactly what it was.
------------------------------------------------------------------------
ns.blockedActions = {}

local function onActionBlocked(event, addonName, functionName)
    if addonName ~= ADDON_NAME then
        return
    end
    local entry = { event = event, fn = tostring(functionName), combat = InCombatLockdown() and true or false }
    ns.blockedActions[#ns.blockedActions + 1] = entry
    ns:Log("action_blocked", entry)
end

ns:On("ADDON_ACTION_FORBIDDEN", onActionBlocked)
ns:On("ADDON_ACTION_BLOCKED", onActionBlocked)

------------------------------------------------------------------------
-- Saved variables: ONE account-wide table, per-character data under db.chars["First Last - Realm"].
-- The account-wide part is bound at ADDON_LOADED, the character's profile at PLAYER_LOGIN, when the
-- client knows the character's name for sure (bindProfile).
------------------------------------------------------------------------
local OPTION_DEFAULTS = {
    merge = true,               -- the reagent bag's slots go into the combined bag window
    reagentsShown = true,       -- ... and shown there (false: put away - the bag window looks stock)
    backpackKeyOpensAll = true, -- the backpack key opens the reagent bag as well (the merge needs it open)
    bagBar = "window",          -- the bag buttons: "window" = docked under the bag window | "show" | "hide" (BagBar.lua)
    bagBarShown = true,         -- ... and while docked: shown, or folded away behind the little arrow
    reagentsAt = "top",         -- the reagent slots: "top" (after the last of Blizzard's) | "bottom" (the bottom rows, Blizzard's moved up)
    sortFollow = true,          -- the client's own sort (Blizzard's button, /sort) is followed by the pouch fill and the pins
    labelsAuto = true,          -- consumables, trade goods, quest items, junk and profession tools label themselves (Labels.lua)
    order = "bottom",           -- the backpack in the combined window: "bottom" (Blizzard's, since build 70291) | "top" (as before it)
    shardsAuto = false,         -- soul shards that do not fit the soul pouch are deleted at the next key press (Shards.lua)
    ui = true,                  -- false: stepped back for another UI - nothing of ours on the screen (see STEPPED_BACK)
}

-- STEPPING BACK ('/fbags ui off'). "an option in fbags to underride the UI (like if they use ellesmere) then
-- just have the bag functionality" - the user, 2026-11-29. Chosen with him: EVERYTHING on the screen goes -
-- the reagent slots in the bag window, the docked bag buttons and their arrow, the padlock, the label
-- borders, the backpack key override - and what works without drawing stays: the sort with its pouch fill,
-- pins and label groups, labels by the key, the soul shards. Switched by the command alone (a known UI
-- addon loaded gets one hint, once per character; nothing is ever switched by itself).
-- HOW. While option "ui" is false, the options below READ as the values that leave the game's own picture
-- alone, whatever is saved; what the player has set stays saved and is back with '/fbags ui on'. Every
-- module's own "off" path then does the undoing - the paths '/fbags off', 'key off' and 'bagbar show' have
-- taken since 0.1.0 - so stepping back adds no second way to undo anything.
local STEPPED_BACK = {
    merge = false,               -- Blizzard's reagent window stays Blizzard's
    backpackKeyOpensAll = false, -- the backpack key stays the player's
    bagBar = "show",             -- the bag buttons stay where the game (or another UI) has them
    order = "bottom",            -- the bag window's grid stays as the client lays it out
    reagentsAt = "top",
}

-- Realm names are squeezed ("Classic Beta PvE" -> "ClassicBetaPvE"): GetRealmName() gives the spaced
-- display name, GetNormalizedRealmName() the squeezed one.
local function squeezeRealm(realm)
    return (string.gsub(realm, "[%s%-]", ""))
end

-- A string the addon may look at: not nil, not empty, not a secret value.
local function readable(value)
    if type(value) ~= "string" or value == "" or ns.IsSecret(value) then
        return nil
    end
    return value
end

local function realmName()
    local realm = GetNormalizedRealmName and readable(GetNormalizedRealmName())
    if not realm and GetRealmName then
        realm = readable(GetRealmName())
        realm = realm and squeezeRealm(realm)
    end
    return realm
end

-- The character's full name ("First Last") and the realm - each nil while the client does not give it (a
-- cold login's ADDON_LOADED knows no name). WoW: Forever puts the SURNAME where other clients put the
-- realm: UnitFullName("player") answers "Purrdee", "Bubson", so whatever sits in the second slot and is
-- not the realm is the surname. The realm is not part of who a character is here: since 2026-11-23 the
-- client names none at login for characters it named one for the day before - and the surname, taken for
-- the realm then, began a second profile ("Chain - Rain" beside "Chain Rain - Realm").
local function characterName()
    local name, slot
    if UnitFullName then
        name, slot = UnitFullName("player")
    end
    name = readable(name) or (UnitName and readable((UnitName("player"))))
    if not name then
        return nil
    end
    local realm = realmName()
    slot = readable(slot)
    if slot and not (realm and squeezeRealm(slot) == realm) then
        name = name .. " " .. slot
    end
    return name, realm
end

-- The key of the character's profile: "First Last - Realm" while the client names a realm; without one,
-- the profile the name already has - under no realm, or under whatever realm it was saved with - and
-- "First Last" for a name never seen. One name, one profile: olderSpellings folds the rest into it.
local function profileKey(chars, name, realm)
    if realm then
        return name .. " - " .. realm
    end
    if type(chars[name]) == "table" then
        return name
    end
    local found
    for key, profile in pairs(chars) do
        if type(profile) == "table" and string.match(key, "^(.-) %- ") == name and (not found or key < found) then
            found = key
        end
    end
    return found or name
end

-- Missing values in `target` are filled from `source`, down into nested tables. Nothing that is already
-- in `target` is overwritten.
local function fillGaps(target, source)
    for field, value in pairs(source) do
        local existing = target[field]
        if existing == nil then
            target[field] = value
        elseif type(existing) == "table" and type(value) == "table" then
            fillGaps(existing, value)
        end
    end
end

-- The spellings the same character was saved under, best first:
--   "First - Last"               the surname taken for the realm: build 70170 before the full key, and again
--                                from 2026-11-23, when the client stopped naming a realm at login;
--   "First Last", "First Last - Any Realm"
--                                the same name under no realm, an unsqueezed realm or another realm: the
--                                game knows a character by its first and last name alone;
--   "Unknown - Realm"            a cold login, the name not known yet when the addon loaded. Every character
--                                that logged in cold shares it, so it goes to the first one to log in after
--                                the update, to fill gaps only.
local function olderSpellings(chars, key, name, realm)
    local found, taken = {}, { [key] = true }
    local function take(other)
        if not taken[other] and type(chars[other]) == "table" then
            taken[other] = true
            found[#found + 1] = other
        end
    end
    local first, last = string.match(name, "^(%S+) (.+)$")
    if first then
        take(first .. " - " .. last)
        take(first .. " - " .. squeezeRealm(last))
    end
    local same = {}
    for other in pairs(chars) do
        if other == name or string.match(other, "^(.-) %- ") == name then
            same[#same + 1] = other
        end
    end
    table.sort(same)
    for _, other in ipairs(same) do
        take(other)
    end
    if realm then
        take("Unknown - " .. realm)
    end
    return found
end

-- The profile of the character logging in, bound at PLAYER_LOGIN: at ADDON_LOADED a cold login does not
-- know the name yet (that is where the "Unknown - Realm" profiles came from). Until then the stand-in from
-- initDB takes any early write; it is folded in here. A profile saved under an older spelling is adopted
-- once: this profile keeps what it has, the older ones fill its gaps and are removed.
local function bindProfile()
    local name, realm = characterName()
    local key = name and profileKey(ns.db.chars, name, realm)
    if not key then
        ns:Log("profile", { key = false, note = "the client did not give the character's name at login" })
        return
    end
    local chars = ns.db.chars
    local adopted = olderSpellings(chars, key, name, realm)
    local cdb = chars[key]
    if type(cdb) ~= "table" then
        cdb = {}
        chars[key] = cdb
    end
    for _, old in ipairs(adopted) do
        fillGaps(cdb, chars[old])
        chars[old] = nil
    end
    if ns.cdb and ns.cdb ~= cdb then
        fillGaps(cdb, ns.cdb)
    end
    cdb.options = cdb.options or {}
    ns.characterKey, ns.cdb = key, cdb
    if #adopted > 0 or not realm then
        ns:Log("profile", { key = key, adopted = adopted, realm = realm or false })
    end
end

local function initDB()
    local bridge = AKForeverBags_SavedStateBridge
    if type(AKForeverBagsDB) ~= "table" then
        AKForeverBagsDB = {}
        ns.savedStateSource = "none (first run, or the client did not load it)"
    elseif type(bridge) == "table" and bridge.table == AKForeverBagsDB then
        ns.savedStateSource = "bridge addon"
    else
        ns.savedStateSource = "client"
    end
    local db = AKForeverBagsDB

    db.schema = db.schema or 1
    db.loads = (db.loads or 0) + 1
    db.chars = db.chars or {}

    ns.db = db
    ns.cdb = { options = {} } -- a stand-in until bindProfile, at PLAYER_LOGIN
end

function ns:GetOption(key)
    local options = ns.cdb and ns.cdb.options
    if options and options.ui == false and STEPPED_BACK[key] ~= nil then
        return STEPPED_BACK[key] -- stepped back: reads as "leave it alone"; the saved value waits
    end
    local value = options and options[key]
    if value == nil then
        return OPTION_DEFAULTS[key]
    end
    return value
end

-- stepped back for another UI: nothing of ours is drawn, docked or re-bound (Labels.lua asks before it draws)
function ns:SteppedBack()
    return ns:GetOption("ui") == false
end

function ns:SetOption(key, value)
    ns.cdb.options[key] = value
    ns:Fire("OPTION_CHANGED", key, value)
end

------------------------------------------------------------------------
-- Slash commands: modules register their own sub-commands
------------------------------------------------------------------------
local commands, commandOrder = {}, {}

function ns:RegisterCommand(name, help, fn)
    commands[name] = { help = help, fn = fn }
    commandOrder[#commandOrder + 1] = name
end

-- the commands about what is on the screen: while stepped back they only save, and say so
local SCREEN_COMMANDS = { on = true, off = true, show = true, hide = true, key = true, order = true, reagents = true, bagbar = true, status = true }

ns:RegisterCommand("ui", "'off': step back for another UI (EllesmereUI, ElvUI, a bag addon) - nothing of AKForeverBags on the screen, the backpack key left alone; the sort with its pins and label groups, labels by the key and the soul shards keep working; 'on' (default) brings everything back as you had it set", function(rest)
    local mode = string.lower(string.match(rest or "", "^%s*(%S*)") or "")
    if mode == "on" or mode == "off" then
        local wanted = mode == "on"
        if (ns:GetOption("ui") ~= false) ~= wanted then
            ns:SetOption("ui", wanted)
        end
        if wanted then
            ns:Print("ui: on - the reagent slots, the bag buttons, the padlock, the label borders and the backpack key are back, as you had them set.")
        else
            ns:Print("ui: off - stepped back for another UI. Nothing of AKForeverBags is on the screen and the backpack key is yours again."
                .. " Still working: '/fbags sort' with the pouch fill, your pins and label groups (the pins and groups need the game's own bag window open: that is where the bottom is read),"
                .. " labels by the key, soul shards. '/fbags ui on' brings everything back.")
        end
        if InCombatLockdown() then
            ns:Print("in combat - what the game protects there is applied when the fight ends.")
        end
    elseif mode == "" then
        ns:Print(ns:SteppedBack() and "ui: off - stepped back for another UI ('/fbags ui on' brings everything back)."
            or "ui: on - '/fbags ui off' steps back for another UI: nothing on the screen, the bag functions kept.")
    else
        ns:Print("usage: /fbags ui on | off")
    end
end)

-- A UI or bag addon that draws the bags itself: ONE line, once per character, naming the command. Nothing
-- is switched by itself - the player may well run such an addon and Blizzard's bags side by side.
local OTHER_UIS = { "EllesmereUI", "ElvUI", "Tukui", "GW2_UI", "NDui", "Baganator", "Bagnon", "AdiBags", "ArkInventory",
    "BetterBags", "Inventorian", "LiteBag", "Sorted", "Combuctor" }

local function hintAtOtherUI()
    local options = ns.cdb and ns.cdb.options
    local isLoaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    if not options or options.uiHinted or options.ui == false or type(isLoaded) ~= "function" then
        return
    end
    for _, addon in ipairs(OTHER_UIS) do
        local ok, loaded = pcall(isLoaded, addon)
        if ok and not ns.IsSecret(loaded) and loaded == true then
            options.uiHinted = true -- (written straight: no module's business)
            ns:Print(addon .. " is loaded. If it draws your bags, '/fbags ui off' makes AKForeverBags step back:"
                .. " nothing of it on the screen, the sort, labels and soul shards kept. (Said once.)")
            return
        end
    end
end

SLASH_AKFOREVERBAGS1 = "/akforeverbags"
SLASH_AKFOREVERBAGS2 = "/fbags"
SLASH_AKFOREVERBAGS3 = "/fbg"
SlashCmdList["AKFOREVERBAGS"] = function(message)
    local name, rest = string.match(message or "", "^%s*(%S*)%s*(.-)%s*$")
    name = string.lower(name or "")
    local command = commands[name]
    if command then
        ns.SafeCall(command.fn, rest or "")
        if SCREEN_COMMANDS[name] and ns:SteppedBack() then
            ns:Print("stepped back for another UI: this setting is kept and nothing is shown. '/fbags ui on' brings it back.")
        end
        return
    end
    ns:Print("v" .. ns.version .. " commands:")
    for _, commandName in ipairs(commandOrder) do
        print("   |cffffd100/fbags " .. commandName .. "|r - " .. commands[commandName].help)
    end
end

------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------
ns:On("ADDON_LOADED", function(_, addonName)
    if addonName ~= ADDON_NAME then
        return
    end
    initDB()
end)

ns:On("PLAYER_LOGIN", function()
    bindProfile()
    ns:Log("login", {
        version = ns.version,
        character = ns.characterKey,
        loads = ns.db and ns.db.loads,
        savedState = ns.savedStateSource,
    })
    ns:Fire("LOGIN")
    ns.SafeCall(hintAtOtherUI)
end)

ns:On("PLAYER_REGEN_ENABLED", function()
    ns:Fire("COMBAT_END")
end)
