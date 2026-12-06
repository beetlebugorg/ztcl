#!/bin/sh
# Checks tools/cloud-models.tcl (issue #1341): the table of the fixture
# equals tools/cloud-models/fixture/ec2.tbl, two runs give the same bytes,
# the exit codes of a wrong command line and bad files, the root= and the
# escapes of a value, and that a folder with only service-2.json gives no
# page and no wait record.
#
#   tests/cloud-models.sh
#
# The test is offline: it reads only the fixture and its own temporary
# files.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tool=$root/tools/cloud-models.tcl
ztcl=${ZTCL:-$root/zig-out/bin/ztcl}
fixture=$root/tools/cloud-models/fixture
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

"$ztcl" --allow file,channels --tclsh "$tool" "$fixture" ec2 > "$tmp/ec2.tbl" 2> "$tmp/ec2.err"
printf 'cloud-models: skip the pages of DescribeOther\ncloud-models: skip the waiter InstanceExists\n' > "$tmp/ec2.want.err"
if cmp -s "$fixture/ec2.tbl" "$tmp/ec2.tbl"; then
    ok "the fixture table"
else
    bad "the fixture table"
    diff -u "$fixture/ec2.tbl" "$tmp/ec2.tbl" || true
fi
if cmp -s "$tmp/ec2.want.err" "$tmp/ec2.err"; then
    ok "the warnings of the fixture"
else
    bad "the warnings of the fixture"
    diff -u "$tmp/ec2.want.err" "$tmp/ec2.err" || true
fi

"$ztcl" --allow file,channels --tclsh "$tool" "$fixture" ec2 > "$tmp/ec2.again.tbl" 2> /dev/null
if cmp -s "$tmp/ec2.tbl" "$tmp/ec2.again.tbl"; then
    ok "two runs give the same bytes"
else
    bad "two runs give the same bytes"
fi

status=0
"$ztcl" --allow file,channels --tclsh "$tool" > "$tmp/noargs.out" 2> "$tmp/noargs.err" || status=$?
if [ "$status" -eq 2 ] && [ "$(cat "$tmp/noargs.err")" = "usage: cloud-models.tcl FOLDER SERVICE" ]; then
    ok "no arguments exits 2 with the usage"
else
    bad "no arguments: status $status, stderr $(cat "$tmp/noargs.err")"
fi

mkdir "$tmp/missing"
status=0
"$ztcl" --allow file,channels --tclsh "$tool" "$tmp/missing" ec2 > "$tmp/missing.out" 2> "$tmp/missing.err" || status=$?
if [ "$status" -eq 1 ]; then
    ok "a folder with no service-2.json exits 1"
else
    bad "a folder with no service-2.json: status $status"
fi

mkdir "$tmp/badjson"
printf '{not json\n' > "$tmp/badjson/service-2.json"
status=0
"$ztcl" --allow file,channels --tclsh "$tool" "$tmp/badjson" ec2 > "$tmp/badjson.out" 2> "$tmp/badjson.err" || status=$?
if [ "$status" -eq 1 ]; then
    ok "a service-2.json that is not JSON exits 1"
else
    bad "a service-2.json that is not JSON: status $status"
fi

mkdir "$tmp/only"
cat > "$tmp/only/service-2.json" <<'JSON'
{
 "metadata":{"apiVersion":"2020-01-01","endpointPrefix":"only","protocol":"rest-xml"},
 "operations":{
  "DoThing":{"http":{"method":"POST","requestUri":"/"},"input":{"shape":"X","locationName":"Root"},"output":{"shape":"Y"}}
 },
 "shapes":{
  "X":{"type":"structure","members":{"Weird":{"shape":"Y","locationName":"a b=c%"}}},
  "Y":{"type":"structure","members":{}}
 }
}
JSON
"$ztcl" --allow file,channels --tclsh "$tool" "$tmp/only" only > "$tmp/only.tbl" 2> "$tmp/only.err"
if grep -qx 'op DoThing POST / in=X out=Y wrap=- root=Root' "$tmp/only.tbl"; then
    ok "root=Root is at the end of the op record"
else
    bad "root=Root is at the end of the op record"
    cat "$tmp/only.tbl"
fi
if grep -qx 'm Weird Y in=a%20b%3Dc%25 out=a%20b%3Dc%25' "$tmp/only.tbl"; then
    ok "a member locationName escapes space, =, and %"
else
    bad "a member locationName escapes space, =, and %"
    cat "$tmp/only.tbl"
fi
if grep -q '^page ' "$tmp/only.tbl" || grep -q '^wait ' "$tmp/only.tbl"; then
    bad "a folder with only service-2.json gives no page and no wait record"
    cat "$tmp/only.tbl"
else
    ok "a folder with only service-2.json gives no page and no wait record"
fi

exit $fail