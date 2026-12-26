#!/usr/bin/env python3
"""Plays GitHub's program `gh` for the tests. It uses no network.

What it knows stands in $FIXTURE_GITHUB/<repository>.json, beside the bare
repository that plays GitHub: a test writes checks and comments there. A pull
request's last commit is the one of its branch in that repository, and merging
moves the branch it goes into. Every call is noted in "calls". Two calls at once
wait for each other, as the test does when it writes there.
"""
import fcntl, json, os, subprocess, sys

place, arguments = os.environ["FIXTURE_GITHUB"], sys.argv[1:]


def value(name, default=None):
    return arguments[arguments.index(name) + 1] if name in arguments else default


def fail(words, code=1):
    print(words, file=sys.stderr)
    sys.exit(code)


def git(*words, ok=True):
    run = subprocess.run(["/usr/bin/git", "-c", "user.name=GitHub", "-c", "user.email=github@example.invalid", *words], cwd=repository, capture_output=True, text=True,
                         env={"PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"})
    if ok and run.returncode:
        fail(run.stderr)
    return run


repo = value("-R") or next((part.split("?")[0] for part in arguments if part.count("/") == 1 and not part.startswith("-")), "example/atlas")
if arguments[0] == "api":
    repo = "/".join(arguments[1].split("/")[1:3])
name = repo.split("/")[1]
repository, store = f"{place}/{name}.git", f"{place}/{name}.json"
turn = open(store + ".lock", "w")
fcntl.flock(turn, fcntl.LOCK_EX)
state = json.load(open(store)) if os.path.exists(store) else {}
pulls = state.setdefault("pulls", {})
state.setdefault("calls", []).append(arguments)


def keep():
    with open(store + ".new", "w") as file:
        json.dump(state, file)
    os.replace(store + ".new", store)


if state.get("signedOut") and arguments[0] != "auth":
    fail("To get started with GitHub CLI, please run:  gh auth login", 4)
command = arguments[:2]
if command == ["auth", "status"]:
    sys.exit(1 if state.get("signedOut") else 0)
if state.get("offline"):
    fail("error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com")


def tip(branch):
    return git("rev-parse", "--verify", "--quiet", f"refs/heads/{branch}", ok=False).stdout.strip()


def find():
    pull = pulls.get(arguments[2])
    return pull if pull else fail(f"GraphQL: Could not resolve to a PullRequest with the number of {arguments[2]}.")


def merges(pull):
    base = tip(pull["base"])
    return git("merge-tree", "--write-tree", base, tip(pull["head"]), ok=False)


def checks(pull):
    last = pull.get("mergedTip") or tip(pull["head"])
    return [check for check in pull.get("checks", []) if check.get("tip", last) == last]


def merging(pull):
    """How GitHub calls it. Without a rule, a check that runs or has failed holds nothing back."""
    if pull["state"] == "OPEN" and merges(pull).returncode:
        return "DIRTY"
    if pull.get("merging"):
        return pull["merging"]
    return "CLEAN" if all(check.get("conclusion", check.get("state")) in ("SUCCESS", "NEUTRAL", "SKIPPED") for check in checks(pull)) else "UNSTABLE"


if command == ["pr", "list"]:
    print(json.dumps([{"number": int(number), "isCrossRepository": pull.get("fork", False)} for number, pull in pulls.items()
                      if pull["head"] == value("--head") and pull["state"] == "OPEN"][:int(value("--limit", "30"))]))
elif command == ["pr", "create"]:
    head, base = value("--head"), value("--base")
    if not tip(head):
        fail(f"pull request create failed: GraphQL: Head sha can't be blank, Base sha can't be blank, No commits between {base} and {head}, Head ref must be a branch (createPullRequest)")
    number = str(len(pulls) + 1)
    pulls[number] = {"title": value("--title"), "body": sys.stdin.read().rstrip("\n"), "head": head, "base": base, "state": "OPEN", "draft": "--draft" in arguments}
    keep()
    print(f"https://github.com/{repo}/pull/{number}")
elif command == ["pr", "view"]:
    pull = find()
    last = pull.get("mergedTip") or tip(pull["head"])
    print(json.dumps({
        "number": int(arguments[2]), "title": pull["title"], "state": pull["state"], "isDraft": pull.get("draft", False), "baseRefName": pull["base"], "headRefName": pull["head"],
        "headRefOid": last, "statusCheckRollup": checks(pull), "reviewDecision": pull.get("review", ""),
        "mergeable": "CONFLICTING" if merging(pull) == "DIRTY" else "MERGEABLE", "mergeStateStatus": merging(pull),
        "autoMergeRequest": {"mergeMethod": "MERGE"} if pull.get("auto") else None, "mergedAt": pull.get("mergedAt"),
        "comments": pull.get("comments", []), "reviews": pull.get("reviews", [])}))
elif arguments[0] == "api":
    print(json.dumps(pulls.get(arguments[1].split("/")[4], {}).get("lines", [])))
elif command == ["run", "view"]:
    print(state.get("logs", {}).get(value("--job"), ""))
elif command == ["repo", "view"]:
    print(json.dumps({"mergeCommitAllowed": True, "squashMergeAllowed": True, "rebaseMergeAllowed": True, "viewerDefaultMergeMethod": "MERGE"} | state.get("methods", {})))
elif command == ["pr", "ready"]:
    find()["draft"] = False
elif command == ["pr", "merge"]:
    pull = find()
    if "--disable-auto" in arguments:
        pull["auto"] = False
    elif value("--match-head-commit") != tip(pull["head"]):
        fail("GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)")
    elif "--auto" in arguments and merging(pull) not in ("CLEAN", "HAS_HOOKS", "UNSTABLE"):
        # Where no rule stands in the way, the real one merges at once, as below.
        pull["auto"] = True
    else:
        base, head, tree = tip(pull["base"]), tip(pull["head"]), merges(pull)
        if tree.returncode:
            fail(f"X Pull request {repo}#{arguments[2]} is not mergeable: the merge commit cannot be cleanly created.")
        parents = ["-p", base] + ([] if "--squash" in arguments else ["-p", head])
        commit = git("commit-tree", tree.stdout.split()[0], *parents, "-m", f"Merge pull request #{arguments[2]}").stdout.strip()
        git("update-ref", f"refs/heads/{pull['base']}", commit)
        pull |= {"state": "MERGED", "mergedTip": head, "mergedAt": "2030-01-02T03:04:05Z"}
else:
    fail(f'unknown command "{" ".join(command)}" for "gh"')
keep()
