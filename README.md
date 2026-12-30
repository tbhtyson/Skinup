# skinupload

In-game skin uploads for [SkinsDB](https://content.luanti.org/packages/bell07/skinsdb/):
players submit a 64x32 or 64x64 PNG (via URL or base64) and it becomes a SkinsDB skin —
64x64/1.8 overlay rendering, previews, hand items and inventory UI are handled by SkinsDB.

## Install

- Requires Luanti 5.9+ (SkinsDB's minimum) and the `skinsdb` mod
- Drop into your server's `mods/` folder
- For the URL upload option, add `skinupload` to `secure.http_mods` in `minetest.conf`

## Usage

- `/uploadskin` — opens the upload form (URL or base64 + skin name)
- `/uploadskin <url>` — submits a direct PNG link
- `/deleteskin` — deletes your private skin (others: `server` privilege)

Uploads go through a preview step (the model preview shows the base layer; 64x64
overlays render on the actual player). Private skins are named `player.<name>.png`
and auto-assigned to their uploader; public skins are `character.<id>.png` and
selectable by everyone. Player names containing a dot cannot have private skins
(SkinsDB naming limitation) — such players should use public skins.

Existing skins are re-registered and their textures preloaded at every server
start, so wearing works immediately after a restart. Skins uploaded during a
running session get their hand item only after the next restart (Luanti allows
item registration at mod-load time only); the skin itself renders right away.

Skin-upload concept by Signal_ (libskinupload, CC0-1.0). This implementation: CC0-1.0.
