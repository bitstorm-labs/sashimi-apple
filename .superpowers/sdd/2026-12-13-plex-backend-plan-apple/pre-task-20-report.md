# pre-task-20: removeServer hand-over fixes

- removeServer now calls saveServers() before awaiting activate(next), so a death mid-hand-over cannot resurrect the removed server. Post-activate activeServerId/saveServers kept.
- When next is Plex: activate(plexServerAtLastGoodAddress(next)) + startPlexLaunchReresolve, as restore does. Jellyfin path unchanged.
- Tests (SessionManagerPlexSwitchTests): testRemovalIsPersistedBeforeTheNextServerActivates, testRemovingActiveJellyfinHandsOverToPlexOnLastGoodURIAndReresolves.
- RED on old code: persisted list still held removed server; client URL was remote not lastGood; re-resolve count 0. GREEN after fix.
- Full tvOS suite 2052 tests, 0 failures; SashimiMobile iOS build succeeded; swiftlint --strict 0 violations.
