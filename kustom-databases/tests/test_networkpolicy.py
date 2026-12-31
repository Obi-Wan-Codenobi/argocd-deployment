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


def render(path):
    result = subprocess.run(["kubectl", "kustomize", str(ROOT / path)], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"kubectl kustomize {path} failed: {result.stderr}")
    return [d for d in yaml.safe_load_all(result.stdout) if d is not None]


def main():
    db = render("kustom-databases/server")
    policies = [d for d in db if d.get("kind") == "NetworkPolicy"]
    deny = next((p for p in policies if dig(p, "metadata", "name") == "default-deny-ingress"), None)
    check(
        "databases has a default deny ingress policy",
        bool(deny)
        and dig(deny, "spec", "podSelector") == {}
        and dig(deny, "spec", "policyTypes") == ["Ingress"]
        and dig(deny, "spec", "ingress") is None,
    )

    allow = next((p for p in policies if dig(p, "metadata", "name") == "postgres-allow-clients"), None)
    rules = dig(allow, "spec", "ingress") if allow else []
    check("postgres has exactly one ingress rule", len(rules) == 1)
    rule = rules[0] if rules else {}
    check("that rule opens only TCP 5432", rule.get("ports") == [{"protocol": "TCP", "port": 5432}])

    expected_peers = [
        {
            "namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "prod"}},
            "podSelector": {"matchLabels": {"app": "portfolio-website"}},
        },
        {
            "namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "trading-back-testing"}},
            "podSelector": {"matchLabels": {"postgres-client": "trading-back-testing"}},
        },
        {"podSelector": {"matchExpressions": [{"key": "app", "operator": "In", "values": ["postgres-setup", "postgres-backup"]}]}},
    ]
    check(
        "only portfolio pods, labelled trading-back-testing pods and the setup and backup jobs may connect",
        rule.get("from") == expected_peers,
    )
    check("no other policy in databases allows ingress", not [p for p in policies if p is not deny and p is not allow])

    sts = next((d for d in db if d.get("kind") == "StatefulSet" and dig(d, "metadata", "name") == "postgres"), None)
    check("the policy selects the postgres pods", bool(sts) and dig(sts, "spec", "template", "metadata", "labels", "app") == "postgres")
    with open(ROOT / "kustom-databases/server/kustomization.yaml") as handle:
        backups_on = "backup.yaml" in yaml.safe_load(handle)["resources"]
    if not backups_on:
        print("SKIP postgres-backup label check: backup.yaml is commented out")
    for label in ["postgres-setup", "postgres-backup"] if backups_on else ["postgres-setup"]:
        pod_labels = [
            labels
            for d in db
            for labels in (
                dig(d, "spec", "template", "metadata", "labels"),
                dig(d, "spec", "jobTemplate", "spec", "template", "metadata", "labels"),
            )
            if labels
        ]
        check(f"a {label} job carries the label the policy allows", any(l.get("app") == label for l in pod_labels))

    images = []
    for d in db:
        spec = dig(d, "spec", "template", "spec") or dig(d, "spec", "jobTemplate", "spec", "template", "spec") or {}
        images.extend(c.get("image") for c in (spec.get("containers") or []))
    check(
        "every postgres image is pinned to a patch version",
        bool(images) and all(re.fullmatch(r"postgres:\d+\.\d+-alpine\d+\.\d+", i) for i in images),
    )

    prod = render("kustom-portfolio-website/overlays/prod")
    web = next((d for d in prod if d.get("kind") == "Deployment" and dig(d, "metadata", "name") == "portfolio-website"), None)
    check("the portfolio pods carry app=portfolio-website", bool(web) and dig(web, "spec", "template", "metadata", "labels", "app") == "portfolio-website")
    check("the old portfolio-db is gone from prod", not any(dig(d, "metadata", "name") == "portfolio-db" for d in prod))

    trading = render("kustom-trading-back-testing/config")
    trading_policy = next((d for d in trading if d.get("kind") == "NetworkPolicy"), None)
    prod_policy = next(d for d in prod if d.get("kind") == "NetworkPolicy")
    same_namespace_and_tunnel = [
        {
            "from": [
                {"podSelector": {}},
                {
                    "namespaceSelector": {
                        "matchExpressions": [
                            {"key": "kubernetes.io/metadata.name", "operator": "In", "values": ["cloudflare-tunnel"]}
                        ]
                    }
                },
            ]
        }
    ]
    check(
        "prod allows ingress only from itself and the tunnel",
        dig(prod_policy, "spec", "ingress") == same_namespace_and_tunnel,
    )
    check(
        "trading-back-testing allows ingress only from itself and the tunnel",
        bool(trading_policy) and dig(trading_policy, "spec", "ingress") == same_namespace_and_tunnel,
    )

    print()
    print(f"passed={counts['pass']} failed={counts['fail']}")
    return 0 if counts["fail"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
