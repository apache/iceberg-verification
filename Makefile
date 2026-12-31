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
FIXTURES := "table-spec/**/cases.json"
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
	assert_partition_transform_reject "partition transform misspelled field" '{"cases":[{"id":"a","valid":true,"input":{"transform":"identity","source-type":"int","values":[1,null]},"decoded":{"result_types":["int"],"values":[1,null]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/spec.md#x"}]}'; \
	run_single_value_validator() { \
	  d="$$(mktemp -d)"; \
	  mkdir -p "$$d/table-spec/single-value-$${2:-binary}-serialization/$${2:-binary}"; \
	  printf '%s' "$$1" > "$$d/table-spec/single-value-$${2:-binary}-serialization/$${2:-binary}/cases.json"; \
	  rc=0; out="$$($(VENV_PYTHON) dev/validate-fixtures.py "$$d" 2>&1)" || rc=$$?; \
	  rm -rf "$$d"; \
	}; \
	assert_single_value_accept() { \
	  run_single_value_validator "$$2" "$${3:-binary}"; \
	  if [ "$$rc" -ne 0 ]; then \
	    echo "FAILED: validator rejected a well-formed fixture ($$1)"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: accepted ($$1)"; \
	}; \
	assert_single_value_reject() { \
	  run_single_value_validator "$$2" "$${4:-binary}"; \
	  if [ "$$rc" -ne 1 ] || ! grep -q '^FAILED: ' <<< "$$out"; then \
	    echo "FAILED: validator did not reject a malformed fixture ($$1), exit code $$rc"; echo "$$out"; exit 1; \
	  fi; \
	  if [ -n "$$3" ] && ! grep -Fq "$$3" <<< "$$out"; then \
	    echo "FAILED: validator report did not contain '$$3' ($$1)"; echo "$$out"; exit 1; \
	  fi; \
	  echo "ok: rejected ($$1)"; \
	}; \
	assert_single_value_accept "well-formed binary case" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","bytes":"22000000"},"decoded":{"value":34},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' binary; \
	assert_single_value_accept "well-formed json case" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","json":"true"},"decoded":{"value":true},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_accept "boolean false byte" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":"00"},"decoded":{"value":false},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' binary; \
	assert_single_value_accept "boolean true nonzero byte" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":"FF"},"decoded":{"value":true},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' binary; \
	assert_single_value_reject "boolean true with zero byte" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":"00"},"decoded":{"value":true},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' '0x00 decodes to false' binary; \
	assert_single_value_reject "boolean false with nonzero byte" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":"01"},"decoded":{"value":false},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' '0x00 decodes to false' binary; \
	assert_single_value_reject "boolean empty byte sequence" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":""},"decoded":{"value":false},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'boolean must be exactly one byte' binary; \
	assert_single_value_reject "boolean two bytes" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":"0001"},"decoded":{"value":true},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'boolean must be exactly one byte' binary; \
	assert_single_value_reject "nested type in binary fixture" '{"cases":[{"id":"a","valid":true,"input":{"type":{"type":"list","element-id":1,"element-required":true,"element":"int"},"bytes":"00"},"decoded":{"value":[0]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'binary type must be a string' binary; \
	assert_single_value_reject "decimal negative zero scale in binary fixture" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -0)","bytes":"01"},"decoded":{"value":"1"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'not valid under any of the given schemas' binary; \
	assert_single_value_reject "decimal negative zero scale in json fixture" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -0)","json":"\"1\""},"decoded":{"value":"1"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'not valid under any of the given schemas' json; \
	assert_single_value_accept "negative-scale decimal zero" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -20)","json":"\"0E+20\""},"decoded":{"value":"0E+20"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_accept "lowercase negative-scale decimal exponent" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -20)","json":"\"2e+20\""},"decoded":{"value":"2E+20"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_accept "zero-padded negative-scale decimal" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -20)","json":"\"02e+020\""},"decoded":{"value":"2E+20"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_reject "over-precision negative-scale decimal asserted valid" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -20)","json":"\"12E+20\""},"decoded":{"value":"12E+20"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'decimal must fit precision 1' json; \
	assert_single_value_reject "precision alone is not a must-backed rejection" '{"cases":[{"id":"a","valid":false,"input":{"type":"decimal(1, -20)","json":"\"12E+20\""},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'not required by a must clause' json; \
	assert_single_value_reject "lowercase exponent is not a must-backed rejection" '{"cases":[{"id":"a","valid":false,"input":{"type":"decimal(1, -20)","json":"\"2e+20\""},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'not required by a must clause' json; \
	assert_single_value_reject "int decoded as float" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","json":"1"},"decoded":{"value":1.0},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'expected 1, found 1.0' json; \
	assert_single_value_accept "whole-valued float written as an integer" '{"cases":[{"id":"a","valid":true,"input":{"type":"float","json":"1.0"},"decoded":{"value":1},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_reject "positive zero decoded as negative zero" '{"cases":[{"id":"a","valid":true,"input":{"type":"float","json":"0.0"},"decoded":{"value":-0.0},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'expected 0.0, found -0.0' json; \
	assert_single_value_reject "float rounds down to negative zero" '{"cases":[{"id":"a","valid":true,"input":{"type":"float","json":"-1e-50"},"decoded":{"value":-0.0},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'float must not be negative zero' json; \
	assert_single_value_reject "wrong int byte order" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","bytes":"00000022"},"decoded":{"value":34},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'expected "22000000", found "00000022"' binary; \
	assert_single_value_reject "decimal padded to two bytes" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(9, 2)","bytes":"0001"},"decoded":{"value":"0.01"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'expected "01", found "0001"' binary; \
	assert_single_value_reject "uuid little-endian" '{"cases":[{"id":"a","valid":true,"input":{"type":"uuid","bytes":"093E9CF77C67BD4BA4793F349CB785E7"},"decoded":{"value":"f79c3e09-677c-4bbd-a479-3f349cb785e7"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'expected "F79C3E09677C4BBDA4793F349CB785E7", found "093E9CF77C67BD4BA4793F349CB785E7"' binary; \
	assert_single_value_reject "long written as a number" '{"cases":[{"id":"a","valid":true,"input":{"type":"long","bytes":"2200000000000000"},"decoded":{"value":34},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'long must be a decimal string' binary; \
	assert_single_value_reject "lowercase hex" '{"cases":[{"id":"a","valid":true,"input":{"type":"binary","bytes":"00ff"},"decoded":{"value":"00FF"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'cases/0/input/bytes' binary; \
	assert_single_value_reject "valid:false in binary" '{"cases":[{"id":"a","valid":false,"input":{"type":"int","bytes":"22000000"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'binary cases must assert a valid serialization' binary; \
	assert_single_value_reject "NaN float" '{"cases":[{"id":"a","valid":true,"input":{"type":"float","bytes":"00000000"},"decoded":{"value":NaN},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'float must not be NaN' binary; \
	assert_single_value_reject "unknown input property" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","bytes":"22000000","extra":1},"decoded":{"value":34},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'extra' binary; \
	assert_single_value_accept "zoned json timestamp decodes to Z" '{"cases":[{"id":"a","valid":true,"input":{"type":"timestamptz","json":"\"2017-11-16T22:31:08.123456+00:00\""},"decoded":{"value":"2017-11-16T22:31:08.123456Z"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_reject "binary case without input.bytes" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","json":"34"},"decoded":{"value":34},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'a binary case must assert input.bytes' binary; \
	assert_single_value_reject "json case without input.json" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","bytes":"22000000"},"decoded":{"value":34},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'a json case must assert input.json' json; \
	assert_single_value_reject "list descriptor without element" '{"cases":[{"id":"a","valid":true,"input":{"type":{"type":"list"},"json":"[1]"},"decoded":{"value":["1"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' '' json; \
	assert_single_value_reject "binary negative-scale decimal" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(1, -20)","bytes":"01"},"decoded":{"value":"2E+20"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'negative scale is unsupported' binary; \
	assert_single_value_reject "boolean where an int is expected" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","json":"1"},"decoded":{"value":true},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'expected 1, found true' json; \
	assert_single_value_reject "positive-scale decimal string without its scale" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(4, 2)","json":"\"14.2\""},"decoded":{"value":"14.2"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'scale-preserving' json; \
	assert_single_value_reject "timestamp with an offset nested in a list" '{"cases":[{"id":"a","valid":true,"input":{"type":{"type":"list","element-id":2,"element-required":true,"element":"timestamp"},"json":"[\"2017-11-16T22:31:08.123456+00:00\"]"},"decoded":{"value":["2017-11-16T22:31:08.123456+00:00"]},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'timestamp must not include a zone offset' json; \
	assert_single_value_reject "double rounds an integer literal" '{"cases":[{"id":"a","valid":true,"input":{"type":"double","bytes":"0000000000004043"},"decoded":{"value":9007199254740993},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'does not round-trip' binary; \
	assert_single_value_reject "int above 32 bits in json" '{"cases":[{"id":"a","valid":true,"input":{"type":"int","json":"2147483648"},"decoded":{"value":2147483648},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'int must fit 32 bits' json; \
	assert_single_value_reject "date outside the calendar" '{"cases":[{"id":"a","valid":true,"input":{"type":"date","json":"\"2017-02-30\""},"decoded":{"value":"2017-02-30"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'date must be a valid calendar date' json; \
	assert_single_value_reject "date that is not ISO" '{"cases":[{"id":"a","valid":true,"input":{"type":"date","json":"\"not-a-date\""},"decoded":{"value":"not-a-date"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'date must use YYYY-MM-DD' json; \
	assert_single_value_reject "timestamp with nanoseconds in a microsecond type" '{"cases":[{"id":"a","valid":true,"input":{"type":"timestamp","json":"\"2017-11-16T22:31:08.123456789\""},"decoded":{"value":"2017-11-16T22:31:08.123456789"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'timestamp exceeds source type precision' json; \
	assert_single_value_reject "fixed[4] json shorter than its length" '{"cases":[{"id":"a","valid":true,"input":{"type":"fixed[4]","json":"\"00\""},"decoded":{"value":"00"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'fixed value must match its declared byte length' json; \
	assert_single_value_reject "float overflowing binary32" '{"cases":[{"id":"a","valid":true,"input":{"type":"float","json":"1e39"},"decoded":{"value":1e39},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'float must fit binary32' json; \
	assert_single_value_accept "float rounds through binary32" '{"cases":[{"id":"a","valid":true,"input":{"type":"float","json":"1.00000001"},"decoded":{"value":1.0},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_reject "map with unequal keys and values" '{"cases":[{"id":"a","valid":true,"input":{"type":{"type":"map","key-id":3,"key":"string","value-id":4,"value-required":true,"value":"int"},"json":"{\"keys\": [\"a\", \"b\"], \"values\": [1]}"},"decoded":{"value":{"keys":["a","b"],"values":[1]}},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'map keys and values must have equal lengths' json; \
	assert_single_value_accept "map entries in a different order" '{"cases":[{"id":"a","valid":true,"input":{"type":{"type":"map","key-id":3,"key":"string","value-id":4,"value-required":true,"value":"int"},"json":"{\"keys\": [\"a\", \"b\"], \"values\": [1, 2]}"},"decoded":{"value":{"keys":["b","a"],"values":[2,1]}},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' json; \
	assert_single_value_reject "map with keys and values sorted independently" '{"cases":[{"id":"a","valid":true,"input":{"type":{"type":"map","key-id":3,"key":"string","value-id":4,"value-required":true,"value":"int"},"json":"{\"keys\": [\"a\", \"b\"], \"values\": [1, 2]}"},"decoded":{"value":{"keys":["b","a"],"values":[1,2]}},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'decoded/value' json; \
	assert_single_value_reject "valid timestamptz with a Z suffix" '{"cases":[{"id":"a","valid":true,"input":{"type":"timestamptz","json":"\"2017-11-16T22:31:08.123456Z\""},"decoded":{"value":"2017-11-16T22:31:08.123456Z"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'Z suffix is not settled' json; \
	assert_single_value_reject "rejection of a timestamptz with a Z suffix" '{"cases":[{"id":"a","valid":false,"input":{"type":"timestamptz","json":"\"2017-11-16T22:31:08.123456Z\""},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'not required by a must clause' json; \
	assert_single_value_reject "decimal type with a trailing newline" '{"cases":[{"id":"a","valid":true,"input":{"type":"decimal(4, 2)\n","json":"\"14.20\""},"decoded":{"value":"14.20"},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"}]}' 'is not valid under any of the given schemas' json; \
	assert_single_value_reject "boolean bytes with a trailing newline" '{"cases":[{"id":"a","valid":true,"input":{"type":"boolean","bytes":"FF\n"},"decoded":{"value":true},"clause":"c","spec_ref":"https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"}]}' 'does not match' binary

license: ## Check ASF license headers with Apache RAT
	dev/check-license

check: lint validate selftest license ## Run all checks

clean: ## Remove .venv and node_modules
	rm -rf $(VENV) node_modules
