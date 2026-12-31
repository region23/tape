"""macOS arm64, Python 3.11+. Benchmark bindings to speakrs, never used by Tape.

The native CLI supports a concurrent batch but no serial warm rerun. Use its
matching PyO3 module for two calls on one pipeline. Only --setup uses the net.
"""
import hashlib
import resource
import subprocess
import sys
import wave
import zipfile
from array import array
from pathlib import Path
from time import perf_counter

OUT = Path(__file__).resolve().parents[2] / "build/diarization"
MODULE = OUT / "speakrs-wheel"
MODELS = OUT / "speakrs-models"
REVISION = "67f963b6a1d94fcd4678948237b3cc8bd69bf1d8"
CURL = ["curl", "-fsSL", "--proto", "=https", "--retry", "2", "--max-time", "180", "--create-dirs"]


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256")


def fetch(url, expected):
    path = OUT / url.rsplit("/", 1)[-1]
    if not path.exists():
        subprocess.run([*CURL, "-o", path, url], check=True)
    if sha256(path).hexdigest() != expected:
        raise ValueError(f"{path}: checksum mismatch")
    return path


def setup():
    wheel = fetch(
        "https://files.pythonhosted.org/packages/09/2e/f7ca4a5fdd45823f551d2e97148aa052131147d3a72d7771fc749c28c834/"
        "speakrs-0.8.1-cp311-abi3-macosx_11_0_arm64.whl",
        "d822cfd4c87d1402734505c298ccbd6b13f33837ce451c2118896ebe3ce4532a")
    with zipfile.ZipFile(wheel) as archive:
        archive.extractall(MODULE)
    cli = fetch(
        "https://github.com/avencera/speakrs/releases/download/v0.8.1/speakrs-v0.8.1-aarch64-apple-darwin.tar.gz",
        "1f0a81d4a122eb019efb15c02e6f94ab5f71f5b6819909dd1cdd2f0374898eef")
    (OUT / "speakrs-cli").mkdir(exist_ok=True)
    subprocess.run(["tar", "-xzf", cli, "-C", OUT / "speakrs-cli", "speakrs"], check=True)
    import speakrs
    names = sorted(set(speakrs.required_model_files("cpu") + speakrs.required_model_files("coreml")))
    urls = []
    for name in names:
        if not (MODELS / name).is_file():
            urls.extend(["-o", MODELS / name,
                         f"https://huggingface.co/avencera/speakrs-models/resolve/{REVISION}/{name}"])
    if urls:
        subprocess.run([*CURL, "--parallel", "--parallel-max", "5", *urls], check=True)
    # Pin all 69 model files, including the paths inside compiled Core ML bundles.
    digest = hashlib.sha256()
    for name in names:
        digest.update(name.encode() + b"\0" + sha256(MODELS / name).digest())
    if digest.hexdigest() != "a42a14de97711fd101dec6327a54d5f3d5ad16b46db36ccf6416a3fe0e9e2c2b":
        raise ValueError("speakrs model checksum mismatch")


def measure(mode, path, prefix):
    if not (MODULE / "speakrs").is_dir():
        raise SystemExit("Run speakrs.py --setup first")
    import speakrs
    with wave.open(path, "rb") as wav:
        if wav.getparams()[:3] != (1, 2, 16000) or not 0 < wav.getnframes() <= 16000 * 3600:
            raise ValueError("Expected 16 kHz mono PCM16, up to 1 h")
        raw = wav.readframes(wav.getnframes())
        if len(raw) != 2 * wav.getnframes():
            raise ValueError("Truncated WAV")
        samples = array("f", (s / 32768 for s in memoryview(raw).cast("h")))
        del raw
    start = perf_counter()
    pipeline = speakrs.Pipeline.from_prepared(speakrs.prepare(mode, model_dir=MODELS))
    elapsed = []
    for phase in ("cold", "warm"):
        if phase == "warm":
            start = perf_counter()
        result = pipeline.diarize_samples(samples, file_id="bench")
        elapsed.append(perf_counter() - start)
        if not result.segments:
            raise ValueError("No speech segments")
        Path(f"{prefix}.{phase}.rttm").write_text(result.rttm())
        del result
    print(*elapsed, resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, sep="\t")


if __name__ == "__main__":
    sys.path.insert(0, str(MODULE))
    if sys.argv[1:] == ["--setup"]:
        setup()
    elif len(sys.argv) == 4 and sys.argv[1] in ("cpu", "coreml"):
        measure(*sys.argv[1:])
    else:
        raise SystemExit("Usage: speakrs.py --setup | (cpu|coreml) WAV OUTPUT_PREFIX")
