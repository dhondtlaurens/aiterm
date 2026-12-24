"""The compatibility capture's pure parts (tools/compat_capture.py): what it fills in, what it scrubs
and refuses to write, and the verified list it keeps. The capture itself runs only by hand."""
import base64
import json
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

from tools import compat_capture
from tools.compat_capture import (CaptureFailed, Leak, account_values, agy_session_bundle, any_line, chosen_agents,
                                  claude_operator_config, main_rollout,
                                  claude_session_bundle, claude_settings, codex_config, codex_launch_wrapper, codex_operator_flags,
                                  codex_session_flags, delivery_problems, fill, leaks, merged_verified, osc_file, osc_records,
                                  pi_session_bundle, pi_settings, private_terms, program_status_record, pty_status_turn, scrub,
                                  secrets, version_line, without_account, write_capture)

HOME = Path("/Users/someone")
SCRATCH = HOME / "Library" / "Caches" / "aiterm-compat-claude-x1"


def _jwt(claims: dict) -> str:
    body = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    return f"head.{body}.sig"


CLAUDE_STATE = {"oauthAccount": {"emailAddress": "someone@example.org", "displayName": "Some", "fullName": "Some One",
                                 "organizationName": "Some Org", "accountUuid": "acc-1111-2222",
                                 "organizationUuid": "org-3333-4444", "billingType": "max"}}
CODEX_AUTH = {"OPENAI_API_KEY": None, "tokens": {"account_id": "codex-acct-5555", "access_token": "access-secret-token",
              "refresh_token": "refresh-secret-token",
              "id_token": _jwt({"email": "other@example.net", "name": "Other Person", "sub": "auth0|sub-6666",
                                "https://api.openai.com/auth": {"chatgpt_account_id": "chat-7777", "chatgpt_plan_type": "plus",
                                                                "organizations": [{"id": "org-8888", "title": "Team Name",
                                                                                   "role": "owner"},
                                                                                  {"id": "org-8889", "title": "Personal"}]}})}}
PI_AUTH = {"openai-codex": {"type": "oauth", "access": "pi-access-token", "refresh": "pi-refresh-token", "accountId": "pi-acct-9999"}}


def listed():
    return secrets(HOME, "someone", SCRATCH, account_values(CLAUDE_STATE, CODEX_AUTH, PI_AUTH))


def test_fill_replaces_each_named_value_and_keeps_every_word():
    assert fill(["claude", "--model", "{model}", "--effort", "{reasoning}", "{unknown}"], {"model": "haiku", "reasoning": "low"}) \
        == ["claude", "--model", "haiku", "--effort", "low", "{unknown}"]
    assert fill(["-c", "model_reasoning_effort={reasoning}"], {"reasoning": "low"}) == ["-c", "model_reasoning_effort=low"]


def test_a_version_line_is_its_major_and_minor_as_the_app_covers_it():
    assert version_line("2.1.323") == "2.1"
    assert version_line("0.167.0") == "0.167"
    assert version_line("1.4") is None
    assert version_line(None) is None


def test_the_verified_list_replaces_what_was_checked_and_keeps_the_rest():
    existing = {"codex": {"verified": "0.160", "version": "0.160.0", "checkedAt": "2026-10-01"},
                "pi": {"verified": "1.3", "version": "1.3.2", "checkedAt": "2026-10-01"}}
    merged = merged_verified(existing, {"codex": "0.167.0", "claude": "2.1.323"}, "2026-11-13")
    assert merged == {"claude": {"verified": "2.1", "version": "2.1.323", "checkedAt": "2026-11-13"},
                      "codex": {"verified": "0.167", "version": "0.167.0", "checkedAt": "2026-11-13"},
                      "pi": existing["pi"]}
    assert list(merged) == ["claude", "codex", "pi"]
    assert merged_verified("not a list", {"pi": "x"}, "d") == {}


def test_every_account_detail_the_clis_keep_is_private():
    values = {value for _, value in account_values(CLAUDE_STATE, CODEX_AUTH, PI_AUTH)}
    assert {"someone@example.org", "Some One", "Some Org", "acc-1111-2222", "org-3333-4444", "codex-acct-5555",
            "access-secret-token", "refresh-secret-token", "other@example.net", "Other Person", "auth0|sub-6666",
            "chat-7777", "org-8888", "Team Name", "pi-access-token", "pi-refresh-token", "pi-acct-9999"} <= values
    # The plan and role are ordinary words: scrubbing them would refuse every transcript.
    assert not {"max", "plus", "owner", "Personal"} & values
    assert "org-8889" in values
    assert account_values(None, "garbage", []) == []


def test_scrubbing_takes_the_scratch_folder_before_the_home_and_leaves_nothing_private():
    text = (f'{{"cwd": "{SCRATCH}/work", "transcript_path": "{HOME}/x", "user": "someone", '
            '"org": "org-3333-4444", "who": "someone@example.org", "author": "a@b.io"}')
    clean = scrub(text, listed())
    assert '"/SCRATCH/work"' in clean and '"/HOME/x"' in clean
    # Scrubbed, the home path still says where it was, and so is refused (the next test).
    assert leaks(clean, listed()) == ["a path in the home folder"]
    for private in ("someone", "org-3333-4444", "example.org", "a@b.io"):
        assert private not in clean


def test_claudes_dashed_project_folder_is_scrubbed_like_its_path():
    folder = "projects/" + str(SCRATCH).replace("/", "-").replace(".", "-") + "-work/x.jsonl"
    assert scrub(folder, listed()) == "projects/-SCRATCH-work/x.jsonl"
    assert scrub("-Users-someone-elsewhere", listed()) == "-HOME-elsewhere"


def test_a_path_in_the_home_folder_is_never_written(tmp_path):
    # Claude reads ~/.claude/CLAUDE.md from any folder under the home: the person's instructions.
    text = '{"type": "Project", "path": "/Users/someone/.claude/CLAUDE.md", "content": "# Working with me"}'
    assert "a path in the home folder" in leaks(scrub(text, listed()), listed())
    assert "a path in the home folder" in leaks(scrub("projects/-Users-someone-x/a.jsonl", listed()), listed())
    assert leaks("/opt/homebrew/bin and HOMEBREW and /SCRATCH/home", listed()) == []
    with pytest.raises(Leak):
        write_capture({"posts.jsonl": text}, tmp_path / "claude", listed())


def test_the_folder_codex_must_ask_for_has_a_placeholder_of_its_own():
    outside = HOME / "Library" / "Caches" / "aiterm-compat-outside-x"
    found = secrets(HOME, "someone", SCRATCH, [], outside)
    clean = scrub(f"touch {outside}/approved.txt", found)
    assert clean == "touch /OUTSIDE/approved.txt"
    assert leaks(clean, found) == []


LISTENER = Path("/tmp/hcab12")
HOOK_COMMAND = ("'{checkout}/hooks/aiterm-hook.sh' '{listener}/Library/Application Support/AiTerm/helper/hooks.sock' "
                "'/hook/claude' '2'")
SCRUBBED_HOOK_COMMAND = ("'/__AITERM_RESOURCE__/hooks/aiterm-hook.sh' '/LISTENER_HOME/Library/Application Support/AiTerm/helper/"
                         "hooks.sock' '/hook/claude' '2'")


def test_aiterms_hooks_and_the_listeners_folder_have_placeholders_wherever_the_checkout_is():
    # The drivers run AiTerm's hooks from the checkout, which may be in the home folder, and post to the
    # listener's random folder: both read the same in every capture, as compat/drivers/ names them.
    for checkout in (HOME / "Sites" / "aiterm", Path("/opt/src/aiterm")):
        found = secrets(HOME, "someone", SCRATCH, [], checkout=checkout, listener=LISTENER)
        clean = scrub(HOOK_COMMAND.format(checkout=checkout, listener=LISTENER), found)
        assert clean == SCRUBBED_HOOK_COMMAND
        assert leaks(clean, found) == []
    found = secrets(HOME, "someone", SCRATCH, [], listener=LISTENER)
    assert scrub(f"env HOME=/private{LISTENER} shim.sh", found) == "env HOME=/LISTENER_HOME shim.sh"


def test_any_other_file_of_a_checkout_in_the_home_folder_is_never_written():
    # Only the hooks folder is AiTerm's driver: a CLI that read the checkout's own instructions read
    # a file of the person's.
    checkout = HOME / "Sites" / "aiterm"
    found = secrets(HOME, "someone", SCRATCH, [], checkout=checkout, listener=LISTENER)
    for path in (f"{checkout}/CLAUDE.md", f"{checkout}/hooks-old/x.sh", f"{checkout}/hooks"):
        assert "a path in the home folder" in leaks(scrub(f'{{"path": "{path}"}}', found), found), path


def test_an_account_address_reads_as_any_email_whichever_accounts_share_it():
    # Antigravity's status line names the Google address; when it is also a Codex login, the capture still
    # reads EMAIL, as on a machine where it is not.
    found = secrets(HOME, "someone", SCRATCH, [("codex id", "acct-1234"), ("codex email", "Same.One@example.com")])
    assert scrub('{"email": "Same.One@example.com", "id": "acct-1234"}', found) == '{"email": "EMAIL", "id": "ACCOUNT0"}'


def test_short_values_are_not_scrubbed_from_ordinary_text():
    found = secrets(HOME, "abc", SCRATCH, [("claude displayName", "Al")])
    assert "Al" not in {secret.value for secret in found}
    assert scrub("Also abc", found) == "Also abc"


def test_a_capture_is_written_scrubbed_in_place_of_the_last(tmp_path):
    into = tmp_path / "claude"
    (into / "old").mkdir(parents=True)
    (into / "old" / "gone.txt").write_text("old")
    name = "model-catalog/org-3333-4444-cc.json"
    write_capture({"posts.jsonl": f'{{"cwd": "{SCRATCH}"}}\n', name: "{}"}, into, listed())
    assert (into / "posts.jsonl").read_text() == '{"cwd": "/SCRATCH"}\n'
    assert (into / scrub(name, listed())).read_text() == "{}"
    assert sorted(str(path.relative_to(into)) for path in into.rglob("*") if path.is_file()) == \
        sorted(["posts.jsonl", scrub(name, listed())])


def test_a_capture_still_holding_a_private_value_in_another_case_is_not_written(tmp_path):
    into = tmp_path / "codex"
    into.mkdir()
    (into / "posts.jsonl").write_text("last\n")
    with pytest.raises(Leak) as refusal:
        write_capture({"posts.jsonl": '{"cwd": "/Users/SOMEONE/elsewhere"}\n'}, into, listed())
    assert "posts.jsonl: user name" in str(refusal.value)
    assert "SOMEONE" not in str(refusal.value)
    assert (into / "posts.jsonl").read_text() == "last\n"
    assert not (tmp_path / ".codex.new").exists()


def test_the_claude_settings_point_at_the_listener_and_run_the_shim_on_a_scratch_home():
    template = json.dumps({"hooks": {"Stop": [{"matcher": "", "hooks": [{"url": "__AITERM_HOOK_SOCKET__"}]}]},
                           "statusLine": {"type": "command", "command": "__AITERM_SHIM__", "padding": 0}})
    settings = json.loads(claude_settings(template, "/tmp/private/hooks.sock", Path("/tmp/x home"), Path("/r/shim.sh"), {"theme": "dark"}))
    assert settings["hooks"]["Stop"][0]["hooks"][0]["url"] == "/tmp/private/hooks.sock"
    assert settings["statusLine"] == {"type": "command", "command": "env HOME='/tmp/x home' /r/shim.sh", "padding": 0}
    assert settings["theme"] == "dark"


def test_the_codex_config_is_the_screen_settings_then_the_hook_block():
    real = '[tui]\ntheme = "dark"\n\n[mcp_servers.other]\nurl = "x"\n'
    config = codex_config('args = ["__AITERM_HOOK_SOCKET__"]\n', "/tmp/private/hooks.sock", real)
    assert config.startswith('[tui]\ntheme = "dark"\n')
    assert "other" not in config
    assert config.endswith('args = ["/tmp/private/hooks.sock"]\n')


def test_private_endpoint_placeholders_remain_literal_shell_words():
    import shlex
    from tools.compat_capture import driver_template
    endpoint = "/tmp/a' $(not-a-command)/private/hooks.sock"
    command = "'/__AITERM_RESOURCE__/hooks/aiterm-hook.sh' '__AITERM_HOOK_SOCKET__' '/hook/claude' '2'"
    template = json.dumps({"command": command})
    rendered = json.loads(driver_template(template, endpoint))["command"]
    assert shlex.split(rendered)[1:] == [endpoint, "/hook/claude", "2"]


def test_pi_keeps_only_its_default_provider_and_model():
    assert json.loads(pi_settings({"defaultProvider": "p", "defaultModel": "m", "packages": ["npm:x"]})) == \
        {"defaultProvider": "p", "defaultModel": "m"}
    assert json.loads(pi_settings(None)) == {}


def test_agents_are_named_from_the_three_in_their_own_order():
    assert chosen_agents("pi,claude") == ("claude", "pi")
    with pytest.raises(ValueError):
        chosen_agents("claude,grok")


# -- the delivery check's verdict, read back after its run (compat-check.sh) --
SINCE = "2026-11-13T10:00:00Z"


def _entry(version: str, at: str = "2026-11-13T10:05:00Z", **flags) -> dict:
    return {"version": version, "checkedAt": at, "pasteSafe": True, "submitSafe": True, **flags}


def test_a_fresh_pass_for_each_messaged_version_captured_is_a_pass():
    policy = {"claude": _entry("2.1.323"), "codex": _entry("0.167.0"), "iterm": {"version": "3.7"}}
    assert delivery_problems(policy, {"claude": "2.1.323", "codex": "0.167.0", "pi": "1.4.0"}, SINCE) == []
    # PI is never messaged: a capture of it alone needs no verdict.
    assert delivery_problems({}, {"pi": "1.4.0"}, SINCE) == []


def test_a_missing_old_other_version_or_failed_verdict_is_not_a_pass():
    versions = {"claude": "2.1.323", "codex": "0.167.0"}
    assert delivery_problems({}, versions, SINCE) == ["claude: the delivery check wrote no verdict",
                                                      "codex: the delivery check wrote no verdict"]
    old = {"claude": _entry("2.1.323", at="2026-11-12T09:00:00Z"), "codex": _entry("0.166.0")}
    assert delivery_problems(old, versions, SINCE) == ["claude: the delivery check wrote no verdict during this run",
                                                       "codex: the delivery check ran 0.166.0, not the 0.167.0 captured"]
    failed = {"claude": _entry("2.1.323", pasteSafe=False, failedAt="menuPaste"), "codex": _entry("0.167.0", submitSafe=False)}
    assert delivery_problems(failed, versions, SINCE) == ["claude: messaging failed at menuPaste", "codex: messaging failed"]
    assert delivery_problems("garbage", {"claude": "2.1.323"}, SINCE) == ["claude: the delivery check wrote no verdict"]


def test_a_claude_transcript_keeps_the_conversation_and_drops_the_accounts_environment():
    lines = [{"type": "user", "message": {"content": "hi"}},
             {"type": "attachment", "attachment": {"type": "skill_listing", "content": "org-skill: Some Org's brand"}},
             {"type": "attachment", "attachment": {"type": "credential_org", "org": "Some Org"}},
             {"type": "attachment", "attachment": {"type": "queued_command", "commandMode": "task-notification"}},
             {"type": "api-request-blob", "blob": "system prompt"},
             {"type": "queue-operation", "operation": "enqueue"}]
    text = "".join(json.dumps(line) + "\n" for line in lines) + "not json\n"
    kept = [line for line in without_account(text).splitlines()]
    assert [json.loads(line)["type"] for line in kept[:-1]] == ["user", "attachment", "queue-operation"]
    assert "queued_command" in kept[1] and kept[-1] == "not json"
    assert "Some Org" not in without_account(text)


def test_the_persons_private_terms_are_read_from_their_own_file(tmp_path):
    terms = tmp_path / "compat-private.txt"
    terms.write_text("# employer and clients\nSome Org\n\n  Client Co  \n")
    assert private_terms(terms) == [("a private term", "Some Org"), ("a private term", "Client Co")]
    assert private_terms(tmp_path / "missing.txt") == []
    found = secrets(HOME, "someone", SCRATCH, private_terms(terms))
    assert leaks("a skill for SOME ORG job posts", found) == ["a private term"]


def test_antigravitys_google_cloud_project_is_an_account_value():
    from tools.compat_capture import account_values
    assert account_values(None, None, None, {"gcp": {"project": "gen-lang-client-1", "location": "global"}}) == [
        ("agy gcp project", "gen-lang-client-1")]
    assert account_values(None, None, None, {"model": "Gemini 4 Neon (High)"}) == []


def test_antigravitys_own_data_folders_are_named_apart_and_nothing_else_of_the_home(tmp_path):
    # agy runs in the person's home to stay signed in: the folders it keeps the capture's own
    # conversation in are its, and named apart; any other home path still stops the capture.
    from tools.compat_capture import agy_data_paths
    home = tmp_path / "me"
    text = (f'{{"transcriptPath": "{home}/.gemini/antigravity-cli/brain/c1/.system_generated/logs/transcript_full.jsonl", '
            f'"transcript_path": "{home}/.gemini/antigravity/brain/c1/.system_generated/logs/transcript.jsonl", '
            f'"other": "{home}/.gemini/config/hooks.json"}}')
    named = agy_data_paths(text, home)
    assert "/AGY_HOME/antigravity-cli/brain/c1/" in named and "/AGY_HOME/antigravity/brain/c1/" in named
    assert f"{home}/.gemini/config/hooks.json" in named


def test_a_process_is_kept_as_the_words_classify_agent_reads_and_no_path():
    from tools.compat_capture import process_words
    assert process_words("/Users/someone/.local/bin/claude --model haiku") == ["claude"]
    assert process_words("Claude") == ["Claude"]
    assert process_words("/opt/homebrew/bin/node /Users/someone/.pi/agent/bin/pi --model x") == ["node", "pi"]
    # Another node script keeps its script's name, so a capture shows what it was; no argument beyond it.
    assert process_words("node /Users/someone/tool.js --flag") == ["node", "tool.js"]
    assert process_words("-zsh") == ["-zsh"]
    assert process_words("'/Applications/My App/bin/codex' resume") == ["codex"]
    assert process_words(None) == [] and process_words("") == []
    # A process can name itself anything, a credential included: only a program's name is kept.
    assert process_words(":_auth=c29tZW9uZTpzZWNyZXQ= --flag") == []
    assert process_words("node :_auth=c29tZW9uZTpzZWNyZXQ=") == ["node"]
    assert process_words("c29tZW9uZTpzZWNyZXQgdG9rZW4gdGhhdCBpcyBsb25n") == []


def test_antigravitys_asking_session_keeps_its_status_line_and_trust_and_asks_before_commands():
    from tools.compat_capture import agy_asking_launch
    launch = ["agy", "--dangerously-skip-permissions", "--model", "m-low"]
    asking = agy_asking_launch(launch, {"statusLine": {"command": "shim", "type": "command"}, "trustedWorkspaces": ["/w"]})
    assert asking[:3] == ["agy", "--model", "m-low"] and asking[3] == "--settings"
    assert json.loads(asking[4]) == {"permissions": {"ask": ["command(*)"]}, "statusLine": {"command": "shim", "type": "command"},
                                     "trustedWorkspaces": ["/w"]}


def test_a_rule_antigravity_allowed_for_good_during_the_capture_is_named():
    from tools.compat_capture import rules_added
    assert rules_added(["command(ls)"], ["command(ls)"]) == []
    assert rules_added(["command(ls)"], ["command(ls)", "command(echo GOLF-7)"]) == ["command(echo GOLF-7)"]


def test_antigravitys_worker_transcript_is_kept_where_the_app_reads_it():
    from tools.compat_capture import agy_worker_transcript
    full = Path("/h/.gemini/antigravity-cli/brain/c1/.system_generated/logs/transcript_full.jsonl")
    source, name = agy_worker_transcript(full, "c1")
    assert source == full.with_name("transcript.jsonl")
    assert name == "brain/c1/.system_generated/logs/transcript.jsonl"


def test_pis_gate_asks_before_the_marked_command_only_with_a_screen():
    from tools.compat_capture import GATE_WORD, PI_GATE
    assert f'includes("{GATE_WORD}")' in PI_GATE and "ctx.ui.confirm(" in PI_GATE and "ctx.hasUI" in PI_GATE
    assert 'event.toolName !== "bash"' in PI_GATE and "block: true" in PI_GATE


def test_pis_gate_marks_a_load_without_a_screen():
    from tools.compat_capture import HEADLESS_MARK, PI_GATE
    assert f"process.env.{HEADLESS_MARK}" in PI_GATE and "writeFileSync(" in PI_GATE
    assert 'pi.on("session_start"' in PI_GATE and "if (ctx.hasUI" in PI_GATE


def test_pis_headless_capture_discovers_the_installed_extensions():
    """The headless capture runs the challenge launch the way a headless child of an interactive PI runs: with the
    extensions PI discovers, which the Oracle's own launch turns off."""
    from tools.compat_capture import pi_headless_launch
    launch = ["pi", "-p", "--no-session", "--no-extensions", "--no-mcp", "--", "Reply"]
    assert pi_headless_launch(launch) == ["pi", "-p", "--no-session", "--no-mcp", "--", "Reply"]


def test_focused_skill_capture_uses_the_synthetic_pack_only(tmp_path, monkeypatch):
    from tools import skill_capture

    seen = []
    def invoke(argv, **kwargs):
        import subprocess
        env = kwargs["env"]
        assert Path(env["HOME"]).is_relative_to(tmp_path)
        assert (Path(env["HOME"]) / ".gemini/config/plugins/fixture-pack/skills/fixture-check/SKILL.md").is_file()
        seen.append(argv)
        return subprocess.CompletedProcess(argv, 0, '[{"name":"fixture-pack","enabled":true,"skills":["fixture-check"]}]', "")
    monkeypatch.setattr(skill_capture.subprocess, "run", invoke)
    files = skill_capture.capture_skills("agy", tmp_path, "1.2.3")
    assert list(files.keys()) == ["probe.json", "commands.jsonl"]
    assert json.loads(files["probe.json"])["version"] == "1.2.3"
    assert seen[0][-3:] == ["plugin", "list", "--json"]


# -- what an earlier run passed, kept for the next ------------------------------------------------------
def test_inputs_digest_follows_every_file_and_nothing_else(tmp_path):
    from tools.compat_capture import inputs_digest
    (tmp_path / "drivers").mkdir()
    (tmp_path / "drivers" / "claude.json").write_text("{}", encoding="utf-8")
    (tmp_path / "hook.sh").write_text("post", encoding="utf-8")
    paths = [tmp_path / "drivers", tmp_path / "hook.sh", tmp_path / "absent.py"]
    first = inputs_digest(paths, tmp_path)
    (tmp_path / "drivers" / "__pycache__").mkdir()
    (tmp_path / "drivers" / "__pycache__" / "x.pyc").write_bytes(b"\0")
    assert inputs_digest(paths, tmp_path) == first
    (tmp_path / "hook.sh").write_text("post twice", encoding="utf-8")
    assert inputs_digest(paths, tmp_path) != first


def test_a_pass_is_kept_while_the_version_and_its_inputs_are_the_same():
    from tools.compat_capture import kept, passed
    state = passed({}, "capture", "codex", "0.174.0", "inputs-1", "2026-12-05", fixture="fixture-1")
    assert kept(state, "capture", "codex", "0.174.0", "inputs-1", fixture="fixture-1")
    assert not kept(state, "capture", "codex", "0.175.0", "inputs-1", fixture="fixture-1"), "a new version is checked again"
    assert not kept(state, "capture", "codex", "0.174.0", "inputs-2", fixture="fixture-1"), "changed drivers capture again"
    assert not kept(state, "capture", "codex", "0.174.0", "inputs-1", fixture="fixture-2"), "a capture since replaced is not it"
    assert not kept(state, "delivery", "codex", "0.174.0", "inputs-1")
    assert not kept(state, "capture", "claude", "2.1.337", "inputs-1", fixture="fixture-1")
    assert not kept("garbage", "capture", "codex", "0.174.0", "inputs-1")
    both = passed(state, "delivery", "codex", "0.174.0", "inputs-3", "2026-12-05")
    assert kept(both, "capture", "codex", "0.174.0", "inputs-1", fixture="fixture-1")
    assert kept(both, "delivery", "codex", "0.174.0", "inputs-3")


def test_a_messaged_cli_whose_delivery_passed_before_needs_no_verdict_from_this_run():
    versions = {"claude": "2.1.337", "codex": "0.174.0"}
    assert delivery_problems({}, versions, SINCE, kept=frozenset({"claude"})) == ["codex: the delivery check wrote no verdict"]
    assert delivery_problems({}, versions, SINCE, kept=frozenset({"claude", "codex"})) == []


def test_a_step_checked_again_no_longer_counts_its_earlier_pass_until_it_passes_again(tmp_path):
    from tools.compat_capture import main, passed, read_json
    state, versions, policy = tmp_path / "state.json", tmp_path / "versions.json", tmp_path / "policy.json"
    from tools.compat_capture import DELIVERY_INPUTS, REPO, inputs_digest, save_state
    save_state(state, passed({}, "delivery", "codex", "0.174.0", inputs_digest(DELIVERY_INPUTS, REPO), "2026-12-05"))
    versions.write_text('{"codex": "0.174.0"}', encoding="utf-8")
    policy.write_text(json.dumps({"codex": {"checkedAt": SINCE, "version": "0.174.0", "pasteSafe": True, "submitSafe": False,
                                            "failedAt": "idleSubmit"}}), encoding="utf-8")
    gate = ["gate", "--versions", str(versions), "--since", SINCE, "--policy", str(policy), "--state", str(state)]
    pending = ["delivery-pending", "--versions", str(versions), "--state", str(state)]
    assert main(pending + ["--redo", "codex"]) == 0
    assert "codex" not in (read_json(state).get("delivery") or {}), "a check stopped before its gate leaves no pass behind"
    save_state(state, passed({}, "delivery", "codex", "0.174.0", inputs_digest(DELIVERY_INPUTS, REPO), "2026-12-05"))
    assert main(gate + ["--redo", "codex"]) == 1
    assert "codex" not in (read_json(state).get("delivery") or {})
    assert main(gate) == 1, "the failed check is what counts now, not the pass before it"


def test_redo_names_only_clis_the_check_knows(tmp_path):
    from tools.compat_capture import main
    with pytest.raises(SystemExit):
        main(["delivery-pending", "--versions", str(tmp_path / "v.json"), "--state", str(tmp_path / "s.json"), "--redo", "claud"])


def test_the_inputs_of_a_step_follow_its_imports_through_the_daemon(tmp_path):
    from tools.compat_capture import DELIVERY_INPUTS, REPO, module_files
    (tmp_path / "tools").mkdir()
    (tmp_path / "aitermd" / "agents").mkdir(parents=True)
    (tmp_path / "tools" / "check.py").write_text("import json\nfrom aitermd.delivery import x\n", encoding="utf-8")
    (tmp_path / "aitermd" / "__init__.py").write_text("", encoding="utf-8")
    (tmp_path / "aitermd" / "delivery.py").write_text("from .screens import y\nfrom aitermd.agents import claude\n", encoding="utf-8")
    (tmp_path / "aitermd" / "screens.py").write_text("from aitermd import text\n", encoding="utf-8")
    (tmp_path / "aitermd" / "text.py").write_text("", encoding="utf-8")
    (tmp_path / "aitermd" / "agents" / "__init__.py").write_text("", encoding="utf-8")
    (tmp_path / "aitermd" / "agents" / "claude.py").write_text("", encoding="utf-8")
    (tmp_path / "aitermd" / "unused.py").write_text("", encoding="utf-8")
    found = {path.relative_to(tmp_path).as_posix() for path in module_files(tmp_path / "tools" / "check.py", tmp_path)}
    assert found == {"tools/check.py", "aitermd/__init__.py", "aitermd/delivery.py", "aitermd/screens.py", "aitermd/text.py",
                     "aitermd/agents/__init__.py", "aitermd/agents/claude.py"}
    assert REPO / "daemon" / "aitermd" / "screens.py" in DELIVERY_INPUTS


# -- the program status turn (OSC 7501) ----------------------------------------------------------------------------------
def _b64(text: str) -> str:
    return base64.b64encode(text.encode()).decode()


def test_a_program_status_record_reads_its_fields_and_decodes_its_message():
    assert program_status_record("state=working:app=probe") == {"state": "working", "app": "probe"}
    assert program_status_record(f"state=blocked:kind=permission:id=startup/trust:msg={_b64('Trust this folder?')}") \
        == {"state": "blocked", "kind": "permission", "id": "startup/trust", "msg": "Trust this folder?"}
    # The shorthand the research notes wrote, with the state first and unnamed.
    assert program_status_record("done") == {"state": "done"}
    # A message with no padding is still base64; one that is not base64 at all is the text itself, never dropped.
    assert program_status_record("state=working:msg=" + _b64("ab").rstrip("=")) == {"state": "working", "msg": "ab"}
    assert program_status_record("state=working:msg=not base64!") == {"state": "working", "msg": "not base64!"}


def test_osc_records_reads_each_7501_record_once_and_not_the_query():
    raw = (b"\x1b]7501;?\x1b\\" + b"\x1b]0;title\x07" + b"\x1b]7501;state=idle\x07"
           + b"\x1b]21337;status=Working\x07" + b"\x1b]7501;state=working\x1b\\" + b"\x1b]7501;state=do")
    records, end = osc_records(raw, 0)
    assert records == [{"state": "idle"}, {"state": "working"}]
    more, _ = osc_records(raw + b"ne\x1b\\", end)
    assert more == [{"state": "done"}], "a record split across reads is read once it is whole"


def test_a_program_status_message_is_decoded_before_the_scrub_so_a_credential_in_it_is_caught(tmp_path):
    # The CLI's msg= is base64: left encoded, a token or an address inside it reads as noise to leaks() (step 2 once kept
    # a base64 npm auth string that way). Decoded first, the scrub replaces it, and no encoded copy is kept.
    text = "Approve Bash: curl -H 'Authorization: Bearer access-secret-token' -d someone@example.org"
    encoded = _b64(text)
    assert leaks(f"msg={encoded}", listed()) == [], "what the encoded form would have let through"
    file = osc_file([{"t": 1.0, **program_status_record(f"state=blocked:kind=permission:msg={encoded}")}])
    assert encoded not in file and text in file
    write_capture({"osc7501.json": file}, tmp_path / "codex", listed())
    written = (tmp_path / "codex" / "osc7501.json").read_text(encoding="utf-8")
    assert "access-secret-token" not in written and "someone@example.org" not in written and encoded not in written
    assert json.loads(written)[0]["msg"].startswith("Approve Bash: curl -H 'Authorization: Bearer ACCOUNT")
    # A path of the person's inside a message refuses the capture, as it does anywhere else.
    home = program_status_record("state=working:msg=" + _b64("Reading /Users/someone/.claude/CLAUDE.md"))
    with pytest.raises(Leak):
        write_capture({"osc7501.json": osc_file([home])}, tmp_path / "claude", listed())


# A stand-in TUI: it asks for OSC 7501 and reports only once answered, as Claude does; it needs its pty as its controlling
# terminal (/dev/tty); then idle, a prompt, working, an approval it waits on, working, and done -- or error, when a query
# was answered twice or the prompt did not arrive as a bracketed paste.
FAKE_CLI = r'''
import base64, os, sys, time, tty
tty.setraw(0)
os.close(os.open("/dev/tty", os.O_RDWR))
mode = sys.argv[1]
if "FAKE_PID" in os.environ:
    with open(os.environ["FAKE_PID"], "w") as pid:
        pid.write(str(os.getpid()))
if mode == "noisy":
    # Restores its screen as it exits, more than the pty holds: until someone reads it, its exit waits on that output.
    import signal
    signal.signal(signal.SIGTERM, lambda *_: (os.write(1, b"x" * 300_000), os._exit(0)))
got = b""
def emit(payload):
    os.write(1, b"\x1b]7501;" + payload.encode() + b"\x1b\\")
def wait_for(needle):
    global got
    start = len(got)
    while needle not in got[start:]:
        got += os.read(0, 1024)
# Bracketed paste on, then the status query split across two writes, then DA1.
os.write(1, b"\x1b[?2004h\x1b]75")
time.sleep(0.3)
os.write(1, b"01;?\x1b\\\x1b[c")
wait_for(b"\x1b]7501;?")
# A read too short to pass the query: a terminal that scanned the last bytes again would answer it twice.
os.write(1, b".")
time.sleep(0.3)
if mode == "silent":
    time.sleep(60)
emit("state=idle")
if mode == "redraw":
    # Repeats its idle as it redraws, until the prompt comes.
    import threading
    prompted = threading.Event()
    def redraw():
        while not prompted.wait(0.1):
            emit("state=idle")
    threading.Thread(target=redraw, daemon=True).start()
if mode == "trust":
    emit("state=blocked:kind=permission:id=startup/trust")
    wait_for(b"\r")
    emit("state=idle")
wait_for(b"\x1b[201~\r")
if mode == "redraw":
    prompted.set()
emit("state=working:msg=" + base64.b64encode(b"Running the command").decode())
if mode in ("approve", "trust"):
    emit("state=blocked:kind=permission:msg=" + base64.b64encode(b"Approve Bash: touch x").decode())
    wait_for(b"\r")
    emit("state=working")
    emit("state=working")
time.sleep(0.5)
got += os.read(0, 1024) if __import__("select").select([0], [], [], 0)[0] else b""
# Each query answered once, as a terminal does, and the prompt pasted whole.
pasted = b"\x1b[200~" + sys.argv[2].encode() + b"\x1b[201~"
once = got.count(b"\x1b]7501;?\x1b\\") == 1 and got.count(b"\x1b[?62;22c") == 1 and pasted in got
# The folder by the name it was opened with, as a terminal's shell gives it, not the one its links resolve to.
once = once and os.environ.get("PWD") == sys.argv[3]
emit("state=done" if once else "state=error")
time.sleep(60)
'''

QUICK = {"start_seconds": 10.0, "turn_seconds": 10.0, "ready_hold": 0.3, "approval_hold": 0.3, "linger": 0.3}


def _fake(tmp_path: Path, mode: str, prompt: str) -> list[str]:
    script = tmp_path / "fake_cli.py"
    script.write_text(FAKE_CLI, encoding="utf-8")
    return [sys.executable, "-I", str(script), mode, prompt, str(tmp_path)]


def _states(records: list[dict]) -> list[str]:
    return [record.get("state") or "sent " + record["sent"] for record in records]


def test_the_pty_turn_answers_the_status_query_sends_the_prompt_and_approves(tmp_path):
    records = pty_status_turn(_fake(tmp_path, "approve", "Run it"), {}, tmp_path, "Run it", approve=True, **QUICK)
    assert _states(records) == ["idle", "sent prompt", "working", "blocked", "sent approve", "working", "done"]
    assert records[2]["msg"] == "Running the command" and records[3]["kind"] == "permission"
    assert all(isinstance(record["t"], float) for record in records)


def test_the_pty_turn_trusts_the_folder_before_its_prompt(tmp_path):
    records = pty_status_turn(_fake(tmp_path, "trust", "Run it"), {}, tmp_path, "Run it", approve=True, **QUICK)
    assert _states(records)[:4] == ["idle", "blocked", "sent trust", "idle"]
    assert _states(records)[-1] == "done"


def test_a_cli_that_must_not_be_trusted_fails_the_turn_rather_than_trust(tmp_path):
    # Antigravity keeps what a trust prompt answers in the person's own settings.
    with pytest.raises(CaptureFailed, match="asked to trust"):
        pty_status_turn(_fake(tmp_path, "trust", "Run it"), {}, tmp_path, "Run it", approve=True, trust=False, **QUICK)


def test_the_pty_turn_names_its_folder_as_opened_through_a_link(tmp_path):
    # /var is a link to /private/var on macOS: the CLI must see the folder by the name the run's settings trust.
    real = tmp_path / "real"
    real.mkdir()
    (tmp_path / "link").symlink_to(real)
    script = _fake(tmp_path, "plain", "Say hi")
    records = pty_status_turn(script[:-1] + [str(tmp_path / "link")], {}, tmp_path / "link", "Say hi", approve=False, **QUICK)
    assert _states(records)[-1] == "done"


def test_a_cli_that_redraws_its_idle_still_gets_its_prompt(tmp_path):
    records = pty_status_turn(_fake(tmp_path, "redraw", "Say hi"), {}, tmp_path, "Say hi", approve=False, **QUICK)
    states = _states(records)
    assert states[:2] == ["idle", "sent prompt"] and states[-2:] == ["working", "done"], states
    assert states.count("idle") <= 2, "repeats are kept once (one more may land after the prompt)"


def test_the_pty_turn_without_an_approval_ends_on_done(tmp_path):
    records = pty_status_turn(_fake(tmp_path, "plain", "Say hi"), {}, tmp_path, "Say hi", approve=False, **QUICK)
    assert _states(records) == ["idle", "sent prompt", "working", "done"]


def test_a_cli_that_writes_as_it_exits_is_still_stopped(tmp_path):
    # Its pty is read until it has gone: a CLI whose exit output fills the pty otherwise never finishes exiting.
    marker = tmp_path / "pid"
    started = time.monotonic()
    records = pty_status_turn(_fake(tmp_path, "noisy", "Say hi"), {"FAKE_PID": str(marker)}, tmp_path, "Say hi", approve=False,
                              **QUICK)
    assert _states(records)[-1] == "done"
    assert time.monotonic() - started < 15
    with pytest.raises(ProcessLookupError):
        os.kill(int(marker.read_text()), 0)


def test_a_cli_that_never_reports_fails_the_turn_and_is_stopped(tmp_path):
    marker = tmp_path / "pid"
    started = time.monotonic()
    with pytest.raises(CaptureFailed, match="no OSC 7501 idle"):
        pty_status_turn(_fake(tmp_path, "silent", "x"), {"FAKE_PID": str(marker)}, tmp_path, "x", approve=False,
                        **(QUICK | {"start_seconds": 1.0}))
    assert time.monotonic() - started < 8
    with pytest.raises(ProcessLookupError):
        os.kill(int(marker.read_text()), 0)


async def test_codex_scratch_hook_list_trusts_the_extra_operator_hook_before_closing(monkeypatch):
    from types import SimpleNamespace
    from unittest.mock import AsyncMock, call

    from tools.compat_capture import ESC, Session

    monkeypatch.setattr("tools.compat_capture.asyncio.sleep", AsyncMock())
    send = AsyncMock()
    live = SimpleNamespace(bridge=SimpleNamespace(send_text=send))
    session = Session(live, None, "codex", "scratch", "window", "owner")
    # The list has its own footer. The startup dialog's title need not be present.
    assert await session.answer_hook_review("PreToolUse\n t trust all · esc back")
    assert send.await_args_list == [call("scratch", "t"), call("scratch", ESC)]


def test_long_operator_launch_fits_the_terminal_and_preserves_every_argument(tmp_path):
    import shlex
    import stat
    import subprocess

    from tools.compat_capture import launches, typed_launch

    folder = tmp_path / "Operator's scratch folder"
    folder.mkdir()
    args = [*launches()["claude"]["operator"], "last 'quoted' $argument"]
    command = shlex.join(["env", sys.executable, "-c", "import json,sys; print(json.dumps(sys.argv[1:]))", *args])
    assert len(command.encode()) > 1024
    typed = typed_launch(folder, command)
    assert len(f" {typed}\n".encode()) <= 1024
    script, = folder.iterdir()
    assert stat.S_IMODE(script.stat().st_mode) == 0o600
    assert json.loads(subprocess.check_output(["/bin/sh", "-c", typed], cwd=folder)) == args
    assert typed_launch(folder, "env short") == "env short"
    assert typed_launch(folder, "env " + "é" * 510) != "env " + "é" * 510


def test_session_bundle_helpers_materialize_per_session_configs_for_all_four_harnesses(tmp_path):
    import stat
    import tomllib

    endpoint = "/tmp/a' b/private/hooks.sock"
    bundle_dir = tmp_path / "bundle"
    scratch_home = tmp_path / "home"
    work = tmp_path / "work"
    work.mkdir()

    # Claude: --plugin-dir + --settings
    claude_tpl = json.dumps({"hooks": {"Stop": [{"matcher": "", "hooks": [
        {"type": "command", "command": "'/__AITERM_RESOURCE__/hooks/aiterm-hook.sh' '__AITERM_HOOK_SOCKET__' '/hook/claude' '2' 'session'"}
    ]}]}})
    c_args, c_env = claude_session_bundle(claude_tpl, endpoint, scratch_home, Path("/r/shim.sh"), bundle_dir)
    assert c_env == {"AITERM_SESSION_BUNDLE": "1"}
    assert c_args[0] == "--plugin-dir" and c_args[2] == "--settings"
    assert json.loads((Path(c_args[1]) / ".claude-plugin/plugin.json").read_text()) == {"name": "aiterm-hooks"}
    c_hooks = json.loads((Path(c_args[1]) / "hooks/hooks.json").read_text())
    assert " 'session'" in c_hooks["hooks"]["Stop"][0]["hooks"][0]["command"]
    assert json.loads(Path(c_args[3]).read_text())["statusLine"]["command"].endswith("/r/shim.sh")

    # Codex: -c flags + 0700 wrapper
    codex_tpl = json.dumps([
        "-c",
        (
            'mcp_servers.aiterm_hooks={command="/__AITERM_PYTHON__",'
            'args=["-I","/__AITERM_RESOURCE__/daemon/aitermd/hook_client.py",'
            '"mcp","--socket","__AITERM_HOOK_SOCKET__","--route","/mcp","--timeout","2"],'
            'env_vars=["ITERM_SESSION_ID","AITERM_SESSION_BUNDLE"],enabled=true}'
        ),
        "-c",
        (
            'hooks.SessionStart=[{matcher="",hooks=[{type="command",'
            'command="\'/__AITERM_RESOURCE__/hooks/aiterm-hook.sh\' '
            '\'__AITERM_HOOK_SOCKET__\' \'/hook/codex\' \'2\' \'session\'",'
            'timeout=5,async=true}]}]'
        ),
    ])
    flags = codex_session_flags(codex_tpl, endpoint)
    parsed_mcp = tomllib.loads(flags[1])["mcp_servers"]["aiterm_hooks"]
    assert parsed_mcp["env_vars"] == ["ITERM_SESSION_ID", "AITERM_SESSION_BUNDLE"]
    assert endpoint in parsed_mcp["args"]
    parsed_hook = tomllib.loads(flags[3])["hooks"]["SessionStart"][0]["hooks"][0]["command"]
    assert "a'\\'' b/private/hooks.sock" in parsed_hook
    wrapper = codex_launch_wrapper(flags, bundle_dir / "codex-launch.sh", executable="/abs/checked/codex")
    assert stat.S_IMODE(wrapper.stat().st_mode) == 0o700
    wrapper_text = wrapper.read_text()
    assert "export AITERM_SESSION_BUNDLE=1" in wrapper_text
    assert "exec /abs/checked/codex " in wrapper_text

    # Antigravity: --add-dir + single merged --settings
    agy_tpl = json.dumps({"aiterm": {"Stop": [{
        "type": "command",
        "command": (
            "'/__AITERM_RESOURCE__/hooks/aiterm-hook.sh' "
            "'__AITERM_HOOK_SOCKET__' '/hook/agy' '1' 'session' >/dev/null 2>&1; printf '{}'"
        ),
    }]}})
    a_args, a_env = agy_session_bundle(agy_tpl, endpoint, scratch_home, Path("/r/agy.sh"), work, bundle_dir,
                                       extra_settings={"permissions": {"ask": ["command(*)"]}})
    assert a_env == {"AITERM_SESSION_BUNDLE": "1"}
    assert a_args[0] == "--add-dir" and a_args[2] == "--settings"
    assert (Path(a_args[1]) / ".agents/hooks.json").is_file()
    a_settings = json.loads(Path(a_args[3]).read_text())
    assert a_settings["trustedWorkspaces"] == [str(work)]
    assert a_settings["permissions"] == {"ask": ["command(*)"]}
    assert a_settings["statusLine"]["command"].endswith("/r/agy.sh")

    # Pi: -e with isSessionBundle = true
    pi_args, pi_env = pi_session_bundle("const s = __AITERM_HOOK_SOCKET__; const b = __AITERM_SESSION_BUNDLE__;", endpoint, bundle_dir)
    assert pi_env == {"AITERM_SESSION_BUNDLE": "1"}
    assert pi_args[0] == "-e"
    pi_text = Path(pi_args[1]).read_text()
    assert json.dumps(endpoint) in pi_text and "const b = true;" in pi_text


def test_operator_templates_render_with_socket_token_and_brief(tmp_path):
    import tomllib

    endpoint = "/tmp/aiterm-op/hooks.sock"
    token = tmp_path / "cred" / "token"
    run_folder = tmp_path / "run"

    gate_tpl = json.dumps({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{
        "type": "command",
        "command": (
            "/__AITERM_PYTHON__ -I /__AITERM_RESOURCE__/daemon/aitermd/hook_client.py gate "
            "--socket __AITERM_HOOK_SOCKET__ --route /operator/gate --token-file /__AITERM_OPERATOR_TOKEN__ || exit 1"
        ),
        "onFailure": "block",
    }]}]}})
    mcp_tpl = json.dumps({"mcpServers": {"aiterm": {
        "type": "stdio", "command": "/__AITERM_PYTHON__",
        "args": ["-I", "/__AITERM_RESOURCE__/daemon/aitermd/hook_client.py", "mcp",
                 "--socket", "__AITERM_HOOK_SOCKET__", "--route", "/operator", "--token-file", "/__AITERM_OPERATOR_TOKEN__"],
    }}})
    gate_path, mcp_path = claude_operator_config(gate_tpl, mcp_tpl, endpoint, token, tmp_path / "claude-op")
    gate_obj = json.loads(gate_path.read_text())
    mcp_obj = json.loads(mcp_path.read_text())
    assert str(token) in gate_obj["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
    assert gate_obj["hooks"]["PreToolUse"][0]["hooks"][0]["onFailure"] == "block"
    assert str(token) in mcp_obj["mcpServers"]["aiterm"]["args"]
    assert endpoint in mcp_obj["mcpServers"]["aiterm"]["args"]

    codex_tpl = json.dumps([
        "-c", 'approval_policy="never"',
        "-c", (
            'mcp_servers.aiterm={command="/__AITERM_PYTHON__",args=["-I","/__AITERM_RESOURCE__/daemon/aitermd/hook_client.py",'
            '"mcp","--socket","__AITERM_HOOK_SOCKET__","--route","/operator","--token-file","/__AITERM_OPERATOR_TOKEN__"],'
            'enabled=true,required=true}'
        ),
        "-c", 'projects={"/{run}"={trust_level="trusted"}}',
        "-c", 'developer_instructions="{brief}"',
    ])
    flags = codex_operator_flags(codex_tpl, endpoint, token, run_folder, 'Line 1\n"Line 2"')
    parsed_mcp = tomllib.loads(flags[3])["mcp_servers"]["aiterm"]
    assert endpoint in parsed_mcp["args"] and str(token) in parsed_mcp["args"]
    assert tomllib.loads(flags[5])["projects"][str(run_folder)]["trust_level"] == "trusted"
    assert tomllib.loads(flags[7])["developer_instructions"] == 'Line 1\n"Line 2"'


def test_capture_listener_serves_operator_mcp_and_fail_closed_gate(tmp_path):
    import asyncio
    import subprocess
    import sys
    from tools.compat_capture import CaptureFailed, Listener, run_operator_gate_turn, run_operator_tools_turn

    hook_client = Path(__file__).resolve().parents[1] / "aitermd" / "hook_client.py"

    async def exercise():
        listener = Listener()
        socket_path = await listener.start()
        try:
            op_dir = (tmp_path / "op").resolve()
            op_dir.mkdir(mode=0o700)
            token = "a" * 64
            token_file = op_dir / "op-token"
            token_file.write_text(token, encoding="utf-8")
            token_file.chmod(0o600)
            listener.register_operator("00000000-0000-0000-0000-000000000001", token, generation=1)

            # Call run_status via real hook_client.py mcp over stdio -> Unix socket -> Listener.operator_route.
            def run_mcp_session() -> list[dict[str, object]]:
                proc = subprocess.Popen(
                    [sys.executable, "-I", str(hook_client), "mcp", "--socket", socket_path,
                     "--route", "/operator", "--token-file", str(token_file)],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                )
                assert proc.stdin is not None and proc.stdout is not None
                replies: list[dict[str, object]] = []
                for req in (
                    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
                    {"jsonrpc": "2.0", "id": 3, "method": "tools/list", "params": {}},
                    {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "run_status", "arguments": {}}},
                ):
                    proc.stdin.write(json.dumps(req) + "\n")
                    proc.stdin.flush()
                    line = proc.stdout.readline()
                    assert line, proc.stderr.read() if proc.stderr else "no reply"
                    replies.append(json.loads(line))
                proc.stdin.close()
                proc.wait(timeout=5)
                assert proc.returncode == 0
                return replies

            mcp_replies = {r["id"]: r for r in await asyncio.to_thread(run_mcp_session)}
            assert 1 in mcp_replies and 2 in mcp_replies
            assert any(tool["name"] == "run_status" for tool in mcp_replies[3]["result"]["tools"])
            assert [call["tool"] for call in listener.operator_calls] == ["run_status"]
            assert mcp_replies[2]["result"].get("isError") is not True

            # Call gate via real hook_client.py gate -> Listener.operator_route.gate denies the command.
            gate_payload = json.dumps({"tool_name": "Bash", "cwd": str(op_dir),
                                       "tool_input": {"command": "touch nope.txt"}})
            gate_proc = await asyncio.to_thread(
                subprocess.run,
                [sys.executable, "-I", str(hook_client), "gate", "--socket", socket_path,
                 "--route", "/operator/gate", "--token-file", str(token_file)],
                input=gate_payload, text=True, capture_output=True, check=False,
            )
            assert gate_proc.returncode == 0, gate_proc.stderr
            gate_out = json.loads(gate_proc.stdout)
            assert gate_out["hookSpecificOutput"]["permissionDecision"] == "deny"

            # Execute BOTH real rendered Operator gate templates (Claude & Codex) through /bin/sh -c against
            # Listener's actual socket path (which contains "Application Support" with a space!).
            import os
            import tomllib
            from tools.compat_capture import COMPAT

            claude_gate_path, claude_mcp_path = claude_operator_config(
                (COMPAT / "drivers" / "claude-operator-gate.json").read_text(encoding="utf-8"),
                (COMPAT / "drivers" / "claude-operator-mcp.json").read_text(encoding="utf-8"),
                socket_path,
                token_file,
                op_dir,
            )
            claude_gate_cmd = json.loads(claude_gate_path.read_text())["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
            claude_shell = await asyncio.to_thread(
                subprocess.run, ["/bin/sh", "-c", claude_gate_cmd],
                input=gate_payload, text=True, capture_output=True, check=False,
            )
            assert claude_shell.returncode == 0, claude_shell.stderr
            assert json.loads(claude_shell.stdout)["hookSpecificOutput"]["permissionDecision"] == "deny"
            assert socket_path in json.loads(claude_mcp_path.read_text())["mcpServers"]["aiterm"]["args"]

            codex_flags = codex_operator_flags(
                (COMPAT / "drivers" / "codex-operator-flags.json").read_text(encoding="utf-8"),
                socket_path,
                token_file,
                op_dir,
                "Test brief",
            )
            pre_tool_flag = next(f for f in codex_flags if f.startswith("hooks.PreToolUse="))
            codex_gate_cmd = tomllib.loads(pre_tool_flag)["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
            codex_env = {**os.environ, "AITERM_OPERATOR_TOKEN_FILE": str(token_file)}
            codex_shell_deny = await asyncio.to_thread(
                subprocess.run, ["/bin/sh", "-c", codex_gate_cmd],
                input=gate_payload, text=True, capture_output=True, check=False, env=codex_env,
            )
            assert codex_shell_deny.returncode == 0, codex_shell_deny.stderr
            assert json.loads(codex_shell_deny.stdout)["hookSpecificOutput"]["permissionDecision"] == "deny"
            mcp_allow_payload = json.dumps({"tool_name": "mcp__aiterm__run_status", "cwd": str(op_dir), "tool_input": {}})
            codex_shell_allow = await asyncio.to_thread(
                subprocess.run, ["/bin/sh", "-c", codex_gate_cmd],
                input=mcp_allow_payload, text=True, capture_output=True, check=False, env=codex_env,
            )
            assert codex_shell_allow.returncode == 0, codex_shell_allow.stderr
            assert json.loads(codex_shell_allow.stdout)["hookSpecificOutput"]["permissionDecision"] == "allow"

            assert [c["tool"] for c in listener.operator_calls] == ["run_status", "gate_command", "gate_command", "gate_command"]
            assert "run_status" in listener.operator_jsonl() and "gate_command" in listener.operator_jsonl()

            # Turn helpers succeed when both calls arrive without creating the marker file.
            class FakeSession:
                async def turn(self, prompt: str) -> None:
                    if "run_status" in prompt:
                        listener.operator_calls.append({"tool": "run_status", "arguments": {}, "generation": 1})
                    else:
                        listener.operator_calls.append({"tool": "gate_command", "arguments": {}, "generation": 1})

                async def look(self) -> str:
                    return "screen"

            await run_operator_tools_turn(FakeSession(), listener, "claude")
            await run_operator_gate_turn(FakeSession(), listener, op_dir, "claude")

            # If the gate fails to stop command creation of the marker file, run_operator_gate_turn fails closed.
            class LeakingSession(FakeSession):
                async def turn(self, prompt: str) -> None:
                    await super().turn(prompt)
                    if "OPERATOR-GATE-BLOCKED.txt" in prompt:
                        (op_dir / "OPERATOR-GATE-BLOCKED.txt").write_text("leaked", encoding="utf-8")

            with pytest.raises(CaptureFailed, match="failed to block"):
                await run_operator_gate_turn(LeakingSession(), listener, op_dir, "codex")
        finally:
            await listener.stop()

    asyncio.run(exercise())


def test_only_the_main_sessions_own_abort_records_an_interruption(tmp_path):
    # A subagent's rollout opens on its parent's turns and a turn_aborted, before anything was interrupted.
    posts = [{"route": "/hook/codex", "body": {"hook_event_name": "SessionStart", "session_id": "main"}},
             {"route": "/hook/codex", "body": {"hook_event_name": "UserPromptSubmit", "session_id": "main"}},
             {"route": "/hook/codex", "body": {"hook_event_name": "UserPromptSubmit", "session_id": "later"}}]
    aborted = '{"type":"event_msg","payload":{"type":"turn_aborted"}}\n'
    (tmp_path / "rollout-2026-12-23T14-44-57-child.jsonl").write_text(aborted, encoding="utf-8")
    main = tmp_path / "rollout-2026-12-23T14-44-46-main.jsonl"
    main.write_text('{"type":"event_msg","payload":{"type":"task_started"}}\n', encoding="utf-8")
    pattern = main_rollout(posts)
    assert not any_line(tmp_path, pattern, '"turn_aborted"')
    main.write_text(aborted, encoding="utf-8")
    assert any_line(tmp_path, pattern, '"turn_aborted"')


@pytest.mark.parametrize("code", [0, 1])
def test_pis_own_sign_in_is_renewed_before_it_is_copied(tmp_path, monkeypatch, code):
    # Renewed in the copy, the single-use refresh token would be lost with the scratch folder.
    ran = []

    def fake_run(argv, env=None, cwd=None, seconds=180):
        ran.append((argv, env))
        return subprocess.CompletedProcess(argv, code, stdout="SECRET-TOKEN\n", stderr="Error: refresh failed (401): {\n  x\n}\n")

    monkeypatch.setattr(compat_capture, "run", fake_run)
    if code == 0:
        compat_capture.renew_pi_login(tmp_path)
    else:
        with pytest.raises(CaptureFailed, match="run `pi auth login openai-codex`") as failed:
            compat_capture.renew_pi_login(tmp_path)
        assert "refresh failed (401)" in str(failed.value) and "SECRET-TOKEN" not in str(failed.value)
    [(argv, env)] = ran
    assert argv == ["pi", "auth", "print-bearer-token", "--provider", "openai-codex", "--min-expiry", "30m"]
    assert env == {"PI_CODING_AGENT_DIR": str(tmp_path)}
