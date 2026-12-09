import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

temp_file = Path('scratch/test_neg_kws.txt')
temp_file.write_text('▁LO KE SH :1.5 #0.0040 @LOKESH\n▁LO CA SH :1.5 #0.0040 @LOKESH\n', encoding='utf-8')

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
print(f"Testing {len(neg_files)} negative audio files against LOKESH:")
for neg in neg_files:
    with wave.open(str(neg), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    stream = spotter.create_stream()
    triggered = False
    for idx in range(0, len(samples), 1600):
        chunk = samples[idx : idx + 1600]
        stream.accept_waveform(16000, chunk)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            triggered = True
            break
    print(f"  {neg.name}: {'FALSE ALARM!' if triggered else 'Clean (OK)'}")
    if triggered:
        false_alarms += 1

print(f"Total Negative Files: {len(neg_files)}, False Alarms: {false_alarms}")
if temp_file.exists():
    temp_file.unlink()
