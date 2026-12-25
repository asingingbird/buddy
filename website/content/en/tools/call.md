# Call

Call is a voice conversation with a model. At its Beginner, Intermediate and
Advanced levels it's a tutor for practicing a spoken language: you talk, it
answers aloud, and it can point out grammar and pronunciation as you go. At
**Free talk** it's a conversation set up like a chat, by voice: its top bar
is Chat's, with the model, agent, skills, MCP servers and web access: see
[Free talk](#free-talk).

The Call tab is always available; starting a call needs working speech input
and output. Kokoro, the on-device voice, reads English only, so with Kokoro
**Options → Language** offers English alone. Choose a cloud read-aloud model in
[Voice and speech](../settings/voice.md) to practice other languages: the tab
then offers **Auto-detect** followed by English, 中文, Español, Français,
Deutsch, Italiano, Português, 日本語 and 한국어. Buddy doesn't check whether your
speech and voice models handle the language you pick; if one can't, the call
says so when it starts. A call left in another language with Kokoro doesn't
start: it says Kokoro's English-only sentence above the circle, where the
underlined **Settings → Voice & speech** opens Voice & speech, and pops it up
as a notification only the first time in each run of Buddy. **Options →
Voice** shows the same sentence with a **Voice & speech** button instead of
the voices.
With **Auto-detect**, speak any language: Buddy greets you and suggests topics
in the app's language, then answers in the language you last spoke, and
switches when you do. Auto-detect pins no recognition language (SenseVoice,
Qwen3 or the cloud model detects it; Deepgram gets its multilingual mode).
With Kokoro, **Read** and **Hear again** on a Chinese call show Kokoro's
English-only warning on every tap. In an
English call, a sentence in another script, such as a Chinese gloss, is skipped
while the rest is read; the first skip shows the same warning, once per call.
History search finds the calls holding every word you type, in any order, in
their titles or saved transcript turns, locally on your device (see
[Getting started](../getting-started.md#searching-a-list)).

If Call has no installed voice-input model, it doesn't start: it says “No
voice-input model installed. Download a free on-device model to start.” above
the circle, where the underlined “Download a free on-device model” opens
**Settings → Providers & models** at speech models; choose a model there and
explicitly tap its Download to start the transfer. The same warning pops up as
in Chat, Draw and Translate, but only the first time in each run of Buddy;
the notification center keeps one copy, whose link goes to the same place.
Opening Call again shows the sentence above the circle without another
notification.
If microphone permission is refused, Call explains: “Voice input needs microphone
permission. Enable it in system settings.” The same recovery message appears in
Translate and other voice-input tools; no recording starts without permission.

Without a reply model (including the followed Chat model), Call refuses at
the start: nothing is recorded or sent, and no greeting plays. It says so
above the circle, “No model is set to reply. Choose a reply model in
Options → Models.”, where the underlined **Options → Models** opens Options at
its Models tab. The same warning pops up as a notification only the first
time in each run of Buddy: opening Call again shows it above the circle
without another notification, until you quit and reopen Buddy; the
notification center keeps one copy of it. Once you choose a reply model, or a
model in Chat while Call follows it, the warning goes, and a tap on the circle
starts the call. [Free talk](#free-talk) uses only the model you choose in its
top bar, and says so in its own way: switching such a call to Free talk takes
the warning away, its notification too if it is still showing, and the
notification center keeps its copy.

## Start a call

1. Open Call; a fresh session starts automatically.
2. Tap while it's speaking to interrupt (**Tap to interrupt**). Your voice never
   interrupts the tutor: Buddy stops listening while the tutor thinks and speaks,
   so background noise can't cut it off. Listening resumes when the reply ends.
3. **Mute** stops sending your voice; tutor playback continues.
   **End** saves the call and leaves it idle on screen. Tap to continue listening
   in the same conversation without another greeting.

The model is told the date and time in UTC, not your local time, so it
doesn't greet you by the time of day or guess what time it is for you unless
you say. Your date may be a day earlier or later than UTC's: asked the day or
the date, it gives UTC's and says it may differ where you are.

If you're not sure what to say, **Show tips** shows openers. Topics are fetched
regardless of that setting. [Free talk](#free-talk) has neither.
The three suggested topics differ from call to call: each call starts the
model from three everyday areas drawn at random, and Buddy keeps the labels
of the last 12 topics it suggested on this device, with your settings, so
the next calls suggest others, also after you restart Buddy. It keeps only
those labels, never what you said.
Tips you explicitly request have a 35-second deadline; a failed request is logged
without a notice or interrupting your microphone or conversation. There is no
separate Stop aids button. Tap the circle to interrupt the tutor; **End** stops the call.
On a small screen or with large text, the topics scroll with the conversation,
and when space is still short the four buttons under the circle show only their
icons: hover over or long-press one to see its name. In the shortest windows,
such as a split screen, the circle moves to the conversation's right so a whole
line of the conversation still shows. An error message takes room of its own
too, but never that line's: the rest of a long error scrolls. The circle and
these buttons always stay on screen. In a window too narrow for all six of
the bar's buttons, **New session** and **Show tips** move down beside the
call's language.
**Scroll to latest message** hides while the conversation has no room for it
and two lines at your current text size, and returns when there is room
again. You can still scroll to the end while it is
hidden.
**New session** starts a fresh conversation, and past calls appear in your call
history, where you can replay them.
The wider history panel leaves part of the call visible; tap outside it to close.
Like Chat and Draw history, Call history has Rename and Delete actions. The
highlighted row is the call currently open.
Chinese History titles keep your chosen text size and show every character,
using more lines when needed. English titles still stop at two lines, and the
line underneath keeps its rules; fewer items fit and short windows need scrolling.
Tapping the highlighted row only closes History; it does not end the live call.
Deleting the displayed call leaves an idle replacement. **Undo** restores the
history row, but never ends a newer call or replaces a conversation you opened
after deleting it.

After End, or when opening a saved call, the idle circle says **Tap to continue**:
it resumes the displayed conversation. **New session** is the explicit fresh start.
An interrupted grammar check resumes when you continue, or completes
when you End; a completed failed check still needs Retry.
Returning to an idle History call also resumes interrupted checks without opening
the microphone.
Automatic titles run in the background: New and History do not wait for the model.
Sound-level pronunciation notes offer Read for the repeat phrase; US/UK recordings
are only offered for individual English words. A recording that can't play
says so in a notice, as in Lookup.
**Read** and **Replay** turn into a red **Stop** in the same place while
playing. Stop cancels Read; for your recording it pauses playback, and tapping
Replay again resumes it. Completion restores the original button.
While the tutor thinks or speaks, Read, Hear again and Replay wait grayed out; tap the circle to stop the tutor.



## Automatic titles

Calls without a picked topic or manual name get one title attempt after the third
non-empty, non-canceled learner turn. A shorter call is titled when it is saved
at End, New or before opening another saved call. No title or a failed request
still uses that attempt for the app run; your chosen topic or manual name stays.
**Settings → General → Title model** selects the model used for all automatic
titles. Without one, Call uses its reply model. A small, inexpensive model
works best.
Deleting a Call or Draw conversation stops its title request immediately,
including during Undo. Undo restores the saved conversation, not that request.
Deleting a call also stops its pronunciation check at once, so its recording
isn't sent after Delete; after Undo, that turn has no pronunciation feedback
and no Retry.
Opening another conversation without deleting still leaves the title running.


## Options

Tap the options to set up the call:
The sheet starts with an **Options** heading above the Models, Language, Voice,
Speed and Level tabs; the active tab is also announced as selected.
On narrow screens with large text, the tabs wrap into two visible rows. Every
label remains readable without horizontal scrolling. Where the sheet is short,
on a phone on its side or with large text, the Speed tab scrolls like the
others.

| Option | What it does |
| --- | --- |
| **Language** | The language you're practicing, or **Auto-detect** (with a cloud read-aloud model). |
| **Level** | **Beginner** (simple words, short sentences, slow), **Intermediate** (common words, conversational speed), **Advanced** (rich vocabulary, idioms, normal pace) or **Free talk** (a conversation about anything, set up as in Chat; no teaching, tips or checks: see [Free talk](#free-talk)). The first three also set pronunciation expectations: beginners focus on being understood; advanced learners work on consistent precision, not a native accent. |
| **Voice** | The voice that answers. |
| **Speed** | How fast it speaks. Slower is easier to follow. |

On-device Voice rows show each voice's gender, flag or country code and name,
and **Recommended** where it applies. Call and read-aloud share this list, but
keep separate voice selections.

## Free talk { #free-talk }

Choose **Options → Level → Free talk** to talk with a model about anything,
as you would in Chat, by voice: ask it questions, talk about the news, or
think something through. It isn't a tutor: it doesn't correct you or teach,
Call suggests no topics and offers no tips, and it answers in the call's
language unless you clearly switch to another one. The greeting still opens
the call.

- **Top bar.** Call's top bar becomes Chat's two rows: History, New session,
  the options, Search and Outline on the first, the model on the second. The
  options are Chat's: agent, skills, MCP servers, Keep context, reasoning,
  temperature and web access, each as in [Chat](chat.md). Free talk keeps
  its own choices for the next Free talk call, apart from any chat's. Web
  access starts on, so you can talk about the latest news; reasoning and
  temperature start at the model's defaults. Show reasoning isn't offered: a
  call shows no reasoning.
- **Model.** Free talk talks only with the model you choose in its top bar;
  it never uses the reply model or Chat's. Until you choose one, the model
  row reads **Select model** and the call doesn't start: nothing is recorded
  or sent, and no greeting plays. Where the conversation would be, Call
  says “Choose a model in the top bar first.” Choose one there and the call
  starts. With no model set up at all, it shows Chat's message, “Add a
  provider and model to get started”, with its **Providers & models**
  button, and “Free talk has no model to reply with. Add one in Settings →
  Providers & models.” pops up as a notification once in each run of
  Buddy. A Free talk call opened from History with no model says the same
  above the circle; once you choose a model, tap the circle to go on. If
  the model sends back no reply, Call says “The model returned no reply.
  Choose another model in the top bar.”
- **Tools.** With web access on and a model that has **Tool calls**, the
  model can search the web and read pages through your
  [Web access](../settings/web-search.md) engines, and use the tools of the
  MCP servers you turn on. While a tool runs, the circle shows that it's
  thinking. A tool that needs your approval shows Chat's approval card in
  the reply, which waits for your answer; tapping the circle answers Deny.
  As in Chat, once a reply has taken in an MCP server's output, reading a
  page asks first; a call you open again from History knows which of its
  replies did, so it asks only after those.
  The model names a source briefly when that helps ("according to the local
  paper") and never reads out a link or a source number. With no search
  engine, or a model without tool calls, the call still works without them,
  as Chat does.
- **Replies made to be heard.** The agent's instructions and skills come
  first, then Call asks for replies that read well aloud: short paragraphs,
  no lists, tables, code or links, numbers and dates as they're said, and a
  long answer summed up with an offer to go on. Anything that still slips
  through is left out of what's read aloud.
- **No checks.** What you say at Free talk isn't grammar- or
  pronunciation-checked, then or later, so it has no Grammar or
  Pronunciation chips; **Read** and **Replay** stay, and replies keep **Hear
  again** and **Report**. **Show tips** leaves the bar, **Redo** is grayed,
  and **Options → Models** is grayed, with a line saying that the top bar
  chooses the model.
- **Switching.** Changing the level between Free talk and a tutor level
  starts a new call of that kind, as changing the language does: a live call
  goes on as a new one, and a paused call stays paused until you tap. A call
  shows its kind's top bar from the moment it starts, and changing the level
  while it is still starting starts it again as the new kind.
  Changing between Beginner, Intermediate and Advanced applies from your
  next turn. In History, a Free talk call has its own icon, a speech
  bubble; opening one sets the level to Free talk, and opening a tutor call
  then sets it back to your last tutor level.

Search queries, pages and MCP tool calls go where Chat's go
([Privacy](../privacy.md)).

## Models

The reply and the grammar check can use different models:

- **Reply model**: answers you. **Follow chat model** uses whatever model Chat
  is set to. At [Free talk](#free-talk) the top bar chooses the model, and
  this tab is grayed.
- **Grammar-check model**: checks what you said. A small, fast cloud model is
  often the best choice here.
- **Pronunciation model**: an optional cloud model that listens to your recording
  and gives feedback. Only models with **Audio input (speech)** are offered.
  Choosing one sends your recording to that provider. When unset, Call shows no
  pronunciation chip or score; timing and pace are not pronunciation scores.

If a session grows longer than the reply model can read, the reply fails with
*"This session is too long for the current model. Start a new session, or
choose a model that handles longer sessions."*: start one with **New session**,
or choose a reply model with a larger context. Topic suggestions that can't fit
give the same notice. A grammar or pronunciation check that can't fit says
*"This text is too long for the current model. Choose a model that handles
longer text."*

## Feedback

After each thing you say at a tutor level, Call can show:

- **Grammar**: *Grammar OK*, or a correction with **Other ways to say it**.
  A failed grammar check keeps its chip, ending in ↻: tap it to check again,
  up to three tries in all. Newly saved failure details
  follow the app language when you change it; older saved diagnostics are kept
  as originally written.
  Grammar explanations and the usage notes under alternative phrases use your
  app language when generated. Corrected and alternative phrases stay in the
  language you are practicing. Saved teaching notes keep their original language.
- **Pronunciation**: a **0–100** estimate relative to the level selected when the
  recording is assessed, plus brief praise and up to three specific practice
  points. Beginners are assessed more leniently; advanced learners have higher
  sound and stress expectations. Intelligibility matters most, and accent alone
  is never penalized. Open the chip to see the assessed level, what to change
  and a model phrase to repeat. This is coaching, not a standardized exam grade.
  If the model cannot assess the audio or returns an invalid score, useful
  feedback may still appear without a number; Buddy never invents one.
  Advice follows your app language; practice phrases stay in the language you
  are learning. **Read** speaks the learner's text; **Hear again** replays the
  tutor's reply.
  A failed pronunciation check keeps its chip and cause. Retry (↻) is offered
  only with a selected pronunciation model and an available saved recording,
  while no check is running and fewer than three attempts have been used.
  Turning pronunciation Off removes Retry; choosing a model again restores it
  if the recording is available. Retry uses the model selected now.

Pronunciation feedback comes only from the selected cloud model. Calls keep
turn recordings for Replay even without scoring.

Recordings remain on the device until you delete their call; deleting the call
also deletes its recordings. Backups include them unless you select **Text only**.
Leaving the Call tab, or a Call page opened from **Tools**, pauses the call and
going back resumes it. Hiding or minimizing the app pauses it until you tap to
resume, also on a Call page you open again, even one you had already left
before hiding the app. On a phone, the screen stays on while a call is live, so
it doesn't lock mid-conversation; it can sleep again once the call is paused or
ended or you leave Call. A paused call is saved as **End** saves it, so it
doesn't hold up a backup or a restore or make quitting ask; going back to Call
continues the same call. If a call can't be saved, for example because the
device's storage is full, Call says so once and the call goes on; it keeps
trying to save.
Leaving Call stops Read and Hear again, and pauses Replay.
Word recordings stop too. Menus and dialogs leave playback running.

## Outline and search

**Outline** lists everything you said in the call, so you can jump back to
it, and **Search** finds a word or phrase anywhere in the transcript.

## Report

**Report** (the flag) beside **Hear again** under a tutor line says which model
and provider wrote it, as under a Chat reply; the greeting Buddy says to start a
call has none. Where the two don't fit side by side, Report moves under Hear
again, and Hear again's name wraps onto two lines rather than being cut. A
line **Redo** struck through keeps its Report, without Hear
again. **Hide reply** puts *"You hid this reply on this device."* in its
place; **Show** brings it back. A hidden line stays saved, but it has no Hear
again, hiding the line being read stops the voice, and later replies, tips, the
call's title and grammar checks leave it out. Search doesn't count it, while
History's search still finds the call by its words. It stays hidden after a
backup is restored.

The **Pronunciation** and **Grammar** feedback under your turn each has a
Report too, at the foot of its open panel. It names the model that wrote that
feedback (the pronunciation model that heard you, or the grammar model, which
may differ from the tutor's). **Hide result** puts *"You hid this result on
this device."* in place of that panel, with **Show**; the chip and its score
stay. Each is hidden on its own, stays hidden when you reopen the call from
History, and after a backup is restored. Topics and tips have no Report.
