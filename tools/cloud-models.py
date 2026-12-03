#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Reads the published API models of one service and writes the table of
# that service in the format ztcl-cloud-table 1 (docs/dev/cloud-table.md).
#
#     python3 -I tools/cloud-models.py FOLDER SERVICE > OUT.tbl
#
# FOLDER has service-2.json and, when the service has them,
# paginators-1.json and waiters-2.json, as botocore publishes them. SERVICE
# is the short name of the service in ztcl, such as ec2. The tool writes
# the table to standard output and each warning to standard error.
#
# The table is UTF-8 text with one record on each line. The fields of a
# record are separated by one space. A value escapes %, space, tab,
# newline, and = as %25, %20, %09, %0A, and %3D. The first records are
#
#     ztcl-cloud-table 1
#     provider aws
#     service NAME protocol=P version=V prefix=E sign=v4 signname=S target=T json=J xmlns=X
#
# Then comes one "op NAME METHOD URI in=SHAPE out=SHAPE wrap=W" for each
# operation, with " root=R" when the input has a locationName, sorted by
# name. Then comes one "shape" record for each shape that an operation
# reaches, sorted by name, each with its member records in the order of the
# model. Then comes one "page" record for each paginator that the table
# can use, sorted by operation, and one "wait" record for each waiter that
# the table can use, sorted by name, each with its acceptor records. A
# paginator with a list token or result, or with no operation, and a waiter
# with a path argument outside the path form are left out with a warning.
# The documentation text of the model is never written.

import json
import os
import re
import sys

USAGE = "usage: cloud-models.py FOLDER SERVICE"
PATH_ARG = re.compile(r"^[A-Za-z0-9_]+(\[\])?(\.[A-Za-z0-9_]+(\[\])?)*$")


def esc(value):
    """Escapes one value of the table."""
    if not isinstance(value, str):
        value = str(value)
    return (value.replace("%", "%25")
                 .replace(" ", "%20")
                 .replace("\t", "%09")
                 .replace("\n", "%0A")
                 .replace("=", "%3D"))


def byte_key(text):
    return text.encode("utf-8")


def warn(message):
    sys.stderr.write("cloud-models: %s\n" % message)


def fail(path, message):
    sys.stderr.write("cloud-models: %s: %s\n" % (path, message))
    sys.exit(1)


def load(path, required):
    """Reads one JSON file. An optional file that is absent gives None."""
    if not required and not os.path.exists(path):
        return None
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except OSError as exc:
        fail(path, exc.strerror or str(exc))
    except ValueError as exc:
        fail(path, "not JSON: %s" % getattr(exc, "msg", exc))


def cap_first(text):
    return text[:1].upper() + text[1:]


def number_text(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        if value.is_integer():
            return str(int(value))
        return repr(value)
    return str(value)


def member_record(name, member, required, protocol):
    shape = member.get("shape", "-")
    if protocol == "ec2":
        if "queryName" in member:
            in_name = member["queryName"]
        elif "locationName" in member:
            in_name = cap_first(member["locationName"])
        else:
            in_name = name
    else:
        in_name = member.get("locationName", name)
    out_name = member.get("locationName", name)
    parts = ["m", esc(name), esc(shape)]
    if in_name != name:
        parts.append("in=" + esc(in_name))
    if out_name != name:
        parts.append("out=" + esc(out_name))
    if "location" in member:
        parts.append("loc=" + esc(member["location"]))
    if name in required:
        parts.append("req")
    if member.get("flattened"):
        parts.append("flat")
    if member.get("xmlAttribute"):
        parts.append("attr")
    return " ".join(parts)


def shape_records(name, shape, protocol):
    """The records of one shape: its own line, then its member lines."""
    kind = shape.get("type", "-")
    if kind == "structure":
        line = "shape %s structure" % esc(name)
        if "payload" in shape:
            line += " payload=" + esc(shape["payload"])
        lines = [line]
        required = shape.get("required") or []
        for member_name, member in (shape.get("members") or {}).items():
            lines.append(member_record(member_name, member, required, protocol))
        return lines
    if kind == "list":
        member = shape.get("member") or {}
        line = "shape %s list %s" % (esc(name), esc(member.get("shape", "-")))
        if "locationName" in member:
            line += " m=" + esc(member["locationName"])
        if member.get("flattened"):
            line += " flat"
        return [line]
    if kind == "map":
        key = shape.get("key") or {}
        value = shape.get("value") or {}
        line = "shape %s map %s %s" % (
            esc(name), esc(key.get("shape", "-")), esc(value.get("shape", "-")))
        if "locationName" in key:
            line += " k=" + esc(key["locationName"])
        if "locationName" in value:
            line += " v=" + esc(value["locationName"])
        if shape.get("flattened"):
            line += " flat"
        return [line]
    line = "shape %s %s" % (esc(name), esc(kind))
    if "timestampFormat" in shape:
        line += " ts=" + esc(shape["timestampFormat"])
    return [line]


def main():
    if len(sys.argv) != 3:
        sys.stderr.write(USAGE + "\n")
        return 2
    folder, service = sys.argv[1], sys.argv[2]
    service_path = os.path.join(folder, "service-2.json")
    model = load(service_path, required=True)
    metadata = model.get("metadata") if isinstance(model, dict) else None
    protocol = metadata.get("protocol") if isinstance(metadata, dict) else None
    if not protocol:
        fail(service_path, "no metadata.protocol")

    operations = model.get("operations") or {}
    shapes = model.get("shapes") or {}
    endpoint = metadata.get("endpointPrefix", "-")
    signname = metadata["signingName"] if "signingName" in metadata else endpoint

    lines = [
        "ztcl-cloud-table 1",
        "provider aws",
        "service %s protocol=%s version=%s prefix=%s sign=v4 signname=%s "
        "target=%s json=%s xmlns=%s" % (
            esc(service),
            esc(protocol),
            esc(metadata.get("apiVersion", "-")),
            esc(endpoint),
            esc(signname),
            esc(metadata["targetPrefix"] if "targetPrefix" in metadata else "-"),
            esc(metadata["jsonVersion"] if "jsonVersion" in metadata else "-"),
            esc(metadata["xmlNamespace"] if "xmlNamespace" in metadata else "-"),
        ),
    ]

    for name in sorted(operations, key=byte_key):
        operation = operations[name] or {}
        http = operation.get("http") or {}
        inputs = operation.get("input") or {}
        outputs = operation.get("output") or {}
        line = "op %s %s %s in=%s out=%s wrap=%s" % (
            esc(name),
            esc(http.get("method", "-")),
            esc(http.get("requestUri", "-")),
            esc(inputs.get("shape", "-")),
            esc(outputs.get("shape", "-")),
            esc(outputs["resultWrapper"] if "resultWrapper" in outputs else "-"),
        )
        if "locationName" in inputs:
            line += " root=" + esc(inputs["locationName"])
        lines.append(line)

    reached = set()

    def reach(name):
        if name in reached or name not in shapes:
            return
        reached.add(name)
        shape = shapes[name] or {}
        kind = shape.get("type")
        if kind == "structure":
            members = (shape.get("members") or {}).values()
            for member in members:
                if "shape" in member:
                    reach(member["shape"])
        elif kind == "list":
            member = shape.get("member") or {}
            if "shape" in member:
                reach(member["shape"])
        elif kind == "map":
            for part in ("key", "value"):
                member = shape.get(part) or {}
                if "shape" in member:
                    reach(member["shape"])

    for operation in operations.values():
        for part in ("input", "output"):
            endpoint_shape = (operation.get(part) or {}).get("shape")
            if endpoint_shape:
                reach(endpoint_shape)

    for name in sorted(reached, key=byte_key):
        lines.extend(shape_records(name, shapes[name] or {}, protocol))

    paginators_path = os.path.join(folder, "paginators-1.json")
    paginators_model = load(paginators_path, required=False)
    pagination = (paginators_model.get("pagination") or {}) \
        if isinstance(paginators_model, dict) else {}
    for name in sorted(pagination, key=byte_key):
        paginator = pagination[name] or {}
        tokens = [paginator.get("input_token"),
                  paginator.get("output_token"),
                  paginator.get("result_key")]
        if name not in operations or any(isinstance(t, list) for t in tokens):
            warn("skip the pages of %s" % name)
            continue
        limit = paginator.get("limit_key")
        result = paginator.get("result_key")
        lines.append("page %s in=%s out=%s limit=%s result=%s" % (
            esc(name),
            esc(tokens[0] if tokens[0] is not None else "-"),
            esc(tokens[1] if tokens[1] is not None else "-"),
            esc(limit if limit is not None else "-"),
            esc(result if result is not None else "-"),
        ))

    waiters_path = os.path.join(folder, "waiters-2.json")
    waiters_model = load(waiters_path, required=False)
    waiters = (waiters_model.get("waiters") or {}) \
        if isinstance(waiters_model, dict) else {}
    for name in sorted(waiters, key=byte_key):
        waiter = waiters[name] or {}
        acceptors = waiter.get("acceptors") or []
        bad = False
        for acceptor in acceptors:
            if acceptor.get("matcher") in ("path", "pathAll", "pathAny"):
                argument = acceptor.get("argument", "")
                if not PATH_ARG.fullmatch(argument):
                    bad = True
                    break
        if bad:
            warn("skip the waiter %s" % name)
            continue
        lines.append("wait %s op=%s delay=%s max=%s" % (
            esc(name),
            esc(waiter.get("operation", "-")),
            number_text(waiter.get("delay", "-")),
            number_text(waiter.get("maxAttempts", "-")),
        ))
        for acceptor in acceptors:
            matcher = acceptor.get("matcher", "-")
            if matcher in ("status", "error"):
                argument = "-"
            else:
                argument = acceptor.get("argument", "-")
            lines.append("a %s %s %s %s" % (
                esc(acceptor.get("state", "-")),
                esc(matcher),
                esc(argument),
                esc(number_text(acceptor.get("expected", "-"))),
            ))

    sys.stdout.buffer.write(("\n".join(lines) + "\n").encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main())