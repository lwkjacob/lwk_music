# lwk_music

![Banner](images/lwkmusic.png)

---

A Spotify-style car stereo for FiveM.

![Home](images/01-home.png)

---

## Features

- **The panel**
  - Search YouTube, or paste a link — a playlist link brings the whole playlist in
  - Playlists, Liked Songs, and recently played
  - Queue with drag-to-reorder, shuffle and repeat
  - Six curated stations out of the box, editable in `data/stations.json`
  - Accent colour pulled from the artwork of whatever is playing

- **Playback**
  - Server-authoritative, so passengers and bystanders hear the same thing at the
    same point in the track
  - Positional volume — full inside the car, falling off with distance outside,
    louder with the windows down
  - Keeps playing when the queue ends, picking something similar
  - Music stays with the car: get out, get back in, it carries on

- **Now-playing card**
  - Small in-vehicle player while the panel is closed
  - Drag it anywhere on screen; saved per player
  - Switch it off entirely, or turn it off server-wide

- **Sharing**
  - Share any playlist as a five-character code anyone on the server can type
  - What is shared is a copy, not a link; stop sharing at any time

- **Settings Panel**
  - Volume for everyone else's stereos, separate from your own
  - Mute other players' music
  - Autoplay on/off
  - Now-playing card placement
  - Saved per player, survives reconnects

- Passengers can browse and search; only the driver controls playback
- Saved in KVP — no database, no schema, nothing to install

---

## Commands

| Command | Description |
|---------|-------------|
| `/radio` | Open the panel |
| `/radiotoggle` | Pause or resume without opening anything |
| `/radioskip` | Skip to the next track |
| `/radiowidget` | Move the now-playing card; add `reset` to put it back |
| `/radiocode [code]` | Add a playlist somebody shared with you |

---

## Default Keybinds

| Action | Key | Context |
|--------|-----|---------|
| Open / close the panel | `J` | While in a vehicle |
| Play / pause | Unbound | While in a vehicle |
| Skip | Unbound | While in a vehicle |

All three are `RegisterKeyMapping` bindings, so each can be re-bound per client
under Settings → Key Bindings → FiveM. Setting one to `''` in `shared/config.lua`
disables the binding while leaving the command working.

---

## Previews

**Search**

![Search](images/02-search.png)

**Pasted YouTube playlist**

![Playlist import](images/03-playlist-import.png)

**Playlists**

![Playlist](images/04-playlist.png)

**Queue and Next up**

![Queue](images/05-queue.png)

**Stations**

![Stations](images/01b-home-stations.png)

**Track menu**

![Track menu](images/07-context-menu.png)

**Share codes**

![Share code](images/08-share-code.png)

**Passenger view**

![Passenger](images/09-passenger.png)

**Now-playing card**

![Now-playing card](images/10-widget.png)

**Settings panel**

![Settings](images/06-settings.png)

---

## Installation

1. Place the `lwk_music` folder into your server's `resources` folder.
2. Make sure `ox_lib` is started **before** it.
3. Add the line `ensure lwk_music` somewhere in your server config.
4. Get in a car and press `J`.

---

## Support

**Support:** [SUPPORT](https://discord.gg/99EuV7rzSp)

---