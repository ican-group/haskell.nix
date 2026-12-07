"""Split a devx shell's closure into layers and write index.json.

Run by bundle.nix with __structuredAttrs, so .attrs.json has:
  layers:  [{name, parents, marker}] in import order (parents first)
  envScript: the `devx` script's store path
  graph-<layer>: exportReferencesGraph of each layer's marker (and of the
           env script, as graph-env): lists of {path, references, narSize}
  meta:    {system, shell, compiler, ...} copied into index.json
  limits:  {maxEnvLayerNarSize, forbidden: [store paths]}

A layer holds every path in its marker's closure that is not in the closure
of one of its ancestors.  Its paths are listed dependencies first, as
`nix-store --import` needs.  Its key is a hash of the system and the sorted
paths: two layers with the same key are the same, whatever bytes
`nix-store --export` writes for them.
"""
import hashlib
import json
import os
import sys

attrs = json.load(open(os.environ["NIX_ATTRS_JSON_FILE"]))
out = attrs["outputs"]["out"]
meta = attrs["meta_"]
limits = attrs["limits"]

layers = attrs["layers"] + [{"name": "env", "parents": [l["name"] for l in attrs["layers"]], "marker": attrs["envScript"]}]
by_name = {l["name"]: l for l in layers}

info = {}
closure_of = {}
for layer in layers:
    graph = attrs["graph-" + layer["name"]]
    closure_of[layer["name"]] = {entry["path"] for entry in graph}
    for entry in graph:
        info[entry["path"]] = entry


def ancestors(name):
    seen = []
    todo = list(by_name[name]["parents"])
    while todo:
        n = todo.pop()
        if n not in seen:
            seen.append(n)
            todo.extend(by_name[n]["parents"])
    return seen


def topo(paths):
    """Dependencies first; ties broken by path so the order is stable."""
    result, done = [], set()

    def visit(p, stack):
        if p in done:
            return
        if p in stack:
            raise SystemExit("reference cycle at " + p)
        stack.add(p)
        for r in sorted(info[p]["references"]):
            if r in paths and r != p:
                visit(r, stack)
        stack.discard(p)
        done.add(p)
        result.append(p)

    for p in sorted(paths):
        visit(p, set())
    return result


index_layers = []
failures = []
for layer in layers:
    name = layer["name"]
    inherited = set().union(*[closure_of[a] for a in ancestors(name)]) if layer["parents"] else set()
    members = closure_of[name] - inherited
    paths = topo(members)
    nar_size = sum(info[p]["narSize"] for p in paths)
    key = hashlib.sha256(("v1\n" + meta["system"] + "\n" + "\n".join(sorted(paths))).encode()).hexdigest()
    index_layers.append({
        "name": name,
        "parents": layer["parents"],
        "marker": layer["marker"],
        "key": key,
        "narSize": nar_size,
        "paths": paths,
    })
    print(f"layer {name}: {len(paths)} paths, {nar_size / 2**20:.1f} MiB, key {key[:16]}")

env = index_layers[-1]
if env["narSize"] > limits["maxEnvLayerNarSize"]:
    biggest = sorted(env["paths"], key=lambda p: -info[p]["narSize"])[:10]
    failures.append("env layer is %.1f MiB; biggest paths: %s" % (env["narSize"] / 2**20, ", ".join(biggest)))

everything = set().union(*closure_of.values())
for p in limits["forbidden"]:
    if p in everything:
        failures.append("the shell refers to " + p + " (a full GHC output)")

# Sibling layers (same parents) should not share paths: a shared path is
# downloaded twice.  Report it; it is not an error.
overlaps = []
for i, a in enumerate(index_layers):
    for b in index_layers[i + 1:]:
        both = set(a["paths"]) & set(b["paths"])
        if both:
            size = sum(info[p]["narSize"] for p in both)
            overlaps.append({"layers": [a["name"], b["name"]], "paths": len(both), "narSize": size})
            print(f"overlap {a['name']}/{b['name']}: {len(both)} paths, {size / 2**20:.1f} MiB")

os.makedirs(out + "/nix-support", exist_ok=True)
with open(out + "/index.json", "w") as f:
    json.dump(dict(meta, version=1, env=attrs["envScript"], layers=index_layers, overlaps=overlaps), f, indent=1)
with open(out + "/nix-support/hydra-build-products", "w") as f:
    f.write("file index " + out + "/index.json\n")

if failures:
    for msg in failures:
        print("error: " + msg, file=sys.stderr)
    sys.exit(1)
