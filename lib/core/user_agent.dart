/// The `User-Agent` of every client that sets one: web pages and pictures
/// (`web_fetch`, Scribe, a reply's approved pictures), MCP servers and the
/// update check. Photon's city search sends its own, the one that names the
/// app (owner, 2026-11-26, Photon agent B); the other clients set none, so
/// dart:io's `Dart/x.y (dart:io)` goes, which names no app either.
///
/// It names no app, version, device or system: nothing that goes
/// out may tell a model or a service it comes from this app (owner,
/// 2026-11-26: "we should not send model / api the app's name (buddy)").
///
/// `Mozilla/5.0` is the token every browser and most crawlers start with, so
/// sites that refuse a library's default agent (Dart's `Dart/x.y (dart:io)`,
/// Python's) take it; `(compatible)` claims no particular browser, so there
/// is no browser version to go stale or be filtered.
const neutralUserAgent = 'Mozilla/5.0 (compatible)';
