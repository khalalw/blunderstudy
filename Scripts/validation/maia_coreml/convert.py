"""Export the Maia-3 policy outside the app. See run.sh for exact commands.

CSSLab maia3 1e13597c42d4858b7cfd7cfdae01e297263364b2, package 0.1.0
UofTCSSLab/Maia3-5M b6559de2398d7140b985f28fd2c19fb5e47ddabe

Pinned upstream inference contract (uci.py, dataset.py, utils.py, models.py)

* The reference sends the FEN before the last min(7, ply) moves and their
  UCI strings. With --use-uci-history, replay legally, including the root.
  Orient EACH frame to its own mover. On Black frames flip ranks (square
  XOR 56) and swap colors. Files stay fixed. a1=0, h8=63. Left-pad to eight
  by repeating the earliest encoded frame. Concatenate oldest to newest
  per square. Each frame has 12 float32 channels, one hot PNBRQK for that
  mover, then PNBRQK for the opponent, all zeros when empty. Rights,
  en passant and counters affect legality or game status only. Append a
  zero ponder label per square. Forward slices [1,64,97] to [:,:,:96].
* UCI Elo sets both long tensors [1] to the same level (app 600..2400).
  For each, x = clamp(Elo,0,5000)/5000. Broadcast x*low + (1-x)*high
  using shared learned vectors, self then opponent, 128 features apiece.
  The export takes int32 and widens before forward. CPU eval, AMP off.
* 352 -> 256 projection, eight 8-head blocks with geometric attention
  bias, residual RMSNorm and 512-wide GELU MLP, final LayerNorm. The first
  4096 logits are dot(from, to)/16 at 64*from+to, even for impossible
  pairs. Promotions use 4096 + 4*(8*fromFile+toFile) + index in q,r,b,n
  (zero-based files, rank 7 to 8). Add 16 times the destination's learned
  promotion projection to that pair's base logit.
* No move for game over or empty mask. Enumerate legal moves on the real
  board. For Black to move flip both UCI ranks, keeping promotion suffix.
  Mask everything else to -inf, including unsuffixed pawn promotions.
  Undo the flip and check legality on decode. T<=0 takes argmax, else
  softmax(masked/T). For TopP<1 retain descending cumulative mass <=p
  plus the first entry, then renormalize. Draw once with torch.multinomial.
  The former launcher set T=TopP=1 and randomized the seed. MultiPV
  separately ranks untempered softmax and runs a second forward pass on
  candidate histories with swapped Elos for inverted WDL, even for one PV.
  Neither candidate value nor ponder determines the sampled move.

Predeclared gates. Compare before sampling on >=1000 distinct
legal positions with history. Exact legal keys, zero illegal mass, finite
nonnegative probabilities, sum error <=1e-6, max absolute error <=1e-4
and half L1 <=2e-4 on every position, >=99.9% top-1 agreement overall.

Mac run, 2026-12-26. M2 Pro 16 GB, macOS 27.2.1 (26B131), Core ML
3600.25.2, Xcode 27.3 (27C47), SDK 27.3, Swift 6.4.4, Apple clang
21.0.0, Rust/Cargo 1.100.1, Shakmaty 0.30.3, swift-fsrs 6.0.0.
Bash 3.2.57, shasum 6.02, bsdtar 3.5.3, uv 0.13.10, CPython 3.12.16.
The original attempt with NumPy 2.5.5 failed in coremltools 9.0 at
aten::Int (model/transformer/0/self_attn/mha/178), ops.py:3048. The
export environment uses NumPy 2.3.5. The reference environment keeps
NumPy 2.5.5. Neither environment is shipped in the app.
"""
import argparse
import hashlib
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from maia3 import uci


class FloatRMS(torch.nn.Module):
    """Keep PyTorch's exact FP32 definition. coremltools 9 otherwise substitutes
    1e-5 for eps=None and rescales the activations by their maximum magnitude.
    """
    def __init__(self, norm):
        super().__init__()
        assert norm.normalized_shape == (256,) and norm.eps is None
        self.weight = norm.weight

    def forward(self, x):
        return x * torch.rsqrt((x * x).mean(-1, keepdim=True) + torch.finfo(torch.float32).eps) * self.weight


def use_float_rms(model):
    for block in model.transformer.layers:
        block.norm1 = FloatRMS(block.norm1)
        block.norm2 = FloatRMS(block.norm2)


class Policy(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model
        use_float_rms(model)

    def forward(self, tokens, mover, opponent):
        return self.model(tokens, mover.long(), opponent.long())[0]


def policy(checkpoint):
    with checkpoint.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != "ba14208b2992d85502f5fb501934abf6aaaeb355e9f3fdf90e326911f562524f":
            raise ValueError("Unexpected checkpoint")
    cfg = uci.parse_args(["--model", "maia3-5m", "--device", "cpu", "--no-use-amp"])
    model = uci.MAIA3Model(cfg)
    state = torch.load(checkpoint, map_location="cpu", weights_only=True)
    weights = state.get("model_state_dict", state)
    model.load_state_dict({k.replace("smolgen", "gab"): v for k, v in weights.items()}, strict=True)
    return Policy(model).eval()


@torch.no_grad()
def trace(model):
    example = (torch.zeros(1, 64, 97), torch.tensor([600], dtype=torch.int32),
               torch.tensor([2400], dtype=torch.int32))
    return torch.jit.trace(model, example)


def export(traced, output, *, name, author, description, fp16=False):
    program = ct.convert(
        traced, convert_to="mlprogram",
        inputs=[ct.TensorType(name="tokens", shape=(1, 64, 97), dtype=np.float32),
                ct.TensorType(name="mover", shape=(1,), dtype=np.int32),
                ct.TensorType(name="opponent", shape=(1,), dtype=np.int32)],
        outputs=[ct.TensorType(name=name, dtype=np.float32)],
        minimum_deployment_target=ct.target.macOS15,
        compute_precision=ct.precision.FLOAT16 if fp16 else ct.precision.FLOAT32,
        compute_units=ct.ComputeUnit.CPU_ONLY,
    )
    program.author = author
    program.license = "AGPL-3.0"
    program.short_description = description
    program.save(output)
    # Apple embeds conversion date and unordered metadata in the compiled
    # files. Keep author, license and description, and make the spec stable
    # so the whole Xcode 27.3 output can be pinned before MLModel loads it.
    spec = program.get_spec()
    spec.description.metadata.ClearField("userDefined")
    # Keep converter and framework provenance in the developer pins and
    # run log. The app only needs the graph and the attribution above.
    del spec.mlProgram.attributes["buildInfo"]
    path = Path(output, "Data/com.apple.CoreML/model.mlmodel")
    path.write_bytes(spec.SerializeToString(deterministic=True))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output")
    parser.add_argument("--fp16", action="store_true")
    args = parser.parse_args()
    export(trace(policy(args.checkpoint)), args.output, name="logits", fp16=args.fp16,
           author="University of Toronto CSSLab",
           description="Maia3-5M, policy only. Converted by Blunderstudy to Core ML.")
