#!/bin/sh
# Build the actual private Speech planner as a standalone offline test entry.
# Only TinyLID metadata will reach this helper via stdin.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build
work=$(mktemp -d "$PWD/build/asr-plan.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cp speech.blood itn.blood "$work/"
cd "$work"
printf 'Package { name: "tape", toolchain: "0.0.30", entry: "tape.speech.main" }\n' > package.blood
cat > main.blood <<'BLOOD'
namespace tape.speech

pub fn main() -> u8 fails { std.sys.IoError, std.Malformed } {
    provide { std.sys.Host } {
        let input = std.sys.Stdio.read_all_bytes(16_000_000)?.to_str()?
        let .Some(spans) = utterances(input) else { return 1 }
        std.sys.Stdio.write_out(language_plan(spans))?
        0
    }
}
BLOOD
blood check
blood lint
blood build --offline -o ../language-plan
