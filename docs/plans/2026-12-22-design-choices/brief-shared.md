# Brief, shared by every ask

You are one of four designers drawing the same change to **AiTerm**, a dark-only native macOS app: a sidebar
(projects → tasks) beside the person's real iTerm2 windows. The person compares the four drawings side by side and
picks one. Nobody sees the others' work. You design; you change no app code.

## In your folder

| File | What it is |
| --- | --- |
| `today.html` | The app as it is now, live, at 1 CSS px = 1 pt. **Start from a copy of it.** |
| `today-*.png` | The same as pictures, for the states and sizes that matter. |
| `ui-readme.md`, `ui-patterns.md` | The design system's rules and its parts. |
| `Metrics.swift`, `Palette.swift` | Every size, radius, spacing, text style and colour the app has. |
| `source/` | A copy of the app's SwiftUI views, for the real parts and their names. Read-only reference. |
| `tool.py` | Your check and your screenshots; see the end. |

## Deliver two files, in this folder

**`proposal.html`**, one self-contained file: no network, no libraries, no external fonts or images.
- `<html data-state="…">` names the state it draws. Keep the marked script block that sets it, and react to its
  `statechange` event as `today.html` does. Every state in your ask must draw at every size in your ask.
- It fills its window (`100vw` × `100vh`) and lays itself out by that size. Nothing scrolls sideways.
- **The content is fixed.** Every word, count, mark and name of `today.html` is still there, so only the design
  differs. What your ask lets you tuck away or drop is the one exception. Keep `data-row="…"` on each sidebar row and the `role="img"` label on each status mark. New words only
  where your design needs a new label.
- The controls work as far as they do in `today.html` (steps, tabs, agent tiles, open and closed groups).
- Motion only where it explains something, and none under Reduce Motion.

**`notes.json`**, plain words, no marketing, every string under 220 characters:
```json
{ "name": "two or three words for the idea",
  "idea": "one sentence",
  "changes": ["what is different from today, and why it is better, at most 7"],
  "tokens": [{"name": "Space.x", "value": "12", "why": "…"}],
  "hover": ["each sidebar fact shown only under the pointer or on selection, and where it comes back"],
  "disclosed": ["each thing now behind a click (a closed group, a menu), and what opens it"],
  "keeps": ["component"], "merges": ["component → component"], "deletes": ["component"],
  "costs": ["what gets worse, or is hard to build in SwiftUI/AppKit, at most 4"] }
```
Use the real component names from the two Markdown files.

## Rules of the house

- Use the existing tokens. A new or changed value is allowed when the design needs it: write it in CSS as `--new-…`
  and list it in `tokens` with its reason. No other literal colours or sizes.
- Selection is neutral, colour means status or a vendor, the accent is for the primary button and focus.
- The monospaced face is for code only. Labels are sentence case. No gradients, glows or decoration that is not there
  today, unless it does a job you can name.
- A real macOS app: 28 pt controls, the system font, native window behaviour. Lean on Apple's Human Interface
  Guidelines (grouping by space before lines, one alignment edge, progressive disclosure, a clear reading order).
  Not a web dashboard.
- The person finds **everything** on screen important. Calmer never means less.
- Contrast: body text at least 4.5:1, marks and quiet labels at least 3:1 on their ground.
- Commit to one strong idea and carry it through every state. A cautious copy of today is not a proposal, and neither
  is a redesign that drops the app's character.

## Check yourself before you finish

- `python3 tool.py check` lists missing words, words that are no longer visible, lost status marks, script errors and
  sideways overflow, against `today.html` in every state. `MISSING` and `SCRIPT ERROR` must be empty; every `HIDDEN`
  must be in `hover` or `disclosed`, or be in a scrolled or cut-off part as today.
- `python3 tool.py shot <state> <width> <height> out.png` draws `proposal.html`. Look at the picture. Do this for every
  state at least once and for the narrowest size, and fix what looks wrong: overlaps, cut words, uneven edges.
- Run each as a command of its own, exactly as written, with nothing chained to it.
- Stay in this folder: read and write nothing outside it, and start no other agents.
