BG3 AI memory keeper
====================

Long-term memory for BG3 AI characters, without an AI.

The BG3 AI app already sends each character's last 100 chat lines with every
prompt. What characters forget is everything older than that. The memory
keeper saves those older lines before they scroll away, keeps the important
ones, and writes them into each character's dynamic biography with a short
timeline of what happened and the facts you pin.

It needs no internet, no API key and costs nothing to run.


Setting it up (once)
--------------------
  1. Set up the BG3 AI app first. It has to have been opened once, with a
     Tav selected.
  2. Install Python 3.8 or newer from https://python.org. In the installer,
     tick "Add python.exe to PATH".
  3. Extract this folder anywhere. Keep its files together.
  4. In the app, go to Settings > Characters & Memory and set
     "Consolidate Every N Card Messages (0 = off)" to 0. The memory keeper
     turns the app's AI consolidation off for the characters it watches, but
     not for other NPCs. This turns it off for everyone.
  5. Close the app and double-click "Start BG3 AI with Memory Keeper.bat".


Every time you play
-------------------
Double-click "Start BG3 AI with Memory Keeper.bat" instead of opening the app.

  1. It writes the latest memory into the character cards.
  2. It opens the BG3 AI app.
  3. While you play it only reads. The app owns the cards while it is open.
  4. When you close the app it writes the new memory and closes itself.

Leave its window open while you play. If you close it early, the next start
still writes everything it had saved.

The first time, it may not know where the app is. It then asks you to open
the app yourself, learns where it is, and opens it for you after that.
If the app is already open when you start it, it simply waits for you to
close the app.

New memories reach the characters the next time the app opens, because the
app only reads character cards when it starts.


What a character remembers
--------------------------
Each watched character's dynamic biography gets these parts:

  ### Never forget         facts you pinned (pins.json)
  ### Story so far         battles, deaths, knock-outs, Raise Dead, level-ups
  ### Remembered moments   the most important older lines that are no longer
                           in the chat log: promises, plans, names, places,
                           the tadpole plot. Small talk and combat chatter rank low.
  ### Earlier notes        whatever the biography said before. Edit this part
                           in the app if you like; the keeper keeps it.

Nothing here repeats the recent chat log, because the app already sends that.

Watched by default: Lae'zel, Shadowheart, Gale, Astarion, Wyll, Karlach,
Halsin, Jaheira, Minsc, Minthara and your Tav. Companions without a card yet
are skipped until you meet them.


Your files
----------
They are in:

  %AppData%\Godot\app_userdata\BG3-AI-App\tavs\<Your Tav>\memory_keeper\

  pins.json     facts a character must never forget. You edit this.
  options.json  settings. You can edit this.
  memory.json   the saved older lines. Do not edit.
  keeper.log    what it did and when.
  backups\      copies of the cards from before each change (last 10).

They are created the first time you run it.


Pinning a fact
--------------
Open pins.json in Notepad and add a line under the character's exact card name:

  {
    "Lae'zel": [
      "We already spoke to Zevlor about the goblins."
    ],
    "Gale": [
      "I was promised a new robe."
    ]
  }

Save it. Mind the commas between entries. If you make a typo, the keeper
says which line is wrong and keeps using the last good version.


Settings (options.json)
-----------------------
  moments_chars      how much older conversation each character keeps
                     (default 4000 characters, about 20 lines)
  timeline_chars     how long the "Story so far" list may get (default 1000)
  watch              whose memory is kept. To add someone, such as an NPC you
                     recruited, add their exact card name here.
  include_npc_lines  also keep NPC lines spoken within npc_max_distance meters
  forget_patterns    phrases that must never be remembered
  important_words    words that make a line more likely to be kept
  minor_words        words that make a line less likely to be kept
  name_tags          extra text the game adds under some NPC names (the
                     Realms Restored mods); it is cut out of their lines
  disable_ai_consolidation
                     keeps the app's AI consolidation off on watched cards,
                     so it does not rewrite the biography (default true)
  app_path           the app's .exe, filled in automatically


Checking what they remember
---------------------------
Double-click "Show What Characters Remember.bat". It changes no character card.
For one character's full memory, in this folder run:

  python memory_keeper.py --preview "Astarion"


Forgetting something that never happened
----------------------------------------
If you reload a save to undo something (a fight you started by accident),
the characters still remember it. To make them forget it, note the times on
your PC clock, close the app, and in this folder run:

  python forget_time.py --from "2026-01-31 15:26" --to "2026-01-31 15:30"

That only shows what would go. Add --apply to do it. It removes chat lines,
relationship notes (and the score change each note made) and the keeper's
archived lines from that time, then rewrites the biographies. Add --wait to
start it while the app is still open: it waits until the app and the keeper
have closed. Copies of every changed file go to the rollbacks folder here.

Undo
----
Close the app. Copy the files from the newest folder in memory_keeper\backups\
back into tavs\<Your Tav>\characters\ (tav_card.json goes in tavs\<Your Tav>\).
