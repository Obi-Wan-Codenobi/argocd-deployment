import re
import subprocess
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
APP = "trading-back-testing"
REGISTRY = f"ghcr.io/obi-wan-codenobi/{APP}/"
PLACEHOLDER = "replace-with-commit-sha"
DB_CLIENTS = {f"{APP}-api", f"{APP}-worker"}
PRIVATE_RANGES = {"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10"}
SANDBOX_CAPS = {
    "SYS_ADMIN", "SYS_CHROOT", "SYS_PTRACE", "SETUID", "SETGID", "SETPCAP", "SETFCAP",
    "CHOWN", "DAC_OVERRIDE", "DAC_READ_SEARCH", "FOWNER", "FSETID",
}  # fmt: skip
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


def selects(policy, labels):
    selector = dig(policy, "spec", "podSelector") or {}
    for key, value in (selector.get("matchLabels") or {}).items():
        if labels.get(key) != value:
            return False
    for expr in selector.get("matchExpressions") or []:
        if expr["operator"] != "In" or labels.get(expr["key"]) not in expr["values"]:
            return False
    return True


def egress_rules(docs, labels):
    policies = [d for d in docs if d["kind"] == "NetworkPolicy" and "Egress" in d["spec"]["policyTypes"] and selects(d, labels)]
    return policies, [r for p in policies for r in (p["spec"].get("egress") or [])]


def destination(rule):
    ports = tuple((p["protocol"], p["port"]) for p in rule.get("ports") or [])
    peers = []
    for peer in rule.get("to") or []:
        if "ipBlock" in peer:
            block = peer["ipBlock"]
            peers.append("internet" if block["cidr"] == "0.0.0.0/0" and set(block.get("except") or []) == PRIVATE_RANGES else "bad ipBlock")
        else:
            peers.append((dig(peer, "namespaceSelector", "matchLabels", "kubernetes.io/metadata.name"), str(dig(peer, "podSelector", "matchLabels"))))
    return tuple(peers), ports


DNS = ((("kube-system", "{'k8s-app': 'kube-dns'}"),), (("UDP", 53), ("TCP", 53)))
POSTGRES = ((("databases", "{'app': 'postgres'}"),), (("TCP", 5432),))
HTTPS = (("internet",), (("TCP", 443),))
EXPECTED_EGRESS = {
    f"{APP}-api": {DNS, POSTGRES, HTTPS},
    f"{APP}-worker": {DNS, POSTGRES, HTTPS},
    f"{APP}-web": set(),
    f"{APP}-sandbox": set(),
}


def main():
    ready = "--ready" in sys.argv[1:]
    config = render("kustom-trading-back-testing/config")
    evaluation = render("kustom-trading-back-testing/evaluation")
    evaluation_on = any(dig(d, "metadata", "name") == f"{APP}-sandbox" for d in config)
    docs = config if evaluation_on else config + evaluation

    workloads = {d["metadata"]["name"]: d for d in docs if d["kind"] == "Deployment"}
    check("exactly the expected workloads exist", set(workloads) == set(EXPECTED_EGRESS))
    check(
        "nothing runs outside a Deployment and there are no sync hooks or roles",
        not [d for d in docs if d["kind"] in ("Job", "CronJob", "Pod", "DaemonSet", "StatefulSet", "Role", "RoleBinding", "ClusterRole", "ClusterRoleBinding", "Ingress")]
        and not [d for d in docs if "argocd.argoproj.io/hook" in (dig(d, "metadata", "annotations") or {})],
    )

    for name, d in workloads.items():
        template = d["spec"]["template"]
        labels, pod = template["metadata"]["labels"], template["spec"]
        containers = pod["containers"] + (pod.get("initContainers") or [])
        check(f"{name}: database label only if it uses the database", (labels.get("postgres-client") == APP) == (name in DB_CLIENTS))
        check(f"{name}: no service account token", pod.get("automountServiceAccountToken") is False and "serviceAccountName" not in pod)
        check(f"{name}: pulls with the registry secret", pod.get("imagePullSecrets") == [{"name": "ghcr-pull"}])
        check(
            f"{name}: no host access",
            not any(pod.get(k) for k in ("hostNetwork", "hostPID", "hostIPC"))
            and all(set(v) & {"emptyDir", "persistentVolumeClaim"} for v in pod.get("volumes") or []),
        )
        check(
            f"{name}: every container is locked down",
            all(
                not dig(c, "securityContext", "privileged")
                and dig(c, "securityContext", "allowPrivilegeEscalation") is False
                and dig(c, "securityContext", "readOnlyRootFilesystem") is True
                and dig(c, "securityContext", "capabilities", "drop") == ["ALL"]
                for c in containers
            ),
        )
        check(
            f"{name}: requests and a memory limit everywhere",
            all(dig(c, "resources", "requests", "cpu") and dig(c, "resources", "requests", "memory") and dig(c, "resources", "limits", "memory") for c in containers),
        )
        check(f"{name}: has a readiness probe", all("readinessProbe" in c for c in pod["containers"]))
        uses_secret = any(c.get("envFrom") or any(dig(e, "valueFrom", "secretKeyRef") for e in c.get("env") or []) for c in containers)
        reloads = dig(d, "metadata", "annotations", "reloader.stakater.com/auto") == "true"
        check(f"{name}: restarts on a secret change if it reads one", uses_secret == reloads)

        added = {cap for c in containers for cap in dig(c, "securityContext", "capabilities", "add") or []}
        if name == f"{APP}-sandbox":
            check(f"{name}: has its own user namespace", pod.get("hostUsers") is False)
            check(f"{name}: only the known capabilities", added == SANDBOX_CAPS)
            check(f"{name}: reads no secret", not uses_secret)
        else:
            check(f"{name}: non-root, default seccomp, no capabilities", dig(pod, "securityContext", "runAsNonRoot") is True and dig(pod, "securityContext", "seccompProfile", "type") == "RuntimeDefault" and not added)

        policies, rules = egress_rules(docs, labels)
        check(f"{name}: egress is exactly what it needs", bool(policies) and {destination(r) for r in rules} == EXPECTED_EGRESS[name] and len(rules) == len(EXPECTED_EGRESS[name]))

        for c in containers:
            image, _, tag = c["image"].rpartition(":")
            check(f"{name}/{c['name']}: image is ours and pinned to a commit", image.startswith(REGISTRY) and (tag == PLACEHOLDER or bool(re.fullmatch(r"[0-9a-f]{40}", tag))))

    for name in DB_CLIENTS:
        first = (workloads[name]["spec"]["template"]["spec"].get("initContainers") or [{}])[0]
        check(f"{name}: migrates before it starts", first.get("command") == ["/app/migrate", "up"])

    env = lambda name: {e["name"]: e.get("value") for e in workloads[name]["spec"]["template"]["spec"]["containers"][0].get("env") or []}  # noqa: E731
    api = env(f"{APP}-api")
    check("the api trusts the proxy and sets secure cookies", api.get("TRUST_PROXY") == "true" and api.get("SECURE_COOKIE") == "true")
    check("one evaluation at a time on both sides", env(f"{APP}-worker").get("WORKER_CONCURRENCY") == env(f"{APP}-sandbox").get("SANDBOXD_MAX_CONCURRENT") == "1")
    check("only the sandbox can write the socket volume", all(m.get("readOnly") is True for m in workloads[f"{APP}-worker"]["spec"]["template"]["spec"]["containers"][0]["volumeMounts"] if m["name"] == "sandboxd-socket"))

    probe = dig(workloads[f"{APP}-worker"]["spec"]["template"]["spec"]["containers"][0], "readinessProbe", "exec", "command")
    check("the worker is ready only while the sandbox answers", probe == ["/app/worker", "check"])

    pull = next((d for d in docs if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "ghcr-pull"), None)
    check("the registry token comes from the vault", dig(pull, "spec", "target", "template", "type") == "kubernetes.io/dockerconfigjson")
    check("no Secret is committed", not [d for d in docs if d["kind"] == "Secret"])

    with open(ROOT / "kustom-infrastructure/cloudflare-tunnel/base/config.yaml") as handle:
        routes = [r for r in yaml.safe_load(handle)["ingress"] if r.get("hostname") == "trading.kadesingleton.com"]
    services = {(d["metadata"]["name"], p["port"]) for d in docs if d["kind"] == "Service" for p in d["spec"]["ports"]}
    targets = [re.fullmatch(rf"http://([^.]+)\.{APP}\.svc\.cluster\.local:(\d+)", r["service"]) for r in routes]
    check("the tunnel sends /api/ to the api, then the rest to the web app", [r.get("path") for r in routes] == ["^/api/", None] and [m and m.group(1) for m in targets] == [f"{APP}-api", f"{APP}-web"])
    check("the tunnel points at services that exist", all(m and (m.group(1), int(m.group(2))) in services for m in targets))

    tags = {c["image"].rpartition(":")[2] for d in docs if d["kind"] == "Deployment" for c in d["spec"]["template"]["spec"]["containers"] + (d["spec"]["template"]["spec"].get("initContainers") or [])}
    if ready:
        check("ready to merge: one real commit sha on every image", len(tags) == 1 and PLACEHOLDER not in tags)
    elif PLACEHOLDER in tags:
        print(f"TODO the image tags are still {PLACEHOLDER}; run with --ready before merging")
    print(f"evaluation is {'on' if evaluation_on else 'off'}")

    print()
    print(f"passed={counts['pass']} failed={counts['fail']}")
    return 0 if counts["fail"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
