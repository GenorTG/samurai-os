"""The toolbox GUI actions no other scenario presses (spec 04, spec 11): the four repairs, the
mirror refresh, adding and removing a kernel parameter, "Update and install" for an app, and the
Arch news acknowledgement. Each is clicked like a person would, the polkit dialog is answered,
and the effect is checked through the guest agent. Tests share one machine and run in order.

  SAMURAI_TEST_ISO=/abs/online.iso pytest -q -s test_toolbox_actions.py
"""
from __future__ import annotations

import os
import pathlib
import time

import pytest

from gaps_desktop import desktop as gaps_desktop
from gaps_desktop import helper_ran, press_beside
from toolbox_gui import UNIT, USER_ENV, Desktop, install_packages, run

SIGNERS = {  # primary fingerprints the installer trusts (ci/build-iso.sh, ci/chaotic-bootstrap.sh)
    "samurai": "DFE8C148C042AA3C199AAEA08436E12731EDD3FA",
    "cachyos": "882DCFE48E2051D48E2562ABF3B607488DB35A47",
    "chaotic": "EF925EA60F33D0CB85C44AD13056513887B78AEB",
}


@pytest.fixture(scope="module")
def desktop(mirror):
    with gaps_desktop(mirror, "gaps-actions") as d:
        d.mirror_dir = mirror.dir
        yield d


def repair(d: Desktop, title: str, verb: str) -> None:
    d.open_toolbox("health")
    d.wait_text("Repairs", 120)
    press_beside(d, title, "Run")
    cancel = d.wait_text("Cancel")[-1]
    d.shot(f"{verb}-confirm")
    # the page's own "Run" buttons sit level with the dialog's: aim left of Cancel
    d.click_at(cancel[0] - 88, cancel[1])
    d.authenticate()
    line = helper_ran(d, verb)
    d.shot(f"{verb}-done")
    assert line.endswith("exit code 0"), line + "\n" + d.toolbox_log()[-1500:]


def test_fix_lock(desktop):
    run(desktop.ga, "touch /var/lib/pacman/db.lck")
    repair(desktop, "Remove a stale package lock", "fix-lock")
    run(desktop.ga, "test ! -e /var/lib/pacman/db.lck")


def test_fix_keyring(desktop):
    before = run(desktop.ga, "snapper -c root list --columns number,description")
    repair(desktop, "Refresh signing keys", "fix-keyring")
    assert run(desktop.ga, "snapper -c root list --columns number,description") != before


def test_fix_keyring_reset_keeps_every_repository_trusted(desktop):
    run(desktop.ga, "pacman -Syu --noconfirm >/var/log/gaps-syu.log 2>&1", timeout=1800)
    run(desktop.ga, "touch /etc/pacman.d/gnupg/gaps-old-keyring")
    repair(desktop, "Reset the keyring", "fix-keyring-reset")
    # root daemons the repair started would live on inside the toolbox's own unit
    time.sleep(5)
    left = run(desktop.ga, "pgrep -af 'gpg-agent|keyboxd|dirmngr' ; "
                           f"cat /sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/*/{UNIT}.service/cgroup.procs "
                           f"/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/{UNIT}.service/cgroup.procs "
                           "2>/dev/null | xargs -r ps -o pid=,user=,args= -p", check=False)
    print("[keyring reset] daemons afterwards:\n" + left)
    desktop.close_toolbox()
    unit = run(desktop.ga, f"sleep 3; {USER_ENV} systemctl --user is-active {UNIT}; true", check=False)
    print("[keyring reset] toolbox unit after closing:", unit)
    run(desktop.ga, "gpgconf --homedir /etc/pacman.d/gnupg --kill all; sleep 2", check=False)
    run(desktop.ga, "test ! -e /etc/pacman.d/gnupg/gaps-old-keyring")
    keys = run(desktop.ga, "gpg --homedir /etc/pacman.d/gnupg --batch --list-keys --with-colons").upper()
    missing = [name for name, fpr in SIGNERS.items() if fpr not in keys]
    assert not missing, f"keys gone after the reset: {missing}"
    run(desktop.ga, "gpgconf --homedir /etc/pacman.d/gnupg --kill all", check=False)
    # a signed download from every configured repository must verify with the new keyring
    out = run(desktop.ga,
              "rm -rf /var/cache/gaps-dl && mkdir -p /var/cache/gaps-dl && pacman -Sy 2>&1 && "
              "for p in core/which extra/tree cachyos/cachyos-keyring chaotic-aur/chaotic-mirrorlist "
              "samurai/samurai-release; do pacman -Sw --noconfirm --cachedir /var/cache/gaps-dl $p >/tmp/dl 2>&1 "
              "&& echo OK $p || { echo BAD $p; tail -5 /tmp/dl; }; done; rm -rf /var/cache/gaps-dl", timeout=900)
    print(out)
    assert out.count("OK ") == 5 and "BAD " not in out, out


def test_fix_dkms_rebuilds_a_missing_module(desktop):
    source = "/usr/src/gapsmod-1.0"
    run(desktop.ga, "pacman -S --needed --noconfirm dkms linux-cachyos-headers cachyos/pahole >/tmp/dkms.log 2>&1 "
                    "|| { tail -30 /tmp/dkms.log; false; }", timeout=900)
    run(desktop.ga,
        f"mkdir -p {source} && cd {source} && "
        "printf '#include <linux/module.h>\\nstatic int __init g_init(void){return 0;}\\n"
        "static void __exit g_exit(void){}\\nmodule_init(g_init);module_exit(g_exit);\\n"
        "MODULE_LICENSE(\"GPL\");\\n' > gapsmod.c && "
        "echo 'obj-m += gapsmod.o' > Kbuild && "
        "printf 'PACKAGE_NAME=gapsmod\\nPACKAGE_VERSION=1.0\\nBUILT_MODULE_NAME[0]=gapsmod\\n"
        "DEST_MODULE_LOCATION[0]=/updates\\nAUTOINSTALL=yes\\n' > dkms.conf && "
        "dkms add gapsmod/1.0 && dkms install gapsmod/1.0 -k $(uname -r) && "
        "dkms uninstall gapsmod/1.0 -k $(uname -r)", timeout=600)
    run(desktop.ga, "! modinfo gapsmod >/dev/null 2>&1")
    repair(desktop, "Rebuild kernel modules", "fix-dkms")
    out = run(desktop.ga, "modinfo -F vermagic gapsmod; dkms status gapsmod; ls -l /boot/initramfs-*.img")
    assert "installed" in out, out


def test_mirrors_refresh(desktop):
    run(desktop.ga, "printf '# gaps marker\\nServer = https://geo.mirror.pkgbuild.com/$repo/os/$arch\\n' "
                    "> /etc/pacman.d/mirrorlist; rm -f /etc/pacman.d/mirrorlist.bak")
    desktop.open_toolbox("updates")
    desktop.click("Refresh mirrors", 0, timeout=120)
    desktop.shot("mirrors-confirm")
    desktop.confirm("Refresh")
    desktop.authenticate()
    line = helper_ran(desktop, "mirrors-refresh", 420)
    assert line.endswith("exit code 0"), line + "\n" + desktop.toolbox_log()[-1500:]
    out = run(desktop.ga, "grep -c '^Server = https://' /etc/pacman.d/mirrorlist; "
                          "grep -c 'gaps marker' /etc/pacman.d/mirrorlist.bak; "
                          "stat -c %a /etc/pacman.d/mirrorlist; pacman -Sy >/dev/null 2>&1; echo sync=$?")
    counts = out.split()
    assert int(counts[0]) >= 3 and counts[1:] == ["1", "644", "sync=0"], out


def test_boot_parameter_add_and_remove(desktop):
    conf = "grep -E '^ +cmdline:' /boot/limine/limine.conf"
    before = run(desktop.ga, conf)
    desktop.open_toolbox("kernels")
    desktop.click("New parameter", 0, timeout=120)
    desktop.vm.type_text("nowatchdog")
    desktop.vm.key("ret")
    desktop.wait_text("Add a kernel parameter")
    desktop.confirm("Apply")
    desktop.authenticate()
    assert helper_ran(desktop, "boot-param-add").endswith("exit code 0")
    added = run(desktop.ga, conf)
    assert all("nowatchdog" in line for line in added.splitlines()) and added != before, added
    time.sleep(5)
    desktop.close_toolbox()
    desktop.open_toolbox("kernels")
    desktop.wait_text("Boot settings", 120)
    desktop.click("nowatchdog", 0, timeout=90)
    desktop.wait_text("Remove a kernel parameter")
    desktop.shot("param-remove-confirm")
    desktop.confirm("Apply")
    desktop.authenticate()
    assert helper_ran(desktop, "boot-param-remove").endswith("exit code 0")
    assert run(desktop.ga, conf) == before


def test_app_install_with_pending_upgrades_upgrades_in_the_same_transaction(desktop):
    run(desktop.ga, "pacman -Syu --noconfirm >/var/log/gaps-syu.log 2>&1", timeout=1800)
    run(desktop.ga, "pacman -R --noconfirm htop >/dev/null 2>&1; true")
    run(desktop.ga, "pacman -S --needed --noconfirm nano >/tmp/nano 2>&1")
    current = run(desktop.ga, "pacman -Q nano").split()[1]
    old = run(desktop.ga,
              "curl -fsSL https://archive.archlinux.org/packages/n/nano/ | "
              "grep -o 'href=\"nano-[0-9][^\"]*-x86_64.pkg.tar.zst\"' | cut -d'\"' -f2 | sort -Vu | "
              f"grep -v -- '-{current}-' | tail -n 1").strip()
    assert old, "no older nano in the archive"
    run(desktop.ga, f"pacman -U --noconfirm https://archive.archlinux.org/packages/n/nano/{old} >/tmp/dg 2>&1 "
                    "|| { tail -20 /tmp/dg; false; }")
    assert run(desktop.ga, "pacman -Qu nano").strip()
    desktop.open_toolbox("apps")
    desktop.wait_text("Bundles", 120)
    desktop.vm.key("ctrl", "f")
    desktop.vm.type_text("htop")
    desktop.wait_text("process viewer", 90)
    desktop.click("Install", 0)
    desktop.wait_text("needs an update first", 90)
    desktop.shot("upgrade-first")
    desktop.confirm("Update and install")
    desktop.wait_text("pacman packages", 120)
    desktop.shot("upgrade-and-install-plan")
    desktop.confirm("Install")
    desktop.authenticate()
    line = helper_ran(desktop, "apps-install-upgrade", 1200)
    assert line.endswith("exit code 0"), line + "\n" + desktop.toolbox_log()[-1500:]
    out = run(desktop.ga, "pacman -Q htop nano; pacman -Qu; true")
    assert "htop " in out and f"nano {current}" in out and "->" not in out, out


NEWS_ITEM = "gaps test news requires manual intervention"


def test_news_that_needs_manual_steps_is_acknowledged_in_the_gui(desktop):
    """The feed address is fixed, so the guest resolves archlinux.org to a local HTTPS server
    with a throwaway certificate authority (test fixture inside this disposable VM only).

    The published updater (0.4.0-19) let `--noconfirm` acknowledge the item (exit 0); the fixed
    one is installed from SAMURAI_TEST_TOOLS_PKG."""
    package = os.environ.get("SAMURAI_TEST_TOOLS_PKG", "")
    if package:
        install_packages(desktop.ga, desktop.mirror_dir, [pathlib.Path(package)])
    run(desktop.ga,
        "mkdir -p /root/news/web/feeds/news && cd /root/news && "
        "openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=gaps-test-ca -keyout ca.key -out ca.crt 2>/dev/null && "
        "openssl req -newkey rsa:2048 -nodes -subj /CN=archlinux.org -keyout srv.key -out srv.csr 2>/dev/null && "
        "printf 'subjectAltName=DNS:archlinux.org\\nbasicConstraints=CA:FALSE\\nextendedKeyUsage=serverAuth\\n' > ext && "
        "openssl x509 -req -in srv.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out srv.crt 2>/dev/null && "
        "trust anchor --store ca.crt && update-ca-trust && "
        "printf '<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><item><title>%s</title>"
        "<link>https://archlinux.org/news/gaps-test/</link><pubDate>%s</pubDate></item></channel></rss>' "
        f"'{NEWS_ITEM}' \"$(date -R -d '+1 minute')\" > web/feeds/news/index.html && "
        "echo '127.0.0.1 archlinux.org' >> /etc/hosts && "
        "printf 'import functools,http.server,ssl\\n"
        "h=functools.partial(http.server.SimpleHTTPRequestHandler,directory=\"/root/news/web\")\\n"
        "s=http.server.ThreadingHTTPServer((\"127.0.0.1\",443),h)\\n"
        "c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);c.load_cert_chain(\"/root/news/srv.crt\",\"/root/news/srv.key\")\\n"
        "s.socket=c.wrap_socket(s.socket,server_side=True);s.serve_forever()\\n' > serve.py && "
        "systemd-run -q --collect --unit=gaps-news python3 -I /root/news/serve.py && sleep 2 && "
        "curl -fsS https://archlinux.org/feeds/news/ | grep -q 'manual intervention'")
    desktop.open_toolbox("updates")
    desktop.click("Update system", 0, timeout=120)
    desktop.confirm("Update")
    desktop.authenticate()
    line = helper_ran(desktop, "update", 900)
    assert line.endswith("exit code 3"), line
    report = run(desktop.ga, "cat /var/lib/samurai/update-report.json")
    assert NEWS_ITEM in report, report
    time.sleep(8)
    for name in ("Close",):          # the result dialog of the refused run, if one is open
        hits = desktop.find(name)
        if hits:
            desktop.click_at(*hits[-1])
    desktop.shot("news-blocked")
    desktop.click("I have read these", 0, timeout=120)
    desktop.wait_text("news ask for manual steps")
    desktop.shot("news-ack-confirm")
    desktop.confirm("Update")
    desktop.authenticate()
    line = helper_ran(desktop, "update-ack-news", 1800)
    assert line.endswith(("exit code 0", "exit code 2")), line
    report = run(desktop.ga, "cat /var/lib/samurai/update-report.json")
    assert '"ok": true' in report, report
    log = run(desktop.ga, "grep -h 'acknowledged (--ack-news)' /var/log/samurai/*.log | tail -1")
    assert "intervention item(s) acknowledged" in log, log
    desktop.wait_text("Finished", 120)
    desktop.shot("news-acknowledged")
    run(desktop.ga, "systemctl stop gaps-news; sed -i '/ archlinux.org$/d' /etc/hosts; "
                    "trust anchor --remove /root/news/ca.crt; update-ca-trust; rm -rf /root/news", check=False)


def test_zz_keyring_reset_with_the_fixed_tools_leaves_no_daemon(desktop):
    """Runs last: everything above exercises the published packages."""
    package = os.environ.get("SAMURAI_TEST_TOOLS_PKG", "")
    if not package:
        pytest.skip("set SAMURAI_TEST_TOOLS_PKG to the fixed samurai-tools")
    desktop.close_toolbox()
    install_packages(desktop.ga, desktop.mirror_dir, [pathlib.Path(package)])
    run(desktop.ga, "journalctl --rotate >/dev/null 2>&1; journalctl --vacuum-time=1s >/dev/null 2>&1", check=False)
    repair(desktop, "Reset the keyring", "fix-keyring-reset")
    time.sleep(5)
    left = run(desktop.ga, "pgrep -af '[g]pg-agent .*pacman.d|[k]eyboxd .*pacman.d|[d]irmngr .*pacman.d'; true")
    assert left.strip() == "", left
    desktop.close_toolbox()
    state = run(desktop.ga, f"sleep 3; {USER_ENV} systemctl --user is-active {UNIT}; true", check=False)
    assert state.strip().splitlines()[-1] == "inactive", state
