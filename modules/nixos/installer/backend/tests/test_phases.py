import copy
import json
import os
import tempfile
import unittest
from unittest import mock

from installer_backend import disks, phases, plan

FIX = os.path.join(os.path.dirname(__file__), "fixtures")


def load(name):
    with open(os.path.join(FIX, name)) as f:
        return json.load(f)


PLAN = {
    "locale": {"language": "en_US.UTF-8", "keyboardLayout": "us", "keyboardVariant": "", "timeZone": "UTC"},
    "profile": "laptop",
    "hostName": "vm-test",
    "user": {"name": "alice", "fullName": "Alice", "password": "password123"},
    "disk": {"mode": "erase", "target": "/dev/nvme0n1", "filesystem": "ext4",
             "swap": {"kind": "file", "sizeGiB": 2}},
    "apps": {"freecad": False, "vscode": True},
}


class PhasesTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        for name in ("STATE_FILE", "PID_FILE"):
            p = mock.patch.object(phases, name, os.path.join(tmp.name, name))
            p.start()
            self.addCleanup(p.stop)

    def test_install_json_is_what_generated_config_reads(self):
        # flake.nix's `installed-config` check evaluates a host from this same file.
        self.assertEqual(phases.install_json(PLAN), load("install.json"))

    def test_install_json_swap(self):
        p = copy.deepcopy(PLAN)
        p["disk"]["filesystem"] = "btrfs"
        self.assertEqual(phases.install_json(p)["swap"]["path"], "/swap/swapfile")
        p["disk"]["swap"] = {"kind": "none", "sizeGiB": 0}
        self.assertEqual(phases.install_json(p)["swap"], {"kind": "none"})

    def test_unimplemented_modes_run_nothing(self):
        for mode in ("alongside", "manual"):
            p = copy.deepcopy(PLAN)
            p["disk"]["mode"] = mode
            with mock.patch("subprocess.Popen") as popen, mock.patch("subprocess.run") as run:
                with self.assertRaises(ValueError):
                    phases.run_apply(p)
            popen.assert_not_called()
            run.assert_not_called()

    def test_plan_refuses_what_phases_cannot_do(self):
        probe = {"firmware": "uefi", "disks": disks.parse(load("lsblk-windows-disk.json"))}
        for change in ({"mode": "alongside", "shrinkPartition": "/dev/nvme0n1p3",
                        "reuseEsp": "/dev/nvme0n1p1", "newRootGiB": 40},
                       {"mode": "manual", "layout": [{"device": "/dev/nvme0n1p4", "mountpoint": "/", "fs": "ext4", "format": True},
                                                     {"device": "/dev/nvme0n1p1", "mountpoint": "/boot", "fs": "vfat"}]},
                       {"swap": {"kind": "partition", "sizeGiB": 8}}):
            p = copy.deepcopy(PLAN)
            p["disk"].update(change)
            res = plan.validate_and_plan(p, disk_probe=probe)
            self.assertFalse(res["valid"], change)
            self.assertEqual(res["summary"]["confirmToken"], "")

    def test_resume_only_for_the_confirmed_plan_and_disk(self):
        blank = disks.parse(load("lsblk-blank-nvme.json"))
        probe = {"firmware": "uefi", "disks": blank}
        before = plan.validate_and_plan(PLAN, disk_probe=probe)
        token = before["summary"]["confirmToken"]
        phases._write_state({"phases": {"partition": "done"}, "confirmToken": token,
                             "identity": before["identity"]})
        # Partitioning changes the token but not the identity.
        with mock.patch.object(plan, "_get_sfdisk_dump", return_value="label: gpt"):
            after = plan.validate_and_plan(PLAN, disk_probe=probe)
        self.assertNotEqual(after["summary"]["confirmToken"], token)
        self.assertTrue(phases.may_resume(token, after["identity"]))

        self.assertFalse(phases.may_resume(after["summary"]["confirmToken"], after["identity"]))
        blank[0]["serial"] = blank[1]["serial"] = "another-disk"
        other = plan.validate_and_plan(PLAN, disk_probe=probe)
        self.assertFalse(phases.may_resume(token, other["identity"]))
        phases._write_state({"phases": {}})
        self.assertFalse(phases.may_resume(None, None))


if __name__ == "__main__":
    unittest.main()
