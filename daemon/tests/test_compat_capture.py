"""The compatibility capture's pure parts (tools/compat_capture.py): what it fills in, what it scrubs
and refuses to write, and the verified list it keeps. The capture itself runs only by hand."""
import base64
import json
from pathlib import Path

import pytest

from tools.compat_capture import (Leak, account_values, chosen_agents, claude_settings, codex_config, delivery_problems, fill, leaks,
                                  merged_verified, pi_settings, private_terms, scrub, secrets, version_line, without_account, write_capture)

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
