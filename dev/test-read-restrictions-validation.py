# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Exercise the validator CLI with copies of ReadRestrictions fixtures."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
PROJECTIONS = Path("rest-spec/read-restrictions/required-column-projections")
MASK = PROJECTIONS / "mask-alphanum" / "cases.json"
REPLACE = PROJECTIONS / "replace-with-null" / "cases.json"
PRIMITIVE_TYPES = Path("table-spec/types/primitive/cases.json")


class TestReadRestrictionsValidation(unittest.TestCase):
    def setUp(self):
        self.mask = json.loads((ROOT / MASK).read_text(encoding="utf-8"))
        self.case_input = self.mask["cases"][0]["input"]
        self.projection = self.case_input["read-restrictions"]["required-column-projections"][0]

    def run_validator(self, fixtures):
        with tempfile.TemporaryDirectory() as root:
            for relative_path, fixture in fixtures.items():
                path = Path(root) / relative_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(json.dumps(fixture), encoding="utf-8")
            return subprocess.run(
                [sys.executable, str(ROOT / "dev/validate-fixtures.py"), root],
                capture_output=True,
                text=True,
            )

    def assert_rejected(self, fixtures, diagnostic):
        result = self.run_validator(fixtures)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("FAILED: ", result.stderr)
        self.assertIn(diagnostic, result.stderr)

    def test_unknown_action(self):
        self.projection["action"] = "mask-alfanum"
        self.assert_rejected({MASK: self.mask}, "/0/action: 'mask-alfanum' is not one of")

    def test_misspelled_field(self):
        self.case_input["feild"] = self.case_input.pop("field")
        self.assert_rejected({MASK: self.mask}, "input: 'field' is a required property")

    def test_mismatched_field_id(self):
        self.projection["field-id"] = self.case_input["field"]["id"] + 1
        self.assert_rejected({MASK: self.mask}, "/0/field-id: must match input.field.id")

    def test_action_in_wrong_directory(self):
        self.projection["action"] = "show-first-4"
        self.assert_rejected({MASK: self.mask}, "/0/action: must match action directory 'mask-alphanum'")

    def test_required_replace_with_null_marked_valid(self):
        replace = json.loads((ROOT / REPLACE).read_text(encoding="utf-8"))
        case = next(case for case in replace["cases"] if case["id"] == "replace-with-null-required-field")
        case["valid"] = True
        case["decoded"] = {"type": "string", "value": None}
        self.assert_rejected(
            {REPLACE: replace},
            "/valid: must be false for replace-with-null on a required field",
        )

    def test_duplicate_id_across_actions(self):
        replace = json.loads((ROOT / REPLACE).read_text(encoding="utf-8"))
        duplicate_id = self.mask["cases"][0]["id"]
        replace["cases"][0]["id"] = duplicate_id
        self.assert_rejected(
            {MASK: self.mask, REPLACE: replace},
            f"duplicate id '{duplicate_id}' in surface 'rest-spec/read-restrictions'",
        )

    def test_same_id_in_different_surfaces(self):
        mask_case = self.mask["cases"][0]
        type_case = json.loads((ROOT / PRIMITIVE_TYPES).read_text(encoding="utf-8"))["cases"][0]
        type_case["id"] = mask_case["id"]
        result = self.run_validator(
            {MASK: {"cases": [mask_case]}, PRIMITIVE_TYPES: {"cases": [type_case]}}
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("OK: 2 cases across 2 file(s)", result.stdout)


if __name__ == "__main__":
    unittest.main()
