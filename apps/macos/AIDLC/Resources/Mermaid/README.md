# Mermaid

The app draws Mermaid diagrams with this pinned copy of [Mermaid](https://github.com/mermaid-js/mermaid) in an isolated web view. `MermaidBundle` in `Conversations/Presentation/MermaidDiagram.swift` refuses to run a file with a different digest.

| Field | Value |
| --- | --- |
| Version | 11.17.2 (`dist/mermaid.min.js` from the npm package) |
| npm integrity | `sha512-V6K3C8EBdEsPFZXSKMJe6ppQOENxuHARr9GvHX4hh47lAbhMRD9qf4oEK7LoaRQxULMa80/qt5gHO73aCleBBg==` |
| SHA-256 of `mermaid.min.js` | `581ed7d74bd9048d0e3a91363927d72ef22942d7722546b27f7cc29e35390eb8` |
| License | MIT, in `mermaid-LICENSE.txt`. The bundle keeps the notices of the libraries it includes. |
| WebKit | Needs Safari 16.4 or later (macOS 13.3 or later). An older WebKit shows the diagram source with the reason. |

Version 12.4.1 uses `Object.groupBy`, which needs Safari 17.4, and 13.0.0 had been out for one day with a new API. To update, replace both files, then update the digest in `MermaidBundle` and this table. Run `apps/macos/tests/verify-headless.sh diagrams` afterwards.
