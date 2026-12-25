# Project Nemesis

A custom Jellyfin client built with Flutter, with richer metadata, synced lyrics, online subtitles, a music equalizer and flexible casting.

## Features

**Your Jellyfin library**
- Movies, TV shows, music, collections and Live TV
- Search, favorites, continue watching and offline downloads
- Playback of videos and music stored on your device

**Discovery and metadata**
- Ratings, cast and crew, studios and trailers, powered by movie database services
- Artwork and title logos

**Video**
- Subtitle search and download through OpenSubtitles
- Customizable subtitle appearance
- Skip intro support

**Music**
- Lyrics from online lyrics databases
- Built-in equalizer
- Playlists and sleep timer

**Casting**
- Jellyfin remote control
- DLNA
- Google Cast

**Accounts**
- Sign-in, including Google sign-in
- Cloud sync

**Parental controls**
- PIN protection
- Block selected libraries
- Lock the Downloads and Favorites pages behind the PIN

**In-app updates**
- Checks GitHub Releases for new versions and shows the release notes inside the app

## Requirements

- Flutter SDK
- A Jellyfin server and an account on it
- API keys for TMDB and fanart.tv
- A Firebase project for sign-in and sync

## Getting started

```bash
git clone https://github.com/NemesisTechDev/Project-Nemesis.git
cd Project-Nemesis
flutter pub get
```

Add your Firebase configuration (for Android, `android/app/google-services.json`), then run:

```bash
flutter run \
  --dart-define=TMDB_API_KEY=your_key \
  --dart-define=FANART_API_KEY=your_key \
  --dart-define=GOOGLE_SERVER_CLIENT_ID=your_client_id
```

On Windows PowerShell, put the command on one line.

| Setting | Purpose |
|---|---|
| `TMDB_API_KEY` | Movie and TV metadata |
| `FANART_API_KEY` | Logos and artwork |
| `GOOGLE_SERVER_CLIENT_ID` | Google sign-in |
| `NEMESIS_PROXY_URL` | Optional: your own API proxy |
| `NEMESIS_APP_TOKEN` | Optional: token for the proxy |
| `UPDATE_GITHUB_REPO` | Optional: `owner/repo` for in-app update releases |

## Credits

- [Jellyfin](https://jellyfin.org)
- [TMDB](https://www.themoviedb.org). This product uses the TMDB API but is not endorsed or certified by TMDB.
- [fanart.tv](https://fanart.tv)
- [OpenSubtitles](https://www.opensubtitles.com)
- [LRCLIB](https://lrclib.net)

Project Nemesis is an independent client and is not affiliated with the Jellyfin project.

## License

All rights reserved.
