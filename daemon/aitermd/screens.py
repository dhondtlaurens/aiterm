"""Pure recognition of terminal screens and typed cells."""
from __future__ import annotations

import re
from collections.abc import Iterable
from typing import Literal, Protocol

from .agents.harnesses import HARNESS_BY_AGENT
from .models import AgentKind, Harness, SessionInfo
from .text import shows


class _Cell(Protocol):
    """What `typed_line` reads of iterm2's CellStyle."""
    @property
    def faint(self) -> bool: ...
    @property
    def inverse(self) -> bool: ...


class _Line(Protocol):
    """What `typed_line` reads of iterm2's LineContents."""
    def string_at(self, x: int) -> str: ...
    def style_at(self, x: int) -> _Cell | None: ...


def typed_line(line: _Line) -> str:
    """`line` as typed text, cell for cell, its ghost text blanked to spaces. Ghost text is drawn, not typed: a
    faint cell (SGR 2: Claude Code draws its empty input's placeholder and its prompt suggestion faint), and an inverse
    cell right before a faint one (its own cursor drawn on a placeholder's first character)."""
    cells: list[tuple[str, _Cell | None]] = []
    while True:
        try:
            cells.append((line.string_at(len(cells)), line.style_at(len(cells))))
        except IndexError:
            break

    def faint(x: int) -> bool:
        return x < len(cells) and (style := cells[x][1]) is not None and style.faint

    def ghost(x: int) -> bool:
        style = cells[x][1]
        return faint(x) or (style is not None and style.inverse and faint(x + 1))

    return "".join(" " * len(text) if ghost(x) else text for x, (text, _style) in enumerate(cells))


def screen_string(lines: Iterable[str]) -> str:
    """A screen's lines as one text, each cell a program skipped with a cursor move -- which iTerm2
    hands back as NUL -- read as the space it shows. Unread, the NULs split the words every prompt
    marker is matched by, and Claude Code draws its dialogs that way."""
    return "\n".join(lines).replace("\x00", " ")


# What a screen can show that typed text could answer: an approval, a startup dialog (folder trust,
# an update offer) or a menu, by its markers or Claude's consecutive numbered options at the last
# arrow. Checked in that order: approvals and startup dialogs draw menu options and footers too.
PromptKind = Literal["permission", "startup", "menu"]


def open_prompt(agent: AgentKind, screen: str, *, needs_input: bool = True) -> PromptKind | None:
    """The prompt open on `screen`, by the harness's markers or numbered menus. The last arrow
    must select an option next to its neighbour, outside the input frame. A later input arrow
    rules that out; sent numbered messages use the same arrow. An unsupported harness shows
    none, which proves nothing: delivery stays off. Without a needs-input hook, markers above
    a later input arrow are transcript text unless a pending answer is flagged above the draft."""
    if (harness := HARNESS_BY_AGENT.get(agent)) is None:
        return None
    if _shows_transcript(harness, screen):
        return None
    markers = screen if needs_input else _below_input(harness, screen)
    if shows(markers, harness.permission_prompt + harness.pending_answer):
        return "permission"
    if shows(markers, harness.startup_prompt):
        return "startup"
    if shows(markers, harness.menu_prompt):
        return "menu"
    if harness.numbered_menus and (arrows := _arrow_lines(harness, screen)):
        index, text = arrows[-1]
        lines = screen.splitlines()
        if (option := _OPTION.match(text)) and not _in_input_frame(harness, lines, index):
            if any(_neighbour_option(lines, index, offset) == int(option[1]) + offset for offset in (-1, 1)):
                return "menu"
    return None


def _session_prompt(session: SessionInfo, screen: str) -> PromptKind | None:
    """A needs-input hook makes even markers above a later input arrow count."""
    return open_prompt(session.agent, screen, needs_input=session.state == "needsInput")


# A numbered option or draft line, with its arrow (if any) already removed.
_OPTION = re.compile(r"\s*(\d+)\.\s")
_RULE = re.compile(r"─{4,}")
# Invisible format characters some TUIs emit as cursor/placeholder artifacts inside an otherwise empty input box.
_INVISIBLE_ARTIFACTS = str.maketrans("", "", "\u200b\u200c\u200d\u2060\ufeff")


def strip_invisible(text: str) -> str:
    """Remove zero-width format characters used as cursor/placeholder artifacts or emoji joiners."""
    return text.translate(_INVISIBLE_ARTIFACTS)


def _unframed_input(harness: Harness, lines: list[str], typed_lines: list[str], start: int) -> str:
    """Read an unframed composer at `start`, including continuation lines (even across blank lines inside a
    multiline draft) until a rule, another input arrow, or the CLI's `? for shortcuts` footer hint."""
    arrow = len(lines[start]) - len(lines[start].lstrip()) + 1
    parts = [typed_lines[start][arrow:]]
    for index in range(start + 1, len(lines)):
        stripped = lines[index].strip()
        if not stripped:
            continue
        if _RULE.fullmatch(stripped) or stripped[:1] in harness.input_box:
            break
        if stripped.startswith("? for shortcuts"):
            break
        parts.append(typed_lines[index])
    return strip_invisible("\n".join(parts)).strip()


def _neighbour_option(lines: list[str], index: int, direction: int) -> int | None:
    """The adjacent option, across blank lines or indented wraps and descriptions."""
    indent = len(lines[index]) - len(lines[index].lstrip())
    neighbour = index + direction
    while 0 <= neighbour < len(lines):
        line = lines[neighbour]
        if option := _OPTION.match(line):
            return int(option[1])
        if line.strip() and len(line) - len(line.lstrip()) <= indent + 2:
            break
        neighbour += direction
    return None


def _arrow_lines(harness: Harness, screen: str) -> list[tuple[int, str]]:
    """The lines starting with the harness's arrow, with their index and the text past it."""
    if not harness.input_box:
        return []
    return [(index, text[1:]) for index, line in enumerate(screen.splitlines())
            if (text := line.lstrip()) and text[:1] in harness.input_box]


def _shows_transcript(harness: Harness, screen: str) -> bool:
    """The transcript footer is below every arrow, not quoted above a live input or menu."""
    arrows = _arrow_lines(harness, screen)
    lines = screen.splitlines()
    if any(_in_input_frame(harness, lines, index) for index, _ in arrows):
        return False
    start = arrows[-1][0] + 1 if arrows else 0
    return shows("\n".join(lines[start:]), harness.transcript_view)


def _in_input_frame(harness: Harness, lines: list[str], index: int) -> bool:
    """An inline input frame starts directly below a rule and has a closing rule."""
    if not harness.input_box or index == 0 or not _RULE.fullmatch(lines[index - 1].strip()):
        return False
    for end in range(index + 1, len(lines)):
        if _RULE.fullmatch(lines[end].strip()):
            return True
    return False


def shows_input_box(agent: AgentKind, screen: str) -> bool:
    """Positive evidence of the CLI's own screen, idle or working, rather than a blank or crashed
    shell. A menu uses the same arrow, so a numbered line counts only inside the ruled input frame.
    Transcript views and unsupported harnesses show no input box."""
    if (harness := HARNESS_BY_AGENT.get(agent)) is None:
        return False
    if _shows_transcript(harness, screen):
        return False
    lines = screen.splitlines()
    return any(not _OPTION.match(text) or _in_input_frame(harness, lines, index)
               for index, text in _arrow_lines(harness, screen))


def input_text(agent: AgentKind, screen: str, typed: str, *, require_frame: bool = True) -> str | None:
    """What the CLI's input holds as one screen read shows it: `screen` its text, `typed` the same lines with their
    ghost text blanked (iterm_bridge.typed_line), since CLIs with `faint_placeholder` draw their empty input's
    placeholder and prompt suggestion as SGR 2 faint text that reads as typed. "" for an input with nothing typed;
    None for a screen with no input to read: an unsupported harness or one without verified faint placeholders, an
    open prompt, the transcript view, a blank or unrecognised screen, a ruled block quoted above a later input arrow,
    or (when `require_frame=True`) no ruled input frame. When `require_frame=False` and no ruled frame is present,
    reads the last non-option input arrow line to detect unsent drafts on unframed composers."""
    harness = HARNESS_BY_AGENT.get(agent)
    lines, typed_lines = screen.splitlines(), typed.splitlines()
    if (harness is None or not harness.input_box or not harness.faint_placeholder
            or len(lines) != len(typed_lines) or _shows_transcript(harness, screen)):
        return None
    if open_prompt(agent, screen, needs_input=False) is not None:
        return None
    arrows = _arrow_lines(harness, screen)
    framed = [index for index, _ in arrows if _in_input_frame(harness, lines, index)]
    if framed:
        start = framed[-1]
        end = next(index for index in range(start + 1, len(lines)) if _RULE.fullmatch(lines[index].strip()))
        # A ruled block inside a completed message above an unframed composer cannot stand in for the live input box.
        if any(index > end for index, _ in arrows):
            if require_frame:
                return None
            unframed = [index for index, text in arrows if index > end and not _OPTION.match(text)]
            if not unframed:
                return None
            return _unframed_input(harness, lines, typed_lines, unframed[-1])
        arrow = len(lines[start]) - len(lines[start].lstrip()) + 1
        body = "\n".join([typed_lines[start][arrow:], *typed_lines[start + 1:end]])
        return strip_invisible(body).strip()
    if require_frame:
        return None
    unframed = [index for index, text in arrows if not _OPTION.match(text)]
    if not unframed:
        return None
    return _unframed_input(harness, lines, typed_lines, unframed[-1])


def _below_input(harness: Harness, screen: str) -> str:
    """Ignore transcript markers above the input. Claude can move the selection
    into a draft while an approval stays open just above the input frame."""
    lines = screen.splitlines()
    for index, text in reversed(_arrow_lines(harness, screen)):
        framed = _in_input_frame(harness, lines, index)
        if framed and harness.pending_answer:
            # The footer may wrap. Stop at the preceding paragraph or frame.
            end = index - 1
            while end and not lines[end - 1].strip():
                end -= 1
            start = end
            while start and lines[start - 1].strip() and not _RULE.fullmatch(lines[start - 1].strip()):
                start -= 1
            if shows("\n".join(lines[start:end]), harness.pending_answer):
                return "\n".join(lines[start:])
        if not _OPTION.match(text) or framed:
            return "\n".join(lines[index:])
    return screen


def shows_update_offer(agent: AgentKind, screen: str) -> bool:
    """Whether `screen` shows the CLI's update offer: a startup dialog (open_prompt) that bears every
    one of the harness's update markers. Never a folder's trust dialog, which has other words."""
    harness = HARNESS_BY_AGENT.get(agent)
    if harness is None or not harness.update_prompt or open_prompt(agent, screen, needs_input=False) != "startup":
        return False
    # A numbered Codex draft has the same arrow as a menu option. No arrow may sit below all
    # the update words; selecting the last update option itself still leaves its words on that line.
    if arrows := _arrow_lines(harness, screen):
        if not shows("\n".join(screen.splitlines()[arrows[-1][0]:]), harness.update_prompt):
            return False
    return all(shows(_below_input(harness, screen), (phrase,)) for phrase in harness.update_prompt)


def shows_trust_prompt(agent: AgentKind, screen: str) -> bool:
    """Whether `screen` shows the agent's folder-trust dialog. Compared without whitespace: a line
    can come back with its spaces drawn as cursor moves, or wrapped where the window is narrow."""
    if (harness := HARNESS_BY_AGENT.get(agent)) is None:
        return False
    return shows(screen, harness.trust_prompt)
