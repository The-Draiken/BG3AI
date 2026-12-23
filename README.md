# BG3AI: AI companions for Baldur's Gate 3

BG3AI lets your companions and the NPCs around you talk back. Type what your character says or thinks, and the people nearby answer in character: out loud in the game, over their heads and in the combat log. They remember what happened, form opinions of each other and of you, and act on what they say. They can fight, give up, leave, come back for revenge, trade, follow you or join your party.

It comes in two parts that work together, plus an optional third:

- **The BG3AI mod** (`BG3AI.pak`), a Script Extender mod that runs inside the game. It watches what happens, speaks the AI's lines in game and carries out the AI's actions.
- **The BG3 AI App**, a Windows desktop app that runs next to the game. It holds every character's memory and personality, talks to the AI model and decides who answers and what they say.
- **The Memory Keeper** (optional), a small program that looks after the characters' long-term memory without an AI, which saves money. See [Memory Keeper](#memory-keeper).

The mod and the app talk to each other through a pair of folders on your PC, so you can open, close or restart the app at any time while the game is running.

> **Credits:** BG3AI was created by **sectix**, who made the original mod and the BG3 AI App. This version is maintained and extended by **The-Draiken** and shared with sectix's permission. [Who made what](#who-made-what) lists exactly what came from the original and what was added.
<!-- Add a link to sectix's original release here. -->

---

## Contents

- [How it works](#how-it-works)
- [Who made what](#who-made-what)
  - [The original BG3AI, by sectix](#the-original-bg3ai-by-sectix)
  - [Added by The-Draiken](#added-by-the-draiken)
- [Requirements](#requirements)
- [Optional mods and compatibility](#optional-mods-and-compatibility)
- [Installation](#installation)
- [First-time setup](#first-time-setup)
- [Memory Keeper](#memory-keeper)
- [Controls](#controls)
- [MCM options](#mcm-options)
- [Console commands](#console-commands)
- [Troubleshooting](#troubleshooting)
- [Costs, privacy and limits](#costs-privacy-and-limits)
- [Run the AI on your own PC](#run-the-ai-on-your-own-pc-koboldcpp-or-lm-studio)
- [Repository layout](#repository-layout)
- [Credits](#credits)

---

## How it works

1. Press **F4** in game and type what your character **says**, **thinks**, or both. You can also whisper.
2. The mod speaks your line in game and sends it, with a snapshot of the scene, to the app. The snapshot covers who is nearby, where you are, who is in combat, health, equipment and recent events.
3. The app picks which nearby characters should react, builds a prompt from each one's memory, personality and relationships, and asks the AI model for a reply.
4. The mod plays each reply as real in-game dialogue. If the AI decided the character should *do* something, such as attack, hand you an item, follow you or join the party, the mod carries that out too.
5. Over time the app condenses everything into each character's memory, so they remember what you did together.

Characters also react on their own to things that happen around them, such as fights, spells, deaths, loot, level-ups and rests, and to the base game's own conversations. With the **Roleplay Director** (**F9**) you can make any character speak, think or act yourself, or set up a whole scene.

---

## Who made what

BG3AI started as sectix's mod and app. Everything under [The original BG3AI, by sectix](#the-original-bg3ai-by-sectix) is sectix's work. Everything under [Added by The-Draiken](#added-by-the-draiken) is new in this version.

### The original BG3AI, by sectix

#### The BG3AI mod (in game)

**Characters speak in the game itself**
- AI lines play as real in-game dialogue: text over the speaker's head **and an entry in the combat log**, like the base game's own banter.
- Lines are queued and spaced by length, so characters take turns instead of talking over each other.
- Accidental duplicate lines are suppressed.

**Talk as your character**
- The in-game **Speak box** has two fields, **Thoughts** and **Speech**. Speech is said out loud. Thoughts stay private and only shape how others read the moment.

**The AI knows what's going on**
The mod keeps reporting the scene to the app:
- **Who is around:** nearby characters, with distance and line of sight, and who is in the party.
- **Where you are:** region and location.
- **Each character's state:** class and subclass, level, HP, equipment, inventory, spellbook, approval and status effects.
- **Combat:** who is fighting, which round it is and whose turn it is.
- **Nearby world objects** that characters could interact with.
- **A save-aware timeline:** in-game time is tracked per save and stops while the game is paused. Combat rounds count as six seconds each.

**Characters react to events**
You choose in the app which events characters notice and react to:
- **Combat:** combat starting, new rounds, combat ending.
- **Attacks and damage:** attacks, critical hits, damage dealt and taken, health changes.
- **Life and death:** characters going down, dying and being resurrected.
- **Items and gold:** picking up, dropping and using items, gold changes, equipment changes.
- **Progress and rest:** spells cast, level-ups, long and short rests.
- **Statuses:** status effects being applied or removed. These are off by default because they are very frequent.

**Base-game dialogue is remembered**
- Vanilla conversations, banter and barks, including the answers you pick, are captured and passed to the app, so characters remember scripted scenes as well as the AI-driven ones.

**Characters can act on what they say**

| Category | Actions |
|---|---|
| Combat | attack, start combat, end combat, leave combat |
| Spells and items | cast a spell or use a skill, use an item, equip or unequip gear |
| Items and objects | drop an item, pick up an object |
| World | use doors, levers and other objects, walk or find a path to a spot |
| Party | join the party, leave the party |

AI-driven actions are switched off during combat by default (an app setting), so the AI can't take over your fights.

**Approval stays in sync**
- Relationship changes in the app can push into the game's own companion approval, and approval changes from the base game flow back into the app. Each direction can be switched on or off in the app.

**Pause awareness**
- When the game is paused, the mod tells the app, and the in-game clock it uses for the timeline stops.

#### The BG3 AI App (desktop)

**Character cards**
- **A card for each character:** every companion and NPC you meet gets one, with a static biography (who they are), a **dynamic biography** (what has happened to them), appearance, relationships and a recent chat and action log.
- **Separate per playthrough:** cards are kept separately for each Tav, so different runs don't mix.
- **Automatic starting cards:** new NPCs get a card generated from what the game knows about them.
- **Editable:** you can edit any card by hand, or tell the AI how to rewrite a section ("make her more sarcastic", "she now knows about the tadpole").
- **Per-card switches:** each card can be allowed or blocked from speaking, thinking, acting, updating relationships and consolidating memory.

**Memory that keeps up**
- **Consolidation** condenses recent dialogue and events into the character's dynamic biography, so long playthroughs don't overflow the AI's context. It can run only after a long rest, or every N messages.
- **Backups:** every card is backed up on each game save, and again whenever you load a save. You choose how many backups each card keeps.

**Relationships**
- **Between everyone:** each character keeps an opinion of every other character and of your Tav, with a score, a description and a short history of why it changed.
- **Built from evidence:** relationships update from what characters say and from what they see others do. The AI can also leave relationship notes while roleplaying.
- **Native approval:** relationships can sync both ways with BG3's own approval system.

**Who talks, and how much**
- **Who can answer:** the response radius, the most AI speakers per event and the most replies per subject.
- **Pacing:** a cooldown per speaker, a cooldown for repeated events, an event batch window and a reply queue size.
- **Speech exhaustion:** characters who have just said a lot get "tired" and say less, which keeps conversations from snowballing.
- **Per-event switches:** for every event type you choose whether characters *see* it and whether they *react* to it.
- **What to react to:** your typed speech, base-game voice barks and banter, and dialogue cutscenes. Barks from characters outside the party can be ignored.
- **Who can't react:** sleeping, knocked-out, stunned or silenced characters don't react, and the dead don't perceive anything.

**AI models**
- **Model per task:** every task can use its own model: normal replies, combat replies, direct messages, memory consolidation, character generation, relationship updates and each in-game action.
- **Fallbacks:** list several models and the next one is used if one fails.
- **Providers:** cloud models through **OpenRouter**, or a local **KoboldCpp**-compatible server.
- **Prompts:** fully editable prompt templates, plus your own custom instructions added to every roleplay prompt.

**Interface**
- **Console:** a live console showing captured dialogue, events and raw bridge traffic.
- **Look and feel:** theme colours, fonts, font scale, background image, panel opacity and a custom cursor.
- **Bridge tools:** **Test Paths**, **Poll Now** and **Write Lua Settings Now** buttons for checking the connection to the game.
- **Performance:** polling rates for heartbeat, spellbook, inventory, world objects and class info, to trade freshness against CPU use.

### Added by The-Draiken

#### Roleplay Director
An in-game window for running scenes without leaving the game. Open it with **F9**, with the button in MCM, from Mazzle's window hotbar (if you have Mazzle_Lib) or with `!bg3ai_director` in the console. The same controls are also on their own MCM tab, and both copies share what you type.

- **Queue request:** make any character say, think or whisper something, with an optional action. Or write the gist and let the AI say it in that character's voice (**In character (AI)**). A hearing distance (quiet aside, normal voice or shout) and a live list show who is close enough to hear.
- **Force nearby reactions:** have the characters around someone react right now.
- **Drive roleplay:** set up a scene for several characters at once, each with their own part and an optional action. Text can be split into lines, and the last scene can be sent again.
- **Every action in a list:** pick any action BG3AI can do from a dropdown, and pick its target from a list or by clicking in the world (**Pick in world**, **Pick spot**).
- **Open AI App** button.

Actions you pick run in the game right away. Everything else goes to the app the same way the app's own dashboard buttons do, so the app needs no changes.

#### NPCs can really join your party (as clones)
Before, only companions and hirelings could join. Now any NPC who agrees to join can:
- The NPC joins as a **clone**: a real player character you make in the game's character creation. Pick the NPC's race and body and any class; the face doesn't matter. The clone takes the NPC's name, look and story state, and the NPC itself is hidden. Clones level up and take classes like any party member, which world NPCs can't do.
- Character creation opens right away, or once the fight or conversation you're in is over.
- The clothes in the NPC's look become real items that the clone wears, so the armour you give it shows up properly.
- **Everything the NPC was wearing and carrying** (armour, weapons, inventory) moves to the clone too. A merchant's stock stays with the merchant.
- **Talking to a clone plays the NPC's own dialogue.** When the game starts a conversation or cutscene with the NPC, the original NPC stands in where the clone is, and they swap back afterwards.
- A clone can't start conversations. If you try while playing as the clone, the person you clicked brushes you off with a short line.
- When a clone leaves the party, the NPC comes back where the clone stood, with their own clothes and things. The clone is kept with its levels, class and whatever you gave it: if the NPC joins again, the same clone comes back with no character creation.
- **Don't want the original back?** The **Party** tab in MCM has a table of everyone you recruited, with a tick box for each. Tick someone and the original stays away until you untick them: the recruit stays where they left the party, with everything they have, and you can ask them to join again.
- Clones get genitals that match their race and sex. Male tieflings and half-orcs use two meshes that BG3AI includes; they don't show up in character creation.
- Companions and hirelings still join the game's own way.
- Console commands for fixing things by hand, such as `!bg3ai_clone_status`, `!bg3ai_clone_start` and `!bg3ai_clone_bring` (see [Console commands](#console-commands)).

The recruitment code is ported from my *Adventuring and Expanded Rest System*, and the code that turns clothes into items is from my *ImmersiveNudity SE Patch*, built in. It can also strip looted corpses, leaving their clothes as items (**Strip the dead and looted** in MCM).

#### Fights can end the way they're talked out
- **Peace detection (surrender and fleeing):** when an enemy gives up, accepts a peaceful end, begs for mercy or runs, the enemy leaves the fight. It counts what they say, what they think and what they do in *asterisks* ("\*lowers her sword\*"), and enemies who run really run off. This works even with the app's **Disable Concrete AI Actions while in combat** switched on.
- The rules are strict on purpose. Tricks ("once they turn their backs"), refusals ("I'd rather die") and calls to keep fighting don't count, and moving to cover, flanking or hiding isn't running away. The player, party members, followers and bosses are never taken out this way.
- **Enemies who leave a fight become neutral** and leave their group, so the others can't pull them back in. Bosses keep their side.
- **Enemies you talk to in a fight answer you.** Call out one by name or all of them ("you all, lay down your arms") and the app is told who you mean. Anyone who was skipped is asked again. What they answer is up to them.
- **Downed enemies:** once someone has given up and everyone left on their side is down, the downed ones leave the fight too, so it can end. They stop dying and get back up with 1 HP, no longer hostile. In a fight you won by force alone, nothing changes.
- **XP for talking:** an enemy you talk into surrendering gives everyone in the party half of the base game's XP for killing them (a slider in MCM, 0 to 100 percent). If you kill them later anyway, you only get the rest. Bosses, enemies who were already down and enemies who ran on their own don't count.
- Each of these has its own setting in MCM (**Fights** tab). `!bg3ai_peace_test` shows what a line would do, and `!bg3ai_standdown` takes someone out of a fight by hand.

#### Enemies who gave up can leave, and some come back
- **Sending them away:** tell enemies who gave up to go ("Leave this place and never return", "Torgga, you can go"), one by name or all of them. If they agree, they run off and are gone. "Wait!" or "Torgga, don't go" stops them while you can still see them.
- They take what they carry with them, except keys and story items, which you get. Enemies who run from a fight on their own leave the area too. Bosses never leave.
- **Revenge:** the mod remembers what they said and thought after giving up. Whoever holds a grudge can turn up in one of your later fights in the same region, healed and at least your level. The chance starts at 1 in 5 per fight and is certain by the eighth. At most three come together, only once each, and never in camp or in a boss fight. Those who were thankful, or simply left, don't come back.
- Leaving and revenge each have their own switch in MCM (**Fights** tab).

#### Less base-game banter and barks
- Set the banter (barks) that characters say by themselves to **Normal**, **Less often** (you pick how many minutes before someone repeats a line you already heard) or **Off**, on the MCM **Banter** tab.
- **NPCs who have talked through the AI stop using it:** once a character has said something through the AI, they never go back to their base-game banter in that save. Only speech counts, not thoughts. You can switch this off.
- Your companions' travel chats with each other are covered as well, and can be left out.
- Lines that quests need, crime warnings, battle shouts and answers when you click someone always play.

#### More things characters can do
New actions for the AI and the Roleplay Director:

| Category | New actions |
|---|---|
| Fights | flee, join a side, switch sides mid-fight |
| Following | follow someone or stop following, while staying an NPC; join or leave as someone's controllable follower |
| Items and gold | give an item to anyone, give gold, sell an item (a player buyer gets a Yes/No box first), buy an item |
| Looking | search someone's inventory, inspect an item |

- **Gifts:** if an NPC says something like "here, take this" and is actually carrying a matching item, it ends up in your inventory.
- Items an NPC gives or drops are no longer theirs, so picking them up isn't stealing. `!bg3ai_clear_item_owner` frees an item from before this fix.

#### Companions who leave go somewhere sensible
- A companion who leaves the party on their own is moved to a fitting spot. Lae'zel, for example, goes back to the mountain pass, where she can be recruited again. "On their own" means through the AI, the base game's low-approval leaving conversation or a story event.
- Dismissing a companion yourself (from the party screen, or by sending them to camp) leaves them where the game puts them.
- Loading a save, and party-limit mods such as *Configurable Party Limit* trimming the party for a long rest, are not mistaken for someone leaving.

#### Whisper
- The Speak box and the Roleplay Director have a **Whisper** option. Only characters within 3 m can hear it, and the line always starts with `*Whisper*`, in game and in the app.

#### Thoughts in the combat log
- Three switches on the MCM **Combat Log** tab: party members' thoughts, NPC thoughts that come with what they say, and NPC thoughts on their own. Thoughts are marked `(thinking)`.
- Thoughts that come without a spoken line are shown too. `!bg3ai_thoughts_status` shows what is switched on.

#### Emotes, facial expressions and scenes
- **CLA's Emotes (by claravel) is built in:** dances, poses, bows, kneeling, sitting or lying down (also on someone), romance poses, taunts, group walks, voice lines and more, as spells for every party member.
- **Emotes become roleplay:** the AI reads an emote as an action, like a line you typed in asterisks ("\*Kneeling down (hand on heart)\*"), or as the words actually spoken, never as a spell cast. Emotes are also left out of the spell lists the AI sees. `!bg3ai_emote_test <spell id>` shows how an emote would be described.
- **Facial expressions:** with **Mazzle's Master of Expressions** installed, characters with emotes also get Expressions containers with its faces, and picking one is recorded as an action.
- **BG3SX scenes:** if you use BG3SX, each scene's opening pose and positions reach the AI as actions, and its launcher spells are left out of the spellbook.

#### Speech that reliably shows up
- **Nine speech slots instead of two**, used in turn, so the game stops dropping back-to-back lines from the combat log as repeats. A slot that fails is dropped automatically, and `!bg3ai_speech_pool` shows them all.
- The app's own lines are no longer picked up again and sent back as new speech.
- What the mod reports back to the app (what was said, what was done) is kept in a short history, so two results close together no longer overwrite each other.
- Base-game dialogue capture is more reliable: companions' lines are caught as consistently as yours, and your own lines no longer drop out in the middle of a conversation.

#### Better scene tracking, fewer freezes
- "Nearby" now means distance along the ground and ignores people on another level, so a beach under a cliff no longer counts as next to the party.
- Several freezes of up to a few seconds are gone: the nearby scan, hit-point changes, object timers and busy fights no longer make the mod ask the game about every character each time.

#### Speak box
- Keys you can change in MCM: open or close the box, jump to the Thoughts or Speech field, and send (F4 to F7 by default). The original box opened with F1 to F4 and had no settings.
- Up to five game keys and five controller buttons can be switched off while you type.
- Controller support: open the box, jump to a field and send with controller buttons you set in MCM.
- The **Whisper** option (see above).

#### Compatibility
- **Realms Restored:** NPCs whose name comes with a mod's name on a second line (such as "REALMS RESTORED - [2] Heads") get their real name back, so the AI and the app see the real name. MCM **Compatibility** tab; `!bg3ai_fixnames` repairs names by hand.
- **Adventuring and Expanded Rest System** and **ImmersiveNudity SE Patch:** BG3AI's built-in copy of the nudity code steps aside when either is installed, so only one copy ever runs.
- **CLA's Emotes:** your "summons get emotes" choice carries over from the standalone mod.

#### MCM settings page
- BG3AI's whole page in MCM, with the tabs **Manual Speech Keys**, **Controller**, **Disabled Keys**, **Combat Log**, **Roleplay Director**, **Fights**, **Banter**, **Party** and **Compatibility**. See [MCM options](#mcm-options).

---

## Requirements

- **Windows** (the app is a Windows build).
- **Baldur's Gate 3**, current version.
- **[BG3 Script Extender](https://github.com/Norbyte/bg3se)** (required).
- **[BG3 Mod Configuration Menu (MCM)](https://www.nexusmods.com/baldursgate3/mods/9162)**, strongly recommended. It holds the key bindings, the Roleplay Director's tab and every on/off switch. Without it the mod runs on its defaults.
- **A mod manager.** [BG3 Mod Manager](https://github.com/LaughingLeader/BG3ModManager) is the one this was tested with.
- **An AI model:** an [OpenRouter](https://openrouter.ai) account with an API key, or a local KoboldCpp-compatible server. Running the AI on your own PC takes at least 8 GB of free VRAM on top of what the game uses. If the game and the AI share one graphics card, 16 GB is the bare minimum and 24 GB is recommended. See [Run the AI on your own PC](#run-the-ai-on-your-own-pc-koboldcpp-or-lm-studio).
- **Python 3.8 or newer**, only for the optional [Memory Keeper](#memory-keeper).

---

## Optional mods and compatibility

None of these are needed. BG3AI uses them when they are there.

| Mod | What BG3AI does with it |
|---|---|
| Mazzle's Master of Expressions | Facial expressions for characters with emotes, recorded as actions |
| Mazzle_Lib | The Roleplay Director gets a button on its window hotbar |
| BG3SX (and its Lewd addon) | Scene poses and positions reach the AI as actions |
| Realms Restored | Mod names are removed from NPC names |
| Configurable Party Limit | Its long-rest party trims aren't treated as companions leaving |
| Adventuring and Expanded Rest System | Clones use its copy of the nudity code instead of BG3AI's |
| ImmersiveNudity SE Patch | Clones use its copy of the nudity code instead of BG3AI's |
| CLA's Emotes | Not needed: it is built into BG3AI |
| BFPPSA | Not needed: the two meshes clones use are included |

---

## Installation

1. **Install the Script Extender** (and MCM).
2. **Install the mod.** Import `BG3AI.pak` into BG3 Mod Manager, enable it, then save and export your load order.
   - **Updating?** Remove the old version first, including any old `RoleplayMod.pak`. Old and new code side by side causes problems.
3. **Install the app.** Download [`BG3-AI-App.zip`](BG3-AI-App.zip) from this repository and extract it anywhere you like. Keep these three together:
   - `BG3-AI-App.exe`: start the app with this.
   - `BG3-AI-App.pck`
   - `data_BG3-AI-App_windows_x86_64` (folder)
4. **Start it.** Run `BG3-AI-App.exe`. You don't need Godot or anything else.
5. **Optional:** set up the [Memory Keeper](#memory-keeper) to save money on memory consolidation.

---

## First-time setup

1. **Connect the AI.** In the app, enter your **OpenRouter API key** (or your local server address, see [Run the AI on your own PC](#run-the-ai-on-your-own-pc-koboldcpp-or-lm-studio)) and pick a model for each task. Cheaper, faster models are fine for everyday replies. For memory consolidation, which writes long structured summaries, a stronger model works more reliably, or use the [Memory Keeper](#memory-keeper) and skip the AI for that.
2. **Check the bridge folders.** By default these are:
   ```
   %LOCALAPPDATA%\Larian Studios\Baldur's Gate 3\Script Extender\BG3AIApp\In
   %LOCALAPPDATA%\Larian Studios\Baldur's Gate 3\Script Extender\BG3AIApp\Out
   ```
   Press **Test Paths** to confirm the app can reach them.
3. **Choose your Tav.** Select or create your Tav (playthrough profile) in the app. Character cards are kept per Tav.
4. **Play.** Start the game and load a save. The app starts building character cards as you meet people.

The app saves its settings, prompts and all character cards in:
```
%APPDATA%\Godot\app_userdata\BG3-AI-App
```

---

## Memory Keeper

Optional, but it saves money. Normally the app pays an AI to sum up each character's memories every so often. The Memory Keeper does that on your PC instead, with no AI, no API key and no cost.

The app already sends each character's last 100 chat lines with every reply. The Memory Keeper saves the lines older than that and puts the important ones back into the character's card, along with a short list of what happened (battles, deaths, level-ups).

**Setting it up (once)**

1. Do the [First-time setup](#first-time-setup) first. The app has to have been opened once, with a Tav selected.
2. Install Python 3 from [python.org](https://python.org). In the installer, tick **Add python.exe to PATH**.
3. Put the [`memory_keeper`](memory_keeper) folder anywhere you like. Keep its files together.
4. In the app, go to **Settings > Characters & Memory** and set **Consolidate Every N Card Messages (0 = off)** to **0**. The Memory Keeper turns the app's AI consolidation off for your companions and your Tav by itself, but not for other NPCs. This turns it off for everyone.
5. Close the app and double-click `Start BG3 AI with Memory Keeper.bat`. The first time it asks you to open the app yourself, so it can learn where it is. After that it opens the app for you.

**Every time you play**

1. Double-click `Start BG3 AI with Memory Keeper.bat` instead of opening the app.
2. Leave its window open while you play.
3. When you are done, close the app. The Memory Keeper saves the new memories and closes by itself.

**Good to know**

- New memories are added when the app is closed, so characters get them the next time you open it.
- If you close the app in the middle of playing, open it again with the same `.bat` file.
- It remembers for your Tav, Lae'zel, Shadowheart, Gale, Astarion, Wyll, Karlach, Halsin, Jaheira, Minsc and Minthara. To add someone else, such as an NPC you recruited, add their exact card name to `watch` in `options.json`. Everyone else still has their last 100 chat lines.
- Characters still note how they feel about others while they talk. Only the app's automatic AI rewrite of relationships stops, since it runs together with the consolidation.
- To make sure a character never forgets something, write it in `pins.json`. The [README in the folder](memory_keeper/README.txt) shows how.
- `Show What Characters Remember.bat` shows how much each character remembers. It doesn't change anything.
- If you reload a save to undo something, `forget_time.py` makes the characters forget it. See the README in the folder.
- It makes a copy of the cards before each change and keeps the last 10.

`options.json`, `pins.json` and the backups are created the first time you run it, in:
```
%APPDATA%\Godot\app_userdata\BG3-AI-App\tavs\<Your Tav>\memory_keeper
```

---

## Controls

| Action | Keyboard (default) | Controller |
|---|---|---|
| Open / close the Speak box | **F4** | set in MCM |
| Jump to the Thoughts field | **F5** | set in MCM |
| Jump to the Speech field | **F6** | set in MCM |
| Send | **F7** | set in MCM |
| Open / close the Roleplay Director | **F9** | |

Change any of these in **MCM → BG3AI**. Each key has an **Override Default** box that stops the key's normal game action.

---

## MCM options

| Tab | Options (default) |
|---|---|
| **Manual Speech Keys** | Keys for the Speak box (F4 to F7), each with **Override Default** |
| **Controller** | Controller buttons for the same four actions, each with **Override Default** |
| **Disabled Keys** | Up to 5 keyboard keys and 5 controller buttons to switch off |
| **Combat Log** | Show party members' thoughts in the combat log (off) · Show NPC thoughts when they speak (off) · Show NPC thoughts when they don't speak (off) |
| **Roleplay Director** | Roleplay Director button · Open/Close Window key (F9) · Open the window when a save loads (off) · Default hearing distance (1.0, a normal voice) |
| **Fights** | Enemies who leave a fight become neutral (on; most of the others need it) · NPCs who give up or run leave the fight (on) · Enemies you talk to in a fight answer you (on) · Downed enemies leave once the others gave up (on) · Stabilise downed enemies after talking (on) · XP for enemies who surrender, percent of a kill (50) · Enemies who gave up leave when talked into it (on) · Enemies who left can come back for revenge (on) |
| **Banter** | Base-game banter: Normal, Less often or Off (Normal) · Minutes before a repeat (5) · No more banter from characters who have talked through the AI (on) · Include companions' party banter (on) |
| **Party** | NPCs join as clones (on) · The original stands in for conversations and cutscenes (on) · Others brush off a clone who starts a conversation (on) · Strip the dead and looted (on) · A table of everyone you recruited, to choose whose original stays away |
| **Compatibility** | Remove mod names under NPC names (on) |

---

## Console commands

You don't need any of these to play. They are for checking things and fixing things by hand. This is every command in the mod.

- Type them in the Script Extender console, with the `!` in front. Press Enter in the console first if it isn't taking input.
- They all run on the server side of the console, except `!bg3ai_director`, which runs on the client side. Type `server` or `client` to switch.
- `<name>` means the character's name as shown in game, and `[ ]` means optional. A GUID is the long ID the game gives every character and item. Most commands take one in place of a name.
- For clones, `<name>` can also be the number from `!bg3ai_clone_status`, and the start of the name is enough. With `!bg3ai_clone_original`, `!bg3ai_clone_look` and `!bg3ai_clone_scene`, use the number or just the first word of a longer name.

### Roleplay Director

| Command | What it does |
|---|---|
| `!bg3ai_director` | Opens or closes the Roleplay Director (same as F9). |

### Fights and peace

| Command | What it does |
|---|---|
| `!bg3ai_peace_test <line>` | Shows what peace detection makes of a line: would leave the fight, would run, or would stay, and which words decided it. Add `\|\| <thought>` to test a thought too, and another `\|\| <what you said before>` to test it as an answer to you. |
| `!bg3ai_combat_talk` | During a fight, lists the enemies: who is down, who can answer, who still owes you an answer and whether someone gave up. |
| `!bg3ai_combat_talk <line>` | During a fight, shows who that line would be for and whether it counts as calling for an end to the fight. |
| `!bg3ai_standdown <name>` | Takes someone out of their fight and makes them neutral now. Works on bosses too, so be careful. |
| `!bg3ai_standdown_undo <name>` | Gives them back their old faction and group. |
| `!bg3ai_standdown_list` | Lists everyone the mod has made neutral in this save. |
| `!bg3ai_stabilise` | Lists who is down nearby. |
| `!bg3ai_stabilise <name>` | Helps a downed character up as a neutral, even if the setting is off. They have to be out of the fight first. (`!bg3ai_stabilize` does the same.) |
| `!bg3ai_surrender_xp` | Lists everyone who gave up, what a kill would pay and what was paid for them. |
| `!bg3ai_surrender_xp pay` | Pays the XP for those who gave up and haven't been paid for yet. |

### Enemies who left the area

| Command | What it does |
|---|---|
| `!bg3ai_leavers` | Lists the enemies who left or were told to go, and whether they hold a grudge. |
| `!bg3ai_leavers test <line>` | Shows how a line reads: as you telling them to go or stay, as their answer, and whether it shows a grudge. |
| `!bg3ai_leavers go <name>` | Sends away someone who gave up. |
| `!bg3ai_leavers here <name>` | Brings back someone who left, peacefully, or stops someone who is on their way out. |
| `!bg3ai_leavers revenge` | Brings those with a grudge into the fight you are in right now. |

### Base-game banter

| Command | What it does |
|---|---|
| `!bg3ai_banter_status` | Shows the banter settings, who has talked through the AI, and which banter was played or stopped lately and why. |
| `!bg3ai_banter_forget <name>` | Gives someone their base-game banter back until they talk through the AI again. Use `all` in place of a name for everyone. |

### Clones (recruited NPCs)

| Command | What it does |
|---|---|
| `!bg3ai_clone_status` | Lists every clone, who is waiting to join and what is being made, with details. Also saved in `bg3ai_npc_clones.log`. |
| `!bg3ai_clone_start <name>` | Starts a clone join by hand for someone close by. Use `nearest` in place of a name for the closest NPC. |
| `!bg3ai_clone_pick <GUID>` | If the mod didn't find the character you just made in character creation, tells it which one it is. |
| `!bg3ai_clone_cancel` | Forgets the clone being made and everyone waiting to join. |
| `!bg3ai_clone_dismiss <name>` | The clone leaves the party, the same as if they left by themselves. |
| `!bg3ai_clone_rejoin <name>` | A clone who left comes back to the party. |
| `!bg3ai_clone_original <name> [away or back]` | Sets whether the original stays away when the clone leaves (the same as the table in MCM > BG3AI > Party). Without `away` or `back` it switches to the other one. |
| `!bg3ai_clone_bring <name>` | Teleports a clone to you. |
| `!bg3ai_clone_things <name>` | Moves what the NPC wears and carries to the clone again, if something was left behind. |
| `!bg3ai_clone_strip <name>` | Takes the clothes out of the clone's look again, and gives them as items if they are missing. |
| `!bg3ai_clone_look <name> [ours or disguise]` | Puts the NPC's look on the clone again. `ours` is the mod's own way, `disguise` is the game's Disguise way. The one you pick is kept for later clones too. |
| `!bg3ai_clone_scene <name> [in or out]` | `in` makes the original NPC stand in for the clone, `out` brings the clone back. Use `out` if a clone doesn't come back after a conversation. |
| `!bg3ai_clone_undo <name>` | Removes a clone for good. The original comes back with their things, and what you gave the clone goes to you. |

### Names and items

| Command | What it does |
|---|---|
| `!bg3ai_fixnames` | Removes mod names from NPC names now. |
| `!bg3ai_clear_item_owner <item GUID> [new owner]` | Frees an item an NPC still owns, so picking it up isn't stealing, or gives it to a new owner. |

### Speech and thoughts

| Command | What it does |
|---|---|
| `!bg3ai_speech_pool` | Shows the nine speech slots and whether they work. Add `legacy` to use the old two slots until you restart, `default` to switch back, or `reset` to give slots that were dropped another try. |
| `!bg3ai_speech_resources` | Lists the speech slots with their technical IDs. |
| `!bg3ai_thoughts_status` | Shows which thought switches are on. |
| `!bg3ai_speak <text>` | Your character says the text. |
| `!bg3ai_speak_as <who> <text>` | Someone else says it. `<who>` is `host` (your character), `current` (the one you have selected) or a GUID. |
| `!bg3ai_speak_with <slot> <who> <text>` | The same, using one certain speech slot, for example `bg3ai_line_01`. |
| `!bg3ai_emote_test <spell ID>` | Shows how an emote would be described to the AI, without sending anything. |

### Connection to the app

| Command | What it does |
|---|---|
| `!bg3ai_bridge_status` | Shows whether the mod is checking for messages from the app, and how often. |
| `!bg3ai_bridge_paths` | Shows the folders and files the mod and the app use to talk. |
| `!bg3ai_bridge_start [milliseconds]` | Starts checking for messages, optionally with how often to check. |
| `!bg3ai_bridge_stop` | Stops checking. Characters won't say what the app sends until you start it again or load a save. |
| `!bg3ai_bridge_poll` | Checks for messages once, now. |
| `!bg3ai_bridge_write` | Writes a test message to the app's folder, to see if writing works. |
| `!bg3ai_bridge_seed_speak <text>` | Puts a line in the folder as if the app had sent it, so your character should say it. Tests the way from the app to the game. |
| `!bg3ai_bridge_seed_speak_as <who> <text>` | The same for another speaker (`<who>` as in `!bg3ai_speak_as`). |

### What the AI is told

| Command | What it does |
|---|---|
| `!bg3ai_nearby_now` | Takes a new look at who is around you, now. |
| `!bg3ai_nearby_status` | Shows whether that look-around is running, how far it reaches, how often it runs and how many characters it found last. |
| `!bg3ai_inventory_debug <name> [item]` | Shows how many items the mod sees on someone and whether it finds a certain item. One-word names or a GUID. |
| `!bg3ai_equipment_debug <name>` | Shows what the mod sees someone wearing. One-word names or a GUID. |
| `!bg3ai_class_debug <name>` | Shows the class and level information the mod sees. One-word names or a GUID. |
| `!bg3ai_party_debug <name>` | Shows whether someone counts as a party member or a follower. One-word names or a GUID. |
| `!bg3ai_time_status` | Shows the save's timeline and the current fight, as sent to the app. |
| `!bg3ai_save_checkpoint` | Makes a new timeline checkpoint and tells the app, as if you had saved. It does not save your game. |

<details>
<summary><b>Only for testing and modding (leave these alone unless you know what you are doing)</b></summary>

In this group, `<slot>` is a speech slot such as `laezeltest`, `shartspeak` or `bg3ai_line_01`.

| Command | What it does |
|---|---|
| `!bg3ai_ping` | Answers "pong" if the mod is running. |
| `!bg3ai_host` | Shows the ID of your character. |
| `!bg3ai_host_selection_probe` | Shows which character the game counts as yours and as selected. |
| `!bg3ai_speaker_probe <who>` | Shows a speaker's ID and which dialogue they are in. |
| `!bg3ai_osi [word]` | Lists the game's script functions with that word in their name (`dialog` if you leave it out). |
| `!bg3ai_debug_text <text>` | Shows a debug text above your character. |
| `!bg3ai_get_dialog` | Shows which dialogue your character is in. |
| `!bg3ai_stop_dialog` | Asks the game to stop the dialogue your character is in. |
| `!bg3ai_dialog_capture_probe [dialogue number]` | Writes the technical details of the running base-game dialogue to `dialog_capture_probe.json`. |
| `!bg3ai_known_dialogs` | Lists the dialogues the mod uses for speech, with their IDs and current text. |
| `!bg3ai_dialog_probe <slot>` | Shows the technical details of one speech slot. |
| `!bg3ai_probe_all_dialogs` | Checks whether the game finds lines in each of those dialogues. |
| `!bg3ai_loca_get <handle>` | Shows the game text behind a text handle. |
| `!bg3ai_loca_set <handle> <text>` | Replaces that game text until you restart the game. |
| `!bg3ai_loca_get_known <slot>` | Shows the current text of a speech slot. |
| `!bg3ai_loca_set_known <slot> <text>` | Changes the text of a speech slot without saying it. |
| `!bg3ai_say_dialog <slot> <text>` | Your character says the text, started as a normal dialogue. |
| `!bg3ai_say_behavior <slot> <text>` | The same, started as a behaviour dialogue. |
| `!bg3ai_say_auto <slot> <text>` | Tries the behaviour way first, then the normal way. |
| `!bg3ai_say_candidates <slot> <text>` | Tries every ID of that slot until one works. |
| `!bg3ai_say_candidates_as <slot> <who> <text>` | The same for another speaker. |
| `!bg3ai_say_all_known <text>` | Tries all of those dialogues in turn until one works. |

</details>

---

## Troubleshooting

**Nobody answers.**
- Check that the app is running and **Test Paths** passes.
- Check that your API key is set and has credit.
- Check that the characters are within the response radius. A log line such as *"candidate skipped… no longer in the current event player range"* means that character was too far away when the event happened.

**Things act strangely after loading a different save or starting a new game.**
- Restart the game once with the app open. That clears any leftover state from the previous session.

**Characters remember things that didn't happen.**
- Memory consolidation needs a model that can handle long, structured output. Give the consolidation task a stronger model.
- You can roll a card back to a backup, or edit it by hand.
- Or use the [Memory Keeper](#memory-keeper), which needs no AI.

**The Memory Keeper says Python was not found.**
- Install Python again with **Add python.exe to PATH** ticked, then restart your PC.

**The Memory Keeper says `settings.json` was not found or has no `active_tav`.**
- Open the app once and select your Tav, then try again.

**Lines missing from the combat log.**
- Make sure you are on the latest `BG3AI.pak` and that the old `RoleplayMod.pak` is gone.
- Run `!bg3ai_speech_pool`. All nine slots should show as working.

**An NPC agreed to join, but nothing happened.**
- Character creation waits until the fight or conversation you are in is over.
- Run `!bg3ai_clone_status` to see what is waiting. `!bg3ai_clone_start <name>` starts it by hand.

**An enemy agreed to peace but keeps fighting.**
- Peace detection is strict on purpose, so it misses some lines. Use **Leave combat** in the Roleplay Director, or `!bg3ai_standdown <name>`.

**No XP for a surrender, or enemies won't leave the area.**
- **Enemies who leave a fight become neutral** (MCM → BG3AI → Fights) has to be on.

**Someone left the area by mistake.**
- Run `!bg3ai_leavers here <name>`.

**NPC names show a mod's name on a second line.**
- Turn on **Remove mod names under NPC names** (MCM → BG3AI → Compatibility), or run `!bg3ai_fixnames`.

**Problems after an update.**
- Remove every older copy of the mod. This is the most common cause.

---

## Costs, privacy and limits

- **Cost:** cloud AI models charge per use. The cost depends on the model you choose and how much everyone talks, not on how many hours you play.
  - As an example, a day of play with a lot of talking on `deepseek/deepseek-v4-flash` through OpenRouter typically costs me $0.50 to $1, about $0.77 on average. 100 requests cost about $0.30 to $0.50, and an hour of non-stop talking is about 100 requests.
  - Requests get bigger as characters build up memories, so a new playthrough is cheaper. The [Memory Keeper](#memory-keeper) saves the cost of AI memory consolidation.
  - OpenRouter also lists some free models, but they are often full and limited to a number of requests a day. Plan on depositing $10.
- **Privacy:** your API key and character cards are saved on your PC. Each request sends the scene, the dialogue and that character's details and memories to the AI provider *you* choose. If you run the AI locally, nothing leaves your network.
- **Content:** what characters say depends on the model and your custom instructions. Pick a model whose content policy suits you. BG3SX scenes and clone nudity only come into play if you use them.
- **Thoughts overhead:** a thought shown in the combat log also appears over the character's head for a moment, because the game only logs lines a character "says".
- **Language:** English only.
- **Multiplayer:** built and tested in single-player.

---

## Run the AI on your own PC (KoboldCpp or LM Studio)

*No OpenRouter, no cost per message, and nothing you type leaves your PC. You need a lot of graphics card memory, though.*

BG3AI's characters get their words from an AI model. Normally the BG3 AI App sends every request to OpenRouter, an online service that charges a little per message. This guide shows how to run the model on your own PC instead, with **KoboldCpp** or **LM Studio**, and how to point the app at it.

- [The short answer: how much VRAM?](#the-short-answer-how-much-vram)
- [Is it right for you?](#is-it-right-for-you)
- [Why it needs so much](#why-it-needs-so-much)
- [What fits on your card](#what-fits-on-your-card)
- [Step 1: Pick a model](#step-1-pick-a-model)
- [Step 2, option A: KoboldCpp (recommended)](#step-2-option-a-koboldcpp-recommended)
- [Step 2, option B: LM Studio](#step-2-option-b-lm-studio)
- [Step 3: Point the BG3 AI App at your PC](#step-3-point-the-bg3-ai-app-at-your-pc)
- [Step 4: Make requests smaller](#step-4-make-requests-smaller)
- [Each time you play (one computer)](#each-time-you-play-one-computer)
- [Play on your laptop, run the AI on your desktop](#play-on-your-laptop-run-the-ai-on-your-desktop)
- [Link the two computers with "Pair a PC"](#link-the-two-computers-with-pair-a-pc)
- [Local AI troubleshooting](#local-ai-troubleshooting)
- [Good to know about local AI](#good-to-know-about-local-ai)

### The short answer: how much VRAM?

- **The AI on the same graphics card as the game:** 16 GB is the bare minimum (a small model, with the game at 1080p). 24 GB is recommended.
- **The AI on a second graphics card or a second PC:** 12 GB or more on that card. This is the best setup if you have a gaming laptop and a desktop: see [Play on your laptop, run the AI on your desktop](#play-on-your-laptop-run-the-ai-on-your-desktop).
- **8 GB or less:** stay with OpenRouter.

To see how much VRAM you have, open Task Manager (Ctrl+Shift+Esc), click **Performance**, then your GPU. "Dedicated GPU memory" is your VRAM.

### Is it right for you?

- **Good:** no cost per message, private, and it works without internet.
- **Two computers?** Play on a laptop at full settings and let a desktop run the AI. See [Play on your laptop, run the AI on your desktop](#play-on-your-laptop-run-the-ai-on-your-desktop).
- **The catch:** on one computer, the game and the AI share the graphics card. Replies take longer than with OpenRouter, and a model that fits on a home PC is smaller and less clever than the big online ones.

### Why it needs so much

**The game:** Baldur's Gate 3 uses about 6 GB of VRAM at 1080p, 8 GB at 1440p and 10 GB at 4K, and Windows needs about 1 GB more. DirectX 11 uses 1 to 2 GB less than Vulkan.

**The model:** it needs about the size of its file, plus room for the context, plus about 1 GB.

**The context:** this is how much text the model can take in at once, counted in tokens (a token is about three quarters of a word). Every BG3AI request carries a lot: the scene, the character's biography, memories, relationships and equipment, and the recent chat log. In a long playthrough with settings close to the app's defaults, requests measured **28,000 to 86,000 tokens**, typically about 45,000. A new game starts smaller, and requests grow as characters build up memories and relationships.

A home PC can't hold that much next to the game, so for local play:

- Lower the app's prompt settings ([Step 4](#step-4-make-requests-smaller)). That makes requests much smaller.
- Set the context to at least **32768** tokens (32K), or **65536** (64K) if your card has room.

If a request is bigger than the context, KoboldCpp quietly cuts off its start, which is where the instructions and the character's own description are.

With the 8-bit cache from Step 2, the context costs:

| Model | 32K context | 64K context |
|---|---|---|
| 8B | about 2 GB | about 4 GB |
| 12B and 24B (the Mistral-based picks below) | about 2.7 GB | about 5.3 GB |
| Gemma 4 12B, with Allow SWA | about 1 GB | about 1 to 2 GB |

### What fits on your card

**The AI on the same card as the game:**

| Your card | What fits next to the game |
|---|---|
| 8 GB or 12 GB | Not enough room. Use OpenRouter, or run the AI on another PC. |
| 16 GB | An 8B model with 32K context (about 8 GB), with the game at 1080p. |
| 24 GB | A 12B model with 64K context (about 14 GB). **Recommended.** |
| 32 GB | A 24B model with 64K context (about 21 GB). |

**The AI on a second card or a second PC** (the game keeps all of your main card, and the AI gets all of the other one):

| That card | What fits |
|---|---|
| 8 GB | An 8B model with 32K context. |
| 12 GB | A 12B model with 32K context. |
| 16 GB | A 12B model with 64K context. |
| 24 GB | A 24B model with 64K context. |

The "B" in a model's name means billions of parameters. Bigger models write better and follow instructions better, but they need more memory and are slower.

**Check any model yourself:** add its file size, the context and 1 GB, plus what the game uses if it's on the same card. If the total is more than your VRAM, part of the model moves to normal RAM and everything gets much slower, the game included.

### Step 1: Pick a model

Models come from Hugging Face as **GGUF** files. Each model is offered in several sizes, called quants. Pick **Q4_K_M**, the usual balance between size and quality. KoboldCpp and LM Studio can both search for and download models for you (see Step 2), so all you need is the name.

Good picks in December 2026:

| Size | Model | Q4_K_M file |
|---|---|---|
| 8B | [Anubis-Mini-8B-v1](https://huggingface.co/TheDrummer/Anubis-Mini-8B-v1-GGUF) | about 4.9 GB |
| 12B | [Rocinante-X-12B-v1](https://huggingface.co/bartowski/TheDrummer_Rocinante-X-12B-v1-GGUF) | about 7.5 GB |
| 24B | [Cydonia-24B-v4.3](https://huggingface.co/bartowski/TheDrummer_Cydonia-24B-v4.3-GGUF) | about 14.3 GB |

These are roleplay versions of Llama and Mistral models, and they're less likely to refuse dark or adult scenes. If characters act oddly or ignore the scene, try an official model, which follows instructions best: [Mistral-Small-3.2-24B-Instruct](https://huggingface.co/bartowski/mistralai_Mistral-Small-3.2-24B-Instruct-2506-GGUF) or [gemma-4-12B-it](https://huggingface.co/bartowski/gemma-4-12B-it-GGUF).

**Gemma 4 models need far less memory for the context** (about 1 to 2 GB at 64K for a 12B), so they suit smaller cards. Examples are gemma-4-12B-it and its roleplay version [Gemma-4-12B-StyleTune](https://huggingface.co/mradermacher/Gemma-4-12B-StyleTune-GGUF). In KoboldCpp, tick **Allow SWA** on the Context tab and **Use Jinja** on the Quick Launch tab for them. Without Allow SWA they need much more memory, not less. LM Studio handles both by itself.

Avoid:

- "Thinking" models, such as Qwen 3.5 and newer. They think at length before every answer, which makes each reply much slower.
- Old Llama 3 roleplay models such as Stheno or Lunaris. Their context is only 8K.
- Random "uncensored" or "abliterated" re-uploads. Get models from the author's own page or from well-known uploaders such as bartowski and mradermacher.

New models come out all the time, so it's worth checking what people recommend now.

### Step 2, option A: KoboldCpp (recommended)

The BG3 AI App is set up for KoboldCpp out of the box, so this is the easiest way.

1. Go to the [KoboldCpp download page](https://github.com/LostRuins/koboldcpp/releases/latest). Download **koboldcpp.exe** for an NVIDIA card, or **koboldcpp-nocuda.exe** for an AMD or Intel card. If the normal version won't start on an older PC, try **koboldcpp-oldpc.exe**.
2. Put it in its own folder and double-click it. If Windows SmartScreen warns you, click **More info**, then **Run anyway**.
3. On the **Quick Launch** tab:
   - **Backend:** Use CUDA for NVIDIA, or Use Vulkan for AMD and Intel. It's usually picked for you.
   - **GGUF Text Model:** click **Browse** and pick your model file. Or click **HF Search** to get one from Hugging Face right there: type the model's name, click **Search Huggingface**, pick the Q4_K_M quant and click **Confirm Selection**. It downloads into the KoboldCpp folder when you click Launch.
   - **Context Size:** 32768, or 65536 if your card has room.
   - **GPU Layers:** leave it at -1 (Auto).
   - **Use FlashAttention:** leave it ticked.
4. On the **Context** tab, set **Quantize KV Cache** to **q8_0**. This halves the memory the context needs and barely changes the quality.
5. Click **Save Config** and save the settings as a `.kcpps` file next to koboldcpp.exe.
6. Click **Launch**. When the model has loaded, KoboldAI Lite opens in your browser at http://localhost:5001. Type a message there to check that the model answers.
7. Close the KoboldCpp window to stop the AI.

From now on, drag your `.kcpps` file onto koboldcpp.exe to start KoboldCpp with your settings straight away. Leave the port at 5001 (Network tab): that's where the app looks.

### Step 2, option B: LM Studio

The app was made for KoboldCpp, and LM Studio hasn't been tested with it yet. If it doesn't work, use KoboldCpp.

1. Download and install LM Studio from [lmstudio.ai](https://lmstudio.ai/download).
2. Click the search icon (magnifying glass) on the left, search for your model, pick the Q4_K_M version and click **Download**.
3. If there's no **Developer** tab on the left, turn on Developer mode in LM Studio's Settings.
4. Open the **Developer** tab. In **Server Settings**, set **Server Port** to **5001**, so the app finds LM Studio at its usual address.
5. Load your model: open the model loader at the top of the window and tick **Manually choose model load parameters**. Pick your model and tick **Show advanced settings**. Set the context length to 32768 (or 65536) and GPU offload to the maximum. If you see K and V cache quantization, set both to Q8_0. Then load it.
6. Turn the server on with the switch at the top left of the Developer tab.
7. Keep only that one model loaded. The app doesn't name a model, so LM Studio has to use the loaded one.

Leave LM Studio open while you play.

### Step 3: Point the BG3 AI App at your PC

1. In the BG3 AI App, open the **Prompts** tab.
2. In **Prompt Library**, pick **roleplay_response**.
3. Under **Prompt Routing**, set **Provider** to **KoboldCPP**. This setting works for LM Studio too. **KoboldCPP Endpoint** should say `http://127.0.0.1:5001/v1/chat/completions`.
4. Set **Max Output Tokens** (see [Step 4](#step-4-make-requests-smaller)), then click **Save Override**.
5. Do the same for `combat_roleplay_response`, `manual_speech_rewrite`, `direct_message`, `relationship_update`, `character_generation`, `character_update` and `character_consolidation`.

The tool entries (`tool.attack`, `tool.give_gold` and so on) have no Provider box: they're part of the roleplay requests.

If you never entered an OpenRouter key, the Provider is already KoboldCPP. Set Max Output Tokens anyway.

- **LM Studio on its own port, or the AI on another PC:** put that address in KoboldCPP Endpoint instead, for example `http://127.0.0.1:1234/v1/chat/completions`.
- **Don't use the OpenRouter provider with LM Studio.** It asks for a JSON mode that LM Studio refuses (still the case in LM Studio 0.4.21).
- **Mixing is fine:** each prompt has its own Provider. For example, you can run the replies locally and keep `character_consolidation` (the memory summaries) on OpenRouter.

### Step 4: Make requests smaller

In the BG3 AI App, under **Settings > Characters & Memory**:

| Setting | For local play | Default |
|---|---|---|
| Chat Log Entries In Prompts | 30 | 100 |
| Relationship Summaries In Prompts | 4 | 10 |
| Nearby Characters In Prompts | 8 | 24 |

With a 64K context you can roughly double these.

**Max Output Tokens** (Prompts tab, for each prompt): 1024 for `roleplay_response`, `combat_roleplay_response`, `manual_speech_rewrite` and `direct_message`. A normal reply is 100 to 300 tokens. Leave the others at 4096, because they write longer texts. KoboldCpp keeps this much of the context free for the answer, so 4096 on every prompt wastes 3,000 tokens of room.

**Settings > Roleplay > Max AI Speakers Per Event:** 1 or 2. Each speaker is a separate request, and they're answered one after another.

**Check the size in KoboldCpp:** after each reply, its window prints a line with **CtxLimit**, for example `CtxLimit:24310/32768`. The first number is how much of the context that request and its reply used. If it gets within about 1,000 of the second number, requests are being cut. Lower the settings above further, or raise the Context Size.

**In the game:** turn texture quality down one step and cap the frame rate (for example at 60), so the card has room and time left for the AI. Choosing DirectX 11 instead of Vulkan in the game's launcher also saves 1 to 2 GB.

### Each time you play (one computer)

1. Start the game as usual (with the BG3 AI App) and load your save.
2. Then start the AI: drag your `.kcpps` file onto koboldcpp.exe, or open LM Studio, load your model and turn the server on.

The AI goes last because KoboldCpp's Auto GPU Layers fits the model into the VRAM that is free when it starts. The game should take its share first.

### Play on your laptop, run the AI on your desktop

If you have two computers, this is the best way to run the AI yourself. The laptop (or your main PC) runs the game at full settings with its whole graphics card, and it stays cooler. The desktop gives the AI all of its VRAM. It works without internet: the two only need to be on the same home network, so your router has to be on, but the internet can be down. There's no cost per message, and everything stays in your home.

The steps here only need KoboldCpp on the desktop. The app can also link the two computers by itself: see [Link the two computers with "Pair a PC"](#link-the-two-computers-with-pair-a-pc).

**On the desktop (the AI):**

1. Set up KoboldCpp as in [Step 2, option A](#step-2-option-a-koboldcpp-recommended). Pick the model and context size from the second-card table in [What fits on your card](#what-fits-on-your-card), for example a 24B model with 65536 context on a 24 GB card.
2. Click **Launch**. KoboldCpp accepts connections from your home network by itself. Leave the port at 5001.
3. The first time, Windows Firewall asks whether to allow KoboldCpp. Allow it on private networks. Also make sure Windows treats your home network as private: in **Settings > Network & internet**, open your connection's properties and set **Network profile type** to **Private network**.
4. Find the desktop's address: open Command Prompt, type `ipconfig` and look for **IPv4 Address**, for example 192.168.1.50.
5. Optional: in your router's settings, reserve that address for the desktop (often called a DHCP reservation), so it stays the same after a restart.

**On the laptop (the game):**

1. Test the connection: open a browser and go to the desktop's address with `:5001` at the end, for example http://192.168.1.50:5001. KoboldAI Lite should open. If it doesn't, check the desktop's firewall and network profile.
2. In the BG3 AI App, do [Step 3](#step-3-point-the-bg3-ai-app-at-your-pc) with the desktop's address in **KoboldCPP Endpoint**, for example `http://192.168.1.50:5001/v1/chat/completions`.
3. Do [Step 4](#step-4-make-requests-smaller). With a 64K context on the desktop, you can roughly double the values there.

**Each time you play:** start KoboldCpp on the desktop (drag your `.kcpps` file onto koboldcpp.exe), then play on the laptop as usual. The order doesn't matter, because the game and the AI don't share a graphics card.

**Tips:**

- Wi-Fi works fine, and a network cable is steadier. A request is only a few hundred KB of text, so the network adds almost no delay.
- Using LM Studio on the desktop instead? Turn on **Serve on Local Network** in its Server Settings.
- If replies stop after a restart, the desktop's address may have changed. Run `ipconfig` again.
- Never forward this port to the internet on your router.

### Link the two computers with "Pair a PC"

The BG3 AI App can also link two computers by itself. You never type an address, so nothing breaks when the desktop's address changes, but the app has to be open on both computers. The link is encrypted, stays on your home network and needs no internet. These steps haven't been tried on two real computers yet, so if you get stuck, use [the section above](#play-on-your-laptop-run-the-ai-on-your-desktop).

**Pair them (only once):**

1. Copy the app's folder to the desktop PC, and start the app on both computers. If Windows Firewall asks about it, allow it.
2. On the desktop, open **Settings > Connections**. Under **Paired App**, click **Pair a PC**, then **Generate code**.
3. On the laptop, click **Pair a PC** in the same place, type the code and click **Enter code**. You have two minutes.
4. Both now show a number. If it's the same on both, click **Codes match** on the desktop within 45 seconds.
5. Wait until both say "Linked" before you close the pairing window. Closing it early cancels the pairing.

After that, the two apps find each other whenever both are open. Now choose what the desktop does.

**Choice A: the desktop only runs the AI.** Your characters and settings stay on the laptop.

1. On the desktop, start KoboldCpp and leave the BG3 AI App open. There's nothing to set in it.
2. On the laptop, do [Step 3](#step-3-point-the-bg3-ai-app-at-your-pc) and [Step 4](#step-4-make-requests-smaller). Keep `http://127.0.0.1:5001/v1/chat/completions` in KoboldCPP Endpoint: the desktop makes the call, so this address means the desktop itself.
3. On the laptop, under Paired App, set **Run model calls on** to **Paired PC**. Leave "Use prompts from" and "Use provider settings from" on This PC.
4. Click **Test Model Route**. It should say "Model route connected."

**Choice B: the desktop runs the whole app.** The laptop only runs the game and passes messages along. Your characters, their memories and the Console are on the desktop, like a second screen.

1. On the laptop, under Paired App, click **Enable Router Mode** (it has nothing to do with your internet router). The app restarts with just one page. Leave it open while you play.
2. On the desktop, set up the app as if you played there: your Tav, then [Step 3](#step-3-point-the-bg3-ai-app-at-your-pc) and [Step 4](#step-4-make-requests-smaller) with the usual 127.0.0.1 address.
3. Start KoboldCpp on the desktop and load your save on the laptop. Both apps should say "Paired PC connected. BG3 connected."

Characters you already have stay on the laptop. To move them, close both apps and copy the `tavs` folder from `%APPDATA%\Godot\app_userdata\BG3-AI-App` on the laptop to the same place on the desktop PC. Then pick your Tav in the desktop's **Characters** tab. Copy only that folder: the `lan_identity` folder next to it has to be different on each computer, or they won't link.

**Tips:**

- Each time you play, start KoboldCpp and the app on the desktop, then play on the laptop as usual.
- Choice A with some prompts on OpenRouter? Tick **Allow paired PC to use my saved API credentials** on the laptop, because the desktop makes those calls too.
- Choice B with your own prompts on the laptop? On the desktop, set **Use prompts from** to Paired PC.
- To leave Router Mode, click **Exit Router Mode** on the laptop.
- If they don't link, check that both are on the same home network (no guest Wi-Fi, no VPN). Then, on both, open **Windows Security > Firewall & network protection > Allow an app through firewall**, click **Change settings** and tick `bg3-ai-app.exe` under Private.

### Local AI troubleshooting

The BG3 AI App's **Console** tab shows each request ("LLM prompt started ... via KoboldCPP") and any errors. The common ones:

| What you see | What to do |
|---|---|
| Provider transport failed | The app can't reach the AI. Check that the KoboldCpp window is open (or LM Studio's server is on) and that the port in KoboldCPP Endpoint matches. |
| Provider HTTP 400 (or another number) | The AI program refused the request. With LM Studio, make sure exactly one model is loaded and that the request fits in its context length. If it still fails, use KoboldCpp. |
| The model returned invalid JSON | The reply was cut off. Raise Max Output Tokens for that prompt, for example to 2048. |
| Replies take ages, or fail after 3 minutes | The app gives up after 180 seconds. The model probably doesn't fit in VRAM and partly runs on the CPU, or the requests are too big. Use a smaller model or context, or lower the settings in [Step 4](#step-4-make-requests-smaller). |
| The game stutters or crashes | VRAM is full. Use a smaller model or context, turn the game's textures down, or move the AI to another PC. |
| Characters forget who they are or ignore the scene | Requests are being cut (see "Check the size" in [Step 4](#step-4-make-requests-smaller)), or the model is too small for the job. |

### Good to know about local AI

- **Speed:** a local model first reads the whole request, then writes the reply. For a 30,000-token request, the reading takes roughly 10 seconds on an RTX 4090 and 20 to 30 seconds on a mid-range 16 GB card. Writing a normal reply adds a few seconds. With the game on the same card, expect it to be slower.
- **Privacy:** with every prompt on KoboldCPP and the AI on your own PC, nothing you type leaves it.
- **Memories:** character cards, memories and relationships work the same with a local model.
- **Memory summaries** (`character_consolidation`) send the biggest requests and write the longest answers. If you have an OpenRouter key, it's fine to keep just that one on OpenRouter.

---

## Repository layout

```
Mods/BG3AI_6394b535-2ff8-79b6-93c1-49f9b5468f62/
  ScriptExtender/Lua/
    Server/    speech, actions, events, game context, dialogue capture, gifts,
               peace detection and stand-down, talking in fights, surrender XP,
               leaving and revenge, banter, party departure, NPC clones,
               emotes, expressions, BG3SX scenes, thoughts, Roleplay Director, bridge
      CloneLists/       story flags, tags, passives and statuses copied onto clones
      ImmersiveNudity/  the built-in ImmersiveNudity SE Patch
    Client/    Speak box, Roleplay Director window, MCM settings and recruits table,
               dialogue capture, pause detection
    Shared/    configuration, network channels, NPC name cleanup
    Emotes/    the built-in CLA's Emotes
  Story/       dialog resources used to speak AI lines
  Localization/English/
  MCM_blueprint.json
Public/BG3AI_6394b535-2ff8-79b6-93c1-49f9b5468f62/
  Content/       dialog bank entries, UI and the clone mesh resources
  Stats/         emote, expression and nudity spells and statuses
  RootTemplates/ clothing items for clones
  Shapeshift/    the rule that gives a clone the NPC's look
  GUI/, Assets/  emote icons
Public/Game/GUI/ emote icons
Generated/Public/BG3AI_6394b535-2ff8-79b6-93c1-49f9b5468f62/
  Assets/Characters/_Models/   the two meshes from BFPPSA
memory_keeper/                 the optional Memory Keeper (not part of the .pak)
BG3-AI-App.zip                 the BG3 AI App, by sectix (not part of the .pak)
```

Most tunable values are in `ScriptExtender/Lua/Shared/Config.lua`, each with a comment explaining what it does. Pack the `Mods`, `Public` and `Generated` folders into a `.pak` with your usual BG3 packing tool (for example BG3 Mod Manager or LSLib).

---

## Credits

- **sectix**: the original BG3AI mod and the BG3 AI App.
- **The-Draiken**: this version: everything under [Added by The-Draiken](#added-by-the-draiken), and the Memory Keeper.

Bug reports and suggestions are welcome in the GitHub issues.
