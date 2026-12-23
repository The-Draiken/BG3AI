-- CloneBelongingsService.lua
--
-- What an NPC wears and carries goes with them when they join the party as a
-- clone (NpcCloneService.lua).
--
-- WHY: the clone is a new character with empty bags. Clothes that are part of
-- an NPC's look are given to it as items (ImmersiveNudity), but Mari in the
-- Dank Crypt has none in her look: what she wears are real items, and those
-- stayed behind on the hidden NPC. Her clone stood there undressed, with
-- nothing in her bags.
--
-- JOINING (Belongings.Take): everything the NPC wears and carries moves to the
--   clone, which puts on what the NPC wore. A slot that holds something
--   already (clothes from the look, or what the player gave the clone) is left
--   alone, and the NPC's piece stays in the clone's bags. The NPC gets plain
--   copies of its clothes, armour and weapons, so that it isn't undressed or
--   unarmed when it stands in for a conversation. A merchant's stock stays
--   with the merchant: only what they wear moves.
-- LEAVING, when the original comes back (Belongings.GiveBack): what the clone
--   still has of all that goes back to the NPC, which puts it on again, and the
--   copies of those pieces are deleted. What the player gave the clone stays
--   with the clone. Story items and the party's gold stay with the party, as
--   when the game sends a companion away (Belongings.LeaveWithParty).
-- A CLONE THAT CAN'T COME BACK (the NPC died, or turned on the party, in a
--   scene): what is left on it goes to the player (Belongings.HandOver).
-- A clone made before this existed gets the NPC's things after the next load.
--
-- Items are moved with the calls the game's own scripts use for this
-- (Unequip and ToInventory: Orin's belongings in Act3b_LOW_BhaalTemple.txt;
-- TemplateAddTo and Equip: Hirelings.txt), then looked for: one that didn't
-- arrive is sent again, and stays where it is if that doesn't help either.
--
-- Console: !bg3ai_clone_things <n|name>, in NpcCloneService.lua.
-- Log: bg3ai_npc_clones.log, lines with "belongings".

BG3AI = BG3AI or {}
BG3AI.CloneBelongings = BG3AI.CloneBelongings or {}

local Belongings = BG3AI.CloneBelongings

local NIL_UUID = "00000000-0000-0000-0000-000000000000"
-- Items made from clothes in a look (ImmersiveNuditySEPatch.lua).
local LOOK_ITEM_MARK = "IMNSEP_Look_"
local GOLD_TEMPLATE = "1c3c9c74-34a1-4685-989e-410dc080be6f"

-- Equipment slots (CharacterStateService's slot keys), in the order things are
-- put on: the off hand first, because a lone weapon goes to the main hand.
-- copy: the NPC gets a copy of what it wore there. Not of jewellery, which
-- hardly shows and may be one of a kind.
local SLOTS = {
  { key = "Helmet", copy = true },
  { key = "Breast", copy = true },
  { key = "Cloak", copy = true },
  { key = "Gloves", copy = true },
  { key = "Boots", copy = true },
  { key = "Underwear", copy = true },
  { key = "VanityBody", copy = true },
  { key = "VanityBoots", copy = true },
  { key = "Amulet" },
  { key = "Ring" },
  { key = "Ring2" },
  { key = "MusicalInstrument" },
  { key = "MeleeOffHand", copy = true, pair = "MeleeMainHand" },
  { key = "MeleeMainHand", copy = true, pair = "MeleeOffHand" },
  { key = "RangedOffHand", copy = true, pair = "RangedMainHand" },
  { key = "RangedMainHand", copy = true, pair = "RangedOffHand" },
}

local LOOK_MS = 300                 -- between looking whether the items have arrived
local LOOKS = 14                    -- after that, what hasn't arrived stays where it is
local SEND_AGAIN = { [4] = true, [8] = true }
local MOVE_EVERYTHING = 11          -- the last resort, when everything was meant to move
local WEAR_STEP_MS = 150            -- between two pieces being put on
local NEW_CLONE_WEAR_MS = 2000      -- a new clone puts the look's own clothes on first
local COPY_WAIT_MS = 10000          -- a copy arriving later than this is not one of ours
local READ_AGAIN_MS = 1500          -- the slow way of reading an inventory takes a moment
local JOB_LIMIT_MS = 30000

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------
local function log(message)
  local clones = BG3AI.Clones
  if clones ~= nil and clones.Log ~= nil then
    clones.Log(message)
    return
  end
  _P("[BG3AI][Clones] " .. tostring(message))
end

local function runSafely(context, callback)
  local ok, err = pcall(callback)
  if not ok then
    log("belongings: " .. context .. " failed: " .. tostring(err))
  end
  return ok
end

local function wait(ms, callback)
  if Ext == nil or Ext.Timer == nil or Ext.Timer.WaitFor == nil then
    runSafely("timer", callback)
    return
  end
  Ext.Timer.WaitFor(ms, function() runSafely("timer", callback) end)
end

local function nowMs()
  local ok, value = pcall(function() return Ext.Timer.MonotonicTime() end)
  return ok and tonumber(value) or 0
end

local function osiCall(name, ...)
  local fn = Osi ~= nil and Osi[name] or nil
  if fn == nil then
    return false
  end
  return (pcall(fn, ...))
end

local function osiQuery(name, ...)
  local fn = Osi ~= nil and Osi[name] or nil
  if fn == nil then
    return nil
  end
  local ok, value = pcall(fn, ...)
  if ok then
    return value
  end
  return nil
end

local function osiTrue(name, ...)
  local value = osiQuery(name, ...)
  return value == 1 or value == true
end

local function guidKey(guid)
  if guid == nil then
    return nil
  end
  local text = string.lower(tostring(guid))
  return string.match(text, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$") or text
end

local function sameGuid(a, b)
  return a ~= nil and b ~= nil and guidKey(a) == guidKey(b)
end

local function isNull(guid)
  return guid == nil or guid == "" or guidKey(guid) == NIL_UUID
end

local function inWorld(character)
  local ok, entity = pcall(function() return Ext.Entity.Get(character) end)
  return ok and entity ~= nil
end

local function held(item, holder)
  return osiTrue("IsInInventoryOf", item, holder) or sameGuid(osiQuery("GetInventoryOwner", item), holder)
end

local function amountOf(item)
  return math.max(1, tonumber(osiQuery("GetStackAmount", item)) or 1)
end

local function goldOf(character)
  return tonumber(osiQuery("GetGold", character)) or 0
end

local function moveGold(from, to, amount)
  if amount > 0 then
    osiCall("AddGold", from, -amount)
    osiCall("AddGold", to, amount)
  end
end

-- The clone, not the NPC, is the one out in the world.
local function cloneIsOut(record)
  local clones = BG3AI.Clones
  return clones ~= nil and clones.CloneIsOut ~= nil and clones.CloneIsOut(record) == true
end

local function isLookItem(item)
  return string.find(tostring(osiQuery("GetTemplate", item) or ""), LOOK_ITEM_MARK, 1, true) ~= nil
end

local function namesOf(entries)
  local names = {}
  for _, entry in ipairs(entries) do
    names[#names + 1] = tostring(entry.Name) .. (entry.Slot ~= nil and (" (" .. entry.Slot .. ")") or "")
  end
  return #names > 0 and table.concat(names, ", ") or "nothing"
end

-- ---------------------------------------------------------------------------
-- What someone has
-- ---------------------------------------------------------------------------

-- What this character has: callback(worn, bags, inside), nil when it can't be
-- read. Lists of {Item, Name, Template, Slot (worn ones), Fixed (can't be
-- picked up: a beast's claws)}; what is inside one of their bags (the third
-- list) moves along with the bag.
local function belongingsOf(character, callback)
  local state = BG3AI.CharacterState
  if state == nil or state.RefreshInventory == nil or state.CaptureEquipment == nil then
    callback(nil)
    return
  end
  local function sort(snapshot)
    local okWorn, equipment = pcall(state.CaptureEquipment, character, snapshot)
    if not okWorn or type(equipment) ~= "table" then
      log("belongings: reading what " .. tostring(character) .. " wears failed: " .. tostring(equipment))
      callback(nil)
      return
    end
    local worn, bags, inside, seen = {}, {}, {}, {}
    local function add(list, item, slot)
      local key = guidKey(item.guid)
      if isNull(item.guid) or seen[key] then
        return
      end
      seen[key] = true
      local name = tostring(item.name or "")
      list[#list + 1] = { Item = tostring(item.guid), Slot = slot, Template = item.template,
        Name = name ~= "" and name or tostring(item.stat or item.guid), Fixed = item.can_pick_up == false }
    end
    for _, item in ipairs(equipment.items or {}) do
      add(worn, item, tostring(item.slot_key or "Unknown"))
    end
    for _, item in ipairs((snapshot or {}).items or {}) do
      local holder = osiQuery("GetDirectInventoryOwner", item.guid)
      add((isNull(holder) or sameGuid(holder, character)) and bags or inside, item, nil)
    end
    callback(worn, bags, inside)
  end
  local ok, snapshot, probe = pcall(state.RefreshInventory, character)
  if ok and type(snapshot) == "table" and type(probe) == "table" and probe.available == true then
    sort(snapshot)
    return
  end
  -- The game lists the items one by one; RefreshInventory has asked for it.
  wait(READ_AGAIN_MS, function()
    sort((state.InventoryCache or {})[tostring(character)])
  end)
end

Belongings.Read = belongingsOf -- LeaveAreaService.lua reads them too

-- Someone with goods of their own to sell keeps those.
local function isMerchant(npc)
  local merchant = false
  pcall(function()
    for _, treasure in pairs(Ext.Entity.Get(npc).ServerCharacter.Template.TradeTreasures) do
      local name = tostring(treasure)
      if name ~= "" and name ~= "Empty" then
        merchant = true
      end
    end
  end)
  return merchant
end

-- ---------------------------------------------------------------------------
-- Moving and wearing
-- ---------------------------------------------------------------------------
local function send(entry, from, to)
  if entry.Slot ~= nil or osiTrue("IsEquipped", entry.Item) then
    osiCall("Unequip", from, entry.Item)
  end
  osiCall("ToInventory", entry.Item, to, amountOf(entry.Item), 0, 1)
end

-- Moves the entries' items; done(arrived, missing). One that joined a stack
-- the other had already is among the arrived, with Joined set. everything:
-- these are all the things `from` has.
local function moveAll(entries, from, to, everything, done)
  if #entries == 0 then
    done({}, {})
    return
  end
  for _, entry in ipairs(entries) do
    send(entry, from, to)
  end
  local looks = 0
  local function look()
    looks = looks + 1
    local arrived, missing = {}, {}
    for _, entry in ipairs(entries) do
      entry.Joined = not osiTrue("Exists", entry.Item) and not inWorld(entry.Item) or nil
      local list = (entry.Joined or held(entry.Item, to)) and arrived or missing
      list[#list + 1] = entry
    end
    if #missing == 0 or looks >= LOOKS then
      for _, entry in ipairs(arrived) do
        -- Whoever has it now owns it, so that it never counts as stolen.
        if not entry.Joined then
          osiCall("ClearOwnership", entry.Item)
          osiCall("SetOwner", entry.Item, to)
        end
      end
      done(arrived, missing)
      return
    end
    if SEND_AGAIN[looks] then
      for _, entry in ipairs(missing) do
        send(entry, from, to)
      end
    elseif everything and looks == MOVE_EVERYTHING then
      osiCall("MoveAllItemsTo", from, to, 1, 1, 1, 1)
    end
    wait(LOOK_MS, look)
  end
  wait(LOOK_MS, look)
end

-- The character puts on the worn ones among the entries. replace: over
-- anything but the look's own clothes; otherwise only where the slot is free.
-- Hands go in pairs, or a two-handed weapon would knock a shield away.
-- done(put on, left in the bags).
local function putOn(character, entries, replace, done)
  local bySlot = {}
  for _, entry in ipairs(entries) do
    if entry.Slot ~= nil then
      bySlot[entry.Slot] = entry
    end
  end
  belongingsOf(character, function(worn)
    local wornIn = {}
    for _, entry in ipairs(worn or {}) do
      wornIn[entry.Slot] = entry
    end
    local function taken(slot)
      local there = slot ~= nil and wornIn[slot] or nil
      if there == nil or (bySlot[slot] ~= nil and sameGuid(bySlot[slot].Item, there.Item)) then
        return false
      end
      return not replace or isLookItem(there.Item)
    end
    local order, left = {}, {}
    for _, slot in ipairs(SLOTS) do
      local entry = bySlot[slot.key]
      if entry ~= nil then
        local list = (taken(slot.key) or taken(slot.pair)) and left or order
        list[#list + 1] = entry
      end
    end
    local function step(index)
      local entry = order[index]
      if entry == nil then
        done(order, left)
        return
      end
      osiCall("Equip", character, entry.Item, 1, 0, 0)
      wait(WEAR_STEP_MS, function() step(index + 1) end)
    end
    step(1)
  end)
end

-- ---------------------------------------------------------------------------
-- The NPC's copies
-- ---------------------------------------------------------------------------
-- Copies on their way: NPC key -> list of {Template, Slot, Name, Copies, Until}
local expected = {}

local function copyFor(book, slot, npc)
  for _, copy in ipairs(book.Copies) do
    if copy.Slot == slot and held(copy.Item, npc) then
      return copy
    end
  end
  return nil
end

-- One copy of each worn piece that doesn't have one yet. They are put on as
-- they arrive (TemplateAddedTo below). Returns how many were asked for.
local function giveCopies(record)
  local book, npc = record.Belongings, record.Npc
  local wanted = {}
  for _, slot in ipairs(SLOTS) do
    for _, entry in ipairs(book.List) do
      if slot.copy and entry.Slot == slot.key and not osiTrue("IsStoryItem", entry.Item)
          and copyFor(book, slot.key, npc) == nil then
        local template = osiQuery("GetTemplate", entry.Item)
        if not isNull(template) then
          wanted[#wanted + 1] = { Template = template, Slot = entry.Slot, Name = entry.Name,
            Copies = book.Copies, Until = nowMs() + COPY_WAIT_MS }
        end
      end
    end
  end
  -- Noted before any is asked for: the event can come at once.
  local key = guidKey(npc)
  expected[key] = expected[key] or {}
  for _, want in ipairs(wanted) do
    table.insert(expected[key], want)
  end
  for _, want in ipairs(wanted) do
    osiCall("TemplateAddTo", want.Template, npc, 1, 0)
  end
  return #wanted
end

local function onTemplateAdded(template, item, holder)
  local list = expected[guidKey(holder)]
  if list == nil then
    return
  end
  local now = nowMs()
  for index = #list, 1, -1 do
    if now > list[index].Until then
      table.remove(list, index)
    end
  end
  for index, want in ipairs(list) do
    if guidKey(want.Template) == guidKey(template) then
      table.remove(list, index)
      table.insert(want.Copies, { Item = tostring(item), Slot = want.Slot, Name = want.Name })
      wait(200, function() osiCall("Equip", holder, item, 1, 0, 0) end)
      return
    end
  end
end

-- ---------------------------------------------------------------------------
-- One job at a time per clone, in the order asked
-- ---------------------------------------------------------------------------
local jobs = {}

local function startJob(key, job)
  local finished = false
  local function done()
    if finished then
      return
    end
    finished = true
    local nextJob = jobs[key] ~= nil and table.remove(jobs[key], 1) or nil
    if nextJob == nil then
      jobs[key] = nil
    else
      startJob(key, nextJob)
    end
  end
  wait(JOB_LIMIT_MS, done)
  if not runSafely("a job", function() job(done) end) then
    done()
  end
end

local function queueJob(record, job)
  local key = guidKey(record.Clone)
  if jobs[key] ~= nil then
    table.insert(jobs[key], job)
    return
  end
  jobs[key] = {}
  startJob(key, job)
end

-- ---------------------------------------------------------------------------
-- Joining and leaving
-- ---------------------------------------------------------------------------

-- record.Belongings, kept in the save: With ("clone" or "npc": who has the
-- NPC's own things), Moving (a move was under way), List (those of the NPC's
-- things the clone got: {Item, Slot, Name, Amount}), Copies (what the NPC
-- wears instead: {Item, Slot, Name}), Gold (how much of the clone's gold was
-- the NPC's).
local function bookOf(record)
  record.Belongings = record.Belongings or { With = "npc" }
  local book = record.Belongings
  book.List = book.List or {}
  book.Copies = book.Copies or {}
  return book
end

local function without(list, entries)
  local drop, out = {}, {}
  for _, entry in ipairs(entries) do
    drop[guidKey(entry.Item)] = true
  end
  for _, entry in ipairs(list) do
    if not drop[guidKey(entry.Item)] then
      out[#out + 1] = entry
    end
  end
  return out
end

local function take(record, reason, options, done)
  local npc, clone, name = record.Npc, record.Clone, tostring(record.NpcName)
  -- Not while the NPC stands in: asked again when the clone is back.
  if not cloneIsOut(record) or record.StandingIn or not (options.again or Belongings.Needed(record)) then
    done()
    return
  end
  if not inWorld(npc) or not inWorld(clone) then
    log("belongings (" .. reason .. "): " .. name .. " isn't around; tried again after the next load")
    done()
    return
  end
  belongingsOf(npc, function(worn, bags)
    if worn == nil then
      log("belongings (" .. reason .. "): couldn't read what " .. name .. " has; tried again after the next load")
      done()
      return
    end
    local book = bookOf(record)
    local copies = {}
    for _, copy in ipairs(book.Copies) do
      copies[guidKey(copy.Item)] = true
    end
    local stock = isMerchant(npc)
    local moving, staying = {}, 0
    local function pick(entries, all)
      for _, entry in ipairs(entries) do
        if all and not entry.Fixed and not copies[guidKey(entry.Item)] then
          entry.Gold = guidKey(entry.Template) == GOLD_TEMPLATE or nil
          moving[#moving + 1] = entry
        else
          staying = staying + 1
        end
      end
    end
    pick(worn, true)
    pick(bags, not stock)
    local gold = goldOf(npc)
    book.With, book.Moving = "clone", true
    book.List = without(book.List, moving)
    for _, entry in ipairs(moving) do
      if not entry.Gold then
        local amount = amountOf(entry.Item)
        table.insert(book.List, { Item = entry.Item, Slot = entry.Slot, Name = entry.Name,
          Amount = amount > 1 and amount or nil })
      end
    end
    moveAll(moving, npc, clone, staying == 0, function(arrived, missing)
      local lost = {}
      for _, entry in ipairs(arrived) do
        if entry.Gold then
          book.Gold = math.max(0, gold - goldOf(npc))
        elseif entry.Joined then
          lost[#lost + 1] = entry
        end
      end
      book.List = without(without(book.List, missing), lost)
      giveCopies(record)
      local function finish(on, left)
        book.Moving = nil
        log(string.format("belongings (%s): %s's clone got %d thing(s): %s. Put on: %s%s%s%s", reason, name, #arrived,
          namesOf(arrived), namesOf(on), #left > 0 and ("; in the bags, the slot is taken: " .. namesOf(left)) or "",
          #missing > 0 and ("; didn't arrive: " .. namesOf(missing)) or "",
          stock and "; a merchant: the stock stays with them" or ""))
        if options.tell and #arrived > 0 and BG3AI.Clones.Notify ~= nil then
          BG3AI.Clones.Notify(name .. " has their own things now" .. (#left > 0 and "; some are in their bags." or "."))
        end
        done()
      end
      wait(options.new and NEW_CLONE_WEAR_MS or 1, function()
        putOn(clone, book.List, options.new == true, finish)
      end)
    end)
  end)
end

local function giveBack(record, reason, done)
  local npc, clone, name = record.Npc, record.Clone, tostring(record.NpcName)
  local book = record.Belongings
  if book == nil or book.With ~= "clone" or cloneIsOut(record) then
    done()
    return
  end
  if not inWorld(npc) or not inWorld(clone) then
    log("belongings (" .. reason .. "): " .. name .. " isn't around; the clone keeps their things")
    done()
    return
  end
  -- Nobody changes clothes dead or in a fight: what they have on is the real
  -- piece from now on, and the clone's is deleted.
  local asTheyAre = osiTrue("IsDead", npc) or osiTrue("IsInCombat", npc)
  local moving, there, gone = {}, {}, {}
  for _, entry in ipairs(book.List) do
    local withClone = held(entry.Item, clone)
    local copy = asTheyAre and entry.Slot ~= nil and copyFor(book, entry.Slot, npc) or nil
    if copy ~= nil and withClone then
      book.Copies = without(book.Copies, { copy })
      osiCall("Unequip", clone, entry.Item)
      osiCall("RequestDelete", entry.Item)
    elseif withClone and amountOf(entry.Item) > (entry.Amount or 1) then
      -- The party added to this stack: only the NPC's share goes back.
      osiCall("ToInventory", entry.Item, npc, entry.Amount or 1, 0, 1)
    elseif withClone then
      moving[#moving + 1] = entry
    elseif held(entry.Item, npc) then
      there[#there + 1] = entry
    else
      gone[#gone + 1] = entry
    end
  end
  moveGold(clone, npc, math.min(tonumber(book.Gold) or 0, goldOf(clone)))
  book.Gold = nil
  book.Moving = true
  moveAll(moving, clone, npc, false, function(arrived, missing)
    book.List, book.With = missing, "npc"
    local function finish(on)
      -- A copy goes once the real piece is back.
      wait(LOOK_MS, function()
        local back, deleted = {}, {}
        for _, entry in ipairs(on) do
          back[entry.Slot] = true
        end
        for _, copy in ipairs(book.Copies) do
          if back[copy.Slot] and held(copy.Item, npc) then
            osiCall("RequestDelete", copy.Item)
            deleted[#deleted + 1] = copy
          end
        end
        book.Copies = without(book.Copies, deleted)
        book.Moving = nil
        log(string.format("belongings (%s): %s has %d thing(s) back: %s%s%s", reason, name, #arrived, namesOf(arrived),
          #gone > 0 and ("; no longer with the clone: " .. namesOf(gone)) or "",
          #missing > 0 and ("; didn't arrive: " .. namesOf(missing)) or ""))
        done()
      end)
    end
    for _, entry in ipairs(arrived) do
      there[#there + 1] = entry
    end
    if asTheyAre then
      finish({})
    else
      putOn(npc, there, true, finish)
    end
  end)
end

local function handOver(record, player, reason, done)
  if cloneIsOut(record) or not inWorld(record.Clone) then
    done()
    return
  end
  belongingsOf(record.Clone, function(worn, bags)
    local moving = {}
    for _, list in ipairs({ worn or {}, bags or {} }) do
      for _, entry in ipairs(list) do
        if not isLookItem(entry.Item) then
          moving[#moving + 1] = entry
        end
      end
    end
    moveAll(moving, record.Clone, player, false, function(arrived, missing)
      log("belongings (" .. reason .. "): " .. tostring(record.NpcName) .. "'s clone can't come back; to the player: "
        .. namesOf(arrived) .. (#missing > 0 and ("; didn't arrive: " .. namesOf(missing)) or ""))
      if #arrived > 0 and BG3AI.Clones.Notify ~= nil then
        BG3AI.Clones.Notify("You have what " .. tostring(record.NpcName) .. " was carrying for the party.")
      end
      done()
    end)
  end)
end

-- The NPC's things to the clone. options.new: a clone just made, which wears
-- them over whatever character creation gave it. options.tell: tell the player.
-- options.again: even if that was done before (console).
function Belongings.Take(record, reason, options)
  queueJob(record, function(done) take(record, tostring(reason), options or {}, done) end)
end

-- What the clone still has of the NPC's things back to the NPC.
function Belongings.GiveBack(record, reason)
  queueJob(record, function(done) giveBack(record, tostring(reason), done) end)
end

-- Whatever is left on a clone that can't come back, to the player.
function Belongings.HandOver(record, player, reason)
  if player ~= nil then
    queueJob(record, function(done) handOver(record, player, tostring(reason), done) end)
  end
end

-- Before the clone is taken out of the party: story items and the party's
-- gold stay with the party, as for a companion the game sends away
-- (PROC_GLO_PartyMembers_TransferStoryItems).
function Belongings.LeaveWithParty(record, player)
  if player == nil then
    return
  end
  osiCall("TransferItemsToCharacter", record.Clone, player)
  local own = record.Belongings ~= nil and tonumber(record.Belongings.Gold) or 0
  moveGold(record.Clone, player, goldOf(record.Clone) - own)
end

-- The clone should have the NPC's things and doesn't, or not all of them.
function Belongings.Needed(record)
  local book = record.Belongings
  return book == nil or book.With ~= "clone" or book.Moving == true
end

-- The NPC is back for good but its things didn't get to it (saved meanwhile).
function Belongings.Unreturned(record)
  local book = record.Belongings
  return book ~= nil and book.With == "clone" and book.Moving == true
end

-- The NPC is on stage for a conversation: whatever copy it isn't wearing yet
-- is put on.
function Belongings.DressOriginal(record)
  local book = record.Belongings
  if book == nil or type(book.Copies) ~= "table" then
    return
  end
  for _, copy in ipairs(book.Copies) do
    if held(copy.Item, record.Npc) and not osiTrue("IsEquipped", copy.Item) then
      osiCall("Equip", record.Npc, copy.Item, 1, 0, 0)
    end
  end
end

-- For !bg3ai_clone_status.
function Belongings.Describe(record)
  local book = record.Belongings
  if book == nil then
    return "the NPC's things haven't been moved yet"
  end
  return (book.With == "clone" and "the clone has the NPC's things: " or "the NPC has its own things; left with the clone: ")
    .. namesOf(book.List or {}) .. "; copies on the NPC: " .. namesOf(book.Copies or {})
    .. (book.Moving and "; being moved" or "")
end

local okListen, listenError = pcall(function()
  Ext.Osiris.RegisterListener("TemplateAddedTo", 4, "after", function(template, item, holder, _)
    runSafely("a copy arriving", function() onTemplateAdded(template, item, holder) end)
  end)
end)
if not okListen then
  log("belongings: could not listen for copies: " .. tostring(listenError))
end

return Belongings
