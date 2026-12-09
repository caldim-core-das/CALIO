import sys
import wave
from pathlib import Path
import numpy as np
import sherpa_onnx
sys.path.insert(0, str(Path.cwd()))
from scratch.run_combined_spotter_test import get_candidate_token_lines, words

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

temp_file = Path('scratch/test_all_neg_kws.txt')
all_lines = []
for w in words:
    cands = get_candidate_token_lines(w)
    for c in cands:
        all_lines.append(f"{c} :1.5 #0.0040 @{w.upper()}")

temp_file.write_text('\n'.join(all_lines) + '\n', encoding='utf-8')

spotter = sherpa_onnx.KeywordSpotter(
    tokens=tokens_path,
    encoder=encoder,
    decoder=decoder,
    joiner=joiner,
    keywords_file=str(temp_file),
    num_threads=2,
    max_active_paths=8,
)

neg_dir = MODELS_DIR / 'test_evaluation_wavs'
neg_files = sorted(list(neg_dir.glob('neg_*.wav')))

false_alarms = 0
for neg in neg_files:
    with wave.open(str(neg), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    stream = spotter.create_stream()
    triggered = []
    for idx in range(0, len(samples), 1600):
        chunk = samples[idx : idx + 1600]
        stream.accept_waveform(16000, chunk)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            triggered.append(res)
            # Recreate stream
            stream = spotter.create_stream()
    if triggered:
        print(f"  {neg.name}: TRIGGERED -> {triggered}")
        false_alarms += len(triggered)
    else:
        print(f"  {neg.name}: Clean (OK)")

print(f"Total Negative Files: {len(neg_files)}, Total False Alarms: {false_alarms}")
if temp_file.exists():
    temp_file.unlink()
