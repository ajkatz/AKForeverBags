-- Shards: soul shards that do not fit the soul pouch are deleted - if you ask for it.
--
-- WHY. A warlock's pouch holds the shards worth keeping; every Drain Soul after it is full drops one more
-- into the ordinary bags, until those are full of them (the user, 2026-11-28: "an option to automatically
-- delete soul shards not in my soul pouch").
--
-- WHAT THE CLIENT ALLOWS. Deleting is DeleteCursorItem, and the API docs flag it HasRestrictions (forever
-- branch, build 71139): it only works inside a key press or a click. Called from a bag event it would be a
-- forbidden action - the "blocked" popup with its Disable button. So "automatic" means: a bag event only
-- NOTES the stray shards (and moves one into the pouch while the pouch has room - moving needs no key), and
-- the delete rides the next key you press, whatever the key - a frame of ours hears every key and passes
-- it on untouched (the rider AKForeverAutoInviter uses). '/fbags shards now' does the same once, for a
-- macro: a slash command in a macro runs inside that key press or click too.
--
-- WHAT IS NEVER DELETED. Anything but item 6265; a shard while no bag made for shards is equipped; a shard
-- while such a bag still has a free slot (it goes in there instead); anything while the hand is full or a
-- sort is running; anything the client will not let us read. The item is picked up, the hand is checked to
-- hold exactly a soul shard, and only then deleted - a hand that still holds it afterwards is emptied back
-- into the slot and counted as refused.
--
-- RULES, as everywhere in this addon: no Blizzard Lua is called, nothing of Blizzard's is touched; only
-- the client's own item calls on plain bag and slot numbers. Off by default. Nothing runs on a timer; with
-- the option off the addon registers no key frame at all and a bag update costs one option look-up.
local _, ns = ...

local Shards = {}
ns.Shards = Shards

local SHARD = 6265          -- Soul Shard
local LAST_BAG = 5          -- 0 the backpack, 1-4 the bags, 5 the reagent bag's slot
local MAX_PER_PRESS = 4     -- deletes per key press: one is the rule (a shard arrives alone); the rest is a backlog
local FRESH_AFTER = 1.5     -- the same key down again sooner than this is a held key repeating: no press to the client
local MAX_REFUSALS = 3      -- deletes the client refused on plain key presses before the rider gives up for the session
local MAX_SAME_MOVE = 3     -- tries to put one and the same shard into the pouch before that is given up

Shards.state = "off"
Shards.stats = { deleted = 0, moved = 0, refused = 0, scans = 0, repeats = 0 }
Shards.riderOff = nil       -- why plain key presses are no longer used this session (a macro still works)
Shards.armProblem = nil     -- why the key frame could not be set up

local strays = {}           -- the shards outside the pouch, as of the last scan: bag * 100 + slot
local isPouch = {}          -- [bag] = true: a bag made for shards
local pouchFree = 0         -- free slots in those bags, as of the last scan
local pouchCount = 0
local shardFamily           -- the shard's bag-family bits, read from the client once
local keys, armed           -- the key frame, and whether it listens
local lastDown = {}         -- [key] = when it last went down
local refusedOnKeys = 0
local sameMove, sameMoveTries = nil, 0
local moveInFlight          -- GetTime() of a move into the pouch the client has not landed yet
local announced = false     -- the first delete of the session says so in the chat
local lastAttempt           -- { t, source }: the delete tried last, for a block reported a moment later

local function setState(state)
    if Shards.state ~= state then
        Shards.state = state
        ns:Log("shards", state)
    end
end

------------------------------------------------------------------------
-- Reading. Every answer may be refused or secret; unreadable always means hands off.
------------------------------------------------------------------------
local function ask(fn, ...)
    if type(fn) ~= "function" then
        return nil, nil, false
    end
    local ok, a, b = pcall(fn, ...)
    if not ok or ns.AnySecret(a, b) then
        return nil, nil, false
    end
    return a, b, true
end

local function cursor()
    return ask(GetCursorInfo)
end

local function handIsEmpty()
    local kind, _, readable = cursor()
    return readable and kind == nil
end

local function handHoldsAShard()
    local kind, id = cursor()
    return kind == "item" and id == SHARD
end

local function slotsIn(bag)
    local count = ask(C_Container and C_Container.GetContainerNumSlots, bag)
    return type(count) == "number" and count or 0
end

local function familyOfShard()
    if shardFamily then
        return shardFamily
    end
    if type(bit) ~= "table" or type(bit.band) ~= "function" then
        return nil
    end
    local family = ask(C_Item and C_Item.GetItemFamily, SHARD)
    if type(family) == "number" and family ~= 0 then
        shardFamily = family
    end
    return shardFamily
end

-- Which bags are made for shards, and how much room they have. false = something could not be read.
local function readPouches()
    for bag = 0, LAST_BAG do
        isPouch[bag] = nil
    end
    pouchCount, pouchFree = 0, 0
    local family = familyOfShard()
    local api = C_Container
    if not family or type(api) ~= "table" then
        return true -- a client that knows no bag family for item 6265: there is no pouch to speak of
    end
    for bag = 1, LAST_BAG do
        if slotsIn(bag) > 0 then
            local free, bagFamily, readable = ask(api.GetContainerNumFreeSlots, bag)
            if not readable or type(free) ~= "number" then
                return false
            end
            if type(bagFamily) == "number" and bagFamily ~= 0 and bit.band(bagFamily, family) ~= 0 then
                isPouch[bag] = true
                pouchCount = pouchCount + 1
                pouchFree = pouchFree + free
            end
        end
    end
    return true
end

-- The shards outside the pouch. Item ids only: no table per slot.
local function scan()
    Shards.stats.scans = Shards.stats.scans + 1
    for index = #strays, 1, -1 do
        strays[index] = nil
    end
    if not readPouches() then
        pouchCount, pouchFree = 0, 0
        return setState("the bags could not be read: hands off")
    end
    if pouchCount == 0 then
        return setState("no soul pouch equipped: nothing is deleted")
    end
    local getID = C_Container.GetContainerItemID
    for bag = 0, LAST_BAG do
        if not isPouch[bag] then
            for slot = 1, slotsIn(bag) do
                if ask(getID, bag, slot) == SHARD then
                    strays[#strays + 1] = bag * 100 + slot
                end
            end
        end
    end
    local stillThere = false
    for _, at in ipairs(strays) do
        stillThere = stillThere or at == sameMove
    end
    if not stillThere then
        sameMove, sameMoveTries = nil, 0 -- the shard moved last has left its slot: that move landed
    end
    if #strays == 0 then
        setState("no shard outside the pouch")
    elseif pouchFree > 0 then
        setState("shards outside the pouch, and the pouch has room: they go in")
    else
        setState("shards outside a full pouch: deleted at the next key press")
    end
end

-- an unlocked soul shard in that slot, read this very moment
local function shardAt(bag, slot)
    local info, _, readable = ask(C_Container.GetContainerItemInfo, bag, slot)
    if not readable or type(info) ~= "table" or ns.AnySecret(info.itemID, info.isLocked) then
        return false
    end
    return info.itemID == SHARD and not info.isLocked
end

local function freePouchSlot()
    local getID = C_Container.GetContainerItemID
    for bag = 1, LAST_BAG do
        if isPouch[bag] then
            for slot = 1, slotsIn(bag) do
                local id, _, readable = ask(getID, bag, slot)
                if readable and id == nil then
                    return bag, slot
                end
            end
        end
    end
end

local function emptyTheHand()
    if type(ClearCursor) == "function" then
        pcall(ClearCursor) -- (what was picked up goes back to its slot)
    end
end

-- Pick the shard up - and nothing else: a hand that holds anything but a soul shard is emptied again.
local function pickUp(bag, slot)
    if not shardAt(bag, slot) or not handIsEmpty() then
        return false
    end
    pcall(C_Container.PickupContainerItem, bag, slot)
    if handHoldsAShard() then
        return true
    end
    if not handIsEmpty() then
        emptyTheHand()
    end
    return false
end

------------------------------------------------------------------------
-- Into the pouch while it has room (no key press needed), one shard per bag update
------------------------------------------------------------------------
local function moveOneIn()
    if moveInFlight and GetTime() - moveInFlight < 3 then
        return -- one at a time: until the last one has landed, the pouch slot it is headed for still reads empty
    end
    for _, at in ipairs(strays) do
        local bag, slot = math.floor(at / 100), at % 100
        if shardAt(bag, slot) then
            if sameMove == at then
                sameMoveTries = sameMoveTries + 1
                if sameMoveTries >= MAX_SAME_MOVE then
                    return setState("the pouch has room but would not take a shard: left alone")
                end
            else
                sameMove, sameMoveTries = at, 0
            end
            local toBag, toSlot = freePouchSlot()
            if not toBag or not pickUp(bag, slot) then
                return
            end
            pcall(C_Container.PickupContainerItem, toBag, toSlot)
            if not handIsEmpty() then
                return emptyTheHand() -- the client refused the slot
            end
            Shards.stats.moved = Shards.stats.moved + 1
            moveInFlight = GetTime()
            return
        end
    end
end

------------------------------------------------------------------------
-- The delete: only ever inside a key press or a click
------------------------------------------------------------------------
local function refused(source)
    Shards.stats.refused = Shards.stats.refused + 1
    if source ~= "key" then
        return
    end
    refusedOnKeys = refusedOnKeys + 1
    if refusedOnKeys >= MAX_REFUSALS and not Shards.riderOff then
        Shards.riderOff = "the game refused the delete on plain key presses"
        ns:Print("the game would not delete a soul shard on a plain key press. Put this line into a macro with a spell instead:  /fbags shards now")
    end
end

local function deleteStrays(source)
    if type(DeleteCursorItem) ~= "function" then
        return setState("this client has no DeleteCursorItem")
    end
    local done = 0
    for index = #strays, 1, -1 do
        if done >= MAX_PER_PRESS then
            break
        end
        local at = strays[index]
        local bag, slot = math.floor(at / 100), at % 100
        if pickUp(bag, slot) then
            lastAttempt = { t = GetTime(), source = source }
            local blockedBefore = #ns.blockedActions
            pcall(DeleteCursorItem)
            if not handIsEmpty() or #ns.blockedActions > blockedBefore then
                emptyTheHand()
                return refused(source) -- one refusal says enough for this press
            end
            table.remove(strays, index)
            done = done + 1
            Shards.stats.deleted = Shards.stats.deleted + 1
        end
    end
    if done > 0 and not announced then
        announced = true
        ns:Print("deleted a soul shard that did not fit the soul pouch - from now on without a word. ('/fbags shards off' stops it.)")
    end
end

-- a block the client reports a moment after the call: the popup has been shown, never ask for another
local function onBlocked(event, addonName)
    if addonName ~= ns.name or not lastAttempt or GetTime() - lastAttempt.t > 1 then
        return
    end
    if lastAttempt.source == "key" and event == "ADDON_ACTION_FORBIDDEN" and not Shards.riderOff then
        Shards.riderOff = "the game forbids the delete on plain key presses"
        ns:Print("the game forbids deleting a soul shard on a plain key press - not tried again. Put this line into a macro with a spell instead:  /fbags shards now")
    end
end

ns:On("ADDON_ACTION_FORBIDDEN", onBlocked)
ns:On("ADDON_ACTION_BLOCKED", onBlocked)

local function sortIsRunning()
    local state = ns.Sort and ns.Sort.state
    return state == "filling" or state == "sorting" or state == "pinning"
end

-- One pass. source: "bags" (a bag update: moving only), "key" or "command" (a key press or click: deleting too)
function Shards:Tend(source)
    if #strays == 0 or sortIsRunning() or not handIsEmpty() then
        return
    end
    if pouchFree > 0 then
        return moveOneIn()
    end
    if source == "key" or source == "command" then
        deleteStrays(source)
    end
end

------------------------------------------------------------------------
-- The key rider: every key heard and passed on untouched
------------------------------------------------------------------------
local function onKeyDown(_, key)
    if ns.IsSecret(key) or type(key) ~= "string" then
        key = "?"
    end
    local now = GetTime()
    local last = lastDown[key]
    lastDown[key] = now -- (kept even with nothing to do: a key held since before the shard came is still a repeat)
    if #strays == 0 or Shards.riderOff or not ns:GetOption("shardsAuto") then
        return
    end
    if last and now - last < FRESH_AFTER then
        Shards.stats.repeats = Shards.stats.repeats + 1
        return
    end
    Shards:Tend("key")
end

-- The frame listens only while the option is on. Both switches wait for the end of a fight; a frame that
-- would not confirm that it passes keys on never gets the keyboard (it would swallow every key).
local function arm()
    local wanted = ns:GetOption("shardsAuto") and true or false
    if wanted == (armed or false) or InCombatLockdown() then
        return
    end
    if not wanted then
        keys:EnableKeyboard(false)
        armed = false
        return
    end
    if not keys then
        keys = CreateFrame("Frame", "AKForeverBagsShardKeys", UIParent)
        keys:SetScript("OnKeyDown", function(...)
            ns.SafeCall(onKeyDown, ...)
        end)
        Shards.keys = keys
    end
    local ok = pcall(keys.SetPropagateKeyboardInput, keys, true)
    local passesOn = ok and type(keys.GetPropagateKeyboardInput) == "function" and keys:GetPropagateKeyboardInput() == true
    if not passesOn then
        Shards.armProblem = ok and "the client did not confirm that keys are passed on" or "SetPropagateKeyboardInput failed"
        return
    end
    keys:EnableKeyboard(true)
    armed, Shards.armProblem = true, nil
end

local function refresh()
    arm()
    if ns:GetOption("shardsAuto") then
        scan()
        Shards:Tend("bags")
    else
        for index = #strays, 1, -1 do
            strays[index] = nil
        end
        setState("off")
    end
end

ns:On("BAG_UPDATE_DELAYED", function()
    moveInFlight = nil
    if ns:GetOption("shardsAuto") then
        scan()
        Shards:Tend("bags")
    end
end)

ns:Listen("LOGIN", refresh)
ns:Listen("COMBAT_END", arm)
ns:Listen("OPTION_CHANGED", function(_, key)
    if key == "shardsAuto" then
        Shards.riderOff, refusedOnKeys, sameMove, sameMoveTries = nil, 0, nil, 0
        refresh()
    end
end)

------------------------------------------------------------------------
-- Commands and the report
------------------------------------------------------------------------
function Shards:Describe()
    local auto = ns:GetOption("shardsAuto")
    local text = auto and "on - a soul shard that does not fit your soul pouch is deleted at your next key press"
        or "off - no soul shard is deleted on its own"
    if auto and self.riderOff then
        text = "on, but " .. self.riderOff .. " - use the macro line '/fbags shards now'"
    elseif auto and not armed then
        text = text .. " (the key frame is not set up yet: " .. (self.armProblem or "waiting for the end of the fight") .. ")"
    end
    return text .. ". Now: " .. self.state .. ". This session: " .. self.stats.deleted .. " deleted, "
        .. self.stats.moved .. " put into the pouch."
end

ns:RegisterCommand("shards", "soul shards that do not fit your soul pouch: 'shards on' deletes them at your next key press (off by default; a shard goes into the pouch instead while it has room; nothing is deleted without a soul pouch equipped); 'shards now' does it once - the line for a macro; 'shards' says how things stand", function(rest)
    local word = string.lower(string.match(rest or "", "^%s*(%a*)") or "")
    if word == "on" and ns:GetOption("shardsAuto") then
        -- Said again while it is on: the line sits in a macro and runs with every press. Not a word, the
        -- pass done right here (this is a key press or click), and the key rider's give-up left as it is -
        -- 'off' and 'on' ask for one more try.
        scan()
        Shards:Tend("command")
        return
    elseif word == "on" or word == "off" then
        ns:SetOption("shardsAuto", word == "on")
    elseif word == "now" then -- (silent: this line sits in a macro and runs with every press)
        scan()
        Shards:Tend("command")
        if not ns:GetOption("shardsAuto") then
            for index = #strays, 1, -1 do
                strays[index] = nil -- nothing is kept between presses while the option is off
            end
        end
        return
    end
    ns:Print("soul shards: " .. Shards:Describe())
end)

function Shards:Report()
    local pouches = {}
    for bag = 1, LAST_BAG do
        if isPouch[bag] then
            pouches[#pouches + 1] = bag
        end
    end
    return { auto = ns:GetOption("shardsAuto") and true or false, state = self.state, stats = self.stats,
        strays = #strays, pouches = pouches, pouchFree = pouchFree, shardFamily = shardFamily or "unknown",
        armed = armed and true or false, armProblem = self.armProblem or "none", riderOff = self.riderOff or "no" }
end
