import re
import subprocess
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
counts = {"pass": 0, "fail": 0}


def dig(obj, *keys):
    for key in keys:
        if not isinstance(obj, dict):
            return None
        obj = obj.get(key)
    return obj


def check(name, ok):
    counts["pass" if ok else "fail"] += 1
    print(f"{'PASS' if ok else 'FAIL'} {name}")


def main():
    result = subprocess.run(
        ["kubectl", "kustomize", str(ROOT / "kustom-ci-runner/listener-refresh")],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        sys.exit(f"kubectl kustomize failed: {result.stderr}")
    docs = [d for d in yaml.safe_load_all(result.stdout) if d is not None]

    check("everything lands in arc-systems", all(dig(d, "metadata", "namespace") == "arc-systems" for d in docs))
    check("no cluster-wide RBAC", not any(d.get("kind") in ("ClusterRole", "ClusterRoleBinding") for d in docs))

    roles = [d for d in docs if d.get("kind") == "Role"]
    rules = [r for role in roles for r in (role.get("rules") or [])]
    check("one Role", len(roles) == 1)
    check(
        "the Role touches only autoscalinglisteners",
        all(r.get("apiGroups") == ["actions.github.com"] and r.get("resources") == ["autoscalinglisteners"] for r in rules),
    )
    check("the Role can only get, list and patch", all(not (set(r["verbs"]) - {"get", "list", "patch"}) for r in rules))
    check("the Role cannot read secrets", not any(set(r["resources"]) & {"secrets", "*"} for r in rules))

    job = next((d for d in docs if d.get("kind") == "CronJob"), None)
    pod = dig(job, "spec", "jobTemplate", "spec", "template", "spec") if job else None
    check(
        "the CronJob runs every 5 minutes without overlapping",
        bool(job) and dig(job, "spec", "schedule") == "*/5 * * * *" and dig(job, "spec", "concurrencyPolicy") == "Forbid",
    )
    deadline = dig(job, "spec", "jobTemplate", "spec", "activeDeadlineSeconds") if job else None
    check("each run has a deadline", bool(job) and int(deadline or 0) > 0)
    check("the pod uses the listener-refresh account", bool(pod) and pod.get("serviceAccountName") == "listener-refresh")
    images = [c.get("image") for c in (pod["containers"] if pod else [])]
    check("the image is pinned to a version", bool(images) and all(re.search(r":\d+\.\d+\.\d+\Z", i) for i in images))
    check("the pod runs as non-root", bool(pod) and dig(pod, "securityContext", "runAsNonRoot") is True)

    print(f"passed={counts['pass']} failed={counts['fail']}")
    return 0 if counts["fail"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
