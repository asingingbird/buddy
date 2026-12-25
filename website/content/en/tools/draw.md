# Draw

Draw creates images from a description, and can edit images you already have.
It needs a model with **Image generation** among its
[capabilities](../providers.md#capabilities); to edit images, the model also
needs **Image editing**.

## Create an image

1. Choose **Select image model** at the top and pick an image model.
2. Describe what you want in **Describe an image…**.
3. Send.

While generating, the Generate button becomes a same-size red circular **Stop**
in the input row. Click it to stop generation; Generate returns afterwards.
While a picture is being generated, **Retry** under earlier pictures hides,
and their Share and Report, still available, move left into its place. Retry
returns when generation finishes or is stopped.
The prompt box, **+** and reference-image drops stay available while a picture
is being made, so you can prepare the next prompt. The microphone stays off,
and Enter starts nothing until generation finishes. The running picture keeps
the prompt it was sent with.

A picture being made belongs to its drawing, as a Chat reply belongs to its
chat. Opening another drawing from History, **New canvas** or a Draw agent's
**Test** leaves it running: it is saved to the drawing it was made for, which
appears in History once it has its first picture. Open that drawing again to
find the card still being made, with **Stop**, or finished; one that failed
meanwhile shows its error, with **Retry**. A new canvas has nothing to open
until its first picture arrives, so if that picture fails meanwhile, a
notice says which prompt failed and why. Only **Stop**, or deleting that
drawing, stops it, so you can start a picture on a new canvas while another
drawing's is still being made.

On a phone, a picture being made keeps Buddy running when you switch to
another app, as a Chat reply does: Android shows the “Buddy is still working”
notification, and iPhone and iPad give Buddy background time, which iOS
decides. When that time runs out, the picture is stopped as **Stop** leaves
it: a picture that has arrived is kept, and the card offers **Retry**. If
that time stops the first picture of a new canvas while you are in another
drawing, the same notice says it was interrupted. If you come back after it
has gone from the screen, find it in **Settings → Notifications**.

Each result appears on the canvas. **New canvas** starts over; **Drawings**
lists everything you've made.
The wider history panel leaves part of the canvas visible; tap outside it to close.
Chinese History titles keep your chosen text size and show every character,
using more lines when needed. English titles still stop at two lines, and the
line underneath keeps its rules; fewer items fit and short windows need scrolling.
The top bar shows its History, New canvas, Search and Outline actions.
In a short window such as a phone on its side, the model picker's row and, if
needed, the top bar fold away while the keyboard is open, or while an open
Search leaves no room for a line of the pictures, and return when the keyboard
or Search closes; with the top bar folded, Search has its own Close.
On an empty canvas with no image model, the model picker's row also folds
where the room above the prompt box can't show the setup's
**Providers & models** button whole, so the button sits just above the box;
the row returns once a model is added or the window has room.
When the window leaves less than three lines of text above the prompt box (a
phone on its side, large text or an open keyboard), the pictures and the
prompt box scroll together as one page. It opens at the prompt box; scroll up
to see the pictures. Search, Outline and **Scroll to latest message** work as
usual. An empty canvas, with its setup instructions, scrolls the same way; its
greeting, or the setup's **Providers & models** button, sits just above the
prompt box.
**Scroll to latest message** hides while the list has no room for it and two
lines at your current text size, and returns when there is room again. You can
still scroll to the end while it is hidden.
The **+**, microphone and **Generate** buttons sit beside the field at its
bottom, so they stay in view when the page opens at the box's foot above the
keyboard. While the box is empty its hint shows whole, on two lines at very
large text; once you type, the box fits your text, so a one-line prompt sits
beside the buttons, and it grows back when you clear it.
Deleting the open drawing starts a fresh canvas immediately. **Undo** restores
the history row without replacing a newer canvas, prompt or running generation.
History search finds the sessions holding every word you type, in any order,
in their titles or saved prompts, later edits included (see
[Getting started](../getting-started.md#searching-a-list)).
Undo remains available for eight seconds, like all action toasts.

To name drawings automatically, choose a **Title model** in **Settings → General**.
A small, inexpensive text model works best. Without one, Draw keeps the first
prompt as the History label and reminds you once per new canvas with a warning
that opens General settings. You can still rename a session yourself.
A title already being generated is saved to its original session even if you
switch to a different canvas before it finishes.
Deleting a drawing stops the picture being made there and its title request
immediately, including during the Undo window. Undo restores the saved drawing
without restarting either. Merely navigating to another canvas stops neither,
and a drawing whose picture arrives while you are elsewhere is named the same
way.
If the selected Title model or its provider has been removed, Draw treats it
as unset and shows the same reminder; choose an available replacement in General.

## Options

Tap the options bar at the top to open the panel. The agent and image-shape
pickers come first; each option has its own card; resolution, quality and variations are one-tap buttons.
While Buddy can't read the model's options yet (for example, its provider has
no saved API key), the panel offers only **Agent** (with **Skills**) and **Variations**. The bar
folds into one button when the Draw panel is narrow.
What's offered depends on the model:

| Option | What it does |
| --- | --- |
| **Agent** (robot icon) | Adds a saved style to every prompt. Green light: an agent is on. See [Agents](agents.md). |
| **Skills** (graduation cap, under the agent) | Which skills from your [skill library](agents.md#skills-and-the-workshop) are added to your prompts; the bar shows how many are on. Shown also while your library is empty (**Off**, 0 in the bar). Opens a sheet with one switch per skill: each one on is added to every image prompt, after the agent's prompt prefix and before what you write. In its header, **+** (**New skill**) opens the skill editor, and the skill you save there is turned on; with an empty library, the sheet says so and where to add one (a spinner while the library loads, and **Something went wrong.** if it can't be read). Picking an agent turns its skills on (listed first, with the agent mark) beside the ones you turned on; switching to another agent or **No agent** turns off only the skills that came from it; **Reset to agent** turns its skills back on. The choice is Draw's, for every drawing, and stays after a restart. Image models state no context window, so the sheet shows only how many tokens the agent's prompt prefix and the skills on add to every prompt. |
| **Aspect ratio**, **Size** or **Resolution** | The shape and dimensions of the image. |
| **Quality** | Higher quality takes longer and may cost more. |
| **Variations** | Make 1, 2, 3 or 4 images at once. Images are billed separately, including models that need one request per image. Saved agent counts stay unchanged. |

Keyboard focus on the Aspect ratio or Size dropdown is marked by an outline;
a tap or click leaves none. Screen readers announce the setting name
and ratio or pixel dimensions.
Loaded image buttons announce **Open image viewer**, and the references in the
prompt box **Open image 1**, **Open image 2** and so on; placeholders are not
buttons.
Keyboard focus on a loaded image is marked by the same outline; a touch hides it
until the next key.
Each result's Save and Use as reference buttons name the picture's place in
their tooltip and spoken name: **Save image 2 to device**, **Use image 2 as
reference**. The single-picture viewer keeps its ordinary names.
A picture opened while the rest are still being made shows them in its viewer
as they arrive: the count (**1 / 2**) and **Next** appear, and the picture you
are looking at stays in place.


Nano Banana 2.1 is recognized as an image generation/editing model with **1K**,
**2K**, and **4K** resolutions. Its interim thinking images are not shown as
extra results. Imagen models are shut down; use a Nano Banana model instead.

## Edit an image

- **Use as reference** on a result, or **Add reference** to attach your own
  image, then describe what to change in the prompt box (**Describe an
  image…**). A reference picture goes to the model exactly as you chose it,
  with the details it holds, such as where and when it was taken and with
  which camera; Buddy removes nothing, so check what you attach. On a phone
  or tablet, that holds for a JPEG, PNG or WebP of at most 2048 px and
  3.75 MB; any other photo becomes a JPEG without its details, as described
  below.
- **Annotate** draws on the image to show the model what to change. **Mask**
  paints the area to edit; the model takes it as a guide and keeps most of the
  rest as it was.
- In the prompt box, a reference's × (remove) and pencil (Annotate) sit on its
  top-right and bottom-right corners; tap anywhere else on the picture to open
  it full screen. The mask's × is named **Remove mask**.
- **Add reference** (the **+** beside the prompt) offers **Photo**, and on
  Android, iPhone and iPad **Camera** too. On Android, a reference picked with
  **Photo** comes without its location: Android's photo picker removes it
  before Buddy gets the picture. If photo or camera access is denied,
  allow it for Buddy in your device's system settings and try again. The
  reminder is not saved as an error. If Screen Time or device management blocks
  the camera or the photo library on an iPhone or iPad, Buddy says so instead.
  On an iPhone or iPad, a photo that can't be loaded, such as one kept only in
  iCloud while you are offline, is left out, and once the others are added
  Buddy says how many: *1 photo couldn't be loaded.* While a reference is
  being added, a tile with a turning ring shows in its place and **Generate**
  waits for it; on Android one tile stands for the photos you picked until
  the picker hands them over.

**Use as reference** is grayed out on both the result and its full-screen viewer
when the selected model cannot accept reference images. Its explanation is
“This model does not support reference images.” Choose an editing-capable model.
While Buddy can't read what the model accepts yet (for example, its provider
has no saved API key), it is grayed out under its usual name, like
**Add reference**.

References you already attached stay in the prompt box when you switch to a
model that takes none. **Generate** is then grayed out with the same
explanation, and a note above the prompt says “This model does not support
reference images. Remove them or choose another model.” Switching back to an
editing-capable model restores the edit. A mask you painted stays too when you
switch to a model that takes no mask. On one that takes references but no
mask, such as Gemini, the **Mask** chip stays, **Generate** is grayed out, and
a note above the prompt says “This model doesn't take a mask. Remove it or
choose another model.” The same sentence is **Generate**'s tooltip. Switching back to a model that takes a mask restores
the masked edit. Right after a model switch,
**Generate** also waits until Buddy knows whether the new model takes
references.

For voice input, the wave stays beside the prompt while **Pause**, **Language**
and **Stop** appear in the panel above it. The prompt keeps its normal width;
the attachment panel is available again when dictation ends.

Reference-limit and unsupported-reference reminders are temporary warnings,
not saved errors. A multi-image pick or drop shows one warning; when images are
refused both for their format and for the limit, it names both.
On a computer, pictures are uploaded at full size, without resizing. On a
phone or tablet, **Photo** and **Camera** send the photo as you chose it, as
Chat does: a JPEG, PNG or WebP of at most 2048 px and 3.75 MB goes as it is,
with its details; any other photo (a larger one, a HEIC as iPhones save them,
or a GIF) becomes a JPEG of at most 2048 px, without its details, such as
where and when it was taken.
The upload deadline grows with their size. Large pictures can still take time
or exceed a provider's limits.

On macOS, Windows and Linux, drop reference images onto the prompt input box
instead of opening **Add reference**. Only the input highlights; dropping on
the canvas or result cards cancels silently, except on a reopened edit's missing
picture, which takes the picture dropped on it (see below). The selected model must support
references and have room for them; once the limit is full, the rest of the drop
is not read. Supported images in a mixed drop are kept; unsupported files and
folders join the same one temporary warning, not Notifications.
**Ctrl+V** (**⌘V** on a Mac) in the prompt box pastes a picture from the
clipboard as a reference, as if you had dropped it; text on the clipboard still
pastes as text. With only a picture on the clipboard, **Paste** in the prompt
box's right-click menu adds it the same way. Image files you copied in your file
manager paste as references the same way, as a drop of them does. Other copied
files and folders don't become references: copied together with pictures, they
are left out with one temporary warning; copied on their own, their names paste
as text on a Mac and Linux, and nothing pastes on Windows.

## Save

**Save to device** saves the image to Photos on a phone or tablet, and to a
file you choose on a computer.

## Report

**Report** (the flag) under a picture says which model and provider made it.
Buddy's developer neither creates nor receives what models return, so the
report goes to that provider: **Report to…** opens its own form or email when
Buddy knows one; otherwise check the provider's website. **Hide image** puts
*"You hid this image on this device."* in place of the pictures, with every
retry version; **Show** brings them back. The picture stays saved, is left out
of Share and of the History thumbnail, and stays hidden after a backup is
restored. In the hidden card's conversation, a copy you used as a reference
image, in a later prompt or still in the prompt box, is covered too and left
out of Share; Retry and Generate still send it. After **New canvas** or opening
another conversation, the prompt box keeps the copy and shows it.

## Search, Outline and Share

**Search** finds a prompt among your images, and **Outline** lists them all.
**Share** under a result shares the prompts you check, with their pictures,
as a web page or a PDF. PDF is offered on Android, iOS and macOS; on Linux and Windows, share the web page and print it from a browser.
Reference pictures go in as they are stored, with the details they hold, such
as where and when a photo was taken; Buddy removes nothing, so check them
before you share. A reference picture that is no longer available keeps its
place, as *Picture left out*. On the share screen it shows as a missing
picture, as on its card.

## If something goes wrong

*"Add an image model to start creating"* means no model with image generation
is connected. Add one in [Providers and models](../providers.md).
The empty canvas's **Providers & models** button opens that page directly.
With the keyboard open on a small phone, scroll the setup instructions to reach
that button.
**Retry** opens an optional-instruction dialog; Cancel leaves the result unchanged.
If none of the images in a response can be decoded, the card says the provider
returned an image Buddy can't read. If only some can be decoded, the readable
ones are kept; **OpenAI** and **OpenAI-compatible** providers also report the
unreadable image, while **Google GenAI** keeps the readable ones without a
notice.
An unreadable generated image is identified as a provider-output problem, not
a reference-format problem. If a deleted model's replacement cannot be resolved,
Retry reports that the model is unavailable instead of silently doing nothing.
If the replacement can't take the card's reference images, Retry shows
“This model can't use this edit's reference images. Choose a model that edits
images, then retry.” and sends nothing. If the card has a mask and the
replacement takes none, Retry shows “This model can't use this edit's mask.
Choose a model that takes a mask, then retry.” and sends nothing; the
replacement stays selected. If the card's own model was changed in
**Providers & models** after the edit and no longer takes the card's reference
images or its mask, Retry uses the model chosen in the prompt box instead, as
for a deleted model, and the new version comes from that model. If it can't
take them either, Retry shows the same message and sends nothing: choose a
model that takes them in the prompt box, then tap Retry again. These messages
come at once, before the optional-instruction dialog opens, so nothing you
type is lost.
A reopened edit whose reference picture is no longer on the device, could
not be stored when the edit was generated, or didn't come back with a backup
(a **Text only** entry, or a picture already lost when the backup was made),
shows a missing picture in its place in the prompt, and Retry shows “This
edit's reference image is no longer available. Tap the missing picture to add
it again, then tap Retry.” and sends nothing. When only its mask is gone,
Retry shows “This edit's mask is no longer available. Tap Insert under the
prompt, add the picture with +, paint the mask, then tap Generate.”, and when
a reference picture and the mask are both gone, “This edit's reference image
and mask are no longer available. Tap Insert under the prompt, add the picture
with +, paint the mask, then tap Generate.”, or, for several pictures, “This
edit's reference images and mask are no longer available. Tap Insert under the
prompt, add the pictures with +, paint the mask, then tap Generate.” Sent
without them, the edit would
make a new picture, or change the wrong picture or area. Retry says so at
once, without opening the optional-instruction dialog, so nothing you type is
lost.
To add the picture again, tap the missing picture (**Add again**) and pick it
from your photo library (on a computer, from your files), or, on a computer,
drop it on the missing picture. It takes the lost picture's place, and
**Retry** then sends the edit with it, with the same prompt, the other
pictures and the mask. If the edit had a mask, its first picture is the one
the mask was painted on: add that picture again at its original size. A
picture of another size, such as a smaller copy, isn't taken, and Buddy shows
“This picture isn't the size the mask was painted on. Add the same picture at
its original size.” What you add is saved with the edit once Retry makes
a picture. Until then it is kept only on the card: after closing Buddy or
switching to another canvas, the edit shows the missing picture again.
A lost mask has no missing picture: paint it again in a new prompt, as the
message says.

Provider refusals show a localized primary explanation: safety moderation,
account/model access, unsupported image size, invalid or missing keys, a
used-up balance or quota (as in Chat: check your plan, not wait) and
unavailable models are distinct. A generic missing endpoint is a
request/settings problem, not proof that the image model was removed. Gemini's
provider block can ask you to check provider settings without claiming account
verification will fix it.
**Provider details** is collapsed by default and appears only for an eligible
explanation from the provider's response body, which may be untranslated.
Connection/timeouts, Buddy's own errors and HTML error pages have no Details row.
Credentials are redacted, but routing names, model IDs and image sizes are kept;
these details are plain text, not links, markup or instructions. No raw response
JSON is displayed. Portkey's routing headers (Azure model name, API version,
resource name and deployment ID; AWS and Vertex region; Vertex project ID;
trace ID) count as routing names. Any other header whose name contains
authorization, key, token, secret or password is treated as a credential.

For OpenAI-compatible Images generation with `grok-2-image` (including dated
variants) or `grok-imagine-image` (including variants), Buddy requests inline
picture bytes with `response_format: b64_json`. GPT Image and other model
families are sent no `response_format`. Buddy never downloads a returned
picture URL: a reply with only a URL gets the unreadable-picture explanation.
xAI's picture models (a model name with "grok" and "image") offer xAI's own
shapes in **Aspect ratio**: **Auto**, 9:20, 9:19.5, 1:2, 9:16, 2:3, 3:4, 1:1,
4:3, 3:2, 16:9, 2:1, 19.5:9, 20:9, 21:9 and 5:2, sent as xAI's `aspect_ratio`.
They have no **Size**, **Quality** or **Resolution**, and their **Variations**
come in one request. A saved model's options follow this where Buddy guessed
them from its name; options set any other way stay as they are.
A failed card with no pictures keeps Retry's space while generation hides that
action, so the following card does not move; the hidden action cannot be
focused or activated.
