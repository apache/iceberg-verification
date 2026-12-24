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
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.

SHELL := bash
PYTHON ?= python3
PRETTIER := npx --no-install prettier
FIXTURES := "{table-spec,gcm-stream-spec}/**/cases.json"
VENV := .venv
VENV_PYTHON := $(VENV)/bin/python
VENV_STAMP := $(VENV)/.installed
NODE_STAMP := node_modules/.installed

.PHONY: help install format lint validate selftest license check clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-10s %s\n", $$1, $$2}'

$(VENV_STAMP): dev/requirements.txt
	$(PYTHON) -m venv $(VENV)
	$(VENV_PYTHON) -m pip install --quiet -r dev/requirements.txt
	@touch $(VENV_STAMP)

$(NODE_STAMP): package.json package-lock.json
	npm ci --no-audit --no-fund
	@touch $(NODE_STAMP)

install: $(VENV_STAMP) $(NODE_STAMP) ## Install the Python and Node tooling dependencies

format: $(NODE_STAMP) ## Format the JSON fixtures in place
	$(PRETTIER) --log-level warn --write $(FIXTURES)

lint: $(NODE_STAMP) ## Fail if any JSON fixture is not formatted
	$(PRETTIER) --check $(FIXTURES)

validate: $(VENV_STAMP) ## Validate every cases.json against the JSON Schemas
	$(VENV_PYTHON) dev/validate-fixtures.py

# Each fixture is written into a scratch table-spec tree. The well-formed one must
# be accepted, so a validator that cannot run at all fails here; every malformed
# one must be rejected by the validator itself (exit 1 and a FAILED report), not
# by a crash.
selftest: $(VENV_STAMP) ## Check the validator accepts a good fixture and rejects malformed ones
	@set -e; \
	run_validator() { \
	  d="$$(mktemp -d)"; \
	  mkdir -p "$$d/table-spec/types/x"; \
	  printf '%s' "$$1" > "$$d/table-spec/types/x/cases.json"; \
	  rc=0; out="$$($(VENV_PYTHON) dev/validate-fixtures.py "$$d" 2>&1)" || rc=$$?; \
	  rm -rf "$$d"; \
	}; \
	assert_accept() { \
	  run_validator "$$2"; \
	  if [ "$$rc" -ne 0 ]; then \
	    echo "FAILED: validator rejected a well-formed fixture ($$1)"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: accepted ($$1)"; \
	}; \
	assert_reject() { \
	  run_validator "$$2"; \
	  if [ "$$rc" -ne 1 ] || ! grep -q '^FAILED: ' <<< "$$out"; then \
	    echo "FAILED: validator did not reject a malformed fixture ($$1), exit code $$rc"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: rejected ($$1)"; \
	}; \
	assert_accept "well-formed case" '{"cases":[{"id":"a","valid":true,"input":"int","decoded":{"type":"int"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "spec_ref not pinned to a commit" '{"cases":[{"id":"a","valid":true,"input":"int","decoded":{"type":"int"},"clause":"c","spec_ref":"format/spec.md#x"}]}'; \
	assert_reject "spec_ref pinned to a branch" '{"cases":[{"id":"a","valid":true,"input":"int","decoded":{"type":"int"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/main/format/spec.md#x"}]}'; \
	assert_reject "valid:true with no decoded" '{"cases":[{"id":"a","valid":true,"input":"int","clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "valid:false carrying decoded" '{"cases":[{"id":"a","valid":false,"input":"bad","decoded":{"type":"int"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "unknown property" '{"cases":[{"id":"a","valid":true,"input":"int","decoded":{"type":"int"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x","spec-ref":"typo"}]}'; \
	assert_reject "duplicate id in a surface" '{"cases":[{"id":"a","valid":true,"input":"int","decoded":{"type":"int"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"},{"id":"a","valid":true,"input":"long","decoded":{"type":"long"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "decoded decimal typo (precison)" '{"cases":[{"id":"a","valid":true,"input":"decimal(9,2)","decoded":{"type":"decimal","precison":9,"scale":2},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "decoded fixed carrying len not length" '{"cases":[{"id":"a","valid":true,"input":"fixed[16]","decoded":{"type":"fixed","len":16},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "decoded unknown type name" '{"cases":[{"id":"a","valid":true,"input":"x","decoded":{"type":"notatype"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_reject "decoded simple type with extra key" '{"cases":[{"id":"a","valid":true,"input":"int","decoded":{"type":"int","precision":9},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	run_partition_transform_validator() { \
	  d="$$(mktemp -d)"; \
	  mkdir -p "$$d/table-spec/partition-transforms/$${2:-x}"; \
	  printf '%s' "$$1" > "$$d/table-spec/partition-transforms/$${2:-x}/cases.json"; \
	  rc=0; out="$$($(VENV_PYTHON) dev/validate-fixtures.py "$$d" 2>&1)" || rc=$$?; \
	  rm -rf "$$d"; \
	}; \
	assert_partition_transform_accept() { \
	  run_partition_transform_validator "$$2" "$${3:-x}"; \
	  if [ "$$rc" -ne 0 ]; then \
	    echo "FAILED: validator rejected a well-formed fixture ($$1)"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: accepted ($$1)"; \
	}; \
	assert_partition_transform_reject() { \
	  run_partition_transform_validator "$$2" "$${4:-x}"; \
	  if [ "$$rc" -ne 1 ] || ! grep -q '^FAILED: ' <<< "$$out"; then \
	    echo "FAILED: validator did not reject a malformed fixture ($$1), exit code $$rc"; echo "$$out"; exit 1; \
	  fi; \
	  if [ -n "$$3" ] && ! grep -Fq "$$3" <<< "$$out"; then \
	    echo "FAILED: validator report did not contain '$$3' ($$1)"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: rejected ($$1)"; \
	}; \
	run_gcm_validator() { \
	  d="$$(mktemp -d)"; \
	  mkdir -p "$$d/gcm-stream-spec/$$2/$${3:-aes-128}"; \
	  printf '%s' "$$1" > "$$d/gcm-stream-spec/$$2/$${3:-aes-128}/cases.json"; \
	  printf 'AGS1\000\000\000\000' > "$$d/gcm-stream-spec/$$2/$${3:-aes-128}/zero-block-length.ags1"; \
	  rc=0; out="$$($(VENV_PYTHON) dev/validate-fixtures.py "$$d" 2>&1)" || rc=$$?; \
	  rm -rf "$$d"; \
	}; \
	assert_gcm_accept() { \
	  run_gcm_validator "$$2" "$$3" "$$4"; \
	  if [ "$$rc" -ne 0 ]; then \
	    echo "FAILED: validator rejected a well-formed fixture ($$1)"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: accepted ($$1)"; \
	}; \
	assert_gcm_reject() { \
	  run_gcm_validator "$$2" "$$4" "$$5"; \
	  if [ "$$rc" -ne 1 ] || ! grep -q '^FAILED: ' <<< "$$out" || ! grep -Fq "$$3" <<< "$$out"; then \
	    echo "FAILED: validator did not reject a malformed fixture ($$1) with '$$3', exit code $$rc"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: rejected ($$1)"; \
	}; \
	assert_gcm_accept "well-formed gcm encryption case" '{"cases":[{"id":"a","valid":true,"input":{"key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","block_length":"1048576","plaintext":{"length":"17","repeat":"00"}},"decoded":{"header":"4147533100001000","file_length":"53","block_count":1},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' encryption; \
	assert_gcm_reject "gcm encryption file length off by one" '{"cases":[{"id":"a","valid":true,"input":{"key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","block_length":"1048576","plaintext":{"length":"17","repeat":"00"}},"decoded":{"header":"4147533100001000","file_length":"54","block_count":1},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' 'expected "53", found "54"' encryption; \
	assert_gcm_reject "gcm key size outside its directory" '{"cases":[{"id":"a","valid":true,"input":{"key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","block_length":"1048576","plaintext":{"length":"17","repeat":"00"}},"decoded":{"header":"4147533100001000","file_length":"53","block_count":1},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' 'input/key must be 24 bytes' encryption aes-192; \
	assert_gcm_reject "gcm empty plaintext" '{"cases":[{"id":"a","valid":true,"input":{"key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","block_length":"1048576","plaintext":{"length":"0","repeat":"00"}},"decoded":{"header":"4147533100001000","file_length":"8","block_count":1},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' 'cases/0/input/plaintext/length' encryption; \
	assert_gcm_reject "gcm lowercase key" '{"cases":[{"id":"a","valid":true,"input":{"key":"000102030405060708090a0b0c0d0e0f","aad_prefix":"","block_length":"1048576","plaintext":{"length":"17","repeat":"00"}},"decoded":{"header":"4147533100001000","file_length":"53","block_count":1},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' 'cases/0/input/key' encryption; \
	assert_gcm_reject "gcm decryption file missing" '{"cases":[{"id":"a","valid":false,"input":{"file":"missing.ags1","key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","file_length":"53"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' "input/file 'missing.ags1' does not exist" decryption; \
	assert_gcm_reject "gcm valid case with a zero BlockLength" '{"cases":[{"id":"a","valid":true,"input":{"file":"zero-block-length.ags1","key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","file_length":"8"},"decoded":{"length":"1","repeat":"00"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' 'must declare a positive BlockLength' decryption; \
	assert_gcm_reject "gcm invalid decryption case carrying decoded" '{"cases":[{"id":"a","valid":false,"decoded":{"length":"17","repeat":"00"},"input":{"file":"missing.ags1","key":"000102030405060708090A0B0C0D0E0F","aad_prefix":"","file_length":"53"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#s"}]}' 'False schema does not allow' decryption; \
	assert_partition_transform_accept "well-formed partition transform" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[34,null]},"decoded":{"result_types":["int"],"values":[79,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_accept "computed bucket value" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[null,34]},"decoded":{"result_types":["int"],"values":[null,79]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' bucket; \
	assert_partition_transform_reject "incorrect bucket value" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[null,34]},"decoded":{"result_types":["int"],"values":[null,78]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected 79, found 78' bucket; \
	assert_partition_transform_reject "unknown partition transform" '{"cases":[{"id":"a","valid":true,"input":{"transform":"mystery","source_type":"int","values":[1,null]},"decoded":{"result_types":["int"],"values":[1,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "unsupported transform source pair" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[10]","source_type":"boolean","values":[true,null]},"decoded":{"result_types":["int"],"values":[1,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "unequal partition transform value lengths" '{"cases":[{"id":"a","valid":true,"input":{"transform":"identity","source_type":"int","values":[1,null]},"decoded":{"result_types":["int"],"values":[1]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "partition transform without null input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"identity","source_type":"int","values":[1]},"decoded":{"result_types":["int"],"values":[1]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "partition transform null propagation mismatch" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[10]","source_type":"int","values":[null]},"decoded":{"result_types":["int"],"values":[0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "wrong bucket result type" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[10]","source_type":"long","values":["1",null]},"decoded":{"result_types":["long"],"values":[1,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "wrong day result type" '{"cases":[{"id":"a","valid":true,"input":{"transform":"day","source_type":"date","values":["1970-01-01",null]},"decoded":{"result_types":["int"],"values":["1970-01-01",null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "identity value mismatch" '{"cases":[{"id":"a","valid":true,"input":{"transform":"identity","source_type":"string","values":["a",null]},"decoded":{"result_types":["string"],"values":["b",null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "void missing an allowed result type" '{"cases":[{"id":"a","valid":true,"input":{"transform":"void","source_type":"string","values":["a",null]},"decoded":{"result_types":["int"],"values":[null,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	assert_partition_transform_reject "object in partition transform result types" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[34,null]},"decoded":{"result_types":["int",{}],"values":[79,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/decoded/result_types/1'; \
	assert_partition_transform_reject "nested list in partition transform result types" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[34,null]},"decoded":{"result_types":[[]],"values":[79,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/decoded/result_types/0'; \
	assert_partition_transform_reject "zero truncate width" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[0]","source_type":"int","values":[null,34]},"decoded":{"result_types":["int"],"values":[null,34]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/transform' truncate; \
	assert_partition_transform_reject "zero bucket count outside bucket directory" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[0]","source_type":"int","values":[null,34]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/transform'; \
	assert_partition_transform_reject "bucket value checked outside bucket directory" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[null,34]},"decoded":{"result_types":["int"],"values":[null,78]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected 79, found 78'; \
	assert_partition_transform_accept "computed truncate value" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]","source_type":"int","values":[null,-1]},"decoded":{"result_types":["int"],"values":[null,-10]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' truncate; \
	assert_partition_transform_accept "computed pre-epoch hour value" '{"cases":[{"id":"a","valid":true,"input":{"transform":"hour","source_type":"timestamp","values":[null,"1969-12-31T22:59:59.999999"]},"decoded":{"result_types":["int"],"values":[null,-2]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' hour; \
	assert_partition_transform_reject "truncate int remainder toward zero" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]","source_type":"int","values":[null,-1]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected -10, found 0' truncate; \
	assert_partition_transform_reject "truncate long remainder toward zero" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]","source_type":"long","values":[null,"-1"]},"decoded":{"result_types":["long"],"values":[null,"0"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected "-10", found "0"' truncate; \
	assert_partition_transform_reject "truncate decimal losing its scale" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]","source_type":"decimal(9, 2)","values":[null,"-0.05"]},"decoded":{"result_types":["decimal(9, 2)"],"values":[null,"-0.1"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected "-0.10", found "-0.1"' truncate; \
	assert_partition_transform_reject "truncate string counting UTF-8 bytes" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[3]","source_type":"string","values":[null,"a\ud83d\ude00bcd"]},"decoded":{"result_types":["string"],"values":[null,"a"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/decoded/values/1' truncate; \
	assert_partition_transform_reject "truncate binary longer than its width" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[2]","source_type":"binary","values":[null,"000102"]},"decoded":{"result_types":["binary"],"values":[null,"000102"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected "0001", found "000102"' truncate; \
	assert_partition_transform_reject "truncate decimal overflow" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]","source_type":"decimal(9, 2)","values":[null,"-9999999.99"]},"decoded":{"result_types":["decimal(9, 2)"],"values":[null,"-10000000.00"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'does not settle decimal overflow' truncate; \
	assert_partition_transform_reject "truncate with a trailing newline in the transform" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]\n","source_type":"int","values":[null,1]},"decoded":{"result_types":["int"],"values":[null,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'malformed transform' truncate; \
	assert_partition_transform_reject "truncate int overflow" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[10]","source_type":"int","values":[null,-2147483648]},"decoded":{"result_types":["int"],"values":[null,-2147483650]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'does not settle integer overflow' truncate; \
	assert_partition_transform_reject "truncate string with a lone surrogate" '{"cases":[{"id":"a","valid":true,"input":{"transform":"truncate[3]","source_type":"string","values":[null,"\ud83d"]},"decoded":{"result_types":["string"],"values":[null,"\ud83d"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'string must hold Unicode scalar values' truncate; \
	assert_partition_transform_reject "pre-epoch year toward zero" '{"cases":[{"id":"a","valid":true,"input":{"transform":"year","source_type":"date","values":[null,"1968-12-31"]},"decoded":{"result_types":["int"],"values":[null,-1]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected -2, found -1' year; \
	assert_partition_transform_reject "pre-epoch month toward zero" '{"cases":[{"id":"a","valid":true,"input":{"transform":"month","source_type":"date","values":[null,"1968-12-31"]},"decoded":{"result_types":["int"],"values":[null,-12]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected -13, found -12' month; \
	assert_partition_transform_reject "pre-epoch day toward zero" '{"cases":[{"id":"a","valid":true,"input":{"transform":"day","source_type":"timestamp","values":[null,"1968-12-31T23:59:59.999999"]},"decoded":{"result_types":["date"],"values":[null,"1969-01-01"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected "1968-12-31", found "1969-01-01"' day; \
	assert_partition_transform_reject "pre-epoch hour toward zero" '{"cases":[{"id":"a","valid":true,"input":{"transform":"hour","source_type":"timestamp_ns","values":[null,"1969-12-31T22:59:59.999999999"]},"decoded":{"result_types":["int"],"values":[null,-1]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected -2, found -1' hour; \
	assert_partition_transform_reject "timestamptz input without a zone" '{"cases":[{"id":"a","valid":true,"input":{"transform":"year","source_type":"timestamptz","values":[null,"1970-01-01T00:00:00"]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'timestamp zone must match source type' year; \
	assert_partition_transform_reject "temporal value checked outside its directory" '{"cases":[{"id":"a","valid":true,"input":{"transform":"month","source_type":"date","values":[null,"1969-01-01"]},"decoded":{"result_types":["int"],"values":[null,-11]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'expected -12, found -11'; \
	assert_partition_transform_reject "fractional int bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[null,34.5]},"decoded":{"result_types":["int"],"values":[null,79]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "boolean int bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"int","values":[null,true]},"decoded":{"result_types":["int"],"values":[null,79]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "number long bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"long","values":[null,34]},"decoded":{"result_types":["int"],"values":[null,79]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "wrong decimal scale" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"decimal(9, 2)","values":[null,"14.2"]},"decoded":{"result_types":["int"],"values":[null,59]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string decimal bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"decimal(9, 2)","values":[null,14.2]},"decoded":{"result_types":["int"],"values":[null,59]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"string","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string date bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"date","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string time bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"time","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string timestamp bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"timestamp","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string uuid bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"uuid","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string binary bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"binary","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "lowercase binary bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"binary","values":[null,"00ff"]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "non-string fixed bucket input" '{"cases":[{"id":"a","valid":true,"input":{"transform":"bucket[100]","source_type":"fixed[4]","values":[null,5]},"decoded":{"result_types":["int"],"values":[null,0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}' 'cases/0/input/values/1' bucket; \
	assert_partition_transform_reject "partition transform misspelled field" '{"cases":[{"id":"a","valid":true,"input":{"transform":"identity","source-type":"int","values":[1,null]},"decoded":{"result_types":["int"],"values":[1,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'

license: ## Check ASF license headers with Apache RAT
	dev/check-license

check: lint validate selftest license ## Run all checks

clean: ## Remove .venv and node_modules
	rm -rf $(VENV) node_modules
