# Third-party skills

These skill folders are copied from their upstream repositories and keep their own
licences (in each folder). They are development tools for Claude Code: nothing here
ships in the app or the server, and they are not covered by OpenWeights' licences.

| Folder | Source (pinned commit) | Licence | Changes |
|---|---|---|---|
| frontend-design | anthropics/skills@c82f95bc9d46711013adb11f692bcd915f559ce0 (skills/frontend-design) | Apache-2.0 (LICENSE.txt) | none |
| swiftui-pro | twostraws/SwiftUI-Agent-Skill@f2920b63995263f57b3e198674e89a602efba6d2 (swiftui-pro) | MIT (LICENSE) | removed agents/ (Codex) and assets/ (icons) |
| swiftui-expert-skill | AvdLee/SwiftUI-Agent-Skill@62bd760f005093d1e2e4de5db156e456a5f96400 (skills/swiftui-expert-skill) | MIT (LICENSE) | removed agents/ (Codex) and assets/ (logos) |

To update one, copy the upstream folder again at a newer commit, read the diff, and
update the commit here.
