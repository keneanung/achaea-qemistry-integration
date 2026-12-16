# Achaea QeMistry Integration

Shared QeMistry and Achaea server queue operations, with batching and owner-scoped cancellation.

Requires the [QeMistry Queue Manager by Oneymus](https://packages.mudlet.org/packages/qemistry-queue-manager), which supplies `QeM.Queue`.
The package includes the server's add and run confirmation triggers. The adapter
registers prepend and clear confirmation triggers in Lua.

When migrating a profile, remove its old `queueing → adapter` script and the two
old `queueing` confirmation triggers before enabling this module so acknowledgements
are processed once. Keep the existing QeMistry Queue Manager installed.

Run `muddler` from the repository root to build the package. The archive is `build/achaea-qemistry-integration.mpackage`.

Git-tracked Lua and JSON are the source files. Install the generated archive as a Mudlet module if you want Module Manager ownership. Keep Mudlet sync unchecked for this build artifact and rebuild from source when updating it.

Exported from the Achaea Production Test profile save `2026-12-16#17-21-40.xml`.
