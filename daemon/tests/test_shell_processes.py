"""Which process each background shell runs as: the port it listens on, and whether a reviewer tab's shell still lives."""
import os
import subprocess
import sys

import pytest

from aitermd.models import PARENT_TAG, TAB_TAG, TASK_TAG, JobRun, RawSession, work_items
from aitermd.process_agents import read_process_start
from aitermd.sessions import SessionRegistry
from aitermd.shell_processes import PROBE_SECONDS, ShellProcess, ShellProcesses, read_listening, read_table
from aitermd.status import StatusEngine

AGENT = 100


def shell(pid, command, started=1000.0, parent=AGENT):
    quoted = command.replace("'", "'\"'\"'")
    return ShellProcess(pid, parent, started, f"/bin/zsh -c source /tmp/snapshot.sh && eval '{quoted}' < /dev/null && pwd -P")


class World:
    def __init__(self, *tabs):
        self.now = 5000.0
        self.table, self.ports, self.reads = [], {}, []
        self.registry = SessionRegistry()
        self.registry.apply_snapshot([RawSession("s1", "w1", 0, "claude", AGENT, "", "/w", {TASK_TAG: "t1"}), *tabs])
        self.status = StatusEngine(self.registry, clock=lambda: self.now)
        self.status.ensure_turn("s1")
        self.reader = ShellProcesses(self.registry, self.status, lambda: self.now,
                                     table=self.read_table, listening=self.read_ports)

    def read_table(self):
        self.reads.append("table")
        return self.table

    def read_ports(self, pids):
        self.reads.append("ports")
        return {pid: port for pid, port in self.ports.items() if pid in pids}

    def runs(self, *runs):
        self.status.apply_job_runs("s1", runs)

    def probe(self):
        self.now += PROBE_SECONDS
        plan = self.reader.plan(self.registry.all())
        return [] if plan is None else plan.apply(plan.read())

    def ports_shown(self):
        return [run.port for run in self.registry.get("s1").jobs]


def run(job, command, at=1001.0, **more):
    return JobRun(job, "shell", command, at, **more)


def test_a_shell_is_a_server_once_a_process_below_it_listens():
    world = World()
    world.runs(run("a", "npm run dev -- --name 'my app'"))
    world.table = [shell(200, "npm run dev -- --name 'my app'"), ShellProcess(201, 200, 1001.0, "node vite")]
    assert world.probe() == [] and world.ports_shown() == [None]
    world.ports = {201: 5173}
    assert world.probe() == ["s1"] and world.ports_shown() == [5173]
    # The transcript is read again each tick and knows no ports.
    world.runs(run("a", "npm run dev -- --name 'my app'", changes=(("stopped", 1100.0),)))
    assert world.ports_shown() == [5173]


def test_a_shell_claude_moved_to_the_background_later_started_before_its_run():
    world = World()
    world.runs(run("a", "make serve", at=1400.0))
    world.table, world.ports = [shell(200, "make serve", started=1000.0)], {200: 3000}
    world.probe()
    assert world.ports_shown() == [3000]


def test_the_same_command_twice_is_told_apart_by_its_start_or_not_at_all():
    world = World()
    world.runs(run("a", "make serve", at=1001.0), run("b", "make serve", at=1060.0))
    world.table = [shell(200, "make serve", started=1000.0), shell(300, "make serve", started=1059.0)]
    world.ports = {200: 3000, 300: 3001}
    world.probe()
    assert world.ports_shown() == [3000, 3001]
    world = World()
    world.runs(run("a", "make serve", at=1001.0), run("b", "make serve", at=1002.0))
    world.table = [shell(200, "make serve", started=1000.0), shell(300, "make serve", started=1001.0)]
    world.ports = {200: 3000, 300: 3001}
    world.probe()
    assert world.ports_shown() == [None, None]


def test_another_agents_shell_and_a_shell_started_after_the_run_are_not_it():
    world = World()
    world.runs(run("a", "make serve"))
    world.table = [shell(200, "make serve", parent=999), shell(300, "make serve", started=1100.0)]
    world.ports = {200: 3000, 300: 3001}
    world.probe()
    assert world.ports_shown() == [None]


def test_nothing_is_read_without_a_live_shell_or_more_often_than_needed():
    world = World()
    assert world.probe() == [] and world.reads == []
    world.runs(run("a", "make serve", changes=(("done", 1100.0),)), JobRun("c", "subagent", "Map", 1000.0))
    assert world.probe() == [] and world.reads == []
    world.runs(run("b", "make serve"))
    world.probe()
    assert world.reads == ["table"]  # no process matched, so there is no port to ask for
    world.now += PROBE_SECONDS / 2
    assert world.reader.plan(world.registry.all()) is None


def helper(parent, agent="codex", pid=400):
    return RawSession("h1", "w1", 1, agent, pid, "", "/w",
                      {TASK_TAG: "t1", TAB_TAG: "psg-review-1"} | ({PARENT_TAG: parent} if parent else {}))


def test_a_reviewer_tab_names_the_job_that_opened_it_and_outlives_it():
    world = World(helper("200@1000"))
    assert world.registry.get("h1").to_json()["parentJob"] is None
    world.runs(run("review", "node review.mjs"))
    world.table = [shell(200, "node review.mjs")]
    assert world.probe() == ["h1"]
    assert world.registry.get("h1").to_json()["parentJob"] == {"id": "review", "startedAt": 1001.0, "live": True}
    # The reviewer's CLI takes the tab over from its shell: another process, the same tab.
    world.registry.apply_snapshot([RawSession("s1", "w1", 0, "claude", AGENT, "", "/w", {TASK_TAG: "t1"}),
                                   helper("200@1000", pid=401)])
    assert world.registry.get("h1").parent_job.id == "review"
    world.table = []
    assert world.probe() == ["h1"]
    assert world.registry.get("h1").to_json()["parentJob"] == {"id": "review", "startedAt": 1001.0, "live": False}


@pytest.mark.parametrize("started, live", [(1000.0, True), (2000.0, False)])
def test_after_a_helper_restart_the_tab_still_says_whether_its_shell_lives(started, live):
    world = World(helper("200@1000"))
    world.table = [shell(200, "something this transcript never named", started=started)]
    world.probe()
    assert world.registry.get("h1").to_json()["parentJob"] == {"id": None, "startedAt": None, "live": live}


def test_a_tab_without_a_readable_parent_has_none():
    for tag in (None, "", "200", "x@y", "200@"):
        world = World(helper(tag))
        assert world.probe() == [] and world.registry.get("h1").parent_job is None


def test_a_work_item_carries_its_runs_port():
    world = World()
    world.registry.set_shown_shells("s1", ())
    world.runs(run("a", "make serve"))
    world.table, world.ports = [shell(200, "make serve")], {200: 3000}
    world.probe()
    from aitermd.models import BackgroundJob
    world.registry.set_shown_shells("s1", (BackgroundJob("shell", "make serve", task_id="a"),))
    assert work_items(world.registry.get("s1"))[0].to_json()["port"] == 3000


def test_the_real_table_and_ports_are_read_from_this_machine(monkeypatch):
    monkeypatch.setattr("aitermd.shell_processes.READ_TIMEOUT", 60.0)
    child = subprocess.Popen([sys.executable, "-c", "import socket,sys; s=socket.create_server(('127.0.0.1', 0)); "
                              "print(s.getsockname()[1], flush=True); sys.stdin.read()"],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        port = int(child.stdout.readline())
        [row] = [p for p in read_table() if p.pid == child.pid]
        assert row.parent == os.getpid() and "create_server" in row.command
        assert row.started == read_process_start(child.pid)
        assert read_listening({child.pid, os.getpid()}) == {child.pid: port}
    finally:
        child.stdin.close()
        child.wait(timeout=5)
