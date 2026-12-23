-- ImmersiveNudity_SE_Patch
--
-- Detects corpse looting and on-death destruction, then applies a BG3SX-style
-- nudity fix to NPCs that use baked CharacterVisual body slots instead of real
-- equipment visuals.
--
-- Trigger conditions:
-- 1) the item equipped in the Breast slot at death is destroyed on death, OR
-- 2) any item is looted after death, OR
-- 3) the corpse becomes fully looted.
--
-- The visual fix only applies if the dead character appears to be one of the
-- fake-clothed cases:
-- - body-covering CharacterVisual slots are filled
-- - a genital visual is added if one is missing
--
-- With apcs_RestSystem loaded, its converted recruits are left to it (see
-- "Working alongside apcs_RestSystem" below).
--
-- TWO HOMES (2026-11-23). This script ships in ImmersiveNudity_SE_Patch and,
-- byte-identical, inside apcs_RestSystem
-- (Shared/ImmersiveNudity/ImmersiveNuditySEPatch.lua), so a fix is copied
-- across as the whole file. apcs_RestSystem sets IMNSEP_HOST before loading
-- it (its Shared/Nudity.lua); without IMNSEP_HOST this is the standalone mod
-- and everything below behaves exactly as before.
--   IMNSEP_HOST.Name              who runs this copy
--   IMNSEP_HOST.BackupDir         its own backup folder (the standalone's isn't touched)
--   IMNSEP_HOST.LogPrefix         its own log prefix
--   IMNSEP_HOST.LogFile           its own log file (the standalone's is
--                                 ImmersiveNudity_SE_Patch.log)
--   IMNSEP_HOST.StandaloneLoaded  ImmersiveNudity_SE_Patch is installed as well
--   IMNSEP_HOST.LootFeaturesOn()  whether the dead/looted stripping runs: the
--                                 host's MCM switch, and never while the
--                                 standalone is installed (it does that itself)
--   IMNSEP_HOST.RetiredLookTemplates  { [slot] = { ids } }: look templates
--                                 the host no longer puts outfits on, whose
--                                 items can still be in a save
--                                 (LookItems.managed)
-- The look stripping for apcs_RestSystem's recruit clones (IMNSEP.StripLook
-- and friends, after the IMNSEP calls near the end) works in both homes and
-- is never switched off.
local HOST = type(IMNSEP_HOST) == "table" and IMNSEP_HOST or {}
local HOSTED = HOST.Name ~= nil

-- The save's data (look items, the stripped list): the Script Extender saves
-- this mod's PersistentVars only when it is a table, and puts the saved one
-- back over it before SessionLoaded. Nothing made it one in the standalone,
-- so a new game there saved none of it (2026-11-26).
PersistentVars = PersistentVars or {}

-- The dead/looted features: always in the standalone; in a host, when it says
-- so (asked each time, so its MCM switch works mid-game).
local function lootFeaturesOn()
    if not HOSTED or type(HOST.LootFeaturesOn) ~= "function" then
        return true
    end
    local ok, on = pcall(HOST.LootFeaturesOn)
    return not ok or on ~= false
end

local deadCharacters = {}
local deathSnapshots = {}
local pendingLootTransfers = {}
local pendingEmptyChecks = {}
local pendingLooters = {}
local nudityFixed = {}
local visualSessionBackups = {}
local visualDiskBackups = nil

local STRIPPED_STATUS = "INSP_STRIPPED_VISUALS"
local SOURCE_STRIP_STATUS = "STRIPPED"
local STRIPPED_REASON_SAVE_REAPPLY = "save_reload_reapply"
local VISUAL_BACKUP_DIR = HOST.BackupDir or "ImmersiveNudity_SE_Patch"
local VISUAL_BACKUP_FILE = VISUAL_BACKUP_DIR .. "/visual_template_backups.json"
-- Diagnostic-only output file for LogVisualMatchProbe -- written via the
-- same Ext.IO.CreateDirectory/SaveFile pattern already proven to work for
-- VISUAL_BACKUP_FILE, rather than via Log(), because the SE in-game console
-- appears to drop or scroll past very long/early lines before they can be
-- copied out (repeated pastes of the console log have shown zero
-- VisualMatchProbe_* lines despite the probe code definitely running -- see
-- the SlotDroppedNearCharacter/bakedVisualResource lines from the same
-- build). A file on disk has no such limit and survives until overwritten.
local VISUAL_MATCH_PROBE_FILE = VISUAL_BACKUP_DIR .. "/visual_match_probe.json"
local ApplyNudityFix
local ApplyVisualStrip
local MaybeBeginStripPrompt

-- Corpses already handled by the full-loot auto-strip, so it never runs
-- twice for the same corpse. (The interactive "strip them of everything?"
-- pop-up and its slot-by-slot wizard were removed -- see Look items.)
local promptedCharacters = {}

-- Best-effort generic fallback item spawned in place of a purely baked-on
-- (non-real) clothing layer, keyed by baked visual slot. Gloves/Footwear/
-- Body/Cloak/Underwear here reuse the same stat catalogue the starter-
-- equipment tables below already draw from; ARM_Leather_Body and
-- ARM_Boots_Leather are already exercised elsewhere in this file, but the
-- Gloves/Underwear/Cloak entries are unverified placeholders -- confirm
-- these stat IDs in-game and adjust if they don't resolve on your install.
local GENERIC_SLOT_FALLBACK_ITEMS = {
    Gloves = { "ARM_Gloves_Leather" },
    Footwear = { "ARM_Boots_Leather" },
    -- Body is a plain robe (AC 10, same as wearing nothing) rather than the
    -- old leather armor: it is the fallback when no visual-matching item is
    -- found, and the stat donor that neutralizes a visual-matching one.
    Body = { "ARM_Robe_Body" },
    Underwear = { "ARM_Underwear" },
    -- Cloak intentionally removed from here: "ARM_Cloak_Leather" is not a
    -- real stat name and never resolved (confirmed repeatedly via
    -- SlotReconstructStatMissing slot=Cloak in every test log). See
    -- GENERIC_SLOT_DIRECT_TEMPLATES below for the real replacement.
}

-- Some slots have no plain-leather vanilla stat to hang a generic item off
-- of (Cloak has no unenchanted "leather cloak" item in the base game). For
-- those, spawn a real, verified root template directly by GUID instead of
-- resolving through Ext.Stats.Get(...).RootTemplate. a1978b4d-3d93-49ec-9a8b-
-- d19171ed35d5 is Armory's own Transmogger.defaultPieces.Cloak -- a stat-less
-- cosmetic cloak template that mod already spawns via Osi.CreateAt for
-- exactly this "generic placeholder appearance, no stats" purpose, so it's
-- confirmed to exist and be spawnable, not a guess.
local GENERIC_SLOT_DIRECT_TEMPLATES = {
    Cloak = "a1978b4d-3d93-49ec-9a8b-d19171ed35d5",
}

local EQUIP_SLOTS = {
    "Helmet", "Cloak", "Breast", "Melee Main Weapon", "Melee Offhand Weapon",
    "Ranged Main Weapon", "Ranged Offhand Weapon", "Underwear", "Boots",
    "Gloves", "VanityBody", "VanityBoots", "Ring", "Ring2", "Amulet", "MusicalInstrument"
}

local BODY_VISUAL_SLOTS = {
    Body = true,
    Underwear = true,
    Gloves = true,
    Footwear = true,
    Cloak = true,
}

-- Maps a real equipment slot name (as used by Osi.GetEquippedItem and by
-- Damage_Destruction's own EQUIP_SLOTS list) to the corresponding baked
-- CharacterVisual slot name above, for the instant destruction reaction.
-- Only the five slots that have a baked-visual equivalent are listed here
-- -- Helmet, weapons, rings, amulet etc. have no baked "fake clothing"
-- counterpart in this system, so their destruction is intentionally not
-- mapped and is ignored by that reaction.
local EQUIP_SLOT_TO_VISUAL_SLOT = {
    Breast = "Body",
    Boots = "Footwear",
    Gloves = "Gloves",
    Cloak = "Cloak",
    Underwear = "Underwear",
}

local STARTER_EQUIPMENT_SLOT_ALIASES = {
    Breast = { "Breast", "VanityBody" },
    Boots = { "Boots", "VanityBoots" },
    Gloves = { "Gloves" },
    Cloak = { "Cloak" },
    Underwear = { "Underwear" },
}

local CLASS_KEY_LOOKUP_ORDER = {
    "BARBARIAN", "BARD", "CLERIC", "DRUID", "FIGHTER", "MONK",
    "PALADIN", "RANGER", "ROGUE", "SORCERER", "WARLOCK", "WIZARD"
}

local CLASS_ALIASES = {
    MAGE = "WIZARD"
}

local STARTER_CLASS_EQUIPMENT = {
    BARBARIAN = {
        { Slot = "Breast", Stats = { "ARM_Barbarian", "ARM_Barbarian_Body", "ARM_Padded_Body" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    BARD = {
        { Slot = "Breast", Stats = { "ARM_Bard", "ARM_Bard_Body", "ARM_Leather_Body" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    CLERIC = {
        { Slot = "Breast", Stats = { "ARM_ChainShirt_Body", "ARM_ScaleMail_Body" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    DRUID = {
        { Slot = "Breast", Stats = { "ARM_Leather_Body_Druid", "ARM_Druid_Body", "ARM_Leather_Body" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather_Druid", "ARM_Boots_Leather" } },
    },
    FIGHTER = {
        { Slot = "Breast", Stats = { "ARM_ScaleMail_Body", "ARM_ChainMail_Body" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    MONK = {
        { Slot = "Breast", Stats = { "ARM_Monk", "ARM_Monk_Body", "ARM_Robe_Body" } },
        { Slot = "Boots", Stats = { "ARM_Shoes_Monk", "ARM_Boots_Monk", "ARM_Shoes" } },
    },
    PALADIN = {
        { Slot = "Breast", Stats = {
            "ARM_ScaleMail_Body",
            "ARM_ScaleMail_Body_Paladin_Ancients",
            "ARM_ScaleMail_Body_Paladin_Devotion",
            "ARM_ScaleMail_Body_Paladin_Vengeance",
            "ARM_ScaleMail_Body_Paladin_Crown",
        } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    RANGER = {
        { Slot = "Breast", Stats = { "ARM_Leather_Body", "ARM_Leather_Body_Ranger" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    ROGUE = {
        { Slot = "Breast", Stats = { "ARM_Leather_Body_Rogue", "ARM_Leather_Body" } },
        { Slot = "Boots", Stats = { "ARM_Boots_Leather" } },
    },
    SORCERER = {
        { Slot = "Breast", Stats = {
            "ARM_Robe_Body_Sorcerer",
            "ARM_Robe_Body_Sorcerer_DraconicAncestry",
            "ARM_Robe_Body_Sorcerer_StormSorcery",
            "ARM_Sorcerer_Body",
            "ARM_Robe_Body",
        } },
        { Slot = "Boots", Stats = { "ARM_Shoes", "ARM_Boots_Leather" } },
    },
    WARLOCK = {
        { Slot = "Breast", Stats = { "ARM_Padded_Body", "ARM_Warlock_Body", "ARM_Robe_Body" } },
        { Slot = "Boots", Stats = { "ARM_Shoes", "ARM_Boots_Leather" } },
    },
    WIZARD = {
        { Slot = "Breast", Stats = { "ARM_Robe_Body", "ARM_Wizard_Body" } },
        { Slot = "Boots", Stats = { "ARM_Shoes", "ARM_Boots_Leather" } },
    },
}

local GITHYANKI_RAIDER_EQUIPMENT = {
    { Slot = "Breast", Stats = { "FRA_Githyanki_Clothing_Raider" } },
    { Slot = "Boots", Stats = { "FRA_Githyanki_Raider_Greaves_D" } },
    { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_A", "FRA_Githyanki_Bracers_C" } },
    { Slot = "Underwear", Stats = { "ARM_Underwear_Githyanki" } },
}

local GITHYANKI_YOUTH_EQUIPMENT = {
    { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A", "FRA_Githyanki_Leather_B" } },
    { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A", "FRA_FlamingFist_BootsLeather" } },
    { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D", "FRA_Githyanki_Bracers_C" } },
}

local GITHYANKI_DEFAULT_EQUIPMENT = {
    { Slot = "Breast", Stats = { "ARM_HalfPlate_Body_Githyanki" } },
    { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
    { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_A" } },
}

local GITHYANKI_ARDENT_EQUIPMENT = {
    { Slot = "Breast", Stats = { "FRA_Githyanki_Robe" } },
    { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
    { Slot = "Gloves", Stats = { "MAG_Githborn_MageHandSupport_Gloves" } },
}

local GITHYANKI_DOCTOR_EQUIPMENT = {
    { Slot = "Breast", Stats = { "ARM_Robe_Body" } },
}

local GITHYANKI_EQUIPMENT_BY_SET = {
    EQP_Gith_Student = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_B" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student2 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_B" } },
        { Slot = "Boots", Stats = { "FRA_FlamingFist_BootsLeather" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student3 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A" } },
        { Slot = "Boots", Stats = { "FRA_FlamingFist_BootsLeather" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student4 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_B" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student5 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_B" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student6 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student7 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student8 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_D" } },
    },
    EQP_Gith_Student9 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
    },
    EQP_Gith_Student10 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_A" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_C" } },
    },
    EQP_Gith_Student11 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Leather_B" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_C" } },
    },
    EQP_Githyanki_Raider_Female = GITHYANKI_RAIDER_EQUIPMENT,
    EQP_Githyanki_Raider_Female2 = GITHYANKI_RAIDER_EQUIPMENT,
    EQP_Githyanki_Raider_Female3 = GITHYANKI_RAIDER_EQUIPMENT,
    EQP_Githyanki_Raider_Female4 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Clothing_Raider" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Raider_Greaves_D" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_B_Inquisitor" } },
        { Slot = "Underwear", Stats = { "ARM_Underwear_Githyanki" } },
    },
    EQP_Githyanki_Raider_Female5 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Clothing_Raider" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Raider_Greaves_D" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_B_Inquisitor" } },
        { Slot = "Underwear", Stats = { "ARM_Underwear_Githyanki" } },
    },
    EQP_Githyanki_Raider_Male = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Clothing_Raider" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Raider_Greaves_D" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_C" } },
        { Slot = "Underwear", Stats = { "ARM_Underwear_Githyanki" } },
    },
    EQP_Githyanki_Raider_Male2 = GITHYANKI_RAIDER_EQUIPMENT,
    EQP_Githyanki_Raider_Male3 = GITHYANKI_RAIDER_EQUIPMENT,
    EQP_Githyanki_Raider_Male4 = GITHYANKI_RAIDER_EQUIPMENT,
    EQP_Githyanki_Raider_Male5 = {
        { Slot = "Breast", Stats = { "FRA_Githyanki_Clothing_Raider" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Raider_Greaves_D" } },
        { Slot = "Gloves", Stats = { "FRA_Githyanki_Bracers_B_Inquisitor" } },
        { Slot = "Underwear", Stats = { "ARM_Underwear_Githyanki" } },
    },
    EQP_Gith_Captain = {
        { Slot = "Breast", Stats = { "ARM_HalfPlate_Body_Githyanki" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
    },
    EQP_Gith_Captain_2 = {
        { Slot = "Breast", Stats = { "ARM_HalfPlate_Body_Githyanki" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
    },
    EQP_Gith_Captain_3 = {
        { Slot = "Breast", Stats = { "ARM_HalfPlate_Body_Githyanki" } },
        { Slot = "Boots", Stats = { "FRA_Githyanki_Greaves_A" } },
        { Slot = "Gloves", Stats = { "EO_Fighter_ActionSurge_AttackBonus_Gloves", "FRA_Githyanki_Bracers_A" } },
    },
    EQP_Gith_Ardent_Ambush = GITHYANKI_ARDENT_EQUIPMENT,
    EQP_InfirmaryAmbushGuard = GITHYANKI_DEFAULT_EQUIPMENT,
    EQP_Longsword_HalfPlate_Gith = GITHYANKI_DEFAULT_EQUIPMENT,
    IN_Gith_Captain = GITHYANKI_DEFAULT_EQUIPMENT,
    CRE_Doctor = GITHYANKI_DOCTOR_EQUIPMENT,
}

local RACE_TAGS = {
    HUMAN = "69fd1443-7686-4ca9-9516-72ec0b9d94d7",
    TIEFLING = "aaef5d43-c6f3-434d-b11e-c763290dbe0c",
    DWARF = "486a2562-31ae-437b-bf63-30393e18cbdd",
    ELF = "351f4e42-1217-4c06-b47a-443dcf69b111",
    HALF_ELF = "34317158-8e6e-45a2-bd1e-6604d82fdda2",
    DROW = "a672ac1d-d088-451a-9537-3da4bf74466c",
    GNOME = "1f0551f3-d769-47a9-b02b-5d3a8c51978c",
    HALFLING = "b99b6a5d-8445-44e4-ac58-81b2ee88aab1",
    DRAGONBORN = "02e5e9ed-b6b2-4524-99cd-cb2bc84c754a",
    HALF_ORC = "3311a9a9-cdbc-4b05-9bf6-e02ba1fc72a3",
    GITHYANKI = "677ffa76-2562-4217-873e-2253d4720ba4",
}

-- The genital each NPC body gets. In the base game's mesh names
-- Genital_A is always a vulva, and Genital_B and Genital_C are always
-- penises. The M / MS / F / FS part of a name only says which body the
-- mesh is shaped for, so TIF_M_NKD_Body_Genital_A is a vulva made for a
-- male tiefling body. Each entry below says which it is and names its
-- mesh, checked against the game's own penis and vulva tags.
-- The two BFPPSA meshes need BFPPSA or BG3AI installed: BG3AI carries
-- copies of them, with no entry in character creation.
local SPECIFIC_GENITALS = {
    DwarfMale = "2a418650-ba7b-26a5-72b3-6a678bc833f5", -- penis: DWR_M_NKD_Body_Genital_B
    DwarfFemale = "7058e55a-5d40-fbce-0662-671eb6529de8", -- vulva: DWR_F_NKD_Body_Genital_A

    TieflingMaleStrong = "ee1d9dbf-d8aa-4304-906c-572c5654275b", -- penis: "BB Hung Uncut Shaved" (BFPPSA), made for the normal tiefling male body
    TieflingFemaleStrong = "ae93a5e1-f9f4-b419-9555-98a4cb6a9fcd", -- vulva: TIF_FS_NKD_Body_Genital_A
    TieflingMale = "ee1d9dbf-d8aa-4304-906c-572c5654275b", -- penis: "BB Hung Uncut Shaved" (BFPPSA), made for the normal tiefling male body
    TieflingFemale = "d66bd22b-7318-5f09-61f5-b147a4fdfa64", -- vulva: TIF_F_NKD_Body_Genital_A

    HalfElfMale = "441354be-b2c8-c3c5-5474-26407c139644", -- penis: HUM_M_NKD_Body_Genital_B_NoHair
    HalfElfFemale = "73b6a905-837b-2a05-4784-65f02e2432b7", -- vulva: HUM_F_NKD_Body_Genital_A_NoHair

    GnomeMale = "c30da19d-bad8-7242-dd74-0bf3555f503f", -- penis: GNO_M_NKD_Body_Genital_B_NoHair
    GnomeFemale = "40aa709c-7aca-ee05-6f33-10a515dbb19e", -- vulva: GNO_F_NKD_Body_Genital_A_NoHair

    ElfMale = "aa5de80e-ae92-33b0-b32f-0119db775761", -- penis: ELF_M_NKD_Body_Genital_B_NoHair
    ElfFemale = "1f07d7e4-e0a1-3114-93ae-dd2f0bdfc0b0", -- vulva: ELF_F_NKD_Body_Genital_A_NoHair
    ElfMaleStrong = "d633e71b-781c-a913-81ac-562d959a4097", -- penis: ELF_MS_NKD_Body_Genital_B_NoHair
    ElfFemaleStrong = "078ea8bf-18e4-4737-fb98-2a1cd7005e34", -- vulva: ELF_FS_NKD_Body_Genital_A_NoHair

    DragonbornMale = "38bb9ec3-f5d3-18a5-4484-007ecccabc8e", -- penis: DGB_M_NKD_Body_Genital_B
    DragonbornFemale = "5327907a-36dd-7c0a-a4c5-328f4fe1e558", -- vulva: DGB_F_NKD_Body_Genital_A

    HalfOrcMale = "0384e35e-5c63-4007-bd73-ef37e61a2fe7", -- penis: "BB Hung Uncut Shaved" (BFPPSA), made for the half-orc male body
    HalfOrcFemale = "96031c7d-7b42-e471-6401-242aaa990e5a", -- vulva: HRC_F_NKD_Body_Genital_A_NoHair

    HalflingMale = "fbbc3b2b-5b71-84f4-90e1-6f99fd6e3e83", -- penis: HFL_M_NKD_Body_Genital_B_NoHair
    HalflingFemale = "5c3936cf-9c04-ae4b-cc20-f19cdf437e82", -- vulva: HFL_F_NKD_Body_Genital_A_NoHair

    HumanMale = "6236e77f-6127-5de9-d390-72b0ed12d1fd", -- penis: HUM_M_NKD_Body_Genital_B
    HumanFemale = "73b6a905-837b-2a05-4784-65f02e2432b7", -- vulva: HUM_F_NKD_Body_Genital_A_NoHair
    HumanMaleStrong = "72fa164d-3c5a-e5e8-5de7-65cd9f6a1f4a", -- penis: HUM_MS_NKD_Body_Genital_B
    HumanFemaleStrong = "edc51b23-74e9-fdb3-bc99-dc5a2450025a", -- vulva: HUM_FS_NKD_Body_Genital_A_NoHair

    GithyankiMale = "791bf9f1-280e-227e-5bd4-7b9b55a38b87", -- penis: GTY_M_NKD_Body_Genital_B_NoHair
    GithyankiFemale = "82880fbb-57fc-82a5-6724-446352f4dc30", -- vulva: GTY_F_NKD_Body_Genital_A_NoHair
}


local VISUAL_TEMPLATE_MATCHES = {
    {
        key = "TieflingMaleStrong",
        genital = SPECIFIC_GENITALS.TieflingMaleStrong,
        force = true,
        base = {
            ["d5c3d399-d0a6-018a-caba-6e5496f3e939"] = true,
            ["TIF_MS_Base"] = true,
        },
        body = {
            ["19a26e1b-f24e-2ea4-5f48-24b15c49c10d"] = true,
            ["TIF_MS_NKD_Body_A"] = true,
        },
    },
    {
        key = "TieflingMale",
        genital = SPECIFIC_GENITALS.TieflingMale,
        force = true,
        base = {
            ["17eb4495-aeb5-a417-83a1-79b39313cba2"] = true,
            ["TIF_M_Base"] = true,
        },
        body = {
            ["9d618ae2-7993-5cea-bfea-887a010e2c2b"] = true,
            ["TIF_M_NKD_Body_A"] = true,
        },
    },
    {
        key = "TieflingFemaleStrong",
        genital = SPECIFIC_GENITALS.TieflingFemaleStrong,
        force = true,
        base = {
            ["e7408ec2-bba9-420b-cfe2-7943a660bffe"] = true,
            ["TIF_FS_Base"] = true,
        },
        body = {
            ["a89dc12f-f2d2-f66b-cb25-eebbaa429a25"] = true,
            ["TIF_FS_NKD_Body_A"] = true,
        },
    },
    {
        key = "TieflingFemale",
        genital = SPECIFIC_GENITALS.TieflingFemale,
        force = true,
        base = {
            ["32c30a04-896d-33fd-69eb-5c5ab5dfa284"] = true,
            ["TIF_F_Base"] = true,
        },
        body = {
            ["820ddd41-7946-f026-099f-7034983d50d2"] = true,
            ["TIF_F_NKD_Body_A"] = true,
        },
    },
    {
        key = "HalfElfMale",
        genital = SPECIFIC_GENITALS.HalfElfMale,
        force = true,
        base = {
            ["a3f2cad3-11d3-4316-4670-6bf33caf5d61"] = true,
            ["HEL_M_Base"] = true,
        },
    },
    {
        key = "HalfElfFemale",
        genital = SPECIFIC_GENITALS.HalfElfFemale,
        force = true,
        base = {
            ["235bf529-e7d8-a807-e5a5-01b9e8dcb815"] = true,
            ["HEL_F_Base"] = true,
        },
    },
    {
        key = "DwarfMale",
        genital = SPECIFIC_GENITALS.DwarfMale,
        force = true,
        base = {
            ["8b6061bf-f71c-9496-bd22-6b5eb1998ddc"] = true,
            ["DWR_M_Base"] = true,
        },
        body = {
            ["a2883048-858d-2937-720d-795a83666532"] = true,
            ["DWR_M_NKD_Body_A"] = true,
        },
    },
    {
        key = "DwarfFemale",
        genital = SPECIFIC_GENITALS.DwarfFemale,
        force = true,
        base = {
            ["7f96a865-11e1-8ad2-16dc-9a66621fbf75"] = true,
            ["DWR_F_Base"] = true,
        },
    },
    {
        key = "GnomeMale",
        genital = SPECIFIC_GENITALS.GnomeMale,
        force = true,
        base = {
            ["fae3bae2-d48f-6d66-5357-ec571a474b9c"] = true,
            ["GNO_M_Base"] = true,
        },
    },
    {
        key = "GnomeFemale",
        genital = SPECIFIC_GENITALS.GnomeFemale,
        force = true,
        base = {
            ["cc86c035-ec2b-1ab3-4d8d-5d39092c908c"] = true,
            ["GNO_F_Base"] = true,
        },
    },
    {
        key = "ElfMale",
        genital = SPECIFIC_GENITALS.ElfMale,
        force = true,
        base = {
            ["4deb74a3-fe9a-723f-89b5-799a97335cc4"] = true,
            ["ELF_M_Base"] = true,
        },
    },
    {
        key = "ElfFemale",
        genital = SPECIFIC_GENITALS.ElfFemale,
        force = true,
        base = {
            ["c05cb1dc-81eb-647b-3e03-e9bf4301fcc4"] = true,
            ["ELF_F_Base"] = true,
        },
    },
    {
        key = "ElfMaleStrong",
        genital = SPECIFIC_GENITALS.ElfMaleStrong,
        force = true,
        base = {
            ["a75fb725-497c-bc68-2b61-95922e747cf6"] = true,
            ["ELF_MS_Base"] = true,
        },
    },
    {
        key = "ElfFemaleStrong",
        genital = SPECIFIC_GENITALS.ElfFemaleStrong,
        force = true,
        base = {
            ["738d6807-26d2-58e3-3906-e7b19347a124"] = true,
            ["ELF_FS_Base"] = true,
        },
    },
    {
        key = "DragonbornMale",
        genital = SPECIFIC_GENITALS.DragonbornMale,
        force = true,
        base = {
            ["61889c0b-81c3-730a-7bbc-805119a34957"] = true,
            ["DGB_M_Base"] = true,
        },
    },
    {
        key = "DragonbornFemale",
        genital = SPECIFIC_GENITALS.DragonbornFemale,
        force = true,
        base = {
            ["99911834-d7c2-481e-2eca-202587d6e3a8"] = true,
            ["DGB_F_Base"] = true,
        },
    },
    {
        key = "HalfOrcMale",
        genital = SPECIFIC_GENITALS.HalfOrcMale,
        force = true,
        base = {
            ["d408a7d2-4767-5593-93ec-0961cf24add6"] = true,
            ["HRC_M_Base"] = true,
        },
    },
    {
        key = "HalfOrcFemale",
        genital = SPECIFIC_GENITALS.HalfOrcFemale,
        force = true,
        base = {
            ["a96187a4-68dc-db02-93b4-ae0efd2ba939"] = true,
            ["HRC_F_Base"] = true,
        },
    },
    {
        key = "HalflingMale",
        genital = SPECIFIC_GENITALS.HalflingMale,
        force = true,
        base = {
            ["409c4b1f-c20c-0435-41f5-215ce127ea5d"] = true,
            ["HFL_M_Base"] = true,
        },
    },
    {
        key = "HalflingFemale",
        genital = SPECIFIC_GENITALS.HalflingFemale,
        force = true,
        base = {
            ["94fb3daa-14ee-b979-935d-9c6f94603235"] = true,
            ["HFL_F_Base"] = true,
        },
    },
    {
        key = "HumanMale",
        genital = SPECIFIC_GENITALS.HumanMale,
        force = true,
        base = {
            ["3773c64c-c5a9-9baf-1b85-6bee029ee044"] = true,
            ["Hum_M_Base"] = true,
            ["HUM_M_Base"] = true,
        },
    },
    {
        key = "HumanFemale",
        genital = SPECIFIC_GENITALS.HumanFemale,
        force = true,
        base = {
            ["4b8ff439-0a98-6e6c-ad48-c695c1c29b27"] = true,
            ["Hum_F_Base"] = true,
            ["HUM_F_Base"] = true,
        },
    },
    {
        key = "HumanMaleStrong",
        genital = SPECIFIC_GENITALS.HumanMaleStrong,
        force = true,
        base = {
            ["20b3ea2f-40db-418e-81fd-5dabe2d3e62b"] = true,
            ["Hum_MS_Base"] = true,
            ["HUM_MS_Base"] = true,
        },
    },
    {
        key = "HumanFemaleStrong",
        genital = SPECIFIC_GENITALS.HumanFemaleStrong,
        force = true,
        base = {
            ["c7c62a23-1ddc-6d56-7858-3bb5f3fe5a98"] = true,
            ["Hum_FS_Base"] = true,
            ["HUM_FS_Base"] = true,
        },
    },
    {
        key = "GithyankiMale",
        genital = SPECIFIC_GENITALS.GithyankiMale,
        force = true,
        base = {
            ["e6fa4c4b-8f7d-52d0-78d1-81405baf735f"] = true,
            ["GTY_M_Base"] = true,
        },
    },
    {
        key = "GithyankiFemale",
        genital = SPECIFIC_GENITALS.GithyankiFemale,
        force = true,
        base = {
            ["23418296-f7fa-66e9-b986-466a12707c1a"] = true,
            ["GTY_F_Base"] = true,
        },
    },
}

local RACE_BODY_GENITALS = {
    TIEFLING = {
        [0] = { [0] = SPECIFIC_GENITALS.TieflingMale, [1] = SPECIFIC_GENITALS.TieflingMaleStrong },
        [1] = { [0] = SPECIFIC_GENITALS.TieflingFemale, [1] = SPECIFIC_GENITALS.TieflingFemaleStrong },
    },
    DWARF = {
        [0] = { [0] = SPECIFIC_GENITALS.DwarfMale },
        [1] = { [0] = SPECIFIC_GENITALS.DwarfFemale },
    },
    HUMAN = {
        [0] = { [0] = SPECIFIC_GENITALS.HumanMale, [1] = SPECIFIC_GENITALS.HumanMaleStrong },
        [1] = { [0] = SPECIFIC_GENITALS.HumanFemale, [1] = SPECIFIC_GENITALS.HumanFemaleStrong },
    },
    HALF_ELF = {
        [0] = { [0] = SPECIFIC_GENITALS.HalfElfMale, [1] = SPECIFIC_GENITALS.HalfElfMale },
        [1] = { [0] = SPECIFIC_GENITALS.HalfElfFemale, [1] = SPECIFIC_GENITALS.HalfElfFemale },
    },
    GNOME = {
        [0] = { [0] = SPECIFIC_GENITALS.GnomeMale },
        [1] = { [0] = SPECIFIC_GENITALS.GnomeFemale },
    },
    ELF = {
        [0] = { [0] = SPECIFIC_GENITALS.ElfMale, [1] = SPECIFIC_GENITALS.ElfMaleStrong },
        [1] = { [0] = SPECIFIC_GENITALS.ElfFemale, [1] = SPECIFIC_GENITALS.ElfFemaleStrong },
    },
    DRAGONBORN = {
        [0] = { [0] = SPECIFIC_GENITALS.DragonbornMale },
        [1] = { [0] = SPECIFIC_GENITALS.DragonbornFemale },
    },
    HALF_ORC = {
        [0] = { [0] = SPECIFIC_GENITALS.HalfOrcMale },
        [1] = { [0] = SPECIFIC_GENITALS.HalfOrcFemale },
    },
    HALFLING = {
        [0] = { [0] = SPECIFIC_GENITALS.HalflingMale },
        [1] = { [0] = SPECIFIC_GENITALS.HalflingFemale },
    },
    GITHYANKI = {
        [0] = { [0] = SPECIFIC_GENITALS.GithyankiMale },
        [1] = { [0] = SPECIFIC_GENITALS.GithyankiFemale },
    },
}


local PRIVATE_PARTS_CCAV_CACHE = nil

local function BuildPrivatePartsCache()
    if PRIVATE_PARTS_CCAV_CACHE then
        return PRIVATE_PARTS_CCAV_CACHE
    end

    local cache = { byAppearance = {}, byVisualResource = {} }
    local ok, all = pcall(function() return Ext.StaticData.GetAll("CharacterCreationAppearanceVisual") end)
    if ok and all then
        for _, id in pairs(all) do
            local okData, data = pcall(function() return Ext.StaticData.Get(id, "CharacterCreationAppearanceVisual") end)
            if okData and data and data.SlotName == "Private Parts" then
                cache.byAppearance[id] = { appearance = id, visual = data.VisualResource }
                if data.VisualResource and data.VisualResource ~= "" and not cache.byVisualResource[data.VisualResource] then
                    cache.byVisualResource[data.VisualResource] = { appearance = id, visual = data.VisualResource }
                end
            end
        end
    end

    PRIVATE_PARTS_CCAV_CACHE = cache
    return cache
end

-- A genital mesh: one of this mod's genital ids, a creation-screen "Private
-- Parts" option's visual, or one StripLook put into a look this session.
-- Recruit clones wear their genital inside their NPC's look (IMNSEP.StripLook),
-- so backups and restores must never take it for clothing.
local GENITAL_TOKEN_SET = nil
local placedGenitals = {}
local function IsGenitalVisual(vr)
    if not vr or vr == "" then
        return false
    end
    local key = tostring(vr)
    if placedGenitals[key] then
        return true
    end
    if not GENITAL_TOKEN_SET then
        GENITAL_TOKEN_SET = {}
        for _, id in pairs(SPECIFIC_GENITALS) do
            GENITAL_TOKEN_SET[tostring(id)] = true
        end
    end
    if GENITAL_TOKEN_SET[key] then
        return true
    end
    local okCache, cache = pcall(BuildPrivatePartsCache)
    return okCache and cache and cache.byVisualResource[key] ~= nil or false
end

-- The last 800 log lines also go to a file in the Script Extender folder,
-- written at most once a second: ImmersiveNudity_SE_Patch.log for this mod,
-- IMNSEP_HOST.LogFile for a host's copy (apcs_RestSystem: apcs_nudity.log; a
-- host that names none writes no file). So both can run side by side.
local LOG_FILE = HOST.LogFile
if not HOSTED then
    LOG_FILE = "ImmersiveNudity_SE_Patch.log"
end
local logFileLines, logFileDirty = {}, false
local function WriteLogFile()
    logFileDirty = false
    pcall(function() Ext.IO.SaveFile(LOG_FILE, table.concat(logFileLines, "\n") .. "\n") end)
end

local function Log(msg)
    local text = (HOST.LogPrefix or "[ImmersiveNudity_SE_Patch]") .. " " .. tostring(msg)
    Ext.Utils.Print(text)
    if LOG_FILE then
        logFileLines[#logFileLines + 1] = text
        if #logFileLines > 800 then
            table.remove(logFileLines, 1)
        end
        if not logFileDirty then
            logFileDirty = true
            local scheduled = pcall(function() Ext.Timer.WaitFor(1000, WriteLogFile) end)
            if not scheduled then
                WriteLogFile()
            end
        end
    end
end

-- ---------------------------------------------------------------------
-- Working alongside apcs_RestSystem (the user's other mod)
-- ---------------------------------------------------------------------
-- The Rest System turns recruited NPCs into real party members and keeps
-- their own look stripped the same way this mod strips a corpse: clothes
-- taken out of the shared look and given back as look items, genitals
-- added. It writes that again every session. With both mods loaded, its
-- converted recruits are left to it: this mod never strips, re-strips,
-- redraws or loot-strips them, never gives them look items, and never puts
-- their look's clothes back when a save loads. Everyone else is handled
-- here exactly as before.
-- The Rest System says which characters and looks are its own through
-- Mods["apcs_RestSystem_<uuid>"].ApcsRecruitLook (OwnsCharacter, OwnsVisual).
-- Without the Rest System, or with an older build of it that has no
-- ApcsRecruitLook, nothing here changes.
-- The other way round, the Rest System asks this mod which genitals fit a
-- recruit (IMNSEP.ResolveGenital, next to IMNSEP.OnItemDestroyed).
local REST_SYSTEM_UUID = "645184c2-5240-164d-408f-919df0888e6d"
local REST_SYSTEM_MOD_TABLES = { "apcs_RestSystem_645184c2-5240-164d-408f-919df0888e6d", "apcs_RestSystem" }
local RestSystem = { checked = false, present = false, api = nil, announced = false, logged = {} }

function RestSystem.findApi()
    -- Run by apcs_RestSystem itself (TWO HOMES, at the top): nothing to look for.
    if HOSTED then
        return nil
    end
    if RestSystem.api ~= nil then
        return RestSystem.api
    end
    if not RestSystem.checked then
        RestSystem.checked = true
        local ok, loaded = pcall(function() return Ext.Mod.IsModLoaded(REST_SYSTEM_UUID) end)
        RestSystem.present = ok and loaded == true
    end
    if not RestSystem.present then
        return nil
    end

    for _, name in ipairs(REST_SYSTEM_MOD_TABLES) do
        local api = nil
        pcall(function() api = Mods[name].ApcsRecruitLook end)
        if type(api) == "table" and (tonumber(api.ApiVersion) or 0) >= 1 then
            RestSystem.api = api
            Log(string.format("RestSystemFound api=%s -- its converted recruits are left to it", tostring(api.ApiVersion)))
            return api
        end
    end

    if not RestSystem.announced then
        RestSystem.announced = true
        Log("RestSystemFound api=none -- an older build; its recruits are handled here as before")
    end
    return nil
end

function RestSystem.ownsCharacter(char)
    if not char or char == "" then
        return false
    end
    local api = RestSystem.findApi()
    if not api or type(api.OwnsCharacter) ~= "function" then
        return false
    end
    local ok, owned = pcall(api.OwnsCharacter, char)
    return ok and owned == true
end

function RestSystem.ownsVisual(vrid)
    if not vrid or vrid == "" then
        return false
    end
    local api = RestSystem.findApi()
    if not api or type(api.OwnsVisual) ~= "function" then
        return false
    end
    local ok, owned = pcall(api.OwnsVisual, vrid)
    return ok and owned == true
end

-- True when this step is left to the Rest System for this character
-- (logged once per character and step).
function RestSystem.leaves(char, step)
    if not RestSystem.ownsCharacter(char) then
        return false
    end
    local key = tostring(char) .. "|" .. tostring(step)
    if not RestSystem.logged[key] then
        RestSystem.logged[key] = true
        Log(string.format("LeftToRestSystem char=%s step=%s", tostring(char), tostring(step)))
    end
    return true
end

local function SafeEntity(guid)
    if not guid or guid == "" then return nil end
    local ok, entity = pcall(function()
        return Ext.Entity.Get(guid)
    end)
    if ok then
        return entity
    end
    return nil
end

local function SafeEntityExists(guid)
    return SafeEntity(guid) ~= nil
end

local function IsCharacterGuid(guid)
    if not guid or guid == "" then
        return false
    end

    local ok, isCharacter = pcall(function()
        return Osi.IsCharacter(guid)
    end)
    return ok and isCharacter == 1
end

local function IsDeadCharacter(guid)
    if not IsCharacterGuid(guid) then
        return false
    end

    local ok, isDead = pcall(function()
        return Osi.IsDead(guid)
    end)
    return ok and isDead == 1
end

-- Children in BG3 are tracked in the built-in "DB_Children" Osiris database
-- (the same database the base game uses to keep child NPCs immortal by
-- default). Querying it for a specific character is the authoritative way
-- to tell whether that character is a child, independent of race/body type.
local function IsChildCharacter(char)
    if not char or char == "" then
        return false
    end

    local ok, rows = pcall(function()
        return Osi.DB_Children:Get(char)
    end)

    if ok and type(rows) == "table" and #rows > 0 then
        return true
    end

    return false
end

local function IsPlayerCharacter(char)
    if not char or char == "" then
        return false
    end

    local ok, isPlayer = pcall(function()
        return Osi.IsPlayer(char)
    end)
    return ok and isPlayer == 1
end

-- (ResolvePlayerForPrompt, which fell back to the host when nobody had looted
-- the corpse, is gone: see MaybeBeginStripPrompt.)

local function GetEquippedItemSafe(char, slot)
    local ok, item = pcall(function()
        return Osi.GetEquippedItem(char, slot)
    end)
    if ok and item and item ~= "" then
        return item
    end
    return nil
end

local function CaptureEquippedItems(char)
    local items = {}
    local seen = {}
    if not IsCharacterGuid(char) then
        return items
    end

    for _, slot in ipairs(EQUIP_SLOTS) do
        local item = GetEquippedItemSafe(char, slot)
        if item and not seen[item] then
            seen[item] = true
            items[#items + 1] = item
        end
    end

    return items
end

local function CaptureEquippedItemsBySlot(char)
    local items = {}
    if not IsCharacterGuid(char) then
        return items
    end

    for _, slot in ipairs(EQUIP_SLOTS) do
        items[slot] = GetEquippedItemSafe(char, slot)
    end

    return items
end

local function HasCharacterCreationAppearance(entity)
    return entity and entity.CharacterCreationAppearance ~= nil
end

local function EnsureCharacterCreationAppearance(entity)
    if not entity then return nil end
    if not entity.CharacterCreationAppearance then
        local ok = pcall(function()
            entity:CreateComponent("CharacterCreationAppearance")
        end)
        if not ok then
            return nil
        end
    end
    if entity.CharacterCreationAppearance and entity.CharacterCreationAppearance.Visuals == nil then
        entity.CharacterCreationAppearance.Visuals = {}
    end
    return entity.CharacterCreationAppearance
end

local function ReplicateVisuals(entity)
    if not entity then return end
    pcall(function() entity:Replicate("CharacterCreationAppearance") end)
    pcall(function() entity:Replicate("GameObjectVisual") end)
end

local function GetCharacterVisualResource(entity)
    if not entity or not entity.ServerCharacter or not entity.ServerCharacter.Template then
        return nil
    end

    local vrid = entity.ServerCharacter.Template.CharacterVisualResourceID
    if not vrid or vrid == "" then
        return nil
    end

    local ok, visual = pcall(function()
        return Ext.Resource.Get(vrid, "CharacterVisual")
    end)
    if not ok or not visual then
        return nil
    end

    return visual
end

local function GetCharacterVisualSlots(entity)
    local visual = GetCharacterVisualResource(entity)
    if not visual or not visual.VisualSet then
        return nil
    end

    return visual.VisualSet.Slots
end

local function GetVisualResourceId(entity)
    if not entity or not entity.ServerCharacter or not entity.ServerCharacter.Template then
        return nil
    end

    return entity.ServerCharacter.Template.CharacterVisualResourceID
end

local function CaptureVisualSlotBackup(slots)
    local entryBackup = {}
    for index, entry in pairs(slots) do
        if entry then
            entryBackup[tostring(index)] = {
                Slot = entry.Slot,
                VisualResource = entry.VisualResource or "",
            }
        end
    end

    return entryBackup
end

local function LoadVisualDiskBackups()
    if visualDiskBackups ~= nil then
        return visualDiskBackups
    end

    visualDiskBackups = { Version = 1, Resources = {} }

    local okLoad, content = pcall(function()
        return Ext.IO.LoadFile(VISUAL_BACKUP_FILE)
    end)
    if not okLoad or not content or content == "" then
        return visualDiskBackups
    end

    local okParse, parsed = pcall(function()
        return Ext.Json.Parse(content)
    end)
    if okParse and type(parsed) == "table" and type(parsed.Resources) == "table" then
        visualDiskBackups = parsed
    end

    if type(visualDiskBackups.Resources) ~= "table" then
        visualDiskBackups.Resources = {}
    end

    if type(visualDiskBackups.StrippedSlots) ~= "table" then
        visualDiskBackups.StrippedSlots = {}
    end

    if type(visualDiskBackups.WizardAskedCharacters) ~= "table" then
        visualDiskBackups.WizardAskedCharacters = {}
    end

    return visualDiskBackups
end

local function SaveVisualDiskBackups()
    local backups = LoadVisualDiskBackups()
    local okJson, json = pcall(function()
        return Ext.Json.Stringify(backups, { Beautify = true })
    end)
    if not okJson or not json then
        return false
    end

    pcall(function()
        Ext.IO.CreateDirectory(VISUAL_BACKUP_DIR)
    end)

    local okSave = pcall(function()
        Ext.IO.SaveFile(VISUAL_BACKUP_FILE, json)
    end)

    return okSave == true
end

-- Which baked visual slots are currently stripped on a given character,
-- persisted to the same disk file as the visual-resource backups so the
-- state survives save/reload and even a full game restart -- not just which
-- slots the interactive loot prompt resolved, but also any slot stripped
-- instantly by the Damage_Destruction reaction below. This is a MERGING
-- ledger (see MergeStrippedSlots): a slot destroyed mid-combat and a slot
-- later approved through the loot wizard both accumulate into the same
-- record, so a save/reload reapplies the full, correct picture rather than
-- whichever source touched it last.
--
-- PER SAVE (2026-11-26): this ledger and the "wizard asked" list below live in
-- the save (PersistentVars.IMNSEP_Strip), keyed by GUID. They used to be in
-- the disk file beside the look backups, which made them game-wide: a corpse
-- stripped in one save was skipped in every other save and new game (no look
-- items for those slots, no full-loot strip) and re-stripped there although
-- nobody touched it. The disk file keeps the look backups only. A save that
-- doesn't have this list yet takes, once, the disk entries of the corpses its
-- own look-item records know (looted in this save); everyone else starts
-- unstripped.
local function LedgerKey(char)
    if char == nil then
        return nil
    end
    local text = string.lower(tostring(char))
    return string.match(text, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$") or text
end

local function StripStore()
    if type(PersistentVars) ~= "table" then
        return nil
    end
    local st = PersistentVars.IMNSEP_Strip
    if type(st) ~= "table" then
        st = { Version = 1, StrippedSlots = {}, WizardAsked = {} }
        PersistentVars.IMNSEP_Strip = st
        local looked = type(PersistentVars.IMNSEP_Look) == "table" and PersistentVars.IMNSEP_Look.Corpses or nil
        local imported = 0
        if type(looked) == "table" and next(looked) ~= nil then
            local disk = LoadVisualDiskBackups()
            for key, slots in pairs(disk.StrippedSlots or {}) do
                local guid = LedgerKey(key)
                if looked[guid] and type(slots) == "table" then
                    st.StrippedSlots[guid] = st.StrippedSlots[guid] or {}
                    for slotName, on in pairs(slots) do
                        if on then st.StrippedSlots[guid][slotName] = true end
                    end
                    imported = imported + 1
                end
            end
            for key, asked in pairs(disk.WizardAskedCharacters or {}) do
                local guid = LedgerKey(key)
                if asked and looked[guid] then st.WizardAsked[guid] = true end
            end
        end
        Log(string.format("StripLedgerStartedForThisSave importedFromDisk=%s", tostring(imported)))
    end
    if type(st.StrippedSlots) ~= "table" then st.StrippedSlots = {} end
    if type(st.WizardAsked) ~= "table" then st.WizardAsked = {} end
    return st
end

local function GetStrippedSlots(char)
    local st = StripStore()
    if not st then
        return nil
    end
    return st.StrippedSlots[LedgerKey(char)]
end

local function MergeStrippedSlots(char, slots)
    local st = StripStore()
    if not st then
        return
    end

    local key = LedgerKey(char)
    local existing = st.StrippedSlots[key]
    if type(existing) ~= "table" then
        existing = {}
    end

    if type(slots) == "table" then
        for slotName, approved in pairs(slots) do
            if approved then
                existing[slotName] = true
            end
        end
    end

    st.StrippedSlots[key] = existing
end

local function ClearStrippedSlots(char)
    local st = StripStore()
    if st then
        st.StrippedSlots[LedgerKey(char)] = nil
    end
end

-- Separate from the ledger above: whether this character has already been
-- walked through the interactive "loot everything?" prompt chain, so it's
-- never asked twice. Deliberately independent of GetStrippedSlots/
-- MergeStrippedSlots -- a character whose gloves were destroyed mid-combat
-- has a stripped-slots entry but should still get the full prompt once
-- they're later looted, since that entry doesn't mean the wizard ran.
-- (Per save too, in PersistentVars.IMNSEP_Strip.WizardAsked: see above.)
local function IsWizardAsked(char)
    local st = StripStore()
    return st ~= nil and st.WizardAsked[LedgerKey(char)] == true
end

local function MarkWizardAsked(char)
    local st = StripStore()
    if st then
        st.WizardAsked[LedgerKey(char)] = true
    end
end

local function ClearWizardAsked(char)
    local st = StripStore()
    if st then
        st.WizardAsked[LedgerKey(char)] = nil
    end
end

local function PersistVisualBackup(vrid, entries)
    if not vrid or vrid == "" or type(entries) ~= "table" then
        return false
    end

    local backups = LoadVisualDiskBackups()
    local savedAt = 0
    pcall(function()
        savedAt = Ext.Utils.MonotonicTime()
    end)

    backups.Resources[tostring(vrid)] = {
        SavedAt = savedAt,
        Entries = entries,
    }

    visualSessionBackups[vrid] = { entries = entries }
    return SaveVisualDiskBackups()
end

-- Whether a backup saved earlier still describes this look: every piece the
-- look has right now is in it, in the same slot. Pieces the backup has and
-- the look doesn't are the stripped ones.
local function DiskBackupFitsLook(slots, entries)
    if type(entries) ~= "table" then
        return false
    end
    local fits = true
    local ok = pcall(function()
        for index, entry in pairs(slots) do
            local vr = entry and entry.VisualResource or ""
            -- A genital a recruit clone's look wears (StripLook) isn't clothing.
            if vr ~= nil and vr ~= "" and not IsGenitalVisual(vr) then
                local saved = entries[tostring(index)]
                if not saved or saved.VisualResource ~= vr then
                    fits = false
                    break
                end
            end
        end
    end)
    return ok and fits
end

local function EnsureVisualBackup(entity)
    local vrid = GetVisualResourceId(entity)
    if not vrid or vrid == "" then
        return nil
    end

    if visualSessionBackups[vrid] and visualSessionBackups[vrid].entries then
        return vrid
    end

    local slots = GetCharacterVisualSlots(entity)
    if not slots then
        return vrid
    end

    -- A backup saved earlier is kept while it still fits this look: the look
    -- may already be stripped right now (by an earlier strip in this game
    -- session, or by apcs_RestSystem for a recruit who shares it), and
    -- backing that up instead would lose its clothes for good.
    local saved = LoadVisualDiskBackups().Resources[tostring(vrid)]
    if saved and DiskBackupFitsLook(slots, saved.Entries) then
        visualSessionBackups[vrid] = { entries = saved.Entries, showEquipment = saved.ShowEquipmentVisuals }
        return vrid
    end

    local entryBackup = CaptureVisualSlotBackup(slots)
    PersistVisualBackup(vrid, entryBackup)
    return vrid
end

-- EnsureVisualBackup for a look by its id, when no character is at hand (a
-- recruit clone's look at session load, before anyone is in the level).
local function EnsureVisualBackupFor(vrid, visual)
    if not vrid or vrid == "" or not visual or not visual.VisualSet or not visual.VisualSet.Slots then
        return nil
    end

    if visualSessionBackups[vrid] and visualSessionBackups[vrid].entries then
        return vrid
    end

    local slots = visual.VisualSet.Slots
    local saved = LoadVisualDiskBackups().Resources[tostring(vrid)]
    if saved and DiskBackupFitsLook(slots, saved.Entries) then
        visualSessionBackups[vrid] = { entries = saved.Entries, showEquipment = saved.ShowEquipmentVisuals }
        return vrid
    end

    PersistVisualBackup(vrid, CaptureVisualSlotBackup(slots))
    return vrid
end

-- A look's ShowEquipmentVisuals as it was before StripLook turned it on, kept
-- beside that look's backup (session and disk). Only looks StripLook changed
-- ever have it, so backups written before 2026-11-23 restore exactly as before.
local function RememberShowEquipment(vrid, original)
    if not vrid or vrid == "" then
        return
    end
    visualSessionBackups[vrid] = visualSessionBackups[vrid] or {}
    if visualSessionBackups[vrid].showEquipment == nil then
        visualSessionBackups[vrid].showEquipment = original
    end
    local record = LoadVisualDiskBackups().Resources[tostring(vrid)]
    if type(record) == "table" and record.ShowEquipmentVisuals == nil then
        record.ShowEquipmentVisuals = original
        SaveVisualDiskBackups()
    end
end

local function RestoreShowEquipmentFromBackup(visual, saved)
    if saved == nil or not visual or not visual.VisualSet then
        return false
    end
    local changed = false
    pcall(function()
        if visual.VisualSet.ShowEquipmentVisuals ~= saved then
            visual.VisualSet.ShowEquipmentVisuals = saved
            changed = true
        end
    end)
    return changed
end

local function RestoreVisualSlotsFromBackup(visual, entries)
    if not visual or not visual.VisualSet or not visual.VisualSet.Slots or type(entries) ~= "table" then
        return false
    end

    local shouldRestore = false
    for index, saved in pairs(entries) do
        local entry = visual.VisualSet.Slots[tonumber(index) or index]
        if entry and saved and BODY_VISUAL_SLOTS[saved.Slot] and saved.VisualResource and saved.VisualResource ~= "" then
            -- Stripped, or holding the genital a recruit clone's look wears there.
            if entry.VisualResource == nil or entry.VisualResource == ""
                or (entry.VisualResource ~= saved.VisualResource and IsGenitalVisual(entry.VisualResource)) then
                shouldRestore = true
                break
            end
        end
    end

    if not shouldRestore then
        return false
    end

    for index, saved in pairs(entries) do
        local entry = visual.VisualSet.Slots[tonumber(index) or index]
        if entry and saved and BODY_VISUAL_SLOTS[saved.Slot] then
            entry.VisualResource = saved.VisualResource or ""
        end
    end

    return true
end

-- Both restores leave alone a look apcs_RestSystem keeps stripped for one of
-- its recruits (RestSystem.ownsVisual): putting its clothes back would only
-- make the Rest System strip it again. Each returns restored, left alone.
local function RestoreAllVisualBackups()
    if not visualSessionBackups then
        return 0, 0
    end

    local restored, leftAlone = 0, 0
    for vrid, visualBackup in pairs(visualSessionBackups) do
        local entries = visualBackup and visualBackup.entries or nil
        if entries and RestSystem.ownsVisual(vrid) then
            leftAlone = leftAlone + 1
        elseif entries then
            local ok, visual = pcall(function()
                return Ext.Resource.Get(vrid, "CharacterVisual")
            end)
            local slotsBack = ok and RestoreVisualSlotsFromBackup(visual, entries)
            local flagBack = ok and RestoreShowEquipmentFromBackup(visual, visualBackup.showEquipment)
            if slotsBack or flagBack then
                restored = restored + 1
            end
        end
    end

    visualSessionBackups = {}
    return restored, leftAlone
end

local function RestoreDiskVisualBackups()
    local backups = LoadVisualDiskBackups()
    local resources = backups and backups.Resources or nil
    if type(resources) ~= "table" then
        return 0, 0
    end

    local restored, leftAlone = 0, 0
    for vrid, backup in pairs(resources) do
        local entries = backup and backup.Entries or nil
        if type(entries) == "table" and RestSystem.ownsVisual(vrid) then
            leftAlone = leftAlone + 1
        elseif type(entries) == "table" then
            local ok, visual = pcall(function()
                return Ext.Resource.Get(vrid, "CharacterVisual")
            end)
            local slotsBack = ok and RestoreVisualSlotsFromBackup(visual, entries)
            local flagBack = ok and RestoreShowEquipmentFromBackup(visual, backup.ShowEquipmentVisuals)
            if slotsBack or flagBack then
                restored = restored + 1
            end
        end
    end

    return restored, leftAlone
end

local function HasStrippedStatus(char)
    local ok, has = pcall(function()
        return Osi.HasActiveStatus(char, STRIPPED_STATUS)
    end)
    return ok and has == 1
end

local function ApplyStrippedStatus(char)
    local ok = pcall(function()
        Osi.ApplyStatus(char, STRIPPED_STATUS, -1.0, 1, char)
    end)
    return ok and HasStrippedStatus(char)
end

local function RemoveStrippedStatus(char)
    pcall(function()
        Osi.RemoveStatus(char, STRIPPED_STATUS, char)
    end)
end

local function GetEntityGuid(entity)
    local guid = nil
    pcall(function()
        guid = entity.ServerCharacter.Character.Uuid.EntityUuid
    end)
    if not guid then
        pcall(function()
            guid = entity.Uuid.EntityUuid
        end)
    end
    if guid and guid ~= "" then
        return tostring(guid)
    end
    return nil
end

local function GetAllServerCharacters()
    local out = {}
    local ok, entities = pcall(function()
        return Ext.Entity.GetAllEntitiesWithComponent("ServerCharacter")
    end)
    if not ok or not entities then
        return out
    end

    for _, entity in pairs(entities) do
        local guid = GetEntityGuid(entity)
        if guid and guid ~= "" then
            out[#out + 1] = guid
        end
    end

    return out
end

local function EnsureDeathSnapshot(char)
    if deathSnapshots[char] then
        return deathSnapshots[char]
    end

    deathSnapshots[char] = {
        equipped = CaptureEquippedItems(char),
        breast = GetEquippedItemSafe(char, "Breast"),
    }
    return deathSnapshots[char]
end

local function TrackDeadCharacterIfNeeded(char, reason)
    if not IsDeadCharacter(char) then
        return false
    end

    if not deadCharacters[char] then
        Log(string.format("DeadCharacterTracked char=%s reason=%s", tostring(char), tostring(reason)))
    end

    deadCharacters[char] = true
    EnsureDeathSnapshot(char)
    return true
end

local function TrackLoadedDeadCharacters()
    for _, char in ipairs(GetAllServerCharacters()) do
        TrackDeadCharacterIfNeeded(char, "session_loaded")
    end
end

-- apcs_RestSystem's recruits are skipped: the Rest System redraws its own
-- recruits only when it's safe (alive, nobody in turn-based mode or combat).
local function RefreshLoadedCharacterVisuals(reason)
    local refreshed, leftAlone = 0, 0
    for _, char in ipairs(GetAllServerCharacters()) do
        local entity = SafeEntity(char)
        if entity and RestSystem.ownsCharacter(char) then
            leftAlone = leftAlone + 1
        elseif entity then
            ReplicateVisuals(entity)
            pcall(function() Osi.RefreshAppearance(char) end)
            refreshed = refreshed + 1
        end
    end

    Log(string.format("LoadedCharacterVisualsRefreshed trigger=%s count=%s leftToRestSystem=%s",
        tostring(reason), tostring(refreshed), tostring(leftAlone)))
end

local function RestoreSessionTemplateMutations(reason, refreshLoaded)
    local restoredSession, leftSession = RestoreAllVisualBackups()
    local restoredDisk, leftDisk = RestoreDiskVisualBackups()
    local restoredVisualResources = restoredSession + restoredDisk
    if leftSession + leftDisk > 0 then
        Log(string.format(
            "SessionTemplateRestoreLeftToRestSystem trigger=%s looks=%s",
            tostring(reason),
            tostring(leftSession + leftDisk)
        ))
    end
    if restoredVisualResources <= 0 then
        return 0
    end

    Log(string.format(
        "SessionTemplateMutationsRestored trigger=%s count=%s",
        tostring(reason),
        tostring(restoredVisualResources)
    ))

    if refreshLoaded == true then
        RefreshLoadedCharacterVisuals(tostring(reason) .. "_refresh")
        Ext.Timer.WaitFor(250, function()
            RefreshLoadedCharacterVisuals(tostring(reason) .. "_refresh_delayed")
        end)
    end

    return restoredVisualResources
end


local function FindValueDeep(node, targetKey)
    if type(node) ~= "table" then
        return nil
    end
    if node[targetKey] ~= nil then
        return node[targetKey]
    end
    for _, value in pairs(node) do
        if type(value) == "table" then
            local found = FindValueDeep(value, targetKey)
            if found ~= nil then
                return found
            end
        end
    end
    return nil
end

local function GetCharacterVisualTemplateData(entity)
    local visual = GetCharacterVisualResource(entity)
    if not visual then return nil end

    local okDump, dumped = pcall(function()
        return Ext.DumpExport(visual)
    end)
    if not okDump or not dumped or dumped == "" then
        return nil
    end

    local okParse, parsed = pcall(function()
        return Ext.Json.Parse(dumped)
    end)
    if not okParse or type(parsed) ~= "table" then
        return nil
    end

    local baseVisual = FindValueDeep(parsed, "BaseVisual")
    local bodySetVisual = FindValueDeep(parsed, "BodySetVisual")
    local name = FindValueDeep(parsed, "Name")
    local id = FindValueDeep(parsed, "ID")

    return {
        BaseVisual = baseVisual,
        BodySetVisual = bodySetVisual,
        Name = name,
        ID = id,
    }
end

local function MatchesVisualToken(token, matchTable)
    if not token or token == "" or not matchTable then
        return false
    end
    return matchTable[tostring(token)] == true
end

local function GetCurrentGenital(entity)
    if not entity or not entity.CharacterCreationAppearance or not entity.CharacterCreationAppearance.Visuals then
        return nil
    end

    for _, visualId in pairs(entity.CharacterCreationAppearance.Visuals) do
        local ok, data = pcall(function()
            return Ext.StaticData.Get(visualId, "CharacterCreationAppearanceVisual")
        end)
        if ok and data and data.SlotName == "Private Parts" then
            return visualId
        end
    end

    return nil
end

local function ResolveGenitalToken(token)
    if not token or token == "" then
        return nil, nil
    end

    local cache = BuildPrivatePartsCache()
    local byAppearance = cache.byAppearance[tostring(token)]
    if byAppearance then
        return byAppearance.appearance, "appearance_uuid"
    end

    local byVisual = cache.byVisualResource[tostring(token)]
    if byVisual then
        return byVisual.appearance, "visual_resource_uuid"
    end

    return nil, nil
end

local function RemoveCurrentPrivatePartsVisuals(entity)
    if not entity or not entity.CharacterCreationAppearance or not entity.CharacterCreationAppearance.Visuals then
        return
    end

    local kept = {}
    for _, visualId in pairs(entity.CharacterCreationAppearance.Visuals) do
        local ok, data = pcall(function()
            return Ext.StaticData.Get(visualId, "CharacterCreationAppearanceVisual")
        end)
        if not (ok and data and data.SlotName == "Private Parts") then
            kept[#kept + 1] = visualId
        end
    end
    entity.CharacterCreationAppearance.Visuals = kept
end

local function GetBodyInfo(char, entity)
    entity = entity or SafeEntity(char)
    local bt = nil
    local bs = 0

    if entity and entity.BodyType and entity.BodyType.BodyType ~= nil then
        bt = entity.BodyType.BodyType
    end

    if entity and entity.CharacterCreationStats and entity.CharacterCreationStats.BodyShape ~= nil then
        bs = entity.CharacterCreationStats.BodyShape
    end

    return bt, bs
end

local function HasRaceTag(char, tag)
    local ok, res = pcall(function()
        return Osi.IsTagged(char, tag)
    end)
    return ok and res == 1
end

local function GetRaceKey(char)
    if HasRaceTag(char, RACE_TAGS.TIEFLING) then return "TIEFLING" end
    if HasRaceTag(char, RACE_TAGS.DWARF) then return "DWARF" end
    if HasRaceTag(char, RACE_TAGS.GITHYANKI) then return "GITHYANKI" end
    if HasRaceTag(char, RACE_TAGS.GNOME) then return "GNOME" end
    if HasRaceTag(char, RACE_TAGS.HALFLING) then return "HALFLING" end
    if HasRaceTag(char, RACE_TAGS.DRAGONBORN) then return "DRAGONBORN" end
    if HasRaceTag(char, RACE_TAGS.HALF_ORC) then return "HALF_ORC" end
    if HasRaceTag(char, RACE_TAGS.DROW) then return "ELF" end
    if HasRaceTag(char, RACE_TAGS.HALF_ELF) then return "HALF_ELF" end
    if HasRaceTag(char, RACE_TAGS.ELF) then return "ELF" end
    if HasRaceTag(char, RACE_TAGS.HUMAN) then return "HUMAN" end
    return nil
end

-- Whether a creature is the kind that wears clothes at all: one of the
-- playable races, or anything carrying the game's own HUMANOID type tag
-- (7fbed0d4-..., "Type Tag for humanoid-type monsters", from the tag data).
-- Imps and similar are FIEND-type, so they stay excluded. Wider than
-- GetRaceKey alone on purpose: a race-tag-only gate may have been why
-- looted corpses stopped being stripped, since not every clothed NPC is
-- guaranteed to carry a playable-race tag.
local HUMANOID_TYPE_TAG = "7fbed0d4-cabc-4a9d-804e-12ca6088a0a8"

local function IsStrippableCreature(char)
    if not char then
        return false
    end
    return GetRaceKey(char) ~= nil or HasRaceTag(char, HUMANOID_TYPE_TAG)
end

local function AddClassCandidate(candidates, value)
    if value == nil then
        return
    end

    local candidate = tostring(value)
    if candidate and candidate ~= "" and candidate ~= "nil" then
        candidates[#candidates + 1] = candidate
    end
end

local function ContainsClassToken(text, token)
    return string.find(text, "%f[%a]" .. token .. "%f[^%a]") ~= nil
end

local function NormalizeClassKey(value)
    if value == nil then
        return nil
    end

    local text = string.upper(tostring(value))
    for alias, classKey in pairs(CLASS_ALIASES) do
        if ContainsClassToken(text, alias) then
            return classKey
        end
    end

    for _, classKey in ipairs(CLASS_KEY_LOOKUP_ORDER) do
        if ContainsClassToken(text, classKey) then
            return classKey
        end
    end

    return nil
end

local function CollectClassCandidatesDeep(node, candidates, depth)
    if type(node) ~= "table" or depth > 5 then
        return
    end

    for key, value in pairs(node) do
        local keyText = string.upper(tostring(key))
        if string.find(keyText, "CLASS", 1, true) and type(value) ~= "table" then
            AddClassCandidate(candidates, value)
        elseif type(value) == "table" then
            CollectClassCandidatesDeep(value, candidates, depth + 1)
        end
    end
end

local function AddClassCandidatesFromDump(candidates, value)
    if value == nil then
        return
    end

    local okDump, dumped = pcall(function()
        return Ext.DumpExport(value)
    end)
    if not okDump or not dumped or dumped == "" then
        return
    end

    AddClassCandidate(candidates, dumped)

    local okParse, parsed = pcall(function()
        return Ext.Json.Parse(dumped)
    end)
    if okParse and type(parsed) == "table" then
        CollectClassCandidatesDeep(parsed, candidates, 0)
    end
end

local function ResolveClassCandidate(candidate)
    local classKey = NormalizeClassKey(candidate)
    if classKey then
        return classKey
    end

    local candidateText = tostring(candidate)
    if string.len(candidateText) > 64 then
        return nil
    end

    local okStatic, classData = pcall(function()
        return Ext.StaticData.Get(candidateText, "ClassDescription")
    end)
    if okStatic and classData then
        local okDump, dumped = pcall(function()
            return Ext.DumpExport(classData)
        end)
        if okDump and dumped then
            return NormalizeClassKey(dumped)
        end
    end

    return nil
end

local function GetCharacterClassKey(char, entity)
    entity = entity or SafeEntity(char)
    if not entity then
        return nil
    end

    local candidates = {}

    pcall(function() AddClassCandidate(candidates, entity.CharacterCreationStats.Class) end)
    pcall(function() AddClassCandidate(candidates, entity.CharacterCreationStats.ClassUUID) end)
    pcall(function() AddClassCandidate(candidates, entity.CharacterCreationStats.SubClass) end)
    pcall(function() AddClassCandidate(candidates, entity.Stats.StatsId) end)
    pcall(function() AddClassCandidate(candidates, entity.Stats.Name) end)
    pcall(function() AddClassCandidate(candidates, entity.ServerCharacter.Template.Name) end)
    pcall(function() AddClassCandidate(candidates, entity.ServerCharacter.Template.Stats) end)

    pcall(function() AddClassCandidatesFromDump(candidates, entity.Classes) end)
    pcall(function() AddClassCandidatesFromDump(candidates, entity.ProgressionMeta) end)
    pcall(function() AddClassCandidatesFromDump(candidates, entity.CharacterCreationStats) end)
    pcall(function() AddClassCandidatesFromDump(candidates, entity.Stats) end)

    for _, candidate in ipairs(candidates) do
        local classKey = ResolveClassCandidate(candidate)
        if classKey then
            return classKey
        end
    end

    Log(string.format("StarterEquipmentClassNotFound char=%s candidateCount=%s", tostring(char), tostring(#candidates)))
    return nil
end

local function GetTemplateString(entity, field)
    local value = nil
    pcall(function()
        if entity and entity.ServerCharacter and entity.ServerCharacter.Template then
            value = entity.ServerCharacter.Template[field]
        end
    end)

    if value ~= nil and tostring(value) ~= "" and tostring(value) ~= "nil" then
        return tostring(value)
    end

    local okDump, dumped = pcall(function()
        return Ext.DumpExport(entity.ServerCharacter.Template)
    end)
    if not okDump or not dumped or dumped == "" then
        return nil
    end

    local okParse, parsed = pcall(function()
        return Ext.Json.Parse(dumped)
    end)
    if not okParse or type(parsed) ~= "table" then
        return nil
    end

    local found = FindValueDeep(parsed, field)
    if found ~= nil and tostring(found) ~= "" and tostring(found) ~= "nil" then
        return tostring(found)
    end

    return nil
end

local function GetGithyankiIdentityText(char, entity)
    entity = entity or SafeEntity(char)
    local candidates = {}

    AddClassCandidate(candidates, char)
    AddClassCandidate(candidates, GetTemplateString(entity, "Equipment"))
    AddClassCandidate(candidates, GetTemplateString(entity, "Stats"))
    AddClassCandidate(candidates, GetTemplateString(entity, "Name"))
    AddClassCandidate(candidates, GetTemplateString(entity, "TemplateName"))
    AddClassCandidate(candidates, GetTemplateString(entity, "Icon"))
    AddClassCandidate(candidates, GetTemplateString(entity, "AnubisConfigName"))
    pcall(function() AddClassCandidate(candidates, entity.Stats.StatsId) end)
    pcall(function() AddClassCandidate(candidates, entity.Stats.Name) end)

    return string.upper(table.concat(candidates, " "))
end

local function IdentityContainsAny(identityText, tokens)
    for _, token in ipairs(tokens) do
        if string.find(identityText, string.upper(token), 1, true) then
            return true
        end
    end
    return false
end

local function GetGithyankiEquipmentSet(char, entity)
    local equipment = GetTemplateString(entity, "Equipment")
    if equipment and GITHYANKI_EQUIPMENT_BY_SET[equipment] then
        return equipment, GITHYANKI_EQUIPMENT_BY_SET[equipment], "template_equipment"
    end

    local identityText = GetGithyankiIdentityText(char, entity)
    if IdentityContainsAny(identityText, { "RAIDER", "GITHRAIDER", "GITHYANKI_RAIDER" }) then
        return "GITHYANKI_RAIDER_DEFAULT", GITHYANKI_RAIDER_EQUIPMENT, "identity_raider"
    end
    if IdentityContainsAny(identityText, { "TEENAGER", "STUDENT", "YOUTH", "GITHBOY", "PORTRAITKID", "EQP_GITH_STUDENT" }) then
        return "GITHYANKI_YOUTH_DEFAULT", GITHYANKI_YOUTH_EQUIPMENT, "identity_youth"
    end
    if IdentityContainsAny(identityText, { "ARDENT", "INTELLIGENCEOFFICER", "EQP_GITH_ARDENT_AMBUSH" }) then
        return "GITHYANKI_ARDENT_DEFAULT", GITHYANKI_ARDENT_EQUIPMENT, "identity_ardent"
    end
    if IdentityContainsAny(identityText, { "DOCTOR", "GHUSTIL", "CRE_DOCTOR" }) then
        return "GITHYANKI_DOCTOR_DEFAULT", GITHYANKI_DOCTOR_EQUIPMENT, "identity_doctor"
    end
    if IdentityContainsAny(identityText, { "GISH", "INFIRMARYAMBUSHGUARD", "EQP_LONGSWORD_HALFPLATE_GITH" }) then
        return "GITHYANKI_GISH_DEFAULT", GITHYANKI_DEFAULT_EQUIPMENT, "identity_gish"
    end
    if IdentityContainsAny(identityText, { "CAPTAIN", "WARRIOR", "TENANT", "EQP_GITH_CAPTAIN" }) then
        return "GITHYANKI_CAPTAIN_DEFAULT", GITHYANKI_DEFAULT_EQUIPMENT, "identity_captain"
    end

    return "GITHYANKI_DEFAULT", GITHYANKI_DEFAULT_EQUIPMENT, "identity_default"
end

local function ResolveItemRootTemplate(statsNames)
    if type(statsNames) ~= "table" then
        statsNames = { statsNames }
    end

    for _, statName in ipairs(statsNames) do
        if statName and statName ~= "" then
            local okStats, stats = pcall(function()
                return Ext.Stats.Get(statName)
            end)
            if okStats and stats then
                local rootTemplate = nil
                pcall(function()
                    rootTemplate = stats.RootTemplate
                end)
                rootTemplate = rootTemplate and tostring(rootTemplate) or nil
                if rootTemplate and rootTemplate ~= "" and rootTemplate ~= "nil" then
                    return rootTemplate, statName
                end
            end
        end
    end

    return nil, nil
end

-- Resolves whichever generic placeholder item a baked slot should become,
-- trying a direct-template GUID first (GENERIC_SLOT_DIRECT_TEMPLATES) and
-- falling back to the stat-name lookup (GENERIC_SLOT_FALLBACK_ITEMS) used
-- everywhere else. Returns rootTemplate, statName (nil for a direct
-- template), isDirectTemplate.
local function ResolveGenericItemForSlot(slotName)
    local direct = GENERIC_SLOT_DIRECT_TEMPLATES[slotName]
    if direct and direct ~= "" then
        return direct, nil, true
    end

    local candidates = GENERIC_SLOT_FALLBACK_ITEMS[slotName]
    if not candidates then
        return nil, nil, false
    end

    local rootTemplate, statName = ResolveItemRootTemplate(candidates)
    return rootTemplate, statName, false
end

local function SpawnItemNearCharacter(char, rootTemplate, spawnIndex)
    local okPosition, x, y, z = pcall(function()
        return Osi.GetPosition(char)
    end)
    if not okPosition or not x or not y or not z then
        return false, nil
    end

    x = tonumber(x)
    y = tonumber(y)
    z = tonumber(z)
    if not x or not y or not z then
        return false, nil
    end

    local offset = 0.35 + ((spawnIndex or 1) - 1) * 0.35
    local okSpawn, spawnedItem = pcall(function()
        return Osi.CreateAt(rootTemplate, x + offset, y, z + offset, 0, 0, "")
    end)

    return okSpawn, spawnedItem
end

-- ---------------------------------------------------------------------
-- Visual-matching reconstructed items
-- ---------------------------------------------------------------------
-- A baked CharacterVisual slot resource (e.g. "HUM_MS_ARM_Druid_B_Bracers")
-- is an ordinary armor visual -- the same resources item root templates
-- list under Equipment.Visuals (per race/body). So instead of handing out a
-- generic placeholder, find an item template that lists the corpse's baked
-- visual, and grant THAT template: it then looks right when worn. Only
-- mundane templates qualify (no boosts/passives/statuses, common rarity),
-- and a Body item additionally has its armor stats overwritten with a plain
-- robe's, so nothing gained here is better than the generic item.
-- UNTESTED in game: Equipment.Visuals as a readable field, and the
-- component copy below (modelled on Armory's Transmogger), are both
-- assumptions -- every step is pcall-wrapped, logged, and falls back to the
-- old generic item.
local equipmentVisualIndex = nil

-- Filled in further down ("Look items"); declared here because the index below
-- leaves this mod's own look templates out.
local LookItems = { pending = {}, wornIndex = nil }

local function IsMundaneArmorStat(statName)
    if not statName or statName == "" then
        return false
    end
    local okStat, stat = pcall(function() return Ext.Stats.Get(statName) end)
    if not okStat or not stat then
        return false
    end

    local function fieldEmpty(field)
        local okField, value = pcall(function() return stat[field] end)
        if not okField or value == nil then
            return true
        end
        if type(value) == "table" then
            return next(value) == nil
        end
        return tostring(value) == ""
    end

    local okRarity, rarity = pcall(function() return stat.Rarity end)
    rarity = okRarity and rarity ~= nil and tostring(rarity) or ""
    if rarity ~= "" and rarity ~= "Common" then
        return false
    end

    return fieldEmpty("Boosts") and fieldEmpty("PassivesOnEquip") and fieldEmpty("StatusOnEquip")
        and fieldEmpty("DefaultBoosts")
end

local function GetEquipmentVisualIndex()
    if equipmentVisualIndex then
        return equipmentVisualIndex
    end

    local index = {}
    local templateCount, visualCount = 0, 0
    local okBuild, errBuild = pcall(function()
        local lookTemplates = LookItems.ownIds()
        for key, template in pairs(Ext.Template.GetAllRootTemplates()) do
            pcall(function()
                local equipment = template.Equipment
                local visuals = equipment and equipment.Visuals or nil
                if not visuals then
                    return
                end
                local templateId = tostring(template.Id or key)
                if lookTemplates[templateId] then
                    return
                end
                local statName = template.Stats and tostring(template.Stats) or nil
                local counted = false
                for _, list in pairs(visuals) do
                    for _, visual in pairs(list) do
                        local visualKey = tostring(visual)
                        local bucket = index[visualKey]
                        if not bucket then
                            bucket = {}
                            index[visualKey] = bucket
                            visualCount = visualCount + 1
                        end
                        if not bucket[templateId] then
                            bucket[templateId] = statName or ""
                        end
                        counted = true
                    end
                end
                if counted then
                    templateCount = templateCount + 1
                end
            end)
        end
    end)

    Log(string.format(
        "EquipmentVisualIndexBuilt ok=%s templatesWithVisuals=%s distinctVisuals=%s err=%s",
        tostring(okBuild), tostring(templateCount), tostring(visualCount), tostring(errBuild)
    ))

    equipmentVisualIndex = index
    return index
end

-- Returns templateId, statName for a mundane item template that displays
-- bakedVisualResource, or nil if none qualifies.
local function ResolveVisualMatchTemplate(slotName, bakedVisualResource)
    if type(bakedVisualResource) ~= "string" or bakedVisualResource == "" then
        return nil, nil
    end

    local bucket = GetEquipmentVisualIndex()[bakedVisualResource]
    if not bucket then
        Log(string.format("VisualMatchNone slot=%s visual=%s reason=no_template_lists_visual",
            tostring(slotName), tostring(bakedVisualResource)))
        return nil, nil
    end

    local total = 0
    for templateId, statName in pairs(bucket) do
        total = total + 1
        if IsMundaneArmorStat(statName) then
            Log(string.format("VisualMatchFound slot=%s visual=%s template=%s stat=%s",
                tostring(slotName), tostring(bakedVisualResource), tostring(templateId), tostring(statName)))
            return templateId, statName
        end
    end

    Log(string.format("VisualMatchNone slot=%s visual=%s reason=only_non_mundane candidates=%s",
        tostring(slotName), tostring(bakedVisualResource), tostring(total)))
    return nil, nil
end

-- Overwrites a spawned Body item's armor stats with a plain robe's, so a
-- corpse that merely LOOKED like it wore chain mail doesn't hand over chain
-- mail AC. Spawns a throwaway robe as the stat donor, copies its stat
-- components across (Armory's Transmogger technique, reduced to the
-- stat-bearing components), then deletes the donor.
local function NeutralizeBodyItemStats(itemGuid, onDone)
    local donorTemplate = ResolveItemRootTemplate(GENERIC_SLOT_FALLBACK_ITEMS.Body)
    if not donorTemplate then
        if onDone then onDone(false) end
        return
    end

    local okDonor, donorGuid = pcall(function()
        return Osi.CreateAt(donorTemplate, 0, 0, 0, 0, 0, "")
    end)
    if not okDonor or not donorGuid then
        if onDone then onDone(false) end
        return
    end

    Ext.Timer.WaitFor(250, function()
        local copied = {}
        local okCopy, errCopy = pcall(function()
            local item = Ext.Entity.Get(itemGuid)
            local donor = Ext.Entity.Get(donorGuid)
            if not item or not donor then
                error("entity_missing")
            end

            for _, name in ipairs({ "Armor", "Data", "Value" }) do
                local okOne = pcall(function()
                    if donor[name] then
                        local component = item[name] or item:CreateComponent(name)
                        Ext.Types.Unserialize(component, Ext.Types.Serialize(donor[name]))
                        if name == "Value" then
                            item.Value.Unique = false
                        end
                        item:Replicate(name)
                    end
                end)
                copied[#copied + 1] = name .. "=" .. tostring(okOne)
            end

            local okStats = pcall(function()
                item.ServerItem.Stats = donor.ServerItem.Stats
            end)
            copied[#copied + 1] = "ServerItem.Stats=" .. tostring(okStats)
        end)

        pcall(function() Osi.RequestDelete(donorGuid) end)
        Log(string.format("BodyItemStatsNeutralized item=%s ok=%s components=%s err=%s",
            tostring(itemGuid), tostring(okCopy), table.concat(copied, ","), tostring(errCopy)))
        if onDone then onDone(okCopy) end
    end)
end

-- Reconstructs a baked-on/fake clothing slot as a real item and drops it
-- directly into the looter's inventory (rather than on the ground), via the
-- same generic fallback catalogue used for starter equipment. This is the
-- "phase 1" version: it always uses the curated generic item for the slot,
-- it does not attempt to visually match the corpse's specific outfit. Returns
-- true/false plus the stat name and item GUID actually granted, for logging.
local function ReconstructSlotItem(slotName, looter, bakedVisualResource)
    -- Preferred path: an item that actually shows the corpse's baked visual.
    local visualTemplate, visualStat = ResolveVisualMatchTemplate(slotName, bakedVisualResource)
    if visualTemplate then
        local okCreate, visualItem = pcall(function()
            return Osi.CreateAt(visualTemplate, 0, 0, 0, 0, 0, "")
        end)
        if okCreate and visualItem then
            local function deliver(neutralized)
                local okToInventory = pcall(function()
                    Osi.ToInventory(visualItem, looter, 1, 1, 0)
                end)
                Log(string.format(
                    "SlotReconstructedVisual slot=%s looter=%s template=%s stat=%s item=%s visual=%s neutralized=%s toInventorySuccess=%s",
                    tostring(slotName), tostring(looter), tostring(visualTemplate), tostring(visualStat),
                    tostring(visualItem), tostring(bakedVisualResource), tostring(neutralized), tostring(okToInventory)
                ))
            end

            if slotName == "Body" then
                Ext.Timer.WaitFor(250, function()
                    NeutralizeBodyItemStats(visualItem, deliver)
                end)
            else
                Ext.Timer.WaitFor(500, function() deliver("not_needed") end)
            end
            return true, visualStat, visualItem
        end
        Log(string.format("SlotReconstructVisualSpawnFailed slot=%s template=%s", tostring(slotName), tostring(visualTemplate)))
    end

    local rootTemplate, statName, isDirectTemplate = ResolveGenericItemForSlot(slotName)
    if not rootTemplate then
        Log(string.format("SlotReconstructStatMissing slot=%s looter=%s", tostring(slotName), tostring(looter)))
        return false, nil, nil
    end

    -- bakedVisualResource is logged only for now -- carrying the NPC's
    -- actual baked appearance through the pipeline so a future visual-reskin
    -- step has it available, without yet acting on it (see
    -- LogVisualMatchProbe's item-entity dump for why this isn't wired up to
    -- actually change the item's look yet).
    if isDirectTemplate then
        -- A direct template (e.g. Cloak) has no Stats to resolve, so
        -- TemplateAddTo's stat-driven path doesn't apply here. Osi.CreateAt
        -- + a delayed Osi.ToInventory is the same pattern Armory's own
        -- EphemeralItemGenerator.lua uses to hand a freshly spawned item to
        -- a specific inventory.
        local okCreate, spawnedItem = pcall(function()
            return Osi.CreateAt(rootTemplate, 0, 0, 0, 0, 0, "")
        end)

        if not okCreate or not spawnedItem then
            Log(string.format(
                "SlotReconstructFailed slot=%s looter=%s template=%s bakedVisualResource=%s",
                tostring(slotName), tostring(looter), tostring(rootTemplate), tostring(bakedVisualResource)
            ))
            return false, statName, nil
        end

        Ext.Timer.WaitFor(500, function()
            -- ToInventory's real signature (story_header.div) is
            -- call ToInventory(Object, TargetObject, Amount,
            -- ShowNotification, ClearOriginalOwner) -- 5 args, no [out].
            -- Armory's own EphemeralItemGenerator.lua calls this with only
            -- 2 args and seems to get away with it, but this session has
            -- already found three separate bugs from trusting a call site
            -- that omitted args a real signature required (IsPlayer,
            -- AddCustomVisualOverride, TemplateAddTo), so all 5 are passed
            -- explicitly here instead of assuming trailing args default to
            -- anything in particular.
            local okToInventory = pcall(function()
                Osi.ToInventory(spawnedItem, looter, 1, 0, 0)
            end)
            Log(string.format(
                "SlotReconstructedDirect slot=%s looter=%s template=%s item=%s bakedVisualResource=%s toInventorySuccess=%s",
                tostring(slotName), tostring(looter), tostring(rootTemplate), tostring(spawnedItem),
                tostring(bakedVisualResource), tostring(okToInventory)
            ))
        end)

        return true, statName, spawnedItem
    end

    -- NOTE: TemplateAddTo is an Osiris *call*, not a query -- it has no [out]
    -- parameter, so it never hands back the granted item's GUID the way a
    -- query would. There is nothing meaningful to capture as a return value
    -- here; okAdd only tells us whether the call itself threw (e.g. a bad
    -- rootTemplate), not whether the item actually landed in the looter's
    -- inventory.
    local okAdd = pcall(function()
        Osi.TemplateAddTo(rootTemplate, looter, 1, 0)
    end)

    if not okAdd then
        Log(string.format(
            "SlotReconstructFailed slot=%s looter=%s stat=%s template=%s bakedVisualResource=%s",
            tostring(slotName), tostring(looter), tostring(statName), tostring(rootTemplate), tostring(bakedVisualResource)
        ))
        return false, statName, nil
    end

    Log(string.format(
        "SlotReconstructed slot=%s looter=%s stat=%s template=%s bakedVisualResource=%s",
        tostring(slotName), tostring(looter), tostring(statName), tostring(rootTemplate), tostring(bakedVisualResource)
    ))
    return true, statName, nil
end

local function GetPriorEquippedItemForStarterSlot(equippedBefore, starterSlot)
    if not equippedBefore then
        return nil, nil
    end

    local slots = STARTER_EQUIPMENT_SLOT_ALIASES[starterSlot] or { starterSlot }
    for _, slot in ipairs(slots) do
        local item = equippedBefore[slot]
        if item then
            return item, slot
        end
    end

    return nil, nil
end

local function SpawnMissingStarterEquipmentForVisualStrip(char, entity, equippedBefore, removedBodySlots, reason)
    if not removedBodySlots then
        return 0
    end

    local equipmentKey = nil
    local equipmentSource = nil
    local starterEquipment = nil

    if HasRaceTag(char, RACE_TAGS.GITHYANKI) then
        equipmentKey, starterEquipment, equipmentSource = GetGithyankiEquipmentSet(char, entity)
    else
        equipmentKey = GetCharacterClassKey(char, entity)
        equipmentSource = "class"
        starterEquipment = equipmentKey and STARTER_CLASS_EQUIPMENT[equipmentKey] or nil
    end

    if not starterEquipment then
        Log(string.format("StarterEquipmentSkipped char=%s trigger=%s reason=no_equipment_set set=%s source=%s", tostring(char), tostring(reason), tostring(equipmentKey), tostring(equipmentSource)))
        return 0
    end

    local spawnedCount = 0
    for _, entry in ipairs(starterEquipment) do
        local slot = entry.Slot
        local alreadyHadItem, alreadyHadSlot = GetPriorEquippedItemForStarterSlot(equippedBefore, slot)
        if alreadyHadItem then
            Log(string.format(
                "StarterEquipmentSlotSkipped char=%s slot=%s set=%s source=%s reason=already_equipped equippedSlot=%s item=%s",
                tostring(char),
                tostring(slot),
                tostring(equipmentKey),
                tostring(equipmentSource),
                tostring(alreadyHadSlot),
                tostring(alreadyHadItem)
            ))
        else
            local rootTemplate, statName = ResolveItemRootTemplate(entry.Stats)
            if rootTemplate then
                local spawned, spawnedItem = SpawnItemNearCharacter(char, rootTemplate, spawnedCount + 1)
                if spawned then
                    spawnedCount = spawnedCount + 1
                    Log(string.format(
                        "StarterEquipmentSpawned char=%s set=%s source=%s slot=%s stat=%s template=%s item=%s trigger=%s",
                        tostring(char),
                        tostring(equipmentKey),
                        tostring(equipmentSource),
                        tostring(slot),
                        tostring(statName),
                        tostring(rootTemplate),
                        tostring(spawnedItem),
                        tostring(reason)
                    ))
                else
                    Log(string.format("StarterEquipmentSpawnFailed char=%s set=%s source=%s slot=%s stat=%s template=%s", tostring(char), tostring(equipmentKey), tostring(equipmentSource), tostring(slot), tostring(statName), tostring(rootTemplate)))
                end
            else
                Log(string.format("StarterEquipmentStatMissing char=%s set=%s source=%s slot=%s", tostring(char), tostring(equipmentKey), tostring(equipmentSource), tostring(slot)))
            end
        end
    end

    return spawnedCount
end

local function ResolveGenitalVisual(char, entity)
    entity = entity or SafeEntity(char)

    local template = GetCharacterVisualTemplateData(entity)
    local baseVisual = template and template.BaseVisual or nil
    local bodySetVisual = template and template.BodySetVisual or nil

    for _, match in ipairs(VISUAL_TEMPLATE_MATCHES) do
        if MatchesVisualToken(baseVisual, match.base) or MatchesVisualToken(bodySetVisual, match.body) then
            return match.genital, match.key, nil, nil, baseVisual, bodySetVisual, match.force == true
        end
    end

    local bt, bs = GetBodyInfo(char, entity)
    if bt == nil then bt = 0 end
    if bs == nil then bs = 0 end

    local raceKey = GetRaceKey(char)
    local byRace = raceKey and RACE_BODY_GENITALS[raceKey] or nil
    local byType = byRace and byRace[bt]
    local genital = byType and (byType[bs] or byType[0]) or nil

    if genital then
        return genital, raceKey .. "_bt" .. tostring(bt) .. "_bs" .. tostring(bs), bt, bs, baseVisual, bodySetVisual, false
    end

    return nil, nil, bt, bs, baseVisual, bodySetVisual, false
end

local function CharacterHasPenis(char, entity)
    local bt = GetBodyInfo(char, entity)
    if bt ~= nil then
        return bt ~= 1
    end

    local okGender, gender = pcall(function()
        return Osi.GetGender(char, 1)
    end)
    if okGender and gender then
        return tostring(gender) ~= "Female"
    end

    return Osi.IsTagged(char, "FEMALE_3806477c-65a7-4100-9f92-be4c12c4fa4f") ~= 1
end

local function RemoveBodyVisualSlots(entity)
    local slots = GetCharacterVisualSlots(entity)
    local removedAny = false
    if not slots then
        return false
    end

    EnsureVisualBackup(entity)

    for _, entry in pairs(slots) do
        if entry and BODY_VISUAL_SLOTS[entry.Slot] and entry.VisualResource and entry.VisualResource ~= "" then
            entry.VisualResource = ""
            removedAny = true
        end
    end

    return removedAny
end

-- Same as RemoveBodyVisualSlots, but only clears the baked slots named in
-- allowedSlots (a { SlotName = true, ... } set), leaving any other baked
-- slot on the character untouched. Used by the per-slot loot wizard so a
-- player who only agreed to "loot the gloves" doesn't also lose their boots.
local function RemoveBodyVisualSlotsFiltered(entity, allowedSlots)
    local slots = GetCharacterVisualSlots(entity)
    local removedAny = false
    if not slots or not allowedSlots then
        return false
    end

    EnsureVisualBackup(entity)

    for _, entry in pairs(slots) do
        if entry and BODY_VISUAL_SLOTS[entry.Slot] and allowedSlots[entry.Slot]
            and entry.VisualResource and entry.VisualResource ~= "" then
            entry.VisualResource = ""
            removedAny = true
        end
    end

    return removedAny
end

-- Unfiltered counterpart to GetBakedFakeSlots: EVERY clothing-type baked
-- slot that currently has a non-empty VisualResource, with no race gate and
-- no "Default"-name filter. GetBakedFakeSlots is deliberately stricter
-- because it decides where to hand out free ITEMS; this one answers a
-- different question -- "which slots is a strip about to actually remove?"
-- -- and is what the persistence ledger (MergeStrippedSlots) and the
-- Damage_Destruction reaction must use. Recording only the filtered subset
-- there was a bug: if Body was ever judged "Default" it never reached the
-- ledger, so after save/load the filtered reapply skipped Body, never
-- re-added genitals, and the character reappeared clothed -- and because a
-- ledger entry takes priority over the full status-based reapply, nothing
-- else fixed it.
local function GetAllBakedBodySlots(entity)
    local slots = GetCharacterVisualSlots(entity)
    if not slots then
        return nil
    end

    local found = nil
    for _, entry in pairs(slots) do
        if entry and BODY_VISUAL_SLOTS[entry.Slot] and entry.VisualResource and entry.VisualResource ~= "" then
            found = found or {}
            found[entry.Slot] = entry.VisualResource
        end
    end

    return found
end

-- Looks up a VisualResource GUID's own catalog entry and returns its
-- (localized) DisplayName, trying both static-data types a visual can be
-- filed under. Experimental/unverified in this exact combination -- but not
-- a blind guess: BG3SX's own Genital.lua filters genital *options* by
-- excluding ones whose DisplayName is literally "Default" (Visual.lua line
-- ~289, "Some lazy filtering to filter out default Visual"), using this
-- same Ext.StaticData.Get(id, type) + DisplayName.Handle.Handle +
-- Ext.Loca.GetTranslatedString sequence. That was done on a different
-- source (the genital catalog) than what we're trying here (an arbitrary
-- VisualResource pulled off a live CharacterVisual slot), so every call is
-- pcall-wrapped and logged by its caller rather than trusted blindly.
local function GetVisualResourceDisplayName(visualResource)
    if not visualResource or visualResource == "" then
        return nil
    end

    for _, staticType in ipairs({ "CharacterCreationSharedVisual", "CharacterCreationAppearanceVisual" }) do
        local okGet, content = pcall(function()
            return Ext.StaticData.Get(visualResource, staticType)
        end)
        if okGet and content and content.DisplayName and content.DisplayName.Handle then
            local okName, name = pcall(function()
                return Ext.Loca.GetTranslatedString(content.DisplayName.Handle.Handle)
            end)
            if okName and name and name ~= "" then
                return name, staticType
            end
        end
    end

    return nil
end

-- Returns a { SlotName = visualResourceGuid, ... } set of the baked
-- CharacterVisual body slots that are actually filled on this entity right
-- now -- i.e. the slots worth reconstructing an item for. An empty/nil
-- result means the corpse has nothing fake to strip. Values are the real
-- VisualResource GUID rather than a plain `true` so a future visual-reskin
-- step has it on hand; every existing caller only ever checked truthiness
-- (`for slotName in pairs(...)`, `if allowedSlots[slotName]`), and a
-- non-empty string is truthy in Lua, so this is not a behavior change on
-- its own -- MergeStrippedSlots also already normalizes whatever it's
-- given back down to `true` before persisting to disk.
--
-- Requires `char` to resolve to one of the mod's recognized PLAYABLE races
-- (GetRaceKey -- Human/Elf/Tiefling/Dwarf/Gnome/etc., the same tag-based
-- list ResolveGenitalVisual falls back to). Confirmed bug: looting
-- non-playable creatures (e.g. the Imp familiar summon) was granting free
-- generic items, because ResolveGenitalVisual's OTHER path --
-- VISUAL_TEMPLATE_MATCHES, which matches by raw body-visual template GUID
-- rather than race -- can spuriously match a summon that happens to share a
-- base body mesh with a playable race/body type, resolving a "genital" for
-- a creature that was never a clothed player race and was already showing
-- its real (non-clothing) body. Gating here means neither the loot-trigger
-- nor the spell-trigger will strip or grant items for anything that isn't
-- tag-identified as an actual playable race, regardless of what the
-- template-match fallback thinks it saw.
local function GetBakedFakeSlots(entity, char)
    if char and not IsStrippableCreature(char) then
        return nil
    end

    local slots = GetCharacterVisualSlots(entity)
    if not slots then
        return nil
    end

    local found = nil
    for _, entry in pairs(slots) do
        if entry and BODY_VISUAL_SLOTS[entry.Slot] and entry.VisualResource and entry.VisualResource ~= "" then
            -- Confirmed bug (reported after the race-gate fix): characters
            -- were getting free gloves/boots even when their hands/feet
            -- didn't visually show any -- strongly suggesting the Gloves/
            -- Footwear CharacterVisual slots always carry SOME
            -- VisualResource (their bare hand/foot asset) even with nothing
            -- baked on, and this code couldn't tell that apart from a real
            -- baked glove/boot. Checking the resource's own catalog
            -- DisplayName for literally "Default" is the experiment --
            -- logged per-slot so the next test confirms or kills it rather
            -- than silently trusting it.
            local displayName = GetVisualResourceDisplayName(entry.VisualResource)
            local treatedAsDefault = displayName ~= nil and displayName == "Default"
            Log(string.format(
                "BakedSlotEvaluated char=%s slot=%s visualResource=%s displayName=%s treatedAsDefault=%s",
                tostring(char), tostring(entry.Slot), tostring(entry.VisualResource),
                tostring(displayName), tostring(treatedAsDefault)
            ))

            if not treatedAsDefault then
                found = found or {}
                found[entry.Slot] = entry.VisualResource
            end
        end
    end

    return found
end

-- Genital tags used by vanilla and every genital mod (BG3SX, BFPPSA, ...)
local GENITAL_TAG_PENIS = "d27831df-2891-42e4-b615-ae555404918b"
local GENITAL_TAG_VULVA = "a0738fdf-ca0c-446f-a11d-6211ecac3291"

-- RaceUUIDs that "Private Parts" entries use, in the order to try for each
-- GetRaceKey() result. Half-elves share the human body, so they fall back to
-- human; drow fall back to elf.
local RACE_KEY_GENITAL_RACES = {
    HUMAN      = { "0eb594cb-8820-4be6-a58d-8be7a1a98fba" },
    TIEFLING   = { "b6dccbed-30f3-424b-a181-c4540cf38197" },
    DWARF      = { "0ab2874d-cfdc-405e-8a97-d37bfbb23c52" },
    ELF        = { "6c038dcb-7eb5-431d-84f8-cecfaf1c0c5a" },
    HALF_ELF   = { "45f4ac10-3c89-4fb2-b37d-f973bb9110c0", "0eb594cb-8820-4be6-a58d-8be7a1a98fba" },
    GNOME      = { "f1b3f884-4029-4f0f-b158-1f9fe0ae5a0d" },
    HALFLING   = { "78cd3bcc-1c43-4a2a-aa80-c34322c16a04" },
    DRAGONBORN = { "9c61a74a-20df-4119-89c5-d996956b6c66" },
    HALF_ORC   = { "5c39a726-71c8-4748-ba8d-f768b3c11a91" },
    GITHYANKI  = { "bdf9b779-002c-4077-b377-8ea7c1faa795" },
}
local DROW_GENITAL_RACE = "4f5d1434-5175-4fa9-b7dc-ab24fba37929"

local function ListContains(list, value)
    if not list then return false end
    for _, v in pairs(list) do
        if v == value then return true end
    end
    return false
end

-- Picks a "Private Parts" entry that matches the character's sex (from body
-- type), body shape and race. Returns nil if none matches -- no genital is
-- better than the wrong one.
local function FindMatchingFallbackGenital(char, entity, bt, bs)
    if bt == nil or bs == nil then
        local realBt, realBs = GetBodyInfo(char, entity)
        if bt == nil then bt = realBt end
        if bs == nil then bs = realBs end
    end

    local wantPenis
    if bt == 0 then
        wantPenis = true
    elseif bt == 1 then
        wantPenis = false
    else
        wantPenis = CharacterHasPenis(char, entity)
    end
    local wantTag = wantPenis and GENITAL_TAG_PENIS or GENITAL_TAG_VULVA
    local otherTag = wantPenis and GENITAL_TAG_VULVA or GENITAL_TAG_PENIS

    local races = {}
    if HasRaceTag(char, RACE_TAGS.DROW) then
        races[#races + 1] = DROW_GENITAL_RACE
    end
    for _, race in ipairs(RACE_KEY_GENITAL_RACES[GetRaceKey(char) or ""] or {}) do
        races[#races + 1] = race
    end
    if #races == 0 then
        Log(string.format("GenitalFallbackSkipped char=%s reason=unknown_race", tostring(char)))
        return nil
    end

    -- Collect matching entries, scored so vanilla-named ones win
    local best, bestScore, bestKey = nil, -1, nil
    local cache = BuildPrivatePartsCache()
    for id in pairs(cache.byAppearance) do
        local ok, data = pcall(function()
            return Ext.StaticData.Get(id, "CharacterCreationAppearanceVisual")
        end)
        if ok and data and ListContains(data.Tags, wantTag) and not ListContains(data.Tags, otherTag)
            and (bt == nil or data.BodyType == bt) then
            local raceRank = nil
            for i, race in ipairs(races) do
                if data.RaceUUID == race then raceRank = i break end
            end
            if raceRank then
                local okName, name = pcall(function()
                    return Ext.Loca.GetTranslatedString(data.DisplayName.Handle.Handle)
                end)
                name = okName and name or ""
                local score = 0
                if data.BodyShape == bs then score = score + 1000 end
                score = score + (100 - raceRank) * 10
                if name == "Penis" or name == "Vulva" then
                    score = score + 2
                elseif name ~= "Default" then
                    score = score + 1
                end
                -- Same body shape always wins; another shape is only used
                -- if this race has nothing for the character's shape
                local key = tostring(id)
                if score > bestScore or (score == bestScore and key < bestKey) then
                    best, bestScore, bestKey = id, score, key
                end
            end
        end
    end

    if best and bestScore < 1000 then
        Log(string.format("GenitalFallbackShapeMismatch char=%s bs=%s chosen=%s", tostring(char), tostring(bs), tostring(best)))
    end
    if not best then
        Log(string.format("GenitalFallbackSkipped char=%s reason=no_matching_entry bt=%s bs=%s", tostring(char), tostring(bt), tostring(bs)))
    end
    return best
end

local function AddGenitalIfMissing(char, entity)
    entity = entity or SafeEntity(char)
    if not entity then
        return false, nil, nil, nil, nil, nil, nil, nil, nil
    end

    local current = GetCurrentGenital(entity)
    if current then
        return false, current, "AlreadyPresent", nil, nil, nil, nil, "already_present", current
    end

    local genital, sourceKey, bt, bs, baseVisual, bodySetVisual, forceVisual = ResolveGenitalVisual(char, entity)
    local cca = EnsureCharacterCreationAppearance(entity)
    if not cca then
        Log(string.format("GenitalAddFailed char=%s reason=no_charactercreationappearance", tostring(char)))
        return false, nil, sourceKey, bt, bs, baseVisual, bodySetVisual, "no_cca", nil
    end

    local tokensToTry = { genital }
    local disableFallbackCCAV = forceVisual == true

    -- NOTE: this used to be `forceVisual == true`, which made
    -- Osi.AddCustomVisualOverride the FIRST and only method tried for every
    -- race/body-type matched via VISUAL_TEMPLATE_MATCHES (all 20 entries in
    -- that table set force=true). That call cannot be verified afterward --
    -- GetCurrentGenital only ever inspects CharacterCreationAppearance.Visuals,
    -- which AddCustomVisualOverride never touches -- so "success" there was
    -- always just "the Osiris call didn't throw", not "the genital actually
    -- appeared". A live test on a perfectly ordinary Gnome (genital token
    -- reused verbatim from the generic RACE_BODY_GENITALS.GNOME table, which
    -- *does* go through the CCA method successfully) confirmed the override
    -- produces no visible result. Since the same SPECIFIC_GENITALS tokens are
    -- reused between VISUAL_TEMPLATE_MATCHES (force=true) and the generic
    -- race/body-type table (force=false) for every race that appears in both,
    -- there's no reason the CCA method can't resolve them here too. So now
    -- CCA is always tried first, and AddCustomVisualOverride is only a
    -- last-resort fallback for a token the CCA "Private Parts" catalog
    -- genuinely doesn't recognize -- narrower, and actually verifiable via
    -- GetCurrentGenital when it does succeed.
    local preferDirectOverride = false

    local applied = false
    local appliedGenital = nil
    local appliedMethod = nil
    local appliedToken = nil

    for _, token in ipairs(tokensToTry) do
        local resolvedAppearance, resolvedMethod = ResolveGenitalToken(token)
        local method = nil
        local success = false
        local appliedId = nil

        if preferDirectOverride then
            -- BG3SX -- a reference mod whose whole purpose is reliably
            -- applying genitals, and which we confirmed uses this exact
            -- 2-argument call -- never calls this synchronously. It defers
            -- it by 100ms via Ext.Timer.WaitFor even in its own simplest
            -- case. Our call was sitting right after removing baked
            -- body-visual slots and refreshing the character's appearance,
            -- all in the same synchronous chain, which is very likely why a
            -- live test (a plain Gnome) showed this call succeed with no
            -- Osiris error yet produce no visible genital. Matching BG3SX's
            -- timing here costs nothing, since this call was never
            -- synchronously verifiable anyway (see visuallyApplied below).
            local okDirect = pcall(function()
                Ext.Timer.WaitFor(100, function()
                    local okDeferred = pcall(function() Osi.AddCustomVisualOverride(char, token) end)
                    Log(string.format(
                        "DeferredGenitalOverride char=%s token=%s success=%s",
                        tostring(char), tostring(token), tostring(okDeferred)
                    ))
                end)
            end)
            if okDirect then
                method = "direct_override"
                appliedId = token
                success = true
            end
        end

        if not success and resolvedAppearance then
            local okApply = pcall(function()
                RemoveCurrentPrivatePartsVisuals(entity)
                local visuals = {}
                if cca.Visuals then
                    for _, visualId in pairs(cca.Visuals) do
                        visuals[#visuals + 1] = visualId
                    end
                end
                visuals[#visuals + 1] = resolvedAppearance
                cca.Visuals = visuals
            end)
            if okApply then
                method = "cca_" .. tostring(resolvedMethod)
                appliedId = resolvedAppearance
                success = true
            end
        end

        if not success and not disableFallbackCCAV then
            -- Used to take the first "Private Parts" entry in the whole game
            -- (pairs() order, so effectively random) with no check on sex,
            -- race or body shape -- which is how women could end up with a
            -- penis. Now picks one that matches the character's body type
            -- (penis for male bodies, vulva for female bodies), body shape
            -- and race, or nothing at all if no such entry exists.
            local fallbackAppearance = FindMatchingFallbackGenital(char, entity, bt, bs)
            if fallbackAppearance then
                local okFallback = pcall(function()
                    RemoveCurrentPrivatePartsVisuals(entity)
                    local visuals = {}
                    if cca.Visuals then
                        for _, visualId in pairs(cca.Visuals) do
                            visuals[#visuals + 1] = visualId
                        end
                    end
                    visuals[#visuals + 1] = fallbackAppearance
                    cca.Visuals = visuals
                end)
                if okFallback then
                    method = "cca_fallback"
                    appliedId = fallbackAppearance
                    success = true
                end
            end
        end

        if not success and not preferDirectOverride then
            -- BG3SX -- a reference mod whose whole purpose is reliably
            -- applying genitals, and which we confirmed uses this exact
            -- 2-argument call -- never calls this synchronously. It defers
            -- it by 100ms via Ext.Timer.WaitFor even in its own simplest
            -- case. Our call was sitting right after removing baked
            -- body-visual slots and refreshing the character's appearance,
            -- all in the same synchronous chain, which is very likely why a
            -- live test (a plain Gnome) showed this call succeed with no
            -- Osiris error yet produce no visible genital. Matching BG3SX's
            -- timing here costs nothing, since this call was never
            -- synchronously verifiable anyway (see visuallyApplied below).
            local okDirect = pcall(function()
                Ext.Timer.WaitFor(100, function()
                    local okDeferred = pcall(function() Osi.AddCustomVisualOverride(char, token) end)
                    Log(string.format(
                        "DeferredGenitalOverride char=%s token=%s success=%s",
                        tostring(char), tostring(token), tostring(okDeferred)
                    ))
                end)
            end)
            if okDirect then
                method = "direct_override"
                appliedId = token
                success = true
            end
        end

        if success then
            applied = true
            appliedGenital = token
            appliedMethod = method
            appliedToken = appliedId
            break
        end
    end

    if not applied then
        Log(string.format("GenitalAddFailed char=%s reason=apply_failed tokens=%s source=%s", tostring(char), table.concat(tokensToTry, ","), tostring(sourceKey)))
        return false, genital, sourceKey, bt, bs, baseVisual, bodySetVisual, "apply_failed", nil
    end

    local refreshed = SafeEntity(char) or entity
    ReplicateVisuals(refreshed)
    pcall(function() Osi.RefreshAppearance(char) end)

    local finalCurrent = GetCurrentGenital(refreshed)
    local visuallyApplied = (finalCurrent ~= nil) or (appliedMethod == "direct_override")
    return visuallyApplied, appliedGenital, sourceKey, bt, bs, baseVisual, bodySetVisual, appliedMethod, appliedToken
end

local function HasBlockingBodyVisualSlots(entity)
    local slots = GetCharacterVisualSlots(entity)
    if not slots then
        return false
    end

    for _, entry in pairs(slots) do
        if entry and BODY_VISUAL_SLOTS[entry.Slot] and entry.VisualResource and entry.VisualResource ~= "" then
            return true
        end
    end

    return false
end

local function ShouldApplyNudityFix(char, forceReapply)
    local entity = SafeEntity(char)
    if not entity then
        return false, "no_entity", nil
    end

    if IsChildCharacter(char) then
        return false, "is_child", entity
    end

    if not GetCharacterVisualSlots(entity) then
        return false, "no_visual_slots", entity
    end

    local genital = ResolveGenitalVisual(char, entity)
    if not genital or genital == "" then
        return false, "unsupported_genital_race", entity
    end

    local hasBlockingBodySlots = HasBlockingBodyVisualSlots(entity)
    if not hasBlockingBodySlots then
        if forceReapply and not GetCurrentGenital(entity) then
            return true, nil, entity
        end
        if forceReapply then
            return false, "already_stripped", entity
        end
        return false, "no_blocking_body_slots", entity
    end

    return true, nil, entity
end

-- ---------------------------------------------------------------------
-- One-shot diagnostic probe. Originally built for the "find a real item
-- that visually matches this NPC's baked clothing" idea, which has since
-- been ruled out (granting/finding a real item would hand over its real
-- stats too -- e.g. an NPC merely *looking* like they wear heavy armor
-- would let the player receive actual heavy armor and its AC bonus without
-- earning it). The current goal is narrower and safer: keep spawning the
-- existing generic, stat-less placeholder items, but re-skin the SPAWNED
-- ITEM's own appearance to match the NPC's baked VisualResource, without
-- touching stats at all.
--
-- Two things are still unverified and must not be guessed:
--   1) Every possible CharacterVisual slot name -- BODY_VISUAL_SLOTS only
--      lists the 5 we already handle (Body/Underwear/Gloves/Footwear/
--      Cloak). A baked accessory that doesn't fit one of those (e.g. a
--      bandit NPC's waist scarf) uses some OTHER slot name we've never
--      seen, because the old probe filtered every log line through
--      BODY_VISUAL_SLOTS before printing it. Part A below now logs every
--      baked slot unconditionally (read-only, no risk) so those unknown
--      names finally show up in the log instead of being silently
--      dropped.
--   2) What field/component actually needs to change on a spawned ITEM
--      entity to alter its rendered appearance. Armory's own Transmogger
--      only ever clones a WHOLE REAL ITEM onto another whole real item
--      (its comment literally says "everything commented out causes
--      crashes" about cloning entity components), and even then only
--      copies GameObjectVisual.Icon, not the full component -- it never
--      needed to put a CharacterVisual-bank resource (what our baked
--      slots use) onto an item at all, so that combination has no proven
--      precedent anywhere in this codebase or the reference mods. Part C
--      below spawns one throwaway generic item and dumps its full,
--      real component list so the correct field can be identified from
--      actual data instead of assumed -- exactly the same discipline that
--      caught IsPlayer's extra argument, AddCustomVisualOverride's extra
--      argument, and TemplateAddTo's assumed return value earlier this
--      session. The spawned probe item is deleted immediately after, so
--      it doesn't leave debug clutter in the world.
local VISUAL_MATCH_PROBE_LOGGED = false

-- Parses a template/entity-component JSON dump back into a plain Lua table
-- so it can be nested directly into the probe's own output table instead of
-- embedded as an escaped string-within-a-string. Falls back to the raw
-- string if parsing fails for any reason -- still useful, just less tidy.
local function JsonRoundTrip(value, options)
    local okJson, json = pcall(function()
        return Ext.Json.Stringify(value, options)
    end)
    if not okJson or not json then
        return { StringifyError = tostring(json) }
    end

    local okParse, parsed = pcall(function()
        return Ext.Json.Parse(json)
    end)
    if okParse and parsed ~= nil then
        return parsed
    end

    return json
end

local function SaveVisualMatchProbe(probeData)
    local okJson, json = pcall(function()
        return Ext.Json.Stringify(probeData, { Beautify = true })
    end)
    if not okJson or not json then
        Log(string.format("VisualMatchProbeSaveFailed reason=stringify err=%s", tostring(json)))
        return false
    end

    pcall(function() Ext.IO.CreateDirectory(VISUAL_BACKUP_DIR) end)

    local okSave, saveErr = pcall(function()
        Ext.IO.SaveFile(VISUAL_MATCH_PROBE_FILE, json)
    end)
    Log(string.format("VisualMatchProbeSaved file=%s success=%s err=%s",
        VISUAL_MATCH_PROBE_FILE, tostring(okSave), tostring(saveErr)))
    return okSave
end

local function LogVisualMatchProbe(char, entity)
    if VISUAL_MATCH_PROBE_LOGGED then
        return
    end
    VISUAL_MATCH_PROBE_LOGGED = true

    -- Short marker so it's obvious from the console alone whether this ran
    -- at all this session, even before anyone goes looking for the file.
    Log(string.format("VisualMatchProbeStarted char=%s outputFile=%s", tostring(char), VISUAL_MATCH_PROBE_FILE))

    local probeData = {
        Char = tostring(char),
        BakedSlots = {},
        ItemTemplates = {},
        ItemEntity = nil,
    }

    local ok, err = pcall(function()
        -- Part A: EVERY baked CharacterVisual slot on this NPC, unfiltered
        -- -- including ones outside BODY_VISUAL_SLOTS -- so unrecognized
        -- slot names (e.g. whatever the bandit's waist scarf actually is)
        -- show up instead of being silently skipped.
        local slots = GetCharacterVisualSlots(entity)
        if slots then
            for _, entry in pairs(slots) do
                if entry and entry.VisualResource and entry.VisualResource ~= "" then
                    table.insert(probeData.BakedSlots, {
                        Slot = tostring(entry.Slot),
                        VisualResource = tostring(entry.VisualResource),
                        RecognizedClothingSlot = BODY_VISUAL_SLOTS[entry.Slot] == true,
                    })
                end
            end
        end

        -- Part B: full field dump of the same generic replacement item
        -- templates this mod actually spawns (both the stat-resolved ones
        -- and the direct-template ones like the new Cloak fix), looking
        -- for a static template-level field (e.g. VisualTemplate) that
        -- might govern appearance.
        local probedSlots = {}
        for slotName in pairs(GENERIC_SLOT_FALLBACK_ITEMS) do
            probedSlots[slotName] = true
        end
        for slotName in pairs(GENERIC_SLOT_DIRECT_TEMPLATES) do
            probedSlots[slotName] = true
        end
        for slotName in pairs(probedSlots) do
            local rootTemplate, statName = ResolveGenericItemForSlot(slotName)
            if rootTemplate then
                local okTemplate, template = pcall(function()
                    return Ext.Template.GetTemplate(rootTemplate)
                end)
                if okTemplate and template then
                    probeData.ItemTemplates[slotName] = {
                        Stat = statName,
                        RootTemplate = rootTemplate,
                        Template = JsonRoundTrip(template, {
                            IterateUserdata = true,
                            StringifyInternalTypes = true,
                            AvoidRecursion = true,
                        }),
                    }
                else
                    probeData.ItemTemplates[slotName] = {
                        Stat = statName,
                        RootTemplate = rootTemplate,
                        Error = "template_missing: " .. tostring(template),
                    }
                end
            else
                probeData.ItemTemplates[slotName] = { Error = "no_root_template" }
            end
        end
    end)

    if not ok then
        probeData.PartsAB_Error = tostring(err)
    end

    -- Part D: reverse lookup test. UTAM's visual-bank cache shows a baked
    -- slot resource (e.g. b2fa80d7-... = "HUM_MS_ARM_Druid_B_Bracers") is a
    -- normal named armor visual, i.e. the same kind of resource an item's
    -- root template points at via VisualTemplate. This scans every root
    -- template once and records which ones reference each baked resource
    -- (plus whether VisualTemplate exists as a field at all), so we learn
    -- from real data whether "find the item that uses this visual, copy
    -- only its appearance onto the generic item" is workable. Read-only.
    local okD, errD = pcall(function()
        local wanted = {}
        local wantedCount = 0
        for _, baked in ipairs(probeData.BakedSlots) do
            wanted[baked.VisualResource] = baked.Slot
            wantedCount = wantedCount + 1
        end

        local scanned, withVisualField, sampleVisual = 0, 0, nil
        local matches = {}
        if wantedCount > 0 then
            local all = Ext.Template.GetAllRootTemplates()
            for templateId, template in pairs(all) do
                scanned = scanned + 1
                local okV, visual = pcall(function() return template.VisualTemplate end)
                if okV and visual ~= nil then
                    withVisualField = withVisualField + 1
                    sampleVisual = sampleVisual or tostring(visual)
                    local visualKey = tostring(visual)
                    if wanted[visualKey] and #matches < 40 then
                        local okS, stats = pcall(function() return template.Stats end)
                        local okN, name = pcall(function() return template.Name end)
                        table.insert(matches, {
                            Slot = wanted[visualKey],
                            VisualResource = visualKey,
                            TemplateId = tostring(templateId),
                            Name = okN and tostring(name) or nil,
                            Stats = okS and tostring(stats) or nil,
                        })
                    end
                end
            end
        end

        probeData.ReverseLookup = {
            Scanned = scanned,
            WithVisualTemplateField = withVisualField,
            SampleVisualTemplateValue = sampleVisual,
            Matches = matches,
        }
    end)
    if not okD then
        probeData.ReverseLookup = { Error = tostring(errD) }
    end

    -- Save now, before Part C's async spawn -- if anything below throws or
    -- the timer never fires, Parts A/B are already on disk rather than
    -- lost.
    SaveVisualMatchProbe(probeData)

    -- Part C: spawn one throwaway generic Gloves item near the NPC and
    -- dump every real ECS component present on the actual spawned ENTITY
    -- (not just the static template from Part B) -- this is where whatever
    -- field governs an item's rendered look at runtime (GameObjectVisual or
    -- otherwise) will actually be visible, if it exists as a distinct
    -- entity-level component the way CharacterVisual's VisualResource is on
    -- characters. Deleted right after so it doesn't linger in the world.
    local okPartC, errPartC = pcall(function()
        local probeRootTemplate = ResolveGenericItemForSlot("Gloves")
        if not probeRootTemplate then
            probeData.ItemEntity = { Error = "no_root_template_for_probe_spawn" }
            SaveVisualMatchProbe(probeData)
            return
        end

        local okSpawn, spawnedProbeItem = SpawnItemNearCharacter(char, probeRootTemplate, 99)
        if not okSpawn or not spawnedProbeItem then
            probeData.ItemEntity = { Error = "spawn_failed" }
            SaveVisualMatchProbe(probeData)
            return
        end

        Ext.Timer.WaitFor(150, function()
            local okInner, errInner = pcall(function()
                local okEntity, probeEntity = pcall(function()
                    return Ext.Entity.Get(spawnedProbeItem)
                end)
                if okEntity and probeEntity then
                    local okComponents, components = pcall(function()
                        return probeEntity:GetAllComponents()
                    end)
                    if okComponents and components then
                        probeData.ItemEntity = {
                            Item = tostring(spawnedProbeItem),
                            Template = tostring(probeRootTemplate),
                            Components = JsonRoundTrip(components, {
                                IterateUserdata = true,
                                StringifyInternalTypes = true,
                                AvoidRecursion = true,
                            }),
                        }
                    else
                        probeData.ItemEntity = { Error = "get_all_components_failed: " .. tostring(components) }
                    end
                else
                    probeData.ItemEntity = { Error = "entity_missing" }
                end
            end)

            if not okInner then
                probeData.ItemEntity = { Error = "exception: " .. tostring(errInner) }
            end

            SaveVisualMatchProbe(probeData)
            pcall(function() Osi.RequestDelete(spawnedProbeItem) end)
        end)
    end)

    if not okPartC then
        probeData.PartC_Error = tostring(errPartC)
        SaveVisualMatchProbe(probeData)
    end
end

ApplyVisualStrip = function(char, reason, forceReapply, options)
    if nudityFixed[char] then
        return false
    end

    -- apcs_RestSystem's recruits are already stripped, with their own look
    -- items and genitals (see RestSystem).
    if RestSystem.leaves(char, "strip") then
        return false
    end

    local shouldApply, whyNot, entity = ShouldApplyNudityFix(char, forceReapply == true)
    if not shouldApply then
        Log(string.format("VisualStripSkipped char=%s reason=%s trigger=%s", tostring(char), tostring(whyNot), tostring(reason)))
        return false, whyNot
    end

    LogVisualMatchProbe(char, entity)

    local removedBodySlots = RemoveBodyVisualSlots(entity)
    local starterEquipmentSpawned = 0
    if options and options.SpawnStarterEquipment == true then
        starterEquipmentSpawned = SpawnMissingStarterEquipmentForVisualStrip(char, entity, options.EquippedBefore, removedBodySlots, reason)
    end

    local genitalAdded, genital, genitalSource, bodyType, bodyShape, baseVisual, bodySetVisual, genitalApplyMethod, appliedToken = AddGenitalIfMissing(char, entity)

    local refreshedEntity = SafeEntity(char) or entity
    ReplicateVisuals(refreshedEntity)
    pcall(function() Osi.RefreshAppearance(char) end)

    local statusApplied = false
    if removedBodySlots or genitalAdded or forceReapply == true then
        statusApplied = ApplyStrippedStatus(char)
    end

    nudityFixed[char] = true

    Log(string.format(
        "VisualStripApplied char=%s trigger=%s forceReapply=%s removedBodySlots=%s starterEquipmentSpawned=%s strippedStatusApplied=%s genitalAdded=%s genital=%s genitalSource=%s genitalApplyMethod=%s appliedToken=%s bodyType=%s bodyShape=%s baseVisual=%s bodySetVisual=%s",
        tostring(char),
        tostring(reason),
        tostring(forceReapply == true),
        tostring(removedBodySlots),
        tostring(starterEquipmentSpawned),
        tostring(statusApplied),
        tostring(genitalAdded),
        tostring(genital),
        tostring(genitalSource),
        tostring(genitalApplyMethod),
        tostring(appliedToken),
        tostring(bodyType),
        tostring(bodyShape),
        tostring(baseVisual),
        tostring(bodySetVisual)
    ))

    return true
end

ApplyNudityFix = function(char, reason, forceReapply)
    if not deadCharacters[char] then
        return false
    end

    return ApplyVisualStrip(char, reason, forceReapply)
end

-- ---------------------------------------------------------------------
-- Full strip + reconstructed items (fallback for corpses without look items)
-- ---------------------------------------------------------------------
local function GrantReconstructedItems(slots, looter)
    if not looter or type(slots) ~= "table" then
        return
    end
    for slotName, bakedVisualResource in pairs(slots) do
        ReconstructSlotItem(slotName, looter, bakedVisualResource)
    end
end

local function ApplyFullStripAndReconstruct(char, looter, bakedSlots, reason)
    -- Captured BEFORE the strip clears them: the persistence ledger must
    -- record every slot the strip actually removes, not just the subset
    -- eligible for a reconstructed item (bakedSlots) -- see
    -- GetAllBakedBodySlots.
    local entityBefore = SafeEntity(char)
    local allBakedSlots = entityBefore and GetAllBakedBodySlots(entityBefore) or nil

    local applied = ApplyVisualStrip(char, reason, false)
    if applied then
        GrantReconstructedItems(bakedSlots, looter)
    end

    MergeStrippedSlots(char, (applied and allBakedSlots) or bakedSlots)
    MarkWizardAsked(char)

    Log(string.format(
        "PromptFullStripResolved char=%s looter=%s applied=%s reason=%s",
        tostring(char), tostring(looter), tostring(applied), tostring(reason)
    ))
    return applied
end

-- Re-applies a previously-resolved interactive strip decision after a
-- session/resource reload, filtered to exactly the slots that were approved
-- the first time (never the full unfiltered strip) and without re-granting
-- reconstructed items a second time. onlyIfChanged: someone who is still bare
-- isn't redrawn.
local function ReapplyPromptResolvedVisualState(char, slots, onlyIfChanged)
    if type(slots) ~= "table" or next(slots) == nil then
        return false
    end

    local entity = SafeEntity(char)
    if not entity then
        return false
    end

    local removedBodySlots = RemoveBodyVisualSlotsFiltered(entity, slots)

    local genitalAdded = false
    if slots.Body then
        genitalAdded = (AddGenitalIfMissing(char, entity))
    end

    if onlyIfChanged and not removedBodySlots and not genitalAdded then
        return true
    end

    local refreshedEntity = SafeEntity(char) or entity
    ReplicateVisuals(refreshedEntity)
    pcall(function() Osi.RefreshAppearance(char) end)

    if removedBodySlots or genitalAdded then
        ApplyStrippedStatus(char)
    end

    if slots.Body then
        nudityFixed[char] = true
    end

    Log(string.format(
        "PromptResolvedVisualReapplied char=%s removedBodySlots=%s genitalAdded=%s",
        tostring(char), tostring(removedBodySlots), tostring(genitalAdded)
    ))

    return true
end

-- ---------------------------------------------------------------------
-- Instant Damage_Destruction reaction
-- ---------------------------------------------------------------------
-- When Damage_Destruction actually destroys an equipped item (as opposed to
-- just unequipping it), this strips the one corresponding baked visual slot
-- immediately -- no prompt, no reconstructed item granted to anyone. A
-- burned-off glove is just gone; the player gets nothing out of it. This is
-- deliberately separate from the interactive loot-prompt wizard above,
-- which is only for the "you just finished looting this corpse" moment.
local function StripDestroyedSlotVisual(char, visualSlot, reason)
    if not visualSlot then
        return false
    end

    if RestSystem.leaves(char, "strip " .. tostring(visualSlot)) then
        return false
    end

    local entity = SafeEntity(char)
    if not entity then
        return false
    end

    -- Uses the unfiltered slot list, not GetBakedFakeSlots: that one is
    -- tuned for handing out items and its race gate / "Default" filter could
    -- silently make a genuinely destroyed item's slot look like "nothing to
    -- strip". A real item was destroyed here, so strip the baked layer.
    -- Still skips creatures GetRaceKey doesn't recognize (Imps etc.), whose
    -- body visual is their real body, not clothing.
    if not IsStrippableCreature(char) then
        Log(string.format("DestroyedSlotSkipped char=%s visualSlot=%s reason=not_playable_race", tostring(char), tostring(visualSlot)))
        return false
    end

    local bakedSlots = GetAllBakedBodySlots(entity)
    if not bakedSlots or not bakedSlots[visualSlot] then
        -- Nothing baked-fake in this slot -- either it was real equipment
        -- with no fake layer underneath, or it's already been stripped.
        Log(string.format("DestroyedSlotSkipped char=%s visualSlot=%s reason=no_baked_slot", tostring(char), tostring(visualSlot)))
        return false
    end

    local allowedSlots = { [visualSlot] = true }
    local removedBodySlots = RemoveBodyVisualSlotsFiltered(entity, allowedSlots)

    local genitalAdded = false
    if visualSlot == "Body" then
        genitalAdded = (AddGenitalIfMissing(char, entity))
    end

    local refreshedEntity = SafeEntity(char) or entity
    ReplicateVisuals(refreshedEntity)
    pcall(function() Osi.RefreshAppearance(char) end)

    if removedBodySlots or genitalAdded then
        ApplyStrippedStatus(char)
    end

    if visualSlot == "Body" then
        nudityFixed[char] = true
    end

    MergeStrippedSlots(char, allowedSlots)

    Log(string.format(
        "DestroyedSlotVisualStripped char=%s visualSlot=%s reason=%s removedBodySlots=%s genitalAdded=%s",
        tostring(char), tostring(visualSlot), tostring(reason), tostring(removedBodySlots), tostring(genitalAdded)
    ))

    return true
end

-- ---------------------------------------------------------------------
-- Look items (transmog-style loot)
-- ---------------------------------------------------------------------
-- The first time a player loots a dead playable-race corpse (RequestCanLoot),
-- every clothing piece baked into its look becomes a LOOK ITEM in its loot:
-- a real item of this mod's own templates (Public/ImmersiveNudity_SE_Patch/
-- RootTemplates/IMNSEP_Look.lsf.lsx). Each template inherits a plain item --
-- robe, leather boots, leather gloves, underwear, cosmetic cloak -- so name,
-- icon, slot and stats are ordinary and survive equip, trade and save/load,
-- and its worn look is set to the corpse's own clothing:
--   * on the corpse's body type: the corpse's own pieces,
--   * on every other body type: each piece's version for that body, taken
--     from a vanilla item that wears the same piece; a piece no item wears
--     is used as-is.
-- When the corpse was wearing a REAL item in that slot whose look differs
-- (leather armour stats, a plate look), the look item takes the real item's
-- stats and replaces it -- unless it's a story item, which is never touched.
-- Taking a look item off the corpse strips that piece from the corpse
-- (StripDestroyedSlotVisual: naked underneath, genitals once the body is
-- bare) and records it so reloads keep it stripped.
-- Identical outfits share one template; a template whose items no longer
-- exist is freed when its slot's pool is full. Template data is not saved, so
-- every claimed look is written again each session (and worn look items are
-- re-equipped once after a load so they redraw).
--
-- A TEMPLATE NO OUTFIT IS ON (2026-12-23) has no stats and shows what the
-- plain item it is based on shows. These templates used to sit in the game as
-- ordinary robes, boots, gloves and so on, with real stats but no worn look.
-- Mods that go through every item template (cheat menus, random loot) listed
-- them and handed them out, so containers and corpses filled with invisible
-- clothes. Now:
--   * without stats those mods leave them out. The .lsf ships them without,
--     and hideAll takes them off again at SessionLoading, before other mods
--     make their lists: another mod's older copy of these templates may be
--     the one the game loaded. The client has item templates of its own, and
--     cheat menus read those: Client/ImmersiveNudityLookTemplates.lua does the
--     same there;
--   * restAll gives them the plain item's look, so none is ever blank;
--   * one that is handed out anyway is swapped for the plain item
--     (replaceHandedOut);
--   * items already in a save become plain ones where they are (adoptStrays).
-- Ported from the user's apcs_RestSystem (RecruitLevelUp.lua), which uses
-- the same mechanism for recruited NPCs.
LookItems.POOL = {
    Body = { parent = "168b9099-19f5-44e4-b55c-e64ceb60b71f", stat = "ARM_Robe_Body", ids = {
        "5005dbc0-a596-55cd-932d-6b944615b6c0", "c9d0fb37-53c0-597d-bf5e-e20c68f367f2", "4b0275ff-e0eb-53b1-a63b-7926fa416672", "522e9ae6-349b-52a3-89e1-9e5f5bab8b40",
        "7a01288d-4951-5d95-8a0e-5457865bb2f9", "3e342cc2-4840-56fe-9c96-8af4378a8ad4", "1927b834-c570-59ad-b366-edd58bd31c28", "a99411c0-3adf-5ce4-82a8-db0c7d8de00c",
        "d264fa29-9f6f-5f2c-a831-ce857a2202f3", "a25d421c-573c-50b4-87ec-311bad94c10d", "f7da79da-e695-5632-9dfb-66ecda4421e7", "1af2a2bc-9647-5fab-ad71-6e29979463e9",
        "8c6f240d-3fc1-5f6e-8697-33b2925098bd", "33a94d95-e7bc-5700-8a2d-1c5ff37c5f99", "61d99dd1-b2ec-5255-82e3-e8efeedcb65d", "e62d0d36-8f4a-554b-8115-e7fb1700fb3f",
        "b52dc50a-8685-5a8a-9e23-30a787413b2a", "ea1ab9d2-786d-5a11-b0c5-95d2ddb1e3d5", "073b53dc-c289-59ba-808c-08fecb543d5f", "a64f1bef-71d9-5bb0-b332-6863792ce09b",
        "c95c5df8-326e-5226-b9a3-e94c3e0173ce", "38015fd7-3eb8-5e84-95d5-d9ee08cad850", "db7536c8-1e4c-52ab-80d0-fea0b93baba9", "b0061633-6260-5e86-9bd2-4f91d570def4",
        "094431fb-4ac0-5cc2-8a28-c4ddd0d67e94", "bed2b0ce-f677-55a3-b76c-d15f61acb263", "034480b3-8e4f-5796-8eca-a304b89fa451", "bcb5a85d-c101-528e-92b3-7a802a10178d",
        "1408da71-1383-5b9e-b279-e033dfa36aab", "9679782a-d1e3-5c86-b53d-f9eb5b151ba7", "3222a060-d50e-5de4-9446-2e2c1d466ee0", "67b9ce98-4419-51bb-bd45-403d88cf4c37",
        "4401a93c-8964-57c5-9748-fddd06c00d4c", "620668f4-444a-5ea3-aedd-de320322d640", "27a4b76b-817a-52cf-af60-d91f259c5546", "263d51d5-f860-5da4-95de-88f23ba51c10",
        "25cf4e6f-525f-5c09-88c7-6e843e537dfa", "f0fe55b7-0422-5f88-be70-db719e686920", "214af349-1aec-5610-9ec8-177eb8dd467f", "86ffe81b-fb7d-56c1-9cd1-b0b86391e474",
        "a835aef2-9ebb-5155-b4c9-ea695f40a061", "2d33f14a-4eff-532a-851e-396a8a0c6c0c", "b88acf8a-39fa-5679-859a-329e6fb73fbf", "797b00ae-9971-54a3-abad-f1bdce895633",
        "7a9e3d09-3c48-5239-886e-16658abc3d51", "b7aef8b0-d08f-5c1e-b927-9014aa62b85a", "a54a9429-e275-55b6-8bed-c1b81851ae45", "6744dd12-d12c-5eb7-a780-f5a731c2980f",
        "4a9cded1-4d79-5eff-a06c-b8eb422c759b", "ba6380b9-d042-5448-8534-b0690e1047c6", "bd672b2a-6fdc-5e53-b857-f42155299372", "a75f0ced-dc0d-5ce8-be83-af0f35cc5238",
        "b61e2789-a429-5e57-a576-1d15ae5fb84b", "71963bd2-9891-5632-9677-9cb3c043a0ad", "46a6cc17-8b06-5cd9-ae25-485ca30480f8", "600a81d5-06c8-5015-95dc-063112d8c161",
        "236e7c37-e786-5b17-9f28-08902052db65", "5fdd4585-8203-58a4-87fd-9a1be9da235d", "f1b81b23-2294-52c6-a698-c4fdd8b3a762", "f391ca45-a4c8-59a7-8c26-b0ae4f676f7b",
        "c7e8dcb0-707f-5465-915b-41bfa37763e4", "16204e63-567f-5f65-8120-7603edb24563", "b191a133-bfc4-53d9-a716-1e44f0870e8c", "4b76c8a8-d77e-555b-8024-43038d24b260",
        "5017787a-db26-59ed-81ac-ab0110dba293", "b4615c17-c405-5c8a-9ad2-bfeedc7ee1c4", "ab9f9f31-a3e0-5446-b9f6-0fdd6be93a0e", "4473798f-9075-5727-9edd-ccc2026ea0e3",
        "37be0bbb-1d2b-503a-a5fd-aadde34b9b8b", "d75ab1b9-829c-5dbd-b4f9-6e2d4eadce7a", "7fb33ee4-c155-5b3a-8add-c3c0e039e589", "6fd6ee83-a659-5bcb-a860-ade923428700",
        "5e7afe90-f358-56fa-85d1-2a4127a4a406", "5a25824a-1dd4-5aaf-a689-096d6b88fc05", "12f5e18f-1b7b-55a1-ba13-7e3c83bc8e61", "d63ba6ce-55dd-5294-acf5-7cd0ed1cc423",
        "78cd8334-dba9-53a3-ba9c-7f4bbb2db137", "a0ec8790-2f46-51da-8041-0d83b1e32989", "13aed60f-624c-5b98-a8d6-e04514b3c96f", "57eaa450-56a8-5eb5-a5cb-a78d0bab54e4",
        "0b94cdc2-7db6-5cf4-8b9d-f9d65741a2b0", "bb839c1c-0985-50ee-9d8f-cccad9f71830", "cd12fcbb-f01f-5ecb-abe9-31430d6b443e", "229be6d4-a59a-53bc-b2ff-71daf6645af2",
        "be7a00da-1600-5b61-a80c-527efb974fac", "89eb48c5-a4c0-56e8-9465-90597794cd9d", "13db7e64-c4e1-57a2-b4d0-715501faaa07", "57fd97e1-693b-5635-8272-6876543db775",
        "1cd8e42c-1995-5e0f-867f-df965220b456", "5182c2a1-c224-512d-8604-a857fa82c677", "3213863e-0dc4-551f-8bf5-16580083a298", "191b397c-6a95-5188-9013-a5711fd49346",
        "9e34c5e3-aa08-518a-926d-484f817b900a", "bf3b19e8-fe7d-517e-ac53-918b58694c90", "ff719ac0-c33c-5e1c-8ed4-05761c0d7d94", "46ec4056-46fe-5e31-a2ae-769befdeca45",
    } },
    Footwear = { parent = "969bab00-b269-46a5-a7e9-dd4887814719", stat = "ARM_Boots_Leather", ids = {
        "fc40e677-7551-5648-b3c9-745ca0432414", "24729374-dff9-5978-93ed-bb15c5fd2d3e", "e608ff88-9b17-550f-8d1f-f65fa39509b8", "81dcdc86-7b03-556c-a0eb-76674a08482b",
        "43c1e93c-1ac9-58da-a500-89def54f8b6e", "d4720600-ce71-57a3-9809-8cc0cd0a197e", "021f4c1e-a58e-537b-b860-b68d0925e241", "32ea5fc2-292a-5e62-82f2-dd18d632a386",
        "d438abf9-d71e-5956-88fc-d9c835d3a052", "a9474b3c-ad68-5145-b2e3-eba4ac54abc5", "9a6197c6-08bb-589f-9aab-8e7a65457c23", "1fb72c0d-89d8-5b44-9060-14bce1929810",
        "1a38bf37-80ff-5cce-a297-5c35c14a40a0", "a13ba764-af9c-5674-a1b1-f4603d711bb8", "882967eb-f428-5c40-a9aa-1c9682b86d99", "c2c25ad6-ae66-5756-936a-1ff8862c47d9",
        "f1ecae6c-3760-58b7-80b6-990307bdd967", "e9cb6b11-a422-5b9b-ac3d-b420220b1c4f", "e6b15004-0d95-5aea-b7cc-0f64c35f4a0d", "bfb06850-0dbc-582b-a078-59ca548becfe",
        "ac80c8e6-8150-51ca-a654-6d67157da2ad", "950dbfa5-7edb-54bd-b5ac-868e13cfcb59", "4f251034-cd90-5114-aa91-55f69f93c094", "062a8a48-6eee-5721-a2b2-9e4860c4f56d",
        "164fbf97-537d-5dd2-8892-8c6e201e44dc", "d284d827-3bb0-52e8-94d4-0f3c0b690c07", "a1fdd672-636a-5854-95d5-9dbcd0b159f0", "e35494e7-4525-587d-8097-bada2ba7a107",
        "144c79d5-d9f7-5181-b7a4-028eae7cdd04", "ad86e70d-b7ce-5f55-b0ec-181ccd10cd9d", "f9b77265-0a4b-5b5d-a459-07b9e7e05374", "c08f539a-8744-5c8b-9980-d611e54e7a72",
        "43cdab73-35f8-5d99-940f-991b6dcfb27c", "76b95f28-cf8b-559e-a455-66e59ca84d85", "ce5250a5-2ccd-53fa-b796-fad1145916ee", "33eaae44-97ca-5fe4-86e2-86fe0f279a34",
        "4a5033e0-af99-5850-8fd6-457170cdfe80", "39f00fda-4e02-56ce-8f04-44bd83c8c57d", "cb139a68-30be-5833-adbb-52108184c29d", "874e0082-2e8b-5a2f-bd1b-4d483a2d9d99",
        "3c0cdcc0-82fb-58f8-93bb-1441c21daabe", "d9952297-b527-5690-8258-dcf78c5d820e", "0dd7588d-5ca2-543c-9459-0526e8b86dc0", "24b9e139-8443-5302-8255-e1e70509f0df",
        "5a2fe219-55eb-5519-8404-e76f053f8066", "4713fc22-5a05-50cc-9039-4753fb0a4a11", "2ad0f5d5-ac75-5cca-8c78-70362a232c1a", "2a74baef-427b-56ad-98a8-6b025a72764b",
        "71adcbb8-f974-589b-bcbf-8707ad644d14", "315cecfc-9bb2-5f86-a731-96ee3bb4fb19", "5b5821d5-e55f-52fc-ae3c-4ae2400250b3", "2539b433-eef3-5262-81e9-de7a12034d77",
        "abca9cf1-84de-5e62-8682-09b4fee5126f", "dd6fad40-319c-5ea5-a235-ae95f350408c", "3b639654-2bc8-5dd1-bdb0-510c1cc14a34", "f804a9b8-1078-546f-9434-66d7e3ecf727",
        "d923b36d-920c-54b1-99c4-5695297995c3", "a9cacd74-bf6f-5131-bb3f-02109236d15f", "e8aea579-7bd2-556f-8636-62f793dcf5fe", "e48aa7fb-136b-5269-8130-055e34002f22",
        "6d64f333-9723-51a7-92bf-93408787f097", "4624b6d7-f91c-5efd-9f36-6c746ac72d1c", "6708f8ff-e78e-50e4-9b58-648f71b9732e", "35e06641-1a2a-5b55-915e-29988f178cba",
        "d775c081-19af-521a-a491-e24fb717cf2b", "a3df3f41-8df4-52d1-9ff9-5deb74ecd919", "5dfd12ee-c5fc-50dd-beb3-9579dc832723", "87ffb9c4-f7cd-5732-ada0-22ca4616e55b",
        "8e621b1f-74fb-57b6-9588-dbd6ac50d111", "eae4fb73-16d9-5af2-93e3-af687693c5dd", "7ac17225-1590-5022-8152-667d322bb8d6", "746ee40b-4a4f-598b-9622-c59bcdd387c4",
        "88d078f0-1625-5f75-b421-4a120e5da220", "88460560-0a87-5ace-94c6-40c60b5da5a1", "5a322da5-1040-5460-a6f4-2901385e29c4", "fed41da9-a86f-5f07-96b3-9dac2e92f19b",
        "2fb03686-2882-5090-855c-c79a22e3ebc1", "7b02deb0-d342-5f71-b2d8-f33a07502335", "43b34052-064d-53a0-9a16-0f94bfc33b19", "775cf084-270c-52da-971d-eee7ab1a235e",
        "37adbba0-14a3-5eb6-87a3-d66fc525cc9b", "f1e1a35e-e19b-57d6-b084-ea31475f8eef", "297341cf-3747-5e3d-9bdd-c0c1778f57fc", "d7f23a9a-9d24-51c4-9694-87000038c87d",
        "2f039cfc-b1a7-5add-b4f4-bf1d075abd4e", "b70ad894-35e6-5294-aabc-7b9efa4710fe", "fb912c19-83a4-5b69-820e-14d66701d057", "a7a0db1e-90b8-5527-a3a7-d5ef75f674b6",
        "b2ec2ec7-ed2b-5724-a23b-787a160c5198", "d7e1d349-5524-55f6-86f1-54de0f4bd1a7", "b3da9dc7-8e82-50ef-9fca-42226502fd78", "455cbe67-470b-5f37-a040-2a2a81450c33",
        "6c276f72-0565-57d4-8382-4233c87cfbad", "6d9b4626-d403-5c95-8186-7a95c8cc3187", "e0a8f86e-9587-5d60-baf5-2056bb5ea765", "632d75c5-e587-5e5d-aa85-d46e772f834d",
    } },
    Gloves = { parent = "8e34fd76-8b6d-48a5-89e3-942289bec31e", stat = "ARM_Gloves_Leather", ids = {
        "f71d8b27-c613-5125-9c31-ec98c43a13a7", "6e1ad67a-07f0-5954-972f-9a1a07f7bf72", "c16f1fbc-f8c8-5f16-8f1c-94b34511e18a", "62a479d7-d711-5d3c-bf47-cafbffced5ac",
        "d1b779af-e3c5-5e7e-b3f5-84f5515598cb", "e4c520f3-3757-50ab-a286-ef7a5382b6ad", "109b0d01-b690-5eb8-b045-cd9f4d7a7bc8", "d8542b12-8e17-5d9b-a0a1-e0fcbef7ad63",
        "dda80145-c94b-5004-864d-88acc552af12", "7d8212d4-4003-5bbd-aba2-1b0c95c6a33c", "e2ceea9e-56a7-5aa4-9faf-1f9a08998012", "04dd8434-9b67-596e-beee-0e4c99c8c627",
        "6479f163-c58d-568b-ae22-d258139e6f02", "d7df00c3-1684-5908-99ed-c530af1397fc", "b38610c1-61ca-5326-9530-1b7c8929032a", "6e995ac2-7292-5493-8b59-3f9439e4c9bd",
        "4f217762-ecf2-5e81-a203-8bf5a7c8776b", "acaf21df-8c82-5bd4-bd73-d1dd01403955", "d7ca3e05-e877-5bda-b3e3-c47c3c9bab26", "8a042641-cc7f-59d9-9383-cee38c788188",
        "dc0068f6-e63a-58a1-bee6-a5deaa71a01d", "eb3c94a1-32f2-5a09-b942-59e4bfdfa6d9", "7ee23b8b-8969-5206-aff5-6be688c9b0cf", "beafba23-e178-5048-904d-f66a5e627d7c",
        "41627d56-9362-59be-ad7e-b9620ecc99ba", "ee32831c-cff3-5905-907e-2e901713d01b", "69036e90-449b-5965-826a-9c35b073ed76", "71ada5ff-a1c3-53a9-9ed3-14eeff62a63b",
        "cda0ee28-c173-5643-a575-48511ee64305", "8c202da6-b25b-5191-bec0-80cbe0ff7bde", "46b9fb9f-98ee-562b-8db4-2ea108a40921", "894f0179-4688-5402-8555-75ad8ffd9ecb",
        "745dd8b7-c7ca-5920-b1d0-244a542257ba", "cf4ed05a-d383-59e1-94ac-9e36cafa7463", "512869b0-c03b-5ff3-90a2-cba35113b0c9", "19472382-ce20-5f19-8609-fc6a431e54ed",
        "f86535de-5701-5465-ae47-816d2114f9d6", "d7f6edd1-0b5c-5b09-95d2-7acac2f9c3e4", "b13866cd-6da4-5b53-9d1e-64ef8a6bd417", "c04d79d6-9b53-5421-bd15-1dd6c9bebd1c",
        "b09d7439-117d-5053-abf3-b8a2be63b5e0", "09709076-fd08-5452-8ae1-9f30e0425180", "d4fc4349-d1eb-5310-87ee-2b695506b020", "3d8774f1-3b17-5743-a415-906d58f6b14d",
        "6836a720-b8d8-5161-aeb6-1b793c0202a2", "4373ba4b-b512-5d23-897d-2130359b7e97", "ee091774-883e-563c-a977-45f46f4885d5", "c73cb25f-b5c8-5f6d-9318-d46c4e0bfdd0",
        "624ccbf8-9a61-5864-bdf2-3799d66a6cfe", "e6397a99-c7d9-5b88-b854-9059b76d1ea5", "3c01ddef-0702-56f9-83db-3098da5f929c", "5baf4ddc-b33e-54db-9b54-a38b6ecf4bd2",
        "5e8680a0-f2f6-5e00-8f04-df40a2a3a3cb", "dee0ea03-8bb8-59e3-bf54-f6d0888cc251", "aa46b8e6-922e-5004-a6a4-f00576b21db4", "0d8c5c93-fa74-55f5-bb98-ae0f3c9ea02e",
        "4ec7c1c9-d012-5da4-ab5b-23567a0f9b02", "fbed0e8d-629e-5109-9cf8-4c2679dffe66", "e644d3f1-488b-545f-9858-d2ffeba9f423", "a86b42ed-b69f-550e-bb97-f5464d9900d4",
        "2a385856-44a9-5b5a-9060-a9c2931a532c", "d75d4aad-2369-55c5-894e-991b940a43aa", "605a93b5-aee8-5021-a603-60549074dfb8", "9f2bc248-994f-57f5-ad9c-752120cebe86",
        "474a054b-9fb8-5d87-ad44-5c2de0852144", "d1587647-e44e-51ba-a293-e8dbafd48ebf", "bba34493-b6f4-5f20-a78b-8e08baba31aa", "157e144a-857c-5d92-96e2-5dd089b86766",
        "f6933abf-9b07-5a70-abed-d85ce9dc7584", "26deb5fd-b48e-5626-a830-d4d9667d6dab", "7baf2ba3-d84f-5c77-8207-5c2a689defc0", "77fe276e-9cd8-5f3b-a904-4ae250e1918c",
        "01c60f44-90b1-5a43-ad79-287b70892689", "8e45e0e6-7244-5202-816a-cbbd737f90d9", "e95c5793-fd34-598c-ba4f-98976616ecfa", "f64ec9d5-466a-5ed3-9c17-23eec1f7b81d",
        "1ffc411e-1fb2-58a9-b938-4eebbe7f993e", "d7a576c2-9686-58bf-9f4a-9678d69102be", "6eee6251-5dd2-5edd-b7e2-7e1f3d8703a4", "c2e0ddae-bef1-5fa1-bdf5-c48fb1fbab22",
        "258830c3-eef1-5641-ac12-d7fc9a4b5d88", "4933843b-f5a9-5367-9e42-caacc8ee5015", "9fb6f727-5bc0-51bc-a922-c73f5739693c", "c588dace-9b22-5fbf-a7e9-7cf4ba1e7d0b",
        "ac1bfe83-685c-5e45-992c-6330745d8ddc", "902179b9-10a6-5607-936f-70320723603f", "7222750f-f5df-57ad-8436-a0179002b28e", "b85a0ecc-5387-57ff-9448-b7ed9850507a",
        "2febb1cf-b707-5510-a309-b1226e84f677", "17205b2d-a776-55f7-8a9b-a1108410c46e", "1fd47b91-fc10-576a-b248-821e9bc25e0e", "953dcf1b-33f1-55ea-8fb6-6726f5b0461a",
        "314fc3d3-8aeb-5d66-be6a-ab4da7d32bdc", "4c69e70a-d19c-521c-a4a4-ea732cd42efb", "1990f54a-bb8a-5cba-896d-33c2fb968df8", "9a622e25-7be8-5ad5-8ba7-f567369aaca4",
    } },
    Underwear = { parent = "d40b567d-6b66-447e-8923-2bbd0d7aea00", stat = "ARM_Underwear", ids = {
        "f497c5aa-4840-5338-8696-2ba40c725d37", "eab1773d-b1a2-57df-ba0e-a5dd7e69ff30", "fe031838-c7d4-5c4e-8ce3-704707dbbb46", "b60c7843-c02b-51ee-bcf0-fcbd1523394c",
        "e53cdda9-a23d-51c8-9736-2866b35ad2af", "275bc743-f43d-5927-acb5-e69b8707877a", "35b329b2-0463-532d-8aa4-6ca7617c6fc4", "2fa6eac9-33c3-5059-bf82-d4b50e14a58f",
        "556cf77a-26a3-59a2-a11a-48566a2bbf89", "ac18dcbb-2c60-5c0b-9ab1-22c5b98b6a7a", "f492bf05-8c60-568e-80f3-eba101c3d84e", "97a193f3-32cf-5532-894e-5f9ea6c113de",
        "7f404798-6fd6-5c28-af37-fa23e2adac7e", "b01ccd35-8e7c-5c13-9f0b-bbae70b92250", "e35130c5-4cb2-59b6-a44f-3a533e54c6b4", "9e671b19-4ef1-5d85-b405-af38a0efc59a",
        "a5e5ad80-49df-5975-a3ea-01ce5b287b97", "fa0b1d4e-2cb2-552d-a80d-d5bc2ca9f781", "992a83d1-e930-5161-b017-eb2acc48167c", "d7d3e9cf-1935-589d-8e5e-efcb729dc10a",
        "11c3b183-e5ac-532b-b7c3-0582c340f71b", "ff091f3b-2f11-5255-b4c1-fdad057df2bd", "bf6fc1a1-d31d-5dd2-8a2e-188dfe3bd131", "ce73374d-c287-59e8-b75b-7f7f07aab9e1",
        "7e6a0996-a02d-5e6e-b432-3264bf2218a1", "02f69c60-b660-5862-b1da-d466eac1a243", "c194deec-95f5-593b-8562-6f77e749ae0e", "d07de1e6-5c89-5f78-a4bf-de1d88ba835e",
        "2c2a7a91-00da-541a-92ea-f59b5b4e54aa", "79820ab7-bd8f-5179-a2c1-e09815d3beee", "21dc46d8-083f-5735-bc38-35914cb29b43", "51575a83-99b3-5ba9-842e-d64e1009b69e",
        "1cea1c0d-e915-52a2-9670-25b9587148f1", "c837bd7e-1207-50d0-a348-85cd7595899c", "74aa5389-88b0-5047-94c0-41fe7e3d39b5", "7f6507ed-9022-5f76-a3b2-79f93f7fde16",
        "31e2e370-d286-52bd-bf20-8dc28e3ae5f8", "78b36791-afa9-59ec-9072-44a99856fb8b", "6d2ac02c-a0d5-5d00-ae2f-0044d28101e3", "68d7ca56-d862-5c56-be2b-3a7e1fd72162",
        "4f4d82ba-b1aa-5b4c-9465-6fa82c59c8fa", "9c7ea587-fbc4-5d8c-975d-9c80587613ee", "b6400bac-a9f1-546d-92eb-be6d8d48b178", "a509b98a-3124-5b42-8570-3dde7e92b5d1",
        "7d9a5e6f-f687-5a12-9de4-bda984a7c276", "a88bb86b-f246-5c88-b897-e6aa1917fe1a", "2d2343f6-92ff-56a9-8e97-4b6614ce95df", "8c5040f1-7f74-5872-95ac-ca63b946b21b",
        "6f2f29b4-18af-5094-9e43-fb5dedc88b63", "f7afad6c-3e13-5cb3-8c30-f32ccb5748de", "2a729c69-f5cd-5f9a-9628-57ad3c0f154b", "9a6a78de-6551-5e28-b186-62e5cd22398d",
        "5b47cd24-7f27-5638-9887-7fefdc57634e", "8a0e94fe-1e5b-5716-93b4-b8fe05c72559", "47dd883a-e780-5cdf-ae15-5e1c245d332f", "273b3fef-cb6a-5222-8c1b-131173d9b08c",
        "ba9e1e4f-2eab-5f91-bdd3-45b043e14247", "a75c296e-e3b4-5bcd-a662-6914a0304059", "fcd0e7a9-4216-5ed8-a88b-445a36d5abdc", "bd2e18e6-24b5-513f-bedb-0b8cc09487af",
        "d43c2eb0-15ee-5e69-a313-5784b34d31be", "3832018c-ca04-5a7d-9487-b39d30dbb374", "d37f8355-c2b2-5e9d-96a4-f4e5ed83180b", "02face98-619a-565c-85d9-a5d4e2974909",
        "a505f185-1fb5-5506-b075-b63d12186528", "742a7121-f595-53ce-96d4-40eaf07c930d", "fecdd574-408d-5255-a144-69424a5829e7", "24c106de-6847-563f-ac13-159f26c9bed5",
        "f61ab3a2-728d-511a-9663-adf4c2a2b6fe", "22a026e9-f363-5843-aaae-58bc6a627e9f", "e16c1223-d36c-52fb-8e48-e99534d78a98", "a4ec6fc8-31b1-5826-abda-cfe1e7c93aeb",
        "cc5f3570-87a6-5b64-a1be-016f3e6364b6", "879a5719-aa38-5cf2-843e-9d61a106da97", "514928a8-4c5e-59b2-a630-312a535a0755", "cb4b10ff-d7fe-5882-8349-158e5c281188",
        "3be69105-b3bf-5fb5-b47c-4e9ffc873385", "67df4606-b8c7-546c-adee-ab935223cd16", "9f810c53-6472-5bc7-88d0-c43c9b00daef", "bb35b61f-46bf-5fe1-9e40-a45b5856611c",
        "62a61dcb-4fed-550a-a43e-2bc3a32bb263", "feba3cc8-7350-5aaf-b443-0d2dd2f9cba5", "b31b054f-4767-57d2-a983-64c3c57a1df7", "31926176-bd17-5870-9d87-4c5157da2eb4",
        "7a218480-054a-5a2c-a5f2-6a9993c95b16", "08f25ff0-3a34-5836-a429-55e7cea12a83", "30ce7aac-6087-5e7a-bf05-8208df9a8723", "a4d59b5a-96df-5661-a362-ef3f48defa56",
        "ff52d657-9012-5061-bcaa-63959a060492", "176a6728-ae3a-5c8a-a9b1-49354a6b0c8c", "3490f0fc-8945-5467-a0ac-faa83905f442", "67e00f38-9c3e-5c7e-b7a1-209d251ee576",
        "510a1098-b91c-551e-b98e-9dd82b214c32", "d9f4b031-b8cb-5455-a2c5-92918e71b3f5", "e5e1cd5b-f32f-5930-9b84-51b038cd195d", "ee57e1e6-d9b6-5238-9dd3-519652f8145a",
    } },
    Cloak = { parent = "a1978b4d-3d93-49ec-9a8b-d19171ed35d5", stat = "ARM_Cloak", ids = {
        "de8bf7ca-a437-5149-b70b-a3946e07f21e", "b5d97517-6ed4-5330-b18b-6a7ccd035cbd", "dde895e0-dfed-5981-a9ab-52c8c5b491a0", "6907fa5c-3067-5109-9cbe-affdbd4a5e35",
        "f7348107-d76a-5def-aae1-670447c51592", "004e3c58-2641-5857-88e7-fbe8fe10bc49", "bb295e8c-3cf2-58f1-818a-683257b558f4", "3789777c-159a-5be0-b3bd-ea21c32dbaf6",
        "f64eabfa-6921-5f08-b73f-f80758d5a7c9", "828bde23-20ac-5211-83aa-176264eb3567", "6302ed0a-e3cf-5cff-b822-e9ab5be8f61d", "221375e3-05f3-54c2-8f86-c1cedcecf313",
        "525adb5d-0704-5c2c-9d61-fc93c4d55474", "021becf6-15cf-5497-9b2b-5ae8bf1c00fa", "9d646e39-d625-5f77-a1a2-60cccdd979a1", "5db6c472-620b-55ce-a5fd-4cc3d4cc3fb7",
        "99d98015-a4c9-5127-b42b-21c60ef825d5", "595610af-f8a8-550a-96c4-db7a59a1627c", "8ae780ff-0514-52d1-ab3d-c07ff42c1edc", "4fb3f0dd-04e3-5a5a-9911-23b51234549e",
        "d7a628eb-b01a-50d7-97bc-c25ba58b852d", "7e62125c-ea1e-5d13-91ce-4b51223746a0", "37258858-0a0b-5aa9-a490-6a55fb7ea001", "eb4767b8-a945-5010-afdd-e48f1bdbbc85",
        "cc366a92-4112-5018-8e5e-be73bc269cc1", "7d0bfa96-a0e7-5d33-bd95-e88c4ec99a7e", "94bb63da-c5f9-513f-b460-9859008d5c55", "175e6acc-d7f7-5076-b9bd-9254931e08ae",
        "ddd74b02-f28f-5265-b084-525306e5fbb8", "672f3052-fc6f-50c4-8e27-33354a727746", "903162ce-c3f2-546e-8b64-2a1c26f6f182", "27f355bc-db37-573d-af9b-d0e1b10b1d86",
        "5d7c0e63-0304-5f5c-b355-bc63adacab72", "63d4141a-c4c7-52a8-a0d4-ae508ab1abb8", "771250d9-c6f1-5310-b127-4cd3f5ad4342", "a101bf1f-ad22-5b54-8cd9-2e46e1c19044",
        "554af116-7d7f-58fa-a9d6-780e16317452", "6246f933-4e47-5f8d-ab29-378ef81d4e71", "788f8991-86a4-5f45-b8d5-8030651b806c", "b7b8163a-5205-50fd-bf98-8d10a5c278c5",
        "8c340796-86a1-5ec4-b666-8c16311aa258", "5379ae4d-54b8-5b6c-b7c3-a43ffd34c16c", "43a0e415-03dc-5cd7-83af-84fc63d82621", "a9e82ea3-1d0b-59a3-bd2b-f823bb356859",
        "b44b19e7-ebbc-5dac-96b2-4e5930ad3646", "cf3c5bd9-6a88-5ff8-80bf-33af03bea04d", "2700fafb-82bd-5e1a-935e-8ae02eb46fee", "46631eba-faf2-52b0-a890-04ac24963f1b",
        "dc69dde0-9cff-5480-9441-7b2e3b61f424", "c17989bc-a2ea-55aa-8706-d4aadfcbd861", "8de8f868-302c-51da-a418-fe445855a7e2", "302ec061-2881-56b1-8f4a-0f522caa64ba",
        "49fe259c-5a99-59fc-8e32-c3819819690c", "af688901-b935-5cea-862f-eff81c1f1db4", "597b0dda-b3b9-5405-83d8-12f25ff8292e", "2c846848-d561-55bc-8a42-f76238e10bda",
        "05fe8770-72e3-5ba1-ae39-4ff9bc3ead5c", "5a6ddab6-30a2-5ea0-ab50-21dc623bf118", "a371b3c3-8918-5830-a8bc-ffbfbe5000e9", "e154a075-219e-5c9b-bd24-b4d007d66edc",
        "bde75dbf-78cf-5cee-8726-0e88a6cf3120", "534437c2-f982-5139-a0b0-1d680f598053", "fbf50f39-2051-5638-a857-f7111fd6d4c0", "2c77b233-b434-5ef9-b4b6-adad78134f10",
        "595f0a4b-6805-5d93-95a2-d6dd98479e87", "3029996c-c030-590a-bb44-12045aa81f22", "58194e4f-33d6-5d60-86e3-18ec231f3c07", "379e59ce-8bc4-58de-8e2c-d681fa8ce19f",
        "8547fe9d-fbaa-5a75-9e95-257098b57284", "d3507a06-e12c-5333-8934-c41a3999654d", "205b5768-35d9-531c-a061-a20575a7ac8c", "8011bd80-22ef-5740-80af-737166fa9807",
        "a532f596-d6eb-57a1-8582-1338760ce8cb", "a3a6ad19-b863-52d7-ac63-59787b1eba98", "18529b46-740a-51f7-ab83-bbdb7cff4a56", "1708b922-0a76-5bd0-97ad-c634d7d5636d",
        "3a4258f5-95fe-50e8-8fa0-8d95dc33065b", "61c43ff3-101a-59f9-b165-fe8ec2e1d45b", "edbee3e2-1815-5372-a96b-51473ee3289b", "14fa9ec6-0368-5ae4-9ac1-edf3255eb6cf",
        "a22ac6d9-c32c-50b8-9616-0a26664c0256", "e5caa470-213e-573f-b8ac-75505a96d588", "fdf5bdef-0322-5406-9e7b-37ed33fae8c5", "ce710366-2c01-59a0-948d-2cba9eec9027",
        "0aaad1e6-5dc0-5b1f-bc35-88fe75b4de37", "31f6bc08-c6d6-5f80-bf8a-7ca3f9bd8fa7", "0c3807f8-46bf-5ac0-ac80-31c60eab667e", "cca8f7ae-ac5b-5420-9525-35861fd7fdd6",
        "12e18798-dbbd-5add-a855-f965df92787f", "1c9b1cc4-b0db-59f0-8663-8f686f9b0707", "5554c9b2-569a-56ef-b566-51e21d1b5377", "38b882dd-02fd-5717-af63-473b44b70c46",
        "d42d0f39-305a-5940-887c-8f8e503142e6", "fd3b7501-ee76-5730-aabe-3c71395204e2", "693408ad-1772-5ab6-b002-0e501a7962c3", "f8f3d91d-75b0-5ec6-a744-5c8cd0b2375b",
    } },
}

LookItems.SLOTS = {
    { visual = "Body", equip = "Breast" },
    { visual = "Footwear", equip = "Boots" },
    { visual = "Gloves", equip = "Gloves" },
    { visual = "Underwear", equip = "Underwear" },
    { visual = "Cloak", equip = "Cloak" },
}

function LookItems.key(guid)
    if guid == nil then return nil end
    local text = string.lower(tostring(guid))
    return string.match(text, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$") or text
end

-- PersistentVars (per save): Claims[templateId] = {Slot, Visuals, Race, Stats,
-- Key, BodyLooks}; Items[itemKey] = {Item, Template, Slot, Corpse, Taken};
-- Corpses[corpseKey] = {Done, Covered, Made}.
function LookItems.store()
    PersistentVars.IMNSEP_Look = PersistentVars.IMNSEP_Look or {}
    local st = PersistentVars.IMNSEP_Look
    st.Claims = st.Claims or {}
    st.Items = st.Items or {}
    st.Corpses = st.Corpses or {}
    return st
end

function LookItems.equipSlotOf(visualSlot)
    for _, slot in ipairs(LookItems.SLOTS) do
        if slot.visual == visualSlot then return slot.equip end
    end
end

function LookItems.rootTemplate(id)
    if id == nil then return nil end
    local ok, template = pcall(function() return Ext.Template.GetRootTemplate(id) end)
    if ok then return template end
end

function LookItems.copyList(list)
    local out = {}
    pcall(function() for _, v in pairs(list) do out[#out + 1] = tostring(v) end end)
    return out
end

function LookItems.exists(item)
    if item == nil then return false end
    local ok, result = pcall(function() return Osi.Exists(item) end)
    return ok and result == 1
end

-- Body types (equipment races) a plain item has a worn look for.
function LookItems.parentBodyTypes(slotName)
    local keys = {}
    local pool = LookItems.POOL[slotName]
    local parent = pool and LookItems.rootTemplate(pool.parent) or nil
    pcall(function()
        for raceKey, _ in pairs(parent.Equipment.Visuals) do keys[#keys + 1] = string.lower(tostring(raceKey)) end
    end)
    return keys
end

-- [template id] = slot, for the look templates this copy looks after: the
-- pool (the standalone's job when it is installed as well) and the ones its
-- host no longer uses.
function LookItems.managed()
    if LookItems.managedIds == nil then
        local ids = {}
        if not (HOSTED and HOST.StandaloneLoaded == true) then
            for slotName, pool in pairs(LookItems.POOL) do
                for _, id in ipairs(pool.ids) do ids[id] = slotName end
            end
        end
        if type(HOST.RetiredLookTemplates) == "table" then
            for slotName, list in pairs(HOST.RetiredLookTemplates) do
                for _, id in ipairs(list) do ids[id] = slotName end
            end
        end
        LookItems.managedIds = ids
    end
    return LookItems.managedIds
end

-- Every look template there is, as a set of ids.
function LookItems.ownIds()
    local own = {}
    for _, pool in pairs(LookItems.POOL) do
        for _, id in ipairs(pool.ids) do own[id] = true end
    end
    for id, _ in pairs(LookItems.managed()) do own[id] = true end
    return own
end

-- With this mod and apcs_RestSystem both installed, each copy keeps its own
-- list of outfits on the same templates. The other copy's list: what is on it
-- is left alone here.
function LookItems.otherClaims()
    local names = {}
    if not HOSTED then
        names = REST_SYSTEM_MOD_TABLES
    elseif HOST.StandaloneLoaded == true then
        names = { "IMNSEP" }
    end
    for _, name in ipairs(names) do
        local claims = nil
        pcall(function() claims = Mods[name].PersistentVars.IMNSEP_Look.Claims end)
        if type(claims) == "table" then return claims end
    end
    return {}
end

-- [body type] = pieces: the worn look of the plain item a slot's templates
-- are based on.
function LookItems.plainLook(slotName)
    local looks = {}
    local pool = LookItems.POOL[slotName]
    local parent = pool and LookItems.rootTemplate(pool.parent) or nil
    pcall(function()
        for raceKey, list in pairs(parent.Equipment.Visuals) do
            local pieces = LookItems.copyList(list)
            if #pieces > 0 then looks[string.lower(tostring(raceKey))] = pieces end
        end
    end)
    return looks
end

-- Makes `looks` ([body type] = pieces) what a template shows when worn. A
-- body type it has from what it showed before, and that `looks` doesn't know,
-- gets the pieces for human women (mods that add a body type of their own to
-- every item, like ClothMorphRuntime, start from that one) or else `spare`:
-- no body type keeps another outfit's pieces. A template that shows `looks`
-- already is left as it is.
LookItems.HUMAN_WOMAN = "71180b76-5752-4a97-b71f-911a69197f58"
function LookItems.writeLook(template, looks, spare)
    local visuals = template.Equipment.Visuals
    local same = true
    for key, list in pairs(looks) do
        if table.concat(LookItems.copyList(visuals[key]), ",") ~= table.concat(LookItems.copyList(list), ",") then
            same = false
            break
        end
    end
    if same then return end

    local others = {}
    for raceKey, _ in pairs(visuals) do
        if looks[string.lower(tostring(raceKey))] == nil then others[#others + 1] = raceKey end
    end
    for key, list in pairs(looks) do visuals[key] = LookItems.copyList(list) end
    spare = looks[LookItems.HUMAN_WOMAN] or spare
    if spare ~= nil then
        for _, raceKey in ipairs(others) do visuals[raceKey] = LookItems.copyList(spare) end
    end
end

-- A template no outfit is on: the plain item's look, no stats.
function LookItems.rest(templateId, plainLook)
    local template = LookItems.rootTemplate(templateId)
    if template == nil then return false end
    local ok = pcall(function()
        template.Stats = ""
        LookItems.writeLook(template, plainLook)
    end)
    return ok and next(plainLook) ~= nil
end

function LookItems.restAll(reason)
    local st, others = LookItems.store(), LookItems.otherClaims()
    local plainLooks, done, failed = {}, 0, 0
    for templateId, slotName in pairs(LookItems.managed()) do
        if st.Claims[templateId] == nil and others[templateId] == nil then
            plainLooks[slotName] = plainLooks[slotName] or LookItems.plainLook(slotName)
            if LookItems.rest(templateId, plainLooks[slotName]) then done = done + 1 else failed = failed + 1 end
        end
    end
    Log(string.format("LookTemplatesUnused reason=%s plain=%s failed=%s", tostring(reason), tostring(done), tostring(failed)))
end

-- At SessionLoading: no stats on any of them yet, whatever the game loaded or
-- the last save left on them. The ones with an outfit get theirs back at
-- SessionLoaded (applyAll), when the save's data is there.
function LookItems.hideAll()
    for templateId, _ in pairs(LookItems.managed()) do
        local template = LookItems.rootTemplate(templateId)
        if template ~= nil then pcall(function() template.Stats = "" end) end
    end
end

-- [visual] = { {template, race}, ... } over every item template's worn looks,
-- except this mod's own look templates.
function LookItems.getWornIndex()
    if LookItems.wornIndex ~= nil then return LookItems.wornIndex end
    local index, own, entries = {}, LookItems.ownIds(), 0
    local okBuild, errBuild = pcall(function()
        for key, template in pairs(Ext.Template.GetAllRootTemplates()) do
            pcall(function()
                local lists = template.Equipment and template.Equipment.Visuals or nil
                if lists == nil then return end
                local templateId = tostring(template.Id or key)
                if own[templateId] then return end
                for raceKey, list in pairs(lists) do
                    for _, vr in pairs(list) do
                        local v = tostring(vr)
                        index[v] = index[v] or {}
                        table.insert(index[v], { template = templateId, race = tostring(raceKey) })
                        entries = entries + 1
                    end
                end
            end)
        end
    end)
    Log(string.format("LookWornIndexBuilt ok=%s entries=%s err=%s", tostring(okBuild), tostring(entries), tostring(errBuild)))
    LookItems.wornIndex = index
    return index
end

-- The same garment for every body type, from an item that wears `visual`
-- (as its only piece and on the owner's body type, when possible).
function LookItems.perBodyVersions(visual, ownerRace)
    local best, bestScore = nil, -1
    for _, hit in ipairs(LookItems.getWornIndex()[tostring(visual)] or {}) do
        local template = LookItems.rootTemplate(hit.template)
        local list = nil
        pcall(function() list = LookItems.copyList(template.Equipment.Visuals[hit.race]) end)
        if list ~= nil and #list > 0 then
            local score = (#list == 1 and 2 or 0) + ((ownerRace ~= nil and string.lower(hit.race) == ownerRace) and 1 or 0)
            if score > bestScore then best, bestScore = { hit = hit, list = list, template = template }, score end
        end
    end
    if best == nil then return nil, nil end
    local position = 1
    for i, v in ipairs(best.list) do if v == tostring(visual) then position = i end end
    local versions = {}
    pcall(function()
        for raceKey, list in pairs(best.template.Equipment.Visuals) do
            local l = LookItems.copyList(list)
            if #l == #best.list and l[position] ~= nil then
                versions[string.lower(tostring(raceKey))] = l[position]
            elseif #l == 1 then
                versions[string.lower(tostring(raceKey))] = l[1]
            end
        end
    end)
    return versions, best.hit.template
end

function LookItems.buildBodyLooks(claim)
    local ownerRace = claim.Race
    local versionsOf, bodyTypes, seen = {}, {}, {}
    local function addBody(key) if key ~= nil and not seen[key] then seen[key] = true; bodyTypes[#bodyTypes + 1] = key end end
    for _, key in ipairs(LookItems.parentBodyTypes(claim.Slot)) do addBody(key) end
    addBody(ownerRace)
    for i, vr in ipairs(claim.Visuals or {}) do
        local versions, source = LookItems.perBodyVersions(vr, ownerRace)
        versionsOf[i] = versions
        local count = 0
        for key, _ in pairs(versions or {}) do addBody(key); count = count + 1 end
        Log(string.format("LookPieceVersions slot=%s visual=%s bodyTypes=%s sourceTemplate=%s",
            tostring(claim.Slot), tostring(vr), tostring(count), tostring(source)))
    end
    local looks = {}
    for _, key in ipairs(bodyTypes) do
        local list = {}
        for i, vr in ipairs(claim.Visuals or {}) do
            if key == ownerRace then
                list[#list + 1] = vr
            else
                list[#list + 1] = (versionsOf[i] and versionsOf[i][key]) or vr
            end
        end
        looks[key] = list
    end
    return looks
end

-- Writes a claimed template's worn look (every body type) and stats: the
-- outfit's, or the plain item's (claim.Plain, see adoptStrays).
-- Returns lookOk, statsOk.
function LookItems.applyTemplate(templateId, claim)
    local template = LookItems.rootTemplate(templateId)
    if template == nil then
        Log(string.format("LookTemplateMissing template=%s (was the .pak rebuilt with IMNSEP_Look.lsf?)", tostring(templateId)))
        return false, false
    end
    local looks = nil
    if claim.Plain then
        looks = LookItems.plainLook(claim.Slot)
    else
        if claim.BodyLooks == nil then claim.BodyLooks = LookItems.buildBodyLooks(claim) end
        looks = claim.BodyLooks
    end
    local okLook, errLook = pcall(function() LookItems.writeLook(template, looks, claim.Visuals) end)
    local readBack = 0
    pcall(function()
        if claim.Race ~= nil then
            readBack = #template.Equipment.Visuals[claim.Race]
        else
            for _, list in pairs(template.Equipment.Visuals) do readBack = #list; break end
        end
    end)
    local pool = LookItems.POOL[claim.Slot]
    local wantedStats = claim.Stats or (pool and pool.stat) or nil
    local statsOk = true
    if wantedStats ~= nil then
        pcall(function() template.Stats = wantedStats end)
        local now = nil
        pcall(function() now = tostring(template.Stats) end)
        statsOk = now == wantedStats
    end
    local lookOk = okLook and readBack > 0
    if not lookOk or not statsOk then
        Log(string.format("LookTemplateWriteFailed template=%s slot=%s lookOk=%s statsOk=%s err=%s",
            tostring(templateId), tostring(claim.Slot), tostring(lookOk), tostring(statsOk), tostring(errLook)))
    end
    return lookOk, statsOk
end

-- One template per distinct outfit (slot + stats + body type + pieces).
function LookItems.claim(slotName, visuals, race, stats)
    local st = LookItems.store()
    local key = table.concat({ slotName, stats or "", race or "", table.concat(visuals, ",") }, "|")
    for templateId, claim in pairs(st.Claims) do
        if claim.Key == key then return templateId, claim end
    end
    local pool = LookItems.POOL[slotName]
    local others = LookItems.otherClaims()
    local function firstFree()
        for _, templateId in ipairs(pool and pool.ids or {}) do
            if st.Claims[templateId] == nil and others[templateId] == nil then
                st.Claims[templateId] = { Key = key, Slot = slotName, Visuals = visuals, Race = race, Stats = stats }
                return templateId, st.Claims[templateId]
            end
        end
    end
    local templateId, claim = firstFree()
    if templateId == nil then
        -- The pool is full: only now are templates whose items can't be found
        -- freed (2026-11-26). This used to happen after every load, where an
        -- item in a corpse in another region or in camp storage looks missing:
        -- its template was then reused for another outfit, so the old item
        -- took that look and same-template items stacked.
        LookItems.prune(slotName)
        templateId, claim = firstFree()
    end
    if templateId ~= nil then
        return templateId, claim
    end
    Log(string.format("LookTemplatePoolFull slot=%s size=%s", tostring(slotName), tostring(pool and #pool.ids or 0)))
end

-- The clothing baked into a character's look, per clothing slot, read from
-- this mod's own backup of the look when one exists (a shared look may
-- already have been stripped by another corpse) and live otherwise.
-- "Default" pieces (bare hands/feet) are not clothing.
function LookItems.originalClothing(entity)
    local out = {}
    if entity == nil then return out end
    local vrid = GetVisualResourceId(entity)
    local entries = nil
    if vrid ~= nil and visualSessionBackups[vrid] and visualSessionBackups[vrid].entries then
        entries = visualSessionBackups[vrid].entries
    end
    if entries == nil and vrid ~= nil then
        local backups = LoadVisualDiskBackups()
        local saved = backups.Resources and backups.Resources[tostring(vrid)] or nil
        if saved and type(saved.Entries) == "table" then entries = saved.Entries end
    end
    if entries == nil then entries = GetCharacterVisualSlots(entity) end
    if entries == nil then return out end
    local seen = {}
    pcall(function()
        for _, entry in pairs(entries) do
            local slot, vr = entry.Slot, entry.VisualResource
            -- (A genital a recruit clone's look wears in a Body slot isn't clothing.)
            if slot ~= nil and BODY_VISUAL_SLOTS[slot] and vr ~= nil and vr ~= "" and not seen[tostring(vr)]
                and not IsGenitalVisual(vr) then
                if GetVisualResourceDisplayName(vr) ~= "Default" then
                    seen[tostring(vr)] = true
                    out[slot] = out[slot] or {}
                    table.insert(out[slot], tostring(vr))
                end
            end
        end
    end)
    for _, list in pairs(out) do table.sort(list) end
    return out
end

function LookItems.bodyTypeOf(entity)
    local race = nil
    pcall(function() race = string.lower(tostring(entity.ServerCharacter.Template.EquipmentRace)) end)
    if race == "" or race == "00000000-0000-0000-0000-000000000000" then race = nil end
    return race
end

-- First loot attempt on a dead playable-race corpse: put its look items in
-- its loot.
function LookItems.onLootRequested(looter, corpse)
    if not IsDeadCharacter(corpse) then return end
    local st = LookItems.store()
    local corpseKey = LookItems.key(corpse)
    if st.Corpses[corpseKey] ~= nil then return end
    -- An apcs_RestSystem recruit's clothes are already its own look items.
    if RestSystem.leaves(corpse, "look items") then return end
    if IsChildCharacter(corpse) or not IsStrippableCreature(corpse) then
        st.Corpses[corpseKey] = { Done = true, Covered = false, Made = 0 }
        return
    end
    local entity = SafeEntity(corpse)
    if entity == nil then return end

    local clothing = LookItems.originalClothing(entity)
    local stripped = GetStrippedSlots(corpse) or {}
    local race = LookItems.bodyTypeOf(entity)
    local made, covered, report = 0, true, {}
    for _, slot in ipairs(LookItems.SLOTS) do
        local visuals = clothing[slot.visual]
        if visuals ~= nil and #visuals > 0 and not stripped[slot.visual] then
            local real = GetEquippedItemSafe(corpse, slot.equip)
            local stats = nil
            if real ~= nil then
                local okStats, statName = pcall(function() return Osi.GetStatString(real) end)
                local okStory, story = pcall(function() return Osi.IsStoryItem(real) end)
                if okStats and type(statName) == "string" and statName ~= "" and not (okStory and story == 1) then
                    stats = statName
                end
            end
            local templateId, claim = LookItems.claim(slot.visual, visuals, race, stats)
            local lookOk, statsOk = false, false
            if templateId ~= nil then lookOk, statsOk = LookItems.applyTemplate(templateId, claim) end
            if not lookOk then
                covered = false
            else
                table.insert(LookItems.pending, { template = LookItems.key(templateId), holder = corpseKey, slot = slot.visual, corpse = corpse })
                local okAdd = pcall(function() Osi.TemplateAddTo(templateId, corpse, 1, 0) end)
                if okAdd then
                    made = made + 1
                    local replaced = false
                    if real ~= nil and stats ~= nil and statsOk then
                        replaced = pcall(function() Osi.RequestDelete(real) end)
                    end
                    report[#report + 1] = slot.visual .. (replaced and ("(replaces " .. tostring(stats) .. ")") or "")
                else
                    covered = false
                end
            end
        end
    end
    st.Corpses[corpseKey] = { Done = true, Covered = covered, Made = made }
    Log(string.format("LookItemsAddedToCorpse char=%s looter=%s made=%s covered=%s slots=%s bodyType=%s",
        tostring(corpse), tostring(looter), tostring(made), tostring(covered), table.concat(report, ","), tostring(race)))
end

-- Something else handed out a template no outfit is on (a kept list of item
-- ids, an id typed into a cheat menu). It has no stats, so it couldn't be
-- worn: the holder gets the plain item it is based on instead.
function LookItems.replaceHandedOut(templateKey, item, holder)
    local slotName = LookItems.managed()[templateKey]
    if slotName == nil or LookItems.store().Claims[templateKey] ~= nil
        or LookItems.otherClaims()[templateKey] ~= nil then return end
    local amount = 1
    pcall(function() amount = math.max(1, tonumber((Osi.GetStackAmount(item))) or 1) end)
    local okAdd = pcall(function() Osi.TemplateAddTo(LookItems.POOL[slotName].parent, holder, amount, 0) end)
    if okAdd then pcall(function() Osi.RequestDelete(item) end) end
    Log(string.format("UnusedLookTemplateHandedOut slot=%s item=%s holder=%s replacedWithPlainItem=%s amount=%s",
        tostring(slotName), tostring(item), tostring(holder), tostring(okAdd), tostring(amount)))
end

-- TemplateAddTo gives no item GUID; this event does.
function LookItems.onTemplateAddedTo(template, item, holder)
    local templateKey, holderKey = LookItems.key(template), LookItems.key(holder)
    for i, wanted in ipairs(LookItems.pending) do
        if wanted.template == templateKey and wanted.holder == holderKey then
            table.remove(LookItems.pending, i)
            LookItems.store().Items[LookItems.key(item)] = {
                Item = item, Template = templateKey, Slot = wanted.slot, Corpse = wanted.corpse,
            }
            return
        end
    end
    LookItems.replaceHandedOut(templateKey, item, holder)
end

-- A look item leaving its corpse strips that piece from the corpse.
function LookItems.onRemovedFrom(item, holder)
    local record = LookItems.store().Items[LookItems.key(item)]
    if record == nil or record.Taken or record.Corpse == nil then return end
    if LookItems.key(holder) ~= LookItems.key(record.Corpse) then return end
    record.Taken = true
    local stripped = StripDestroyedSlotVisual(record.Corpse, record.Slot, "look_item_taken")
    if not stripped and not RestSystem.ownsCharacter(record.Corpse) then
        -- The look may already be bare (shared with an earlier corpse); still
        -- record it so a reload, which restores shared looks, re-strips it.
        -- (Not for an apcs_RestSystem recruit: their look is the Rest System's.)
        MergeStrippedSlots(record.Corpse, { [record.Slot] = true })
    end
    Log(string.format("LookItemTakenFromCorpse char=%s slot=%s item=%s stripped=%s",
        tostring(record.Corpse), tostring(record.Slot), tostring(item), tostring(stripped)))
end

-- Whether a corpse's clothes are all handled by look items (the old
-- full-loot auto-strip then has nothing to do).
function LookItems.coversCorpse(char)
    local entry = LookItems.store().Corpses[LookItems.key(char)]
    return entry ~= nil and entry.Covered == true and (entry.Made or 0) > 0
end

function LookItems.applyAll(reason)
    local applied, failed = 0, 0
    for templateId, claim in pairs(LookItems.store().Claims) do
        local lookOk = LookItems.applyTemplate(templateId, claim)
        if lookOk then applied = applied + 1 else failed = failed + 1 end
    end
    if applied + failed > 0 then
        Log(string.format("LookTemplatesApplied reason=%s applied=%s failed=%s", tostring(reason), tostring(applied), tostring(failed)))
    end
end

-- Forgets items that no longer exist and frees templates nobody uses. Only
-- run by LookItems.claim when slotName's pool is full, and only for that
-- slot: other slots' items and templates are left alone. A template given
-- out moments ago whose item isn't recorded yet (LookItems.pending: the
-- TemplateAddedTo event comes later) is kept.
function LookItems.prune(slotName)
    local st = LookItems.store()
    local live = {}
    for _, wanted in ipairs(LookItems.pending or {}) do
        if wanted.template ~= nil then live[wanted.template] = true end
    end
    for key, record in pairs(st.Items) do
        if slotName ~= nil and record.Slot ~= slotName then
            live[record.Template] = true
        elseif LookItems.exists(record.Item) then
            live[record.Template] = true
        else
            st.Items[key] = nil
        end
    end
    local freed, others = 0, LookItems.otherClaims()
    for templateId, claim in pairs(st.Claims) do
        if (slotName == nil or claim.Slot == slotName) and not live[LookItems.key(templateId)] then
            st.Claims[templateId] = nil
            if others[templateId] == nil then LookItems.rest(templateId, LookItems.plainLook(claim.Slot)) end
            freed = freed + 1
        end
    end
    if freed > 0 then
        Log(string.format("LookTemplatesFreed slot=%s count=%s", tostring(slotName or "all"), tostring(freed)))
    end
end

-- Worn look items are put on again once after a load so the wearer is
-- redrawn with the look written this session.
function LookItems.refreshWorn()
    for _, record in pairs(LookItems.store().Items) do
        if LookItems.exists(record.Item) then
            local holder = nil
            pcall(function() holder = Osi.GetInventoryOwner(record.Item) end)
            local equipSlot = LookItems.equipSlotOf(record.Slot)
            if holder ~= nil and equipSlot ~= nil
                and LookItems.key(GetEquippedItemSafe(holder, equipSlot)) == LookItems.key(record.Item) then
                local item = record.Item
                pcall(function() Osi.Unequip(holder, item) end)
                Ext.Timer.WaitFor(400, function()
                    pcall(function() Osi.Equip(holder, item, 1, 0, 0) end)
                end)
            end
        end
    end
end

-- Items something else made from these templates that are already in the save.
-- A copy of an outfit keeps it. An item from a template no outfit is on makes
-- that a plain template (Claims[id].Plain), with the plain item's look and
-- stats: the item becomes an ordinary robe, pair of boots and so on where it
-- is, and no outfit is put on its template while it exists.
-- (withoutStats in the log line should be 0: an item keeps the stats it was
-- saved with, also when its template has none.)
local function itemTemplateId(entity)
    return entity.ServerItem.Template.Id
end
function LookItems.adoptStrays(reason)
    local entities = Ext.Entity.GetAllEntitiesWithComponent("ServerItem")
    local st, managed, others = LookItems.store(), LookItems.managed(), LookItems.otherClaims()
    local items, templates, withoutStats = 0, 0, 0
    for _, entity in pairs(entities or {}) do
        local okId, templateId = pcall(itemTemplateId, entity)
        local slotName = okId and templateId ~= nil and managed[templateId] or nil
        local guid = slotName ~= nil and others[templateId] == nil and GetEntityGuid(entity) or nil
        if guid ~= nil then
            if st.Claims[templateId] == nil then
                st.Claims[templateId] = { Key = "plain|" .. templateId, Slot = slotName, Plain = true }
                LookItems.applyTemplate(templateId, st.Claims[templateId])
                templates = templates + 1
            end
            if st.Items[LookItems.key(guid)] == nil then
                st.Items[LookItems.key(guid)] = { Item = guid, Template = templateId, Slot = slotName }
                items = items + 1
                local okStats, statName = pcall(function() return Osi.GetStatString(guid) end)
                if not okStats or statName == nil or statName == "" then withoutStats = withoutStats + 1 end
            end
        end
    end
    if items + templates > 0 then
        Log(string.format("LookStraysFound reason=%s items=%s templatesMadePlain=%s withoutStats=%s",
            tostring(reason), tostring(items), tostring(templates), tostring(withoutStats)))
    end
end

-- Strip spell: look items dropped next to the character instead of
-- visual-matched or generic items. Returns the set of slots handled.
function LookItems.dropNear(char, clothing)
    local handled = {}
    local entity = SafeEntity(char)
    if entity == nil or type(clothing) ~= "table" then return handled end
    local race = LookItems.bodyTypeOf(entity)
    local index = 0
    for _, slot in ipairs(LookItems.SLOTS) do
        local visuals = clothing[slot.visual]
        if visuals ~= nil and #visuals > 0 then
            local templateId, claim = LookItems.claim(slot.visual, visuals, race, nil)
            if templateId ~= nil and LookItems.applyTemplate(templateId, claim) then
                index = index + 1
                local okSpawn, item = SpawnItemNearCharacter(char, templateId, index)
                if okSpawn and item ~= nil then
                    LookItems.store().Items[LookItems.key(item)] = {
                        Item = item, Template = LookItems.key(templateId), Slot = slot.visual, Taken = true,
                    }
                    handled[slot.visual] = true
                end
            end
        end
    end
    Log(string.format("LookItemsDroppedNearCharacter char=%s count=%s", tostring(char), tostring(index)))
    return handled
end

-- apcs_RestSystem's recruit clones (IMNSEP.GiveLookItems): the clothes taken
-- out of the NPC's look, as look items put straight into the holder's (the
-- clone's) inventory, like a looted corpse's. No corpse is recorded, so
-- taking them off strips nothing. Returns how many were made and their slots.
function LookItems.giveTo(holder, clothing, race)
    local made, slots = 0, {}
    if holder == nil or holder == "" or type(clothing) ~= "table" then return made, slots end
    local holderKey = LookItems.key(holder)
    for _, slot in ipairs(LookItems.SLOTS) do
        local visuals = clothing[slot.visual]
        if visuals ~= nil and #visuals > 0 then
            local templateId, claim = LookItems.claim(slot.visual, visuals, race, nil)
            local lookOk = false
            if templateId ~= nil then lookOk = LookItems.applyTemplate(templateId, claim) end
            if lookOk then
                table.insert(LookItems.pending, { template = LookItems.key(templateId), holder = holderKey, slot = slot.visual })
                local okAdd = pcall(function() Osi.TemplateAddTo(templateId, holder, 1, 0) end)
                if okAdd then
                    made = made + 1
                    slots[#slots + 1] = slot.visual
                end
            end
        end
    end
    return made, slots
end

-- Public integration point for other mods you author (Damage_Destruction,
-- specifically) to call directly the moment they actually destroy an
-- equipped item -- character and slot are passed straight in, since the
-- caller already knows both for certain at that point. This replaces an
-- earlier design that listened globally for the vanilla Equipped/Unequipped
-- events across every character in the game and guessed at what happened;
-- calling this directly is far cheaper (no listener runs for the vast
-- majority of equip/unequip activity in the world that has nothing to do
-- with destruction) and needs no guessing (no wait-then-verify timer).
--
-- equipSlot uses the same slot names Osi.GetEquippedItem/EQUIP_SLOTS use
-- ("Breast", "Boots", "Gloves", "Cloak", "Underwear", etc.) -- slots with no
-- baked-visual equivalent (Helmet, weapons, rings, ...) are silently
-- ignored, so it's safe to call this for every destroyed item regardless
-- of slot without pre-filtering on the caller's side.
--
-- Wrapped in its own pcall so a bad argument from the caller can never
-- propagate an error back into Damage_Destruction's own code.
IMNSEP = IMNSEP or {}

function IMNSEP.OnItemDestroyed(character, equipSlot)
    local ok, err = pcall(function()
        if not lootFeaturesOn() or not IsCharacterGuid(character) then
            return
        end

        local visualSlot = EQUIP_SLOT_TO_VISUAL_SLOT[equipSlot]
        if not visualSlot then
            return
        end

        StripDestroyedSlotVisual(character, visualSlot, "damage_destruction_direct")
    end)

    if not ok then
        Log(string.format(
            "IMNSEP.OnItemDestroyed error character=%s equipSlot=%s err=%s",
            tostring(character), tostring(equipSlot), tostring(err)
        ))
    end
end

-- Second integration point: Damage_Destruction calls this when a death
-- *would* have destroyed equipment but there was nothing destructible to
-- report item-by-item (e.g. someone burned to death wearing nothing, so
-- OnItemDestroyed never fires). Strips the baked layer for every clothing
-- slot that has NO real item equipped right now -- an empty slot means the
-- only thing covering it is the fake baked visual, which the destruction
-- would have burned away too. Slots still holding a real item (e.g. an
-- immune one) are left alone. Same playable-race gate and persistence
-- ledger as OnItemDestroyed, via StripDestroyedSlotVisual.
function IMNSEP.OnDestructionTriggered(character)
    local ok, err = pcall(function()
        if not lootFeaturesOn() or not IsCharacterGuid(character) then
            return
        end

        local stripped = 0
        for equipSlot, visualSlot in pairs(EQUIP_SLOT_TO_VISUAL_SLOT) do
            if GetEquippedItemSafe(character, equipSlot) == nil then
                if StripDestroyedSlotVisual(character, visualSlot, "destruction_triggered_no_item") then
                    stripped = stripped + 1
                end
            end
        end

        Log(string.format(
            "DestructionTriggeredStrip char=%s slotsStripped=%s",
            tostring(character), tostring(stripped)
        ))
    end)

    if not ok then
        Log(string.format(
            "IMNSEP.OnDestructionTriggered error character=%s err=%s",
            tostring(character), tostring(err)
        ))
    end
end

-- For apcs_RestSystem (the user's other mod), which finds this table at
-- Mods.IMNSEP.IMNSEP:
--   ApiVersion = 1                 its converted recruits are left to it (see RestSystem)
--   ResolveGenital(character)      the genital this mod gives that body: token, source
--   LeavesToRestSystem(character)  whether that character is one of those recruits
IMNSEP.ApiVersion = 1

function IMNSEP.ResolveGenital(character)
    local ok, token, source = pcall(function()
        local entity = SafeEntity(character)
        if not entity then
            return nil, nil
        end
        local genital, sourceKey = ResolveGenitalVisual(character, entity)
        return genital, sourceKey
    end)
    if ok then
        return token, source
    end
    return nil, nil
end

function IMNSEP.LeavesToRestSystem(character)
    return RestSystem.ownsCharacter(character)
end

-- ---------------------------------------------------------------------
-- Looks for apcs_RestSystem's recruit clones (2026-11-23; both homes, never
-- switched off)
-- ---------------------------------------------------------------------
-- A recruit clone is a player character transformed into an NPC's look
-- (apcs_RestSystem Shared/RecruitClone.lua), so it wears that NPC's
-- CharacterVisual: baked clothes and all, and NPC looks hide equipment
-- (ShowEquipmentVisuals off). StripLook takes every clothing piece out of
-- that look and shows equipment, backed up like every strip here so the look
-- is put back when another save loads. Everyone sharing the look loses those
-- clothes too, exactly as when a looted corpse that shares it is stripped.
-- The genital this mod picks for the look owner's body goes INTO that look,
-- in a Body slot the strip emptied: the clone's own creation record (where
-- this mod normally puts genitals) is hidden under the transform, which
-- ignores custom looks, and a visual override with this mod's ids showed
-- nothing (third test, 2026-11-23: its tables hold mesh ids, which the
-- override doesn't take). The wearer's creation record gets the same genital
-- as a "Private Parts" option instead of the one picked in character
-- creation, for whenever the transform is off. Restores take the genital out
-- of the look again (IsGenitalVisual).
--   IMNSEP.StripLookResource(visualId, opts)  the look only, by its id: works
--                                              before anyone is in the level.
--                                              opts.Genital: the genital mesh
--                                              to put in it
--   IMNSEP.StripLook(lookOwner, wearer, opts)  the look of lookOwner (the NPC)
--                                              with its genital, the wearer's
--                                              (the clone's) creation record,
--                                              both redrawn.
--                                              opts.Visual: the look's id when
--                                              lookOwner isn't around;
--                                              opts.GenitalVisual: the genital
--                                              mesh then;
--                                              opts.SkipGenital: the creation
--                                              record has it already
--   IMNSEP.RestoreLook(visualId)              that look back as backed up
--   IMNSEP.GiveLookItems(lookOwner, holder)   the clothes the strip took out of
--                                              lookOwner's look, as look items
--                                              in holder's inventory (call once;
--                                              the caller keeps track)
-- Each returns a table (StripLook / StripLookResource) or true/false.

-- The genital this mod picks for a character's body: its token from the
-- tables, the creation-screen option (Appearance) and the mesh (Visual).
local function ResolveGenitalParts(char, entity)
    local okResolve, token, source = pcall(function()
        return ResolveGenitalVisual(char, entity)
    end)
    if not okResolve or not token or token == "" then
        return nil
    end
    local parts = { Token = token, Source = source }
    local okCache, cache = pcall(BuildPrivatePartsCache)
    local byAppearance = okCache and cache and cache.byAppearance[tostring(token)] or nil
    local byVisual = okCache and cache and cache.byVisualResource[tostring(token)] or nil
    if byAppearance then
        parts.Appearance, parts.Visual = byAppearance.appearance, byAppearance.visual
    elseif byVisual then
        parts.Appearance, parts.Visual = byVisual.appearance, byVisual.visual
    else
        parts.Visual = token
    end
    if parts.Visual == nil or parts.Visual == "" then
        parts.Visual = token
    end
    return parts
end

function IMNSEP.StripLookResource(vrid, options)
    options = type(options) == "table" and options or {}
    local genital = options.Genital
    if genital == "" then
        genital = nil
    end
    local result = { Visual = vrid, Removed = 0, EquipmentShown = false, GenitalInLook = false }
    local ok, err = pcall(function()
        if not vrid or vrid == "" then
            result.Missing = true
            return
        end
        local okGet, visual = pcall(function()
            return Ext.Resource.Get(vrid, "CharacterVisual")
        end)
        if not okGet or not visual or not visual.VisualSet or not visual.VisualSet.Slots then
            result.Missing = true
            return
        end

        EnsureVisualBackupFor(vrid, visual)
        local genitalSlot = nil
        for index, entry in pairs(visual.VisualSet.Slots) do
            if entry and BODY_VISUAL_SLOTS[entry.Slot] and entry.VisualResource and entry.VisualResource ~= "" then
                if genital and entry.VisualResource == genital and genitalSlot == nil then
                    genitalSlot = index -- already there from an earlier strip
                else
                    entry.VisualResource = ""
                    result.Removed = result.Removed + 1
                end
            end
        end

        -- The genital into the first emptied Body slot (Underwear if there's none).
        if genital and genitalSlot == nil then
            for _, wanted in ipairs({ "Body", "Underwear" }) do
                for index, entry in pairs(visual.VisualSet.Slots) do
                    if genitalSlot == nil and entry and entry.Slot == wanted
                        and (entry.VisualResource == nil or entry.VisualResource == "") then
                        entry.VisualResource = genital
                        genitalSlot = index
                    end
                end
            end
        end
        if genital then
            placedGenitals[tostring(genital)] = true
        end
        result.GenitalInLook = genitalSlot ~= nil

        local before = visual.VisualSet.ShowEquipmentVisuals
        if before ~= true then
            RememberShowEquipment(vrid, before == true)
            visual.VisualSet.ShowEquipmentVisuals = true
            result.EquipmentShown = true
        end
    end)
    if not ok then
        result.Error = tostring(err)
    end

    Log(string.format(
        "CloneLookStripped visual=%s slotsRemoved=%s equipmentShownNow=%s genital=%s inLook=%s%s",
        tostring(vrid), tostring(result.Removed), tostring(result.EquipmentShown), tostring(genital),
        tostring(result.GenitalInLook),
        result.Missing and " missing=true" or (result.Error and (" error=" .. result.Error) or "")
    ))
    return result
end

function IMNSEP.StripLook(lookOwner, wearer, options)
    options = type(options) == "table" and options or {}
    local ownerEntity = nil
    if lookOwner and lookOwner ~= "" then
        ownerEntity = SafeEntity(lookOwner)
    end
    local vrid = ownerEntity and GetVisualResourceId(ownerEntity) or nil
    if not vrid or vrid == "" then
        vrid = options.Visual
    end

    local parts = ownerEntity and ResolveGenitalParts(lookOwner, ownerEntity) or nil
    if not parts and ownerEntity then
        Log(string.format("CloneGenitalNotResolved owner=%s", tostring(lookOwner)))
    end
    local genitalVisual = (parts and parts.Visual) or options.GenitalVisual

    local result = IMNSEP.StripLookResource(vrid, { Genital = genitalVisual })
    result.GenitalVisual = genitalVisual
    if parts then
        result.Genital, result.GenitalSource, result.GenitalAppearance = parts.Token, parts.Source, parts.Appearance
    end

    -- The wearer's own creation record: this genital instead of the one picked
    -- in character creation (hidden while transformed; shown without it).
    if wearer and wearer ~= "" and not options.SkipGenital and parts and parts.Appearance then
        local wearerEntity = SafeEntity(wearer)
        local cca = wearerEntity and EnsureCharacterCreationAppearance(wearerEntity) or nil
        if cca then
            local okRecord = pcall(function()
                RemoveCurrentPrivatePartsVisuals(wearerEntity)
                local visuals = {}
                if cca.Visuals then
                    for _, visualId in pairs(cca.Visuals) do
                        visuals[#visuals + 1] = visualId
                    end
                end
                visuals[#visuals + 1] = parts.Appearance
                cca.Visuals = visuals
            end)
            if okRecord then
                result.CreationRecordGenital = parts.Appearance
            end
            Log(string.format(
                "CloneCreationRecordGenital wearer=%s appearance=%s source=%s success=%s",
                tostring(wearer), tostring(parts.Appearance), tostring(parts.Source), tostring(okRecord)
            ))
        end
    end

    for _, character in ipairs({ wearer, lookOwner }) do
        local entity = character and character ~= "" and SafeEntity(character) or nil
        if entity then
            ReplicateVisuals(entity)
            pcall(function() Osi.RefreshAppearance(character) end)
        end
    end

    return result
end

function IMNSEP.RestoreLook(vrid)
    local restored = false
    pcall(function()
        if not vrid or vrid == "" then
            return
        end
        local okGet, visual = pcall(function()
            return Ext.Resource.Get(vrid, "CharacterVisual")
        end)
        if not okGet or not visual then
            return
        end
        local session = visualSessionBackups[vrid]
        local disk = LoadVisualDiskBackups().Resources[tostring(vrid)]
        local entries = (session and session.entries) or (disk and disk.Entries)
        local flag = session and session.showEquipment
        if flag == nil and disk then
            flag = disk.ShowEquipmentVisuals
        end
        local slotsBack = type(entries) == "table" and RestoreVisualSlotsFromBackup(visual, entries)
        local flagBack = RestoreShowEquipmentFromBackup(visual, flag)
        restored = (slotsBack or flagBack) and true or false
    end)
    Log(string.format("CloneLookRestored visual=%s restored=%s", tostring(vrid), tostring(restored)))
    return restored
end

-- The look owner's clothes (from the look's backup, so after the strip too)
-- as look items for its clone: the same look items a looted corpse gives,
-- straight into the holder's inventory, made for the look owner's body type.
function IMNSEP.GiveLookItems(lookOwner, holder)
    local result = { Made = 0, Slots = {} }
    local ok, err = pcall(function()
        local entity = lookOwner and lookOwner ~= "" and SafeEntity(lookOwner) or nil
        if entity == nil or holder == nil or holder == "" then
            result.Missing = true
            return
        end
        local clothing = LookItems.originalClothing(entity)
        local race = LookItems.bodyTypeOf(entity)
        result.Made, result.Slots = LookItems.giveTo(holder, clothing, race)
        result.BodyType = race
    end)
    if not ok then
        result.Error = tostring(err)
    end
    Log(string.format(
        "CloneLookItemsGiven owner=%s holder=%s made=%s slots=%s bodyType=%s%s",
        tostring(lookOwner), tostring(holder), tostring(result.Made), table.concat(result.Slots or {}, ","),
        tostring(result.BodyType), result.Missing and " missing=true" or (result.Error and (" error=" .. result.Error) or "")
    ))
    return result
end

-- Full-loot fallback (the name is historical; no prompt is ever shown):
-- once a corpse's inventory is empty, any baked clothing it still has is
-- stripped and handed to the looter as reconstructed items. Corpses whose
-- clothes all became look items are skipped -- taking those items is what
-- strips them (LookItems.onRemovedFrom).
MaybeBeginStripPrompt = function(char, looter, reason)
    if not IsDeadCharacter(char) then
        return false
    end

    if promptedCharacters[char] then
        return false
    end

    if RestSystem.leaves(char, "full-loot strip") then
        return false
    end

    if LookItems.coversCorpse(char) then
        promptedCharacters[char] = true
        Log(string.format("AutoStripSkippedLookItems char=%s reason=%s", tostring(char), tostring(reason)))
        return false
    end

    if IsChildCharacter(char) then
        promptedCharacters[char] = true
        return false
    end

    -- Already auto-stripped (or already went through the wizard, in an
    -- older save) -- don't do it again. Deliberately independent of
    -- GetStrippedSlots: a character whose gloves were destroyed mid-combat
    -- by Damage_Destruction has a stripped-slots entry but hasn't been
    -- through this path yet, and should still get the rest auto-stripped
    -- once fully looted.
    if IsWizardAsked(char) then
        promptedCharacters[char] = true
        Log(string.format("AutoStripSkippedAlreadyHandled char=%s reason=%s", tostring(char), tostring(reason)))
        return false
    end

    local entity = SafeEntity(char)
    if not entity then
        return false
    end

    if not IsStrippableCreature(char) then
        promptedCharacters[char] = true
        Log(string.format("AutoStripSkippedNotHumanoid char=%s reason=%s", tostring(char), tostring(reason)))
        return false
    end

    -- Whether to strip is decided by the UNFILTERED slot list: any baked
    -- clothing at all means strip. The stricter GetBakedFakeSlots (which
    -- drops "Default"-named resources) only decides which slots get an
    -- ITEM -- previously it gated the strip itself, so if its filter
    -- rejected every slot the corpse was silently left clothed.
    if not GetAllBakedBodySlots(entity) then
        promptedCharacters[char] = true
        Log(string.format("AutoStripSkippedNoBakedSlots char=%s reason=%s", tostring(char), tostring(reason)))
        return false
    end

    local bakedSlots = GetBakedFakeSlots(entity, char) or {}

    -- Only for a corpse someone actually looted (2026-11-26). With nobody
    -- recorded, ResolvePlayerForPrompt fell back to the host, who was handed
    -- the clothes of every corpse whose inventory merely was empty -- at a new
    -- game, on entering Act One, when recruiting: any item added anywhere ran
    -- this check for every corpse. The looter is whoever took an item from
    -- the corpse (HandleLootedFromDeadCharacter), or that container's owner.
    local player = nil
    if IsPlayerCharacter(looter) then
        player = looter
    elseif looter ~= nil then
        local okOwner, owner = pcall(function() return Osi.GetInventoryOwner(looter) end)
        if okOwner and IsPlayerCharacter(owner) then
            player = owner
        end
    end
    if not player then
        Log(string.format("AutoStripSkippedNotLooted char=%s looter=%s reason=%s", tostring(char), tostring(looter), tostring(reason)))
        return false
    end

    promptedCharacters[char] = true
    Log(string.format("AutoStripTriggered char=%s player=%s reason=%s", tostring(char), tostring(player), tostring(reason)))
    ApplyFullStripAndReconstruct(char, player, bakedSlots, reason)
    return true
end

-- options (the passes once the level is up, see OnLevelReady):
--   Redraw         redraw them even if they are bare already
--   OnlyIfChanged  leave them alone unless their clothes were back
local function ReapplySavedStrippedCharacter(char, trigger, options)
    options = options or {}
    if not IsCharacterGuid(char) then
        return false
    end

    -- This character has one or more baked slots already stripped -- via
    -- the interactive loot prompt, an instant Damage_Destruction reaction,
    -- or both. Reapply exactly that recorded set, not the general
    -- full-strip reapply path below, which would ignore a partial choice
    -- and finish stripping slots the player/damage system never touched.
    -- Note this does NOT imply the wizard was asked (see IsWizardAsked) --
    -- a character stripped only by combat destruction should still get the
    -- full prompt later if they end up looted.
    local resolvedSlots = GetStrippedSlots(char)
    if resolvedSlots ~= nil then
        -- An apcs_RestSystem recruit is kept stripped by the Rest System; redrawing
        -- them here on every pass after a load is exactly what it must not get.
        if RestSystem.leaves(char, "reapply after load") then
            return false
        end

        if IsWizardAsked(char) then
            promptedCharacters[char] = true
        end

        local isDeadResolved = false
        pcall(function()
            isDeadResolved = Osi.IsDead(char) == 1
        end)
        if isDeadResolved then
            deadCharacters[char] = true
            EnsureDeathSnapshot(char)
        end

        if not options.OnlyIfChanged then
            Log(string.format(
                "PromptResolvedReapplyQueued char=%s trigger=%s slotCount=%s",
                tostring(char), tostring(trigger), tostring(next(resolvedSlots) ~= nil)
            ))
        end

        Ext.Timer.WaitFor(75, function()
            if SafeEntity(char) then
                ReapplyPromptResolvedVisualState(char, resolvedSlots, options.OnlyIfChanged)
            end
        end)

        return true
    end

    local hasStatus = HasStrippedStatus(char)
    if not hasStatus then
        return false
    end

    if RestSystem.leaves(char, "reapply after load") then
        return false
    end

    local isDead = false
    pcall(function()
        isDead = Osi.IsDead(char) == 1
    end)

    if isDead then
        deadCharacters[char] = true
        EnsureDeathSnapshot(char)
    end

    nudityFixed[char] = nil
    Log(string.format(
        "SavedStripReapplyQueued char=%s trigger=%s hasStatus=%s isDead=%s",
        tostring(char),
        tostring(trigger),
        tostring(hasStatus),
        tostring(isDead)
    ))

    Ext.Timer.WaitFor(75, function()
        if SafeEntity(char) then
            local applied, whyNot = ApplyVisualStrip(char, STRIPPED_REASON_SAVE_REAPPLY, true)
            if not applied and whyNot == "already_stripped" and options.Redraw then
                ReplicateVisuals(SafeEntity(char))
                pcall(function() Osi.RefreshAppearance(char) end)
            end
        end
    end)

    return true
end

local function ReapplySavedStrippedCharacters(trigger, options)
    local reapplied = 0
    local checked = {}
    local checkedCount = 0

    local function tryReapply(char, source)
        if not char or checked[char] then
            return
        end
        checked[char] = true
        checkedCount = checkedCount + 1

        if ReapplySavedStrippedCharacter(char, source, options) then
            reapplied = reapplied + 1
        end
    end

    for _, char in ipairs(GetAllServerCharacters()) do
        tryReapply(char, trigger or "saved_strip_scan")
    end

    Log(string.format(
        "SavedStripReapplyScan trigger=%s checked=%s reapplied=%s",
        tostring(trigger),
        tostring(checkedCount),
        tostring(reapplied)
    ))
end

local function ScheduleSavedStripReapplyPasses(trigger)
    local delays = { 150, 750, 1500, 3000, 7000, 12000 }
    for _, delay in ipairs(delays) do
        Ext.Timer.WaitFor(delay, function()
            ReapplySavedStrippedCharacters((trigger or "saved_strip_reapply") .. "_" .. tostring(delay))
        end)
    end
end

-- The level is up: SavegameLoaded for a loaded save, LevelGameplayStarted for
-- every level (a load, a new game, travelling to another region).
--
-- The passes above run on timers from SessionLoaded, but a level's characters
-- only appear part-way through the loading screen. On a slow load the last
-- pass, at 12 s, was over before they existed, and travelling to another
-- region started no pass at all: looted corpses were dressed again
-- (2026-12-23). A level can also put a look's clothes back while it loads, and
-- a corpse redrawn behind the loading screen may not show it. So everyone
-- stripped is stripped and redrawn again now, twice; the last pass only
-- touches those whose clothes came back since.
local LEVEL_READY_PASSES = {
    { delay = 500, options = { Redraw = true } },
    { delay = 3000, options = { Redraw = true } },
    { delay = 10000, options = { OnlyIfChanged = true } },
}
local levelReadyCount = 0
local function OnLevelReady(trigger)
    levelReadyCount = levelReadyCount + 1
    local current = levelReadyCount
    for index, pass in ipairs(LEVEL_READY_PASSES) do
        Ext.Timer.WaitFor(pass.delay, function()
            -- A loaded save brings both events: the later one's passes count.
            if current ~= levelReadyCount then
                return
            end
            if index == 1 then
                local ok, err = pcall(function() LookItems.adoptStrays(trigger) end)
                if not ok then Log("LookItems.adoptStrays error: " .. tostring(err)) end
            end
            if lootFeaturesOn() then
                ReapplySavedStrippedCharacters(tostring(trigger) .. "_" .. tostring(pass.delay), pass.options)
            end
        end)
    end
end

local function OnSessionLoaded()
    deadCharacters = {}
    deathSnapshots = {}
    pendingLootTransfers = {}
    pendingEmptyChecks = {}
    pendingLooters = {}
    nudityFixed = {}

    -- Logs whether apcs_RestSystem is loaded and leaves its recruits to it.
    RestSystem.logged = {}
    RestSystem.findApi()

    RestoreSessionTemplateMutations("session_loaded", true)
    -- The dead/looted features (TWO HOMES): the dead are tracked and earlier
    -- strips re-applied only while they run.
    if lootFeaturesOn() then
        TrackLoadedDeadCharacters()
        ScheduleSavedStripReapplyPasses("session_loaded")
    end

    -- Look item templates: worn looks (and stats) are not saved with the
    -- game, so they are written again for every claimed template.
    LookItems.wornIndex = nil
    LookItems.pending = {}
    pcall(function() LookItems.applyAll("session_loaded") end)
    local okRest, errRest = pcall(function() LookItems.restAll("session_loaded") end)
    if not okRest then Log("LookItems.restAll error: " .. tostring(errRest)) end
end

local function ScheduleInventoryEmptyCheck(char, reason)
    if pendingEmptyChecks[char] then
        return
    end
    pendingEmptyChecks[char] = true

    Ext.Timer.WaitFor(75, function()
        pendingEmptyChecks[char] = nil
        if not deadCharacters[char] then
            return
        end

        local ok, empty = pcall(function()
            return Osi.IsInventoryEmpty(char)
        end)
        if ok and empty == 1 then
            MaybeBeginStripPrompt(char, pendingLooters[char], reason or "full_loot")
        end
    end)
end

-- Only corpses someone has looted from (a looter is recorded): the full-loot
-- strip needs one (MaybeBeginStripPrompt), and checking every corpse on every
-- item added anywhere only made timers.
local function ScheduleAllDeadInventoryEmptyChecks(reason)
    for char in pairs(pendingLooters) do
        if deadCharacters[char] then
            ScheduleInventoryEmptyCheck(char, reason)
        end
    end
end

local function SnapshotContainsItem(snapshot, item)
    if not snapshot or not item or item == "" then
        return false
    end

    if snapshot.breast and snapshot.breast == item then
        return true
    end

    for _, equippedItem in ipairs(snapshot.equipped or {}) do
        if equippedItem == item then
            return true
        end
    end

    return false
end

local function FindDeadCharacterBySnapshotItem(item)
    for char, snapshot in pairs(deathSnapshots) do
        if deadCharacters[char] and SnapshotContainsItem(snapshot, item) then
            return char
        end
    end
    return nil
end

local function HandleLootedFromDeadCharacter(sourceChar, item, destination, addType, reason)
    if not sourceChar or not deadCharacters[sourceChar] then
        return false
    end
    if destination == sourceChar then
        return false
    end

    local snapshot = deathSnapshots[sourceChar]
    local trigger = reason or "looted_after_death"
    if snapshot and snapshot.breast and item == snapshot.breast then
        trigger = "breast_looted"
    end

    Log(string.format(
        "LootedAfterDeath char=%s item=%s destination=%s addType=%s trigger=%s",
        tostring(sourceChar),
        tostring(item),
        tostring(destination),
        tostring(addType),
        tostring(trigger)
    ))

    -- Remember who's doing the looting so that once the corpse's inventory
    -- is actually empty, the "do you want to loot everything?" prompt goes
    -- to them rather than to a fallback host character. The strip itself no
    -- longer fires on every single item taken -- only once looting is done,
    -- per the interactive prompt flow below.
    pendingLooters[sourceChar] = destination
    ScheduleInventoryEmptyCheck(sourceChar, "full_loot")
    return true
end

local function OnDiedBefore(char)
    if not lootFeaturesOn() or not IsCharacterGuid(char) then
        return
    end

    deathSnapshots[char] = {
        equipped = CaptureEquippedItems(char),
        breast = GetEquippedItemSafe(char, "Breast"),
    }
    nudityFixed[char] = nil
end

local function OnDiedAfter(char)
    if not lootFeaturesOn() or not IsCharacterGuid(char) then
        return
    end

    deadCharacters[char] = true
    local snapshot = deathSnapshots[char] or { equipped = {}, breast = nil }

    Ext.Timer.WaitFor(100, function()
        if not deadCharacters[char] then
            return
        end

        for _, item in ipairs(snapshot.equipped or {}) do
            if not SafeEntityExists(item) then
                Log(string.format("DestroyedOnDeath char=%s item=%s", tostring(char), tostring(item)))
                if snapshot.breast and item == snapshot.breast then
                    -- Burned away: strip the body (no look item for it later,
                    -- since the slot is then recorded as stripped).
                    StripDestroyedSlotVisual(char, "Body", "breast_destroyed")
                end
            end
        end
    end)
end

local function OnResurrected(char)
    if not lootFeaturesOn() or not char or char == "" then
        return
    end

    deadCharacters[char] = nil
    deathSnapshots[char] = nil
    pendingEmptyChecks[char] = nil
    pendingLooters[char] = nil
    nudityFixed[char] = nil
    RemoveStrippedStatus(char)

    -- A resurrected character gets a clean slate: if they die again later,
    -- they should be asked about looting again rather than having their
    -- previous corpse's answer silently reapplied.
    promptedCharacters[char] = nil
    ClearStrippedSlots(char)
    ClearWizardAsked(char)
    pcall(function() LookItems.store().Corpses[LookItems.key(char)] = nil end)

    for item, sourceChar in pairs(pendingLootTransfers) do
        if sourceChar == char then
            pendingLootTransfers[item] = nil
        end
    end
end

-- Spell-cast strip (Command: Strip / the base ImmersiveNudity mod's own
-- STRIPPED status) drops reconstructed items on the ground around the
-- character instead of granting them to a looter -- there is no looter here,
-- the target may still be alive, and per explicit direction this trigger
-- should never hand an item to any specific player's inventory. Uses the
-- same generic item catalogue (GENERIC_SLOT_FALLBACK_ITEMS/
-- GENERIC_SLOT_DIRECT_TEMPLATES, via ResolveGenericItemForSlot) as the
-- loot-triggered path (ReconstructSlotItem/GrantReconstructedItems);
-- re-skinning these generic items to match the NPC's baked appearance is a
-- separate, not-yet-implemented improvement on top of this -- see
-- LogVisualMatchProbe for the diagnostic groundwork.
local function DropReconstructedItemsNearCharacter(slots, char)
    if type(slots) ~= "table" or not char then
        return
    end

    -- No goto/labels here -- nothing else in this file uses that Lua
    -- feature, and this session has had enough surprises from unverified
    -- assumptions that it's not worth being the first to find out whether
    -- BG3 SE's Lua runtime supports it. Plain nested ifs instead.
    local index = 0
    for slotName, bakedVisualResource in pairs(slots) do
        local visualTemplate, visualStat = ResolveVisualMatchTemplate(slotName, bakedVisualResource)
        local rootTemplate, statName
        if visualTemplate then
            rootTemplate, statName = visualTemplate, visualStat
        else
            rootTemplate, statName = ResolveGenericItemForSlot(slotName)
        end
        if rootTemplate then
            index = index + 1
            local okSpawn, spawnedItem = SpawnItemNearCharacter(char, rootTemplate, index)
            if visualTemplate and slotName == "Body" and okSpawn and spawnedItem then
                Ext.Timer.WaitFor(250, function()
                    NeutralizeBodyItemStats(spawnedItem, nil)
                end)
            end
            Log(string.format(
                "SlotDroppedNearCharacter slot=%s char=%s stat=%s template=%s item=%s success=%s bakedVisualResource=%s",
                tostring(slotName), tostring(char), tostring(statName), tostring(rootTemplate),
                tostring(spawnedItem), tostring(okSpawn), tostring(bakedVisualResource)
            ))
        else
            Log(string.format("SlotReconstructStatMissing slot=%s char=%s", tostring(slotName), tostring(char)))
        end
    end
end

-- Unequips and drops every REAL equipped item on `char`, using the exact
-- Unequip-then-Drop sequence A_Human's_Random_Loot's own
-- refreshInventoryItemValueViaDrop uses successfully elsewhere in this
-- session's reference material (call Osi.Unequip(char, item) only when the
-- item is actually equipped, then Osi.Drop(item) -- Drop does not appear to
-- unequip on its own; the reference mod always unequips first). This exists
-- as a Lua-side alternative to the base ImmersiveNudity mod's own
-- IN_HandleUnequipAll.txt Osiris story goal, which does the same thing but
-- is much harder to verify -- Osiris story goals need a separate compile
-- step this session has not been able to confirm is actually happening
-- (the goal file's fixes from last session -- correct weapon-slot names,
-- adding Drop() at all -- still hadn't shown up in-game as of the last
-- test), and story goals have no equivalent to Log() for checking what
-- actually ran. Doing it here instead means every attempt is logged and
-- doesn't depend on that separate, unverified compile pipeline. Uses
-- EQUIP_SLOTS (already correct -- "Melee Main Weapon" etc. with spaces),
-- the same slot list Osi.GetEquippedItem/CaptureEquippedItemsBySlot
-- already use successfully elsewhere in this file.
-- Guards UnequipAndDropRealItems against running twice for the same
-- character. Confirmed necessary from a real test log: "StatusApplied" for
-- STRIPPED fired TWICE in a row for the same character with the SAME
-- storyActionId (e.g. Wyll and Shadowheart each got two
-- SourceStripStatusApplied lines back to back), and because this function
-- wasn't gated on anything, every equipped item was unequipped+dropped
-- twice in immediate succession -- 12-14 Osi.Unequip/Osi.Drop pairs firing
-- back to back on a player-controlled party member is the leading suspect
-- for the "can't move afterward" report, though that hasn't been confirmed
-- yet. Deliberately NOT the same table as nudityFixed: nudityFixed tracks
-- the separate baked-visual/genital strip, which some party members skip
-- entirely (no baked slots to strip), and their real gear still needs to
-- be stripped exactly once regardless.
local realItemsStripped = {}

local function UnequipAndDropRealItems(char, equippedItems)
    if not char or type(equippedItems) ~= "table" then
        return
    end

    if realItemsStripped[char] then
        Log(string.format("RealItemStripSkippedAlreadyDone char=%s", tostring(char)))
        return
    end
    realItemsStripped[char] = true

    for slot, item in pairs(equippedItems) do
        if item and item ~= "" then
            local okUnequip = pcall(function()
                Osi.Unequip(char, item)
            end)
            local okDrop = pcall(function()
                Osi.Drop(item)
            end)
            Log(string.format(
                "RealItemUnequippedAndDropped char=%s slot=%s item=%s unequipSuccess=%s dropSuccess=%s",
                tostring(char), tostring(slot), tostring(item), tostring(okUnequip), tostring(okDrop)
            ))
        end
    end
end

local function OnStatusApplied(object, status, causee, storyActionId)
    if tostring(status) ~= SOURCE_STRIP_STATUS or not lootFeaturesOn() then
        return
    end
    if not IsCharacterGuid(object) then
        return
    end

    Log(string.format(
        "SourceStripStatusApplied char=%s causee=%s storyActionId=%s",
        tostring(object),
        tostring(causee),
        tostring(storyActionId)
    ))

    local equippedBefore = CaptureEquippedItemsBySlot(object)
    -- Captured now, before the strip clears these -- same reason
    -- equippedBefore is captured up front rather than inside the timer.
    local entityNow = SafeEntity(object)
    local bakedSlotsBeforeStrip = entityNow and GetBakedFakeSlots(entityNow, object) or nil
    local lookClothingBeforeStrip = entityNow and LookItems.originalClothing(entityNow) or nil

    Ext.Timer.WaitFor(50, function()
        if SafeEntity(object) then
            local applied = ApplyVisualStrip(object, "strip_status_applied", false, {
                SpawnStarterEquipment = true,
                EquippedBefore = equippedBefore,
            })
            if applied then
                -- Look items first; the old visual-match / generic items
                -- only for slots that could not get one.
                local handled = {}
                if lookClothingBeforeStrip then
                    local okLook, result = pcall(function() return LookItems.dropNear(object, lookClothingBeforeStrip) end)
                    if okLook and type(result) == "table" then handled = result end
                end
                if bakedSlotsBeforeStrip then
                    local remaining = {}
                    for slotName, visual in pairs(bakedSlotsBeforeStrip) do
                        if not handled[slotName] then remaining[slotName] = visual end
                    end
                    DropReconstructedItemsNearCharacter(remaining, object)
                end
            end

            -- Real equipped items (weapons, rings, amulet, etc.) -- see
            -- UnequipAndDropRealItems' comment for why this now runs from
            -- here instead of relying solely on the base mod's Osiris goal.
            UnequipAndDropRealItems(object, equippedBefore)
        end
    end)
end

local entitySubscriptionRegistered = false
local function RegisterEntitySubscriptions()
    if entitySubscriptionRegistered then
        return
    end
    entitySubscriptionRegistered = true
    -- A host copy with the standalone installed leaves this to the standalone
    -- (no second timer for every character that loads).
    if HOSTED and HOST.StandaloneLoaded == true then
        Log("EntitySubscriptionSkipped reason=standalone_installed")
        return
    end

    pcall(function()
        if Ext and Ext.Entity and Ext.Entity.Subscribe then
            Ext.Entity.Subscribe("ServerCharacter", function(entity, component, flags)
                local guid = GetEntityGuid(entity)
                if guid and lootFeaturesOn() then
                    Ext.Timer.WaitFor(250, function()
                        ReapplySavedStrippedCharacter(guid, "server_character_loaded")
                    end)
                end
            end)
        end
    end)
end

RegisterEntitySubscriptions()

Ext.Osiris.RegisterListener("Died", 1, "before", function(char) OnDiedBefore(char) end)
Ext.Osiris.RegisterListener("Died", 2, "before", function(char) OnDiedBefore(char) end)
Ext.Osiris.RegisterListener("Died", 3, "before", function(char) OnDiedBefore(char) end)

Ext.Osiris.RegisterListener("Died", 1, "after", function(char) OnDiedAfter(char) end)
Ext.Osiris.RegisterListener("Died", 2, "after", function(char) OnDiedAfter(char) end)
Ext.Osiris.RegisterListener("Died", 3, "after", function(char) OnDiedAfter(char) end)

Ext.Osiris.RegisterListener("Resurrected", 1, "after", function(char)
    OnResurrected(char)
end)

-- No global Equipped/Unequipped listener here by design -- destruction
-- detection is driven directly by Damage_Destruction calling
-- IMNSEP.OnItemDestroyed(character, slot) the moment it actually destroys
-- something (see that function's definition above), rather than this mod
-- watching every equip/unequip for every character in the game world.

Ext.Osiris.RegisterListener("StatusApplied", 4, "after", function(object, status, causee, storyActionId)
    OnStatusApplied(object, status, causee, storyActionId)
end)

Ext.Osiris.RegisterListener("RemovedFrom", 2, "after", function(item, inventoryHolder)
    if not item or item == "" or not lootFeaturesOn() then
        return
    end
    local okLook, errLook = pcall(function() LookItems.onRemovedFrom(item, inventoryHolder) end)
    if not okLook then Log("LookItems.onRemovedFrom error: " .. tostring(errLook)) end
    if inventoryHolder and (deadCharacters[inventoryHolder] or TrackDeadCharacterIfNeeded(inventoryHolder, "removed_from_inventory")) then
        pendingLootTransfers[item] = inventoryHolder
        Log(string.format("RemovedFromDeadInventory char=%s item=%s", tostring(inventoryHolder), tostring(item)))
        ScheduleInventoryEmptyCheck(inventoryHolder, "full_loot")
    end
end)

Ext.Osiris.RegisterListener("AddedTo", 3, "after", function(item, inventoryHolder, addType)
    if not lootFeaturesOn() then
        return
    end
    local sourceChar = pendingLootTransfers[item] or FindDeadCharacterBySnapshotItem(item)
    if not sourceChar then
        ScheduleAllDeadInventoryEmptyChecks("full_loot")
        return
    end

    pendingLootTransfers[item] = nil
    HandleLootedFromDeadCharacter(sourceChar, item, inventoryHolder, addType, "looted_after_death")
end)

-- Look items: made the first time a player loots a dead playable-race corpse.
Ext.Osiris.RegisterListener("RequestCanLoot", 2, "after", function(looter, target)
    if not lootFeaturesOn() then
        return
    end
    local ok, err = pcall(function() LookItems.onLootRequested(looter, target) end)
    if not ok then Log("LookItems.onLootRequested error: " .. tostring(err)) end
end)

-- Same step from the "has looted" event, in case a loot route skips
-- RequestCanLoot (a corpse is only ever given look items once).
Ext.Osiris.RegisterListener("CharacterLootedCharacter", 2, "after", function(looter, target)
    if not lootFeaturesOn() then
        return
    end
    local ok, err = pcall(function() LookItems.onLootRequested(looter, target) end)
    if not ok then Log("LookItems.onLootRequested (looted) error: " .. tostring(err)) end
end)

Ext.Osiris.RegisterListener("TemplateAddedTo", 4, "after", function(template, item, inventoryHolder, addType)
    local ok, err = pcall(function() LookItems.onTemplateAddedTo(template, item, inventoryHolder) end)
    if not ok then Log("LookItems.onTemplateAddedTo error: " .. tostring(err)) end
end)

Ext.Osiris.RegisterListener("SavegameLoaded", 0, "after", function()
    pcall(function() LookItems.applyAll("savegame_loaded") end)
    Ext.Timer.WaitFor(3000, function()
        -- No LookItems.prune() here any more (2026-11-26): see LookItems.claim.
        local ok, err = pcall(function()
            LookItems.refreshWorn()
        end)
        if not ok then Log("LookItems load pass error: " .. tostring(err)) end
    end)
    OnLevelReady("savegame_loaded")
end)

Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function(levelName, isEditorMode)
    OnLevelReady("level_started")
end)

Log("Server detection + nudity fix script loaded. (session-restored template mutation + hidden status marker)")


if Ext.Events and Ext.Events.SessionLoading then
    Ext.Events.SessionLoading:Subscribe(function()
        pcall(LookItems.hideAll)
        RestoreSessionTemplateMutations("session_loading", true)
    end, { Priority = 0 })
end

if Ext.Events and Ext.Events.SessionLoaded then
    Ext.Events.SessionLoaded:Subscribe(function()
        OnSessionLoaded()
    end)
end
