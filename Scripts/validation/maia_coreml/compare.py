"""Fixed probability gates for the smoke tests and the full native comparison."""
import base64
import json
import math
from pathlib import Path
import subprocess
import sys

import numpy as np


def inputs(row):
    return {
        "tokens": np.frombuffer(base64.b64decode(row["tokens"]), np.float32).reshape(1, 64, 97).copy(),
        "mover": np.array([row["mover"]], np.int32),
        "opponent": np.array([row["opponent"]], np.int32),
    }


def check(name, rows, outputs):
    worst = variation = logit_error = sum_error = 0.0
    wins = failures = 0
    for row, output in zip(rows, outputs, strict=True):
        reference = row["probs"]
        if isinstance(output, dict):  # Swift independently constructs inputs and mask
            assert all(output[k] == row[k] for k in ("tokens", "indices", "mover", "opponent"))
            actual = output["probs"]
        else:
            assert output.shape == (1, 4352) and np.isfinite(output).all()
            expected = np.frombuffer(base64.b64decode(row["logits"]), np.float32)
            logit_error = max(logit_error, float(np.abs(output[0] - expected).max()))
            # Gather only legal entries. Every omitted index has exactly zero mass.
            assert output.dtype == np.float32
            legal = output[0, list(row["indices"].values())]
            weights = np.exp(legal - legal.max())
            actual = dict(zip(row["indices"], (weights / weights.sum()).tolist(), strict=True))
        assert actual.keys() == reference.keys() == row["indices"].keys()
        for dist in (reference, actual):
            assert all(math.isfinite(p) and p >= 0 for p in dist.values())
            sum_error = max(sum_error, abs(math.fsum(dist.values()) - 1))
        errors = [abs(actual[m] - reference[m]) for m in actual]
        tv = math.fsum(errors) / 2
        worst = max(worst, max(errors))
        variation = max(variation, tv)
        failures += max(errors) > 1e-4 or tv > 2e-4
        # Break exact ties by real UCI string on both sides.
        moves = sorted(actual)
        wins += max(moves, key=actual.get) == max(moves, key=reference.get)
    passed = failures == 0 and sum_error <= 1e-6 and wins / len(rows) >= 0.999
    print(name, "PASS" if passed else "FAIL", f"max={worst:.8g} TV={variation:.8g}",
          f"sumError={sum_error:.8g} top1={wins}/{len(rows)} outside={failures}",
          f"rawMax={logit_error:.8g}" if name != "Swift" else "", flush=True)
    return passed


def verify_export(work, rows):
    import torch
    import convert

    # Require exact agreement on every raw logit, including all masked slots.
    eager = convert.policy(work / "Maia/maia3-5m.pt")
    with torch.no_grad():
        traced = convert.trace(eager)
        for row in rows:
            data = [torch.from_numpy(x) for x in inputs(row).values()]
            expected = np.frombuffer(base64.b64decode(row["logits"]), np.float32)
            np.testing.assert_array_equal(eager(*data).numpy()[0], expected)
            np.testing.assert_array_equal(traced(*data).numpy()[0], expected)
    print(f"Eager export and trace equal PyTorch on {len(rows)} × 4352 logits", flush=True)


def smoke(work, rows, variants):
    import coremltools as ct

    data = [inputs(row) for row in rows]
    cpu = ("Maia", ct.ComputeUnit.CPU_ONLY)
    if variants:
        # Exploratory only. Report every result separately, even after a failure.
        tests = [(p, u) for p in ("Maia", "Half") for u in ct.ComputeUnit if (p, u) != cpu]
    else:
        verify_export(work, rows)
        tests = [cpu]
    for precision, units in tests:
        model = ct.models.MLModel(str(work / f"{precision}.mlpackage"), compute_units=units)
        passed = check(f"{precision}/{units.name}", rows, (model.predict(x)["logits"] for x in data))
        if not variants and not passed:
            raise SystemExit(1)


def native(work, rows):
    # Keep all reference answers out of the native input stream.
    requests = "".join(json.dumps({k: row[k] for k in ("line", "mover", "opponent")}) + "\n"
                       for row in rows)
    result = subprocess.run([work / "policy", work / "Maia.mlmodelc"], input=requests,
                            stdout=subprocess.PIPE, text=True, timeout=300, check=True)
    if not check("Swift", rows, map(json.loads, result.stdout.splitlines())):
        raise SystemExit(1)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    work = Path(sys.argv[1])
    stage = sys.argv[2]
    count = 1100 if stage in ("export", "native") else 20
    with (work / f"reference-{count}.jsonl").open() as f:
        rows = [json.loads(line) for line in f]
    assert len(rows) == count
    if stage in ("smoke", "variants"):
        smoke(work, rows, stage == "variants")
    elif stage == "export":
        verify_export(work, rows)
    elif stage == "native":
        native(work, rows)
    else:
        raise SystemExit("Expected smoke, variants, export or native")
