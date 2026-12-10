Perigee for TIDAL
======================================

> [!WARNING]
> To use Perigee, you need a Tidal subscription

| Tweak | What it does |
|---|---|
| [Core](src/Core) | Settings hub: installed tweaks and versions, on/off, every tweak's settings, update notice |
| [LockLyrics](src/LockLyrics) | Current lyric line and animated artwork on the lock screen |
| [WatchLyrics](src/WatchLyrics) | Perigee Lyrics in TIDAL's Apple Watch app, with the iPhone's settings and queue |
| [Meanings](src/Meanings) | Genius annotations for lyric lines |
| [Haptics](src/Haptics) | Apple Music Haptics for TIDAL |
| [KoreanSearch](src/KoreanSearch) | Find songs by their Korean titles |
| [LiquidTab](src/LiquidTab) | The iOS 26 system tab bar |
| [Privacy](src/Privacy) | Blocks TIDAL's trackers |
| [Offline](src/Offline) | Download offline tracks from v1 playbackinfo instead of v2 trackManifests |
| [Loudness](src/Loudness) | Same volume from song to song |
| [Cache](src/Cache) | Songs start right away from a local cache (needs Secondary Login) |
| [Karaoke](src/Karaoke) | Turns the vocals down, like a karaoke track |
| [Monochrome](src/Monochrome) | Plays songs TIDAL won't stream (label-blocked) from [Monochrome](https://github.com/monochrome-music/monochrome), then YouTube Music |
| [SideloadFix](src/SideloadFix) | Stay logged in after sideloading (always include it) |
| [PerigeeLyrics](src/PerigeeLyrics) | Lyrics, based on [Radiant Lyrics](https://radiant-lyrics.org) by meowarex (modified, GPL-3.0) |

Each tweak also works on its own.

Perigee Lyrics is based on [Radiant Lyrics](https://radiant-lyrics.org) by [meowarex](https://github.com/meowarex). It is a modified version, **not an official Radiant Lyrics build**, and does not use the Radiant Lyrics API.

## Download
<h3 align="center">
<a href="https://altdirect.app/?url=https://waterwave.space/Perigee.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" target="_blank" width="200"></a>
&nbsp;
<a href="https://waterwave.space/getPerigee/latest"><img src="https://altdirect.app/assets/png/Download_Blue.png" target="_blank" width="200"></a>
</h3>


## Download (Includes the Apple Watch app with WatchLyrics)
<h3 align="center">
<a href="https://altdirect.app/?url=https://waterwave.space/PerigeeWatch.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" target="_blank" width="200"></a>
&nbsp;
<a href="https://waterwave.space/getPerigeeWatch/latest"><img src="https://altdirect.app/assets/png/Download_Blue.png" target="_blank" width="200"></a>
</h3>

## Build

Needs [Theos](https://theos.dev), [cyan](https://github.com/asdfzxcvbn/pyzule-rw) and `dpkg-deb`.

    git clone https://github.com/seomin0610/Perigee
    ./build-all.sh <decrypted TIDAL.ipa>

Writes `Perigee_TIDAL_<TIDAL version>_<version>.ipa` with every tweak in the right load order, and a `.deb` of the same name for rootless jailbreaks (no SideloadFix; files are prefixed `A_`, `B_`, ... to keep the load order). The version comes from `git describe --tags`. Haptics can't set `MusicHapticsSupported` from a deb, so it stays silent there.

## Translations

Copy `lang/en.strings` to `lang/<code>.strings`, translate the right side, open a PR. Keep `%@`, `%d` in order.
