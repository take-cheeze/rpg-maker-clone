#!/usr/bin/env bash

# mruby-rpgu2u's unit tests (test/rpgu2u_test.rb) on nfcxx's mrbbc: the data
# layer (json.rb, data.rb) and the tests, with a minimal assert shim, compiled
# as one program by mrbbc-run (MRBBC_RUN=mrbbc: a refusal fails, there is no
# CRuby fallback). Needs QBE (nfcxx's scripts/setup-qbe.sh, or QBE=path).
#
# Usage: ./scripts/rpgu2u/mrbbc_unit_check.bash

set -eu -o pipefail

cd "$(dirname "$0")/../.."

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
program="${work}/rpgu2u_test.rb"
{
    cat <<'RUBY'
$u2u_ok = 0
$u2u_fail = 0
class U2uAssertFail < StandardError; end
def assert(name = nil)
  yield
  $u2u_ok += 1
rescue StandardError => e
  $u2u_fail += 1
  puts "FAIL #{name}: #{e.class}: #{e.message}"
end
def assert_equal(exp, act, msg = nil)
  raise U2uAssertFail, "expected #{exp.inspect}, got #{act.inspect}" unless exp == act
end
def assert_true(v)
  assert_equal(true, v)
end
def assert_false(v)
  assert_equal(false, v)
end
def assert_raise(klass)
  yield
rescue klass
  return
else
  raise U2uAssertFail, "expected #{klass} to be raised"
end
RUBY
    cat mruby-rpgu2u/mrblib/json.rb mruby-rpgu2u/mrblib/data.rb mruby-rpgu2u/test/rpgu2u_test.rb
    echo 'puts "rpgu2u on mrbbc: #{$u2u_ok} ok, #{$u2u_fail} failed"'
    echo 'exit($u2u_fail == 0 && $u2u_ok > 0)'
} >"${program}"

if ! MRBBC_RUN=mrbbc MRBBC_RUN_CACHE="${work}/cache" 3rd/nfcxx/scripts/mrbbc-run "${program}" ; then
    # the cache goes with ${work}: show why the build or the run failed
    tail -n 40 "${work}"/cache/*/build.log 2>/dev/null || true
    exit 1
fi
