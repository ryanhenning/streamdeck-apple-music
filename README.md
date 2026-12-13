# Playlists for Apple Music (Stream Deck+ plugin)

A Stream Deck+ plugin for the Apple Music app on Windows: browse your playlists and stations with their
artwork on a dial, play them in order or shuffled, start a station from a key, and favorite the current track.
It drives the Apple Music app through Windows UI Automation, so no Apple Music API key is needed.

## Actions

- **Browse Playlists** (dial): rotate to browse, push to play in order, tap the touch strip to shuffle,
  hold to reload. The dial's settings choose playlists, stations, or both.
- **Play Station** (key): starts your personal station or Discovery Station.
- **Favorite Track** (key): shows the current title and favorites it.

## Docs

- [Apple Music app hooks](docs/apple-music-hooks.md): every part of the Apple Music app the plugin depends
  on, and how to check them after an app update. Start here when something stops working.
- [Development workflow](docs/development-workflow.md)
- [Plugin architecture](docs/streamdeck-plugin-architecture.md)
- [AGENTS.md](AGENTS.md): project context for coding agents.
