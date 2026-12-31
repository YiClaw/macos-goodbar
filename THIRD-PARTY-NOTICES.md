# Third-party notices

## Stats

Selected AppleSMC ABI layouts and measurement details in the system-monitoring and fan-hardware code were adapted or cross-checked against [Stats](https://github.com/exelban/stats), MIT-licensed, pinned to commit [`1282cd52d5bc3b40ca631069e348f8a2c1c8aad9`](https://github.com/exelban/stats/tree/1282cd52d5bc3b40ca631069e348f8a2c1c8aad9). The applicable notice is reproduced in [Licenses/Stats-MIT.txt](Licenses/Stats-MIT.txt).

The Stats notice applies to the portions derived from that project. It does not replace or expand the license for original GoodBar contributions or any other third-party material. No Stats application, branding, or privileged helper is bundled.

## codex-model-switch

The session-record verification rules and greeting/signature checks in the active Codex model check follow [uy6i/codex-model-switch](https://github.com/uy6i/codex-model-switch), MIT-licensed, pinned to commit [`57c4bf9345d937ba17b8829b3196898c277c9e1b`](https://github.com/uy6i/codex-model-switch/tree/57c4bf9345d937ba17b8829b3196898c277c9e1b). Copyright (c) 2026 uy6i. The applicable MIT license text is reproduced in [Licenses/codex-model-switch-MIT.txt](Licenses/codex-model-switch-MIT.txt).

GoodBar implements the check in its own Swift code and does not bundle or execute the upstream Python scripts. The notice applies to the adapted session-verification rules and does not replace or expand the license for original GoodBar contributions.

## Design references

[MTMR](https://github.com/Toxblh/MTMR), [Pock](https://github.com/pock/pock), and [HapticKey](https://github.com/niw/HapticKey) were reviewed as design references. GoodBar borrows no source code from those projects and does not bundle their executables or use them as runtime dependencies. Their licenses do not apply to GoodBar merely because their design ideas were studied. The project is not affiliated with or endorsed by those maintainers.

## Brand icons

`Resources/codex-status-icon.png` and `Resources/devin-status-icon.png` are the Codex and Devin application icons, used only to label the matching quota items in the menu bar. They belong to their respective owners, are not covered by this project's MIT license, and do not imply affiliation with or endorsement by those owners.

## Dependencies

The Swift package has no remote Swift package dependency. OpenToken is an optional tool installed and operated separately by the user; its license and behavior are not covered by this project's MIT license.
