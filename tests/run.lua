-- AKForeverBags scenario tests. Run from the repo root:  lua tests/run.lua
-- Every scenario loads a fresh copy of the addon into the mock client and fails if the addon raised ANY
-- Lua error, did something forbidden in combat, or did one of the things that spread taint into
-- Blizzard's bag code (see tests/wowmock.lua).
package.path = "./tests/?.lua;" .. package.path
local Mock = require("wowmock")

local failures, passed = {}, 0

local function check(condition, message)
    if not condition then
        error(message or "check failed", 2)
    end
end

local function equal(actual, expected, what)
    if actual ~= expected then
        error((what or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function scenario(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok and #Mock.errors > 0 then
        ok, err = false, "addon raised errors:\n      " .. table.concat(Mock.errors, "\n      ")
    end
    if ok and #Mock.forbiddenCalls > 0 then
        ok, err = false, "forbidden in combat: " .. table.concat(Mock.forbiddenCalls, ", ")
    end
    if ok and #Mock.taintViolations > 0 then
        ok, err = false, "taint risk: " .. table.concat(Mock.taintViolations, ", ")
    end
    if ok then
        passed = passed + 1
        Mock.realPrint("  ok    " .. name)
    else
        failures[#failures + 1] = name
        Mock.realPrint("  FAIL  " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
    end
end

local function start(options)
    return Mock.install(options)
end

local function printed(text)
    for _, line in ipairs(Mock.printed) do
        if line:find(text, 1, true) then
            return true
        end
    end
    return false
end

-- Blizzard's grid: cells count from 1 at the bottom right, leftwards, then up; 42 px apart; every button is
-- anchored BOTTOMRIGHT -> the money row's TOPRIGHT at (-column * 42, 4 + row * 42).
local function cellOf(button)
    local point, relativeTo, relativePoint, x, y = button:GetPoint(1)
    if point ~= "BOTTOMRIGHT" or relativeTo ~= ContainerFrameCombinedBags.MoneyFrame or relativePoint ~= "TOPRIGHT" then
        return nil
    end
    local column, row = -x / 42, (y - 4) / 42
    if column ~= math.floor(column) or row ~= math.floor(row) or column < 0 or column > 9 or row < 0 then
        return nil
    end
    return row * 10 + column + 1, column, row
end

local function reagentButtons()
    local bySlot = {}
    for _, button in ipairs(ContainerFrame6.Items) do
        bySlot[button:GetID()] = button
    end
    return bySlot
end

local function anchorOf(frame)
    local point, relativeTo, relativePoint, x, y = frame:GetPoint(1)
    return { point = point, to = relativeTo, toPoint = relativePoint, x = x, y = y }
end

Mock.realPrint("AKForeverBags tests")

scenario("diag: the combined window's header is described - sort button, search box, highest item - and 'absent' when a client lacks them", function()
    local ns = Mock.install()
    SlashCmdList.AKFOREVERBAGS("diag")
    local header = AKForeverBagsDB.diag.header
    check(type(header) == "table", "a header record")
    equal(header.sortButton, "absent", "this mock has no sort button")
    equal(header.searchBox, "absent")

    -- a client that has them: plain rects, read through the same guarded getters
    local function frame(name, left, right, top, bottom, parent)
        return { GetName = function() return name end, IsShown = function() return true end, IsVisible = function() return true end,
            GetParent = function() return parent end, GetLeft = function() return left end, GetRight = function() return right end,
            GetTop = function() return top end, GetBottom = function() return bottom end, GetWidth = function() return right - left end,
            GetFrameStrata = function() return "MEDIUM" end, GetFrameLevel = function() return 3 end,
            GetPoint = function() return "TOPRIGHT", parent, "TOPRIGHT", -9, -34 end }
    end
    -- (the mock's combined frame has no GetName; the client's does, so the stub parent carries one)
    local combined = { GetName = function() return "ContainerFrameCombinedBags" end }
    _G.BagItemAutoSortButton = frame("BagItemAutoSortButton", 300, 330, 700, 670, combined)
    _G.BagItemSearchBox = frame("BagItemSearchBox", 62, 392, 700, 680, combined)
    SlashCmdList.AKFOREVERBAGS("diag")
    header = AKForeverBagsDB.diag.header
    equal(header.sortButton.parent, "ContainerFrameCombinedBags")
    equal(header.sortButton.right, 330)
    equal(header.searchBox.right, 392, "a search box reaching past the button would show here")
    check(type(header.columnsImplied) == "number", "the columns the width implies: " .. tostring(header.columnsImplied))
    _G.BagItemAutoSortButton, _G.BagItemSearchBox = nil, nil
end)
scenario("Open All Bags: the reagent slots continue the bag window's own grid - Blizzard's buttons, only re-anchored, none of the normal slots moved", function()
    local ns = start() -- 56 normal slots: Blizzard fills cells 1-56, so its top row (51-60) has four cells free on the left
    Mock.openAllBags()
    local combined, reagent = ContainerFrameCombinedBags, ContainerFrame6
    equal(ns.Reagents.state, "merged: 12 reagent slots after Blizzard's 56, 1 more row")
    equal(combined:GetHeight(), Mock.combinedHeight() + 42, "the window grew by exactly the one row that was needed")

    local taken = {}
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "normal slot " .. index .. " stands where Blizzard put it")
        taken[index] = "a normal slot"
    end
    local buttons = reagentButtons()
    for slot = 1, 12 do
        local button = buttons[slot]
        local cell = cellOf(button)
        check(cell, "reagent slot " .. slot .. " is on the bag window's grid, anchored like Blizzard's own buttons")
        equal(cell, 56 + (12 - slot + 1), "Blizzard's order goes on: highest slot first, so slot 1 ends up top left")
        check(not taken[cell], "reagent slot " .. slot .. " shares cell " .. cell .. " with " .. tostring(taken[cell]))
        taken[cell] = "reagent slot " .. slot
        equal(button:GetParent(), reagent, "still a child of Blizzard's reagent window")
        equal(button:GetFrameStrata(), "MEDIUM", "its strata is left alone: between two toplevel windows it decides nothing")
    end
    equal(Mock.reagentSlotsSeen(), 12, "and the player can see them: in front of the bag window")
    for cell = 1, 68 do
        check(taken[cell], "no hole in the grid at cell " .. cell)
    end
    local _, column1, row1 = cellOf(buttons[1])
    local _, column12, row12 = cellOf(buttons[12])
    equal(row12, 5); equal(column12, 6, "reagent slot 12 sits right next to Blizzard's last normal slot (top row, column 5)")
    equal(row1, 6); equal(column1, 7, "reagent slot 1: the new top row")

    local parked = anchorOf(reagent)
    equal(parked.to, UIParent); equal(parked.toPoint, "BOTTOMLEFT"); check(parked.x < 0, "Blizzard's reagent window: off the screen, still open")
    equal(reagent:IsShown(), true)

    Mock.advance(5) -- (nothing is scheduled: nothing happens)
    equal(combined:GetHeight(), Mock.combinedHeight() + 42)
end)

scenario("/fbags order top mirrors the grid - the backpack top left as before build 70291 - after every layout of Blizzard's; bottom is Blizzard's own; the reagent slots follow either way", function()
    local ns = start()
    Mock.openAllBags()
    local combined = ContainerFrameCombinedBags
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "by default every normal slot stands where Blizzard put it")
    end
    equal(ns.Reagents.order, "bottom")
    SlashCmdList.AKFOREVERBAGS("order top")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), 56 + 1 - index, "mirrored: normal slot " .. index)
    end
    equal(ns.Reagents.order, "top")
    local buttons = reagentButtons()
    equal(cellOf(buttons[12]), 57, "the reagent slots still continue after the last of Blizzard's cells")
    equal(cellOf(buttons[1]), 68)
    -- Blizzard lays the window out again (a bag swap, a reopening): mirrored again at once
    Mock.openAllBags()
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), 56 + 1 - index, "mirrored again after Blizzard's layout: slot " .. index)
    end
    -- and back
    SlashCmdList.AKFOREVERBAGS("order bottom")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "Blizzard's order again: slot " .. index)
    end
    equal(ns:GetOption("order"), "bottom")
    SlashCmdList.AKFOREVERBAGS("order sideways")
    equal(ns:GetOption("order"), "bottom", "a word that is neither changes nothing")
    equal(#Mock.errors, 0)
end)

scenario("the colour is on the SLOTS: one tinted slot background behind every reagent slot, ours, none on Blizzard's buttons", function()
    start()
    Mock.openAllBags()
    local frame = AKForeverBagsReagentSlots
    equal(frame:GetParent(), ContainerFrameCombinedBags, "our frame is a child of the bag window: comes, goes and scales with it")
    equal(frame:IsShown(), true)
    equal(#frame.slots, 12)
    local buttons = reagentButtons()
    for index, slot in ipairs(frame.slots) do
        local button = buttons[12 - index + 1]
        local at, art = anchorOf(button), anchorOf(slot.art)
        equal(art.to, at.to); equal(art.x, at.x); equal(art.y, at.y, "the slot art stands exactly behind its button")
        check(slot.art.__texture:find("UI-Bag-Components", 1, true), "Blizzard's own slot art ...")
        check(slot.art.__vertexColor[2] > slot.art.__vertexColor[1], "... in another colour")
        equal(slot.art:IsShown(), true); equal(slot.rim:IsShown(), true)
        local rim = anchorOf(slot.rim)
        equal(rim.x, at.x + 2); equal(rim.y, at.y - 2); equal(slot.rim:GetWidth(), 41, "a thin rim that still shows around an item")
    end
    -- (that nothing was created on or written to Blizzard's buttons is what the taint check of every scenario says)

    Mock.state.reagentSlots = 8 -- a smaller reagent bag next time: the spare backgrounds go away
    Mock.closeAllBags(); Mock.openAllBags()
    equal(frame.slots[8].art:IsShown(), true); equal(frame.slots[9].art:IsShown(), false)
end)

scenario("the window's own height is never lost: full top row, a bag swapped while open, the backpack alone, no room needed at all", function()
    local ns = start({ bagSlots = 60 }) -- Blizzard's top row is full: the reagent slots start a row of their own
    Mock.openAllBags()
    local combined = ContainerFrameCombinedBags
    equal(ns.Reagents.state, "merged: 12 reagent slots after Blizzard's 60, 2 more rows")
    equal(combined:GetHeight(), Mock.combinedHeight() + 84)
    equal(cellOf(reagentButtons()[12]), 61, "the first cell of the new row: bottom right of it")

    local before = Mock.combinedHeight()
    Mock.resizeBags(70) -- one more row of normal slots: Blizzard sizes and lays out the window again
    equal(Mock.combinedHeight(), before + 42)
    equal(combined:GetHeight(), Mock.combinedHeight() + 84, "ours on top of the NEW height - not the old one, not twice")
    equal(cellOf(reagentButtons()[12]), 71, "and the reagent slots moved on behind the new normal slots")

    Mock.closeAllBags()
    equal(ns.Reagents.state, "bags closed")
    Mock.openBackpack() -- the backpack button: the combined window alone
    equal(combined:GetHeight(), Mock.combinedHeight(), "no reagent window open: Blizzard's height")
    equal(ns.Reagents.state, "the reagent bag is not open")
    check(not AKForeverBagsReagentSlots:IsShown())

    ns = start({ bagSlots = 52, reagentSlots = 8 }) -- eight free cells in Blizzard's top row: they fit in
    Mock.openAllBags()
    equal(ns.Reagents.state, "merged: 8 reagent slots after Blizzard's 52, no extra row")
    equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight(), "not a pixel taller")

    -- the height is always worked out from the window: nothing of Blizzard's is hooked or run for it
    ns = start({ noSizeMethod = true })
    equal(ns.Reagents.hooks.size, false)
    for _ = 1, 3 do
        Mock.openAllBags()
        equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight() + 42, "never added twice")
        Mock.advance(3)
        equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight() + 42)
        Mock.closeAllBags()
    end
end)

scenario("/fbags hide puts the reagent slots away (the bag window looks stock) - remembered next session; show brings them back", function()
    local ns = start()
    Mock.openAllBags()
    local combined, reagent = ContainerFrameCombinedBags, ContainerFrame6
    SlashCmdList.AKFOREVERBAGS("hide")
    equal(ns:GetOption("reagentsShown"), false)
    equal(ns.Reagents.state, "merged, reagent slots put away (/fbags show)")
    equal(combined:GetHeight(), Mock.combinedHeight())
    check(not AKForeverBagsReagentSlots:IsShown(), "no coloured slot backgrounds left behind")
    for slot, button in pairs(reagentButtons()) do
        equal(anchorOf(button).to, reagent, "slot " .. slot .. " is back inside the (parked) reagent window")
        equal(button:GetFrameStrata(), "MEDIUM")
    end
    equal(anchorOf(reagent).to, UIParent, "which stays off the screen")

    SlashCmdList.AKFOREVERBAGS("show")
    equal(ns.Reagents.state, "merged: 12 reagent slots after Blizzard's 56, 1 more row")
    equal(cellOf(reagentButtons()[1]), 68)

    local db = { chars = { ["Purrdee - TestRealm"] = { options = { reagentsShown = false } } } }
    ns = start({ db = db, bridge = { table = db } })
    equal(ns.savedStateSource, "bridge addon")
    Mock.openAllBags()
    equal(ns.Reagents.state, "merged, reagent slots put away (/fbags show)", "remembered over a logout")
    equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight())
end)

scenario("the backpack key opens the reagent bag too - through Blizzard's own Open All Bags command, never through us", function()
    local ns, state = start()
    equal(Mock.commandFor("B"), "OPENALLBAGS", "an override binding: the key press runs Blizzard's ToggleAllBags()")
    equal(Mock.commandFor("SHIFT-B"), "OPENALLBAGS")
    Mock.pressKey("B")
    equal(ns.Reagents.moved, 12)
    Mock.pressKey("B")
    equal(ContainerFrameCombinedBags:IsShown(), false); equal(ContainerFrame6:IsShown(), false)

    SlashCmdList.AKFOREVERBAGS("key off")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "left alone")
    Mock.setCombat(true)
    SlashCmdList.AKFOREVERBAGS("key on")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "changing bindings is protected in a fight")
    check(printed("applied when the fight ends"))
    Mock.setCombat(false)
    equal(Mock.commandFor("B"), "OPENALLBAGS")

    state.bindings = { N = "TOGGLEBACKPACK" } -- the player rebinds the backpack
    Mock.fire("UPDATE_BINDINGS")
    equal(Mock.commandFor("N"), "OPENALLBAGS"); equal(Mock.commandFor("B"), nil)
    SlashCmdList.AKFOREVERBAGS("off")
    equal(Mock.commandFor("N"), "TOGGLEBACKPACK", "merge off: the key is the player's again")

    start({ reagentSlots = 0 })
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "no reagent bag: key untouched")
    -- the setting unreadable (a secret): hands off
    ns, state = start({ separateBags = true })
    state.cvars.combinedBags = Mock.SECRET
    Mock.fire("CVAR_UPDATE", "combinedBags")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "combinedBags unreadable: key untouched")
end)

scenario("separate bag windows: the backpack key opens every bag, not the backpack alone (no F12 needed) - with or without a reagent bag or the merge; /fbags key off leaves it alone", function()
    local ns, state = start({ separateBags = true })
    equal(Mock.commandFor("B"), "OPENALLBAGS", "Blizzard's Open All Bags: every bag window")
    start({ separateBags = true, reagentSlots = 0 })
    equal(Mock.commandFor("B"), "OPENALLBAGS", "no reagent bag needed")
    ns, state = start({ separateBags = true })
    SlashCmdList.AKFOREVERBAGS("off")
    equal(Mock.commandFor("B"), "OPENALLBAGS", "the merge off: nothing to merge in this view anyway")
    SlashCmdList.AKFOREVERBAGS("key off")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "key off: the player's own key")
    SlashCmdList.AKFOREVERBAGS("key on")
    equal(Mock.commandFor("B"), "OPENALLBAGS")
    -- the player switches the view in the bag window's menu: follows, both ways
    ns, state = start({ reagentSlots = 0 })
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "combined, no reagent bag: untouched")
    C_CVar.SetCVar("combinedBags", "0")
    equal(Mock.commandFor("B"), "OPENALLBAGS", "switched to separate bags")
    C_CVar.SetCVar("combinedBags", "1")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "and back")
    equal(#Mock.errors, 0, Mock.errors[1])
end)

scenario("the backpack button closes only the combined window: no reagent slots are left floating on the screen", function()
    local ns = start()
    Mock.openAllBags()
    Mock.closeBackpackOnly()
    equal(ns.Reagents.state, "bags closed")
    for slot, button in pairs(reagentButtons()) do
        equal(anchorOf(button).to, ContainerFrame6, "slot " .. slot .. " went back into the reagent window")
        equal(button:GetFrameStrata(), "MEDIUM")
    end
    equal(anchorOf(ContainerFrame6).to, ContainerFrameContainer, "which stands where Blizzard just put it - on the screen")
end)

scenario("/fbags off undoes everything that is ours; on brings it back", function()
    local ns = start()
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("off")
    equal(ns.Reagents.state, "switched off")
    equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight())
    check(not AKForeverBagsReagentSlots:IsShown())
    equal(anchorOf(reagentButtons()[1]).to, ContainerFrame6)
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK")
    check(printed("Close and open your bags once"))
    Mock.closeAllBags(); Mock.openAllBags()
    equal(anchorOf(ContainerFrame6).to, ContainerFrameCombinedBags, "stock: Blizzard's reagent window next to the combined one")
    equal(anchorOf(reagentButtons()[1]).to, ContainerFrame6, "and its buttons where Blizzard laid them out")

    SlashCmdList.AKFOREVERBAGS("on")
    equal(ns.Reagents.moved, 12)
    SlashCmdList.AKFOREVERBAGS("status")
    check(printed("merged: 12 reagent slots"))
    SlashCmdList.AKFOREVERBAGS("")
    check(printed("/fbags hide"))
end)

scenario("a secret answer from one of Blizzard's frames, or a grid we do not know (gamepad layout), means hands off", function()
    local ns, state = start()
    state.secretGetters.IsShown = true
    Mock.touched = {}
    Mock.openAllBags()
    equal(ns.Reagents.state, "unreadable - left alone")
    equal(#Mock.touched, 0, "nothing of Blizzard's was touched: " .. table.concat(Mock.touched, ", "))
    equal(anchorOf(reagentButtons()[1]).to, ContainerFrame6)

    ns, state = start()
    state.secretGetters.GetID = true -- which bag is in that window? which slot is that button?
    Mock.touched = {}
    Mock.openAllBags()
    equal(ns.Reagents.state, "unreadable - left alone")
    equal(#Mock.touched, 0, table.concat(Mock.touched, ", "))

    ns, state = start()
    state.secretGetters.GetPoint = true -- where do Blizzard's own buttons stand?
    Mock.touched = {}
    Mock.openAllBags()
    equal(ns.Reagents.state, "the bag window's grid is not one we know - left alone")
    equal(#Mock.touched, 0, table.concat(Mock.touched, ", "))

    ns = start({ gamepadLayout = true })
    Mock.touched = {}
    Mock.openAllBags()
    equal(ns.Reagents.state, "the bag window's grid is not one we know - left alone")
    equal(#Mock.touched, 0, table.concat(Mock.touched, ", "))
    equal(anchorOf(ContainerFrame6).to, ContainerFrameCombinedBags, "Blizzard's reagent window stays where Blizzard put it")

    ns, state = start()
    state.secretGetters.GetHeight = true
    Mock.openAllBags()
    equal(ns.Reagents.state, "unreadable - left alone")
    equal(anchorOf(reagentButtons()[1]).to, ContainerFrame6, "no window height, no extra row - and no buttons moved into nothing")
end)

scenario("combat: bag frames are arranged in a fight because they are not protected; if they ever are, it waits", function()
    local ns = start()
    Mock.setCombat(true)
    Mock.openAllBags()
    equal(ns.Reagents.moved, 12)
    Mock.setCombat(false)

    ns = start({ protectedBags = true })
    Mock.setCombat(true)
    Mock.touched = {}
    Mock.openAllBags()
    equal(ns.Reagents.state, "waiting for the end of the fight")
    equal(#Mock.touched, 0, table.concat(Mock.touched, ", "))
    Mock.setCombat(false)
    equal(ns.Reagents.moved, 12)
end)

scenario("nothing to merge: separate bag windows, no reagent bag, a client without these windows - no error, nothing touched", function()
    local ns = start({ separateBags = true })
    Mock.advance(5)
    equal(ns.Reagents.state, "bags closed")

    ns = start({ reagentSlots = 0 })
    Mock.touched = {}
    Mock.openAllBags()
    equal(ns.Reagents.state, "no reagent bag: the backpack alone")
    equal(#Mock.touched, 0, table.concat(Mock.touched, ", "))

    ns = start({ reagentSlots = 37 }) -- a big one: 4 cells of Blizzard's top row + 33 -> 4 more rows
    Mock.openAllBags()
    equal(ns.Reagents.state, "merged: 37 reagent slots after Blizzard's 56, 4 more rows")
    equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight() + 4 * 42)

    ns = start({ noBagWindows = true })
    Mock.advance(5)
    equal(ns.Reagents.state, "this client has no combined bag window / reagent window")
end)

scenario("the bag bar's reagent bag button stays Blizzard's: nothing of ours covers it (the bag can be picked up, swapped, unequipped); a click hides the reagent slots, the next brings them back", function()
    local ns = start()
    Mock.openAllBags()
    for _, frame in ipairs(Mock.frames) do
        check(frame.__allPoints ~= CharacterReagentBag0Slot, "a frame of the addon lies over Blizzard's reagent bag button: " .. tostring(frame.__name))
    end
    equal(Mock.clickReagentBagButton(), "Blizzard's button toggled the reagent bag")
    equal(ns.Reagents.state, "the reagent bag is not open")
    equal(ns.Reagents.moved, 0); check(not AKForeverBagsReagentSlots:IsShown(), "no green slots left behind")
    equal(ContainerFrameCombinedBags:GetHeight(), Mock.combinedHeight(), "and the bag window is Blizzard's size again")
    equal(Mock.clickReagentBagButton(), "Blizzard's button toggled the reagent bag")
    equal(ns.Reagents.moved, 12, "a second click brings them back")
    equal(Mock.reagentSlotsSeen(), 12, "in front of the bag window")

    ns = start({ stockBagBar = true }) -- Blizzard's bag bar in its own place ('/fbags bagbar show'): the same
    Mock.openAllBags()
    equal(Mock.clickReagentBagButton(), "Blizzard's button toggled the reagent bag")
    equal(ns.Reagents.moved, 0)
end)

-- THE bug of 2026-09-20. Two toplevel windows = two drawing units; the one raised last is in front, whatever
-- the strata or level of the frames in them; a mouse button going down on anything in a unit raises it.
for _, order in ipairs({
    { eventBeforeRaise = false, name = "the client raises, then tells us" },
    { eventBeforeRaise = true, name = "the client tells us, then raises" },
}) do
    scenario("the key ring bug: a mouse button on anything in the bag window must not leave that window in front of the reagent slots (" .. order.name .. ")", function()
        local ns = start({ eventBeforeRaise = order.eventBeforeRaise })
        Mock.openAllBags()
        equal(Mock.reagentSlotsSeen(), 12, "right after Open All Bags: Blizzard's own frame:Raise() has the reagent window's unit in front")
        local before = ns.Reagents.raises

        Mock.clickKeyRing() -- showKeyring = 0: no window opens, not one line of Blizzard's Lua changes anything - only the press
        Mock.advance(0.01)
        equal(Mock.reagentSlotsSeen(), 12, "the key ring (docked into the bag window by this addon: part of its unit)")
        check(ns.Reagents.raises > before, "by raising the reagent window the way Blizzard's code does when it opens")
        equal(ns.Reagents.state, "merged: 12 reagent slots after Blizzard's 56, 1 more row")

        Mock.clickInBagWindow(3)
        Mock.advance(0.01)
        equal(Mock.reagentSlotsSeen(), 12, "a click on a normal item")

        Mock.holdInBagWindow(7) -- a drag starts: the button stays down, no release to help
        Mock.advance(0.01)
        equal(Mock.reagentSlotsSeen(), 12, "a held button: the reagent slots are there to be dropped on")
        Mock.releaseMouse()
        Mock.advance(0.01)

        local raises = ns.Reagents.raises
        Mock.clickReagentSlot(1) -- the press raises the reagent window's own unit: nothing for us to do
        Mock.advance(0.01)
        equal(Mock.reagentSlotsSeen(), 12)
        equal(ns.Reagents.raises, raises, "a press on a reagent slot itself needs no help")

        Mock.advance(10)
        equal(ns.Reagents.raises, raises, "and nothing is raised while nothing happens (a window the player put over the bags stays there)")
    end)
end

scenario("the bags opened the other way round (reagent bag first, then the backpack): the reagent slots still end up in front", function()
    local ns = start()
    equal(Mock.clickReagentBagButton(), "Blizzard's button toggled the reagent bag", "bags closed: no guard, the button is Blizzard's")
    equal(ns.Reagents.state, "bags closed")
    Mock.openBackpack() -- shown and raised AFTER the reagent window: the combined window's unit is in front ...
    equal(ns.Reagents.moved, 12)
    equal(Mock.reagentSlotsSeen(), 12, "... until the merge brings the reagent window forward")
    Mock.resizeBags(52) -- a bag swapped while open: Blizzard generates the combined window again - Show, Raise, layout
    equal(Mock.reagentSlotsSeen(), 12, "whenever Blizzard has laid out (and raised) a bag window, too")
end)

scenario("a stock bag bar is not part of the bag window: a click on its key ring raises nothing, and nothing is done", function()
    local ns = start({ stockBagBar = true })
    Mock.openAllBags()
    local raises = ns.Reagents.raises
    Mock.clickKeyRing()
    Mock.advance(0.01)
    equal(ns.Reagents.raises, raises)
    equal(Mock.reagentSlotsSeen(), 12)
end)

scenario("always smooth: no timer, no ticker, no polling - the addon only runs when something happened", function()
    local ns = start()
    equal(#Mock.timers, 0, "nothing scheduled after login")
    Mock.openAllBags()
    equal(ns.Reagents.moved, 12)
    equal(#Mock.timers, 0, "nothing scheduled while the bags are open")
    Mock.clickInBagWindow(2)
    Mock.advance(0.01)
    equal(#Mock.timers, 0, "a click's one deferred raise is gone a frame later")
    Mock.closeAllBags()
    Mock.advance(30)
    equal(#Mock.timers, 0)

    -- the bag window raised by a way we did not see (no press, no layout): the next press anywhere in it heals
    Mock.openAllBags()
    Mock.raiseBagWindowBehindOurBack()
    equal(Mock.reagentSlotsSeen(), 0)
    Mock.clickInBagWindow(1)
    Mock.advance(0.01)
    equal(Mock.reagentSlotsSeen(), 12)
end)

scenario("combat: should the bag windows ever be protected, nothing is raised in a fight - the end of the fight does it", function()
    local ns = start({ protectedBags = true })
    Mock.openAllBags()
    equal(Mock.reagentSlotsSeen(), 12)
    Mock.setCombat(true)
    local raises = ns.Reagents.raises
    Mock.clickKeyRing()
    Mock.advance(1)
    equal(ns.Reagents.raises, raises, "hands off (the scenario fails on any call on a protected frame in combat)")
    equal(Mock.reagentSlotsSeen(), 0)
    Mock.setCombat(false)
    equal(Mock.reagentSlotsSeen(), 12, "wanted all along: done when the fight ends")

    ns = start({ protectedContainer = true }) -- only the windows' full-screen parent: it is left alone in a fight ...
    Mock.openAllBags()
    Mock.setCombat(true)
    Mock.clickKeyRing()
    Mock.advance(0.01)
    equal(Mock.reagentSlotsSeen(), 12, "... and the reagent window itself is raised, as Blizzard's code does")
    Mock.setCombat(false)
end)

scenario("/fbags show while the bag window is in front (clicked while the slots were put away): they come up in front of it", function()
    local ns = start()
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("hide")
    local raises = ns.Reagents.raises
    Mock.clickInBagWindow(2)
    Mock.advance(0.01)
    equal(ns.Reagents.raises, raises, "nothing of ours in the bag window: nothing is raised")
    SlashCmdList.AKFOREVERBAGS("show")
    equal(ns.Reagents.moved, 12)
    equal(Mock.reagentSlotsSeen(), 12)
end)


scenario("the performance promise, as budgets: idle costs nothing, a click only raises, a layout pass only runs when Blizzard laid out", function()
    local ns = start()
    local passes = 0
    local realApply = ns.Reagents.Apply
    ns.Reagents.Apply = function(...) passes = passes + 1; return realApply(...) end
    local function cost(action)
        local reads, writes, before = Mock.reads, #Mock.touched, passes
        action()
        local touched = {}
        for i = writes + 1, #Mock.touched do touched[#touched + 1] = Mock.touched[i] end
        return { reads = Mock.reads - reads, writes = touched, passes = passes - before }
    end

    local open = cost(Mock.openAllBags)
    equal(ns.Reagents.moved, 12)
    check(open.passes <= 2, "opening the bags: " .. open.passes .. " layout passes (one per window Blizzard laid out)")
    check(open.reads <= 120, "opening the bags: " .. open.reads .. " reads of Blizzard's frames (budget 120)")

    for _, click in ipairs({ { "an item", function() Mock.clickInBagWindow(3) end }, { "the key ring", Mock.clickKeyRing },
        { "a held button (drag)", function() Mock.holdInBagWindow(5); Mock.advance(0.02); Mock.releaseMouse() end } }) do
        local spent = cost(function() click[2](); Mock.advance(0.02) end)
        equal(spent.passes, 0, "a click on " .. click[1] .. " runs no layout pass")
        check(spent.reads <= 16, "a click on " .. click[1] .. ": " .. spent.reads .. " reads (budget 16)")
        for _, what in ipairs(spent.writes) do
            check(what:find("^Raise "), "a click on " .. click[1] .. " only raises - it did: " .. what)
        end
        equal(Mock.reagentSlotsSeen(), 12, "and the slots are in front after a click on " .. click[1])
    end

    local idle = cost(function() Mock.advance(120) end)
    equal(idle.reads, 0, "two minutes with the bags open: not one read"); equal(#idle.writes, 0); equal(idle.passes, 0); equal(#Mock.timers, 0)
    Mock.closeAllBags()
    idle = cost(function() Mock.advance(120) end)
    equal(idle.reads, 0, "two minutes with the bags closed: not one read"); equal(#idle.writes, 0); equal(idle.passes, 0)

    -- a press whose deferred raise finds the bags closed again: nothing is touched
    Mock.openAllBags()
    Mock.holdInBagWindow(1)
    Mock.closeAllBags()
    local late = cost(function() Mock.advance(0.02) end)
    equal(#late.writes, 0, "the bags were closed within the same frame: " .. table.concat(late.writes, ", "))

    -- the gauge of /fbags diag counts what was done
    equal(ns.Reagents.work.layoutPasses, passes + 1, "(+1: the pass at login, before the counter of this scenario)")
    check(ns.Reagents.work.raisesOnClicks >= 6)
    SlashCmdList.AKFOREVERBAGS("diag")
    equal(AKForeverBagsDB.diag.work.layoutPasses, ns.Reagents.work.layoutPasses)
    check(type(AKForeverBagsDB.diag.performance) == "table", "and the report asks the client what the addon costs")
end)

scenario("the bag buttons are docked under the bag window - that is where a bag gets swapped - with the raw methods; Edit Mode has it while open; show / hide / window", function()
    local ns = start()
    local window = ContainerFrameCombinedBags
    local function anchor() return { BagsBar:GetPoint(1) } end
    equal(BagsBar:GetParent(), window, "a child of the combined bag window: shows and hides with your bags by itself")
    equal(anchor()[1], "TOPRIGHT"); equal(anchor()[2], window); equal(anchor()[3], "BOTTOMRIGHT", "hanging under its right end")
    -- Blizzard keeps 85 px free under the first bag window (CONTAINER_OFFSET_Y); the bar is 45 high
    check(anchor()[5] <= 0 and 45 - anchor()[5] <= 85, "fits between the window and the screen edge")
    equal(ns.BagBar.state, "docked on the bag window")
    equal(#Mock.timers, 0, "and no timer for it")
    check(ns.BagBar.hooks.UpdateContainerFrameAnchors and ns.BagBar.hooks.ContainerFrame_SetFullScreenFrame, "re-applied from Blizzard's own layout paths")

    Mock.asBlizzard(function() -- Edit Mode re-applies its own anchor with a layout
        BagsBar:ClearAllPoints()
        BagsBar:SetPoint("BOTTOMLEFT", MicroMenuContainer, "BOTTOMRIGHT", 7, -4)
    end)
    Mock.fire("EDIT_MODE_LAYOUTS_UPDATED")
    equal(anchor()[2], window, "docked again")

    EditModeManagerFrame.editModeActive = true
    Mock.asBlizzard(function() -- the player drags it in Edit Mode
        BagsBar:ClearAllPoints()
        BagsBar:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMRIGHT", -30, 40)
    end)
    Mock.openAllBags(); Mock.closeAllBags()
    equal(anchor()[2], UIParent, "hands off while Edit Mode is open")
    EditModeManagerFrame.editModeActive = false
    Mock.fire("EDIT_MODE_LAYOUTS_UPDATED")
    equal(anchor()[2], window, "and docked again afterwards")

    SlashCmdList.AKFOREVERBAGS("bagbar show")
    equal(BagsBar:GetParent(), UIParent, "Blizzard's place ...")
    equal(anchor()[2], UIParent); equal(anchor()[4], -30, "... which is where Edit Mode last had it, not where it was at login")
    equal(anchor()[5], 40)
    SlashCmdList.AKFOREVERBAGS("bagbar hide")
    equal(BagsBar:GetParent(), AKForeverBagsHidden)
    SlashCmdList.AKFOREVERBAGS("bagbar window")
    equal(BagsBar:GetParent(), window)
    SlashCmdList.AKFOREVERBAGS("bagbar sideways")
    check(printed("usage: /fbags bagbar"))
    -- (the harness fails a scenario if Edit Mode's SetPoint overrides ever ran from addon code)
end)

scenario("the docked bag bar folds away behind a little arrow on the bag window - and stays folded next session", function()
    local ns = start()
    local window, arrow = ContainerFrameCombinedBags, AKForeverBagsBagBarToggle
    check(arrow, "the arrow exists while the bar is docked")
    equal(arrow:GetParent(), window, "a child of the bag window: comes and goes with it")
    equal(arrow:IsShown(), true)
    local barX, arrowX = select(4, BagsBar:GetPoint(1)), select(4, arrow:GetPoint(1))
    check(barX < arrowX, "the bar hangs to the LEFT of the arrow, not under it")

    Mock.runScript(arrow, "OnClick")
    equal(ns:GetOption("bagBarShown"), false)
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "folded away")
    equal(arrow:IsShown(), true, "the arrow stays: that is how it comes back")
    Mock.openAllBags(); Mock.closeAllBags()
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "a bag layout respects it")
    Mock.runScript(arrow, "OnClick")
    equal(BagsBar:GetParent(), window)

    SlashCmdList.AKFOREVERBAGS("bagbar fold")
    equal(BagsBar:GetParent(), AKForeverBagsHidden)
    SlashCmdList.AKFOREVERBAGS("bagbar hide")
    equal(arrow:IsShown(), false, "no arrow when the bag bar is switched off altogether")
    SlashCmdList.AKFOREVERBAGS("bagbar window")
    equal(arrow:IsShown(), true)

    local db = { chars = { ["Purrdee - TestRealm"] = { options = { bagBarShown = false } } } }
    start({ db = db, bridge = { table = db } })
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "remembered over a logout")
    equal(AKForeverBagsBagBarToggle:IsShown(), true)
end)

scenario("a full-screen panel: Blizzard moves bag bar and bag window onto it - the bar is docked again at once, and 'show' leaves it there", function()
    local ns = start()
    local panel = CreateFrame("Frame", nil, UIParent)
    Mock.asBlizzard(function() ContainerFrame_SetFullScreenFrame(panel) end) -- Blizzard opens a full-screen panel
    equal(ContainerFrameCombinedBags:GetParent(), panel)
    equal(BagsBar:GetParent(), ContainerFrameCombinedBags, "docked again at once: it would float over the panel otherwise")
    Mock.asBlizzard(ContainerFrame_ClearFullScreenFrame)
    equal(BagsBar:GetParent(), ContainerFrameCombinedBags)

    SlashCmdList.AKFOREVERBAGS("bagbar show")
    equal(BagsBar:GetParent(), UIParent)
    Mock.asBlizzard(function() ContainerFrame_SetFullScreenFrame(panel) end) -- Blizzard opens a full-screen panel
    equal(BagsBar:GetParent(), panel, "Blizzard's own move is not ours to undo")
    Mock.asBlizzard(ContainerFrame_ClearFullScreenFrame)
    equal(BagsBar:GetParent(), UIParent)
    local _ = ns
end)

scenario("separate bag windows (no combined view): the bag bar shows in Blizzard's place while a bag is open - driven by the bag layouts, no poll", function()
    local ns = start({ separateBags = true })
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "no bag open: out of the way")
    equal(ns.BagBar.state, "hidden (no bag open)")
    Mock.clickReagentBagButton() -- opens the reagent bag's window: Blizzard lays out
    equal(BagsBar:GetParent(), UIParent, "a bag is open: there it is")
    equal((select(2, BagsBar:GetPoint(1))), MicroMenuContainer, "where Blizzard had it")
    Mock.clickReagentBagButton() -- closes it again
    equal(BagsBar:GetParent(), AKForeverBagsHidden)
    equal(#Mock.timers, 0, "no poll")

    C_CVar.SetCVar("combinedBags", "1") -- the player switches to the combined view (the bag window's own menu)
    equal(BagsBar:GetParent(), ContainerFrameCombinedBags)
    C_CVar.SetCVar("combinedBags", "0")
    Mock.clickReagentBagButton()
    equal(BagsBar:GetParent(), UIParent, "and back")
    equal((select(2, BagsBar:GetPoint(1))), MicroMenuContainer, "with Blizzard's anchor, not ours")
end)

scenario("never docked while Blizzard's own action bars are on the screen (the main bar's end cap hangs on it); a secret answer means hands off; combat", function()
    local ns = start({ stockActionBars = true })
    equal(BagsBar:GetParent(), UIParent, "Blizzard's bars are on the screen: the bar stays in Blizzard's place")
    equal(ns.BagBar.state, "Blizzard's place (its action bars are on the screen)")
    Mock.asBlizzard(function() MainActionBar:Hide() end) -- an action bar addon parks them
    Mock.openAllBags(); Mock.closeAllBags()
    equal(BagsBar:GetParent(), ContainerFrameCombinedBags, "parked: docked")

    ns = start()
    rawset(BagsBar, "GetPoint", function() return Mock.SECRET end)
    SlashCmdList.AKFOREVERBAGS("bagbar hide")
    equal(ns.BagBar.state, "unreadable - left alone")
    equal(BagsBar:GetParent(), ContainerFrameCombinedBags, "nothing done")

    ns = start()
    Mock.setCombat(true)
    SlashCmdList.AKFOREVERBAGS("bagbar hide")
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "not a protected frame: it may be moved in a fight")
    BagsBar.__protected = true -- (if it ever is one)
    SlashCmdList.AKFOREVERBAGS("bagbar show")
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "protected: wait for the end of the fight")
    Mock.setCombat(false)
    equal(BagsBar:GetParent(), UIParent)
    SlashCmdList.AKFOREVERBAGS("bagbar")
    check(printed("bag buttons: show"))
end)

scenario("diagnostics and logout run; the report is SavedVariables-safe and holds no frame", function()
    local ns = start()
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("diag")
    Mock.fire("PLAYER_LOGOUT")
    local report = AKForeverBagsDB.diag
    local function assertPlain(value, path)
        local kind = type(value)
        if kind == "table" then
            check(getmetatable(value) == nil, path .. ": a frame (or other object) got into the report")
            for k, v in pairs(value) do
                check(type(k) == "string" or type(k) == "number", path .. ": bad key type " .. type(k))
                assertPlain(v, path .. "." .. tostring(k))
            end
        else
            check(kind == "string" or kind == "number" or kind == "boolean", path .. ": " .. kind)
        end
    end
    assertPlain(report, "diag")
    equal(report.reagents.moved, 12); equal(report.reagents.keys, "B"); check(report.reagents.raises >= 1)
    equal(report.reagents.hooks.anchors, true); equal(report.reagents.hooks.size, false, "never hooked: see Reagents.lua")
    equal(report.bagSlots["5"], 12)
    equal(report.windows.ContainerFrame6.itemButtons, 12)
    equal(report.windows.ContainerFrame6.samples[1].anchor.relativeTo, "ContainerFrameCombinedBagsMoneyFrame")
    equal(report.windows.ContainerFrameCombinedBags.itemButtons, 56)
    equal(report.windows.ContainerFrame6.anchor.relativeTo, "UIParent")
    equal(#report.errors, 0); equal(#report.blockedActions, 0)
    equal(report.addonVersion, "0.1.0-test", "the version the packager stamped into the TOC")

    ns = start({ version = "@project-version@" }) -- a working copy: the TOC still holds the packager's token
    equal(ns.version, "dev")
    ns = start({ version = "v0.2.0" }) -- a release: the packager stamps the tag's name
    equal(ns.version, "0.2.0", "printed as v0.2.0, not vv0.2.0")
end)

-- The character's profile ------------------------------------------------------------------------------------
-- Since client build 1.60.1.70170 (Oct 1 2026) the surname sits where the realm used to be: UnitFullName("player")
-- answers "Purrdee", "Bubson" instead of "Purrdee Bubson", "ClassicBetaPvE". The profile key must not care.
scenario("one profile per character: the full name and the realm, the same on the old client and on build 70170", function()
    equal(start({ surname = "Bubson" }).characterKey, "Purrdee Bubson - TestRealm", "the old client: the name slot full, the realm slot the realm")
    equal(start({ surname = "Bubson", freshLogin = true }).characterKey, "Purrdee Bubson - TestRealm", "a fresh login on the old client: no realm slot yet")
    local ns = start({ surname = "Bubson", build70170 = true })
    equal(ns.characterKey, "Purrdee Bubson - TestRealm", "build 70170: the surname in the realm slot")
    equal(ns.cdb, AKForeverBagsDB.chars["Purrdee Bubson - TestRealm"], "the profile sits in the account-wide table")
    equal(start({ surname = "Bubson", build70170 = true, normalizedRealm = false }).characterKey, "Purrdee Bubson - TestRealm", "no GetNormalizedRealmName: GetRealmName() squeezed")
    equal(start().characterKey, "Purrdee - TestRealm", "no surname: name and realm")
end)

scenario("a cold login: no name when the addon loads; the profile is bound at PLAYER_LOGIN, never saved as Unknown, and an early write lands in it", function()
    local ns = start({ login = false, surname = "Bubson", build70170 = true, coldLogin = true })
    Mock.fire("ADDON_LOADED", "AKForeverBags")
    equal(ns.characterKey, nil, "nothing to bind to yet")
    ns.cdb.early = { note = "written before the name was known" } -- what a module might do between the two events
    Mock.state.coldLogin = false
    Mock.fire("PLAYER_LOGIN")
    Mock.fire("PLAYER_ENTERING_WORLD", true, false)
    equal(ns.characterKey, "Purrdee Bubson - TestRealm")
    local profile = AKForeverBagsDB.chars["Purrdee Bubson - TestRealm"]
    equal(ns.cdb, profile, "bound to the saved table")
    equal(profile.early.note, "written before the name was known", "the stand-in's writes are folded in")
    local keys = {}
    for key in pairs(AKForeverBagsDB.chars) do
        keys[#keys + 1] = key
    end
    equal(#keys, 1, "one profile and no 'Unknown - TestRealm': " .. table.concat(keys, ", "))
end)

scenario("the game names no realm: the character keeps the profile it has, a profile begun under the first name alone is folded into it, and the surname is never taken for a realm", function()
    -- the long-standing profile, the stray the days without a realm began, and another character
    local db = { chars = {
        ["Purrdee Bubson - TestRealm"] = { options = { fromOld = "old" }, place = { x = 1 } },
        ["Purrdee - Bubson"] = { options = { fromOld = "stray", fromStray = "stray" }, place = { x = 2, y = 2 } },
        ["Stabby Bubson - TestRealm"] = { options = { other = true } },
    } }
    local ns = start({ surname = "Bubson", build70170 = true, noRealm = true, db = db })
    equal(ns.characterKey, "Purrdee Bubson - TestRealm")
    equal(ns.cdb, db.chars["Purrdee Bubson - TestRealm"])
    equal(ns.cdb.options.fromOld, "old", "the long-standing profile wins")
    equal(ns.cdb.options.fromStray, "stray", "what was set in the days without a realm fills its gaps")
    equal(ns.cdb.place.x, 1); equal(ns.cdb.place.y, 2)
    equal(db.chars["Purrdee - Bubson"], nil, "the stray is gone")
    equal(db.chars["Stabby Bubson - TestRealm"].options.other, true, "another character's profile is left alone")
    local logged
    for _, entry in ipairs(ns.sessionLog) do
        if entry.k == "profile" then
            logged = entry.d
        end
    end
    check(logged and logged.realm == false and logged.adopted[1] == "Purrdee - Bubson", "the report says there was no realm, and what was folded")

    -- a character begun in those days has only the stray: it becomes the profile, under first and last name
    db = { chars = { ["Purrdee - Bubson"] = { options = { fromStray = "stray" } } } }
    ns = start({ surname = "Bubson", build70170 = true, noRealm = true, db = db })
    equal(ns.characterKey, "Purrdee Bubson")
    equal(ns.cdb.options.fromStray, "stray"); equal(db.chars["Purrdee - Bubson"], nil)
    -- no realm again the next day: the same profile, nothing new beside it
    ns = start({ surname = "Bubson", build70170 = true, noRealm = true, db = db })
    equal(ns.characterKey, "Purrdee Bubson")
    equal(ns.cdb.options.fromStray, "stray")
    -- the realm is named again: the profile goes under the full key, and is still the only one
    ns = start({ surname = "Bubson", build70170 = true, db = db })
    equal(ns.characterKey, "Purrdee Bubson - TestRealm")
    equal(ns.cdb.options.fromStray, "stray"); equal(db.chars["Purrdee Bubson"], nil)
    local count = 0
    for _ in pairs(db.chars) do
        count = count + 1
    end
    equal(count, 1, "one name, one profile")
end)

scenario("profiles under older spellings are adopted once: this profile keeps its values, the others fill its gaps and go", function()
    local db = { chars = {
        ["Purrdee Bubson - TestRealm"] = { options = { fromOld = "old" }, place = { x = 1 } },
        ["Purrdee - Bubson"] = { options = { fromOld = "new", fromNew = "new" }, place = { x = 2, y = 2 } },
        ["Purrdee Bubson - Test Realm"] = { options = { fromOld = "spaced", fromNew = "spaced", fromSpaced = "spaced" }, place = { w = 4 } },
        ["Unknown - TestRealm"] = { options = { fromOld = "cold", fromNew = "cold", fromCold = "cold" }, place = { y = 3, z = 3 }, extra = { deep = true } },
    } }
    local ns = start({ surname = "Bubson", build70170 = true, db = db })
    equal(ns.characterKey, "Purrdee Bubson - TestRealm")
    local cdb = ns.cdb
    equal(cdb, db.chars["Purrdee Bubson - TestRealm"])
    equal(cdb.options.fromOld, "old", "the long-standing profile wins")
    equal(cdb.options.fromNew, "new", "the build-70170 profile fills gaps before the others")
    equal(cdb.options.fromSpaced, "spaced"); equal(cdb.options.fromCold, "cold")
    equal(cdb.place.x, 1); equal(cdb.place.y, 2); equal(cdb.place.w, 4); equal(cdb.place.z, 3, "filled down into nested tables")
    equal(cdb.extra.deep, true)
    equal(db.chars["Purrdee - Bubson"], nil, "the older spellings are gone")
    equal(db.chars["Purrdee Bubson - Test Realm"], nil); equal(db.chars["Unknown - TestRealm"], nil)
    local logged
    for _, entry in ipairs(ns.sessionLog) do
        if entry.k == "profile" then
            logged = entry.d
        end
    end
    check(logged and logged.key == "Purrdee Bubson - TestRealm", "the adoption is in the session log")
    equal(logged.adopted[1], "Purrdee - Bubson"); equal(logged.adopted[2], "Purrdee Bubson - Test Realm"); equal(logged.adopted[3], "Unknown - TestRealm")

    -- a character first seen on build 70170 keeps that profile, under the full key
    local alt = start({ playerName = "Stabby", surname = "Bubson", build70170 = true,
        db = { chars = { ["Stabby - Bubson"] = { options = { fromNew = "new" } } } } })
    equal(alt.characterKey, "Stabby Bubson - TestRealm")
    equal(alt.cdb.options.fromNew, "new"); equal(AKForeverBagsDB.chars["Stabby - Bubson"], nil)

    -- an alt logging in afterwards finds nothing to adopt and leaves the first character's profile alone
    local other = start({ playerName = "Stabby", surname = "Bubson", build70170 = true, db = db })
    equal(other.characterKey, "Stabby Bubson - TestRealm")
    equal(next(other.cdb.options), nil, "an empty profile of its own")
    equal(db.chars["Purrdee Bubson - TestRealm"].options.fromOld, "old")
end)
------------------------------------------------------------------------
-- Sorting: a button of ours on Blizzard's invisible one, the client's own sort, and the pinned items
-- swapped into the bottom-right cells afterwards - one landed move at a time.
------------------------------------------------------------------------
scenario("sort: no button of ours (Blizzard's draws again since client 1.60.1.70425); the client's own sort - its button, /sort - is followed by the pouch fill, one closing sort and the pins; 'sort auto off' leaves it alone", function()
    local ns = start({ reagentSlots = 4 })
    Mock.placeItem(1, 3, 5175, "Earth Totem")
    Mock.placeItem(2, 1, 17058, "Fish Oil", { reagent = true })
    Mock.placeItem(0, 1, 2589, "Linen Cloth")
    Mock.openAllBags()
    equal(rawget(_G, "AKForeverBagsSortButton"), nil, "no button of ours")
    equal(ns.Sort.hooked, true, "the client's sort is hooked")

    Mock.asBlizzard(function() C_Container.SortBags() end) -- Blizzard's button
    equal(Mock.sortCalls, 1)
    equal(ns.Sort.state, "sorting", "noted: a sort of the client's own is in flight")
    Mock.settle() -- it lands
    equal(ns.Sort.state, "filling", "then the pouch")
    local rounds = 0
    while ns.Sort.state ~= "done" and not ns.Sort.state:find("^stopped") and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    equal(Mock.itemAt(5, 1), 17058, "the oil went into the pouch")
    equal(Mock.sortCalls, 2, "one more sort of the client's closed the gap the oil left")
    local bottom = ns.Reagents:BottomCells(1)
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175, "and the totem is at the bottom")

    -- nothing to fill: the pins follow the client's sort directly, no second sort
    Mock.placeItem(0, 3, 5176, "Fire Totem")
    Mock.asBlizzard(function() C_Container.SortBags() end)
    equal(Mock.sortCalls, 3)
    rounds = 0
    while ns.Sort.state ~= "done" and not ns.Sort.state:find("^stopped") and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    equal(Mock.sortCalls, 3, "no sort of ours when nothing went into the pouch")
    bottom = ns.Reagents:BottomCells(2)
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175); equal(Mock.itemAt(bottom[2].bag, bottom[2].slot), 5176)

    -- switched off: the client's sort is the client's sort
    SlashCmdList.AKFOREVERBAGS("sort auto off")
    equal(ns:GetOption("sortFollow"), false)
    Mock.placeItem(3, 2, 17057, "Shiny Fish Scales", { reagent = true })
    Mock.asBlizzard(function() C_Container.SortBags() end)
    equal(ns.Sort.state, "done", "nothing of ours started")
    Mock.settle()
    local scalesInPouch = false
    for slot = 1, 4 do if Mock.itemAt(5, slot) == 17057 then scalesInPouch = true end end
    equal(scalesInPouch, false, "the scales stayed where the client's sort put them")
    SlashCmdList.AKFOREVERBAGS("sort auto on")
    equal(ns:GetOption("sortFollow"), true)

    -- our own sort never follows itself
    SlashCmdList.AKFOREVERBAGS("sort")
    rounds = 0
    while ns.Sort.state ~= "done" and not ns.Sort.state:find("^stopped") and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    equal(ns.Sort.stats.runs, 3, "three runs: two followed, one asked for - the sort inside a run of ours is not followed again")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0); equal(#Mock.errors, 0)
end)

scenario("sort: the reagent pouch is filled first - every pouch-eligible item in the ordinary bags moves into a free pouch slot before the client's sort", function()
    local ns = start({ reagentSlots = 4 })
    Mock.placeItem(1, 2, 2589, "Linen Cloth")                       -- ordinary
    Mock.placeItem(1, 5, 17057, "Shiny Fish Scales", { reagent = true })
    Mock.placeItem(3, 1, 17058, "Fish Oil", { reagent = true })
    Mock.placeItem(5, 1, 4470, "Simple Wood", { reagent = true })   -- already in the pouch
    Mock.openAllBags()

    SlashCmdList.AKFOREVERBAGS("sort")
    equal(ns.Sort.state, "filling", "the pouch comes first")
    equal(Mock.sortCalls, 0, "the client's sort has not been asked for yet")
    local rounds = 0
    while ns.Sort.state == "filling" and rounds < 8 do Mock.settle(); rounds = rounds + 1 end
    equal(Mock.itemAt(1, 5), nil, "the scales left the ordinary bag")
    equal(Mock.itemAt(3, 1), nil, "and the oil")
    local inPouch = 0
    for slot = 1, 4 do if Mock.itemAt(5, slot) then inPouch = inPouch + 1 end end
    equal(inPouch, 3, "three reagents in the pouch")
    -- (the mock lands the queued client sort in the same settle, so the cloth may have moved WITHIN the
    -- ordinary bags; what matters is that it never entered the pouch)
    local clothInPouch, clothInBags = false, false
    for slot = 1, 4 do if Mock.itemAt(5, slot) == 2589 then clothInPouch = true end end
    for _, bag in ipairs({ 0, 1, 2, 3, 4 }) do
        for slot = 1, 16 do if Mock.itemAt(bag, slot) == 2589 then clothInBags = true end end
    end
    equal(clothInPouch, false, "the cloth is not a reagent: never into the pouch")
    equal(clothInBags, true, "it is still in the ordinary bags")
    equal(ns.Sort.stats.filled, 2)
    equal(Mock.sortCalls, 1, "then the client's sort")
    while ns.Sort.state ~= "done" and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

scenario("sort: a client sort with nothing to move sends no event - the run goes on a moment later all the same, and the next sort is followed, not turned away", function()
    local ns = start({ reagentSlots = 4 })
    Mock.placeItem(0, 1, 2589, "Linen Cloth")
    Mock.placeItem(0, 2, 5175, "Earth Totem")
    Mock.openAllBags()
    Mock.asBlizzard(function() C_Container.SortBags() end) -- the bags already in the client's order: no event comes
    Mock.state.sortPending = false -- nothing for it to move
    equal(ns.Sort.state, "sorting")
    Mock.advance(5)
    check(ns.Sort.state ~= "sorting", "not stuck in sorting: " .. ns.Sort.state)
    equal(ns.Sort.stats.quietSorts, 1)
    local rounds = 0
    while ns.Sort.state ~= "done" and not ns.Sort.state:find("^stopped") and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done", "the pins still ran")
    local bottom = ns.Reagents:BottomCells(1)
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175, "the totem at the bottom")
    -- the next sort of the client's is followed again
    local runs = ns.Sort.stats.runs
    Mock.asBlizzard(function() C_Container.SortBags() end)
    equal(ns.Sort.stats.runs, runs + 1, "followed, not turned away")
    Mock.settle()
    check(ns.Sort.state ~= "sorting")
    -- a sort that lands normally leaves the timer nothing to do
    Mock.advance(5)
    equal(ns.Sort.stats.quietSorts, 1, "the event came: no quiet sort counted")
    equal(#Mock.errors, 0)
end)

scenario("sort: a pinned reagent stays out of the pouch - pins win - and a full pouch, or none, means nothing to fill", function()
    local ns = start({ reagentSlots = 1 })
    Mock.placeItem(1, 3, 5175, "Earth Totem", { reagent = true })  -- pinned by default, and reagent-flagged
    Mock.placeItem(2, 1, 17058, "Fish Oil", { reagent = true })
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("sort")
    local rounds = 0
    while ns.Sort.state ~= "done" and not ns.Sort.state:find("^stopped") and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    equal(Mock.itemAt(5, 1), 17058, "the oil took the one pouch slot")
    local bottom = ns.Reagents:BottomCells(1)
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175, "the totem is at the bottom of the ordinary bags, not in the pouch")

    -- no pouch at all: the fill phase has nothing to do and the sort goes straight on
    local ns2 = start({ reagentSlots = 0 })
    Mock.placeItem(2, 1, 17058, "Fish Oil", { reagent = true })
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("sort")
    equal(ns2.Sort.state, "sorting", "no pouch: straight to the client's sort")
    equal(Mock.itemAt(2, 1), 17058)
end)

scenario("sort: once the client's sort lands, the pinned items go to the bottom-right cells - in rounds of swaps, each round landed before the next", function()
    local ns = start() -- a shaman: the four totems are pinned out of the box
    Mock.placeItem(1, 3, 5175, "Earth Totem")
    Mock.placeItem(2, 7, 5176, "Fire Totem")
    Mock.placeItem(0, 1, 2589, "Linen Cloth")
    Mock.openAllBags()
    local bottom = ns.Reagents:BottomCells(2)
    check(bottom and bottom[1] and bottom[2], "the two bottom cells are known bag slots")

    SlashCmdList.AKFOREVERBAGS("sort")
    equal(ns.Sort.state, "sorting")
    Mock.settle() -- Blizzard's sort lands (it puts the cloth at the bottom by item id)
    equal(ns.Sort.state, "pinning")
    local rounds = 0
    while ns.Sort.state == "pinning" and rounds < 8 do
        Mock.settle() -- each move lands when the client says so
        rounds = rounds + 1
    end
    equal(ns.Sort.state, "done")
    bottom = ns.Reagents:BottomCells(2)
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175, "Earth Totem at the very bottom right")
    equal(Mock.itemAt(bottom[2].bag, bottom[2].slot), 5176, "Fire Totem beside it, in pin order")
    check(ns.Sort.stats.moves >= 1 and ns.Sort.stats.moves <= 4, "a handful of moves, not a storm: " .. ns.Sort.stats.moves)
    equal(Mock.cursorHeld(), false, "nothing left on the cursor")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

scenario("sort: a STABLE move - the pinned items to the bottom, everything else keeping its order and closing up, in two rounds of simultaneous swaps however far they travelled", function()
    local ns = start()
    for i = 1, 10 do Mock.placeItem(1, i, 1000 + i, "Item " .. i) end -- ten ordinary items, in order by id
    Mock.placeItem(0, 2, 5178, "Air Totem")
    Mock.placeItem(0, 5, 5176, "Fire Totem")
    Mock.placeItem(2, 3, 5175, "Earth Totem")
    Mock.placeItem(2, 8, 5177, "Water Totem")
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("sort")
    Mock.settle() -- the client's sort lands: items 1-10 in cells 1-10, the four totems after them, far from the bottom
    equal(Mock.itemAt(0, 11), 5175, "sorted by id, the totems came last")
    equal(ns.Sort.state, "pinning")
    check(Mock.pendingMoves() > 1, "a whole round went out at once: " .. Mock.pendingMoves() .. " swaps in flight")
    local rounds = 0
    while ns.Sort.state == "pinning" and rounds < 6 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    equal(ns.Sort.stats.rounds, 2, "two rounds, whatever the distance")
    local cells = ns.Reagents:Cells()
    equal(Mock.itemAt(cells[1].bag, cells[1].slot), 5175, "Earth at the very bottom")
    equal(Mock.itemAt(cells[2].bag, cells[2].slot), 5176, "Fire")
    equal(Mock.itemAt(cells[3].bag, cells[3].slot), 5177, "Water")
    equal(Mock.itemAt(cells[4].bag, cells[4].slot), 5178, "Air - in pin order")
    for i = 1, 10 do
        equal(Mock.itemAt(cells[4 + i].bag, cells[4 + i].slot), 1000 + i, "item " .. i .. " kept its place in the order, shifted up by four")
    end
    check(ns.Sort.stats.moves <= 14, "a round or two of swaps, not a hop per cell: " .. ns.Sort.stats.moves)
    equal(Mock.cursorHeld(), false)
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0); equal(#Mock.errors, 0)
end)

scenario("sort: nothing moves in a fight, or while the cursor holds something", function()
    local ns = start()
    Mock.placeItem(1, 3, 5175, "Earth Totem")
    Mock.openAllBags()
    Mock.setCombat(true)
    equal(ns.Sort:Run("test"), false)
    equal(Mock.sortCalls, 0, "not even the client's sort")
    Mock.setCombat(false)
    C_Container.PickupContainerItem(1, 3) -- a hand full
    equal(ns.Sort:Run("test"), false)
    ClearCursor()
    equal(ns.Sort:Run("test"), true)
end)

scenario("sort: pins are kept per character - by name or by item link - listed, and forgotten", function()
    local ns = start()
    SlashCmdList.AKFOREVERBAGS("pin Mana Potion")
    SlashCmdList.AKFOREVERBAGS("pin |cff1eff00|Hitem:6948:0:0:0|h[Hearthstone]|h|r")
    local pins = ns.Sort:GetPins()
    equal(pins[#pins - 1], "Mana Potion"); equal(pins[#pins], 6948, "a link pins the item id")
    SlashCmdList.AKFOREVERBAGS("unpin mana potion")
    pins = ns.Sort:GetPins()
    equal(pins[#pins], 6948)
    for _, pin in ipairs(pins) do check(pin ~= "Mana Potion", "forgotten") end
    SlashCmdList.AKFOREVERBAGS("pins")
end)

scenario("sort: item info the client refuses stops the run cleanly, nothing half-moved", function()
    local ns = start()
    Mock.placeItem(1, 3, 5175, "Earth Totem")
    Mock.openAllBags()
    Mock.itemInfoRaises(true)
    SlashCmdList.AKFOREVERBAGS("sort")
    Mock.settle()
    check(ns.Sort.state:find("^stopped"), "stopped, with the reason: " .. ns.Sort.state)
    equal(Mock.cursorHeld(), false)
    Mock.itemInfoRaises(false)
end)
scenario("no reagent pouch: the bags work the same without one - /fbags order top, the sort with its pins, a pouch taken off or put on again", function()
    local ns = start({ reagentSlots = 0 }) -- a shaman: the totems are pinned out of the box
    Mock.placeItem(1, 3, 5175, "Earth Totem")
    Mock.placeItem(2, 7, 5176, "Fire Totem")
    Mock.placeItem(0, 1, 2589, "Linen Cloth")
    local combined = ContainerFrameCombinedBags
    local open = Mock.reads
    Mock.openAllBags()
    equal(ns.Reagents.state, "no reagent bag: the backpack alone")
    equal(combined:GetHeight(), Mock.combinedHeight(), "Blizzard's height")
    check(not AKForeverBagsReagentSlots or not AKForeverBagsReagentSlots:IsShown(), "no slot backgrounds")
    check(Mock.reads - open <= 120, "opening costs no more than with a pouch: " .. (Mock.reads - open) .. " reads")

    -- the sort: no pouch to fill, the client's sort, then the pins at the bottom right
    SlashCmdList.AKFOREVERBAGS("sort")
    local rounds = 0
    while ns.Sort.state ~= "done" and not ns.Sort.state:find("^stopped") and rounds < 16 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    local bottom = ns.Reagents:BottomCells(2)
    check(bottom, "the bottom cells are known without a pouch")
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175, "Earth Totem at the very bottom right")
    equal(Mock.itemAt(bottom[2].bag, bottom[2].slot), 5176, "Fire Totem beside it")

    -- /fbags order top: mirrored, and again after Blizzard lays the window out
    SlashCmdList.AKFOREVERBAGS("order top")
    local slots = #combined.Items
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), slots + 1 - index, "mirrored: normal slot " .. index)
    end
    Mock.closeAllBags(); Mock.openAllBags()
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), slots + 1 - index, "mirrored again: normal slot " .. index)
    end
    bottom = ns.Reagents:BottomCells(1)
    local last = combined.Items[slots]
    equal(bottom[1].bag, last:GetBagID(), "cell 1 is the bottom right of the mirrored grid: the last slot's bag")
    equal(bottom[1].slot, last:GetID(), "... and slot")
    SlashCmdList.AKFOREVERBAGS("order bottom")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "Blizzard's order again: slot " .. index)
    end

    -- a pouch put on: merged as ever; taken off again: the backpack alone, Blizzard's height, order kept
    Mock.state.reagentSlots = 12
    Mock.closeAllBags(); Mock.openAllBags()
    equal(ns.Reagents.state, "merged: 12 reagent slots after Blizzard's " .. slots .. ", 1 more row")
    SlashCmdList.AKFOREVERBAGS("order top")
    Mock.closeAllBags()
    Mock.state.reagentSlots = 0
    Mock.openAllBags()
    equal(ns.Reagents.state, "no reagent bag: the backpack alone")
    equal(combined:GetHeight(), Mock.combinedHeight(), "no extra rows left behind")
    check(not AKForeverBagsReagentSlots:IsShown(), "the slot backgrounds went with the pouch")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), slots + 1 - index, "order top still holds: slot " .. index)
    end
end)

scenario("/fbags reagents bottom: the reagent rows at the bottom of the window - Blizzard's buttons moved up by that many, the same after a layout of Blizzard's, a pass of ours and a bag swap, and back on top on request", function()
    local ns = start() -- 12 reagent slots: a full bottom row of them, two more at the right of the next
    Mock.openAllBags()
    local combined = ContainerFrameCombinedBags
    SlashCmdList.AKFOREVERBAGS("reagents bottom")
    equal(ns.Reagents.reagentsAt, "bottom")
    check(printed("in the bottom rows"))
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "normal slot " .. index .. ": twelve cells further up")
    end
    local buttons = reagentButtons()
    for slot = 1, 12 do
        equal(cellOf(buttons[slot]), slot, "reagent slot " .. slot .. " in cell " .. slot .. " - slot 1 at the bottom right, as the backpack's own")
    end
    equal(ns.Reagents.state, "merged: 12 reagent slots under Blizzard's 56, 1 more row")
    equal(combined:GetHeight(), Mock.combinedHeight() + 42, "the same one row more as on top")
    -- a pass of ours over our own grid (an option change): the offset does not compound, and the origin is
    -- still Blizzard's although none of its buttons stands in the bottom row any more
    SlashCmdList.AKFOREVERBAGS("show")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "after a pass of ours: slot " .. index)
    end
    equal(combined:GetHeight(), Mock.combinedHeight() + 42)
    -- Blizzard lays out again (a bag swap, the same count): the same picture at once
    Mock.resizeBags(56)
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "after a layout of Blizzard's: slot " .. index)
    end
    -- a smaller bag: Blizzard's new cells are read afresh, and shifted
    Mock.resizeBags(52)
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "after a bag swap: slot " .. index)
    end
    equal(ns.Reagents.state, "merged: 12 reagent slots under Blizzard's 52, 1 more row")
    for slot = 1, 12 do
        equal(cellOf(buttons[slot]), slot)
    end
    -- and back on top: Blizzard's own cells, the reagent slots after the last of them, as before
    SlashCmdList.AKFOREVERBAGS("reagents top")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "back where Blizzard put it: slot " .. index)
    end
    equal(cellOf(buttons[12]), 53); equal(cellOf(buttons[1]), 64)
    equal(ns.Reagents.state, "merged: 12 reagent slots after Blizzard's 52, 1 more row")
    SlashCmdList.AKFOREVERBAGS("reagents sideways")
    equal(ns:GetOption("reagentsAt"), "top", "a word that is neither changes nothing")
    equal(#Mock.errors, 0)
end)

scenario("/fbags reagents bottom with order top: the backpack top left, the reagent rows still at the bottom - the two compose, and each is undone on its own", function()
    local ns = start({ reagentSlots = 4 })
    Mock.openAllBags()
    local combined = ContainerFrameCombinedBags
    SlashCmdList.AKFOREVERBAGS("reagents bottom")
    SlashCmdList.AKFOREVERBAGS("order top")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), 4 + (56 + 1 - index), "mirrored within the cells above the reagent rows: slot " .. index)
    end
    local buttons = reagentButtons()
    for slot = 1, 4 do
        equal(cellOf(buttons[slot]), 5 - slot, "reagent slot " .. slot .. ": the highest slot at the bottom right, where the sequence from the top left ends")
    end
    equal(ns.Reagents.state, "merged: 4 reagent slots under Blizzard's 56, no extra row")
    equal(combined:GetHeight(), Mock.combinedHeight(), "60 cells, six rows: Blizzard's own height")
    Mock.resizeBags(56)
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), 4 + (56 + 1 - index), "again after a layout of Blizzard's: slot " .. index)
    end
    SlashCmdList.AKFOREVERBAGS("show")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), 4 + (56 + 1 - index), "stable over a pass of ours: slot " .. index)
    end
    SlashCmdList.AKFOREVERBAGS("order bottom")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 4, "Blizzard's order again, still above the reagent rows: slot " .. index)
    end
    for slot = 1, 4 do
        equal(cellOf(buttons[slot]), slot, "and the reagent slots turned with it")
    end
    SlashCmdList.AKFOREVERBAGS("reagents top")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "Blizzard's picture: slot " .. index)
    end
    equal(cellOf(buttons[4]), 57); equal(cellOf(buttons[1]), 60)
    equal(#Mock.errors, 0)
end)

scenario("reagents bottom: the sort's pinned items still go to the bottom of the ORDINARY bags - right above the reagent rows - and hide or off gives Blizzard's cells back", function()
    local ns = start()
    Mock.openAllBags()
    local combined = ContainerFrameCombinedBags
    SlashCmdList.AKFOREVERBAGS("reagents bottom")
    local cells = ns.Reagents:BottomCells(2)
    check(cells and cells[1] and cells[2], "two cells known")
    equal(cells[1].bag, 0); equal(cells[1].slot, 1, "the backpack's first slot: the lowest of Blizzard's cells, cell 13 now")
    equal(cells[2].bag, 0); equal(cells[2].slot, 2)
    -- put away: no room is kept at the bottom
    SlashCmdList.AKFOREVERBAGS("hide")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "put away: slot " .. index .. " back in Blizzard's cell")
    end
    equal(combined:GetHeight(), Mock.combinedHeight())
    SlashCmdList.AKFOREVERBAGS("show")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "shown again: slot " .. index)
    end
    -- off: everything of ours undone, the grid included
    SlashCmdList.AKFOREVERBAGS("off")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index, "off: slot " .. index .. " in Blizzard's cell")
    end
    SlashCmdList.AKFOREVERBAGS("on")
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "on again: slot " .. index)
    end
    -- closed and opened: Blizzard lays out, and the rows are at the bottom again at once
    Mock.closeAllBags(); Mock.openAllBags()
    for index, button in ipairs(combined.Items) do
        equal(cellOf(button), index + 12, "reopened: slot " .. index)
    end
    equal(ns.Reagents.state, "merged: 12 reagent slots under Blizzard's 56, 1 more row")
    equal(#Mock.errors, 0)
end)

-- the combined window's button that shows a bag slot (the grid's cells carry their buttons)
local function buttonFor(ns, bag, slot)
    for _, cell in ipairs(ns.Reagents:Cells()) do
        if cell.bag == bag and cell.slot == slot then
            return cell.button
        end
    end
end

scenario("labels: the key over an item gives it the label picked last (Off spec at first) - every copy, by item id - with a border of ours in the label's colour; the key again takes it off; no item under the mouse says what to do", function()
    local ns = start()
    Mock.placeItem(1, 4, 4114, "Lion's Gloves")
    Mock.placeItem(2, 6, 4114, "Lion's Gloves") -- a second copy
    Mock.placeItem(0, 2, 2589, "Linen Cloth")
    Mock.openAllBags()
    Mock.mouseFocus = buttonFor(ns, 1, 4)
    AKForeverBags_ToggleOffspec()
    equal(ns.Labels:Manual(4114), "off", "Off spec, by item id")
    check(printed("labelled Off spec"), "says so in chat")
    equal(ns.Labels:Report().borders, 2, "both copies wear the border")
    local holder = _G.AKForeverBagsLabelMarks
    check(holder and holder:GetParent() == ContainerFrameCombinedBags, "the borders are on a frame of ours on the bag window")
    check(holder:GetFrameLevel() > buttonFor(ns, 1, 4):GetFrameLevel(), "drawn above the item buttons")
    equal(type(BINDING_NAME_AKFOREVERBAGS_OFFSPEC), "string", "the key has a name in Key Bindings")

    AKForeverBags_ToggleOffspec()
    equal(ns.Labels:Manual(4114), nil, "the key again takes it off")
    equal(ns.Labels:Report().borders, 0, "and the borders go")

    ns.Labels.active = "main" -- the label picked last
    AKForeverBags_ToggleOffspec()
    equal(ns.Labels:Manual(4114), "main")
    check(printed("labelled Main spec"))

    Mock.mouseFocus = ContainerFrameCombinedBags -- not an item
    AKForeverBags_ToggleOffspec()
    check(printed("hold the mouse over an item"), "the hint")
    Mock.mouseFocus = buttonFor(ns, 3, 1) -- an empty slot
    AKForeverBags_ToggleOffspec()
    check(printed("no item in that slot"), "an empty slot says so")
    equal(ns.Labels:Count(), 1)
    equal(#Mock.taintViolations, 0); equal(#Mock.errors, 0)
end)

scenario("labels: after a sort each label is a group of its own, bottom up - the pinned totem, profession tools, main spec, off spec, trade goods, consumables, quest items - then the unlabelled items in their order, junk at the very top; a label set by hand beats the automatic one, 'No label' too", function()
    local ns = start() -- a shaman: the totems are pinned out of the box
    Mock.placeItem(0, 1, 1001, "Plain One")
    Mock.placeItem(0, 2, 9000, "Grey Shard", { quality = 0 })
    Mock.placeItem(0, 3, 5175, "Earth Totem")
    Mock.placeItem(0, 4, 858, "Lesser Healing Potion", { class = 0 })
    Mock.placeItem(1, 1, 1002, "Plain Two")
    Mock.placeItem(1, 2, 2589, "Linen Cloth", { class = 7 })
    Mock.placeItem(1, 3, 4114, "Lion's Gloves")
    Mock.placeItem(1, 4, 2901, "Mining Pick")
    Mock.placeItem(2, 1, 3000, "Spirit Staff")
    Mock.placeItem(2, 2, 6000, "Quest Thing", { class = 12 })
    Mock.placeItem(2, 3, 118, "Minor Healing Potion", { class = 0 })
    Mock.placeItem(2, 4, 6365, "Strong Fishing Pole", { class = 2, subclass = 20 }) -- not on the tool list: by subclass
    Mock.openAllBags()
    ns.Labels:Set(4114, "main", "Lion's Gloves")
    ns.Labels:Set(3000, "off", "Spirit Staff")
    ns.Labels:Set(118, "none", "Minor Healing Potion") -- kept out of Consumables by hand
    local info = C_Container.GetContainerItemInfo(0, 4)
    equal(ns.Labels:Of(info), "consumable", "a potion labels itself")
    equal(ns.Labels:Of(C_Container.GetContainerItemInfo(0, 2)), "junk", "a grey is junk")
    equal(ns.Labels:Of(C_Container.GetContainerItemInfo(2, 3)), nil, "'No label' set by hand beats Consumables")
    SlashCmdList.AKFOREVERBAGS("sort")
    Mock.settle() -- the client's sort lands
    local rounds = 0
    while ns.Sort.state == "pinning" and rounds < 8 do Mock.settle(); rounds = rounds + 1 end
    equal(ns.Sort.state, "done")
    local cells = ns.Reagents:Cells()
    local function at(index) return Mock.itemAt(cells[index].bag, cells[index].slot) end
    equal(at(1), 5175, "the totem at the very bottom")
    local tools = { [at(2)] = true, [at(3)] = true }
    check(tools[2901] and tools[6365], "then the profession tools: the pick, and the fishing pole by its subclass")
    equal(at(4), 4114, "Main spec")
    equal(at(5), 3000, "Off spec")
    equal(at(6), 2589, "Trade goods")
    equal(at(7), 858, "Consumables")
    equal(at(8), 6000, "Quest items")
    local rest = {}
    for index = 9, 11 do rest[at(index)] = true end
    check(rest[1001] and rest[1002] and rest[118], "then the unlabelled, the potion with 'No label' among them")
    equal(at(#cells), 9000, "junk in the very top cell")
    for index = 12, #cells - 1 do
        equal(at(index), nil, "empty slots between: cell " .. index)
    end
    equal(ns.Labels:Report().borders, 4, "borders on the two labelled by hand, and on the trade goods and the quest item by themselves (not on 'No label', the potions, the tools, the totem, the grey)")
    local colours = {}
    for _, b in ipairs(ns.Labels.borderList()) do colours[b.button] = b.color end
    equal(colours[cells[6].button], ns.Labels:Get("trade").color, "the cloth wears the trade goods colour")
    equal(colours[cells[8].button], ns.Labels:Get("quest").color, "the quest item wears the quest colour")
    equal(colours[cells[4].button], ns.Labels:Get("main").color, "the gloves wear Main spec's")
    equal(colours[cells[7].button], nil, "a potion goes without")
    equal(Mock.cursorHeld(), false)
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0); equal(#Mock.errors, 0)
end)

scenario("labels: a pinned item labelled otherwise by hand goes with that label; '/fbags labels auto off' keeps only the pins and the hand-set labels", function()
    local ns = start()
    Mock.placeItem(0, 1, 1001, "Plain One")
    Mock.placeItem(0, 2, 5175, "Earth Totem")
    Mock.placeItem(0, 3, 2589, "Linen Cloth", { class = 7 })
    Mock.placeItem(0, 4, 4114, "Lion's Gloves")
    Mock.openAllBags()
    ns.Labels:Set(5175, "off", "Earth Totem")
    ns.Labels:Set(4114, "main", "Lion's Gloves")
    SlashCmdList.AKFOREVERBAGS("labels auto off")
    check(printed("labels auto: off"))
    equal(ns.Labels:Of(C_Container.GetContainerItemInfo(0, 3)), nil, "auto off: the cloth labels itself no more")
    SlashCmdList.AKFOREVERBAGS("sort")
    Mock.settle()
    local rounds = 0
    while ns.Sort.state == "pinning" and rounds < 8 do Mock.settle(); rounds = rounds + 1 end
    local cells = ns.Reagents:Cells()
    local function at(index) return Mock.itemAt(cells[index].bag, cells[index].slot) end
    equal(at(1), 4114, "Main spec at the bottom: nothing is Permanent now")
    equal(at(2), 5175, "the totem with its hand-set label, Off spec")
    equal(at(3), 1001); equal(at(4), 2589, "the cloth unlabelled, in its order")
    SlashCmdList.AKFOREVERBAGS("labels auto on")
    equal(ns.Labels:Of(C_Container.GetContainerItemInfo(cells[4].bag, cells[4].slot)), "trade")
    equal(#Mock.errors, 0)
end)

scenario("labels: nothing to border costs nothing - a bag update reads none of Blizzard's frames for the borders; the list, and 'clear'; 0.5.0's offspec marks come over as Off spec", function()
    local ns = start()
    Mock.placeItem(1, 1, 4114, "Lion's Gloves")
    Mock.openAllBags()
    local before = Mock.reads
    Mock.fire("BAG_UPDATE_DELAYED")
    equal(Mock.reads - before, 0, "no frame reads while nothing needs a border")
    SlashCmdList.AKFOREVERBAGS("labels")
    check(printed("none set by hand"), "the empty list explains the padlock")
    Mock.mouseFocus = buttonFor(ns, 1, 1); AKForeverBags_ToggleOffspec()
    SlashCmdList.AKFOREVERBAGS("labels")
    check(printed("Off spec (1): Lion's Gloves (4114)"), "the list names it under its label")
    SlashCmdList.AKFOREVERBAGS("labels clear")
    equal(ns.Labels:Count(), 0, "cleared")
    equal(ns.Labels:Report().borders, 0, "and no border left")

    local db = { chars = { ["Purrdee - TestRealm"] = { options = { offspec = { [4114] = "Lion's Gloves", [3000] = "Spirit Staff" } } } } }
    local again = start({ db = db, bridge = { table = db } })
    equal(again.Labels:Manual(4114), "off", "an offspec mark is an Off spec label now")
    equal(again.Labels:Manual(3000), "off")
    equal(again:GetOption("offspec"), nil, "and the old marks are gone")
    equal(#Mock.errors, 0)
end)

scenario("labels mark mode: the padlock hangs under the bag window's bottom-left corner; a click opens the list of labels beside the window; picking one turns mark mode on for it, glowing in its colour; a plain left-click gives an item the label and the item goes straight back to its slot - whichever comes first, the event or Blizzard's pickup; again takes it off", function()
    local ns = start()
    Mock.placeItem(1, 4, 4114, "Lion's Gloves")
    Mock.placeItem(2, 6, 3000, "Spirit Staff")
    Mock.openAllBags()
    local button = _G.AKForeverBagsLabelMode
    check(button and button:GetParent() == ContainerFrameCombinedBags, "our button, a child of the bag window")
    local point, relativeTo, relativePoint, _, y = button:GetPoint(1)
    equal(point, "TOPLEFT", "its top edge"); equal(relativePoint, "BOTTOMLEFT", "on the window's bottom-left corner")
    check(relativeTo == ContainerFrameCombinedBags and y < 0, "hanging below the window, not inside it")
    equal(ns.Labels:Report().icon, "Interface\\Buttons\\LockButton-Locked-Up", "a padlock (the file, where the client knows no lock atlas)")
    equal(ns.Labels.markMode, false, "off to begin with")

    Mock.runScript(button, "OnClick")
    local menu = _G.AKForeverBagsLabelMenu
    check(menu and menu:IsShown(), "a click opens the list")
    equal(ns.Labels.markMode, false, "not labelling yet")
    local menuPoint, menuTo, menuRelative = menu:GetPoint(1)
    check(menuPoint == "BOTTOMRIGHT" and menuTo == ContainerFrameCombinedBags and menuRelative == "BOTTOMLEFT", "beside the window's left edge, not below it")
    equal(#menu.rows, 9, "eight labels and 'No label'")
    local mainRow
    for _, row in ipairs(menu.rows) do if row.key == "main" then mainRow = row end end
    equal(mainRow.text:GetText(), "Main spec")
    Mock.runScript(mainRow, "OnClick")
    equal(ns.Labels.markMode, true, "a label picked: mark mode on")
    equal(ns.Labels.active, "main")
    check(not menu:IsShown(), "the list closes")
    check(button.glow:IsShown(), "the padlock glows")

    -- the event first, then Blizzard's OnClick picks the item up, then the button comes up
    Mock.mouseFocus = buttonFor(ns, 1, 4)
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton")
    C_Container.PickupContainerItem(1, 4)
    Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    equal(ns.Labels:Manual(4114), "main", "labelled Main spec")
    equal(Mock.cursorHeld(), false, "the item is not left on the cursor")
    equal(Mock.itemAt(1, 4), 4114, "it is back in its slot")

    -- Blizzard's pickup after the button-up event: the frame-later look puts it back
    Mock.mouseFocus = buttonFor(ns, 2, 6)
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton")
    Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    C_Container.PickupContainerItem(2, 6)
    Mock.advance(0.01)
    equal(ns.Labels:Manual(3000), "main")
    equal(Mock.cursorHeld(), false, "put back a frame later")
    equal(Mock.itemAt(2, 6), 3000)

    -- the same item again takes the label off
    Mock.mouseFocus = buttonFor(ns, 1, 4)
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton"); C_Container.PickupContainerItem(1, 4); Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    equal(ns.Labels:Manual(4114), nil, "a second click takes it off")
    equal(Mock.cursorHeld(), false)

    -- an item with another label takes the new one
    ns.Labels:Pick("off")
    Mock.mouseFocus = buttonFor(ns, 2, 6)
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton"); C_Container.PickupContainerItem(2, 6); Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    equal(ns.Labels:Manual(3000), "off", "Main spec became Off spec")

    Mock.runScript(button, "OnClick")
    equal(ns.Labels.markMode, false, "the padlock again ends mark mode")
    check(not menu:IsShown(), "without opening the list")
    equal(#Mock.taintViolations, 0); equal(#Mock.errors, 0)
end)

scenario("labels mark mode leaves alone: a right-click, a click with a modifier, a click while the hand is full, any click with mark mode off; the bag window closing ends it and closes the list", function()
    local ns = start()
    Mock.placeItem(1, 4, 4114, "Lion's Gloves")
    Mock.placeItem(0, 1, 2589, "Linen Cloth")
    Mock.openAllBags()
    Mock.mouseFocus = buttonFor(ns, 1, 4)
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton"); Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    equal(ns.Labels:Count(), 0, "mark mode off: nothing")

    ns.Labels:Pick("main")
    Mock.fire("GLOBAL_MOUSE_DOWN", "RightButton"); Mock.fire("GLOBAL_MOUSE_UP", "RightButton")
    equal(ns.Labels:Count(), 0, "a right-click is Blizzard's")
    _G.IsModifierKeyDown = function() return true end
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton"); Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    _G.IsModifierKeyDown = nil
    equal(ns.Labels:Count(), 0, "a modified click is Blizzard's")
    C_Container.PickupContainerItem(0, 1) -- a hand full of cloth: the click is a drop
    Mock.fire("GLOBAL_MOUSE_DOWN", "LeftButton"); Mock.fire("GLOBAL_MOUSE_UP", "LeftButton")
    equal(ns.Labels:Count(), 0, "a drop is not a label")
    equal(Mock.cursorHeld(), true, "and the cloth stays in hand - not ours to put back")
    ClearCursor()

    ns.Labels:SetMarkMode(false)
    Mock.runScript(_G.AKForeverBagsLabelMode, "OnClick") -- the list open
    Mock.closeAllBags()
    equal(ns.Labels.markMode, false, "closing the bags ends mark mode")
    check(not _G.AKForeverBagsLabelMenu:IsShown(), "and closes the list")
    equal(#Mock.taintViolations, 0); equal(#Mock.errors, 0)
end)

------------------------------------------------------------------------
-- Soul shards outside the soul pouch (Shards.lua)
------------------------------------------------------------------------
local SHARD = 6265
local POUCH = 4 -- the soul pouch sits in the last bag slot: ten slots in the mock

local function fillPouch(count)
    for slot = 1, count do
        Mock.placeItem(POUCH, slot, SHARD, "Soul Shard")
    end
end

local function shardsIn(bag)
    local count = 0
    for slot = 1, 16 do
        if Mock.itemAt(bag, slot) == SHARD then count = count + 1 end
    end
    return count
end

scenario("soul shards: off by default - nothing is deleted, no key frame of ours exists, and the bags are not even looked at", function()
    local ns = start({ soulPouch = POUCH })
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.key("W")
    equal(#Mock.deleted, 0, "nothing deleted")
    equal(Mock.itemAt(1, 3), SHARD, "the stray shard is where it was")
    equal(_G.AKForeverBagsShardKeys, nil, "no frame takes the keyboard")
    equal(ns.Shards.stats.scans, 0, "no scan while the option is off")
    equal(ns.Shards.state, "off")
    SlashCmdList.AKFOREVERBAGS("shards")
    check(printed("off - no soul shard is deleted on its own"), "the command says how things stand")
end)

scenario("soul shards on: a shard outside a FULL pouch is deleted at the next key press - never by the bag event itself; the key is passed on; a held key repeating is no press; nothing else is ever touched", function()
    local ns, state = start({ soulPouch = POUCH })
    Mock.slash("shards on")
    local keys = _G.AKForeverBagsShardKeys
    check(keys and keys.__keyboard, "our frame hears the keys")
    check(keys.__propagate, "and passes every one of them on")
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.placeItem(1, 4, 2589, "Linen Cloth")
    Mock.settle() -- the bags changed: the stray is noted ...
    equal(#Mock.deleted, 0, "... but a bag event deletes nothing")
    equal(#ns.blockedActions, 0, "and tries nothing the client forbids")
    equal(ns.Shards.state, "shards outside a full pouch: deleted at the next key press")

    Mock.key("W")
    equal(#Mock.deleted, 1, "the key press deleted it")
    equal(Mock.deleted[1], SHARD, "a soul shard")
    equal(Mock.itemAt(1, 3), nil, "the slot is free again")
    equal(Mock.itemAt(1, 4), 2589, "the cloth next to it is untouched")
    equal(shardsIn(POUCH), 10, "the pouch keeps every shard")
    check(not Mock.cursorHeld(), "the hand is empty")
    check(printed("deleted a soul shard that did not fit the soul pouch"), "the first delete of the session says so")
    equal(#Mock.swallowedKeys, 0, "no key was kept from the game")

    -- the same key down again at once = the key held, repeating: the client takes no delete inside that
    Mock.settle()
    Mock.placeItem(0, 1, SHARD, "Soul Shard")
    Mock.settle()
    Mock.key("W")
    equal(#Mock.deleted, 1, "a repeat of the held key deletes nothing")
    equal(ns.Shards.stats.repeats, 1)
    Mock.key("1")
    equal(#Mock.deleted, 2, "another key is a press")

    -- a backlog goes four to a press
    Mock.settle()
    for slot = 1, 6 do Mock.placeItem(2, slot, SHARD, "Soul Shard") end
    Mock.settle()
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 6, "four with one press")
    Mock.key("2")
    equal(#Mock.deleted, 8, "the rest with the next")
    equal(shardsIn(2), 0)
    equal(shardsIn(POUCH), 10, "the pouch still keeps every shard")

    -- what the scan saw is checked again at the press: the slot holds something else by now
    Mock.settle()
    Mock.placeItem(3, 1, SHARD, "Soul Shard")
    Mock.settle()
    Mock.placeItem(3, 1, 2589, "Linen Cloth") -- (swapped before any bag event told us)
    local pickups = Mock.pickups
    Mock.key("3")
    equal(#Mock.deleted, 8, "an item that is not a soul shard is never deleted")
    equal(Mock.itemAt(3, 1), 2589, "the cloth is still there")
    equal(Mock.pickups, pickups, "and was never even picked up")

    -- and what the hand then HOLDS is checked, not what the slot was read to hold: should another item come
    -- up than the one asked for, it goes straight back
    Mock.settle()
    Mock.placeItem(3, 2, SHARD, "Soul Shard")
    Mock.settle()
    state.handSwap = { bag = 3, slot = 1 } -- the pick-up brings up the cloth
    Mock.key("4")
    equal(#Mock.deleted, 8, "whatever the hand holds that is not a soul shard is never deleted")
    equal(Mock.itemAt(3, 1), 2589, "the cloth is back in its slot")
    check(not Mock.cursorHeld(), "the hand is empty")
    Mock.key("5")
    equal(#Mock.deleted, 9, "the shard itself goes with the next press")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0); equal(#ns.blockedActions, 0)
end)

scenario("soul shards: while the pouch has room a stray shard goes INTO it - on the bag event, no key needed, one at a time - and nothing is deleted until the pouch is full", function()
    local ns = start({ soulPouch = POUCH })
    Mock.slash("shards on")
    fillPouch(8)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.placeItem(2, 5, SHARD, "Soul Shard")
    Mock.settle()
    equal(Mock.pendingMoves(), 1, "one shard is on its way into the pouch")
    Mock.key("W")
    equal(#Mock.deleted, 0, "a key press deletes nothing while the pouch has room")
    equal(Mock.pendingMoves(), 1, "and starts no second move while the first has not landed")
    Mock.settle()
    equal(shardsIn(POUCH), 9, "the first landed")
    equal(Mock.pendingMoves(), 1, "the second is on its way")
    Mock.settle()
    equal(shardsIn(POUCH), 10, "the pouch is full")
    equal(shardsIn(1) + shardsIn(2), 0, "no shard is left outside")
    equal(ns.Shards.stats.moved, 2)
    equal(#Mock.deleted, 0, "nothing was deleted")

    Mock.placeItem(1, 3, SHARD, "Soul Shard") -- the next one finds the pouch full
    Mock.settle()
    equal(Mock.pendingMoves(), 0, "nowhere to put it")
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 1, "now it is deleted")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

scenario("soul shards: never without a soul pouch equipped, never when the bags cannot be read, never while the hand is full, never while a sort is running", function()
    -- no bag made for shards: every shard is one worth keeping
    local ns, state = start()
    state.itemFamilies[SHARD] = 0x4
    Mock.slash("shards on")
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.key("W")
    equal(#Mock.deleted, 0, "no pouch: nothing deleted")
    equal(ns.Shards.state, "no soul pouch equipped: nothing is deleted")

    -- the client will not say how much room the pouch has
    ns, state = start({ soulPouch = POUCH })
    Mock.slash("shards on")
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    state.freeSlotsSecret = true
    Mock.settle()
    Mock.key("W")
    equal(#Mock.deleted, 0, "unreadable: hands off")
    equal(ns.Shards.state, "the bags could not be read: hands off")
    state.freeSlotsSecret = false

    -- the hand holds something: the player is moving an item
    Mock.placeItem(1, 4, 2589, "Linen Cloth")
    Mock.settle()
    C_Container.PickupContainerItem(1, 4)
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 0, "a full hand: nothing deleted")
    check(Mock.cursorHeld(), "the hand still holds what the player picked up")
    ClearCursor()

    -- a sort is moving items about
    ns.Sort.state = "pinning"
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 0, "a sort is running: nothing deleted")
    ns.Sort.state = "done"
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 1, "afterwards the shard goes")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0); equal(#ns.blockedActions, 0)
end)

scenario("soul shards: a delete the client refuses puts the shard back and is never reported as done; refused three times on plain key presses, or forbidden once, the key rider gives up and names the macro line - which still works", function()
    local ns, state = start({ soulPouch = POUCH })
    Mock.slash("shards on")
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    state.refuseDeletes = true
    for press = 1, 3 do
        Mock.advance(2)
        Mock.key("W")
        equal(#Mock.deleted, 0)
        check(not Mock.cursorHeld(), "the shard went back to its slot (press " .. press .. ")")
        equal(Mock.itemAt(1, 3), SHARD)
    end
    equal(ns.Shards.stats.refused, 3)
    equal(ns.Shards.stats.deleted, 0, "a refused delete is not counted as one")
    check(ns.Shards.riderOff, "plain key presses are given up for the session")
    check(printed("/fbags shards now"), "the macro line is named")
    state.refuseDeletes = false
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 0, "no further try on a key press")
    Mock.slash("shards now")
    equal(#Mock.deleted, 1, "the macro line deletes it")
    Mock.slash("shards")
    check(printed("use the macro line"), "the status says so too")

    -- forbidden outright (no hardware event behind the key handler): the popup once, then never again
    ns, state = start({ soulPouch = POUCH })
    Mock.slash("shards on")
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.placeItem(1, 5, SHARD, "Soul Shard")
    Mock.settle()
    Mock.runScript(_G.AKForeverBagsShardKeys, "OnKeyDown", "W") -- (not through Mock.key: the client sees no press)
    equal(#Mock.deleted, 0, "nothing deleted")
    equal(#ns.blockedActions, 1, "the client blocked exactly one call - not one per shard")
    check(not Mock.cursorHeld(), "the hand is empty again")
    equal(shardsIn(1), 2, "both shards are where they were")
    check(ns.Shards.riderOff, "the key rider stopped at once")
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 0, "and stays stopped")
    Mock.slash("shards on") -- said again while it is on (the line in a macro): the click itself deletes
    equal(#Mock.deleted, 2, "the click the line ran in deletes both")
    check(ns.Shards.riderOff, "and the key rider stays stopped: a macro pressed over and over never asks for the popup again")
    Mock.slash("shards off")
    Mock.slash("shards on") -- switched off and on: one more try
    check(not ns.Shards.riderOff, "off and on again: the key rider tries again")
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.advance(2)
    Mock.key("E")
    equal(#Mock.deleted, 3, "and deletes at the next key press")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

scenario("soul shards: '/fbags shards on' said again while it is on (the line in a macro, run with every press) says nothing and does the pass itself", function()
    local ns = start({ soulPouch = POUCH })
    Mock.slash("shards on")
    check(printed("soul shards: on"), "switching it on says so")
    local lines = #Mock.printed
    Mock.slash("shards on")
    Mock.slash("shards ON")
    equal(#Mock.printed, lines, "said again with nothing to do: not a word")
    equal(ns:GetOption("shardsAuto"), true, "and it stays on")

    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    equal(#Mock.deleted, 0, "the bag event deletes nothing")
    Mock.slash("shards on")
    equal(#Mock.deleted, 1, "the press the macro ran in deletes the stray shard - no second key needed")
    equal(#Mock.printed, lines + 1, "the first delete of the session is said once")
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.slash("shards on")
    equal(#Mock.deleted, 2)
    equal(#Mock.printed, lines + 1, "and after that nothing, press after press")

    Mock.slash("shards off")
    equal(#Mock.printed, lines + 2, "switching it off says so")
    Mock.slash("shards on")
    equal(#Mock.printed, lines + 3, "and on again says so: a change is always answered")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0); equal(#ns.blockedActions, 0)
end)

scenario("soul shards: '/fbags shards now' works once with the option off (the macro line); the option is kept per character; the key frame is only switched outside a fight", function()
    local ns = start({ soulPouch = POUCH })
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.slash("shards now")
    equal(#Mock.deleted, 1, "the macro line deleted the stray shard")
    equal(_G.AKForeverBagsShardKeys, nil, "still no key frame")
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.key("W")
    equal(#Mock.deleted, 1, "and nothing happens on its own afterwards")

    Mock.setCombat(true)
    Mock.slash("shards on")
    equal(ns:GetOption("shardsAuto"), true)
    equal(_G.AKForeverBagsShardKeys, nil, "in a fight the keyboard switch is left alone")
    Mock.setCombat(false)
    local keys = _G.AKForeverBagsShardKeys
    check(keys and keys.__keyboard and keys.__propagate, "the fight over: the frame listens and passes keys on")
    Mock.settle()
    Mock.advance(2)
    Mock.setCombat(true)
    Mock.key("W")
    equal(#Mock.deleted, 2, "a shard is deleted in a fight too - that is where they come from")
    Mock.slash("shards off")
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 2, "off: nothing is deleted, whatever the frame still hears")
    Mock.setCombat(false)
    check(not keys.__keyboard, "after the fight the frame no longer takes the keyboard")
    equal(#Mock.swallowedKeys, 0, "no key was ever kept from the game")

    -- the next session: the option is remembered, the frame armed at login
    local saved = AKForeverBagsDB
    saved.chars["Purrdee - TestRealm"].options.shardsAuto = true
    start({ soulPouch = POUCH, db = saved })
    check(_G.AKForeverBagsShardKeys and _G.AKForeverBagsShardKeys.__keyboard, "remembered: armed at login")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

------------------------------------------------------------------------
-- Stepping back for another UI ('/fbags ui off', Core.lua)
------------------------------------------------------------------------
scenario("/fbags ui off (another UI has the bags): everything of ours leaves the screen - reagent slots, their backgrounds, the extra row, the docked bag buttons and their arrow, the padlock, the label borders - and the backpack key is the player's again; a setting changed meanwhile is kept, not applied; '/fbags ui on' brings all of it back", function()
    local ns = start()
    Mock.placeItem(1, 4, 4114, "Lion's Gloves")
    Mock.placeItem(2, 6, 3000, "Spirit Staff")
    Mock.openAllBags()
    local window = ContainerFrameCombinedBags
    Mock.mouseFocus = buttonFor(ns, 1, 4)
    AKForeverBags_ToggleOffspec()
    equal(ns:SteppedBack(), false, "not stepped back by default")
    equal(ns.Reagents.moved, 12); equal(BagsBar:GetParent(), window); equal(ns.Labels:Report().borders, 1)
    check(AKForeverBagsLabelMode:IsShown() and AKForeverBagsBagBarToggle:IsShown(), "the padlock and the arrow are there")
    equal(Mock.commandFor("B"), "OPENALLBAGS")
    ns.Labels:Pick("main")
    equal(ns.Labels.markMode, true)

    SlashCmdList.AKFOREVERBAGS("ui off")
    equal(ns:GetOption("ui"), false); equal(ns:SteppedBack(), true)
    check(printed("/fbags ui on"), "the answer names the way back")
    equal(ns.Reagents.moved, 0, "no reagent slot in the bag window")
    equal(window:GetHeight(), Mock.combinedHeight(), "the window has Blizzard's height")
    check(not AKForeverBagsReagentSlots:IsShown(), "no slot backgrounds of ours")
    for slot, button in pairs(reagentButtons()) do
        equal(anchorOf(button).to, ContainerFrame6, "reagent slot " .. slot .. " is back in its own window")
    end
    for index, button in ipairs(window.Items) do
        equal(cellOf(button), index, "slot " .. index .. " in Blizzard's cell")
    end
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "the backpack key is the player's own")
    equal(BagsBar:GetParent(), UIParent, "the bag buttons are back in Blizzard's place")
    check(not AKForeverBagsBagBarToggle:IsShown(), "no arrow")
    check(not AKForeverBagsLabelMode:IsShown(), "no padlock")
    equal(ns.Labels:Report().borders, 0, "no label borders")
    equal(ns.Labels.markMode, false, "mark mode ended with it")
    equal(ns.Labels:Manual(4114), "off", "the label itself is kept")

    -- the bags closed and opened, Blizzard laying everything out again: still nothing of ours
    Mock.closeAllBags(); Mock.openAllBags()
    equal(ns.Reagents.moved, 0); equal(BagsBar:GetParent(), UIParent)
    equal(anchorOf(ContainerFrame6).to, window, "stock: Blizzard's reagent window next to the bag window")
    check(not AKForeverBagsLabelMode:IsShown() and not AKForeverBagsBagBarToggle:IsShown() and not AKForeverBagsReagentSlots:IsShown())
    equal(ns.Labels:Report().borders, 0)
    equal(window:GetHeight(), Mock.combinedHeight())

    -- a label by the key still works: it is data, nothing is drawn for it
    Mock.mouseFocus = buttonFor(ns, 2, 6)
    AKForeverBags_ToggleOffspec()
    equal(ns.Labels:Manual(3000), "main", "labelled by the key")
    equal(ns.Labels:Report().borders, 0, "and still no border")

    -- settings changed while stepped back: kept for later, the screen untouched, and said so
    SlashCmdList.AKFOREVERBAGS("bagbar hide")
    equal(BagsBar:GetParent(), UIParent, "not hidden now")
    check(printed("this setting is kept"), "the command says why nothing happened")
    SlashCmdList.AKFOREVERBAGS("order top")
    equal(cellOf(window.Items[1]), 1, "the grid is not mirrored now")
    SlashCmdList.AKFOREVERBAGS("key on")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK")
    SlashCmdList.AKFOREVERBAGS("ui")
    check(printed("ui: off"), "the status")
    SlashCmdList.AKFOREVERBAGS("ui sideways")
    check(printed("usage: /fbags ui"))
    SlashCmdList.AKFOREVERBAGS("diag")
    equal(AKForeverBagsDB.diag.options.ui, false, "the report says so")

    SlashCmdList.AKFOREVERBAGS("ui on")
    equal(ns:SteppedBack(), false)
    equal(ns.Reagents.moved, 12, "the reagent slots are back")
    equal(ns.Reagents.order, "top", "with the order asked for meanwhile")
    equal(BagsBar:GetParent(), AKForeverBagsHidden, "and the bag buttons hidden, as asked for meanwhile")
    check(AKForeverBagsLabelMode:IsShown(), "the padlock is back")
    equal(ns.Labels:Report().borders, 2, "and both labelled items wear their border")
    equal(Mock.commandFor("B"), "OPENALLBAGS")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

scenario("/fbags ui off is kept per character and nothing is ever built: next session no reagent slots, no slot backgrounds, no padlock, no arrow, the bag buttons and the key never touched", function()
    start()
    SlashCmdList.AKFOREVERBAGS("ui off")
    local saved = AKForeverBagsDB
    equal(saved.chars["Purrdee - TestRealm"].options.ui, false, "saved with the character")
    local ns = start({ db = saved })
    equal(ns:SteppedBack(), true, "remembered")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "the key was never taken")
    equal(BagsBar:GetParent(), UIParent, "the bag buttons were never moved")
    Mock.openAllBags()
    equal(ns.Reagents.moved, 0)
    equal(_G.AKForeverBagsLabelMode, nil, "no padlock was built")
    equal(_G.AKForeverBagsBagBarToggle, nil, "no arrow was built")
    equal(_G.AKForeverBagsLabelMarks, nil, "no border frame was built")
    check(not (_G.AKForeverBagsReagentSlots and AKForeverBagsReagentSlots:IsShown()), "no slot backgrounds")
    equal(anchorOf(ContainerFrame6).to, ContainerFrameCombinedBags, "Blizzard's reagent window where Blizzard puts it")
    for index, button in ipairs(ContainerFrameCombinedBags.Items) do
        equal(cellOf(button), index, "slot " .. index .. " in Blizzard's cell")
    end
    -- another character on the account is not stepped back
    ns = start({ db = saved, playerName = "Otherone" })
    equal(ns:SteppedBack(), false, "per character")
    equal(Mock.commandFor("B"), "OPENALLBAGS")

    -- separate bag windows, where the key override needs no merge: stepping back gives the key back there too
    start({ separateBags = true })
    equal(Mock.commandFor("B"), "OPENALLBAGS")
    SlashCmdList.AKFOREVERBAGS("ui off")
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "separate bags: the backpack key is the player's own")
    SlashCmdList.AKFOREVERBAGS("ui on")
    equal(Mock.commandFor("B"), "OPENALLBAGS", "and ours again with 'ui on'")
end)

scenario("/fbags ui off keeps the bag functions: the sort still puts the pinned items at the bottom - read from Blizzard's bag window while it is open, nothing of it moved - and soul shards outside a full pouch still go at the next key press", function()
    local ns = start() -- a shaman: the four totems are pinned out of the box
    SlashCmdList.AKFOREVERBAGS("ui off")
    Mock.placeItem(1, 3, 5175, "Earth Totem")
    Mock.placeItem(2, 7, 5176, "Fire Totem")
    Mock.placeItem(0, 1, 2589, "Linen Cloth")
    Mock.openAllBags()
    SlashCmdList.AKFOREVERBAGS("sort")
    Mock.settle()
    local rounds = 0
    while ns.Sort.state == "pinning" and rounds < 8 do
        Mock.settle()
        rounds = rounds + 1
    end
    equal(ns.Sort.state, "done")
    local bottom = ns.Reagents:BottomCells(2)
    equal(Mock.itemAt(bottom[1].bag, bottom[1].slot), 5175, "Earth Totem at the very bottom right")
    equal(Mock.itemAt(bottom[2].bag, bottom[2].slot), 5176, "Fire Totem beside it")
    for index, button in ipairs(ContainerFrameCombinedBags.Items) do
        equal(cellOf(button), index, "the sort moved items, not Blizzard's buttons (slot " .. index .. ")")
    end
    equal(ns.Reagents.moved, 0)

    ns = start({ soulPouch = POUCH })
    SlashCmdList.AKFOREVERBAGS("ui off")
    Mock.slash("shards on")
    fillPouch(10)
    Mock.placeItem(1, 3, SHARD, "Soul Shard")
    Mock.settle()
    Mock.advance(2)
    Mock.key("W")
    equal(#Mock.deleted, 1, "the stray shard is deleted")
    equal(#Mock.swallowedKeys, 0, "and the key went on to the game")
    equal(#Mock.taintViolations, 0); equal(#Mock.forbiddenCalls, 0)
end)

scenario("/fbags ui off in a fight: what the game protects there (the key, the bag buttons) waits for the end of the fight, and the command says so", function()
    local ns = start()
    Mock.openAllBags()
    Mock.setCombat(true)
    SlashCmdList.AKFOREVERBAGS("ui off")
    equal(Mock.commandFor("B"), "OPENALLBAGS", "changing bindings is protected in a fight")
    check(printed("when the fight ends"), "said so")
    Mock.setCombat(false)
    equal(Mock.commandFor("B"), "TOGGLEBACKPACK", "the fight over: the key is the player's again")
    equal(BagsBar:GetParent(), UIParent, "and the bag buttons in Blizzard's place")
    equal(ns.Reagents.moved, 0)
end)

scenario("a known UI or bag addon loaded: one line, once per character, names '/fbags ui off' - nothing is switched by itself; no such addon, or already stepped back: not a word", function()
    local ns = start({ addons = { EllesmereUI = true } })
    check(printed("EllesmereUI"), "the hint names the addon it saw")
    check(printed("/fbags ui off"), "and the command")
    equal(ns:SteppedBack(), false, "nothing is switched without the player's say")
    equal(Mock.commandFor("B"), "OPENALLBAGS")
    local saved = AKForeverBagsDB
    start({ addons = { EllesmereUI = true }, db = saved })
    check(not printed("/fbags ui off"), "said once: not again next session")

    start()
    check(not printed("/fbags ui off"), "no such addon: no hint")
    SlashCmdList.AKFOREVERBAGS("ui off")
    saved = AKForeverBagsDB
    start({ addons = { Baganator = true }, db = saved })
    check(not printed("/fbags ui off"), "already stepped back: no hint")

    -- a client that will not say which addons are loaded: no hint, no error
    start({ addons = { ElvUI = true }, addonsSecret = true })
    check(not printed("/fbags ui off"), "unreadable: nothing said")
end)

Mock.realPrint(string.format("\n%d passed, %d failed", passed, #failures))
if #failures > 0 then
    os.exit(1)
end
