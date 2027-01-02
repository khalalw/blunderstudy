"""Export the frozen Murphy Fast v2.0 weights using Maia's FP32 Core ML path.

Adapted from murphy/fast.py at khalalw/murphy-chess
1548dd179e87cb66590ab055e04431dba9975d9e (AGPL-3.0).
Swift already supplies the unpacked eight-board Maia history. Keep calibration
outside the graph so the original slope and intercept apply in float64.
"""
import argparse
import hashlib
import io
import json
import math
from pathlib import Path

import coremltools as ct
import torch
from torch import nn
from maia3 import uci

from convert import export, trace, use_float_rms


class MurphyFast(nn.Module):
    def __init__(self, checkpoint, expected_hash):
        super().__init__()
        data = checkpoint.read_bytes()
        if hashlib.sha256(data).hexdigest() != expected_hash:
            raise ValueError("Expected the Murphy Fast v2.0 checkpoint")
        cfg = uci.parse_args(["--model", "maia3-5m", "--device", "cpu", "--no-use-amp", "--use-uci-history"])
        self.trunk = uci.MAIA3Model(cfg)
        for name in ("proj_sq_from", "proj_sq_to", "promo_bias_proj", "last_ln",
                     "fc_value_hid", "fc_value", "fc_ponder_hid", "fc_ponder"):
            delattr(self.trunk, name)
        self.head = nn.Sequential(nn.LayerNorm(512), nn.Linear(512, 256), nn.GELU(),
                                  nn.Dropout(0.10), nn.Linear(256, 1))
        self.load_state_dict(torch.load(io.BytesIO(data), map_location="cpu", weights_only=True), strict=True)
        use_float_rms(self.trunk)

    def forward(self, tokens, mover, opponent):
        ratings = torch.cat([mover, opponent]).long()
        elo = self.trunk.interpolate_elo(ratings).reshape(1, 1, -1)
        x = self.trunk.token_projection(torch.cat([tokens[:, :, :96], elo.expand(-1, 64, -1)], -1))
        if hasattr(self.trunk, "abs_pe"):
            x = self.trunk.abs_pe(x)
        squares = self.trunk.transformer(x)
        pooled = torch.cat([squares.mean(1), squares.amax(1)], -1)
        return self.head(pooled).squeeze(-1)


@torch.no_grad()
def check_export(eager, traced, output, reference, calibration):
    # Replay the CLI inputs using Maia's independent encoder. The reference
    # captures the original network output before sigmoid or calibration.
    engine = uci.Maia3UCIEngine(eager.trunk.cfg)
    coreml = ct.models.MLModel(output, compute_units=ct.ComputeUnit.CPU_ONLY)
    slope, intercept = calibration
    rows = reference.read_text().splitlines()
    if len(rows) != 1003:
        raise ValueError("Expected three Elephant Trap runs and 1,000 positions")
    worst = 0.0
    agreement = 0
    for i, line in enumerate(rows, 1):
        row = json.loads(line)
        engine.cmd_position("position startpos moves " + " ".join(row["moves"]))
        if [move.uci() for move in engine.board.move_stack] != row["moves"]:
            raise ValueError(f"Invalid move history on row {i}")
        tokens = engine._tokens_from_history(engine.history).unsqueeze(0)
        ratings = [row["white"], row["black"]]
        if not engine.board.turn:
            ratings.reverse()
        mover, opponent = (torch.tensor([rating], dtype=torch.int32) for rating in ratings)
        inputs = dict(tokens=tokens, mover=mover, opponent=opponent)
        if eager(**inputs).item() != row["logit"] or traced(**inputs).item() != row["logit"]:
            raise ValueError(f"Murphy Fast export logit mismatch on row {i}")
        logit = coreml.predict({k: v.numpy() for k, v in inputs.items()})["logit"].item()
        expected = row["inputs"][-1]
        if not math.isfinite(logit) or not 0 <= expected <= 1:
            raise ValueError(f"Invalid output on row {i}")
        p = 1 / (1 + math.exp(-(slope * logit + intercept)))
        worst = max(worst, abs(p - expected))
        agreement += (p > 0.5) == (expected > 0.5)
    print(f"Eager export and trace equal public Murphy Fast on {len(rows)} logits")
    # For binary (p, 1-p), total variation equals the absolute error in p,
    # so Maia's stricter 1e-4 bound covers both probability gates.
    print(f"CPU Core ML max probability error and TV {worst:.8g}, top-1 {agreement}/{len(rows)}")
    if worst > 1e-4 or agreement / len(rows) < 0.999:
        raise ValueError("Murphy Fast failed Maia probability gates")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output")
    parser.add_argument("reference", type=Path, nargs="?")
    args = parser.parse_args()
    raw = (Path(__file__).resolve().parents[3] / "Sources/TrainerCore/murphy-fast.json").read_bytes()
    if hashlib.sha256(raw).hexdigest() != "b403cc1f0873b9521bf72b66e1ebeb9b9d00ebcf909767b4996208d3e528a4e5":
        raise ValueError("Expected the Murphy Fast v2.0 calibration")
    spec = json.loads(raw)
    model = MurphyFast(args.checkpoint, spec["weights_sha256"]).eval()
    traced = trace(model)
    export(traced, args.output, name="logit", author="Murphy project and University of Toronto CSSLab",
           description="Murphy Fast v2.0, uncalibrated logit. Converted by Blunderstudy to Core ML.")
    if args.reference:
        check_export(model, traced, args.output, args.reference, spec["calibration"])
