"""whats-new.sh end to end on a throwaway repository: the feed, and --check in both directions (#221)."""

import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "whats-new.sh"
pytestmark = pytest.mark.skipif(shutil.which("xcrun") is None, reason="the tool is built with Xcode's swiftc")


@pytest.fixture(scope="session")
def cache(tmp_path_factory):
    return tmp_path_factory.mktemp("cache")


class Repo:
    def __init__(self, root: Path, cache: Path):
        self.root, self.cache = root, cache
        self.stories = root / "docs" / "stories"
        self.stories.mkdir(parents=True)
        (root / ".beads").mkdir()
        (root / ".beads" / "metadata.json").write_text('{"dolt_database": "my_app"}')
        self.git("init", "-q", "-b", "main")
        self.story(12, "Find a recipe", issues="my-app-k3f9")
        self.commit("Start", "docs/stories/01-recipes.md")

    def git(self, *args):
        out = subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.com",
                              "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args],
                             capture_output=True, text=True, check=True)
        return out.stdout.strip()

    def story(self, number, summary, status="", issues="", file="01-recipes.md"):
        with (self.stories / file).open("a") as f:
            f.write(f"### User Story {number:03}:\n\n- **Summary:** {summary}\n- **Status:** {status}\n"
                    f"- **Issues:** {issues}\n\n")

    def commit(self, message, path=None):
        if path:
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open("a") as f:
                f.write("x\n")
            self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", message)
        return self.git("rev-parse", "HEAD")

    def reword_until(self, wanted):
        """Gives the last commit another message until its id is `wanted`; hashed here, as git would take minutes."""
        commit = subprocess.run(["git", "-C", str(self.root), "cat-file", "commit", "HEAD"],
                                capture_output=True, check=True).stdout
        for n in range(1_000_000):
            tried = commit + b"\nTry %d\n" % n
            sha = hashlib.sha1(b"commit %d\0" % len(tried) + tried).hexdigest()
            if wanted(sha):
                subprocess.run(["git", "-C", str(self.root), "hash-object", "-t", "commit", "-w", "--stdin"],
                               input=tried, capture_output=True, check=True)
                self.git("reset", "-q", "--soft", sha)
                return sha
        raise AssertionError("no such id in a million tries")

    def merge(self, branch):
        self.git("checkout", "-q", "main")
        self.git("merge", "-q", "--no-ff", "-m", f"Merge {branch}", branch)

    def run(self, *args):
        env = {k: v for k, v in os.environ.items() if k != "DERIVED_FILE_DIR"}
        return subprocess.run(["/bin/bash", str(SCRIPT), *args, "--repo", str(self.root), "--path", "app",
                               "--path", ":(exclude)app/Tests", "--tooling", "09-tooling.md"],
                              capture_output=True, text=True, env={**env, "TMPDIR": str(self.cache)}, timeout=300)

    def feed(self):
        out = self.root.parent / "feed.json"
        result = self.run(str(out))
        assert result.returncode == 0, result.stderr
        return [item["text"] for day in json.loads(out.read_text())["days"] for item in day["items"]]


@pytest.fixture
def repo(tmp_path, cache):
    made = Repo(tmp_path / "repo", cache)
    (made.stories / "09-tooling.md").write_text("### User Story 900:\n\n- **Summary:** The build is quick\n")
    made.commit("Tooling story", None)
    return made


def test_a_change_that_names_only_its_bead_is_listed(repo):
    repo.commit("Recipes: search as I type (my-app-k3f9)", "app/find.txt")
    repo.commit("Recipes: test data (my-app-k3f9)", "app/Tests/find.txt")
    assert repo.feed() == ["Recipes: search as I type"]


def test_the_feed_groups_a_merges_lines_even_when_the_merge_is_not_among_the_apps_commits(repo):
    repo.story(13, "Star a recipe")
    repo.commit("Story 13 written", None)
    repo.git("checkout", "-q", "-b", "me/story-99-index")
    repo.commit("Search as I type (story 012)", "app/search.swift")
    repo.commit("A star on each recipe (story 013)", "app/star.swift")
    repo.merge("me/story-99-index")
    merge = repo.git("rev-parse", "HEAD")
    repo.commit("Bigger type (story 012)", "app/type.swift")
    repo.feed()
    days = json.loads((repo.root.parent / "feed.json").read_text())["days"]
    items = [item for day in days for item in day["items"]]
    assert [(i["text"], i["changeText"]) for i in items] == [
        ("Bigger type", "Bigger type"),
        ("Search as I type", "Search as I type"),
        ("A star on each recipe", "Search as I type"),
    ]
    assert merge.startswith(items[1]["change"]) and items[1]["change"] == items[2]["change"]


def test_the_lines_written_for_a_roll_out_are_in_the_feed_and_a_bad_file_is_named(repo):
    today = datetime.date.today().isoformat()
    notes = repo.root / "docs" / "whats-new"
    notes.mkdir()
    (notes / f"{today}.md").write_text("- Find a recipe by what is in it.\n- Star the ones I like.\n")
    (notes / "soon.md").write_text("- Later.\n")
    out = repo.root.parent / "feed.json"
    result = repo.run(str(out))
    assert result.returncode == 0 and "soon.md is not shown" in result.stderr
    days = json.loads(out.read_text())["days"]
    assert [(d["day"], d["notes"]) for d in days] == [
        (today, [{"id": today, "lines": ["Find a recipe by what is in it", "Star the ones I like"]}])]


def test_check_warns_and_passes_when_a_change_of_several_parts_has_no_words_of_its_own(repo):
    repo.story(13, "Star a recipe")
    base = repo.commit("Story 13 written", None)
    repo.commit("Search as I type (story 012)", "app/search.swift")
    alone = repo.run("--check", f"{base}..HEAD")
    assert alone.returncode == 0 and "warn" not in alone.stdout and "Fixes" in alone.stdout
    repo.commit("Story 013: a star on each recipe", "app/star.swift")
    several = repo.run("--check", f"{base}..HEAD")
    assert several.returncode == 0
    assert "warn" in several.stdout and "2 parts" in several.stdout and "“Search as I type”" in several.stdout
    repo.commit("Bigger stars (story 013)\n\nWhats-New: Find and star recipes as I type", "app/star.swift")
    said = repo.run("--check", f"{base}..HEAD")
    assert said.returncode == 0 and "warn" not in said.stdout


def test_the_storys_own_commit_list_finds_a_change_that_names_nothing(repo):
    sha = repo.commit("An index", "app/find.txt")
    repo.story(13, "Results show while I type", status=f"implemented in {sha[:8]}")
    repo.commit("Story 013 Status names it", "docs/stories/01-recipes.md")
    assert repo.feed() == ["Results show while I type"]


def test_a_commit_id_made_only_of_digits_or_letters_is_found(repo):
    """BugKit's own history has such ids (8217550); about 1 in 43 ids of eight characters has no letter."""
    for number, kind in [(13, str.isdigit), (14, str.isalpha)]:
        base = repo.git("rev-parse", "HEAD")
        repo.commit("An index", f"app/{number}.txt")
        sha = repo.reword_until(lambda sha: kind(sha[:8]))
        repo.story(number, f"Results show while I type {number}", status=f"implemented in {sha[:8]}")
        repo.commit("Status", "docs/stories/01-recipes.md")
        assert f"Results show while I type {number}" in repo.feed(), sha
        checked = repo.run("--check", f"{base}..HEAD")
        assert checked.returncode == 0 and f"Results show while I type {number}" in checked.stdout, sha


def test_an_older_digit_id_keeps_a_later_fix_in_its_own_words(repo, monkeypatch):
    with monkeypatch.context() as old:
        old.setenv("GIT_COMMITTER_DATE", "2020-01-01T12:00:00Z")
        repo.commit("An index", "app/find.txt")
        built = repo.reword_until(lambda sha: sha[:8].isdigit())
    repo.commit("Keep the cursor in place", "app/find.txt")
    fixed = repo.reword_until(lambda sha: not (sha[:8].isdigit() or sha[:8].isalpha()))
    repo.story(13, "Results show while I type", status=f"built in {built[:8]}, fixed in {fixed[:8]}")
    repo.commit("Status", "docs/stories/01-recipes.md")

    assert repo.feed() == ["Keep the cursor in place"]
    for options in [[], ["--each-merge"]]:
        checked = repo.run("--check", f"{built}..{fixed}", *options)
        assert checked.returncode == 0, checked.stdout
        assert "       Keep the cursor in place\n" in checked.stdout
        assert "Results show while I type" not in checked.stdout


def test_check_fails_for_a_change_whats_new_would_not_mention(repo):
    repo.git("checkout", "-q", "-b", "side")
    repo.commit("Recipes: a bigger picture (my-app-zzzz)", "app/picture.txt")
    result = repo.run("--check", "main..HEAD")
    assert result.returncode == 1
    assert "a bigger picture" in result.stdout and "Whats-New: none" in result.stdout
    repo.commit("Say so\n\nWhats-New: none")
    assert repo.run("--check", "main..HEAD").returncode == 0


@pytest.mark.parametrize("message,path", [
    ("Recipes: search as I type (my-app-k3f9)", "app/find.txt"),
    ("Recipes: more test data", "app/Tests/find.txt"),
    ("How to search", "docs/search.md"),
    ("Quicker builds (story 900)", "app/build.txt"),
    ("test: the index", "app/find.txt"),
])
def test_check_passes_for_a_line_and_for_what_needs_none(repo, message, path):
    repo.git("checkout", "-q", "-b", "side")
    repo.commit(message, path)
    result = repo.run("--check", "main..HEAD")
    assert result.returncode == 0, result.stdout


def test_check_each_merge_names_the_one_without_a_line(repo):
    start = repo.git("rev-parse", "HEAD")
    for branch, message in [("good", "Search as I type (my-app-k3f9)"), ("bad", "A bigger picture")]:
        repo.git("checkout", "-q", "-b", branch, "main")
        repo.commit(message, f"app/{branch}.txt")
        repo.merge(branch)
    repo.commit("Straight on main (story 012)", "app/direct.txt")
    assert repo.run("--check", f"{start}..main").returncode == 0, "as one change, a line speaks for it"
    result = repo.run("--check", f"{start}..main", "--each-merge")
    assert result.returncode == 1
    fails = [line for line in result.stdout.splitlines() if line.startswith("FAIL")]
    assert len(fails) == 1 and "Merge bad" in fails[0]
    assert result.stdout.count("\nok ") + result.stdout.startswith("ok ") == 2


def test_check_each_merge_judges_mains_changes_one_by_one_when_main_was_merged_in(repo):
    repo.story(13, "Star a recipe")
    start = repo.commit("Story 13 written", None)
    repo.git("checkout", "-q", "-b", "side")
    repo.commit("Bigger type (story 012)", "app/type.txt")
    repo.git("checkout", "-q", "main")
    repo.commit("Story 013: a star on each recipe", "app/star.txt")
    repo.commit("A bigger picture", "app/picture.txt")
    repo.git("checkout", "-q", "side")
    repo.git("merge", "-q", "--no-ff", "-m", "Merge branch 'main' into side", "main")
    result = repo.run("--check", f"{start}..side", "--each-merge")
    assert result.returncode == 1
    heads = [line.split(" ", 2) for line in result.stdout.splitlines() if line.startswith(("ok ", "FAIL "))]
    said = sorted((line.split()[0], " ".join(line.split()[2:]).split(":")[0]) for line in map(" ".join, heads))
    assert said == [("FAIL", "A bigger picture"), ("ok", "Bigger type (story 012)"), ("ok", "Story 013")]


def test_check_each_merge_names_the_words_of_the_story_the_merge_names(repo):
    repo.story(13, "Star a recipe")
    start = repo.commit("Story 13 written", None)
    repo.git("checkout", "-q", "-b", "side")
    repo.commit("Story 012: search", "app/search.txt")
    repo.commit("Story 013: stars", "app/star.txt")
    repo.git("checkout", "-q", "main")
    repo.git("merge", "-q", "--no-ff", "-m", "Merge side", "-m", "Stars (story 013)", "side")
    result = repo.run("--check", f"{start}..main", "--each-merge")
    assert result.returncode == 0 and "Their row will read “Star a recipe”" in result.stdout
    repo.feed()
    days = json.loads((repo.root.parent / "feed.json").read_text())["days"]
    assert {item["changeText"] for day in days for item in day["items"]} == {"Star a recipe"}


def test_without_history_the_build_gets_an_empty_feed_and_the_check_cannot_tell(tmp_path, cache):
    bare = tmp_path / "exported"
    (bare / "docs" / "stories").mkdir(parents=True)
    env = {**os.environ, "TMPDIR": str(cache), "GIT_CEILING_DIRECTORIES": str(tmp_path)}
    env.pop("DERIVED_FILE_DIR", None)
    out = tmp_path / "feed.json"
    build = subprocess.run(["/bin/bash", str(SCRIPT), str(out), "--repo", str(bare)], capture_output=True, text=True,
                           env=env, timeout=300)
    assert build.returncode == 0 and json.loads(out.read_text())["days"] == []
    check = subprocess.run(["/bin/bash", str(SCRIPT), "--check", "main..HEAD", "--repo", str(bare)],
                           capture_output=True, text=True, env=env, timeout=300)
    assert check.returncode == 3 and "not checked" in check.stderr


def test_an_unknown_commit_cannot_be_checked(repo):
    assert repo.run("--check", "nowhere..HEAD").returncode == 3
    assert repo.run("--check", "main").returncode == 2


def test_a_commit_message_that_is_not_utf8_is_still_checked(repo):
    repo.git("checkout", "-q", "-b", "side")
    (repo.root / "app").mkdir()
    (repo.root / "app" / "picture.txt").write_text("x")
    repo.git("add", "-A")
    message = repo.root.parent / "message"
    message.write_bytes(b"A bigger picture\n\nCaf\xe9\n")
    repo.git("commit", "-q", "-F", str(message))
    result = repo.run("--check", "main..HEAD")
    assert result.returncode == 1 and "A bigger picture" in result.stdout


def test_a_message_that_breaks_the_log_apart_cannot_be_checked(repo):
    repo.git("checkout", "-q", "-b", "side")
    for separator in "\x1c\x1d\x1e":
        repo.commit(f"A bigger picture\n\nodd{separator}words", "app/picture.txt")
        result = repo.run("--check", "HEAD~1..HEAD")
        assert result.returncode == 3 and "not checked" in result.stderr, repr(separator)


def test_without_its_stories_the_check_cannot_tell(repo):
    repo.git("checkout", "-q", "-b", "side")
    repo.commit("A bigger picture", "app/picture.txt")
    result = repo.run("--check", "main..HEAD", "--stories", str(repo.root / "nowhere"))
    assert result.returncode == 3 and "not checked" in result.stderr


def test_each_merge_says_so_when_a_commit_has_no_parent_to_compare_with(repo):
    repo.git("checkout", "-q", "--orphan", "other")
    repo.commit("Another start", "app/other.txt")
    result = repo.run("--check", "main..other", "--each-merge")
    assert result.returncode == 3 and "not checked" in result.stderr
