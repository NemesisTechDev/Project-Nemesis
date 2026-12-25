enum MusicTab {
  albums,
  artists,
  songs,
  playlists,
  mostPlayed,
  // Only ever shown when AppSettings-level "local files" access is
  // toggled on (see LocalMusicService) — filtered out of every place
  // that iterates MusicTab.values otherwise, so it never appears as a
  // chip/dropdown option, gets prefetched, or is reachable via
  // NavigationController.pendingMusicTab while the setting is off.
  localFiles,
}