import glob
import json
import re
import sys

import yaml

ALLOWED_KINDS = ["Application", "AppProject"]


def dig(obj, *keys):
    for key in keys:
        if not isinstance(obj, dict):
            return None
        obj = obj.get(key)
    return obj


def inspect(value):
    return "nil" if value is None else json.dumps(value)


def present(value):
    return value is not None and value is not False


def main():
    problems = []
    files = sorted(glob.glob("**/apps/*.yaml", recursive=True) + glob.glob("**/apps/*.yml", recursive=True))
    for file in files:
        with open(file) as handle:
            docs = [d for d in yaml.safe_load_all(handle) if d is not None]
        if len(docs) != 1:
            problems.append(f"{file}: holds {len(docs)} documents, expected exactly 1")
            continue
        doc = docs[0]
        kind = doc.get("kind")
        meta = doc.get("metadata") or {}
        if kind not in ALLOWED_KINDS:
            problems.append(f"{file}: kind {inspect(kind)} is not one of {', '.join(ALLOWED_KINDS)}")
        if not re.fullmatch(r"kustom-[^/]+/apps/[^/]+", file):
            problems.append(f"{file}: must live in a kustom-*/apps/ folder")
        if meta.get("namespace") != "argocd":
            problems.append(f"{file}: metadata.namespace must be argocd")
        if kind == "AppProject" and not file.startswith("kustom-argocd/apps/"):
            problems.append(f"{file}: AppProjects belong in kustom-argocd/apps/")
        if kind == "Application" and dig(doc, "spec", "project") == "apps-root" and meta.get("name") != "root":
            problems.append(f"{file}: only the root app may use project apps-root")
        if kind != "Application":
            continue

        if any(f.startswith("resources-finalizer.argocd.argoproj.io") for f in (meta.get("finalizers") or [])):
            problems.append(f"{file}: must not set the resources finalizer, or the root app pruning it would delete its workloads")
        sync = dig(doc, "spec", "syncPolicy") or {}
        if meta.get("name") == "argocd":
            if "automated" in sync:
                problems.append(f"{file}: the argocd app must stay manual (no syncPolicy.automated)")
        elif "automated" in sync:
            retry_policy = sync.get("retry") or {}
            limit = retry_policy.get("limit")
            if not (isinstance(limit, int) and not isinstance(limit, bool) and limit < 0):
                problems.append(f"{file}: automated apps must retry forever (syncPolicy.retry.limit: -1)")
            if not present(dig(retry_policy, "backoff", "maxDuration")):
                problems.append(f"{file}: automated apps must set syncPolicy.retry.backoff.maxDuration")

    print(f"checked {len(files)} files")
    if not problems:
        print("ok")
        return 0
    print("\n".join(problems))
    return 1


if __name__ == "__main__":
    sys.exit(main())
