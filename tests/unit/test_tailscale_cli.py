"""The GUI's Tailscale fixtures stay in step with the CLI's JSON, and the CLI never resets serve or
touches Funnel. The behaviour itself is tested in Rust (samurai-core/src/tailscale/tests.rs)."""
import json

from conftest import REPO

FIXTURES = REPO / "tests" / "unit" / "tailscale"


def test_recorded_outputs_have_what_the_page_reads():
    status = json.loads((FIXTURES / "out-status.json").read_text())
    assert {"installed", "state", "version", "self", "devices", "cert_domains", "user", "operator",
            "can_serve"} <= status.keys()
    listening = json.loads((FIXTURES / "out-listening.json").read_text())
    assert {"port", "address", "process", "tailnet", "blocks_serve"} <= listening["listening"][0].keys()
    assert listening["conflicts"]
    serve = json.loads((FIXTURES / "out-serve-list.json").read_text())
    assert {"port", "kind", "path", "target", "url", "funnel", "owner"} <= serve["entries"][0].keys()


def test_no_reset_and_no_funnel_command():
    source = (REPO / "toolbox/crates/samurai-core/src/tailscale/mod.rs").read_text()
    for forbidden in ('"reset"', '"funnel"', '"--funnel"', '"set-raw"', '"cert"'):
        assert forbidden not in source
