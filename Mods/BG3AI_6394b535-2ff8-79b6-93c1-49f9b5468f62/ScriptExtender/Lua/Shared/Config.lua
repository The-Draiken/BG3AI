BG3AI = BG3AI or {}

BG3AI.Config = BG3AI.Config or {
  ModuleUUID = "6394b535-2ff8-79b6-93c1-49f9b5468f62",
  BridgeRoot = "BG3AIApp",
  BridgeIn = "BG3AIApp/In",
  BridgeOut = "BG3AIApp/Out",
  BridgeAutoStart = true,
  VerboseLogging = false,
  BridgePollIntervalMs = 1000,
  DialogCapturePollIntervalMs = 200,
  -- The shipped view model exposes the committed transcript at
  -- ActiveDialogue.History.Items and the immediate Tav answer at
  -- ActiveDialogue.SelectedAnswer.BodyText. Both are read from fresh anchors;
  -- no complete Noesis-tree scan or cross-frame UI userdata cache is used.
  ClientSelectedAnswerCaptureEnabled = true,
  ClientDialogueFocusedScanEnabled = false,
  ClientDialogueUiScanEnabled = false,
  HeartbeatIntervalMs = 10000,
  TimelinePublishIntervalSeconds = 15,
  SpellPollMode = "every_n_heartbeats",
  SpellPollHeartbeatInterval = 3,
  SpellPollOnDialogue = true,
  SpellPollOnEvents = false,
  InventoryPollHeartbeatInterval = 3,
  WorldObjectPollHeartbeatInterval = 3,
  ClassInfoPollHeartbeatInterval = 10,
  NearbyRadius = 25.0,
  -- People this many meters above or below the party are on another ledge,
  -- floor, or the ground under a cliff. They are not "around" the party.
  NearbyVerticalLimit = 6.0,
  SelectedTavDisplayName = "",
  EnabledEvents = {
    status_applied = false,
    status_removed = false
  },
  BridgeFiles = {
    Command = "command.json",
    Speak = "speak.json",
    ManualSpeech = "manual_speech.json",
    BaseGameDialogue = "base_game_dialogue.json",
    DialogueCaptureProbe = "dialog_capture_probe.json",
    GameContext = "game_context.json",
    GameContextEvents = "game_context_events.json",
    Heartbeat = "heartbeat.json",
    Events = "events.json",
    Status = "status.json",
    SpeakResult = "speak_result.json",
    ActionResult = "action_result.json",
    ApprovalChanged = "approval_changed.json",
    -- Written by the app into the In folder; read by ThoughtLogService.lua.
    DialogueUi = "dialogue_ui.json"
  },
  ManualSpeechEchoOverhead = true,
  SpeechDebugTextFallback = true,
  SpeechEnsureDebugText = false,
  SpeechQueueEnabled = true,
  SpeechQueueBaseDelayMs = 2500,
  SpeechQueueCharDelayMs = 35,
  SpeechQueueMaxDelayMs = 9000,
  SpeechQueueMaxAttempts = 3,
  SpeechQueueRetryDelayMs = 900,
  SpeechDuplicateWindowMs = 5000,
  ManualSpeechDuplicateWindowMs = 5000,
  -- How long a just-spoken BG3AI overhead line is remembered by text alone,
  -- so the client-side dialogue-history scraper (Capture.OnClientDisplayedDialogue)
  -- can recognize and skip its own generated lines instead of re-logging them.
  GeneratedSpeechEchoWindowMs = 4000,
  -- GiftDetectionService: when an NPC's spoken line looks like they're
  -- handing the player something ("here, take this", "it's yours", etc.)
  -- AND a matching item is actually found in that NPC's live inventory, the
  -- item is transferred directly into the host (player) character's
  -- inventory via Osi.ToInventory. This is a best-effort text heuristic, not
  -- a guarantee -- set to false to disable it entirely and go back to
  -- spoken "gifts" having no mechanical effect.
  AutoGiftDetectionEnabled = true,
  -- Once a given speaker+line has triggered an auto-gift attempt, the same
  -- exact line from the same speaker is ignored for this many milliseconds
  -- so a re-played/duplicated line can't trigger a second transfer.
  AutoGiftDedupeWindowMs = 60000,
  -- ActionService's end_combat/leave_combat re-add guard: after a character
  -- is taken out of combat via that action (or the auto combat-withdrawal
  -- text detector), if the base game puts them straight back into a combat
  -- instance -- typically because an ally sharing their group is still
  -- actively fighting -- the mod immediately re-issues LeaveCombat rather
  -- than letting them stay back in the fight. This is meant to last the
  -- rest of that specific encounter: it's lifted automatically as soon as
  -- Osiris reports that combat instance has actually ended (CombatEnded),
  -- however long that takes. LeaveCombatReentryGuardMaxMs is only a
  -- safety-net ceiling in case CombatEnded is somehow never observed for a
  -- given fight, so a guard entry can't leak forever; set to 0 to disable
  -- the guard entirely.
  LeaveCombatReentryGuardMaxMs = 900000,
  -- CombatWithdrawalService: when an NPC currently in combat says something
  -- that reads as surrendering/fleeing/begging off ("I yield", "please, no
  -- more", "I'm retreating", etc. -- including e.g. a Fear-spooked enemy
  -- saying it wants out), the mod calls leave_combat on them directly. This
  -- runs entirely inside the Lua mod's own speech pipeline, so it fires even
  -- when the app's "disable concrete AI actions while in combat" setting is
  -- on -- that setting is about the LLM deciding to act on its own mid-
  -- fight, not about honoring a surrender/fear reaction the player already
  -- caused through roleplay or a spell. Set to false to disable entirely.
  -- It also catches an NPC accepting a peaceful end ("You want peace? You've
  -- got it", "I'll take the peace offer", lowering a weapon while agreeing)
  -- and an NPC running from the fight ("I'm getting out of here", "*turns
  -- and flees*", "*limps off*"), who is sent off with flee_combat. This is
  -- how NPCs still leave fights while the app's AI actions are off in
  -- combat. Party members and bosses are never taken out. MCM: Fights >
  -- "NPCs who give up or run leave the fight"; this value is used when MCM
  -- can't be read.
  AutoCombatWithdrawalDetectionEnabled = true,
  -- Read the NPC's thoughts too (the app sends them with each line), not only
  -- what they say. A thought with no spoken line counts as well.
  PeaceDetectionUsesThoughts = true,
  -- Once a speaker has been taken out of a fight this way, further lines from
  -- them are ignored for this many milliseconds.
  AutoCombatWithdrawalDedupeWindowMs = 30000,
  -- CombatTalkService: when you speak to enemies in a fight, by name (also
  -- misspelled) or to all of them, the app is told who you mean so they are
  -- asked first. Someone it skipped is asked again once the app has been quiet
  -- for CombatTalkQuietSeconds, or after 100 seconds if it never is. MCM: Fights > "Enemies you talk to in a
  -- fight answer you"; this value is used when MCM can't be read. Console:
  -- !bg3ai_combat_talk.
  CombatTalkAnswersEnabled = true,
  CombatTalkQuietSeconds = 40,
  -- Once an enemy has given up and everyone else still in the fight is down,
  -- take those out of it too, so it can end. MCM: Fights > "Downed enemies
  -- leave once the others gave up".
  DownedLeaveSettledFights = true,
  -- StabiliseService: enemies who are down when BG3AI takes them out of a
  -- fight, or when a fight ends in which someone gave up, stop dying and get
  -- back up with 1 health. MCM: Fights > "Stabilise downed enemies after
  -- talking"; this value is used when MCM can't be read. Console:
  -- !bg3ai_stabilise.
  StabiliseDownedLeavers = true,
  -- SurrenderXpService: an enemy you talk into giving up pays everyone in the
  -- party this share, in percent, of what killing them pays in the base game;
  -- 0 turns it off. MCM: Fights > "XP for enemies who surrender"; this value
  -- is used when MCM can't be read. Console: !bg3ai_surrender_xp.
  SurrenderXpPercent = 50,
  -- LeaveAreaService: enemies who gave up run out of the area when they are
  -- told to go and agree. MCM: Fights > "Enemies who gave up leave when talked
  -- into it". Those who left with a grudge may join one of your later fights
  -- in that region, at most LeaversReturnTogether at once. MCM: Fights >
  -- "Enemies who left can come back for revenge". Console: !bg3ai_leavers.
  SurrenderedCanLeaveArea = true,
  LeaversCanReturn = true,
  LeaversReturnTogether = 3,
  -- The statuses of someone who is down and rolling death saves: the game's,
  -- the one Skynet gives enemies (at 1 health), the rules-as-written add-on's,
  -- the one of the Shadow-Cursed Lands and the one DrKekyll's library has for
  -- NPCs. Named in full, because other statuses with DOWNED in their name are
  -- markers, or keep someone on their feet at 1 health.
  DownedStatuses = {"DOWNED", "SKYNET_DOWNED", "DOWNED_ADVANTAGE_DEATHSAVE", "SCL_DOWNED", "DOWNED_NPC"},
  -- StandDownService: an enemy BG3AI takes out of a fight (Roleplay Director
  -- "Leave combat" / "Flee", the app's leave_combat / end_combat /
  -- flee_combat, or the peace detection above) is made neutral, taken out of
  -- their combat group, and kept from joining combat until that fight ends,
  -- so the game can't pull them back in. Bosses are never changed. MCM:
  -- Fights > "Enemies who leave a fight become neutral"; this value is used
  -- when MCM can't be read. Console: !bg3ai_standdown_list,
  -- !bg3ai_standdown_undo <name>, !bg3ai_standdown <name>.
  StandDownMakesNeutral = true,
  -- The faction they move to (Neutral NPC), and the one tried when Neutral
  -- NPC would make their own side attack them (GLO_CampFollower, which no
  -- faction has any relation to).
  StandDownNeutralFaction = "cfb709b3-220f-9682-bcfb-6f0d8837462e",
  StandDownFallbackFaction = "1abb421c-48c0-3a98-db2c-8dddec0ed750",
  -- SetCanJoinCombat 0 until the fight they left is over.
  StandDownBlockRejoinUntilFightEnds = true,
  -- BanterService: the game's own banter (lines characters say by themselves,
  -- over their heads). MCM: Banter; these values are used when MCM can't be
  -- read. BanterMode is "Normal", "Less often" (someone who has said a line
  -- waits BanterRepeatMinutes before repeating it) or "Off". Lines that do
  -- more than talk (quest flags, crime warnings) always play: see
  -- Server/BanterKeepList.lua. Console: !bg3ai_banter_status,
  -- !bg3ai_banter_forget <name|all>.
  BanterMode = "Normal",
  BanterRepeatMinutes = 5,
  -- A character who has said something through the AI never goes back to
  -- their base-game banter. Thoughts don't count.
  BanterAiTalkersDropIt = true,
  -- The settings above cover companions' party banter too.
  BanterCoversCompanions = true,
  -- NpcCloneService: an NPC who agrees to join the party (join_party from the
  -- app or the Roleplay Director) joins as a clone, a player character that
  -- looks like them and can level up and take a class, as in the
  -- Adventuring and Expanded Rest System. Character creation opens right
  -- away, or once a fight or game conversation is over. Companions and
  -- hirelings still join the game's own way. MCM: Party > "NPCs join as
  -- clones"; this value is used when MCM can't be read.
  NpcClonesEnabled = true,
  -- Talking to a clone plays their NPC's own dialogue, and conversations and
  -- cutscenes the game starts with the NPC get the NPC: it stands in where
  -- the clone is and they swap back afterwards. MCM: Party > "The original
  -- stands in for conversations and cutscenes".
  CloneOriginalsStandIn = true,
  -- A clone can't start a conversation. With this on, the person it clicked
  -- says one of CloneBrushOffLines over their head (in turn). MCM: Party >
  -- "Others brush off a clone who starts a conversation".
  CloneBrushOffLine = true,
  CloneBrushOffLines = {
    "You're not the one I'm meant to be talking to.",
    "Not you. Send me whoever's in charge.",
    "I've nothing to say to you.",
    "Talk to your leader, not me."
  },
  -- Server/Nudity.lua: BG3AI's built-in ImmersiveNudity (used only when
  -- neither the Rest System nor ImmersiveNudity_SE_Patch is installed) also
  -- strips the dead and looted, as the standalone does. MCM: Party > "Strip
  -- the dead and looted". Clones' looks are stripped either way.
  StripTheDeadAndLooted = true,
  -- PartyDepartureService: when a companion leaves the party on her own --
  -- the mod's leave_party action, the base game's low-approval
  -- Warning1/Warning2/Leaving dialog (already active for origin companions
  -- such as Lae'zel, see GLO_Origin_Laezel.txt), or a story-scripted
  -- departure (e.g. Lae'zel breaking off at the Githyanki chokepoint,
  -- PROC_Origins_CompanionLeaveTemporarily("LaezelRanToKnight")) -- this
  -- relocates her to a chosen destination instead of leaving her where she
  -- stood or sending her off to camp.
  --
  -- The player removing her does not. Dismissing her from the party screen,
  -- sending her to camp, or otherwise kicking her out by hand raises the
  -- same CharacterLeftParty event (RemovePartyFollower/MakeNPC), so the
  -- service keeps a separate "she chose to leave" mark and ignores the
  -- event when that mark is absent. See PartyDepartureService.lua.
  --
  -- Keyed by the departing character's GUID; each value is the GUID of a
  -- level object/trigger to TeleportTo (TeleportTo resolves a position from
  -- any such object, not just characters). Lae'zel defaults to
  -- S_PLA_LaezelRecruitPoint_9f9daa3c-b446-4d03-a2a1-0a9383adccbe -- the
  -- exact marker the base game itself uses (see the DebugInit teleport in
  -- Act1_CHA_LaezelRecruit.txt) to place her out in the Mountain Pass for
  -- the "Plains version" of her story, i.e. wherever she ends up when she
  -- isn't traveling with the party. A Lae'zel who leaves this modded
  -- playthrough is sent to that same spot, so she can be found again in
  -- roughly the place the base game itself would put her. Add more
  -- companions here (by their S_Player_* GUID) to give them their own
  -- departure destination; anyone not listed just keeps the base game's
  -- default behavior for whatever call actually removed them.
  PartyDepartureDestinations = {
    ["S_Player_Laezel_58a69333-40bf-8358-1d17-fff240d7fb12"] = "S_PLA_LaezelRecruitPoint_9f9daa3c-b446-4d03-a2a1-0a9383adccbe"
  },
  -- Being physically present at the destination above is NOT, by itself,
  -- enough to make the base game's own "you can find and re-recruit her
  -- here" dialogue actually resume -- the vanilla Osiris rule chain that
  -- sets that up (Act1_PLA_GithChokepoint.txt's "2nd recruit" region:
  -- PROC_PLA_LaezelRecruit_CheckPrepSecondRecruitment, gated on
  -- EnteredTrigger(_Player, S_PLA_UpdateLaezelRecruitBox_...)) only fires if
  -- that specific trigger box is still registered for the player. And it
  -- isn't, once a companion has already been recruited once: vanilla
  -- explicitly unregisters that same box the moment
  -- PROC_GLO_PartyMembers_Add succeeds and again once
  -- ORI_LaezelRecruitment_Event_InvitedToCamp is set (see
  -- Act1_CHA_LaezelRecruit.txt) -- both of which already happened for a
  -- companion who was recruited earlier in the playthrough and later left.
  -- So without re-arming it, walking up to a relocated Lae'zel just finds an
  -- inert NPC with no recruitment dialogue attached.
  --
  -- Keyed the same way as PartyDepartureDestinations (departing character's
  -- GUID -> trigger GUID); PartyDepartureService re-registers this trigger
  -- for players (Osi.TriggerRegisterForPlayers -- confirmed as the real
  -- Osiris name; an earlier version wrongly called it as
  -- Osi.PROC_TriggerRegisterForPlayers, which doesn't exist and silently
  -- no-opped) right after relocating the character, so entering it in the
  -- Mountain Pass region lets the base
  -- game's own "2nd recruit" logic pick back up -- confirmed by its gating
  -- conditions (NOT part of the team, not currently a player, not dead, and
  -- already having the InvitedToCamp flag -- exactly the state a
  -- previously-recruited, now-departed Lae'zel is in) and by
  -- QRY_PLA_LaezelRecruit_TryResolvePreviousRecruitment(), which passes as
  -- soon as her Crash-version recruitment (the cage/tiefling scene) is
  -- marked done, which it already is if she was ever actually recruited.
  PartyDepartureReRecruitTriggers = {
    ["S_Player_Laezel_58a69333-40bf-8358-1d17-fff240d7fb12"] = "S_PLA_UpdateLaezelRecruitBox_1a1deda3-7203-4e57-a017-7ccb1c6ed181"
  },
  -- The base game can raise CharacterLeftParty more than once for a single
  -- logical departure (e.g. once from RemovePartyFollower, again moments
  -- later from MakeNPC). Once a character has been relocated by
  -- PartyDepartureService, further CharacterLeftParty events for that same
  -- character are ignored for this many milliseconds so that doesn't issue
  -- a redundant second teleport.
  PartyDepartureDedupeWindowMs = 10000,
  -- Loading a save can itself raise CharacterLeftParty for a companion who
  -- was NOT actually kicked out during play, as the base game reconciles
  -- party state while the session comes up -- observed directly: loading a
  -- save produced a Lae'zel who was already an NPC and already relocated to
  -- the Mountain Pass before the player had walked out of camp, with
  -- nothing having actually happened yet in that play session. To make sure
  -- PartyDepartureService only reacts to a departure that happens while
  -- actually playing, CharacterLeftParty is ignored for this many
  -- milliseconds after each session load (Ext.Events.SessionLoaded, which
  -- also fires implicitly at the moment this file's Lua state itself comes
  -- up, since the server Lua VM is rebuilt on every load). Kept generous
  -- since a real, intentional departure happening within seconds of loading
  -- a save is effectively never going to happen, while a load that's still
  -- settling its party/follower state past a short window very much can.
  -- Set to 0 to disable the grace window entirely (not recommended).
  PartyDepartureLoadGraceMs = 15000,
  -- A third-party party-size-limiter mod (e.g. one that trims the active
  -- party down to 4 for a long rest and restores it afterward) can also
  -- raise CharacterLeftParty for a companion who was only temporarily benched
  -- for the rest, not actually let go -- confirmed the hard way: Lae'zel
  -- ended up relocated to the Mountain Pass, as a real departure, purely
  -- because such a mod trimmed her out of the active party for a long rest.
  -- The existing IsPartyMember re-check in Departure.OnCharacterLeftParty
  -- (see PartyDepartureService.lua) only catches a "benched" companion who
  -- Osiris still counts as IsPartyMember (e.g. vanilla's own "wait at camp");
  -- a mod that fully drops someone from the roster for the trim (so
  -- IsPartyMember goes false too, same as a genuine departure) isn't caught
  -- by that check, since to Osiris it looks identical to actually leaving.
  --
  -- Confirmed directly against the "Configurable Party Limit"/"Adjustable
  -- Party Limit" mod's own Osiris source: it trims via
  -- PROC_GLO_PartyMembers_Remove when the player casts its
  -- Shout_TrimPartyToFour spell, and restores via PROC_GLO_PartyMembers_Add
  -- on its Shout_RestoreParty spell -- both tied to CastedSpell, not to the
  -- actual LongRestStarted/LongRestFinished Osiris events (that mod only
  -- gates SetLongRestAvailable on the party already being trimmed; it
  -- doesn't do the trim/restore itself at rest time, and the restore can
  -- happen any time after waking, whenever the player gets around to
  -- casting it). So CharacterLeftParty is ignored for this many milliseconds
  -- from whichever of two things happens: (1) CastedSpell of
  -- "Shout_TrimPartyToFour" or "Shout_RestoreParty" -- the precise trigger
  -- for that mod -- or (2) Osiris's own LongRestStarted/LongRestFinished
  -- events, kept as a generic fallback for a different party-limiter mod
  -- that trims closer to actual rest time. Either one (re)starts the same
  -- window, pushing it forward again, so a trim followed later by a restore
  -- stays covered even though the real-time gap between them can vary. See
  -- PartyDepartureService.lua's Departure.RestSuppressUntil. Set to 0 to
  -- disable this grace window
  -- entirely (not recommended if you use a party-size-limiter mod).
  PartyDepartureRestGraceMs = 30000,
  -- How long a self-leave stays armed. leave_party raises CharacterLeftParty
  -- immediately, so the action window is short. A vanilla Leaving dialog can
  -- run for a while before the game actually removes her, so that window is
  -- longer. If that dialog ends and she is still in the party (she was
  -- talked out of it), the mark shrinks to the end-grace: long enough for a
  -- remove call that follows the dialog, short enough that dismissing her
  -- by hand afterwards is not treated as her walking out.
  PartyDepartureVoluntaryActionMs = 20000,
  PartyDepartureVoluntaryDialogMs = 180000,
  PartyDepartureVoluntaryDialogEndGraceMs = 8000,
  -- Vanilla companions leave on their own at this approval of the host.
  -- Crossing it arms a self-leave; climbing back above it disarms it.
  -- A manual dismissal while she is still above this threshold is not relocated.
  PartyDepartureLowApprovalThreshold = -50,
  -- How many recent entries to retain (and re-write in full each time) for
  -- bridge output files that used to be overwritten with only the single
  -- latest message. Anything the external app misses on one poll is still
  -- visible in the next write, instead of being silently lost.
  ManualSpeechHistoryLength = 24,
  SpeakResultHistoryLength = 24,
  ActionResultHistoryLength = 24,
  -- CharacterStateService.State.Capture() runs ~15 Osiris calls plus
  -- equipment/inventory/spellbook/nearby-object sub-captures for a single
  -- character. During combat, the same character gets captured repeatedly
  -- within milliseconds by unrelated call sites (an event's source/target
  -- snapshot, the nearby "who else is around" roll call, and the debounced
  -- bridge-write's combat-context rebuild). This window lets those redundant
  -- calls reuse the most recent capture for that character instead of
  -- redoing all of that work from scratch every time. Set to 0 to disable
  -- (always fully fresh, at the old CPU cost). HitpointsChanged always
  -- forces a fresh read regardless of this setting, since HP deltas need to
  -- reflect every individual hit even if two land within the window.
  EventSnapshotCacheWindowMs = 250,
  ManualSpeechOpenDelayMs = 150,
  ManualSpeechKeys = {
    OpenClose = { ScanCode = "F4", Modifier = "NONE" },
    Thoughts = { ScanCode = "F5", Modifier = "NONE" },
    Speech = { ScanCode = "F6", Modifier = "NONE" },
    Send = { ScanCode = "F7", Modifier = "NONE" }
  },
  ManualSpeechKeyOverride = {
    OpenClose = false,
    Thoughts = false,
    Speech = false,
    Send = false
  },
  ManualSpeechController = {
    OpenClose = "",
    Thoughts = "",
    Speech = "",
    Send = ""
  },
  ManualSpeechControllerOverride = {
    OpenClose = false,
    Thoughts = false,
    Speech = false,
    Send = false
  },
  ManualSpeechDisabledKeys = {
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false }
  },
  ManualSpeechDisabledController = {
    { Button = "", Enabled = false },
    { Button = "", Enabled = false },
    { Button = "", Enabled = false },
    { Button = "", Enabled = false },
    { Button = "", Enabled = false }
  },
  NullGuid = "NULL_00000000-0000-0000-0000-000000000000",
  BannedStatusPrefixes = {
    "BOOST_",
    "SG_",
    "AI_",
    "AI_HELPER_",
    "HELPER_",
    "PROC_",
    "TRIGGER_",
    "INTERNAL_",
    "DEBUG_",
    "VISUAL_",
    "TRAVELBLOCK_",
    "INITIAL_",
    "INSURFACE",
    "N_",
    "HUNTERS_MARK_OWNER",
    "HUNTERS_MARK_REAPPLY"
  },
  CannotReactStatusPrefixes = {
    "SILENCED",
    "STUNNED",
    "PARALYZED",
    "PARALYSED",
    "SLEEPING",
    "SLEEP",
    "KNOCKED_OUT",
    "DOWNED"
  },
  CannotPerceiveStatusPrefixes = {
    "DEAD",
    "SLEEPING",
    "SLEEP",
    "KNOCKED_OUT",
    "DOWNED",
    "PETRIFIED",
    "BANISHED"
  },
  DefaultSpeechDialogKey = "laezeltest",
  -- SpeechService.lua round-robins through every key in SpeechDialogKeys on
  -- each anonymous (no explicit dialog_key) speak call -- which is
  -- essentially every call the companion app makes.
  --
  -- HISTORY (two-entry rotation, superseded by the pool described further
  -- down):
  -- Tried disabling this rotation (always using DefaultSpeechDialogKey
  -- alone), on the theory that only one of the two resources captured
  -- correctly and the other was silently failing to log. That was wrong and
  -- made things strictly worse: forcing a single resource for every
  -- consecutive line stopped generated speech from being captured AT ALL
  -- (0%), instead of the original every-other-line loss (~50%). That result
  -- points the other way -- reusing the identical dialog resource back-to-
  -- back for consecutive lines appears to break capture entirely, so
  -- rotating between at least two distinct resources is necessary, not
  -- optional, and has been restored as the only mode. See the comment on
  -- Capture.OnDialogStarted in DialogCaptureService.lua for the current
  -- leading theory on the remaining every-other-line gap.
  --
  -- COMBAT-LOG GAPS (current state): speak_result.json showed every recent
  -- app line was delivered by a real StartDialog_Internal dialog on the
  -- first attempt -- no DebugText fallbacks, no lost requests -- yet the
  -- player reports the game's own combat log still skips some of them. So
  -- the misses happen inside the game, after a successful dialog start.
  -- NOT PROVEN, but the working theory is that the engine treats a line as
  -- a repeat of one it already logged: with a two-entry rotation every line
  -- re-used a resource (same dialog UUID, node UUID, LineId and text
  -- handle) that had carried a different line seconds earlier, often while
  -- that earlier line was still on screen -- typically the second reply to
  -- something the player just said re-used the player's own resource. One
  -- of the two was also a "Repeated automated NPC Dialog", a category
  -- Larian documents as rate-limited ("only a maximum number of times per
  -- minute") for repeated barks.
  --
  -- So the pool below is nine separate "Automated NPC Dialog" resources
  -- (shartspeak plus eight copies of it that differ only in their UUIDs
  -- and text handle), handed out least-recently-used first, so a resource
  -- is not reused until eight other lines have gone by -- and that counts
  -- the player's own typed lines and, when enabled, thought lines, which
  -- draw from the same pool. laezeltest (the "Repeated"
  -- one) is no longer in the default pool; it is still defined below and
  -- still reachable with an explicit dialog_key.
  --
  -- The eight bg3ai_line_* resources only exist in-game once the mod has
  -- been repacked with their Story/DialogsBinary, [PAK]_Dialogs and
  -- english.xml entries. If one fails to start while another key works for
  -- the same speaker, SpeechService drops it from the pool for the rest of
  -- the session, so a stale .pak just degrades to the keys that do load.
  --
  -- `!bg3ai_speech_pool` in the server console prints the live pool;
  -- `!bg3ai_speech_pool legacy` switches this session back to
  -- SpeechLegacyDialogKeys (the old two-entry rotation) for comparison,
  -- `!bg3ai_speech_pool default` switches back.
  SpeechDialogKeys = {
    "shartspeak",
    "bg3ai_line_01",
    "bg3ai_line_02",
    "bg3ai_line_03",
    "bg3ai_line_04",
    "bg3ai_line_05",
    "bg3ai_line_06",
    "bg3ai_line_07",
    "bg3ai_line_08"
  },
  SpeechLegacyDialogKeys = {
    "laezeltest",
    "shartspeak"
  },
  -- How many different pool keys one speak attempt may try before giving
  -- up (each key costs a handful of Osiris calls when it fails).
  SpeechPoolMaxKeysPerAttempt = 3,
  -- A pool key that has never worked this session is dropped from the pool
  -- after failing this many times in calls where another key did work.
  SpeechPoolKeyFailureLimit = 2,
  -- Party members' thoughts in the combat log. The companion app sends each
  -- character's private thought on the speak request (payload.thoughts),
  -- whether or not payload.speech is filled in. The game has no call that
  -- writes arbitrary text to the combat log, so a thought gets there the
  -- same way speech does: as an automated dialog line from that character,
  -- which the game also shows over their head while it plays. A thought with
  -- no spoken line is still shown; it is not waiting on them to talk.
  --
  -- The on/off switches are MCM checkboxes on the "Combat Log" tab
  -- (MCM_blueprint.json): thoughts_in_combat_log (party members, spoken or
  -- not), npc_thoughts_with_speech_in_combat_log and
  -- npc_thoughts_alone_in_combat_log. The three values below are only the
  -- fallbacks used when MCM can't be read at all. Thoughts with no spoken
  -- line are read from the app's dialogue_ui.json (ThoughtLogService.lua).
  ThoughtsInCombatLog = false,
  NpcThoughtsWithSpeechInCombatLog = false,
  NpcThoughtsAloneInCombatLog = false,
  -- Put in front of the thought so it can't be mistaken for speech.
  ThoughtCombatLogPrefix = "(thinking) ",
  -- Whisper box (Speak box and Roleplay Director > Queue request): only
  -- characters within this many meters of the whisperer can hear it, and
  -- the line always starts with WhisperPrefix, in game and in the app.
  WhisperRangeMeters = 3.0,
  WhisperPrefix = "*Whisper* ",
  -- Built-in emotes (Server/EmoteService.lua, ScriptExtender/Lua/Emotes).
  -- Emotes cast as "spells" are sent to the app as typed-style actions
  -- ("*Kneeling down*") or, for voice-line emotes, as the captured spoken
  -- line -- never as a spell cast.
  EmoteIntegrationEnabled = true,
  -- Spell ids treated as emotes even without a description from
  -- BG3AI.EmoteProvider. The built-in emotes keep CLA's original spell ids.
  -- BG3AI_Expression_ is the facial-expression container added when Mazzle's
  -- Master of Expressions is also installed (Server/ExpressionService.lua).
  EmoteSpellPrefixes = {
    "CLA_Emotes_",
    "Target_CLA_",
    "Shout_CLA_",
    "BG3AI_Expression_"
  },
  -- Leave emote spells out of the spellbook lists sent to the app.
  HideEmoteSpellsFromSpellbook = true,
  -- How long to wait for a voice-line emote's spoken line to be captured.
  EmoteVoiceLineClaimWindowMs = 6000,
  -- If it isn't captured in time, send an approximate version of the line.
  EmoteVoiceLineFallback = true,
  -- BG3SX scenes (Server/SexSceneService.lua). The launcher spell is not
  -- reported. The opening pose and each later position are sent as actions
  -- ("*Naked, kissing Shadowheart*", then "*Naked, having sex with
  -- Shadowheart (Missionary)*"). "Naked, " is left off when that person
  -- still has clothes on.
  SexSceneIntegrationEnabled = true,
  -- Spell ids that belong to BG3SX or the Lewd scene launcher, including
  -- the trio picker spells. YOUR_LAST_THRUST is a BG3SX position spell
  -- whose id does not use the BG3SX_ prefix.
  SexSpellPrefixes = {
    "BG3SX_",
    "BG3SXSpells_",
    "LEWD_TRIO_",
    "YOUR_LAST_THRUST"
  },
  -- Leave those spells out of the spellbook lists sent to the app.
  HideSexSpellsFromSpellbook = true,
  KnownDialogResources = {
    froglady = "856462c5-1166-f4ec-e3fb-149862596fa8",
    laezeltest = "3e2d558f-bfe9-5232-540c-25f0d57db172",
    shartspeak = "09181d5d-adc7-d958-4371-bc496f27a8f6",
    ultimatetest = "477af710-beab-5606-0eb6-5630e51571fc",
    bg3ai_line_01 = "c0c2b62e-fc54-56b6-9306-5e3676e6bc2e",
    bg3ai_line_02 = "9d4c0df8-1c80-51fe-8a98-90c4a472fff8",
    bg3ai_line_03 = "7ff8e223-4003-5b47-a97d-0fb9e18038dd",
    bg3ai_line_04 = "8bc2e359-a32a-5063-b09e-873398e897c9",
    bg3ai_line_05 = "010846ba-2e4f-5eb8-bef0-9f03c17aa8df",
    bg3ai_line_06 = "5a2a2ed4-1a12-58e3-b22e-22249e887fe3",
    bg3ai_line_07 = "c31ce038-ed8b-5146-b83e-8aac3e17b9c9",
    bg3ai_line_08 = "1a4678ce-8b77-5d2b-ba8f-2403b70cb112"
  },
  KnownDialogs = {
    laezeltest = {
      ResourceName = "laezeltest",
      DialogUUID = "bfcf23ef-f69d-00ae-a919-f3f625a6471f",
      DialogResource = "laezeltest_bfcf23ef-f69d-00ae-a919-f3f625a6471f",
      ToolkitResourceUUID = "3e2d558f-bfe9-5232-540c-25f0d57db172",
      Handle = "hfaa95378g0fe4g2f0fg4f88g8186072d77f2",
      DefaultText = "Test Speak",
      Category = "Repeated automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    player_laezel = {
      ResourceName = "Player_Laezel",
      DialogUUID = "aeafe035-81a7-3e78-8dad-71046337e204",
      DialogResource = "Player_Laezel_aeafe035-81a7-3e78-8dad-71046337e204",
      Handle = "h9231db0eg11e6ge7a7gfc4bg5852d57b7356",
      DefaultText = "Hello! [1]",
      Category = "Generic NPC Dialog",
      WorksForOverheadSpeech = false
    },
    shartspeak = {
      ResourceName = "shartspeak",
      DialogUUID = "833cd27d-b9e2-1850-ccec-9e85edac75a9",
      DialogResource = "shartspeak_833cd27d-b9e2-1850-ccec-9e85edac75a9",
      ToolkitResourceUUID = "09181d5d-adc7-d958-4371-bc496f27a8f6",
      Handle = "h9e7956f8g5f23gf3d2gec9bg91575c5e7278",
      DefaultText = "This is a test to see if this works!",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    ultimatetest = {
      ResourceName = "ultimatetest",
      DialogUUID = "6ea0bf0b-d5f3-6a63-02ae-cdbb2587cc51",
      DialogResource = "ultimatetest_6ea0bf0b-d5f3-6a63-02ae-cdbb2587cc51",
      ToolkitResourceUUID = "477af710-beab-5606-0eb6-5630e51571fc",
      Handle = "h6e9e37cbg75f6g518fg6bbcg16251f1168af",
      DefaultText = "In here!",
      Category = "Generic NPC Dialog",
      WorksForOverheadSpeech = false
    },
    -- bg3ai_line_01..08: clones of shartspeak (same structure, same
    -- "Automated NPC Dialog" category), each with its own dialog UUID, node
    -- UUID, LineId, text handle and dialog-bank ID. See SpeechDialogKeys.
    bg3ai_line_01 = {
      ResourceName = "bg3ai_line_01",
      DialogUUID = "400748e6-a27a-509c-b285-e12f8539d546",
      DialogResource = "bg3ai_line_01_400748e6-a27a-509c-b285-e12f8539d546",
      ToolkitResourceUUID = "c0c2b62e-fc54-56b6-9306-5e3676e6bc2e",
      Handle = "h3d601e0fg08a4g5ebdg81e1gd52f9e8ec882",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_02 = {
      ResourceName = "bg3ai_line_02",
      DialogUUID = "95c7b496-7442-53af-90f8-c4d634466efa",
      DialogResource = "bg3ai_line_02_95c7b496-7442-53af-90f8-c4d634466efa",
      ToolkitResourceUUID = "9d4c0df8-1c80-51fe-8a98-90c4a472fff8",
      Handle = "h0d37744dg19b2g5b6ag9962gb83b3a48d6d0",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_03 = {
      ResourceName = "bg3ai_line_03",
      DialogUUID = "1daee182-044c-5eab-9eee-f406f58bda06",
      DialogResource = "bg3ai_line_03_1daee182-044c-5eab-9eee-f406f58bda06",
      ToolkitResourceUUID = "7ff8e223-4003-5b47-a97d-0fb9e18038dd",
      Handle = "h7928a8e4g3ccdg56b1gbba1g6c7de9a1d382",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_04 = {
      ResourceName = "bg3ai_line_04",
      DialogUUID = "43a8e52e-2370-5330-aa7a-4ff0cb0c7f18",
      DialogResource = "bg3ai_line_04_43a8e52e-2370-5330-aa7a-4ff0cb0c7f18",
      ToolkitResourceUUID = "8bc2e359-a32a-5063-b09e-873398e897c9",
      Handle = "h7e2c2ab8g7727g5ba8ga42egfebdd239ba42",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_05 = {
      ResourceName = "bg3ai_line_05",
      DialogUUID = "f41fb6bf-1833-5af9-a65f-878623dce504",
      DialogResource = "bg3ai_line_05_f41fb6bf-1833-5af9-a65f-878623dce504",
      ToolkitResourceUUID = "010846ba-2e4f-5eb8-bef0-9f03c17aa8df",
      Handle = "h74b8dc6ag79acg5da9gab6cgf6a62410fc39",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_06 = {
      ResourceName = "bg3ai_line_06",
      DialogUUID = "d6100876-6362-59f0-ade5-faede615e016",
      DialogResource = "bg3ai_line_06_d6100876-6362-59f0-ade5-faede615e016",
      ToolkitResourceUUID = "5a2a2ed4-1a12-58e3-b22e-22249e887fe3",
      Handle = "hf4421901g6b8bg5609gafccgabd02f55a167",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_07 = {
      ResourceName = "bg3ai_line_07",
      DialogUUID = "a83a4505-2816-5f2c-9ef9-62d88d0f9114",
      DialogResource = "bg3ai_line_07_a83a4505-2816-5f2c-9ef9-62d88d0f9114",
      ToolkitResourceUUID = "c31ce038-ed8b-5146-b83e-8aac3e17b9c9",
      Handle = "h1d576b2eg3b56g5eaeg812dgd3b91bbe1eb2",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    bg3ai_line_08 = {
      ResourceName = "bg3ai_line_08",
      DialogUUID = "17fba1f8-cf4d-58bf-842f-52b148fa89f1",
      DialogResource = "bg3ai_line_08_17fba1f8-cf4d-58bf-842f-52b148fa89f1",
      ToolkitResourceUUID = "1a4678ce-8b77-5d2b-ba8f-2403b70cb112",
      Handle = "h91b27a7dg483bg5337ga9f0ge18066a78e72",
      DefaultText = "...",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    }
  }
}

function BG3AI.IsEventEnabled(eventType)
  local enabled = (BG3AI.Config or {}).EnabledEvents
  if type(enabled) ~= "table" or enabled[eventType] == nil then
    return true
  end
  return enabled[eventType] == true
end

function BG3AI.DebugLog(scope, message)
  if (BG3AI.Config or {}).VerboseLogging == true then
    _P("[BG3AI][" .. tostring(scope or "Debug") .. "] " .. tostring(message))
  end
end

local function compactLine(value)
  local text = tostring(value or ""):gsub("[\r\n]+", " ")
  return text
end

function BG3AI.RoleplayLog(speaker, text)
  _P("[BG3AI][Roleplay] " .. compactLine(speaker) .. ": " .. compactLine(text))
end

function BG3AI.DialogueLog(speaker, text)
  _P("[BG3AI][Dialogue] " .. compactLine(speaker) .. ": " .. compactLine(text))
end

return BG3AI.Config
