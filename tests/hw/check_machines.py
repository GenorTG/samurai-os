#!/usr/bin/env python3
"""Expected result of `samurai hw detect --json` for every fixture machine (ci/test-hw.sh)."""
import json
import pathlib
import sys

# machine -> (profiles in plan order, refusal expected, packages that must be planned,
#             packages that must not be planned)
EXPECTED = {
    "genorbox1": (["nvidia-dkms-580xx"], False,
                  ["nvidia-580xx-dkms", "linux-cachyos-headers", "linux-zen-headers"],
                  ["nvidia-open-dkms", "nvidia-utils"]),
    "desktop-rtx3090": (["nvidia-open-dkms"], False, ["nvidia-open-dkms", "linux-zen-headers"],
                        ["linux-cachyos-nvidia-open"]),
    "desktop-rtx3090-cachyos": (["nvidia-open-dkms"], False, ["linux-cachyos-nvidia-open"],
                                ["nvidia-open-dkms", "dkms"]),
    "desktop-rtx5080": (["nvidia-open-dkms"], False, ["linux-cachyos-nvidia-open"],
                        ["nvidia-580xx-utils"]),
    "desktop-rtx2070": (["nvidia-open-dkms"], False, ["linux-cachyos-nvidia-open"],
                        ["nvidia-580xx-utils"]),
    "desktop-gtx1070": (["nvidia-dkms-580xx"], False, ["linux-cachyos-nvidia-580xx"],
                        ["nvidia-utils"]),
    "desktop-gtx750": (["nvidia-dkms-580xx"], False, ["nvidia-580xx-dkms", "linux-headers"], []),
    "desktop-gtx680": (["nouveau.kepler"], False, ["vulkan-nouveau", "linux-firmware-nvidia"],
                       ["nvidia-utils", "nvidia-580xx-utils"]),
    "desktop-amd-rx7900": (["amd"], False, ["vulkan-radeon", "opencl-mesa"], ["nvidia-utils"]),
    "laptop-intel-rtx4060": (["nvidia-open-dkms.prime", "intel"], False,
                             ["nvidia-prime", "switcheroo-control", "intel-media-driver"],
                             ["opencl-mesa"]),
    "laptop-intel": (["intel"], False, ["vulkan-intel", "intel-media-driver", "opencl-mesa"],
                     ["nvidia-utils"]),
    "laptop-broadcom": (["intel", "broadcom-wl"], False, ["broadcom-wl-dkms"], []),
    "qemu": (["qemu"], False, ["spice-vdagent", "vulkan-virtio"], ["nvidia-utils"]),
}


# machine -> drivers.nvidia on a system without any driver: Turing+ needs one, older cards run on
# nouveau, no NVIDIA card skips the check
NVIDIA_CHECK = {"genorbox1": "issue", "desktop-rtx3090": "issue", "desktop-rtx3090-cachyos": "issue",
                "desktop-rtx5080": "issue", "desktop-rtx2070": "issue", "desktop-gtx1070": "ok",
                "desktop-gtx750": "ok", "desktop-gtx680": "ok", "laptop-intel-rtx4060": "issue"}


# machine -> (any_compatible, {addr: source}) for samurai hw gpu-unlock status --json
GPU_UNLOCK = {
    "genorbox1": (True, {"0000:01:00.0": "upstream"}),
    "desktop-rtx3090": (True, {"0000:01:00.0": "upstream"}),
    "desktop-rtx3090-cachyos": (True, {"0000:01:00.0": "upstream"}),
    "desktop-rtx5080": (False, {}),
    "desktop-rtx2070": (True, {"0000:01:00.0": "fork"}),
    "desktop-gtx1070": (False, {}),
    "desktop-gtx750": (False, {}),
    "desktop-gtx680": (False, {}),
    "desktop-amd-rx7900": (False, {}),
    "laptop-intel-rtx4060": (True, {"0000:01:00.0": "upstream"}),
    "laptop-intel": (False, {}),
    "laptop-broadcom": (False, {}),
    "qemu": (False, {}),
}


def gpu_unlock_problems(path: pathlib.Path, name: str) -> list[str]:
    want_compatible, want_sources = GPU_UNLOCK[name]
    status = json.loads(path.read_text(encoding="utf-8"))
    problems = []
    if status["any_compatible"] != want_compatible:
        problems.append(f"gpu-unlock any_compatible={status['any_compatible']}, expected {want_compatible}")
    got_sources = {c["addr"]: c["source"] for c in status["cards"] if c["family"]}
    if got_sources != want_sources:
        problems.append(f"gpu-unlock compatible cards {got_sources}, expected {want_sources}")
    if status["package_installed"] or status["built"]:
        problems.append(f"gpu-unlock reports installed/built on a fixture machine: {status}")
    return problems


def health_problems(path: pathlib.Path, name: str) -> list[str]:
    results = {r["id"]: r["status"] for r in json.loads(path.read_text(encoding="utf-8"))["results"]}
    # a VM guest's packages are all optional: the virtual card works without them
    expected = {"drivers.profile": "ok" if name == "qemu" else "issue",
                "drivers.nvidia": NVIDIA_CHECK.get(name, "skipped")}
    return [f"{check} is {results.get(check)}, expected {status}"
            for check, status in expected.items() if results.get(check) != status]


def main(out: pathlib.Path) -> int:
    failures = []
    found = sorted(p.name for p in out.iterdir())
    if found != sorted(EXPECTED):
        failures.append(f"machines differ: {found} != {sorted(EXPECTED)}")
    for name, (profiles, refused, wanted, unwanted) in EXPECTED.items():
        path = out / name / "detect.json"
        if not path.is_file():
            failures.append(f"{name}: no detect.json")
            continue
        plan = json.loads(path.read_text(encoding="utf-8"))
        got = [s["profile"] for s in plan["steps"]]
        planned = {p for s in plan["steps"] for p in s["install"]}
        problems = []
        if got != profiles:
            problems.append(f"profiles {got}, expected {profiles}")
        if bool(plan["refusals"]) != refused:
            problems.append(f"refusals {plan['refusals']}")
        problems += [f"missing package {p}" for p in wanted if p not in planned]
        problems += [f"unexpected package {p}" for p in unwanted if p in planned]
        problems += health_problems(out / name / "health.json", name)
        problems += gpu_unlock_problems(out / name / "gpu-unlock.json", name)
        failures += [f"{name}: {p}" for p in problems]
        print(f"{'FAIL' if problems else 'ok  '} {name:<24} {' + '.join(got)}"
              + (f"  [{'; '.join(plan['warnings'])}]" if plan["warnings"] else ""))
    for failure in failures:
        print(f"error: {failure}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(pathlib.Path(sys.argv[1])))
