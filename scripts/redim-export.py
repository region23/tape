"""Build-time export inside the private, checksum-verified redim.sh directory."""

import sys
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort
import torch


def export():
    sys.path.insert(0, str(Path("src").resolve()))
    from redimnet2 import ReDimNet2Wrap

    torch.set_num_threads(2)
    torch.manual_seed(0)
    checkpoint = torch.load("b2-vox2-lm.pt", map_location="cpu", weights_only=True)
    model = ReDimNet2Wrap(**checkpoint["model_config"])
    model.load_state_dict(checkpoint["state_dict"], strict=True)
    model.eval()
    # Export the reference frontend too. Keep time dynamic, with one clip per call.
    raw, output = "raw.onnx", "redimnet2-b2.onnx"
    with torch.no_grad():
        torch.onnx.export(model, torch.zeros((1, 32000)), raw, input_names=["pcm"],
                          output_names=["embedding"], dynamic_axes={"pcm": {1: "samples"}},
                          opset_version=17, dynamo=False)
    # Save CPU fusions once. Avoid ORT_ENABLE_ALL, whose layout rewrites
    # can depend on the machine used to produce the export (e.g. AVX2).
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_EXTENDED
    options.optimized_model_filepath = output
    ort.InferenceSession(raw, options, providers=["CPUExecutionProvider"])
    onnx.checker.check_model(output)
    options.optimized_model_filepath = ""
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_DISABLE_ALL
    session = ort.InferenceSession(output, options, providers=["CPUExecutionProvider"])
    for n in (32000, 32016, 36800, 64000, 128000):
        x = torch.randn(1, n) * 0.01
        with torch.no_grad():
            ref = model(x).numpy()
        actual = session.run(["embedding"], {"pcm": x.numpy()})[0]
        if actual.shape != (1, 192) or not np.isfinite(actual).all():
            raise ValueError(f"invalid embedding at {n} samples")
        error = np.linalg.norm(actual - ref) / np.linalg.norm(ref)
        if not error < 1e-4:
            raise ValueError(f"relative error {error} at {n} samples")


def notices():
    sources = Path("src")
    layers = (sources / "redimnet2/layers/features_tf.py").read_text().splitlines()[:21]
    license_text = (sources / "LICENSE").read_text()
    Path("ReDimNet2-LICENSE").write_text(
        "ReDimNet2 B2 VoxCeleb2 LM\n"
        "https://github.com/PalabraAI/redimnet2/tree/c5bbe0b76e37df698c403f8844e41304ceab6307\n"
        "https://github.com/PalabraAI/redimnet2/releases/download/v1.0.0/b2-vox2-lm.pt\n"
        "Tape exports the original model and its waveform preprocessing to ONNX.\n\n"
        + license_text + "\nFeature extraction and network layers\n"
        + "\n".join(line.lstrip("# ") for line in layers) + "\n\n"
        "Pooling and attention layers, Apache License 2.0 (see Apache-2.0-LICENSE)\n"
        "Copyright (c) 2021 Shuai Wang (wsstriving@gmail.com)\n"
        "Copyright 2021 The Fairseq Authors and the HuggingFace Inc. team. All rights reserved.\n"
        "https://github.com/huggingface/transformers/tree/v4.26.1/src/transformers/models\n"
    )


if __name__ == "__main__":
    export()
    notices()
