-- GiftDetectionService.lua
--
-- Scans generated NPC speech lines (as they are actually spoken, via
-- SpeechService.lua's Speech.SpeakNow hook) for phrasing that suggests the
-- speaker is handing the player an item, and if a plausible match is found
-- among that speaker's real inventory, automatically acts on it -- rather
-- than requiring the app to notice and issue its own transfer request,
-- since a spoken promise in generated dialogue otherwise has zero automatic
-- mechanical consequence (it is just localized text shown/spoken via
-- Ext.Loca + StartDialog_Internal/StartBehaviorDialog_Internal; nothing
-- about "agreeing" in a dialogue line inherently moves any item).
--
-- Two tiers, checked in order:
--   1. GIFT_PHRASES ("here, take this", "it's yours", "I'll give you", ...)
--      -- fairly explicit hand-off language -- triggers a direct transfer
--      straight into the host (player) character's inventory via
--      ActionService's give_item_to_player action (Osi.ToInventory).
--   2. DROP_PHRASES ("I'll drop this for you", "leave it here for you", ...)
--      -- a looser fallback for lines that talk about physically dropping
--      something for the player rather than handing it over -- triggers the
--      existing drop_item action instead, but with a beneficiary set so the
--      item's Owner/OriginalOwner both become the player. Without that, a
--      dropped item keeps its original NPC owner and BG3 shows the red
--      "stolen" outline/warning the instant the player picks up something
--      that NPC meant for them.
-- Only one of the two ever fires per line -- gift phrasing wins if a line
-- happens to match both.
--
-- This is a best-effort heuristic, not a guarantee:
--   * False positives: dialogue that merely resembles gift/drop phrasing
--     (e.g. sarcasm, hypotheticals, quests referencing "take this to
--     so-and-so") could misfire and pull a real item out of an NPC's
--     inventory. Kept in check by requiring fairly explicit phrasing AND a
--     name match against the speaker's *actual* current inventory (so it
--     can only ever move items that genuinely exist on that NPC).
--   * False negatives: any gift/drop phrased differently than the phrase
--     lists below, or where the LLM doesn't name the item clearly enough to
--     match an inventory entry, will simply be missed (silently, by design
--     -- better a missed gift than a wrongly transferred item).
--
-- Can be disabled entirely via Config: AutoGiftDetectionEnabled = false.

BG3AI = BG3AI or {}
BG3AI.GiftDetection = BG3AI.GiftDetection or {}

local Gift = BG3AI.GiftDetection

local function log(message)
  BG3AI.DebugLog("GiftDetection", message)
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function nullGuid()
  return tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

local function isGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= nullGuid()
end

local function monotonicMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

Gift.RecentAttempts = Gift.RecentAttempts or {}

local function pruneRecentAttempts(now, windowMs)
  local pruneAfter = math.max(windowMs * 2, 30000)
  for key, seenAt in pairs(Gift.RecentAttempts or {}) do
    if now - (tonumber(seenAt) or 0) > pruneAfter then
      Gift.RecentAttempts[key] = nil
    end
  end
end

local function normalizedText(text)
  local value = string.lower(tostring(text or ""))
  -- Fold curly quotes down to a plain apostrophe so "I'll" / "I'll" both match.
  value = value:gsub("[\226\128\152\226\128\153]", "'")
  return value
end

-- Deliberately conservative phrase list: fairly explicit hand-off language
-- only. Generic verbs like "give" or "take" alone are excluded because they
-- appear constantly in unrelated dialogue (quest talk, threats, combat
-- barks, etc.) and would make this misfire far too often.
local GIFT_PHRASES = {
  "here, take",
  "here you go",
  "here, have",
  "take this",
  "take my",
  "have this",
  "have my",
  "you can have",
  "i'll give you",
  "i will give you",
  "i give you",
  "let me give you",
  "i want you to have",
  "please accept this",
  "please take this",
  "it's yours",
  "it is yours",
  "consider it yours",
  "keep it",
  "keep this",
  "as a gift",
  "as a token",
  "a gift for you",
  "a token of",
}

-- Looser fallback list for lines about physically dropping/leaving
-- something for the player rather than handing it directly over. Deliberately
-- narrower than it could be (requires "for you"/"for me"-style framing, or an
-- explicit first-person "I'll drop/leave/set down") so this doesn't fire on
-- every unrelated mention of the word "drop" in combat or environment barks.
local DROP_PHRASES = {
  "drop this for you",
  "drop it for you",
  "drop something for you",
  "drop this for me",
  "drop it for me",
  "drop something for me",
  "i'll drop this",
  "i will drop this",
  "i'll drop it",
  "i will drop it",
  "i'll leave this",
  "i will leave this",
  "i'll leave it",
  "i will leave it",
  "leave it here for you",
  "leave this here for you",
  "set it down for you",
  "put it down for you",
  "i'll set this down",
  "i will set this down",
  "i'll put this down",
  "i will put this down",
  "toss it to you",
  "toss this to you",
}

--- Returns true plus the matched phrase if `text` contains conservative
--- gift-handoff phrasing. Exposed on the module so it can be unit-probed
--- from the in-game debug/smoke-test tooling if needed later.
function Gift.LooksLikeGiftLine(text)
  local normalized = normalizedText(text)
  if normalized == "" then
    return false, nil
  end
  for _, phrase in ipairs(GIFT_PHRASES) do
    if string.find(normalized, phrase, 1, true) ~= nil then
      return true, phrase
    end
  end
  return false, nil
end

--- Returns true plus the matched phrase if `text` contains the looser
--- "dropping this for you" fallback phrasing. Only meant to be checked when
--- Gift.LooksLikeGiftLine has already come back false for the same line.
function Gift.LooksLikeDropForPlayerLine(text)
  local normalized = normalizedText(text)
  if normalized == "" then
    return false, nil
  end
  for _, phrase in ipairs(DROP_PHRASES) do
    if string.find(normalized, phrase, 1, true) ~= nil then
      return true, phrase
    end
  end
  return false, nil
end

-- Finds the best-matching item currently in `speaker`'s real inventory whose
-- name/display_name appears as a substring of `text`. Picks the LONGEST
-- matching name so a short/common word inside a longer item name can't win
-- (e.g. a generic "ring" match losing out to "the smoldering signet ring").
local function findMentionedInventoryItem(speaker, text)
  if BG3AI.CharacterState == nil then
    return nil, nil
  end
  local ok = pcall(function()
    if BG3AI.CharacterState.RefreshInventory ~= nil then
      BG3AI.CharacterState.RefreshInventory(speaker)
    end
  end)
  if not ok then
    return nil, nil
  end

  local cache = (BG3AI.CharacterState.InventoryCache or {})[speaker]
  local items = (cache or {}).items or {}
  local normalized = normalizedText(text)

  local bestGuid, bestEntry, bestLen = nil, nil, 0
  for _, entry in ipairs(items) do
    local name = string.lower(tostring(entry.name or entry.display_name or ""))
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    -- Require at least 3 characters so near-empty/garbage names can't match.
    if name ~= "" and #name >= 3 and string.find(normalized, name, 1, true) ~= nil then
      if #name > bestLen then
        bestGuid, bestEntry, bestLen = entry.guid, entry, #name
      end
    end
  end
  return bestGuid, bestEntry
end

--- Called from SpeechService.lua (Speech.SpeakNow) every time a line is
--- actually spoken, with the resolved speaker GUID and the exact spoken
--- text. Everything here is best-effort and defensively pcall-wrapped by
--- the caller, but internal calls are also guarded so a single bad lookup
--- can't cascade.
function Gift.OnSpeechSpoken(speaker, text)
  if getConfig().AutoGiftDetectionEnabled == false then
    return
  end
  if not isGuid(speaker) then
    return
  end

  local hostOk, host = pcall(function() return Osi.GetHostCharacter() end)
  if not hostOk or not isGuid(host) then
    return
  end
  if tostring(host) == tostring(speaker) then
    -- Never act on the player's own spoken/typed lines.
    return
  end

  -- Gift phrasing (direct hand-off) takes priority; the drop phrasing is
  -- only consulted as a fallback for lines gift phrasing doesn't catch.
  local looksLikeGift, matchedPhrase = Gift.LooksLikeGiftLine(text)
  local mode = "gift"
  if not looksLikeGift then
    local looksLikeDrop, dropPhrase = Gift.LooksLikeDropForPlayerLine(text)
    if not looksLikeDrop then
      return
    end
    mode = "drop"
    matchedPhrase = dropPhrase
  end

  local windowMs = tonumber(getConfig().AutoGiftDedupeWindowMs) or 60000
  if windowMs < 0 then
    windowMs = 0
  end
  local now = monotonicMs()
  pruneRecentAttempts(now, windowMs)
  local key = tostring(speaker) .. "|" .. normalizedText(text)
  if windowMs > 0 then
    local lastAttempt = tonumber(Gift.RecentAttempts[key])
    if lastAttempt ~= nil and now - lastAttempt < windowMs then
      return
    end
  end

  local itemGuid, itemEntry = findMentionedInventoryItem(speaker, text)
  if not isGuid(itemGuid) then
    log(mode .. " phrase '" .. tostring(matchedPhrase) .. "' detected from " .. tostring(speaker)
      .. " but no matching item found in their current inventory -- no action taken")
    return
  end

  if BG3AI.Actions == nil or BG3AI.Actions.Execute == nil then
    log("BG3AI.Actions.Execute unavailable, cannot act on detected " .. mode)
    return
  end

  Gift.RecentAttempts[key] = now

  if mode == "gift" then
    log("gift phrase '" .. tostring(matchedPhrase) .. "' detected from " .. tostring(speaker)
      .. " -- auto-transferring '" .. tostring((itemEntry or {}).name or itemGuid)
      .. "' (" .. tostring(itemGuid) .. ") directly to host " .. tostring(host))

    local ok, err = pcall(function()
      BG3AI.Actions.Execute({
        action = "give_item_to_player",
        request_id = "BG3AI_AutoGift_" .. tostring(now),
        arguments = {
          actor_guid = speaker,
          item_guid = itemGuid,
          target_guid = host,
          show_notification = 1,
          clear_original_owner = 1,
          source = "auto_gift_detection",
          matched_phrase = matchedPhrase
        }
      })
    end)
    if not ok then
      log("auto gift transfer threw an error: " .. tostring(err))
    end
    return
  end

  -- mode == "drop": physically drop the item, but reassign ownership to the
  -- host so it doesn't show up flagged as stolen when the player picks it up.
  log("drop-for-player phrase '" .. tostring(matchedPhrase) .. "' detected from " .. tostring(speaker)
    .. " -- dropping '" .. tostring((itemEntry or {}).name or itemGuid)
    .. "' (" .. tostring(itemGuid) .. ") and clearing its theft flag for host " .. tostring(host))

  local ok, err = pcall(function()
    BG3AI.Actions.Execute({
      action = "drop_item",
      request_id = "BG3AI_AutoGiftDrop_" .. tostring(now),
      arguments = {
        actor_guid = speaker,
        item_guid = itemGuid,
        beneficiary_guid = host,
        clear_theft_flag = true,
        source = "auto_gift_detection",
        matched_phrase = matchedPhrase
      }
    })
  end)
  if not ok then
    log("auto gift-drop threw an error: " .. tostring(err))
  end
end
