# Web access

**Settings → Web access** holds the search-engine settings. Chat and the
Workshop each offer one **Web access** toggle; when it's on, the model can
search the web and read public pages: one you link, a search result, or a link
inside a page. The model needs **Tool calls** in its
[capabilities](../providers.md#capabilities). Call's
[Free talk](../tools/call.md#free-talk) level has the same **Web access**
option in its top bar, and uses these engines too.

## Search engines { #web-search-engines }

| Engine | Key |
| --- | --- |
| **Exa** | Free, no key |
| **Parallel** | Free, no key |
| **Tavily** | API key from Tavily |
| **Brave** | API key from Brave |
| **Perplexity** | API key from Perplexity |

Engines are tried from top to bottom, and each engine's keys in order. If a key
hits its rate limit, Buddy moves on to the next key, then the next engine. Drag
engines to change the order. If a new order, or an **Endpoint override**
switch or address, can't be saved, it goes back to what Buddy has stored and
*"Could not save the setting."* appears; it stays in **Notifications**.

Without a saved order, engines with usable keys are tried first. Once you save
an order, key changes do not rearrange it. Keyless Exa and Parallel remain
available as fallback and can receive your query.

To use an engine that needs a key, choose **Add key** under it. You can add
several keys to one engine. To remove one, choose the remove button on its
row, named by the row's number (**Remove key 2**), and confirm **Remove API
key?**; the pop-up then says **Removed** and offers
[Undo](index.md#undo) for eight seconds.

## Key problems { #key-problems }

Buddy marks a key and skips it when it stops working:

- **Limit hit**: the key reached its usage limit. Re-check it to retry, which
  uses one request.
- **Key invalid**: the key is wrong or expired. Remove it and add a working
  key; re-checking won't help.

These also appear in **Settings → Notifications**.

While a re-check is running, its icon becomes a red circle **Stop** in place; clicking it cancels that key's request and restores its
previous health status. Closing this settings page cancels pending re-checks;
canceled checks do not mark a key healthy or add a failure notice.

## Endpoint override { #custom-endpoint }

**Endpoint override** points an engine at a different address, for example a
relay or a copy of the engine's API you run yourself. For a proxy that carries
every connection, see [Settings → Network](index.md#network). Leave it empty
to use the engine's official endpoint.

Buddy saves the trimmed text without URL-format checks, including partial or
unusual addresses. The override state follows the saved text; connection or
security-policy failures appear when the endpoint is used, not while typing.
A security-refused override is never contacted. Buddy shows a warning naming
that engine and the security rule, then tries the remaining configured engines
in order. Restoring a backup brings such an override back switched off, its
address kept, and the restore's result says so. Remote addresses require HTTPS, except a server on your local
network (such as `http://192.168.1.30:8080/search`, or a name ending in
`.local`) for an engine with no API key added, and endpoint URLs must not contain a
username or password: Buddy asks you to remove it and enter the key in the API
key field instead.
Repeated refusals for the same engine collapse into one notification within
five seconds, including parallel searches. Different engines remain separate;
a later search can warn again while the configuration is still unsafe.
An endpoint that answers with a redirect is not followed either. The pop-up
names the engine, says it redirected and asks you to check its Endpoint
override. The full warning, in **Settings → Notifications**, also gives the new
address and says your API key wasn't sent (for an engine used without a key,
that Buddy didn't follow it); its underlined **Settings → Web access** opens
this page. The remaining engines are tried as usual.

## Reading pages

Reading pages needs no key and nothing to set up. Your device opens each page
from its own website, so that site sees your IP address, as when you open a
link; with a proxy on in [Settings → Network](index.md#network), the page goes
through it and the site sees the proxy's address instead. No reader service is
involved, and addresses on your local network are never read. Each page the model reads appears in the reply's
sources.

Buddy opens a page without asking, except when the chat also uses MCP servers:
once what is sent to the model holds an MCP tool's output, or while a Custom
server's tools are on, it asks first (“Allow Buddy to open *host*?”, **Allow
once** or **Deny**). A page you deny stays in the reply's sources, marked
**Declined**, apart from the pages read. See [MCP servers](mcp-servers.md) and
[Chat](../tools/chat.md).

Pages that only show their text after JavaScript runs may come back nearly
empty.

Buddy reads a page in the encoding it names, as the WHATWG Encoding Standard
defines it: a byte order mark first, then the charset label (the server's,
else the page's own `<meta>` or XML declaration). A page in Big5, ISO-2022-JP,
KOI8-R/U, Macintosh or a few other legacy encodings, or whose charset label
Buddy doesn't know and whose text isn't UTF-8, is reported as unreadable
instead of being sent to the model garbled, unless a byte order mark says it
is UTF-8 or UTF-16. A page with no charset label is read as UTF-8, as one
labeled UTF-8 is: any bytes that aren't UTF-8 become �.
