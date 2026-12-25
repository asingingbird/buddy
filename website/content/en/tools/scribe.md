# Scribe

Scribe works on a piece of writing. It is under **Tools**; you can move it onto
the main bar in [Settings → Navigation bar](../settings/index.md#navigation-bar).
**Search** (the magnifier at the end of the top bar) opens a search field above
the list, ready to type, to filter note titles, input and visible output text;
it is dimmed while no note has a title or input. The field stays above the
notes while you scroll them; in a short window, such as a phone on its side,
it scrolls with them. Clear the field to show every note again, or press
Escape, or **Search** again, to close the field and clear the search; adding
a note with **+** closes it too. Filtering does not change saved notes.
A note you are typing in stays listed even when it no longer matches, also
while you Tab to its own buttons; Search filters it again once you leave the
note. A note being run stays listed too, with its **Stop**; when it is done,
it stays only if its new result matches.
A nonempty search with no matching notes shows **No matches** just
below the field; clearing the query removes the message.

Pick a **Scribe model** at the top, then choose a mode:

| Mode | What it does |
| --- | --- |
| **Summarize** | Summarizes text you paste, or a web page from a link. |
| **Format** | Tidies up and formats your text. |
| **Rewrite** | Rewrites your text. |

**Add instructions** lets you steer the result, for example
*"one line, under 20 words"*. The field's hint reads *Extra instructions
(optional)*, and the field is only as tall as what you type, with its bulb and
× beside your words. **Refine**, **Elaborate** and **Shorten** are
Rewrite styles applied to your input, not to the previous result. They sit in
a row where their labels fit side by side (the desktop, a tablet, Chinese on a
phone) and one under another, full width, where they don't (English on every
phone). The **+** button starts a new note. Away from the end of the list, the
floating **Scroll to bottom** arrow takes you to the newest note and **+**, as
in Translate; it hides while you drag or fling the list.

While Summarize or Format runs, its action becomes a red **Stop** with a stop
icon. Running any Rewrite style replaces all three actions with one **Stop**.
Stopping or completing the request restores the original action button or the
three Rewrite actions.

In the main input, **Enter** inserts a new line. **Ctrl+Enter** and **Cmd+Enter**
do not run an action on any platform; tap the desired action button instead.
This is a long-text field, not a message composer, and Rewrite has three actions.

**Delete** removes a note. **Save** exports its Markdown through the desktop save
dialog or mobile share sheet, as a file named with the date and time you save
it (for example `scribe-note_20261124-153012.md`), then briefly shows a green
check and **Saved**
tooltip, without a success toast. A failed save is reported; cancellation is
silent. **Copy** copies the result. Once it has finished, **Read** reads it
aloud in the language Buddy detects and becomes **Stop** while it reads. The
on-device voice reads English only; for other languages choose a cloud
read-aloud model in [Voice and speech](../settings/voice.md).
**Report** (the flag) after them says which model and provider wrote the
result, as under a Chat reply, and **Hide result** puts *"You hid this result
on this device."* in its place; **Show** brings it back. A hidden result stays
saved, has no Copy, Read or Save, isn't matched by Search, gives the note no
title, and stays hidden after a backup is restored. The next run shows its new
result.
Failed runs show **Retry** beside the cause and keep retained output.
Deleting offers **Undo** for eight seconds to restore the note's position, input,
output and summary; canceled work does not automatically restart. A note
deleted while it ran comes back as **Stop** leaves it: a Format or Rewrite with
its result so far, marked **Stopped**; one that had nothing new yet (a summary
shows only once it is whole) with the result it had before, unmarked.
If the provider stops at its output limit or safety filter, useful partial
Format/Rewrite output or a parseable new summary stays visible with a warning,
including after reopening history. If Summarize cannot parse a useful summary,
or any mode receives no visible text, the previous result is kept beneath the
warning. Copy, Read, Save and stored history use that retained result, not raw
JSON.
For a limit, raise the model's output limit or run **Auto-detect** before retrying.

Without a model, Scribe and Translate both say *"Choose a model in the top bar
first."* When the model cannot fit the input, Scribe says *"This text is too
long for the current model. Choose a model that handles longer text."* Choose a
model with a larger input capacity.
