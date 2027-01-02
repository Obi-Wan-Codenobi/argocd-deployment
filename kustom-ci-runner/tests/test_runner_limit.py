"""At most two CI runners fit on the server at once, whatever mix of repos they serve."""
import pathlib
import unittest

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
SERVER_CPU = 4000
ROOM_FOR_APPS = 1200


def millicores(value):
    value = str(value)
    return int(value[:-1]) if value.endswith("m") else int(float(value) * 1000)


def pod_requests():
    limits = yaml.safe_load((ROOT / "config/limitrange.yaml").read_text())["spec"]["limits"]
    docker = millicores(next(x for x in limits if x["type"] == "Container")["defaultRequest"]["cpu"])
    found = {}
    for path in sorted((ROOT / "apps").glob("arc-runner-set-*.yaml")):
        values = yaml.safe_load(yaml.safe_load(path.read_text())["spec"]["source"]["helm"]["values"])
        runner = values["template"]["spec"]["containers"][0]["resources"]["requests"]["cpu"]
        found[path.name] = millicores(runner) + docker
    return found


class RunnerLimit(unittest.TestCase):
    def test_a_third_runner_never_fits(self):
        smallest = sorted(pod_requests().values())[0]
        self.assertGreater(3 * smallest, SERVER_CPU)

    def test_two_runners_leave_room_for_the_apps(self):
        largest = sorted(pod_requests().values())[-1]
        self.assertLessEqual(2 * largest + ROOM_FOR_APPS, SERVER_CPU)


if __name__ == "__main__":
    unittest.main()
