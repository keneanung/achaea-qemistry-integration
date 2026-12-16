# Achaea QeMistry Integration

Connects [QeMistry Queue Manager](https://packages.mudlet.org/packages/qemistry-queue-manager) to Achaea's server-side command queues. The adapter handles queue submission, server acknowledgements, batching, and cancellation by owner.

## Setup

1. Install QeMistry Queue Manager, which provides `QeM.Queue`.
2. Run `muddler` from this repository to build `build/achaea-qemistry-integration.mpackage`.
3. Install that archive in Mudlet's Module Manager.
