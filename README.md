# AKForeverBags

Bag window fixes for **World of Warcraft: Forever** (Interface `16001`).

> Part of a small family of addons built for the **WoW: Forever** game mode, with one mission: **minimalistic UI additions that bring out the utility
> Blizzard's UI does not give - minimal in nature, no Lua errors, always smooth.**

Status: **0.3.0 (2026-09-26)** docks the bag buttons under the bag window (see below; 25 scenarios, not yet checked in
the game). 0.2.x, proven in the game - reagent slots in cells 45-48 of Blizzard's own top row, merged in
and out of fights, the "key ring" bug fixed and confirmed, 0 errors and 0 blocked actions in every report.
Then trimmed to the mission: **no timers, no polling** (the addon only runs when Blizzard lays out a bag
window, on a mouse button in the bag window, on an option change and at the end of a fight), nothing of ours
covers any of Blizzard's buttons, the bug-hunt instrumentation is gone. 20 scenarios against a mock of
Blizzard's bag code; 30 of 30 deliberate breakages of the addon are caught by them.

**The performance promise is measured, not claimed** (`lua tests/bench.lua`, and a scenario holds the budgets):

| action | layout passes | reads of Blizzard's frames | writes |
|---|---|---|---|
| bags open or closed, nothing happening | 0 | 0 | 0 |
| a click in the bag window (item, key ring, drag) | 0 | 10-12 | the raise only |
| opening all bags | one per window Blizzard lays out | ~90 | anchors, height, raise |

(A click used to run four full layout passes - ~240 reads; found by measuring, 2026-09-20.) In the game,
`/fbags diag` saves the same gauge (`work`: layout passes, milliseconds spent, the slowest pass, raises on
clicks) next to what the client itself says the addon costs (`performance`: memory, `C_AddOnProfiler`).

## Install

From [CurseForge](https://www.curseforge.com/wow/addons/akforeverbags) or
[Wago Addons](https://addons.wago.io/addons/akforeverbags) (game version *World of Warcraft: Forever*), or
unpack a [release zip](https://github.com/ajkatz/AKForeverBags/releases) into
`_classic_beta_\Interface\AddOns\`. It works out of the box; `/fbags` lists the commands.

Settings are saved per character, under the character's full name and realm, and come back on your next
login. Client build 1.60.1.70170 (Oct 1 2026) reads addon settings back again; it also moved a character's
surname into the realm slot of `UnitName`, which split profiles for a day. Profiles saved under either
spelling, and those of a cold login, are folded into one the first time each character logs in. The
saved-settings bridge of the earlier beta builds (`tools/Install-SavedStateBridge.ps1`) is no longer needed:
run it with `-Remove`.

## The reagent bag's slots, in the bag window's own grid

Forever has a reagent bag slot - but Blizzard's combined bag view only takes the backpack and bags 1-4
(`ContainerFrame_IsGenericHeldBag`). The reagent bag, bag 5, always gets a window of its own
(`ContainerFrame6`), opened next to the combined window by *Open All Bags*.

AKForeverBags puts its slots **into the combined window's grid, as a continuation of the normal slots**, and
gives each of them a **slot background in another colour** (green; with a thin rim that still shows around
an item). No section of their own, no header: Blizzard fills its grid from the bottom right, which leaves
the left end of the top row empty - the reagent slots take those cells, then rows of their own on top, and
the window grows by exactly the rows that are needed (none, if they fit into the gap). None of Blizzard's
normal slots is moved. (Or, with `/fbags reagents bottom`, the reagent slots take the bottom rows and
Blizzard's slots move up by that many - asked for on CurseForge.)

| | |
|---|---|
| `/fbags on` / `off` | the merge (default on). Off = Blizzard's separate reagent window, as before |
| `/fbags show` / `hide` | reagent slots shown in the grid (default) / put away - the bag window then looks stock. Remembered over a logout |
| `/fbags key on` / `off` | the backpack key opens all bags: the reagent bag too, and in separate bag windows every bag (default on, see below) |
| `/fbags order top` / `bottom` | where the backpack stands in the combined window: `bottom` (default) is Blizzard's layout since client build 70291 (Oct 8 2026), `top` the picture before it - the backpack's first slot top left. Blizzard's buttons, only re-anchored, after every layout of Blizzard's |
| `/fbags reagents top` / `bottom` | where the reagent slots stand: `top` (default) after the last of Blizzard's cells, `bottom` in the bottom rows with Blizzard's slots moved up above them. Composes with `order` |
| `/fbags status`, `/fbags diag` | what it is doing; a report into the settings file (then `/reload`) |

### How - and what it deliberately does not do

The reagent slots in the grid are **Blizzard's own item buttons**: still children of Blizzard's reagent
window, still filled, updated, searched, sorted and clicked by Blizzard's own secure code. Using,
dragging, splitting, selling, linking - nothing is re-implemented, no item data is ever read here (so
nothing can be "secret" to us in a fight). The addon only says where things stand:

* the reagent window is pushed off the screen (still open: its buttons only exist while it is);
* the combined window's grid is READ from Blizzard's own buttons (`AnchorUtil.GridLayout`: every button
  anchored `BOTTOMRIGHT` to the money row's `TOPRIGHT`, 42 px apart, 10 wide, from the bottom right) - a
  layout that does not look like that (gamepad mode, a future build) or an unreadable anchor means hands off;
* the reagent buttons are re-anchored to the same money row, into the cells after Blizzard's last one, in
  Blizzard's order (highest slot first, so slot 1 ends up top left);
* the reagent window is kept **in front of the bag window** (next section);
* the combined window is made taller by the extra rows (`SetHeight` on top of the height Blizzard gave it,
  read off the window itself in the anchors pass - a post-hook on its `UpdateFrameSize` method broke every
  bag opening on build 70009, so nothing of Blizzard's is hooked for the height any more);
* the coloured slot backgrounds are OUR textures on OUR frame (a child of the bag window) - item buttons
  have no background of their own (in the combined window Blizzard gives each of its buttons one,
  `ItemSlotBackgroundCombinedBagsTemplate`; ours is that art, tinted). Nothing is created on Blizzard's buttons.

### In front of the bag window (the "key ring" bug, 2026-09-20)

Reported: *a click on the key ring makes the reagent items vanish - the green slots stay, and hovering shows
no tooltip.* Every getter said the buttons were shown, visible, at full alpha, where they belong; with
`showKeyring = 0` the click does not run one line of Blizzard's Lua that changes anything.

Blizzard's bag windows live in **two `toplevel` frames**: the combined window itself, and
`ContainerFrameContainer`, the full-screen parent of every separate bag window - the reagent window among
them. A toplevel frame *flattens its render layers*: everything in it is drawn as **one unit**, and which
of two such units is in front is decided by **which was raised last** - not by the strata or level of
anything inside them (the `HIGH` strata the moved buttons once got changed nothing, and is gone). A mouse
button going down anywhere in the combined window's unit raises it over the reagent window's unit, and so
over the reagent slots standing in its grid: items gone, our slot backgrounds (the combined window's
children) still there, the mouse no longer reaching the slots. The key ring is merely the one bag bar button
whose click leaves the bags open - and an addon that docks the bag bar *into* the bag window
(AKForeverActionBars does) makes it part of that unit.

The way back is the call Blizzard's own code makes whenever a bag window opens
(`ContainerFrame_GenerateFrame`: `frame:Raise()`) - the reason the slots *are* in front right after *Open
All Bags*. AKForeverBags makes it (on the reagent window, and on its toplevel parent) when the slots are
merged, after every `UpdateContainerFrameAnchors`, and on `GLOBAL_MOUSE_DOWN` / `_UP` over anything in the
bag window - at once and once more a frame later, in case the client raises after it has told us (a held
button is a drag: the slots must be there to be dropped on). Nothing is raised while nothing happens, so a
window you put over your bags stays there. Confirmed in the game on 2026-09-20 with a probe that has since
been removed: with the mouse over a merged reagent slot after key ring clicks, the *slot* had the mouse
every time; both frames measured `IsToplevel()`; frame levels unchanged after 17 raises.

The bag bar's **reagent bag button stays Blizzard's**: a click there closes the reagent window (and with it
the merged slots - they only exist while it is open), the next click brings them back. An earlier version
laid a button of its own over it to swallow that click; it also swallowed picking the bag up, swapping and
unequipping it - so it is gone, and nothing of ours covers any of Blizzard's buttons.

Every path in Blizzard's `ContainerFrame.lua` that sizes a bag window or lays out its buttons ends in the
global `UpdateContainerFrameAnchors()`. One `hooksecurefunc` post-hook there re-applies all of this in
the same frame (no flicker). Every call site of `UpdateItemLayout()` in that file is followed by it
(checked in the `forever` branch of wow-ui-source), so there is no watchdog and no timer at all.

**Never done** - the bag code is where "action blocked" taint traditionally starts:

* calling Blizzard's bag functions (`OpenBag`, `ToggleAllBags`, `frame:Update` ...): run by an addon they
  write tainted values into the bag frames;
* re-parenting an item button (its code asks `self:GetParent()` for bag window methods - the lesson of
  AKForeverCombatTimers' target cast bar);
* showing / hiding a bag window, `SetScript` / `HookScript` on Blizzard's frames, writing any field on them.

That is why the **backpack key** gets an override binding to Blizzard's own *Open All Bags* command: the
reagent window has to be open for its buttons to exist, the backpack key alone opens only the combined
window (`ToggleBackpack_Combined`), and an addon must not open it. With the override the key press runs
Blizzard's `ToggleAllBags()` securely. A click on the backpack *button* still opens the combined window
alone - then the reagent slots simply are not there. The test mock fails a scenario on every one of the things above.

Getters on Blizzard's frames can answer with secret values on this client: anything unreadable means
hands off. In a fight the frames are only moved because they are not protected (if they ever are, it
waits for the end of the fight).

Known limits: Blizzard works out the bag windows' scale and columns before our extra rows are added (only
matters when the bag window nearly fills the screen's height), and while the bank is open it still
reserves a column for the parked reagent window.

## The bag buttons, docked under the bag window (0.3.0)

On Forever a bag is swapped by dropping the new one on a **bag slot button** - and those only exist on
Blizzard's bag bar (`BagsBar`, bottom right next to the micro menu); the combined bag window has no bag slots
of its own (its header is search box + sort button; Blizzard's `GamepadBagBar` lives in that header, but only
in gamepad mode, which removes those two). Whoever puts Blizzard's bottom fixtures away - AKForeverActionBars
parks its action bars and micro menu - is left with the bar floating on its own, or, hidden, with no way to
swap a bag. So the bar is **docked**: made a child of the combined bag window, hanging under its right end,
with a little arrow of ours beside it that folds it away and brings it back. It shows, hides and scales with
your bags by itself, and every button on it is still Blizzard's own.

| | |
|---|---|
| `/fbags bagbar window\|show\|hide` | `window` (default): docked under the bag window; with separate bag windows (combined view off) it shows in Blizzard's place while a bag is open. `show`: Blizzard's place, always. `hide`: never |
| `/fbags bagbar fold\|unfold` | what the arrow under the bag window's right corner does. Remembered over a logout |

How, within this addon's rules: `SetParent` and the raw `ClearAllPointsBase` / `SetPointBase` only - the bar is
an Edit Mode system whose `SetPoint` and `ClearAllPoints` are Lua overrides doing Edit Mode bookkeeping, and
addon code running those writes tainted values into Edit Mode; nothing is written on the frame; and no timer:
the arrangement is re-applied from the same `UpdateContainerFrameAnchors` post-hook that places the reagent
slots, from the two full-screen panel hooks (Blizzard moves the bag windows and the bag bar onto a full-screen
panel while one is open, `ReparentContainerFrames`), on Edit Mode layouts, when the combined-bags setting
changes and at login - never while Edit Mode is open, where the bar is yours to drag. Checked in Blizzard's
source first: the bar's code never asks for its parent, the bag windows anchor to the screen and not to the
bar (no circular anchor), Blizzard keeps 85 px free under the first bag window (`CONTAINER_OFFSET_Y`) and the
bar is 45 high. "Blizzard's place" is the last parent / anchor seen that was not ours, so `show` respects
where Edit Mode put the bar. While Blizzard's own main action bar is on the screen the bar is never docked:
that bar's right end cap is anchored to it (`EndCapRight -> BagsBar` in the Edit Mode presets) and would
wander off with it. Worked out and proven in the game as part of AKForeverActionBars 0.5.5 - 0.5.6; moved
here in 0.3.0 because it is about bags (that addon leaves the bar alone while this one runs).

To take a bag OFF without the buttons: `/run PickupBagFromSlot(C_Container.ContainerIDToInventoryID(4)) PutItemInBackpack()`
(bag 1-4 counted from the backpack, the bag must be empty) - what Blizzard's own "Unequip Bag" menu entry runs.

## Sorting, and what stays at the bottom

Blizzard's combined bag window has a sort button at its top right, next to the search box. (On client builds
up to 70338 it drew nothing - its artwork was missing - and this addon showed a button of its own; build
1.60.1.70425 brought the artwork back, so there is no button of ours any more.) What the addon adds happens
around that sort: first every item that belongs in the **reagent pouch** (the client says which - a bag's
family against an item's) is moved into a free pouch slot; then Blizzard's own sort, `C_Container.SortBags()`;
then the items you pinned are swapped into the **bottom-right cells** of the window - visually the bottom, in
either `/fbags order`, and right above the reagent rows when `/fbags reagents bottom` has put those there.
That is a stable move: everything else keeps the order the sort gave it and closes up, like a list
deletion and an insert at the end. It is worked out as one permutation of the cells and done in two rounds
of simultaneous swaps on disjoint slots (any permutation is the product of two involutions), each round
waited out, using nothing but the client's own item-moving calls. A shaman starts with the four totems
pinned.

**Labels** stack the bags in groups after a sort, from the bottom up: Permanent (the pins), Profession
tools, Main spec, Off spec, Trade goods, Consumables, Quest items, then everything unlabelled in the order
the sort left it, and Junk (greys) in the top cells. Trade goods, consumables, quest items, junk and the
old profession tools label themselves from the item; Main spec and Off spec you set by hand, and a label
you set always wins ("No label" too). Click the padlock hanging under the bag window's bottom-left corner,
pick a label from the list beside the window, then left-click items to give them that label (again to
take it off); the client picks the item up on that click and the addon puts it straight back. The padlock
again, or closing the bags, finishes. The key binding "Label the item under the mouse" (Key Bindings >
AddOns > AKForeverBags) does the same with the label picked last. Hand-set labels wear a border in the
label's colour - trade goods (cyan) and quest items (orange) wear theirs by themselves - and are kept per character, by item (every copy counts). Nothing of Blizzard's is hooked
or covered: the addon only reads what is under the mouse, and the borders are on a frame of its own.

`/fbags sort` runs the whole pass. And every sort the client runs on its own - Blizzard's button, `/sort` -
is followed by the same pass minus the sort itself: the pouch fill (with one more sort of the client's to
close the gaps, if anything went in), then the pins. That is a post-hook on `C_Container.SortBags`;
`/fbags sort auto off` switches it off.

```
/fbags sort                the pouch first, the client's sort, then the pinned items at the bottom
/fbags sort auto on|off    whether the client's own sort gets the pouch fill and the pins too (default on)
/fbags pin <name or link>  keep that item at the bottom (first pinned = bottom-right corner)
/fbags unpin <name>        forget it
/fbags pins                what is pinned
/fbags labels              the labels set by hand ('labels clear' takes them off; 'labels auto on|off')
```

Nothing runs in a fight, and nothing starts while the cursor holds something.

## Soul shards that do not fit the pouch

A warlock's soul pouch holds the shards worth keeping; with it full, every Drain Soul puts one more into the
ordinary bags. `/fbags shards on` (off by default, kept per character) deletes those:

- **Only outside a full pouch.** While a bag made for shards (read from the client: the bag's family against
  the shard's) has a free slot, a stray shard is moved into it - on the bag update, no key needed, one at a
  time. With no such bag equipped nothing is ever deleted.
- **At your next key press.** `DeleteCursorItem` is restricted (`HasRestrictions` in the API docs, build
  71139): outside a key press or click it is a forbidden action. So a bag update only notes the stray
  shards, and the delete rides the next key going down - a frame of ours hears every key and passes it on
  untouched (`SetPropagateKeyboardInput`, confirmed before it takes the keyboard, switched only outside a
  fight). A held key repeating is no press to the client and is skipped. Up to four shards per press.
- **Or from a macro.** `/fbags shards now` does one pass, silently, with the option on or off:

  ```
  #showtooltip
  /cast Drain Soul
  /fbags shards now
  ```

  `/fbags shards on` as the macro line does the same: said again while the option is on, it says nothing and
  runs the pass in that press. Only a change (off to on, on to off) is answered in the chat.

- **Nothing but a soul shard.** The slot is read again at the press, the shard picked up, the hand checked
  to hold exactly item 6265, and only then deleted; anything else goes straight back. A delete the client
  refuses puts the shard back and is counted as refused, never as done; refused three times on plain key
  presses (or forbidden once) the key rider gives up for the session and names the macro line.
- Hands off while the cursor holds something, while a sort is running, and whenever the bags cannot be read.

```
/fbags shards              how things stand
/fbags shards on|off       delete stray shards at the next key press (default off)
/fbags shards now          one pass, for a macro
```

## Another UI draws your bags: `/fbags ui off`

With EllesmereUI, ElvUI or a bag addon in charge of the bags, AKForeverBags can step back and keep only
what works without drawing:

| Gone while stepped back | Still working |
|---|---|
| reagent slots in the bag window, their backgrounds, the extra rows | `/fbags sort`: the pouch fill, then your pins and label groups |
| the docked bag buttons and their arrow (they stay where the game or the other UI has them) | labels set with the key binding |
| the padlock and the label borders | soul shards (`/fbags shards`) |
| the backpack key opening all bags (the key is yours again) | `/fbags pin`, `/fbags labels`, `/fbags diag` |

- **How.** While option `ui` is off, the on-screen options (`merge`, the key, `bagbar`, `order`) read as
  the values that leave the game's own picture alone, and every module undoes its own doing by the path
  `/fbags off`, `key off` and `bagbar show` have always taken. What you had set stays saved: `/fbags ui on`
  brings it back, and a setting changed meanwhile is kept and says so.
- **The limit.** Pins and label groups go to "the bottom", and the bottom is read from the game's own bag
  window. With that window never opened (the other UI replaced it) the sort still fills the pouch and runs
  the client's sort, but cannot place pins or groups.
- **Never by itself.** Per character, by the command only. A known UI or bag addon loaded at login gets
  one line naming the command, once.

```
/fbags ui              how things stand
/fbags ui off          step back: nothing on the screen, the bag functions kept
/fbags ui on           everything back as you had it set (default)
```

## Development

```
lua tests/run.lua      # scenarios (fail on any Lua error, taint risk, forbidden call in combat, blown budget)
lua tests/bench.lua    # work per player action
```

Releases: a pushed tag (`v0.2.0`) runs the tests and the [BigWigs packager](https://github.com/BigWigsMods/packager)
(`.github/workflows/release.yml`, `.pkgmeta`), which uploads to CurseForge, Wago and GitHub Releases.
`docs/LISTING.md` holds the marketplace text.

`tools/Install-SavedStateBridge.ps1` installed the saved-settings bridge the beta builds before 1.60.1.70170
needed (they wrote SavedVariables but never read them back); since that build it is only kept for `-Remove`.
